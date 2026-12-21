module Orchestration
  module Detectors
    class Impulse < Base
      def initialize(
        orchestrator:,
        instruments:,
        channel: nil,
        threshold_pct: 0.25,
        window_sec: 600,
        reverse_step_pct: 0.42..0.55,
        take_profit_pct: 0.95..1.25,
        max_lots: 4,
        max_cycles: 1
      )
        super(orchestrator: orchestrator, instruments: instruments, channel: channel)
        @threshold_ratio  = threshold_pct.to_f / 100.0
        @window_sec       = window_sec.to_i
        @reverse_step_pct = reverse_step_pct
        @take_profit_pct  = take_profit_pct
        @max_lots         = max_lots.to_i
        @max_cycles       = max_cycles.to_i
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

        step_val = sample_pct(@reverse_step_pct)
        tp_val   = sample_tp(@take_profit_pct, (step_val * 2.2).round(2))

        {
          detector: detector_name,
          instrument: instrument,
          price: price,
          strategy_class: Strategies::ReverseMartingaleStrategy,
          reason: format('Импульс %+.2f%% за %d мин (%s)', change * 100, @window_sec / 60, instrument.ticker),
          options: {
            instrument: instrument,
            instrument_uid: uid,
            initial_direction: direction,
            reverse_step_pct: step_val,
            take_profit_pct: tp_val,
            max_lots: @max_lots,
            max_cycles: @max_cycles
          }
        }
      end

      private

      def sample_pct(value)
        value.is_a?(Range) ? rand(value).round(2) : value.to_f
      end

      def sample_tp(value, min_tp)
        if value.is_a?(Range)
          low  = [value.begin.to_f, min_tp].max
          high = [value.end.to_f, low].max
          rand(low..high).round(2)
        else
          [value.to_f, min_tp].max.round(2)
        end
      end
    end
  end
end
