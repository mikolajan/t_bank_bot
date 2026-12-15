require 'time'

RSpec.describe Services::SessionSchedule do
  let(:v1)              { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:instruments_srv) { double('InstrumentsService') }

  def build_ts(iso_str)
    Google::Protobuf::Timestamp.new(seconds: Time.iso8601(iso_str).to_i, nanos: 0)
  end

  before do
    described_class.configure(instruments_service: instruments_srv, exchange: 'MOEX')
    described_class.reset_cache!
  end

  describe 'trading day schedule from API' do
    let(:main_interval) do
      v1::TradingInterval.new(
        type: 'regular_trading_session_main',
        interval: v1::TradingInterval::TimeInterval.new(
          start_ts: build_ts('2026-12-15T09:10:00+03:00'),
          end_ts: build_ts('2026-12-15T18:54:59+03:00')
        )
      )
    end

    let(:day) do
      v1::TradingDay.new(
        date: build_ts('2026-12-15T00:00:00+03:00'),
        is_trading_day: true,
        start_time: build_ts('2026-12-15T09:00:00+03:00'),
        end_time: build_ts('2026-12-15T18:59:30+03:00'),
        intervals: [main_interval]
      )
    end

    let(:response) do
      v1::TradingSchedulesResponse.new(
        exchanges: [v1::TradingSchedule.new(exchange: 'MOEX', days: [day])]
      )
    end

    before do
      allow(instruments_srv).to receive(:trading_schedules).and_return(response)
    end

    it 'caches API response for the same day' do
      expect(instruments_srv).to receive(:trading_schedules).once.and_return(response)

      t1 = Time.iso8601('2026-12-15T11:00:00+03:00')
      t2 = Time.iso8601('2026-12-15T15:00:00+03:00')

      expect(described_class.trading_day?(t1)).to be(true)
      expect(described_class.main_session_open?(t2)).to be(true)
    end

    it 'separates full session (09:00 - 18:59) from main session (09:10 - 18:55)' do
      before_open = Time.iso8601('2026-12-15T08:55:00+03:00')
      expect(described_class.open?(before_open)).to be(false)
      expect(described_class.main_session_open?(before_open)).to be(false)

      premarket = Time.iso8601('2026-12-15T09:05:00+03:00')
      expect(described_class.open?(premarket)).to be(true)
      expect(described_class.main_session_open?(premarket)).to be(false)

      at_10_05 = Time.iso8601('2026-12-15T10:05:00+03:00')
      expect(described_class.main_session_open?(at_10_05)).to be(true)
      expect(described_class.minutes_since_main_open(at_10_05)).to eq(55)
      expect(described_class.minutes_to_main_close(at_10_05)).to eq(530)

      at_18_36 = Time.iso8601('2026-12-15T18:36:00+03:00')
      expect(described_class.minutes_to_main_close(at_18_36)).to eq(19)
      expect(described_class.less_than_to_main_close?(minutes: 20, now: at_18_36)).to be(true)
      expect(described_class.less_than_to_main_close?(minutes: 15, now: at_18_36)).to be(false)

      closing_auction = Time.iso8601('2026-12-15T18:56:00+03:00')
      expect(described_class.main_session_open?(closing_auction)).to be(false)
      expect(described_class.open?(closing_auction)).to be(true)
    end
  end

  describe 'holiday or weekend returned by API' do
    before do
      day = v1::TradingDay.new(
        date: build_ts('2026-01-02T00:00:00+03:00'),
        is_trading_day: false
      )
      response = v1::TradingSchedulesResponse.new(
        exchanges: [v1::TradingSchedule.new(exchange: 'MOEX', days: [day])]
      )
      allow(instruments_srv).to receive(:trading_schedules).and_return(response)
    end

    it 'returns false for trading_day? and main_session_open?' do
      holiday = Time.iso8601('2026-01-02T12:00:00+03:00')

      expect(described_class.trading_day?(holiday)).to be(false)
      expect(described_class.main_session_open?(holiday)).to be(false)
      expect(described_class.minutes_to_main_close(holiday)).to be_nil
      expect(described_class.less_than_to_main_close?(minutes: 20, now: holiday)).to be(true)
    end
  end

  describe 'fallback when API fails' do
    before do
      allow(instruments_srv).to receive(:trading_schedules).and_raise(StandardError, 'gRPC unavailable')
    end

    it 'uses standard MOEX weekday schedule (09:10 - 18:55 MSK)' do
      tuesday_12    = Time.iso8601('2026-12-15T12:00:00+03:00')
      tuesday_18_36 = Time.iso8601('2026-12-15T18:36:00+03:00')
      sunday_12     = Time.iso8601('2026-12-13T12:00:00+03:00')

      expect(described_class.main_session_open?(tuesday_12)).to be(true)
      expect(described_class.less_than_to_main_close?(minutes: 20, now: tuesday_18_36)).to be(true)
      expect(described_class.trading_day?(sunday_12)).to be(false)
    end
  end
end
