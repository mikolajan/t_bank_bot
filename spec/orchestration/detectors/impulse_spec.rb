require 'time'

RSpec.describe Orchestration::Detectors::Impulse do
  let(:orchestrator) { instance_double(Orchestration::Orchestrator, on_signal: nil) }
  let(:instrument)   { double('Instrument', uid: 'uid-sber', ticker: 'SBER', lot: 1) }
  let(:uid)          { instrument.uid }
  let(:t0)           { Time.iso8601('2026-12-16T11:00:00+03:00') }

  subject(:detector) do
    described_class.new(
      orchestrator: orchestrator,
      instruments: [instrument],
      threshold_pct: 0.25,
      window_sec: 600,
      reverse_step_pct: 0.50,
      take_profit_pct: 1.10,
      max_lots: 4,
      max_cycles: 1
    )
  end

  before { Orchestration::PriceHistory.reset! }

  describe 'impulse detection' do
    it 'does not emit signal before half of the window has elapsed' do
      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)
      detector.handle_new_price(uid, 275.00, t0)

      Orchestration::PriceHistory.record_tick(uid, 276.00, t0 + 250)
      detector.handle_new_price(uid, 276.00, t0 + 250)

      expect(orchestrator).not_to have_received(:on_signal)
    end

    it 'emits :long signal with Instrument object when price rises >= threshold_pct after half window' do
      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)
      detector.handle_new_price(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        expect(signal[:detector]).to eq('impulse')
        expect(signal[:instrument]).to eq(instrument)
        expect(signal[:strategy_class]).to eq(Strategies::ReverseMartingaleStrategy)
        expect(signal[:options]).to include(
          instrument: instrument,
          instrument_uid: uid,
          initial_direction: :long,
          reverse_step_pct: 0.50,
          take_profit_pct: 1.10,
          max_lots: 4,
          max_cycles: 1
        )
      end

      Orchestration::PriceHistory.record_tick(uid, 275.80, t0 + 350)
      detector.handle_new_price(uid, 275.80, t0 + 350)
    end

    it 'emits :short signal when price drops <= -threshold_pct' do
      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)
      detector.handle_new_price(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        expect(signal[:options][:initial_direction]).to eq(:short)
      end

      Orchestration::PriceHistory.record_tick(uid, 274.20, t0 + 350)
      detector.handle_new_price(uid, 274.20, t0 + 350)
    end

    it 'ignores instruments not configured for this detector' do
      expect(orchestrator).not_to receive(:on_signal)
      detector.handle_new_price('uid-other', 280.00, t0 + 400)
    end

    it 'samples random values within Range when reverse_step_pct and take_profit_pct are ranges' do
      range_detector = described_class.new(
        orchestrator: orchestrator,
        instruments: [instrument],
        threshold_pct: 0.25,
        window_sec: 600,
        reverse_step_pct: 0.42..0.55,
        take_profit_pct: 0.95..1.25
      )

      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)
      range_detector.handle_new_price(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        step = signal[:options][:reverse_step_pct]
        tp   = signal[:options][:take_profit_pct]

        expect(step).to be_between(0.42, 0.55).inclusive
        expect(tp).to be_between(0.95, 1.25).inclusive
        expect(tp).to be >= (step * 2.2).round(2)
      end

      Orchestration::PriceHistory.record_tick(uid, 275.80, t0 + 350)
      range_detector.handle_new_price(uid, 275.80, t0 + 350)
    end

    it 'always keeps take_profit_pct >= (reverse_step_pct * 2.2).round(2) across random samples' do
      range_detector = described_class.new(
        orchestrator: orchestrator,
        instruments: [instrument],
        threshold_pct: 0.25,
        window_sec: 600,
        reverse_step_pct: 0.42..0.55,
        take_profit_pct: 0.95..1.25
      )

      50.times do |i|
        base_time = t0 + (i * 1000)
        Orchestration::PriceHistory.reset!
        Orchestration::PriceHistory.record_tick(uid, 275.00, base_time)

        emitted = nil
        allow(orchestrator).to receive(:on_signal) { |sig| emitted = sig }

        Orchestration::PriceHistory.record_tick(uid, 275.80, base_time + 350)
        range_detector.handle_new_price(uid, 275.80, base_time + 350)

        expect(emitted).not_to be_nil
        step = emitted[:options][:reverse_step_pct]
        tp   = emitted[:options][:take_profit_pct]

        expect(step).to be_between(0.42, 0.55).inclusive
        expect(tp).to be >= (step * 2.2).round(2)
      end
    end

    it 'lifts take_profit_pct to step * 2.2 when sampled step requires higher take profit' do
      range_detector = described_class.new(
        orchestrator: orchestrator,
        instruments: [instrument],
        threshold_pct: 0.25,
        window_sec: 600,
        reverse_step_pct: 0.42..0.55,
        take_profit_pct: 0.95..1.25
      )

      # Имитируем выпадение максимального шага 0.55 -> min_tp = (0.55 * 2.2).round(2) = 1.21
      allow(range_detector).to receive(:rand).with(0.42..0.55).and_return(0.55)
      allow(range_detector).to receive(:rand).with(1.21..1.25).and_return(1.22)

      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        expect(signal[:options][:reverse_step_pct]).to eq(0.55)
        expect(signal[:options][:take_profit_pct]).to eq(1.22)
      end

      Orchestration::PriceHistory.record_tick(uid, 275.80, t0 + 350)
      range_detector.handle_new_price(uid, 275.80, t0 + 350)
    end
  end
end
