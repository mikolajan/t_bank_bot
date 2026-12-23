require 'csv'
require 'time'

MSK_OFFSET = 3 * 3600

csv_path = File.expand_path('../tmp/candles_5s_SBER_20d.csv', __dir__)
unless File.exist?(csv_path)
  puts "Файл #{csv_path} не найден. Сначала запустите bin/fetch_candles_20d.rb SBER"
  exit 1
end

# Собираем 5-секундные тики в минутные свечи по дням
candles = []
CSV.foreach(csv_path, headers: true) do |row|
  candles << { time: Time.iso8601(row['time']), price: row['close'].to_f }
end

LOOKBACK_MIN     = 25   # окно анализа: 25 минут
MIN_TOUCHES      = 2    # минимум касаний потолка и пола
MAX_DRIFT_RATIO  = 0.25 # общий сдвиг цены за 25 мин не больше 25% от высоты канала (нет тренда)
MIN_ECONOMIC_PCT = 0.35 # минимальная ширина, чтобы окупить комиссию брокера (0.11% за круг)

minute_bars      = []
current_day      = nil
last_signal_time = nil
found_count      = 0

puts "=== АВТОПОИСК ГОРИЗОНТАЛЬНЫХ КАНАЛОВ ПО SBER ЗА 20 ДНЕЙ (без заданной ширины) ==="
puts format(
  '%-19s | %-5s | %-7s | %-18s | %-8s | %-8s | %s',
  'Время (МСК)', 'Вход', 'Ширина', 'Канал [Пол..Потолок]', 'Цена', 'Цель', 'Что было дальше на графике'
)
puts '-' * 115

candles.each_with_index do |tick, idx|
  now   = tick[:time]
  price = tick[:price]
  msk   = now.getutc + MSK_OFFSET

  day_str = msk.strftime('%Y-%m-%d')
  if day_str != current_day
    current_day = day_str
    minute_bars.clear
  end

  minute_ts = (now.to_i / 60) * 60
  if minute_bars.empty? || minute_bars.last[:ts] != minute_ts
    minute_bars << { ts: minute_ts, open: price, high: price, low: price, close: price }
    minute_bars.shift while minute_bars.size > (LOOKBACK_MIN + 1)
  else
    b = minute_bars.last
    b[:high]  = price if price > b[:high]
    b[:low]   = price if price < b[:low]
    b[:close] = price
  end

  # Берём только закрытые минутные свечи (без текущей формирующейся)
  closed = minute_bars[0...-1]
  next if closed.size < LOOKBACK_MIN

  mins = msk.hour * 60 + msk.min
  next if mins < (10 * 60 + 20) || mins >= (16 * 60 + 15)
  next if last_signal_time && (now - last_signal_time) < 1800

  # 1. Вычисляем фактические границы из самих данных
  floor_price = closed.map { |b| b[:low] }.min
  ceil_price  = closed.map { |b| b[:high] }.max
  span        = ceil_price - floor_price
  next if floor_price <= 0 || span <= 0

  width_pct = (span / floor_price) * 100.0
  next if width_pct < MIN_ECONOMIC_PCT # отсекаем только шум, который меньше комиссии

  # 2. Проверяем отсутствие тренда: цена в начале окна и сейчас почти на одном уровне
  start_price = closed.first[:open]
  net_drift   = (price - start_price).abs
  next if (net_drift / span) > MAX_DRIFT_RATIO

  # 3. Проверяем минимум 2 касания верхней и нижней полок канала
  upper_shelf = ceil_price  - (span * 0.25)
  lower_shelf = floor_price + (span * 0.25)
  top_touches = closed.count { |b| b[:high] >= upper_shelf }
  bot_touches = closed.count { |b| b[:low]  <= lower_shelf }
  next if top_touches < MIN_TOUCHES || bot_touches < MIN_TOUCHES

  # 4. Ждём подхода текущей цены к полу или потолку (в пределах 10% от высоты канала)
  edge_zone = span * 0.10
  direction = if (price - floor_price).abs <= edge_zone && price >= (floor_price - edge_zone)
                :long
              elsif (ceil_price - price).abs <= edge_zone && price <= (ceil_price + edge_zone)
                :short
              end
  next unless direction

  last_signal_time = now
  found_count += 1

  # Динамическая цель (75% высоты найденного канала) и стоп (35% высоты за стенку)
  sign         = direction == :long ? 1 : -1
  tp_pct       = (width_pct * 0.75).round(2)
  st_pct       = (width_pct * 0.35).round(2)
  target_price = (price * (1.0 + sign * tp_pct / 100.0)).round(2)

  outcome = '⏳ Не дошла до конца дня'
  ((idx + 1)...candles.size).each do |future_idx|
    f_bar = candles[future_idx]
    f_msk = f_bar[:time].getutc + MSK_OFFSET
    break if f_msk.strftime('%Y-%m-%d') != day_str
    break if (f_msk.hour * 60 + f_msk.min) >= (18 * 60 + 35)

    pnl_pct = sign * ((f_bar[:price] - price) / price) * 100.0
    if pnl_pct >= tp_pct
      mins_taken = ((f_bar[:time] - now) / 60.0).round
      outcome = "✅ ОТСКОК (+#{tp_pct}%) за #{mins_taken} мин (#{f_msk.strftime('%H:%M')})"
      break
    elsif pnl_pct <= -st_pct
      mins_taken = ((f_bar[:time] - now) / 60.0).round
      outcome = "❌ ПРОБОЙ (-#{st_pct}%) за #{mins_taken} мин (#{f_msk.strftime('%H:%M')})"
      break
    end
  end

  puts format(
    '%-19s | %-5s | %6.2f%% | [%-7.2f..%-7.2f] | %8.2f | %8.2f | %s',
    msk.strftime('%Y-%m-%d %H:%M:%S'),
    direction.to_s.upcase,
    width_pct,
    floor_price,
    ceil_price,
    price,
    target_price,
    outcome
  )
end

puts '-' * 115
puts "Всего найдено естественных каналов по SBER: #{found_count}"
