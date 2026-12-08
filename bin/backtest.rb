require 'csv'
require 'time'

FILE_PATH   = ARGV[0] || 'tmp/candles_5s_SBER_10d.csv'
FEE_RATE    = Float(ARGV[1] || 0.05) / 100.0
MAX_LOTS    = Integer(ARGV[2] || 32)
IMPULSE_PCT = Float(ARGV[3] || 0.25) # порог импульса для входа (%)
WINDOW_SEC  = Integer(ARGV[4] || 600) # окно наблюдения в секундах (600 сек = 10 мин)
MSK_OFFSET  = 3 * 3600

START_NEW_CYCLE_MIN = 10 * 60 + 5   # 10:05 МСК — старт наблюдения
STOP_NEW_CYCLE_MIN  = 17 * 60 + 0   # 17:00 МСК — перестаем открывать новые циклы
SOFT_EXIT_MIN       = 18 * 60 + 0   # 18:00 МСК — мягкий выход при net_cycle_pnl >= 0
FORCE_CLOSE_MIN     = 18 * 60 + 35  # 18:35 МСК — принудительное закрытие перед клирингом

days = Hash.new { |h, k| h[k] = [] }

CSV.foreach(FILE_PATH, headers: true) do |row|
  msk = Time.iso8601(row['time']).getutc + MSK_OFFSET
  next if msk.saturday? || msk.sunday?

  mins = msk.hour * 60 + msk.min
  next if mins < START_NEW_CYCLE_MIN || mins > FORCE_CLOSE_MIN

  day_key = msk.strftime('%Y-%m-%d')
  days[day_key] << {
    time: msk,
    mins: mins,
    open: row['open'].to_f,
    high: row['high'].to_f,
    low:  row['low'].to_f,
    close: row['close'].to_f
  }
end

sorted_days = days.keys.sort
puts "Файл: #{FILE_PATH} | Дней: #{sorted_days.size} (пн-пт, 10:05 - 18:35 МСК)"
puts "Комиссия: #{(FEE_RATE * 100).round(3)}% | Макс. лотов: #{MAX_LOTS} | Фильтр входа: импульс #{IMPULSE_PCT}% за #{WINDOW_SEC / 60} мин.\n\n"

