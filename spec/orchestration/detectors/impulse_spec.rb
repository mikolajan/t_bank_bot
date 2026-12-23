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
      window_sec: 600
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

    it 'emits clean :long market signal when price rises >= threshold_pct after half window' do
      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)
      detector.handle_new_price(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        expect(signal[:detector]).to eq('impulse')
        expect(signal[:instrument]).to eq(instrument)
        expect(signal[:direction]).to eq(:long)
        expect(signal[:price]).to eq(275.80)
        expect(signal[:reason]).to include('SBER')
      end

      Orchestration::PriceHistory.record_tick(uid, 275.80, t0 + 350)
      detector.handle_new_price(uid, 275.80, t0 + 350)
    end

    it 'emits clean :short market signal when price drops <= -threshold_pct' do
      Orchestration::PriceHistory.record_tick(uid, 275.00, t0)
      detector.handle_new_price(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        expect(signal[:direction]).to eq(:short)
      end

      Orchestration::PriceHistory.record_tick(uid, 274.20, t0 + 350)
      detector.handle_new_price(uid, 274.20, t0 + 350)
    end

    it 'ignores instruments not configured for this detector' do
      expect(orchestrator).not_to receive(:on_signal)
      detector.handle_new_price('uid-other', 280.00, t0 + 400)
    end
  end
end
