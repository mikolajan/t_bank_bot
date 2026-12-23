require 'json'
require 'fileutils'

module Orchestration
  module Detectors
    class Range < Base
      MSK_OFFSET = 3 * 3600

      def initialize(
        orchestrator:,
        instruments:,
        channel: nil,
        lookback_bars: 25,
        min_economic_pct: 0.45,
        max_drift_ratio: 0.25,
        min_touches: 2,
        edge_zone_ratio: 0.10,
        cooldown_sec: 1800,
        shadow_only: true
      )
        super(orchestrator: orchestrator, instruments: instruments, channel: channel)
        @lookback_bars    = lookback_bars.to_i
        @min_economic_pct = min_economic_pct.to_f
        @max_drift_ratio  = max_drift_ratio.to_f
        @min_touches      = min_touches.to_i
        @edge_zone_ratio  = edge_zone_ratio.to_f
        @cooldown_sec     = cooldown_sec.to_i
        @shadow_only      = shadow_only

        @lock             = Mutex.new
        @last_found_at    = {}
        @tracked_channels = []
      end

      def stop
        flush_expired_channels(Time.now, force_eod: true)
        super
      end

      protected

      def evaluate(instrument, price, now)
        update_tracked_channels(instrument.uid, price, now)

        msk  = now.getutc + MSK_OFFSET
        mins = msk.hour * 60 + msk.min
        return nil if mins < (10 * 60 + 20) || mins >= (16 * 60 + 15)

        uid = instrument.uid
        return nil if @last_found_at[uid] && (now - @last_found_at[uid]) < @cooldown_sec

        bars = PriceHistory.closed_bars(uid, count: @lookback_bars)
        return nil if bars.size < @lookback_bars

        floor_price = bars.map(&:low).min
        ceil_price  = bars.map(&:high).max
        span        = ceil_price - floor_price
        return nil if floor_price <= 0 || span <= 0

        width_pct = (span / floor_price) * 100.0
        return nil if width_pct < @min_economic_pct

        # Отсутствие тренда: сдвиг цены от начала окна не превышает 25% от высоты канала
        start_price = bars.first.open
        return nil if ((price - start_price).abs / span) > @max_drift_ratio

        # Минимум 2 касания верхней и нижней полок канала
        upper_shelf = ceil_price  - (span * 0.25)
        lower_shelf = floor_price + (span * 0.25)
        top_touches = bars.count { |b| b.high >= upper_shelf }
        bot_touches = bars.count { |b| b.low  <= lower_shelf }
        return nil if top_touches < @min_touches || bot_touches < @min_touches

        # Вход строго внутри границ канала (в пределах 10% от стенки, без входа против уже начавшегося пробоя)
        edge_zone = span * @edge_zone_ratio
        direction = if price >= floor_price && (price - floor_price) <= edge_zone
                      :long
                    elsif price <= ceil_price && (ceil_price - price) <= edge_zone
                      :short
                    end
        return nil unless direction

        @last_found_at[uid] = now

        sign         = direction == :long ? 1 : -1
        tp_pct       = (width_pct * 0.75).round(2)
        st_pct       = (width_pct * 0.35).round(2)
        target_price = (price * (1.0 + sign * tp_pct / 100.0)).round(4)
        stop_price   = (price * (1.0 - sign * st_pct / 100.0)).round(4)

        record = {
          id: "#{msk.strftime('%Y%m%d%H%M%S')}_range_#{instrument.ticker}",
          detected_at: msk.iso8601,
          date_str: msk.strftime('%Y-%m-%d'),
          uid: uid,
          ticker: instrument.ticker,
          direction: direction.to_s,
          width_pct: width_pct.round(2),
          floor_price: floor_price.round(4),
          ceil_price: ceil_price.round(4),
          entry_price: price.round(4),
          target_price: target_price,
          stop_price: stop_price,
          tp_pct: tp_pct,
          st_pct: st_pct,
          top_touches: top_touches,
          bot_touches: bot_touches
        }

        @lock.synchronize { @tracked_channels << record }
        write_event(record.merge(event: 'detected'))
        Log.info format(
          '[RANGE:WATCH] %s %s | Ширина: %.2f%% [%.2f..%.2f] | Вход: %.2f | Цель: %.2f | Стоп: %.2f',
          instrument.ticker, direction.to_s.upcase, width_pct, floor_price, ceil_price, price, target_price, stop_price
        ) if defined?(Log)

        return nil if @shadow_only

        {
          detector: detector_name,
          instrument: instrument,
          direction: direction,
          price: price,
          reason: format('Канал %.2f%% [%.2f..%.2f] (%s)', width_pct, floor_price, ceil_price, instrument.ticker),
          options: {
            reverse_step_pct: st_pct,
            take_profit_pct: tp_pct
          }
        }
      end

      private

      def update_tracked_channels(uid, price, now)
        msk     = now.getutc + MSK_OFFSET
        day_str = msk.strftime('%Y-%m-%d')
        mins    = msk.hour * 60 + msk.min
        eod     = mins >= (18 * 60 + 35)

        resolved = []

        @lock.synchronize do
          @tracked_channels.reject! do |ch|
            if ch[:date_str] != day_str || eod
              resolved << finalize_channel(ch, price, now, 'expired')
              next true
            end

            next false unless ch[:uid] == uid

            sign    = ch[:direction] == 'long' ? 1 : -1
            pnl_pct = sign * ((price - ch[:entry_price]) / ch[:entry_price]) * 100.0

            if pnl_pct >= ch[:tp_pct]
              resolved << finalize_channel(ch, price, now, 'bounce')
              true
            elsif pnl_pct <= -ch[:st_pct]
              resolved << finalize_channel(ch, price, now, 'breakout')
              true
            else
              false
            end
          end
        end

        resolved.each do |res|
          write_event(res)
          Log.info format(
            '[RANGE:RESULT] %s (%s) -> %s за %d мин | Выход: %.2f (%+.2f%%)',
            res[:ticker], res[:id], res[:outcome].upcase, res[:duration_min], res[:exit_price], res[:result_pct]
          ) if defined?(Log)
        end
      end

      def flush_expired_channels(now, force_eod: false)
        resolved = []
        @lock.synchronize do
          @tracked_channels.reject! do |ch|
            next false unless force_eod

            last_p = PriceHistory.last_price(ch[:uid]) || ch[:entry_price]
            resolved << finalize_channel(ch, last_p, now, 'expired')
            true
          end
        end
        resolved.each { |res| write_event(res) }
      end

      def finalize_channel(ch, exit_price, now, outcome)
        msk         = now.getutc + MSK_OFFSET
        detected_ts = Time.iso8601(ch[:detected_at])
        sign        = ch[:direction] == 'long' ? 1 : -1
        result_pct  = sign * ((exit_price - ch[:entry_price]) / ch[:entry_price]) * 100.0

        ch.merge(
          event: 'resolved',
          outcome: outcome,
          resolved_at: msk.iso8601,
          exit_price: exit_price.round(4),
          result_pct: result_pct.round(3),
          duration_min: ((now - detected_ts) / 60.0).round
        )
      end

      def write_event(payload)
        return if ENV['APP_ENV'] == 'test' || defined?(RSpec)

        log_dir = File.expand_path('../../../log', __dir__)
        FileUtils.mkdir_p(log_dir)
        file_path = File.join(log_dir, "channels_#{payload[:date_str]}.jsonl")

        File.open(file_path, 'a') do |f|
          f.puts(JSON.generate(payload))
        end
      rescue => e
        Log.warn "[RANGE] Ошибка записи канала в файл: #{e.message}" if defined?(Log)
      end
    end
  end
end
