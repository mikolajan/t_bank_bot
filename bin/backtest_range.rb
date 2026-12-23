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

COMMISSION_RATE = 0.00055
MSK_OFFSET      = 3 * 3600

MockInstrument = Struct.new(:uid, :ticker, :lot, keyword_init: true)

class SimulatedStrategy
  attr_reader :gross_pnl, :commission, :trades_count, :reversals, :cycles_done, :emergency_stops

  def initialize(options:, lot_size:)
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

class RangeTestSchedule < Strategies::ReverseMartingale::Schedule
  def mode(now = Time.now)
    msk = now.getutc + MSK_OFFSET
    return :closed if msk.saturday? || msk.sunday?

    mins = msk.hour * 60 + msk.min
    return :closed      if mins < (10 * 60 + 20) || mins >= (18 * 60 + 35)
    return :open_new    if mins < (16 * 60 + 15)
    return :finish_only if mins < (18 * 60 + 0)

    :soft_exit
  end
end

def run_range_backtest(ticker:, lot_size:, min_w:, max_w:, max_lots:)
  csv_path = File.expand_path("../tmp/candles_5s_#{ticker}_20d.csv", __dir__)
  return 0.0 unless File.exist?(csv_path)

  instrument        = MockInstrument.new(uid: "uid-#{ticker.downcase}", ticker: ticker, lot: lot_size)
  active_strategies = []
  all_created       = []
  schedule          = RangeTestSchedule.new
  current_day       = nil

  Orchestration::PriceHistory.reset!

  orchestrator = Orchestration::Orchestrator.new(
    channel: nil,
    active_strategies: active_strategies,
    max_total_strategies: 10,
    max_per_slot: 1,
    min_price_diff_pct: 0.35,
    cooldown_sec: 1200,
    schedule: schedule
  )

  factory = SimulatedStrategyFactory.new(
    lot_size: lot_size,
    on_created: ->(s) { all_created << s }
  )

  detector = Orchestration::Detectors::Range.new(
    orchestrator: orchestrator,
    instruments: [instrument],
    lookback_bars: 25,
    min_width_pct: min_w,
    max_width_pct: max_w,
    edge_buffer_pct: 0.08,
    min_touches: 2,
    max_lots: max_lots,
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
      signal[:strategy_class] = factory
      created = orchestrator.on_signal(signal, now)
      created&.on_tick(price, mode)
    end
  end

  gross = all_created.sum(&:gross_pnl)
  comm  = all_created.sum(&:commission)
  net   = gross - comm

  puts format(
    '%-6s | Запусков: %2d | Циклов: %2d | Перев.: %2d | Стопов: %2d | Валовый: %+7.2f₽ | Ком.: %6.2f₽ | Чистый: %+7.2f₽',
    ticker, all_created.size, all_created.sum(&:cycles_done), all_created.sum(&:reversals),
    all_created.sum(&:emergency_stops), gross, comm, net
  )
  net
end

[
  { name: '1. Канал 0.60..1.20% | max_lots: 4', min_w: 0.60, max_w: 1.20, max_lots: 4 },
  { name: '2. Канал 0.70..1.35% | max_lots: 2', min_w: 0.70, max_w: 1.35, max_lots: 2 }
].each do |cfg|
  puts "\n=== ДЕТЕКТОР КАНАЛА: #{cfg[:name]} (10:20 - 16:15 МСК, 20 дней) ==="
  total = 0.0
  { 'VTBR' => 1, 'SBER' => 1, 'MAGN' => 1, 'ALRS' => 10, 'RUAL' => 10 }.each do |ticker, lot|
    total += run_range_backtest(ticker: ticker, lot_size: lot, min_w: cfg[:min_w], max_w: cfg[:max_w], max_lots: cfg[:max_lots])
  end
  puts format('ИТОГО ПО ПОРТФЕЛЮ: %+8.2f₽', total)
end
