module Orchestration
  module Detectors
    class Impulse < Base
      def initialize(
        orchestrator:,
        instruments:,
        channel: nil,
        threshold_pct: 0.25,
        window_sec: 600
      )
        super(orchestrator: orchestrator, instruments: instruments, channel: channel)
        @threshold_ratio = threshold_pct.to_f / 100.0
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
          reason: format('Импульс %+.2f%% за %d мин (%s)', change * 100, @window_sec / 60, instrument.ticker)
        }
      end
    end
  end
end
