require 'zeitwerk'
require 'csv'
require 'time'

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

V1 = Tinkoff::Public::Invest::Api::Contract::V1
channel = Services::GrpcChannel.new
stub    = V1::MarketDataService::Stub.new(channel.endpoint, channel.credentials)

instrument_uid = ENV.fetch('RM_INVEST_INSTRUMENT_UID')
days_back      = Integer(ARGV[0] || 14)
output_file    = "candles_#{days_back}d.csv"

CSV.open(output_file, 'w') do |csv|
  csv << %w[time open high low close volume]

  # T-Bank API отдаёт 1-минутные свечи порциями максимум по 1 дню за запрос
  days_back.times.reverse_each do |day_offset|
    to_time   = Time.now - (day_offset * 86_400)
    from_time = to_time - 86_400

    req = V1::GetCandlesRequest.new(
      instrument_id: instrument_uid,
      from: Google::Protobuf::Timestamp.new(seconds: from_time.to_i),
      to: Google::Protobuf::Timestamp.new(seconds: to_time.to_i),
      interval: V1::CandleInterval::CANDLE_INTERVAL_1_MIN
    )

    candles = stub.get_candles(req, metadata: channel.metadata).candles
    candles.each do |c|
      next unless c.is_complete
      to_f = ->(q) { q.units.to_f + (q.nano.to_f / 1_000_000_000) }
      csv << [Time.at(c.time.seconds).utc.iso8601, to_f.call(c.open), to_f.call(c.high), to_f.call(c.low), to_f.call(c.close), c.volume]
    end

    sleep 0.2 # соблюдаем лимиты запросов API
  end
end

puts "Выгружено в #{output_file}"
