require 'time'

RSpec.describe Orchestration::Orchestrator do
  let(:channel)           { double('GrpcChannel') }
  let(:active_strategies) { [] }
  let(:schedule)          { instance_double(Strategies::ReverseMartingale::Schedule, mode: :open_new) }
  let(:strategy_class)    { class_double(Strategies::ReverseMartingaleStrategy) }
  let(:instrument)        { double('Instrument', uid: 'uid-sber', ticker: 'SBER', lot: 1) }
  let(:t0)                { Time.iso8601('2026-12-16T11:00:00+03:00') }

  subject(:orchestrator) do
    described_class.new(
      channel: channel,
      active_strategies: active_strategies,
      routes: { 'impulse' => strategy_class, 'range' => strategy_class },
      max_total_strategies: 4,
      max_per_slot: 2,
      min_price_diff_pct: 0.35,
      cooldown_sec: 900,
      schedule: schedule
    )
  end

  def build_signal(detector:, price:, inst: instrument, direction: :long)
    {
      detector: detector,
      instrument: inst,
      direction: direction,
      price: price,
      reason: 'Тестовый сигнал'
    }
  end

  describe 'routing and slot limits' do
    it 'routes signal to configured strategy class, allows 2nd >= 0.35% away, and blocks 3rd' do
      s1 = double('Strategy1', stopped?: false)
      s2 = double('Strategy2', stopped?: false)

      expect(strategy_class).to receive(:call).with(
        channel,
        hash_including(
          detector: 'impulse',
          instrument: instrument,
          instrument_uid: 'uid-sber',
          initial_direction: :long,
          started_at: t0
        )
      ).and_return(s1)

      expect(strategy_class).to receive(:call).with(
        channel,
        hash_including(
          detector: 'impulse',
          instrument: instrument,
          instrument_uid: 'uid-sber',
          initial_direction: :long,
          started_at: t0 + 20
        )
      ).and_return(s2)

      first = orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.00), t0)
      expect(first).to eq(s1)
      expect(active_strategies.size).to eq(1)

      too_close = orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.50), t0 + 10)
      expect(too_close).to be_nil
      expect(active_strategies.size).to eq(1)

      second = orchestrator.on_signal(build_signal(detector: 'impulse', price: 276.10), t0 + 20)
      expect(second).to eq(s2)
      expect(active_strategies.size).to eq(2)

      third = orchestrator.on_signal(build_signal(detector: 'impulse', price: 278.00), t0 + 30)
      expect(third).to be_nil
      expect(active_strategies.size).to eq(2)
    end
  end

  describe 'concurrent detectors on the same instrument' do
    it 'allows impulse and range detectors to run concurrently on the same instrument' do
      s_impulse = double('ImpulseStrategy', stopped?: false)
      s_range   = double('RangeStrategy', stopped?: false)

      expect(strategy_class).to receive(:call).twice.and_return(s_impulse, s_range)

      expect(orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.00, direction: :long), t0)).to eq(s_impulse)
      expect(orchestrator.on_signal(build_signal(detector: 'range', price: 275.00, direction: :short), t0 + 5)).to eq(s_range)
      expect(active_strategies.size).to eq(2)
    end
  end

  describe 'cooldown and session schedule' do
    it 'enforces cooldown after all strategies in slot stop and allows relaunch once cooldown expires' do
      strategy_double = double('Strategy', stopped?: false)
      new_strategy    = double('NewStrategy', stopped?: false)

      expect(strategy_class).to receive(:call).twice.and_return(strategy_double, new_strategy)

      orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.00), t0)

      allow(strategy_double).to receive(:stopped?).and_return(true)
      expect(orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.00), t0 + 900)).to be_nil

      expect(orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.00), t0 + 1900)).to eq(new_strategy)
    end

    it 'ignores signals outside :open_new session mode' do
      allow(schedule).to receive(:mode).and_return(:finish_only)
      expect(strategy_class).not_to receive(:call)

      expect(orchestrator.on_signal(build_signal(detector: 'impulse', price: 275.00), t0)).to be_nil
    end
  end
end
