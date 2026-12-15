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

STRATEGIES_CONFIG = [
  {
    strategy_id: 'vtbr_02_05',
    instrument_uid: ENV.fetch('VTBR_INSTRUMENT_UID'),
    reverse_step_pct: 0.2,
    take_profit_pct: 0.5
  }, {
    strategy_id: 'vtbr_03_07',
    instrument_uid: ENV.fetch('VTBR_INSTRUMENT_UID'),
    reverse_step_pct: 0.3,
    take_profit_pct: 0.7
  }, {
    strategy_id: 'vtbr_04_09',
    instrument_uid: ENV.fetch('VTBR_INSTRUMENT_UID'),
    reverse_step_pct: 0.4,
    take_profit_pct: 0.9
  }, {
    strategy_id: 'vtbr_05_11',
    instrument_uid: ENV.fetch('VTBR_INSTRUMENT_UID'),
    reverse_step_pct: 0.5,
    take_profit_pct: 1.1
  }, {
    strategy_id: 'sber_02_05',
    instrument_uid: ENV.fetch('SBER_INSTRUMENT_UID'),
    reverse_step_pct: 0.2,
    take_profit_pct: 0.5
  }, {
    strategy_id: 'sber_03_07',
    instrument_uid: ENV.fetch('SBER_INSTRUMENT_UID'),
    reverse_step_pct: 0.3,
    take_profit_pct: 0.7
  }, {
    strategy_id: 'sber_04_09',
    instrument_uid: ENV.fetch('SBER_INSTRUMENT_UID'),
    reverse_step_pct: 0.4,
    take_profit_pct: 0.9
  }, {
    strategy_id: 'sber_05_11',
    instrument_uid: ENV.fetch('SBER_INSTRUMENT_UID'),
    reverse_step_pct: 0.5,
    take_profit_pct: 1.1
  }
].freeze

common_options = {
  base_lots:         Integer(ENV.fetch('RM_BASE_LOTS', 1)),
  max_lots:          Integer(ENV.fetch('RM_MAX_LOTS', 4)),
  max_cycles:        Integer(ENV.fetch('RM_MAX_CYCLES', 5)),
  initial_direction: ENV.fetch('RM_INITIAL_DIRECTION', 'long').strip.downcase.to_sym
}

begin
  channel             = Services::GrpcChannel.new
  instruments_service = Tinkoff::Public::Invest::Api::Contract::V1::Client::InstrumentsService.new(channel)
  orders_service      = Tinkoff::Public::Invest::Api::Contract::V1::Client::OrdersService.new(channel)

  # 1. Настраиваем общий календарь и расписание биржи (MOEX)
  Services::SessionSchedule.configure(instruments_service: instruments_service)

  # 2. Восстанавливаем незавершенные стратегии из log/states/ (завершенные уйдут в archive)
  recovered_configs = Services::StateRecovery.call(orders_service: orders_service)
  recovered_ids     = recovered_configs.map { |c| c[:strategy_id] }

  recovered_configs.each do |options|
    ACTIVE_STRATEGIES << Strategies::ReverseMartingaleStrategy.call(channel, **options)
  end

  # 3. Запускаем новые стратегии из конфига (если они еще не были восстановлены)
  STRATEGIES_CONFIG.each do |config|
    next if recovered_ids.include?(config[:strategy_id])

    options = common_options.merge(config)
    ACTIVE_STRATEGIES << Strategies::ReverseMartingaleStrategy.call(channel, **options)
  end

  # strategy = Services::StrategySetup.call.strategy
  # ACTIVE_STRATEGIES << strategy.call(channel)
rescue => e
  Log.error t('.init_strategies_error', message: e.message)
  Log.error e.backtrace.join("\n")
  exit 1
end

begin
  Brokers::Registry.wait_all
rescue Interrupt
  Log.warn t('.signal_trap.received')
  ACTIVE_STRATEGIES.each { |strategy| strategy.stop }
  Brokers::Registry.stop_all
  Log.info t('.signal_trap.bot_stopped')
  exit(0)
ensure
  Support::TelegramNotifier.flush
end
