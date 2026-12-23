module Orchestration
  module Detectors
    class Impulse < Base
      DEFAULT_THRESHOLD_PCT = 0.3
      DEFAULT_WINDOW_SEC    = 600

      def initialize(
        orchestrator:,
        instrument:,
        channel: nil,
        threshold_pct: DEFAULT_THRESHOLD_PCT,
        window_sec: DEFAULT_WINDOW_SEC
      )
        super(orchestrator: orchestrator, instrument: instrument, channel: channel)
        @threshold_pct   = threshold_pct.to_f
        @threshold_ratio = @threshold_pct / 100.0
        @window_sec      = window_sec.to_i
      end

      protected

      def evaluate(instrument, price, now)
        uid     = instrument.uid
        history = PriceHistory.ticks(uid, seconds: @window_sec, now: now)
        return nil if history.size < 2

        oldest_ts, oldest_price = history.first
        return nil if oldest_price <= 0
        return nil if (now.to_f - oldest_ts) < (@window_sec * 0.5)

        change = (price - oldest_price) / oldest_price
        direction = if change >= @threshold_ratio
                      :long
                    elsif change <= -@threshold_ratio
                      :short
                    end

        return nil unless direction

        {
          detector: detector_name,
          instrument: instrument,
          direction: direction,
          price: price,
          reason: format(
            'Импульс %+.2f%% за %d мин (%s, порог %.2f%%)',
            change * 100,
            @window_sec / 60,
            instrument.ticker,
            @threshold_pct
          )
        }
      end
    end
  end
end
