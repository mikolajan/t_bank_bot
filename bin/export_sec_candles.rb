TICKERS       = ARGV.empty? ? %w[VTBR SBER MAGN ALRS RUAL] : ARGV.map(&:upcase)
TRADING_DAYS  = 20
MSK_OFFSET    = 3 * 3600
CHUNK_SECONDS = 2 * 3600 # лимит API для 5-секундных свечей

def trading_dates(count)
  dates = []
  day   = (Time.now.utc + MSK_OFFSET).to_date
  while dates.size < count
    dates << day unless day.saturday? || day.sunday?
    day -= 1
  end
  dates.reverse
end

def q_to_f(q)
  return 0.0 unless q

  q.units.to_f + (q.nano.to_f / 1_000_000_000)
end

FileUtils.mkdir_p(File.expand_path('../tmp', __dir__))
dates = trading_dates(TRADING_DAYS)

TICKERS.each do |ticker|
  instrument = inst_srv.find_instrument(query: ticker, instrument_kind: :INSTRUMENT_TYPE_SHARE)
                       .instruments
                       .find { |i| i.ticker == ticker && i.class_code == 'TQBR' }

  unless instrument
    puts "[#{ticker}] Не найден на площадке TQBR"
    next
  end

  out_path   = File.expand_path("../tmp/candles_5s_#{ticker}_#{TRADING_DAYS}d.csv", __dir__)
  rows_count = 0

  puts "\n=== Выгрузка #{ticker} (UID: #{instrument.uid}, лот: #{instrument.lot}) за #{TRADING_DAYS} рабочих дней ==="

  CSV.open(out_path, 'w') do |csv|
    csv << %w[time open high low close volume]

    dates.each do |date|
      day_start = Time.new(date.year, date.month, date.day, 9, 50, 0, '+03:00')
      day_end   = Time.new(date.year, date.month, date.day, 18, 50, 0, '+03:00')
      cursor    = day_start

      while cursor < day_end
        chunk_to = [cursor + CHUNK_SECONDS, day_end].min
        resp = md_srv.get_candles(
          instrument_id: instrument.uid,
          from: cursor.utc,
          to: chunk_to.utc,
          interval: :CANDLE_INTERVAL_5_SEC
        )

        resp.candles.each do |c|
          next unless c.is_complete

          t_msk = Time.at(c.time.seconds).getlocal('+03:00').iso8601
          csv << [t_msk, q_to_f(c.open), q_to_f(c.high), q_to_f(c.low), q_to_f(c.close), c.volume]
          rows_count += 1
        end

        cursor = chunk_to
        sleep 0.25
      end

      print '.'
    end
  end

  puts "\n[#{ticker}] Готово! Сохранено #{rows_count} свечей -> #{out_path}"
end
