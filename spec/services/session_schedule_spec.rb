require 'time'

RSpec.describe Services::SessionSchedule do
  let(:v1)              { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:instruments_srv) { double('InstrumentsService') }

  def build_ts(iso_str)
    t = Time.iso8601(iso_str)
    Google::Protobuf::Timestamp.new(seconds: t.to_i, nanos: 0)
  end

  def mock_schedule(is_trading_day:, start_iso: nil, end_iso: nil)
    day = v1::TradingDay.new(
      is_trading_day: is_trading_day,
      start_time: start_iso ? build_ts(start_iso) : nil,
      end_time: end_iso ? build_ts(end_iso) : nil
    )
    exchange_schedule = v1::TradingSchedule.new(exchange: 'MOEX', days: [day])
    response = v1::TradingSchedulesResponse.new(exchanges: [exchange_schedule])

    allow(instruments_srv).to receive(:trading_schedules).and_return(response)
  end

  before do
    described_class.configure(instruments_service: instruments_srv, exchange: 'MOEX')
    described_class.reset_cache!
  end

  describe 'trading day schedule from API' do
    let(:day) do
      v1::TradingDay.new(
        is_trading_day: true,
        start_time: build_ts('2026-12-14T10:00:00+03:00'),
        end_time: build_ts('2026-12-14T18:40:00+03:00')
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

      t1 = Time.iso8601('2026-12-14T11:00:00+03:00')
      t2 = Time.iso8601('2026-12-14T15:00:00+03:00')

      expect(described_class.trading_day?(t1)).to be(true)
      expect(described_class.open?(t2)).to be(true)
    end

    it 'correctly reports open?, minutes_since_open, and minutes_to_close' do
      before_open = Time.iso8601('2026-12-14T09:55:00+03:00')
      expect(described_class.open?(before_open)).to be(false)

      at_10_04 = Time.iso8601('2026-12-14T10:04:00+03:00')
      expect(described_class.open?(at_10_04)).to be(true)
      expect(described_class.minutes_since_open(at_10_04)).to eq(4)
      expect(described_class.minutes_to_close(at_10_04)).to eq(516)

      at_18_26 = Time.iso8601('2026-12-14T18:26:00+03:00')
      expect(described_class.minutes_to_close(at_18_26)).to eq(14)
      expect(described_class.less_than_to_close?(minutes: 15, now: at_18_26)).to be(true)
      expect(described_class.less_than_to_close?(minutes: 10, now: at_18_26)).to be(false)

      after_close = Time.iso8601('2026-12-14T18:40:00+03:00')
      expect(described_class.open?(after_close)).to be(false)
    end
  end

  describe 'holiday or weekend returned by API' do
    before do
      mock_schedule(is_trading_day: false)
    end

    it 'returns false for trading_day? and open?, and true for less_than_to_close?' do
      holiday = Time.iso8601('2026-01-02T12:00:00+03:00')

      expect(described_class.trading_day?(holiday)).to be(false)
      expect(described_class.open?(holiday)).to be(false)
      expect(described_class.minutes_to_close(holiday)).to be_nil
      expect(described_class.less_than_to_close?(minutes: 15, now: holiday)).to be(true)
    end
  end

  describe 'fallback when API fails' do
    before do
      allow(instruments_srv).to receive(:trading_schedules).and_raise(StandardError, 'gRPC unavailable')
    end

    it 'uses standard MOEX weekday schedule (10:00 - 18:40 MSK)' do
      monday_12 = Time.iso8601('2026-12-14T12:00:00+03:00')
      monday_18_30 = Time.iso8601('2026-12-14T18:30:00+03:00')
      sunday_12 = Time.iso8601('2026-12-13T12:00:00+03:00')

      expect(described_class.open?(monday_12)).to be(true)
      expect(described_class.less_than_to_close?(minutes: 15, now: monday_18_30)).to be(true)
      expect(described_class.trading_day?(sunday_12)).to be(false)
    end
  end
end
