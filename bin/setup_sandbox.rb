require 'zeitwerk'
require 'securerandom'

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

Log = Support::Logger.logger
Object.include(Support::I18nContext)

V1 = Tinkoff::Public::Invest::Api::Contract::V1
channel = Services::GrpcChannel.new

# 1. Получаем или открываем счет через SandboxService
sandbox_stub = V1::SandboxService::Stub.new(channel.endpoint, channel.credentials)
accounts     = sandbox_stub.get_sandbox_accounts(V1::GetAccountsRequest.new, metadata: channel.metadata).accounts

account_id = if accounts.empty?
               res = sandbox_stub.open_sandbox_account(V1::OpenSandboxAccountRequest.new, metadata: channel.metadata)
               puts "Открыт новый счет в песочнице: #{res.account_id}"
               res.account_id
             else
               puts "Используем существующий счет: #{accounts.first.id}"
               accounts.first.id
             end

# 2. Пополняем счет на 5 000 RUB
sandbox_stub.sandbox_pay_in(
  V1::SandboxPayInRequest.new(
    account_id: account_id,
    amount: V1::MoneyValue.new(currency: 'rub', units: 5_000, nano: 0)
  ),
  metadata: channel.metadata
)
puts 'Счет пополнен на 5 000 RUB.'

# 3. Находим ВТБ (VTBR) на основной секции TQBR
instruments_service = V1::Client::InstrumentsService.new(channel)
orders_service      = V1::Client::OrdersService.new(channel)

vtbr = instruments_service.find_instrument(query: 'VTBR', instrument_kind: V1::InstrumentType::INSTRUMENT_TYPE_SHARE)
                          .instruments.find { |i| i.ticker == 'VTBR' && i.class_code == 'TQBR' }

raise 'Инструмент VTBR (TQBR) не найден!' unless vtbr
puts "Найден инструмент: #{vtbr.name} (#{vtbr.ticker}), UID: #{vtbr.uid}, лот: #{vtbr.lot}"

# 4. Продаем 1 лот по рынку
sell_res = orders_service.sell_market(account_id: account_id, instrument_id: vtbr.uid, quantity: 1)
puts "[SELL] Продан 1 лот VTBR | order_id: #{sell_res.order_id} | статус: #{sell_res.execution_report_status}"

# 5. Ждем 3 секунды
puts 'Ждем 3 секунды...'
sleep 3

# 5. Покупаем 1 лот по рынку
buy_res = orders_service.buy_market(account_id: account_id, instrument_id: vtbr.uid, quantity: 1)
puts "[BUY] Куплен 1 лот VTBR | order_id: #{buy_res.order_id} | статус: #{buy_res.execution_report_status}"
