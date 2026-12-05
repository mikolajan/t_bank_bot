RSpec.describe Strategies::ReverseMartingale::Engine do
  let(:v1) { Tinkoff::Public::Invest::Api::Contract::V1 }

  subject(:engine) { described_class.new(lot_size: 10, max_cycles: 0) }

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

  describe 'full trading lifecycle (unlimited cycles)' do
    it 'opens initial position, doubles on -0.20% reverse, and flips to base lot on +0.45% take profit' do
      order1 = engine.on_price(300.0)
      expect(order1).to include(side: :buy, quantity: 1)

      expect(engine.on_price(290.0)).to be_nil

      engine.register_pending_order('ord-1')
      filled = engine.on_trade(build_order_trades(order_id: 'ord-1', trades: [{ qty: 1, price: 3000.0 }]))
      expect(filled).to be(true)

      order2 = engine.on_price(299.40)
      expect(order2).to include(side: :sell, quantity: 3)

      engine.register_pending_order('ord-2')
      expect(engine.on_trade(build_order_trades(order_id: 'ord-2', trades: [{ qty: 1, price: 2994.0 }]))).to be(false)
      expect(engine.on_trade(build_order_trades(order_id: 'ord-2', trades: [{ qty: 2, price: 2993.0 }]))).to be(true)

      order3 = engine.on_price(297.90)
      expect(order3).to include(side: :buy, quantity: 3)
    end
  end

  describe 'max_cycles limit' do
    subject(:engine) { described_class.new(lot_size: 10, max_cycles: 1) }

    it 'closes position to flat and stops engine when the final cycle reaches take profit' do
      engine.sync_state(signed_lots: -2, price: 300.0)

      order = engine.on_price(298.50)
      expect(order).to include(side: :buy, quantity: 2)

      engine.register_pending_order('ord-tp-final')
      engine.on_trade(build_order_trades(order_id: 'ord-tp-final', trades: [{ qty: 2, price: 2985.0 }]))

      expect(engine.flat?).to be(true)
      expect(engine.stopped?).to be(true)
      expect(engine.on_price(295.0)).to be_nil
    end
  end

  describe 'max lots risk guard (max_lots: 16)' do
    it 'closes position and stays ready for a new cycle when max_cycles is unlimited' do
      engine.sync_state(signed_lots: 16, price: 300.0)

      order = engine.on_price(299.40)
      expect(order).to include(side: :sell, quantity: 16)

      engine.register_pending_order('ord-close')
      engine.on_trade(build_order_trades(order_id: 'ord-close', trades: [{ qty: 16, price: 2994.0 }]))

      expect(engine.flat?).to be(true)
      expect(engine.stopped?).to be(false)
      expect(engine.on_price(299.40)).to include(side: :buy, quantity: 1)
    end

    it 'closes position and stops engine when max_lots is reached on the final cycle' do
      limited_engine = described_class.new(lot_size: 10, max_lots: 16, max_cycles: 1)
      limited_engine.sync_state(signed_lots: 16, price: 300.0)

      order = limited_engine.on_price(299.40)
      expect(order).to include(side: :sell, quantity: 16)

      limited_engine.register_pending_order('ord-close-final')
      limited_engine.on_trade(build_order_trades(order_id: 'ord-close-final', trades: [{ qty: 16, price: 2994.0 }]))

      expect(limited_engine.flat?).to be(true)
      expect(limited_engine.stopped?).to be(true)
    end
  end

  describe 'order rejection and cooldown' do
    it 'pauses evaluation during cooldown and resumes after cooldown expires' do
      engine.on_price(300.0)
      engine.on_order_rejected(cooldown_sec: 30)

      expect(engine.on_price(300.0)).to be_nil

      allow(Time).to receive(:now).and_return(Time.now + 31)
      expect(engine.on_price(300.0)).to include(side: :buy, quantity: 1)
    end
  end

  describe 'pending order timeout' do
    it 'reports timed_out? when waiting exceeds ORDER_TIMEOUT_SEC' do
      engine.on_price(300.0)
      engine.register_pending_order('ord-stuck')

      expect(engine.timed_out?).to be(false)

      allow(Time).to receive(:now).and_return(Time.now + 11)
      expect(engine.timed_out?).to be(true)
    end
  end
end
