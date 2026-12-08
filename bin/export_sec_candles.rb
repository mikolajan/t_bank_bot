require 'zeitwerk'
require 'csv'
require 'time'
require 'fileutils'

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

V1         = Tinkoff::Public::Invest::Api::Contract::V1
channel    = Services::GrpcChannel.new
md_stub    = V1::MarketDataService::Stub.new(channel.endpoint, channel.credentials)
inst_stub  = V1::InstrumentsService::Stub.new(channel.endpoint, channel.credentials)
MSK_OFFSET = 3 * 3600

days_back = Integer(ARGV[0] || 10)
ticker    = ARGV[1]&.strip&.upcase

if ticker && !ticker.empty?
  resp = inst_stub.find_instrument(
    V1::FindInstrumentRequest.new(query: ticker, instrument_kind: :INSTRUMENT_TYPE_SHARE, api_trade_available_flag: true),
    metadata: channel.metadata
  )
  share = resp.instruments.find { |i| i.ticker.upcase == ticker && i.class_code == 'TQBR' } || resp.instruments.first
  raise "Инструмент #{ticker} не найден" unless share

  instrument_uid = share.uid
  file_label     = share.ticker
else
  instrument_uid = ENV.fetch('RM_INVEST_INSTRUMENT_UID')
  file_label     = 'default'
end

FileUtils.mkdir_p('tmp')
output_file = File.join('tmp', "candles_5s_#{file_label}_#{days_back}d.csv")

to_f = ->(q) { q.units.to_f + (q.nano.to_f / 1_000_000_000) }

puts "Выгружаем #{file_label} (UID: #{instrument_uid}) за #{days_back} дн. в #{output_file}..."

CSV.open(output_file, 'w') do |csv|
  csv << %w[time open high low close volume]

  (1..days_back).to_a.reverse_each do |day_offset|
    day_msk = (Time.now.getutc + MSK_OFFSET) - (day_offset * 86_400)
    next if day_msk.saturday? || day_msk.sunday?

    date_str          = day_msk.strftime('%Y-%m-%d')
    session_start_utc = Time.iso8601("#{date_str}T07:05:00Z")
    session_end_utc   = Time.iso8601("#{date_str}T15:35:00Z")

    chunk_from = session_start_utc
    day_count  = 0

    while chunk_from < session_end_utc
      chunk_to = [chunk_from + 1800, session_end_utc].min

      req = V1::GetCandlesRequest.new(
        instrument_id: instrument_uid,
        from: Google::Protobuf::Timestamp.new(seconds: chunk_from.to_i),
        to: Google::Protobuf::Timestamp.new(seconds: chunk_to.to_i),
        interval: V1::CandleInterval::CANDLE_INTERVAL_5_SEC
      )

      candles = md_stub.get_candles(req, metadata: channel.metadata).candles
      candles.each do |c|
        next unless c.is_complete
        csv << [Time.at(c.time.seconds).utc.iso8601, to_f.call(c.open), to_f.call(c.high), to_f.call(c.low), to_f.call(c.close), c.volume]
        day_count += 1
      end

      chunk_from = chunk_to
      sleep 0.15
    end

    puts "#{date_str}: выгружено #{day_count} 5-сек. свечей"
  end
end

puts "Готово! Сохранено в #{output_file}"
