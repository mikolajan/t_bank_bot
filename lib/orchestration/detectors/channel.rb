require 'json'
require 'fileutils'

module Orchestration
  module Detectors
    class Channel < Base
      DEFAULT_WINDOWS = [40, 60, 80].freeze

      def initialize(
        orchestrator:,
        instrument:,
        channel: nil,
        windows: DEFAULT_WINDOWS,
        min_economic_pct: 0.48,
        max_drift_ratio: 0.25,
        min_total_touches: 3,
        min_inside_ratio: 0.90,
        edge_zone_ratio: 0.15,
        cooldown_sec: 1800,
        shadow_only: true
      )
        super(orchestrator: orchestrator, instrument: instrument, channel: channel)
        @windows           = Array(windows).map(&:to_i)
        @min_economic_pct  = min_economic_pct.to_f
        @max_drift_ratio   = max_drift_ratio.to_f
        @min_total_touches = min_total_touches.to_i
        @min_inside_ratio  = min_inside_ratio.to_f
        @edge_zone_ratio   = edge_zone_ratio.to_f
        @cooldown_sec      = cooldown_sec.to_i
        @shadow_only       = shadow_only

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

        msk  = now.getlocal('+03:00')
        mins = msk.hour * 60 + msk.min
        return nil if mins < (10 * 60 + 45) || mins >= (16 * 60 + 30)

        uid = instrument.uid
        emitted_signal = nil

        @windows.each do |lookback|
          slot_key = "#{uid}_#{lookback}"
          next if @last_found_at[slot_key] && (now - @last_found_at[slot_key]) < @cooldown_sec

          bars = PriceHistory.closed_bars(uid, count: lookback)
          next if bars.size < lookback

          # ==============================================================================
          # [IMPORTANT: DO NOT REMOVE] АЛГОРИТМ ПОИСКА ГОРИЗОНТАЛЬНОГО КАНАЛА ПО КВАНТИЛЯМ
          # 1. Границы канала определяются не по абсолютным min/max (которые ломаются об
          #    одиночные минутные тени-выбросы), а по 5-му и 95-му перцентилям:
          #    - Пол (floor_price) = 5-й перцентиль массива low (отсекаем 5% нижних шпилек)
          #    - Потолок (ceil_price) = 95-й перцентиль массива high (отсекаем 5% верхних шпилек)
          # 2. Проверка удержания коридора (min_inside_ratio = 90%):
          #    Минимум 90% свечей в окне должны иметь цену закрытия (close) строго внутри
          #    [floor_price .. ceil_price]. Одиночные проколы тенями допустимы (ложный пробой),
          #    но если больше 10% свечей закрываются за пределами границ — боковика нет.
          # 3. Проверка горизонтальности (max_drift_ratio = 25%):
          #    Разница между текущей ценой и открытием первой свечи окна не должна превышать
          #    25% от высоты канала, иначе это направленный тренд, а не флэт.
          # 4. Подтверждение границ и отскока:
          #    - Минимум по 1 касанию верхней и нижней 25%-х полок и >= 3 касаний в сумме.
          #    - Вход выполняется только после того, как последняя закрытая свеча пощупала
          #      границу канала, а текущая цена развернулась внутрь коридора на >= 5% высоты.
          # ==============================================================================
          sorted_lows  = bars.map(&:low).sort
          sorted_highs = bars.map(&:high).sort
          floor_price  = percentile(sorted_lows, 0.05)
          ceil_price   = percentile(sorted_highs, 0.95)
          span         = ceil_price - floor_price
          next if floor_price <= 0 || span <= 0

          width_pct = (span / floor_price) * 100.0
          next if width_pct < @min_economic_pct

          inside_count = bars.count { |b| b.close >= floor_price && b.close <= ceil_price }
          next if (inside_count.to_f / bars.size) < @min_inside_ratio

          start_price = bars.first.open
          next if ((price - start_price).abs / span) > @max_drift_ratio

          upper_shelf = ceil_price  - (span * 0.25)
          lower_shelf = floor_price + (span * 0.25)
          top_touches = bars.count { |b| b.high >= upper_shelf }
          bot_touches = bars.count { |b| b.low  <= lower_shelf }
          next if top_touches < 1 || bot_touches < 1 || (top_touches + bot_touches) < @min_total_touches

          last_bar       = bars.last
          edge_zone      = span * @edge_zone_ratio
          bounce_confirm = span * 0.05

          direction = if last_bar.low <= (floor_price + edge_zone) &&
                         price >= (last_bar.low + bounce_confirm) &&
                         price <= (floor_price + edge_zone * 1.5)
                        :long
                      elsif last_bar.high >= (ceil_price - edge_zone) &&
                            price <= (last_bar.high - bounce_confirm) &&
                            price >= (ceil_price - edge_zone * 1.5)
                        :short
                      end
          next unless direction

          @last_found_at[slot_key] = now

          sign         = direction == :long ? 1 : -1
          tp_pct       = (width_pct * 0.75).round(2)
          st_pct       = (width_pct * 0.35).round(2)
          target_price = (price * (1.0 + sign * tp_pct / 100.0)).round(4)
          stop_price   = (price * (1.0 - sign * st_pct / 100.0)).round(4)

          record = {
            id: "#{msk.strftime('%Y%m%d%H%M%S')}_channel_#{instrument.ticker}_#{lookback}m",
            detected_at: msk.iso8601,
            date_str: msk.strftime('%Y-%m-%d'),
            uid: uid,
            ticker: instrument.ticker,
            lookback_bars: lookback,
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
            bot_touches: bot_touches,
            bars: bars.map { |b| { t: b.timestamp.getlocal('+03:00').strftime('%H:%M'), o: b.open, h: b.high, l: b.low, c: b.close } }
          }

          @lock.synchronize { @tracked_channels << record }
          write_event(record.merge(event: 'detected'))
          Log.info format(
            '[CHANNEL:WATCH] %s %s (%dм) | Ширина: %.2f%% [%.2f..%.2f] | Вход: %.2f | Цель: %.2f | Стоп: %.2f',
            instrument.ticker, direction.to_s.upcase, lookback, width_pct, floor_price, ceil_price, price, target_price, stop_price
          ) if defined?(Log)

          next if @shadow_only

          emitted_signal ||= {
            detector: detector_name,
            instrument: instrument,
            direction: direction,
            price: price,
            reason: format('Канал %dм %.2f%% [%.2f..%.2f] (%s)', lookback, width_pct, floor_price, ceil_price, instrument.ticker),
            options: {
              reverse_step_pct: st_pct,
              take_profit_pct: tp_pct
            }
          }
        end

        emitted_signal
      end

      private

      def percentile(sorted_values, pct)
        return 0.0 if sorted_values.empty?

        idx = ((sorted_values.size - 1) * pct).round
        sorted_values[idx].to_f
      end

      def update_tracked_channels(uid, price, now)
        msk     = now.getlocal('+03:00')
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
            '[CHANNEL:RESULT] %s (%s) -> %s за %d мин | Выход: %.2f (%+.2f%%)',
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
        msk         = now.getlocal('+03:00')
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
        Log.warn "[CHANNEL] Ошибка записи канала в файл: #{e.message}" if defined?(Log)
      end
    end
  end
end