def simulate_momentum_intraday(days_map, sorted_days, rev_pct:, tp_pct:, impulse_pct:, window_sec:, max_lots:, fee_rate:)
  rev_ratio     = rev_pct / 100.0
  tp_ratio      = tp_pct / 100.0
  impulse_ratio = impulse_pct / 100.0

  running_pnl  = 0.0
  max_dd       = 0.0
  entries      = 0
  tp_hits      = 0
  soft_hits    = 0
  max_lot_hits = 0
  eod_closes   = 0

  sorted_days.each do |day|
    candles = days_map[day]
    next if candles.empty?

    lots        = 0
    entry_price = 0.0
    cycle_pnl   = 0.0
    window      = [] # массив [time, low, high] для скользящего окна в FLAT

    candles.each_with_index do |c, idx|
      is_last_bar  = (idx == candles.size - 1) || (c[:mins] >= FORCE_CLOSE_MIN)
      can_open_new = c[:mins] >= START_NEW_CYCLE_MIN && c[:mins] < STOP_NEW_CYCLE_MIN
      is_soft_exit = c[:mins] >= SOFT_EXIT_MIN

      # Режим наблюдателя (FLAT): собираем историю за window_sec и ищем пробой/импульс
      if lots.zero?
        window << [c[:time], c[:low], c[:high]]
        cutoff = c[:time] - window_sec
        window.shift while !window.empty? && window.first[0] < cutoff

        next unless can_open_new && !is_last_bar && window.size >= 2

        win_low  = window.map { |w| w[1] }.min
        win_high = window.map { |w| w[2] }.max

        # Проверяем импульс вверх (пробой от минимума окна на +impulse_pct) или вниз
        up_move   = (c[:high] - win_low) / win_low
        down_move = (win_high - c[:low]) / win_high

        if up_move >= impulse_ratio && up_move >= down_move
          trigger_price = (win_low * (1.0 + impulse_ratio)).round(4)
          trigger_price = c[:close] if trigger_price < c[:low] || trigger_price > c[:high]

          lots         = 1
          entry_price  = trigger_price
          fee          = entry_price * fee_rate
          running_pnl -= fee
          cycle_pnl    = -fee
          entries     += 1
          window.clear
        elsif down_move >= impulse_ratio
          trigger_price = (win_high * (1.0 - impulse_ratio)).round(4)
          trigger_price = c[:close] if trigger_price < c[:low] || trigger_price > c[:high]

          lots         = -1
          entry_price  = trigger_price
          fee          = entry_price * fee_rate
          running_pnl -= fee
          cycle_pnl    = -fee
          entries     += 1
          window.clear
        end

        next
      end

      # Сопровождение открытой позиции
      ticks = lots.positive? ? [c[:low], c[:high], c[:close]] : [c[:high], c[:low], c[:close]]

      ticks.each do |price|
        break if lots.zero?

        sign          = lots.positive? ? 1 : -1
        pnl_ratio     = sign * (price - entry_price) / entry_price
        close_fee     = lots.abs * price * fee_rate
        net_cycle_pnl = cycle_pnl + lots * (price - entry_price) - close_fee

        # 1. Штатный тейк-профит -> выходим в 0 (FLAT) и снова ждем новый импульс
        if pnl_ratio >= tp_ratio
          running_pnl += lots * (price - entry_price) - close_fee
          lots        = 0
          entry_price = 0.0
          cycle_pnl   = 0.0
          tp_hits    += 1
        # 2. Мягкий вечерний выход после 18:00 МСК при выходе серии в безубыток
        elsif is_soft_exit && net_cycle_pnl >= 0
          running_pnl += lots * (price - entry_price) - close_fee
          lots        = 0
          entry_price = 0.0
          cycle_pnl   = 0.0
          soft_hits  += 1
        # 3. Стоп-переворот с удвоением
        elsif pnl_ratio <= -rev_ratio
          next_abs = lots.abs * 2

          if next_abs > max_lots
            running_pnl  += lots * (price - entry_price) - close_fee
            lots          = 0
            entry_price   = 0.0
            cycle_pnl     = 0.0
            max_lot_hits += 1
          else
            target_lots  = -sign * next_abs
            delta        = target_lots - lots
            trade_pnl    = lots * (price - entry_price) - (delta.abs * price * fee_rate)
            running_pnl += trade_pnl
            cycle_pnl   += trade_pnl

            lots        = target_lots
            entry_price = price
          end
        end

        floating = running_pnl + (lots.zero? ? 0.0 : lots * (price - entry_price))
        max_dd   = floating if floating < max_dd
      end

      # Принудительное закрытие в 18:35 МСК перед вечерним клирингом
      if is_last_bar && !lots.zero?
        close_price  = c[:close]
        running_pnl += lots * (close_price - entry_price) - (lots.abs * close_price * fee_rate)
        lots         = 0
        entry_price  = 0.0
        cycle_pnl    = 0.0
        eod_closes  += 1
        max_dd       = running_pnl if running_pnl < max_dd
      end
    end
  end

  {
    pnl: running_pnl,
    max_dd: max_dd,
    entries: entries,
    tp_hits: tp_hits,
    soft_hits: soft_hits,
    max_hits: max_lot_hits,
    eod_closes: eod_closes
  }
end

grid = [
  [0.20, 0.45],
  [0.25, 0.55],
  [0.30, 0.65],
  [0.35, 0.75],
  [0.40, 0.90],
  [0.45, 1.00],
  [0.50, 1.10]
]

puts format(
  '%-12s | %-9s | %-9s | %-7s | %-6s | %-8s | %-8s | %-8s',
  'Шаг / Тейк', 'Итог PnL', 'Просадка', 'Входов', 'Тейков', 'Мягк.18+', 'Стоп-MAX', 'Закр.18:35'
)
puts '-' * 88

grid.each do |rev, tp|
  res = simulate_momentum_intraday(
    days, sorted_days,
    rev_pct: rev, tp_pct: tp,
    impulse_pct: IMPULSE_PCT, window_sec: WINDOW_SEC,
    max_lots: MAX_LOTS, fee_rate: FEE_RATE
  )

  puts format(
    '%-12s | %+8.2f₽ | %8.2f₽ | %7d | %6d | %8d | %8d | %8d',
    "#{rev}% / #{tp}%", res[:pnl], res[:max_dd], res[:entries], res[:tp_hits], res[:soft_hits], res[:max_hits], res[:eod_closes]
  )
end
