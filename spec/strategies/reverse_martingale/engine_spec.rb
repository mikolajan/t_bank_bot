RSpec.describe Strategies::ReverseMartingale::Engine do
  let(:v1) { Tinkoff::Public::Invest::Api::Contract::V1 }

  subject(:engine) { described_class.new(lot_size: 10) }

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

  describe 'full trading lifecycle' do
    it 'opens initial position, doubles on -0.20% reverse, and flips to base lot on +0.45% take profit' do
      # 1. Flat state -> initial entry (BUY 1 lot)
      order1 = engine.on_price(300.0)
      expect(order1).to include(side: :buy, quantity: 1)

      # Ignores new prices while waiting for execution
      expect(engine.on_price(290.0)).to be_nil

      # Filled 1 lot at 3000.0 per lot (= 300.0 per share)
      engine.register_pending_order('ord-1')
      filled = engine.on_trade(build_order_trades(order_id: 'ord-1', trades: [{ qty: 1, price: 3000.0 }]))
      expect(filled).to be(true)

      # 2. Price drops by -0.20% (to 299.40) -> reverse to SHORT 2 lots (SELL 1 + 2 = 3 lots)
      order2 = engine.on_price(299.40)
      expect(order2).to include(side: :sell, quantity: 3)

      # Partial fill in orderbook: first 1 lot, then remaining 2 lots
      engine.register_pending_order('ord-2')
      expect(engine.on_trade(build_order_trades(order_id: 'ord-2', trades: [{ qty: 1, price: 2994.0 }]))).to be(false)
      expect(engine.on_trade(build_order_trades(order_id: 'ord-2', trades: [{ qty: 2, price: 2993.0 }]))).to be(true)

      # Now SHORT 2 lots with entry_price = 299.30 (last trade price)
      # 3. Price drops by +0.45% in our favor (299.30 * (1 - 0.0045) = 297.953) -> take profit!
      # Flips to LONG 1 lot (BUY 2 + 1 = 3 lots)
      order3 = engine.on_price(297.90)
      expect(order3).to include(side: :buy, quantity: 3)
    end
  end

  describe 'max lots risk guard (MAX_LOTS = 16)' do
    it 'closes position instead of doubling when next_lots exceeds MAX_LOTS' do
      engine.sync_state(signed_lots: 16, price: 300.0)

      # -0.20% loss would require 32 lots (> 16), so it simply closes the 16 lots
      order = engine.on_price(299.40)
      expect(order).to include(side: :sell, quantity: 16)

      engine.register_pending_order('ord-close')
      engine.on_trade(build_order_trades(order_id: 'ord-close', trades: [{ qty: 16, price: 2994.0 }]))

      expect(engine.flat?).to be(true)
    end
  end

  describe 'order rejection and cooldown' do
    it 'pauses evaluation during cooldown and resumes after cooldown expires' do
      engine.on_price(300.0)
      engine.on_order_rejected(cooldown_sec: 30)

      expect(engine.on_price(300.0)).to be_nil

      # Simulate time passing beyond cooldown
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
