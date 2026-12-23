RSpec.describe Strategies::ReverseMartingale::PriceEngine do
  let(:state) { Strategies::ReverseMartingale::State.new }

  subject(:price_engine) do
    described_class.new(
      state: state,
      base_lots: 1,
      take_profit_pct: 0.45,
      reverse_step_pct: 0.20,
      max_reversals: 4,
      max_cycles: 0,
      initial_direction: :long
    )
  end

  describe 'entry from FLAT' do
    it 'opens initial position in :open_new mode' do
      order = price_engine.call(300.0, session_mode: :open_new)

      expect(order).to include(side: :buy, quantity: 1)
      expect(state.status).to eq(:waiting)
      expect(state.target_lots).to eq(1)
    end

    it 'does not open new cycle when session_mode is :finish_only or :soft_exit' do
      expect(price_engine.call(300.0, session_mode: :finish_only)).to be_nil
      expect(price_engine.call(300.0, session_mode: :soft_exit)).to be_nil
    end
  end

  describe 'take profit (+0.45%)' do
    it 'reverses to opposite direction with base_lots and marks cycle_finished' do
      state.sync!(signed_lots: 2, price: 300.0)

      order = price_engine.call(301.40, session_mode: :open_new)

      expect(order).to include(side: :sell, quantity: 3)
      expect(state.target_lots).to eq(-1)
      expect(state.cycle_finished).to be(true)
    end
  end

  describe 'stop reverse (-0.20%)' do
    it 'immediately reverses 3 * n in a single order' do
      state.sync!(signed_lots: 1, price: 300.0)

      order = price_engine.call(299.40, session_mode: :open_new)

      expect(order).to include(side: :sell, quantity: 3)
      expect(state.target_lots).to eq(-2)
      expect(state.cycle_finished).to be(false)
    end

    it 'closes position and flags pending_force_stop when reversals exceed max_reversals' do
      state.sync!(signed_lots: 16, price: 300.0)

      order = price_engine.call(299.40, session_mode: :open_new)

      expect(order).to include(side: :sell, quantity: 16)
      expect(state.target_lots).to eq(0)
      expect(state.pending_force_stop).to be(true)
    end

    it 'scales max position limit automatically when base_lots changes' do
      custom_engine = described_class.new(
        state: state,
        base_lots: 3,
        take_profit_pct: 0.45,
        reverse_step_pct: 0.20,
        max_reversals: 2,
        initial_direction: :long
      )

      # base_lots: 3, max_reversals: 2 -> 3 -> 6 -> 12 лотов
      state.sync!(signed_lots: 6, price: 300.0)
      rev_order = custom_engine.call(299.40, session_mode: :open_new)
      expect(rev_order).to include(side: :sell, quantity: 18) # 6 -> -12
      expect(state.target_lots).to eq(-12)

      # на 12 лотах следующий переворот (24) превышает лимит 12 -> закрытие
      state.sync!(signed_lots: -12, price: 300.0)
      stop_order = custom_engine.call(300.65, session_mode: :open_new)
      expect(stop_order).to include(side: :buy, quantity: 12)
      expect(state.target_lots).to eq(0)
      expect(state.pending_force_stop).to be(true)
    end
  end

  describe 'session modes' do
    it 'closes open position when session_mode is :closed' do
      state.sync!(signed_lots: -4, price: 300.0)

      order = price_engine.call(300.0, session_mode: :closed)

      expect(order).to include(side: :buy, quantity: 4)
      expect(state.target_lots).to eq(0)
      expect(state.cycle_finished).to be(false)
    end

    it 'performs soft exit in :soft_exit mode when doubled series reaches breakeven' do
      state.sync!(signed_lots: 2, price: 300.0)

      expect(price_engine.call(299.90, session_mode: :soft_exit)).to be_nil

      order = price_engine.call(300.05, session_mode: :soft_exit)
      expect(order).to include(side: :sell, quantity: 2)
      expect(state.target_lots).to eq(0)
      expect(state.cycle_finished).to be(true)
    end
  end

  describe 'cooldown handling' do
    it 'pauses during cooldown and resumes after expiration' do
      state.enter_cooldown!(cooldown_sec: 30)

      expect(price_engine.call(300.0)).to be_nil

      allow(Time).to receive(:now).and_return(Time.now + 31)
      expect(price_engine.call(300.0)).to include(side: :buy, quantity: 1)
    end
  end
end
