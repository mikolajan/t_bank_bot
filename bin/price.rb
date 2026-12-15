# docker compose run --rm trading_bot bundle exec ruby bin/price.rb GAZP

require 'zeitwerk'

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

DEFAULT_TICKERS = %w[SBER VTBR GAZP AFLT MAGN ALRS RUAL HYDR].freeze
tickers = ARGV.empty? ? DEFAULT_TICKERS : ARGV.map(&:upcase)

channel  = Services::GrpcChannel.new
inst_srv = Tinkoff::Public::Invest::Api::Contract::V1::Client::InstrumentsService.new(channel)
md_srv   = Tinkoff::Public::Invest::Api::Contract::V1::Client::MarketDataService.new(channel)

tickers.each do |ticker|
  found = inst_srv.find_instrument(query: ticker, instrument_kind: :INSTRUMENT_TYPE_SHARE)
                  .instruments
                  .find { |i| i.ticker == ticker && i.class_code == 'TQBR' }

  unless found
    puts format('%-6s | Не найдена на площадке TQBR', ticker)
    next
  end

  resp  = md_srv.get_last_prices(instrument_id: found.uid)
  q     = resp.last_prices.first&.price
  price = q ? (q.units.to_f + q.nano.to_f / 1_000_000_000) : 0.0

  puts format(
    '%-6s | %-36s | Цена: %8.2f RUB | Лот: %4d шт. | 1 лот = %8.2f RUB',
    found.ticker, found.uid, price, found.lot, price * found.lot
  )
end
