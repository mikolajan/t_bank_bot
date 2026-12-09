RSpec.describe Strategies::ReverseMartingale::TradeEngine do
  let(:v1)    { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:state) { Strategies::ReverseMartingale::State.new }

  subject(:trade_engine) do
    described_class.new(state: state, lot_size: 10, max_cycles: 1)
  end

  def build_order_trades(order_id:, trades:)
    proto_trades = trades.map do |t|
      units = t[:price].to_i
      nano  = ((t[:price] - units) * 1_000_000_000).round
      v1::OrderTrade.new(
        quantity: t[:qty],
        price: v1::Quotation.new(units: units, nano: nano)
      )
    end

    v1::OrderTrades.new(order_id: order_id, trades: proto_trades)
  end

  it 'accumulates partial fills and updates position on full execution' do
    state.status        = :waiting
    state.expected_lots = 3
    state.target_lots   = -2
    state.register_pending_order('ord-1')

    expect(trade_engine.call(build_order_trades(order_id: 'ord-1', trades: [{ qty: 1, price: 2994.0 }]))).to be(false)
    expect(state.status).to eq(:waiting)

    expect(trade_engine.call(build_order_trades(order_id: 'ord-1', trades: [{ qty: 2, price: 2993.0 }]))).to be(true)
    expect(state.status).to eq(:ready)
    expect(state.lots).to eq(-2)
    expect(state.entry_price).to eq(299.3)
  end

  it 'stops engine when position closes to zero on max_cycles limit' do
    state.status         = :waiting
    state.lots           = -2
    state.expected_lots  = 2
    state.target_lots    = 0
    state.cycle_finished = true
    state.register_pending_order('ord-tp')

    expect(trade_engine.call(build_order_trades(order_id: 'ord-tp', trades: [{ qty: 2, price: 2985.0 }]))).to be(true)
    expect(state.flat?).to be(true)
    expect(state.stopped?).to be(true)
    expect(state.completed_cycles).to eq(1)
  end

  it 'returns to :ready (not :stopped) when closed to flat before max_cycles' do
    state.status         = :waiting
    state.lots           = 1
    state.expected_lots  = 1
    state.target_lots    = 0
    state.cycle_finished = false
    state.register_pending_order('ord-eod')

    expect(trade_engine.call(build_order_trades(order_id: 'ord-eod', trades: [{ qty: 1, price: 3000.0 }]))).to be(true)
    expect(state.flat?).to be(true)
    expect(state.status).to eq(:ready)
    expect(state.stopped?).to be(false)
  end
end
