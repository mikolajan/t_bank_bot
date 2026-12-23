ENV['APP_ENV'] = 'test'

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

COMMISSION_ROUND_TRIP_PCT = 0.11 # 0.055% вход + 0.055% выход
MSK_OFFSET                = 3 * 3600

MockInstrument = Struct.new(:uid, :ticker, :lot, keyword_init: true)

class InMemoryRange < Orchestration::Detectors::Range
  attr_reader :results

  def initialize(**kwargs)
    super
    @results = []
  end

  def flush_eod!(now)
    flush_expired_channels(now, force_eod: true)
  end

  private

  def write_event(payload)
    @results << payload if payload[:event] == 'resolved'
  end
end

INSTRUMENTS = [
  MockInstrument.new(uid: 'uid-sber', ticker: 'SBER', lot: 1),
  MockInstrument.new(uid: 'uid-alrs', ticker: 'ALRS', lot: 10),
  MockInstrument.new(uid: 'uid-rual', ticker: 'RUAL', lot: 10)
].freeze

Orchestration::PriceHistory.reset!
orchestrator_stub = Object.new
all_results       = []

INSTRUMENTS.each do |inst|
  csv_path = File.expand_path("../tmp/candles_1m_#{inst.ticker}_30d.csv", __dir__)
  unless File.exist?(csv_path)
    puts "Файл #{csv_path} не найден. Сначала запустите bin/fetch_candles_1m.rb"
    exit 1
  end

  range_detector = InMemoryRange.new(orchestrator: orchestrator_stub, instrument: inst, shadow_only: true)
  current_day    = nil
  last_time      = nil

  CSV.foreach(csv_path, headers: true) do |row|
    bar_time = Time.iso8601(row['time'])
    msk      = bar_time.getutc + MSK_OFFSET
    day_str  = msk.strftime('%Y-%m-%d')

    if day_str != current_day
      range_detector.flush_eod!(last_time) if current_day && last_time
      current_day = day_str
      Orchestration::PriceHistory.reset!(inst.uid)
    end

    points = [
      [bar_time,      row['open'].to_f],
      [bar_time + 15, row['low'].to_f],
      [bar_time + 30, row['high'].to_f],
      [bar_time + 45, row['close'].to_f]
    ]

    points.each do |ts, price|
      last_time = ts
      Orchestration::PriceHistory.record_tick(inst.uid, price, ts)
      range_detector.send(:evaluate, inst, price, ts)
    end
  end

  range_detector.flush_eod!(last_time) if last_time
  all_results.concat(range_detector.results)
end

puts "\n=== ДЕТЕКТОР ГОРИЗОНТАЛЬНЫХ КАНАЛОВ (Detectors::Range) НА 1-МИНУТНЫХ СВЕЧАХ ЗА 30 ДНЕЙ ==="
puts format(
  '%-6s | %-8s | %-8s | %-8s | %-8s | %-10s | %-10s | %-10s',
  'Тикер', 'Каналов', 'Отскок', 'Пробой', 'Вечер', 'Ср.ширина', 'Валовый %', 'Чистый %'
)
puts '-' * 90

all_results.group_by { |r| r[:ticker] }.sort.each do |ticker, list|
  bounces   = list.count { |r| r[:outcome] == 'bounce' }
  breakouts = list.count { |r| r[:outcome] == 'breakout' }
  expired   = list.count { |r| r[:outcome] == 'expired' }
  avg_w     = list.sum { |r| r[:width_pct].to_f } / list.size
  gross     = list.sum { |r| r[:result_pct].to_f }
  net       = gross - (list.size * COMMISSION_ROUND_TRIP_PCT)

  puts format(
    '%-6s | %8d | %8d | %8d | %8d | %9.2f%% | %+9.2f%% | %+9.2f%%',
    ticker, list.size, bounces, breakouts, expired, avg_w, gross, net
  )
end
