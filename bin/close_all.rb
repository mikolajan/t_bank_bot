# docker compose run --rm trading_bot bundle exec ruby bin/close_all.rb

require 'zeitwerk'
require 'json'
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

Log = Support::Logger.logger unless defined?(Log)

V1             = Tinkoff::Public::Invest::Api::Contract::V1
channel        = Services::GrpcChannel.new
users_srv      = V1::UsersService::Stub.new(channel.endpoint, channel.credentials)
orders_srv     = V1::OrdersService::Stub.new(channel.endpoint, channel.credentials)
operations_srv = V1::OperationsService::Stub.new(channel.endpoint, channel.credentials)
inst_srv       = V1::InstrumentsService::Stub.new(channel.endpoint, channel.credentials)

account_id = ENV.fetch('RM_INVEST_ACCOUNT_ID')
puts "=== ЭКСТРЕННОЕ ЗАКРЫТИЕ ВСЕХ ПОЗИЦИЙ И СТРАТЕГИЙ (Счет: #{account_id}) ==="

# 1. Отменяем все активные заявки на счете
active_orders = orders_srv.get_orders(V1::GetOrdersRequest.new(account_id: account_id), metadata: channel.metadata).orders
active_orders.each do |ord|
  orders_srv.cancel_order(V1::CancelOrderRequest.new(account_id: account_id, order_id: ord.order_id), metadata: channel.metadata)
  puts "Отменена активная заявка: #{ord.order_id}"
end

# 2. Закрываем все открытые позиции по акциям в 0
positions = operations_srv.get_positions(V1::PositionsRequest.new(account_id: account_id), metadata: channel.metadata).securities
if positions.empty?
  puts 'Открытых позиций на счете нет.'
else
  positions.each do |pos|
    next if pos.balance.zero?

    inst = inst_srv.get_instrument_by(
      V1::InstrumentRequest.new(id_type: :INSTRUMENT_ID_TYPE_UID, id: pos.instrument_uid),
      metadata: channel.metadata
    ).instrument

    lots      = pos.balance.abs / [inst.lot, 1].max
    direction = pos.balance.positive? ? :ORDER_DIRECTION_SELL : :ORDER_DIRECTION_BUY

    puts "Закрываем #{inst.ticker}: #{pos.balance.positive? ? 'LONG' : 'SHORT'} #{lots} лот(ов) -> #{direction}"

    orders_srv.post_order(
      V1::PostOrderRequest.new(
        account_id: account_id,
        instrument_id: inst.uid,
        quantity: lots,
        direction: direction,
        order_type: :ORDER_TYPE_MARKET,
        order_id: SecureRandom.uuid
      ),
      metadata: channel.metadata
    )
  end
end

# 3. Переводим все активные файлы состояний в stopped и архивируем их
orders_client = V1::Client::OrdersService.new(channel)
Dir.glob(File.join(Services::StateStorage::DEFAULT_DIR, '*.jsonl')).sort.each do |file_path|
  last_line = File.readlines(file_path, chomp: true).reject(&:empty?).last
  next unless last_line

  record = JSON.parse(last_line, symbolize_names: true)
  unless record[:status].to_s == 'stopped'
    stopped_record = record.merge(status: 'stopped', lots: 0, entry_price: nil, updated_at: Time.now.iso8601)
    File.open(file_path, 'a') { |f| f.puts(stopped_record.to_json) }
  end

  Services::StateArchiver.call(file_path, orders_service: orders_client)
end

sleep 2
portfolio = operations_srv.get_portfolio(V1::PortfolioRequest.new(account_id: account_id), metadata: channel.metadata).total_amount_portfolio
balance   = portfolio.units.to_f + (portfolio.nano.to_f / 1_000_000_000)
puts format('=== ГОТОВО. Итоговый баланс портфеля: %.2f RUB ===', balance)
