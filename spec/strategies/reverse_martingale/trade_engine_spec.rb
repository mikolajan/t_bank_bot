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

  describe 'partial and full order fills' do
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
  end

  describe 'cycle completion and max_cycles limit' do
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

    it 'returns to :ready when closed to flat before max_cycles' do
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

  describe 'emergency stop on max_lots limit' do
    it 'transitions to stopped and sends Telegram alert without raising NameError' do
      state.status             = :waiting
      state.lots               = 4
      state.expected_lots      = 4
      state.target_lots        = 0
      state.cycle_finished     = true
      state.pending_force_stop = true
      state.pending_reason     = 'Лимит лотов (4): закрытие 4 лот(ов) (-0.204%)'
      state.register_pending_order('ord-max-lots')

      expect(Support::TelegramNotifier).to receive(:notify).with(include('Аварийный стоп', 'достигнут лимит лотов'))

      result = trade_engine.call(build_order_trades(order_id: 'ord-max-lots', trades: [{ qty: 4, price: 539.3 }]))

      expect(result).to be(true)
      expect(state.flat?).to be(true)
      expect(state.stopped?).to be(true)
    end
  end
end
