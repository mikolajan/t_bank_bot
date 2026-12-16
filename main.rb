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

["INT", "TERM"].each do |signal|
  Signal.trap(signal) { Thread.main.raise(Interrupt) }
end

begin
  channel             = Services::GrpcChannel.new
  instruments_service = Tinkoff::Public::Invest::Api::Contract::V1::Client::InstrumentsService.new(channel)
  orders_service      = Tinkoff::Public::Invest::Api::Contract::V1::Client::OrdersService.new(channel)
  market_data_service = Tinkoff::Public::Invest::Api::Contract::V1::Client::MarketDataService.new(channel)

  # 1. Настраиваем общий календарь и расписание биржи (MOEX)
  Services::SessionSchedule.configure(instruments_service: instruments_service)

  # 2. Создаем общий оркестратор (максимум 10 живых стратегии всего, до 2 на детектор/тикер)
  orchestrator = Orchestration::Orchestrator.new(
    channel: channel,
    active_strategies: ACTIVE_STRATEGIES,
    max_total_strategies: 10, # максимум 10 живых стратегии
    max_per_slot: 2,          # максимум 2 живые стратегии на детектор
    min_price_diff_pct: 0.35,
    cooldown_sec: 900
  )

  # 3. Восстанавливаем незавершенные стратегии из log/states/ (завершенные уйдут в archive)
  recovered_configs = Services::StateRecovery.call(orders_service: orders_service)
  recovered_ids     = recovered_configs.map { |c| c[:strategy_id] }

  recovered_configs.each do |options|
    strategy = Strategies::ReverseMartingaleStrategy.call(channel, **options)
    orchestrator.register_existing(strategy)
  end

  # 4. Запускаем прямые стратегии из ручного конфига (если они еще не были восстановлены)
  STRATEGIES_CONFIG.each do |config|
    next if recovered_ids.include?(config[:strategy_id])

    options  = common_options.merge(config)
    strategy = Strategies::ReverseMartingaleStrategy.call(channel, **options)
    orchestrator.register_existing(strategy)
  end

# 5. Прогреваем историю цен минутными свечами и запускаем поток котировок для детекторов
  WATCHED_INSTRUMENTS =
    %w[VTBR SBER MAGN ALRS RUAL]
      .map { |i| ENV.fetch("#{i}_INSTRUMENT_UID") }.compact
      .map { |uid| Services::InstrumentSetup.call(instruments_service, instrument_uid: uid).instrument }

  Orchestration::PriceHistory.warmup(uids: WATCHED_INSTRUMENTS, market_data_service: market_data_service)
  Orchestration::PriceHistory.start(WATCHED_INSTRUMENTS, channel: channel)

  # 6. Запускаем детектор импульса (порог 0.25% за 10 мин -> сетка 0.45% / 1.00%, max_lots: 4, max_cycles: 1)
  ACTIVE_DETECTORS = [
    Orchestration::Detectors::Impulse.new(
      orchestrator: orchestrator,
      channel: channel,
      instruments: WATCHED_INSTRUMENTS,
      threshold_pct: 0.25,
      window_sec: 600,
      reverse_step_pct: 0.45,
      take_profit_pct: 1.00,
      max_lots: 4,
      max_cycles: 1
    ).start
  ].freeze

  Brokers::Registry.wait_all
rescue Interrupt
  Log.warn t('.signal_trap.received')
  ACTIVE_DETECTORS.each(&:stop) if defined?(ACTIVE_DETECTORS)
  Orchestration::PriceHistory.stop
  ACTIVE_STRATEGIES.each(&:stop)
  Brokers::Registry.stop_all
  Log.info t('.signal_trap.bot_stopped')
  exit(0)
ensure
  Support::TelegramNotifier.flush
end
