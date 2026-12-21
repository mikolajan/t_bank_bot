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

Log = Logger.new(File::NULL) unless defined?(Log)

COMMISSION_RATE = 0.00055 # 0.055% на сторону
MSK_OFFSET      = 3 * 3600

MockInstrument = Struct.new(:uid, :ticker, :lot, keyword_init: true)

class SimulatedStrategy
  attr_reader :gross_pnl, :commission, :trades_count, :reversals, :cycles_done, :emergency_stops, :options

  def initialize(options:, lot_size:)
    @options         = options
    @lot_size        = lot_size
    @step_ratio      = options.fetch(:reverse_step_pct).to_f / 100.0
    @tp_ratio        = options.fetch(:take_profit_pct).to_f / 100.0
    @max_lots        = options.fetch(:max_lots, 1).to_i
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

  def stopped? = @stopped
  def net_pnl  = @gross_pnl - @commission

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

class SimulatedStrategyFactory
  def initialize(lot_size:, on_created:)
    @lot_size   = lot_size
    @on_created = on_created
  end

  def call(_channel, **options)
    strategy = SimulatedStrategy.new(options: options, lot_size: @lot_size)
    @on_created.call(strategy)
    strategy
  end
end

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

def run_flat_and_hourly_backtest(ticker:, lot_size:, impulse_pct:, step_range:, tp_range:, reverse_dir:)
  csv_path = File.expand_path("../tmp/candles_5s_#{ticker}_20d.csv", __dir__)
  unless File.exist?(csv_path)
    puts format('%-6s | Файл %s не найден', ticker, csv_path)
    return
  end

  srand(42)

  instrument        = MockInstrument.new(uid: "uid-#{ticker.downcase}", ticker: ticker, lot: lot_size)
  active_strategies = []
  all_created       = []
  launch_hours      = {}
  schedule          = OfflineSchedule.new
  current_day       = nil

  Orchestration::PriceHistory.reset!

  orchestrator = Orchestration::Orchestrator.new(
    channel: nil,
    active_strategies: active_strategies,
    max_total_strategies: 4,
    max_per_slot: 2,
    min_price_diff_pct: 0.35,
    cooldown_sec: 900,
    schedule: schedule
  )

  factory = SimulatedStrategyFactory.new(
    lot_size: lot_size,
    on_created: ->(s) { all_created << s }
  )

  detector = Orchestration::Detectors::Impulse.new(
    orchestrator: orchestrator,
    instruments: [instrument],
    threshold_pct: impulse_pct,
    window_sec: 600,
    reverse_step_pct: step_range,
    take_profit_pct: tp_range,
    max_lots: 1,
    max_cycles: 1
  )

  CSV.foreach(csv_path, headers: true) do |row|
    now   = Time.iso8601(row['time'])
    price = row['close'].to_f
    mode  = schedule.mode(now)

    day_str = (now.getutc + MSK_OFFSET).strftime('%Y-%m-%d')
    if day_str != current_day
      current_day = day_str
      Orchestration::PriceHistory.reset!(instrument.uid)
    end

    Orchestration::PriceHistory.record_tick(instrument.uid, price, now)
    active_strategies.each { |s| s.on_tick(price, mode) }

    signal = detector.send(:evaluate, instrument, price, now)
    if signal
      if reverse_dir
        dir = signal[:options][:initial_direction]
        signal[:options][:initial_direction] = (dir == :long ? :short : :long)
      end

      signal[:strategy_class] = factory
      created = orchestrator.on_signal(signal, now)
      if created
        launch_hours[created] = (now.getutc + MSK_OFFSET).hour
        created.on_tick(price, mode)
      end
    end
  end

  wins        = all_created.count { |s| s.net_pnl > 0 }
  stops       = all_created.sum(&:emergency_stops)
  total_gross = all_created.sum(&:gross_pnl)
  total_comm  = all_created.sum(&:commission)
  net_pnl     = total_gross - total_comm

  mode_label = reverse_dir ? 'ОТКАТ ' : 'ТРЕНД '
  puts format(
    '%-6s | %s | Запусков: %2d | В плюс: %2d | Стопов: %2d | Валовый: %+7.2f₽ | Ком.: %5.2f₽ | Чистый: %+7.2f₽',
    ticker, mode_label, all_created.size, wins, stops, total_gross, total_comm, net_pnl
  )

  if %w[VTBR SBER].include?(ticker)
    by_hour = all_created.group_by { |s| launch_hours[s] }.sort
    hourly_str = by_hour.map do |hour, list|
      h_pnl   = list.sum(&:net_pnl)
      h_stops = list.sum(&:emergency_stops)
      format('%02d:00 -> %+.2f₽ (%d сд / %d стоп)', hour, h_pnl, list.size, h_stops)
    end.join(' | ')
    puts "       По часам (#{ticker}): #{hourly_str}"
  end
end

puts "\n=== РЕЖИМ БЕЗ УДВОЕНИЯ (max_lots: 1, строгий стоп 0.45% / тейк 1.00%, 20 дней) ==="
[
  { ticker: 'VTBR', lot: 1,  impulse: 0.50, step: 0.45, tp: 1.00, reverse: false },
  { ticker: 'VTBR', lot: 1,  impulse: 0.45, step: 0.40, tp: 0.90, reverse: true  },
  { ticker: 'SBER', lot: 1,  impulse: 0.50, step: 0.45, tp: 1.00, reverse: false },
  { ticker: 'SBER', lot: 1,  impulse: 0.45, step: 0.40, tp: 0.90, reverse: true  },
  { ticker: 'MAGN', lot: 1,  impulse: 0.50, step: 0.45, tp: 1.00, reverse: false },
  { ticker: 'ALRS', lot: 10, impulse: 0.65, step: 0.45, tp: 1.00, reverse: false },
  { ticker: 'RUAL', lot: 10, impulse: 0.65, step: 0.45, tp: 1.00, reverse: false }
].each do |cfg|
  run_flat_and_hourly_backtest(
    ticker: cfg[:ticker],
    lot_size: cfg[:lot],
    impulse_pct: cfg[:impulse],
    step_range: cfg[:step],
    tp_range: cfg[:tp],
    reverse_dir: cfg[:reverse]
  )
end
