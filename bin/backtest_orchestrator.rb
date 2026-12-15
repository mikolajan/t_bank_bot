# docker compose run --rm trading_bot bundle exec ruby bin/backtest_orchestrator.rb

require 'csv'
require 'time'
require 'zeitwerk'
require 'logger'


generated_path = File.expand_path('../generated', __dir__)
$LOAD_PATH.unshift(generated_path)
Dir.glob(File.join(generated_path, '*_pb.rb')).each { |f| require File.basename(f, '.rb') }

tinkoff_path = File.expand_path('../lib/tinkoff', __dir__)
base_service = Dir.glob(File.join(tinkoff_path, '**/base_service.rb')).first
require base_service if base_service
Dir.glob(File.join(tinkoff_path, '**/*.rb')).sort.each { |f| require f }

loader = Zeitwerk::Loader.new
loader.push_dir(File.expand_path('../lib', __dir__))
loader.ignore(tinkoff_path)
loader.setup

# Отключаем шумные логи в консоль на время бэктеста
Log = Logger.new(File::NULL) unless defined?(Log)

COMMISSION_RATE = 0.00055 # 0.055% на сторону
MSK_OFFSET      = 3 * 3600

# Исполнительная модель стратегии (эмулирует сделки по тикам внутри симуляции)
class SimulatedStrategy
  attr_reader :gross_pnl, :commission, :trades_count, :reversals, :cycles_done, :emergency_stops, :options

  def initialize(options:, lot_size:)
    @options         = options
    @lot_size        = lot_size
    @step_ratio      = options.fetch(:reverse_step_pct).to_f / 100.0
    @tp_ratio        = options.fetch(:take_profit_pct).to_f / 100.0
    @max_lots        = options.fetch(:max_lots, 4).to_i
    @max_cycles      = options.fetch(:max_cycles, 1).to_i
    @initial_sign    = options.fetch(:initial_direction, :long).to_sym == :long ? 1 : -1
    @lots            = 0
    @entry_price     = nil
    @stopped         = false
    @gross_pnl       = 0.0
    @commission      = 0.0
    @trades_count    = 0
    @reversals       = 0
    @cycles_done     = 0
    @emergency_stops = 0
  end

  def stopped?
    @stopped
  end

  def net_pnl
    @gross_pnl - @commission
  end

  def on_tick(price, session_mode)
    return if @stopped

    if session_mode == :closed
      close_to_zero!(price) unless @lots.zero?
      @stopped = true
      return
    end

    if @lots.zero?
      return unless session_mode == :open_new

      execute_trade(target_lots: @initial_sign, price: price)
      return
    end

    sign = @lots.positive? ? 1 : -1
    pnl_ratio = sign * (price - @entry_price) / @entry_price

    if session_mode == :soft_exit && pnl_ratio >= 0.0005
      @cycles_done += 1
      close_to_zero!(price)
      @stopped = true
      return
    end

    if pnl_ratio >= @tp_ratio
      @cycles_done += 1
      last_cycle = @max_cycles.positive? && @cycles_done >= @max_cycles
      if last_cycle || session_mode != :open_new
        close_to_zero!(price)
        @stopped = true
      else
        execute_trade(target_lots: sign, price: price)
      end
      return
    end

    if pnl_ratio <= -@step_ratio
      next_abs = @lots.abs * 2
      if next_abs > @max_lots
        @emergency_stops += 1
        close_to_zero!(price)
        @stopped = true
      else
        @reversals += 1
        execute_trade(target_lots: -sign * next_abs, price: price)
      end
    end
  end

  private

  def close_to_zero!(price)
    execute_trade(target_lots: 0, price: price)
  end

  def execute_trade(target_lots:, price:)
    delta = target_lots - @lots
    return if delta.zero?

    qty_shares     = delta.abs * @lot_size
    turnover       = qty_shares * price
    @commission   += turnover * COMMISSION_RATE
    @trades_count += 1

    if @lots != 0 && ((@lots > 0 && delta < 0) || (@lots < 0 && delta > 0))
      closed_lots  = [@lots.abs, delta.abs].min
      sign         = @lots.positive? ? 1 : -1
      @gross_pnl  += sign * (price - @entry_price) * closed_lots * @lot_size
    end

    @lots        = target_lots
    @entry_price = @lots.zero? ? nil : price
  end
end

# Обертка фабрики стратегий для передачи в сигнал вместо живого API-класса
class SimulatedStrategyFactory
  def initialize(lot_size:, on_created:)
    @lot_size   = lot_size
    @on_created = on_created
  end

  def call(_channel, options)
    strategy = SimulatedStrategy.new(options: options, lot_size: @lot_size)
    @on_created.call(strategy)
    strategy
  end
end

