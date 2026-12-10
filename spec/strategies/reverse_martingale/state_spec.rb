require 'tmpdir'

RSpec.describe Strategies::ReverseMartingale::State do
  subject(:state) { described_class.new }

  describe 'initial state' do
    it 'starts ready and flat' do
      expect(state.status).to eq(:ready)
      expect(state.flat?).to be(true)
      expect(state.stopped?).to be(false)
      expect(state.timed_out?).to be(false)
    end
  end

  describe '#sync!' do
    it 'syncs open position, completed_cycles and resets pending flags' do
      state.status = :waiting
      state.sync!(signed_lots: -4, price: 300.5, completed_cycles: 2)

      expect(state.status).to eq(:ready)
      expect(state.lots).to eq(-4)
      expect(state.entry_price).to eq(300.5)
      expect(state.completed_cycles).to eq(2)
      expect(state.flat?).to be(false)
      expect(state.pending_order_id).to be_nil
      expect(state.pending_client_order_id).to be_nil
    end

    it 'clears entry_price when synced to zero' do
      state.sync!(signed_lots: 0, price: 300.5)

      expect(state.flat?).to be(true)
      expect(state.entry_price).to be_nil
    end
  end

  describe 'client and broker order tracking with storage' do
    it 'persists client_order_id before broker ack and clears it after broker order_id arrives' do
      Dir.mktmpdir do |tmp_dir|
        storage = Services::StateStorage.new(
          account_id: 'acc-1',
          ticker: 'VTBR',
          strategy_id: 'rm_test',
          dir: tmp_dir
        )
        persisted_state = described_class.new(storage: storage)

        persisted_state.register_client_order('client-uuid-99')
        expect(storage.load[:pending_client_order_id]).to eq('client-uuid-99')
        expect(storage.load[:pending_order_id]).to be_nil

        persisted_state.register_pending_order('broker-ord-77')
        expect(storage.load[:pending_client_order_id]).to be_nil
        expect(storage.load[:pending_order_id]).to eq('broker-ord-77')
      end
    end
  end

  describe '#pnl_ratio' do
    it 'calculates positive and negative ratio for LONG and SHORT' do
      state.sync!(signed_lots: 2, price: 100.0)
      expect(state.pnl_ratio(100.5)).to be_within(1e-6).of(0.005)
      expect(state.pnl_ratio(99.8)).to be_within(1e-6).of(-0.002)

      state.sync!(signed_lots: -2, price: 100.0)
      expect(state.pnl_ratio(99.5)).to be_within(1e-6).of(0.005)
      expect(state.pnl_ratio(100.2)).to be_within(1e-6).of(-0.002)
    end
  end

  describe '#timed_out?' do
    it 'returns true when waiting exceeds ORDER_TIMEOUT_SEC' do
      state.status = :waiting
      state.register_pending_order('ord-1')

      expect(state.timed_out?).to be(false)

      allow(Time).to receive(:now).and_return(Time.now + 11)
      expect(state.timed_out?).to be(true)
    end
  end

  describe '#enter_cooldown!' do
    it 'switches status to :cooldown and clears pending orders' do
      state.register_client_order('client-uuid-1')
      state.enter_cooldown!(cooldown_sec: 30)

      expect(state.status).to eq(:cooldown)
      expect(state.pending_client_order_id).to be_nil
      expect(state.pending_order_id).to be_nil
      expect(state.cooldown_until).to be > Time.now
    end
  end
end
