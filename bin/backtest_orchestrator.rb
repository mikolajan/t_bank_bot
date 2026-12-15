require 'csv'
require 'time'

COMMISSION_RATE = 0.00055 # 0.055% на сторону (тариф Инвестор + биржа)
MSK_OFFSET      = 3 * 3600

class ImpulseDetector
  def initialize(threshold_pct: 0.25, window_sec: 600)
    @threshold_ratio = threshold_pct / 100.0
    @window_sec      = window_sec
    @history         = [] # массив [ts, price]
  end

  def push_and_check(ts, price)
    @history << [ts, price]
    cutoff = ts - @window_sec
    @history.shift while @history.size > 1 && @history.first[0] < cutoff

    return nil if @history.size < 2

    oldest_ts, oldest_price = @history.first
    return nil if (ts - oldest_ts) < (@window_sec * 0.5) # ждем хотя бы половину окна накопления

    change = (price - oldest_price) / oldest_price
    if change >= @threshold_ratio
      :long
    elsif change <= -@threshold_ratio
      :short
    end
  end

  def reset!
    @history.clear
  end
end

class SimulatedStrategy
  attr_reader :stopped, :gross_pnl, :commission, :trades_count, :reversals, :cycles_done, :emergency_stops

  def initialize(direction:, lot_size:, step_pct:, tp_pct:, max_lots: 4, max_cycles: 1)
    @lot_size        = lot_size
    @step_ratio      = step_pct / 100.0
    @tp_ratio        = tp_pct / 100.0
    @max_lots        = max_lots
    @max_cycles      = max_cycles
    @lots            = 0
    @entry_price     = nil
    @stopped         = false
    @gross_pnl       = 0.0
    @commission      = 0.0
    @trades_count    = 0
    @reversals       = 0
    @cycles_done     = 0
    @emergency_stops = 0
    @initial_sign    = direction == :long ? 1 : -1
  end

  def net_pnl
    @gross_pnl - @commission
  end

  def on_tick(price, session_mode)
    return if @stopped

    # 1. Закрытие перед клирингом (18:35 МСК)
    if session_mode == :closed
      close_to_zero!(price) unless @lots.zero?
      @stopped = true
      return
    end

    # 2. Первый вход сразу при запуске от оркестратора
    if @lots.zero?
      return unless session_mode == :open_new

      execute_trade(target_lots: @initial_sign, price: price)
      return
    end

    sign = @lots.positive? ? 1 : -1
    pnl_ratio = sign * (price - @entry_price) / @entry_price

    # 3. Мягкий выход в конце дня (после 18:00 МСК)
    if session_mode == :soft_exit && pnl_ratio >= 0.0005
      @cycles_done += 1
      close_to_zero!(price)
      @stopped = true
      return
    end

    # 4. Тейк-профит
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

    # 5. Переворот или аварийный стоп по лимиту лотов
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

    # Фиксация PnL по закрываемой части позиции
    if @lots != 0 && ((@lots > 0 && delta < 0) || (@lots < 0 && delta > 0))
      closed_lots  = [@lots.abs, delta.abs].min
      sign         = @lots.positive? ? 1 : -1
      @gross_pnl  += sign * (price - @entry_price) * closed_lots * @lot_size
    end

    @lots        = target_lots
    @entry_price = @lots.zero? ? nil : price
  end
end

def session_mode_for(ts)
  msk = Time.at(ts).utc + MSK_OFFSET
  return :closed if msk.saturday? || msk.sunday?

  mins = msk.hour * 60 + msk.min
  return :closed      if mins < (10 * 60 + 5) || mins >= (18 * 60 + 35)
  return :open_new    if mins < (17 * 60 + 0)
  return :finish_only if mins < (18 * 60 + 0)

  :soft_exit
end