# Офлайн-расписание MOEX для бэктеста (без запросов в gRPC)
class OfflineSchedule < Strategies::ReverseMartingale::Schedule
  def mode(now = Time.now)
    msk = now.getutc + MSK_OFFSET
    return :closed if msk.saturday? || msk.sunday?

    mins = msk.hour * 60 + msk.min
    return :closed      if mins < (10 * 60 + 5) || mins >= (18 * 60 + 35)
    return :open_new    if mins < (17 * 60 + 0)
    return :finish_only if mins < (18 * 60 + 0)

    :soft_exit
  end
end

def run_real_classes_backtest(
  csv_path:,
  ticker:,
  lot_size:,
  step_pct:,
  tp_pct:,
  impulse_pct: 0.25,
  max_per_slot: 2,
  min_price_diff_pct: 0.35
)
  unless File.exist?(csv_path)
    puts "Файл не найден: #{csv_path}"
    return
  end

  uid               = "uid-#{ticker.downcase}"
  active_strategies = []
  all_created       = []
  schedule          = OfflineSchedule.new
  current_day       = nil

  Orchestration::PriceHistory.reset!

  orchestrator = Orchestration::Orchestrator.new(
    channel: nil,
    active_strategies: active_strategies,
    max_total_strategies: max_per_slot,
    max_per_slot: max_per_slot,
    min_price_diff_pct: min_price_diff_pct,
    cooldown_sec: 900,
    schedule: schedule
  )

  factory = SimulatedStrategyFactory.new(
    lot_size: lot_size,
    on_created: ->(s) { all_created << s }
  )

  detector = Orchestration::Detectors::Impulse.new(
    orchestrator: orchestrator,
    instrument_uids: [uid],
    threshold_pct: impulse_pct,
    window_sec: 600,
    reverse_step_pct: step_pct,
    take_profit_pct: tp_pct,
    max_lots: 4,
    max_cycles: 1
  )

  # Подменяем класс стратегии в сигнале на нашу тестовую фабрику
  allow_factory = ->(signal) do
    return nil unless signal

    signal[:strategy_class] = factory
    signal
  end

  CSV.foreach(csv_path, headers: true) do |row|
    now   = Time.iso8601(row['time'])
    price = row['close'].to_f
    mode  = schedule.mode(now)

    day_str = (now.getutc + MSK_OFFSET).strftime('%Y-%m-%d')
    if day_str != current_day
      current_day = day_str
      Orchestration::PriceHistory.reset!(uid)
    end

    # 1. Записываем тик в реальный Orchestration::PriceHistory
    Orchestration::PriceHistory.record_tick(uid, price, now)

    # 2. Обновляем все активные стратегии
    active_strategies.each { |s| s.on_tick(price, mode) }

    # 3. Прогоняем тик через реальный Orchestration::Detectors::Impulse -> Orchestrator
    signal = detector.send(:evaluate, uid, price, now)
    if signal
      created = orchestrator.on_signal(allow_factory.call(signal), now)
      created&.on_tick(price, mode)
    end
  end

  launches        = all_created.size
  total_cycles    = all_created.sum(&:cycles_done)
  total_reversals = all_created.sum(&:reversals)
  total_stops     = all_created.sum(&:emergency_stops)
  total_gross     = all_created.sum(&:gross_pnl)
  total_comm      = all_created.sum(&:commission)
  net_pnl         = total_gross - total_comm

  peak = 0.0
  max_dd = 0.0
  eq = 0.0
  all_created.each do |s|
    eq += s.net_pnl
    peak = eq if eq > peak
    dd = peak - eq
    max_dd = dd if dd > max_dd
  end

  puts format(
    '%-6s | Сетка: %.2f%%/%.2f%% | Слотов: %d | Запусков: %2d | Циклов: %2d | Перев.: %2d | Стопов: %d | Валовый: %+7.2f₽ | Ком.: %5.2f₽ | Чистый: %+7.2f₽ | Просадка: -%5.2f₽',
    ticker, step_pct, tp_pct, max_per_slot, launches, total_cycles, total_reversals, total_stops, total_gross, total_comm, net_pnl, max_dd
  )
end

puts "=== БЭКТЕСТ НА БОЕВЫХ КЛАССАХ (PriceHistory + Detectors::Impulse + Orchestrator) ==="
[
  [0.30, 0.70],
  [0.45, 1.00],
  [0.50, 1.10],
  [0.60, 1.30]
].each do |step, tp|
  run_real_classes_backtest(
    csv_path: 'tmp/candles_5s_SBER_10d.csv',
    ticker: 'SBER',
    lot_size: 1,
    step_pct: step,
    tp_pct: tp,
    impulse_pct: 0.25,
    max_per_slot: 2,
    min_price_diff_pct: 0.35
  )
end
