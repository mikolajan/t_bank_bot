module Orchestration
  class PriceHistory
    # TICKS_RETENTION_SEC = 600 # храним сырые тики за последние 10 минут
    TICKS_RETENTION_SEC = 1200 # храним сырые тики за последние 20 минут для теста Detectors::Imp
    MAX_BARS_COUNT      = 60  # храним 60 минутных свечей (1 час)

    Bar = Struct.new(:minute_ts, :open, :high, :low, :close, :ticks, keyword_init: true)

    class << self
      def instance = @instance ||= new
      def title = 'История цен'

      def start(instruments, channel:)
        init_state
        Array(instruments).each do |instrument|
          uid = instrument.uid
          next if @subscriptions.key?(uid)

          @subscriptions[uid] = Brokers::Registry.subscribe(
            broker_class: Brokers::MarketDataStreamBroker,
            channel: channel,
            key: uid,
            strategy: instance
          )
        end
        self
      end

      def stop
        init_state
        @subscriptions.each do |uid, _sub|
          Brokers::Registry.unsubscribe(
            broker_class: Brokers::MarketDataStreamBroker,
            key: uid,
            strategy: instance
          )
        end
        @subscriptions.clear
      end

      def record_tick(uid, price, now = Time.now)
        init_state
        ts = now.to_f
        p  = price.to_f

        @mutex.synchronize do
          record_raw_tick(uid, ts, p)
          record_minute_bar(uid, ts, p)
        end
      end

      def ticks(uid, seconds: TICKS_RETENTION_SEC, now: Time.now)
        init_state
        cutoff = now.to_f - seconds.to_f

        @mutex.synchronize do
          (@ticks[uid] || []).select { |entry| entry[0] >= cutoff }
        end
      end

      def closed_bars(uid, count: 25)
        init_state
        @mutex.synchronize do
          all = @bars[uid] || []
          return [] if all.size < 2

          all[0...-1].last(count)
        end
      end

      def last_price(uid)
        init_state
        @mutex.synchronize { @ticks[uid]&.last&.at(1) }
      end

      def load_bars(uid, bars)
        init_state
        @mutex.synchronize do
          @bars[uid] = bars.sort_by(&:minute_ts).last(MAX_BARS_COUNT)
        end
      end

      def warmup(instruments:, market_data_service:, now: Time.now)
        init_state
        Array(instruments).each do |instrument|
          uid = instrument.uid
          response = market_data_service.get_candles(
            instrument_id: uid,
            from: Time.at(now.to_i - (MAX_BARS_COUNT * 60)).utc,
            to: now.utc,
            interval: :CANDLE_INTERVAL_1_MIN
          )

          candles = response.respond_to?(:candles) ? response.candles : Array(response)
          bars = candles.map do |c|
            Bar.new(
              minute_ts: (c.time.seconds / 60) * 60,
              open: quotation_to_f(c.open),
              high: quotation_to_f(c.high),
              low: quotation_to_f(c.low),
              close: quotation_to_f(c.close),
              ticks: 1
            )
          end

          load_bars(uid, bars)

          recent_bars = bars.select { |b| b.minute_ts >= (now.to_i - TICKS_RETENTION_SEC) }
          @mutex.synchronize do
            recent_bars.each { |b| record_raw_tick(uid, b.minute_ts.to_f, b.close) }
          end

          Log.info "[HISTORY] Прогрето #{bars.size} минутных свечей для #{instrument.ticker}" if defined?(Log)
        rescue => e
          Log.warn "[HISTORY] Не удалось прогреть историю для #{instrument.ticker}: #{e.message}" if defined?(Log)
        end
      end

      def reset!(uid = nil)
        init_state
        @mutex.synchronize do
          if uid
            @ticks.delete(uid)
            @bars.delete(uid)
          else
            @ticks.clear
            @bars.clear
          end
        end
      end

      private

      def init_state
        @mutex         ||= Mutex.new
        @ticks         ||= Hash.new { |h, k| h[k] = [] }
        @bars          ||= Hash.new { |h, k| h[k] = [] }
        @subscriptions ||= {}
      end

      def quotation_to_f(q)
        return 0.0 unless q

        q.units.to_f + (q.nano.to_f / 1_000_000_000)
      end

      def record_raw_tick(uid, ts, price)
        list = @ticks[uid]
        list << [ts, price]
        cutoff = ts - TICKS_RETENTION_SEC
        list.shift while list.size > 1 && list.first[0] < cutoff
      end

      def record_minute_bar(uid, ts, price)
        minute_ts = (ts.to_i / 60) * 60
        list      = @bars[uid]
        current   = list.last

        if current && current.minute_ts == minute_ts
          current.high   = price if price > current.high
          current.low    = price if price < current.low
          current.close  = price
          current.ticks += 1
        else
          list << Bar.new(
            minute_ts: minute_ts,
            open: price,
            high: price,
            low: price,
            close: price,
            ticks: 1
          )
          list.shift while list.size > MAX_BARS_COUNT
        end
      end
    end

    def record_tick(uid, price, now = Time.now)
      self.class.record_tick(uid, price, now)
    end
    alias handle_new_price record_tick
    alias on_new_price record_tick
    alias call record_tick

    def title = self.class.title
    def extract_uids(items) = Array(items).map { |i| i.respond_to?(:uid) ? i.uid : i.to_s }
  end
end
