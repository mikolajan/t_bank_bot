require 'time'

RSpec.describe Orchestration::PriceHistory do
  let(:uid) { 'uid-sber' }
  let(:t0)  { Time.iso8601('2026-12-16T11:00:00+03:00') }

  before { described_class.reset! }

  it 'stores raw ticks within retention window and returns last_price' do
    described_class.record_tick(uid, 275.0, t0)
    described_class.record_tick(uid, 275.5, t0 + 300)
    described_class.record_tick(uid, 276.0, t0 + 700) # первый тик старше 600с должен удалиться

    ticks = described_class.ticks(uid, seconds: 600, now: t0 + 700)
    expect(ticks.size).to eq(2)
    expect(ticks.first[1]).to eq(275.5)
    expect(described_class.last_price(uid)).to eq(276.0)
  end

  it 'aggregates ticks into 1-minute bars and returns only closed bars' do
    # 1-я минута (11:00:00 .. 11:00:59)
    described_class.record_tick(uid, 275.0, t0 + 5)
    described_class.record_tick(uid, 276.2, t0 + 25)
    described_class.record_tick(uid, 274.8, t0 + 40)
    described_class.record_tick(uid, 275.5, t0 + 55)

    # Пока идет 1-я минута, закрытых свечей еще 0
    expect(described_class.closed_bars(uid)).to be_empty

    # Началась 2-я минута (11:01:10) -> 1-я свеча закрылась
    described_class.record_tick(uid, 275.6, t0 + 70)

    closed = described_class.closed_bars(uid)
    expect(closed.size).to eq(1)
    bar = closed.first
    expect(bar.open).to eq(275.0)
    expect(bar.high).to eq(276.2)
    expect(bar.low).to eq(274.8)
    expect(bar.close).to eq(275.5)
    expect(bar.ticks).to eq(4)
  end

  describe '.warmup' do
    let(:v1)          { Tinkoff::Public::Invest::Api::Contract::V1 }
    let(:md_service)  { double('MarketDataService') }

    def build_q(price)
      units = price.to_i
      nano  = ((price - units) * 1_000_000_000).round
      v1::Quotation.new(units: units, nano: nano)
    end

    def build_candle(time, o, h, l, c)
      v1::HistoricCandle.new(
        time: Google::Protobuf::Timestamp.new(seconds: time.to_i, nanos: 0),
        open: build_q(o),
        high: build_q(h),
        low: build_q(l),
        close: build_q(c),
        is_complete: true
      )
    end

    it 'loads historical 1-minute bars and populates recent ticks for immediate detector readiness' do
      now = t0 + 180 # 11:03:00
      candles = [
        build_candle(t0,       275.0, 275.4, 274.9, 275.2), # 11:00
        build_candle(t0 + 60,  275.2, 275.8, 275.1, 275.6), # 11:01
        build_candle(t0 + 120, 275.6, 276.0, 275.5, 275.9)  # 11:02 (текущая/последняя)
      ]

      response = v1::GetCandlesResponse.new(candles: candles)
      expect(md_service).to receive(:get_candles).once.and_return(response)

      described_class.warmup(uids: [uid], market_data_service: md_service, now: now)

      # Закрытыми считаются первые 2 свечи (11:00 и 11:01)
      closed = described_class.closed_bars(uid)
      expect(closed.size).to eq(2)
      expect(closed.first.open).to eq(275.0)
      expect(closed.last.close).to eq(275.6)

      # Последние точки также попали в ticks (последняя цена = 275.9)
      expect(described_class.last_price(uid)).to eq(275.9)
      expect(described_class.ticks(uid, seconds: 600, now: now).size).to eq(3)
    end

    it 'handles API errors gracefully without raising' do
      allow(md_service).to receive(:get_candles).and_raise(StandardError, 'gRPC timeout')

      expect {
        described_class.warmup(uids: [uid], market_data_service: md_service, now: t0)
      }.not_to raise_error
    end
  end
end
