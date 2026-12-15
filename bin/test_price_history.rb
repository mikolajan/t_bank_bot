# docker compose run --rm trading_bot bundle exec ruby bin/test_price_history.rb

require 'zeitwerk'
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

Log      = Support::Logger.logger
channel  = Services::GrpcChannel.new
md_srv   = Tinkoff::Public::Invest::Api::Contract::V1::Client::MarketDataService.new(channel)
sber_uid = ARGV[0] || 'e6123145-9665-43e0-8413-cd61b8aa9b13'
test_now = ARGV[1] ? Time.iso8601(ARGV[1]) : Time.iso8601('2026-12-15T18:30:00+03:00')

Orchestration::PriceHistory.warmup(uids: [sber_uid], market_data_service: md_srv, now: test_now)

closed = Orchestration::PriceHistory.closed_bars(sber_uid, count: 10)
puts "\n=== Последние 10 закрытых минутных свечей (#{sber_uid}) ==="
closed.each do |b|
  t_str = (Time.at(b.minute_ts).utc + 3 * 3600).strftime('%H:%M')
  puts format('%s | O: %7.2f | H: %7.2f | L: %7.2f | C: %7.2f', t_str, b.open, b.high, b.low, b.close)
end

ticks = Orchestration::PriceHistory.ticks(sber_uid, now: test_now)
puts "\nТочек в ticks (за 10 мин): #{ticks.size}"
puts "Последняя цена (last_price): #{Orchestration::PriceHistory.last_price(sber_uid)}"