def run_orchestrator_backtest(csv_path:, ticker:, lot_size:, step_pct:, tp_pct:, impulse_pct: 0.25, window_sec: 600, cooldown_sec: 900, max_cycles: 1)
  unless File.exist?(csv_path)
    puts "Файл не найден: #{csv_path}"
    return
  end

  detector         = ImpulseDetector.new(threshold_pct: impulse_pct, window_sec: window_sec)
  active_strategy  = nil
  last_stopped_ts  = nil
  current_day      = nil

  launches         = 0
  total_cycles     = 0
  total_trades     = 0
  total_reversals  = 0
  total_stops      = 0
  total_gross      = 0.0
  total_comm       = 0.0
  equity_curve     = [0.0]

  CSV.foreach(csv_path, headers: true) do |row|
    ts    = Time.iso8601(row['time']).to_i
    price = row['close'].to_f
    mode  = session_mode_for(ts)

    day_str = (Time.at(ts).utc + MSK_OFFSET).strftime('%Y-%m-%d')
    if day_str != current_day
      current_day     = day_str
      last_stopped_ts = nil
      detector.reset!
    end

    # Если есть активная стратегия — передаем тик ей
    if active_strategy
      active_strategy.on_tick(price, mode)
      if active_strategy.stopped
        launches        += 1
        total_cycles    += active_strategy.cycles_done
        total_trades    += active_strategy.trades_count
        total_reversals += active_strategy.reversals
        total_stops     += active_strategy.emergency_stops
        total_gross     += active_strategy.gross_pnl
        total_comm      += active_strategy.commission
        equity_curve << (equity_curve.last + active_strategy.net_pnl)

        active_strategy = nil
        last_stopped_ts = ts
        detector.reset!
      end
      next
    end

    # Если активной стратегии нет — оркестратор ищет новый импульс
    next unless mode == :open_new
    next if last_stopped_ts && (ts - last_stopped_ts) < cooldown_sec

    signal_dir = detector.push_and_check(ts, price)
    if signal_dir
      active_strategy = SimulatedStrategy.new(
        direction: signal_dir,
        lot_size: lot_size,
        step_pct: step_pct,
        tp_pct: tp_pct,
        max_lots: 4,
        max_cycles: max_cycles
      )
      active_strategy.on_tick(price, mode)
    end
  end

  # Считаем максимальную просадку по кривой капитала
  peak = 0.0
  max_dd = 0.0
  equity_curve.each do |eq|
    peak = eq if eq > peak
    dd = peak - eq
    max_dd = dd if dd > max_dd
  end

  net_pnl = total_gross - total_comm
  puts format(
    '%-6s | Сетка: %.2f%%/%.2f%% | Запусков: %2d | Циклов: %2d | Перев.: %2d | Стопов: %d | Валовый: %+7.2f₽ | Ком.: %5.2f₽ | Чистый: %+7.2f₽ | Просадка: -%5.2f₽',
    ticker, step_pct, tp_pct, launches, total_cycles, total_reversals, total_stops, total_gross, total_comm, net_pnl, max_dd
  )
end
puts "=== БЭКТЕСТ ОРКЕСТРАТОРА: SBER (Импульс: 0.25% за 10 мин | Кулдаун: 15 мин | MAX_LOTS: 4 | MAX_CYCLES: 1) ==="
[
  [0.20, 0.45],
  [0.30, 0.70],
  [0.45, 1.00],
  [0.50, 1.10],
  [0.60, 1.30],
  [0.70, 1.50]
].each do |step, tp|
  run_orchestrator_backtest(
    csv_path: 'tmp/candles_5s_SBER_10d.csv',
    ticker: 'SBER',
    lot_size: 1,
    step_pct: step,
    tp_pct: tp,
    impulse_pct: 0.25
  )
end

puts "\n=== БЭКТЕСТ ОРКЕСТРАТОРА: VTBR (Импульс: 0.35% за 10 мин | Кулдаун: 15 мин | MAX_LOTS: 4 | MAX_CYCLES: 1) ==="
[
  [0.20, 0.45],
  [0.30, 0.70],
  [0.45, 1.00],
  [0.50, 1.10],
  [0.60, 1.30],
  [0.70, 1.50]
].each do |step, tp|
  run_orchestrator_backtest(
    csv_path: 'tmp/candles_5s_VTBR_10d.csv',
    ticker: 'VTBR',
    lot_size: 1,
    step_pct: step,
    tp_pct: tp,
    impulse_pct: 0.35
  )
end
