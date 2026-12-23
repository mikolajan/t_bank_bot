require 'json'
require 'fileutils'

module Orchestration
  module Detectors
    class Imp < Base
      DEFAULT_PROFILES = [
        { threshold_pct: 0.25, window_sec: 600 },
        { threshold_pct: 0.35, window_sec: 600 },
        { threshold_pct: 0.40, window_sec: 600 },
        { threshold_pct: 0.45, window_sec: 600 },
        { threshold_pct: 0.35, window_sec: 900 },
        { threshold_pct: 0.40, window_sec: 900 }
      ].freeze

      def initialize(
        orchestrator:,
        instrument:,
        channel: nil,
        profiles: DEFAULT_PROFILES,
        reverse_step_pct: 0.42..0.55,
        take_profit_pct: 0.95..1.25,
        max_reversals: 2,
        cooldown_sec: 1200
      )
        super(orchestrator: orchestrator, instrument: instrument, channel: channel)
        @profiles         = profiles
        @reverse_step_pct = reverse_step_pct
        @take_profit_pct  = take_profit_pct
        @max_reversals    = max_reversals.to_i
        @cooldown_sec     = cooldown_sec.to_i
        @lock             = Mutex.new
        @last_triggered   = {}
        @tracked_impulses = []
      end

      def stop
        flush_expired_impulses(Time.now)
        super
      end

      protected

      def evaluate(instrument, price, now)
        update_tracked_impulses(instrument.uid, price, now)

        msk  = now.getlocal('+03:00')
        mins = msk.hour * 60 + msk.min
        return nil if mins < (10 * 60 + 20) || mins >= (16 * 60 + 15)

        uid = instrument.uid

        @profiles.each do |prof|
          threshold_pct = prof.fetch(:threshold_pct).to_f
          window_sec    = prof.fetch(:window_sec).to_i

          slot_key = "#{uid}_#{threshold_pct}_#{window_sec}"
          next if @last_triggered[slot_key] && (now - @last_triggered[slot_key]) < @cooldown_sec

          history = PriceHistory.ticks(uid, seconds: window_sec, now: now)
          next if history.size < 2

          oldest_ts, oldest_price = history.first
          next if oldest_price <= 0
          next if (now.to_f - oldest_ts) < (window_sec * 0.5)

          change_pct = ((price - oldest_price) / oldest_price) * 100.0
          direction = if change_pct >= threshold_pct
                        :long
                      elsif change_pct <= -threshold_pct
                        :short
                      end
          next unless direction

          @last_triggered[slot_key] = now

          step_val = sample_pct(@reverse_step_pct)
          tp_val   = sample_tp(@take_profit_pct, (step_val * 2.2).round(2))

          track_impulse(
            instrument: instrument,
            price: price,
            now: now,
            direction: direction,
            threshold_pct: threshold_pct,
            window_sec: window_sec,
            actual_change_pct: change_pct,
            step_pct: step_val,
            tp_pct: tp_val
          )
        end

        nil
      end

      private

      def sample_pct(value)
        value.is_a?(::Range) ? rand(value).round(2) : value.to_f
      end

      def sample_tp(value, min_tp)
        if value.is_a?(::Range)
          low  = [value.begin.to_f, min_tp].max
          high = [value.end.to_f, low].max
          rand(low..high).round(2)
        else
          [value.to_f, min_tp].max.round(2)
        end
      end

      def track_impulse(instrument:, price:, now:, direction:, threshold_pct:, window_sec:, actual_change_pct:, step_pct:, tp_pct:)
        msk        = now.getlocal('+03:00')
        window_min = window_sec / 60

        record = {
          id: "#{msk.strftime('%Y%m%d%H%M%S')}_imp_#{instrument.ticker}_#{threshold_pct}_#{window_min}m",
          detected_at: msk.iso8601,
          date_str: msk.strftime('%Y-%m-%d'),
          uid: instrument.uid,
          ticker: instrument.ticker,
          threshold_pct: threshold_pct,
          window_min: window_min,
          actual_change_pct: actual_change_pct.round(2),
          direction: direction.to_s,
          entry_price: price.round(4),
          current_sign: direction == :long ? 1 : -1,
          current_lots: 1,
          current_entry: price.round(4),
          reversals: 0,
          realized_pct: 0.0,
          step_pct: step_pct,
          tp_pct: tp_pct
        }

        @lock.synchronize { @tracked_impulses << record }
        write_event(record.merge(event: 'detected'))
        Log.info format(
          '[IMP:WATCH] %s %s (порог %.2f%% / %dм, факт %+.2f%%) | Вход: %.2f | Сетка: %.2f%% / %.2f%%',
          instrument.ticker, direction.to_s.upcase, threshold_pct, window_min, actual_change_pct, price, step_pct, tp_pct
        ) if defined?(Log)
      end

      def update_tracked_impulses(uid, price, now)
        msk     = now.getlocal('+03:00')
        day_str = msk.strftime('%Y-%m-%d')
        mins    = msk.hour * 60 + msk.min
        eod     = mins >= (18 * 60 + 35)

        resolved = []

        @lock.synchronize do
          @tracked_impulses.reject! do |imp|
            if imp[:date_str] != day_str || eod
              resolved << finalize_impulse(imp, price, now, 'eod')
              next true
            end

            next false unless imp[:uid] == uid

            sign    = imp[:current_sign]
            pnl_pct = sign * ((price - imp[:current_entry]) / imp[:current_entry]) * 100.0

            if pnl_pct >= imp[:tp_pct]
              resolved << finalize_impulse(imp, price, now, 'take_profit')
              true
            elsif pnl_pct <= -imp[:step_pct]
              if imp[:reversals] >= @max_reversals
                resolved << finalize_impulse(imp, price, now, 'stop_loss')
                true
              else
                imp[:realized_pct] += pnl_pct * imp[:current_lots]
                imp[:reversals]    += 1
                imp[:current_lots] *= 2
                imp[:current_sign]  = -sign
                imp[:current_entry] = price
                false
              end
            else
              false
            end
          end
        end

        resolved.each do |res|
          write_event(res)
          Log.info format(
            '[IMP:RESULT] %s (%s) -> %s за %d мин | Перев.: %d | Итог: %+.2f%%',
            res[:ticker], res[:id], res[:outcome].upcase, res[:duration_min], res[:reversals], res[:net_lots_pct]
          ) if defined?(Log)
        end
      end

      def flush_expired_impulses(now)
        resolved = []
        @lock.synchronize do
          @tracked_impulses.reject! do |imp|
            last_p = PriceHistory.last_price(imp[:uid]) || imp[:current_entry]
            resolved << finalize_impulse(imp, last_p, now, 'eod')
            true
          end
        end
        resolved.each { |res| write_event(res) }
      end

      def finalize_impulse(imp, exit_price, now, outcome)
        msk         = now.getlocal('+03:00')
        detected_ts = Time.iso8601(imp[:detected_at])
        sign        = imp[:current_sign]
        open_pct    = sign * ((exit_price - imp[:current_entry]) / imp[:current_entry]) * 100.0
        total_pct   = imp[:realized_pct] + (open_pct * imp[:current_lots])

        imp.merge(
          event: 'resolved',
          outcome: outcome,
          resolved_at: msk.iso8601,
          exit_price: exit_price.round(4),
          net_lots_pct: total_pct.round(3),
          duration_min: ((now - detected_ts) / 60.0).round
        )
      end

      def write_event(payload)
        return if ENV['APP_ENV'] == 'test' || defined?(RSpec)

        log_dir = File.expand_path('../../../log', __dir__)
        FileUtils.mkdir_p(log_dir)
        file_path = File.join(log_dir, "impulses_#{payload[:date_str]}.jsonl")

        File.open(file_path, 'a') { |f| f.puts(JSON.generate(payload)) }
      rescue => e
        Log.warn "[IMP:WATCH] Ошибка записи: #{e.message}" if defined?(Log)
      end
    end
  end
end
