require 'time'

RSpec.describe 'Orchestration and broker wiring integration' do
  describe Services::GrpcChannel do
    it 'masks bearer token in #inspect output' do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:[]).with('T_INVEST_TOKEN').and_return('t.s9H1FDVvqc2RIs4_GCPakw4bYXU4073bKLR8L938XoXp4w1IHTtIt-DowT_0XSDHk60Chx_8XVGF5zRRBKn_fA')
      allow(ENV).to receive(:fetch).with('T_INVEST_TOKEN', anything).and_return('t.s9H1FDVvqc2RIs4_GCPakw4bYXU4073bKLR8L938XoXp4w1IHTtIt-DowT_0XSDHk60Chx_8XVGF5zRRBKn_fA')
      allow(ENV).to receive(:fetch).with('T_INVEST_TOKEN').and_return('t.s9H1FDVvqc2RIs4_GCPakw4bYXU4073bKLR8L938XoXp4w1IHTtIt-DowT_0XSDHk60Chx_8XVGF5zRRBKn_fA')

      channel   = described_class.new
      inspected = channel.inspect

      expect(inspected).to include('token=t.s9H1...n_fA')
      expect(inspected).not_to include('GCPakw4bYXU')
    end
  end

  describe 'PriceHistory and Detectors subscription via Brokers::Registry' do
    let(:channel)      { double('GrpcChannel') }
    let(:orchestrator) { instance_double(Orchestration::Orchestrator, on_signal: nil) }
    let(:instrument)   { double('Instrument', uid: 'uid-sber-test', ticker: 'SBER', lot: 1) }
    let(:uid)          { instrument.uid }
    let(:t0)           { Time.iso8601('2026-12-16T11:00:00+03:00') }
    let(:stream_double) do
      double(
        'StreamBroker',
        alive?: true,
        start_stream: nil,
        stop_stream: nil,
        add_subscriber: nil,
        remove_subscriber: nil
      )
    end

    before do
      Orchestration::PriceHistory.reset!
      allow(Brokers::MarketDataStreamBroker).to receive(:new).and_return(stream_double)
    end

    after do
      Orchestration::PriceHistory.stop
    end

    it 'subscribes PriceHistory.instance and Detector to Brokers::Registry and processes handle_new_price' do
      expect(Orchestration::PriceHistory.title).to eq('История цен')
      expect(Orchestration::PriceHistory.instance.title).to eq('История цен')

      Orchestration::PriceHistory.start([instrument], channel: channel)
      detector = Orchestration::Detectors::Impulse.new(
        orchestrator: orchestrator,
        channel: channel,
        instruments: [instrument],
        threshold_pct: 0.25,
        window_sec: 600
      ).start

      expect(detector.class.title).to eq('Детектор (Impulse)')
      expect(detector.title).to eq('Детектор (Impulse)')

      Orchestration::PriceHistory.instance.handle_new_price(uid, 275.00, t0)
      detector.handle_new_price(uid, 275.00, t0)

      expect(orchestrator).to receive(:on_signal) do |signal|
        expect(signal[:detector]).to eq('impulse')
        expect(signal[:instrument]).to eq(instrument)
        expect(signal[:options][:initial_direction]).to eq(:long)
      end

      Orchestration::PriceHistory.instance.handle_new_price(uid, 275.80, t0 + 350)
      detector.handle_new_price(uid, 275.80, t0 + 350)

      detector.stop
    end
  end

  describe Orchestration::Orchestrator do
    let(:channel)           { double('GrpcChannel') }
    let(:active_strategies) { [] }
    let(:schedule)          { instance_double(Strategies::ReverseMartingale::Schedule, mode: :open_new) }
    let(:strategy_class)    { class_double(Strategies::ReverseMartingaleStrategy) }
    let(:sber_inst)         { double('SberInstrument', uid: 'uid-sber', ticker: 'SBER', lot: 1) }
    let(:magn_inst)         { double('MagnInstrument', uid: 'uid-magn', ticker: 'MAGN', lot: 1) }
    let(:t0)                { Time.iso8601('2026-12-16T11:00:00+03:00') }

    subject(:orchestrator) do
      described_class.new(
        channel: channel,
        active_strategies: active_strategies,
        max_total_strategies: 4,
        max_per_slot: 1,
        schedule: schedule
      )
    end

    it 'registers existing detector and manual strategies properly without mixing slots' do
      detector_state = double('State', strategy_id: '16122026101500_impulse_SBER_045_10', options: { instrument_uid: 'uid-sber' }, entry_price: 275.0)
      detector_strat = double('DetectorStrategy', stopped?: false, state: detector_state)

      manual_state = double('ManualState', strategy_id: 'alrs_03_07', options: { instrument_uid: 'uid-alrs' }, entry_price: 45.0)
      manual_strat = double('ManualStrategy', stopped?: false, state: manual_state)

      orchestrator.register_existing(detector_strat)
      orchestrator.register_existing(manual_strat)

      expect(active_strategies).to contain_exactly(detector_strat, manual_strat)

      blocked_signal = {
        detector: 'impulse',
        instrument: sber_inst,
        price: 278.0,
        strategy_class: strategy_class,
        options: { instrument: sber_inst, instrument_uid: 'uid-sber', reverse_step_pct: 0.45, take_profit_pct: 1.0 }
      }
      expect(orchestrator.on_signal(blocked_signal, t0)).to be_nil

      new_strat = double('NewStrategy', stopped?: false)
      expect(strategy_class).to receive(:call).with(
        channel,
        hash_including(
          strategy_id: '16122026110000_impulse_MAGN_045_10',
          instrument: magn_inst,
          instrument_uid: 'uid-magn',
          reverse_step_pct: 0.45,
          take_profit_pct: 1.0
        )
      ).and_return(new_strat)

      allowed_signal = {
        detector: 'impulse',
        instrument: magn_inst,
        price: 38.5,
        strategy_class: strategy_class,
        options: { instrument: magn_inst, instrument_uid: 'uid-magn', reverse_step_pct: 0.45, take_profit_pct: 1.0 }
      }
      expect(orchestrator.on_signal(allowed_signal, t0)).to eq(new_strat)
    end
  end
end
