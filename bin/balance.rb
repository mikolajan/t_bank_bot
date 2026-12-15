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

V1         = Tinkoff::Public::Invest::Api::Contract::V1
channel    = Services::GrpcChannel.new
ops_srv    = V1::OperationsService::Stub.new(channel.endpoint, channel.credentials)
inst_srv   = V1::InstrumentsService::Stub.new(channel.endpoint, channel.credentials)
account_id = ENV.fetch('RM_INVEST_ACCOUNT_ID')

to_f = ->(m) { m ? (m.units.to_f + m.nano.to_f / 1_000_000_000) : 0.0 }

portfolio = ops_srv.get_portfolio(V1::PortfolioRequest.new(account_id: account_id), metadata: channel.metadata)
positions = ops_srv.get_positions(V1::PositionsRequest.new(account_id: account_id), metadata: channel.metadata)

rub_cash = positions.money.find { |m| m.currency.downcase == 'rub' }

puts format('Счет:            %s', account_id)
puts format('Общий портфель:  %.2f RUB', to_f.call(portfolio.total_amount_portfolio))
puts format('Свободные рубли: %.2f RUB', to_f.call(rub_cash))

open_securities = positions.securities.reject { |s| s.balance.zero? }
if open_securities.empty?
  puts 'Открытых позиций по бумагам нет.'
else
  puts "\nОткрытые позиции:"
  open_securities.each do |s|
    inst = inst_srv.get_instrument_by(
      V1::InstrumentRequest.new(id_type: :INSTRUMENT_ID_TYPE_UID, id: s.instrument_uid),
      metadata: channel.metadata
    ).instrument
    puts format('  %-6s | %+d шт. (%+d лот.)', inst.ticker, s.balance, s.balance / [inst.lot, 1].max)
  end
end
