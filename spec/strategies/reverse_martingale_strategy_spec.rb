require 'tmpdir'
require 'time'

RSpec.describe Strategies::ReverseMartingaleStrategy do
  let(:v1)          { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel)     { instance_double(GRPC::Core::Channel) }
  let(:account)     { double('Account', id: 'acc-1') }
  let(:instrument)  { double('Instrument', uid: 'uid-vtbr', ticker: 'VTBR', lot: 10) }
  let(:order_proc)  { instance_double(Services::OrderProcessor) }
  let(:money)       { v1::MoneyValue.new(units: 100_000, nano: 0, currency: 'rub') }
  let(:zero_money)  { v1::MoneyValue.new(units: 0, nano: 0, currency: 'rub') }
  let(:portfolio)   { double('Portfolio', total_amount_portfolio: money) }
  let(:order_state) { double('OrderState', executed_commission: zero_money, initial_commission: zero_money) }

  let(:users_srv)       { double('UsersService') }
  let(:instruments_srv) { double('InstrumentsService') }
  let(:orders_srv)      { double('OrdersService', get_order_state: order_state) }
  let(:operations_srv)  { double('OperationsService', get_portfolio: portfolio) }

  subject(:strategy) do
    described_class.new(
      channel,
      account_id: 'acc-1',
      instrument_uid: 'uid-vtbr',
      strategy_id: 'rm_spec_test',
      reverse_step_pct: 0.20,
      take_profit_pct: 0.45,
      max_cycles: 1
    )
  end

  def build_order_trades(order_id:, price:, qty:)
    units = price.to_i
    nano  = ((price - units) * 1_000_000_000).round
    v1::OrderTrades.new(
      order_id: order_id,
      trades: [
        v1::OrderTrade.new(
          quantity: qty,
          price: v1::Quotation.new(units: units, nano: nano)
        )
      ]
    )
  end

  around do |example|
    Dir.mktmpdir do |tmp_dir|
      @tmp_dir = tmp_dir
      example.run
    end
  end

  before do
    storage = Services::StateStorage.new(
      account_id: 'acc-1',
      ticker: 'VTBR',
      strategy_id: 'rm_spec_test',
      dir: @tmp_dir
    )
    allow(Services::StateStorage).to receive(:new).and_return(storage)
    schedule_double = instance_double(Strategies::ReverseMartingale::Schedule, mode: :open_new)
    allow(Strategies::ReverseMartingale::Schedule).to receive(:new).and_return(schedule_double)
    allow(Services::AccountSetup).to receive(:call).and_return(double(account: account))
    allow(Services::InstrumentSetup).to receive(:call).and_return(double(instrument: instrument))
    allow(Services::OrderProcessor).to receive(:new).and_return(order_proc)
    allow(Services::AccountSynchronizer).to receive(:call).and_return([0, nil, 0])

    allow(strategy).to receive(:users_service).and_return(users_srv)
    allow(strategy).to receive(:instruments_service).and_return(instruments_srv)
    allow(strategy).to receive(:orders_service).and_return(orders_srv)
    allow(strategy).to receive(:operations_service).and_return(operations_srv)
    allow(strategy).to receive(:subscribe_to)
    allow(strategy).to receive(:stop)
  end

  describe 'full cycle execution through streams' do
    it 'opens initial order on new price, handles take profit, and stops on max_cycles' do
      strategy.call

      # 1. Первый тик -> выставляет ордер на покупку 1 лота с client_order_id
      expect(order_proc).to receive(:execute)
        .with(hash_including(side: :buy, quantity: 1), order_id: kind_of(String))
        .and_return('ord-entry')

      strategy.handle_new_price('uid-vtbr', 300.0)

      # 2. Исполнение входа по 300.0 (3000.0 за лот из 10 акций)
      strategy.handle_order_trades(build_order_trades(order_id: 'ord-entry', price: 300.0, qty: 1))

      # 3. Цена выросла на +0.50% -> тейк-профит, закрытие 1 лота в FLAT
      expect(order_proc).to receive(:execute)
        .with(hash_including(side: :sell, quantity: 1), order_id: kind_of(String))
        .and_return('ord-tp')

      strategy.handle_new_price('uid-vtbr', 301.50)

      # 4. Исполнение тейк-профита (цикл 1/1 завершен) -> стратегия останавливается
      expect(strategy).to receive(:stop)
      strategy.handle_order_trades(build_order_trades(order_id: 'ord-tp', price: 3015.0, qty: 1))
    end
  end

  describe 'grid randomization and strategy_id generation' do
    it 'samples step and take_profit with tp >= (step * 2.2).round(2) and builds detector strategy_id' do
      t0 = Time.iso8601('2026-12-23T11:05:30+03:00')

      30.times do
        s = described_class.new(
          channel,
          account_id: 'acc-1',
          instrument: instrument,
          detector: 'impulse',
          started_at: t0
        )
        allow(s).to receive(:users_service).and_return(users_srv)
        allow(s).to receive(:instruments_service).and_return(instruments_srv)
        allow(s).to receive(:orders_service).and_return(orders_srv)
        allow(s).to receive(:operations_service).and_return(operations_srv)
        allow(s).to receive(:subscribe_to)
        allow(s).to receive(:stop)

        s.call

        step = s.state.options[:reverse_step_pct]
        tp   = s.state.options[:take_profit_pct]

        expect(step).to be_between(0.42, 0.55).inclusive
        expect(tp).to be_between(0.95, 1.25).inclusive
        expect(tp).to be >= (step * 2.2).round(2)

        step_str = step.to_s.tr('.', '')
        tp_str   = tp.to_s.tr('.', '')
        expect(s.state.strategy_id).to eq("23122026110530_impulse_VTBR_#{step_str}_#{tp_str}")
      end
    end
  end

  describe 'ignoring foreign instruments' do
    it 'ignores price ticks for another instrument uid' do
      strategy.call
      expect(order_proc).not_to receive(:execute)

      strategy.handle_new_price('other-uid', 300.0)
    end
  end

  describe 'order rejection handling' do
    let(:error_class) { Services::OrderProcessor::OrderRejectedError }

    it 'resyncs account state on asset_mismatch error' do
      strategy.call

      allow(order_proc).to receive(:execute).and_raise(error_class.new('30049: Недостаточно активов'))
      expect(strategy.instance_variable_get(:@state)).to receive(:enter_cooldown!).with(cooldown_sec: 30).ordered
      expect(Services::AccountSynchronizer).to receive(:call).ordered.and_return([0, nil, 0])

      strategy.handle_new_price('uid-vtbr', 300.0)
      expect(strategy.instance_variable_get(:@state).status).to eq(:ready)
    end

    it 'resyncs account state on network_error' do
      strategy.call

      allow(order_proc).to receive(:execute).and_raise(error_class.new('gRPC DEADLINE_EXCEEDED'))
      expect(strategy.instance_variable_get(:@state)).to receive(:enter_cooldown!).with(cooldown_sec: 10).ordered
      expect(Services::AccountSynchronizer).to receive(:call).ordered.and_return([0, nil, 0])

      strategy.handle_new_price('uid-vtbr', 300.0)
      expect(strategy.instance_variable_get(:@state).status).to eq(:ready)
    end

    it 'sets 60s cooldown without resync on market_closed error' do
      strategy.call

      allow(order_proc).to receive(:execute).and_raise(error_class.new('30079: Биржа закрыта'))
      expect(Services::AccountSynchronizer).not_to receive(:call)

      strategy.handle_new_price('uid-vtbr', 300.0)
      expect(strategy.instance_variable_get(:@state).status).to eq(:cooldown)
    end

    it 'sets 60s cooldown without resync on rate_limited error' do
      strategy.call

      allow(order_proc).to receive(:execute).and_raise(error_class.new('RESOURCE_EXHAUSTED'))
      expect(Services::AccountSynchronizer).not_to receive(:call)

      strategy.handle_new_price('uid-vtbr', 300.0)
      expect(strategy.instance_variable_get(:@state).status).to eq(:cooldown)
    end

    it 'sets 45s cooldown without resync on price_limit error' do
      strategy.call

      allow(order_proc).to receive(:execute).and_raise(error_class.new('30057: Цена за пределами планки'))
      expect(Services::AccountSynchronizer).not_to receive(:call)

      strategy.handle_new_price('uid-vtbr', 300.0)
      expect(strategy.instance_variable_get(:@state).status).to eq(:cooldown)
    end
  end
end
