ENV['TZ'] ||= 'Europe/Moscow'

require 'zeitwerk'

generated_path = File.expand_path('./generated', __dir__)
$LOAD_PATH.unshift(generated_path)
Dir.glob(File.join(generated_path, '*_pb.rb')).each do |file|
  require File.basename(file, '.rb')
end

tinkoff_extensions_path = File.expand_path('./lib/tinkoff', __dir__)
Dir.glob(File.join(tinkoff_extensions_path, '**/*.rb')).each { |f| require f }

loader = Zeitwerk::Loader.new
loader.push_dir(File.expand_path('./lib', __dir__))
loader.ignore(tinkoff_extensions_path)
loader.setup
loader.eager_load_namespace(Strategies)

Log = Support::Logger.logger
Prompt = Support::Prompt.prompt
Object.include(Support::I18nContext)

ACTIVE_STRATEGIES = []

%w[INT TERM].each do |signal|
  Signal.trap(signal) { Thread.main.raise(Interrupt) }
end

begin
  channel             = Services::GrpcChannel.new
  instruments_service = Tinkoff::Public::Invest::Api::Contract::V1::Client::InstrumentsService.new(channel)
  orders_service      = Tinkoff::Public::Invest::Api::Contract::V1::Client::OrdersService.new(channel)
  market_data_service = Tinkoff::Public::Invest::Api::Contract::V1::Client::MarketDataService.new(channel)

  # 1. Настраиваем общий календарь и расписание биржи (MOEX)
  Services::SessionSchedule.configure(instruments_service: instruments_service)

  # 2. Создаем общий оркестратор (максимум 10 живых стратегий, по 1 на слот детектор/тикер)
  orchestrator = Orchestration::Orchestrator.new(
    channel: channel,
    active_strategies: ACTIVE_STRATEGIES,
    max_total_strategies: 10,
    max_per_slot: 1,
    min_price_diff_pct: 0.35,
    cooldown_sec: 1200
  )

  # 3. Восстанавливаем незавершенные стратегии из log/states/ (завершенные уйдут в archive)
  recovered_configs = Services::StateRecovery.call(orders_service: orders_service)

  recovered_configs.each do |options|
    strategy = Strategies::ReverseMartingaleStrategy.call(channel, **options)
    orchestrator.register_existing(strategy)
  end

  # 4. Загружаем инструменты с индивидуальными параметрами импульса и прогреваем историю цен
  IMPULSE_CONFIG = [
    { ticker: 'RUAL', threshold_pct: 0.30, window_sec: 600 },
    { ticker: 'VTBR', threshold_pct: 0.40, window_sec: 600 },
    { ticker: 'ALRS', threshold_pct: 0.30, window_sec: 600 },
    { ticker: 'SBER', threshold_pct: 0.40, window_sec: 600 }
  ].freeze

  WATCHED_INSTRUMENTS = IMPULSE_CONFIG.map do |cfg|
    uid = ENV.fetch("#{cfg[:ticker]}_INSTRUMENT_UID")
    Services::InstrumentSetup.call(instruments_service, instrument_uid: uid).instrument
  end.freeze

  Orchestration::PriceHistory.warmup(instruments: WATCHED_INSTRUMENTS, market_data_service: market_data_service)
  Orchestration::PriceHistory.start(WATCHED_INSTRUMENTS, channel: channel)

  # 5. Запускаем боевые детекторы импульса (1 детектор = 1 инструмент) и наблюдатели
  impulse_detectors = IMPULSE_CONFIG.zip(WATCHED_INSTRUMENTS).map do |cfg, instrument|
    Orchestration::Detectors::Impulse.new(
      orchestrator: orchestrator,
      channel: channel,
      instrument: instrument,
      threshold_pct: cfg[:threshold_pct],
      window_sec: cfg[:window_sec]
    ).start
  end

  imp_watchers = WATCHED_INSTRUMENTS.map do |instrument|
    Orchestration::Detectors::Imp.new(
      orchestrator: orchestrator,
      channel: channel,
      instrument: instrument
    ).start
  end

  range_watchers = WATCHED_INSTRUMENTS.map do |instrument|
    Orchestration::Detectors::Channel.new(
      orchestrator: orchestrator,
      channel: channel,
      instrument: instrument,
      shadow_only: true
    ).start
  end

  ACTIVE_DETECTORS = (impulse_detectors + imp_watchers + range_watchers).freeze

  # 6. Ожидаем завершения сессии: после 16:15 МСК и закрытия всех активных стратегий бот завершается сам
  schedule = Strategies::ReverseMartingale::Schedule.new

  loop do
    sleep 60

    since_open   = Services::SessionSchedule.minutes_since_main_open
    past_open    = since_open && since_open >= Strategies::ReverseMartingale::Schedule::SKIP_OPEN_MINUTES
    session_over = !Services::SessionSchedule.main_session_open? || (past_open && schedule.mode != :open_new)

    if session_over && orchestrator.active_count.zero?
      Log.info '[MAIN] Все стратегии завершили работу после закрытия окна новых входов. Штатное завершение бота...'
      Services::DailySummaryNotifier.call
      break
    end
  end
rescue Interrupt
  Log.warn t('.signal_trap.received')
ensure
  ACTIVE_DETECTORS.each(&:stop) if defined?(ACTIVE_DETECTORS)
  Orchestration::PriceHistory.stop
  ACTIVE_STRATEGIES.each(&:stop)
  Brokers::Registry.stop_all
  Support::TelegramNotifier.flush
  Log.info t('.signal_trap.bot_stopped')
end
