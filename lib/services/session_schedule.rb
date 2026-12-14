require 'time'

module Services
  class SessionSchedule
    MSK_OFFSET        = 3 * 3600 # UTC+3
    DEFAULT_EXCHANGE  = 'MOEX'.freeze
    FALLBACK_RETRY_SEC = 300

    DaySchedule = Struct.new(:date_str, :trading_day, :start_time, :end_time, :fallback, :fetched_at, keyword_init: true)

    class << self
      def configure(instruments_service:, exchange: DEFAULT_EXCHANGE)
        init_state

        @mutex.synchronize do
          @instruments_service = instruments_service
          @exchange            = exchange
        end
      end

      def trading_day?(now = Time.now, exchange: default_exchange)
        schedule_for(now, exchange: exchange).trading_day
      end

      def open?(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return false unless day.trading_day && day.start_time && day.end_time

        now >= day.start_time && now < day.end_time
      end

      def minutes_since_open(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return nil unless day.trading_day && day.start_time

        ((now - day.start_time) / 60.0).floor
      end

      def minutes_to_close(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return nil unless day.trading_day && day.end_time

        ((day.end_time - now) / 60.0).ceil
      end

      def less_than_to_close?(minutes:, now: Time.now, exchange: default_exchange)
        remaining = minutes_to_close(now, exchange: exchange)
        return true if remaining.nil?

        remaining <= minutes
      end

      def reset_cache!
        @mutex.synchronize { @cache = {} }
      end

      private

      def init_state
        @mutex ||= Mutex.new
        @cache ||= {}
      end

      def default_exchange
        init_state
        @exchange || DEFAULT_EXCHANGE
      end

      def schedule_for(now, exchange:)
        init_state
        msk_now  = now.getutc + MSK_OFFSET
        date_str = msk_now.strftime('%Y-%m-%d')
        cache_key = "#{exchange}:#{date_str}"

        @mutex.synchronize do
          cached = @cache[cache_key]
          if cached && (!cached.fallback || (now - cached.fetched_at) < FALLBACK_RETRY_SEC)
            return cached
          end

          @cache[cache_key] = fetch_from_api(date_str, msk_now, now, exchange)
        end
      end

      def fetch_from_api(date_str, msk_now, now, exchange)
        raise 'InstrumentsService не настроен в SessionSchedule' unless @instruments_service

        from_ts = Google::Protobuf::Timestamp.new(seconds: Time.iso8601("#{date_str}T00:00:00+03:00").to_i)
        to_ts   = Google::Protobuf::Timestamp.new(seconds: Time.iso8601("#{date_str}T23:59:59+03:00").to_i)

        response = @instruments_service.trading_schedules(exchange: exchange, from: from_ts, to: to_ts)
        schedule = response.exchanges.find { |e| e.exchange.to_s.upcase == exchange.to_s.upcase } || response.exchanges.first
        day_info = schedule&.days&.first

        raise "Пустое расписание для площадки #{exchange} на #{date_str}" unless day_info

        unless day_info.is_trading_day
          Log.info "[SCHEDULE] Биржа #{exchange} (#{date_str}): выходной / неторговый день."
          return DaySchedule.new(date_str: date_str, trading_day: false, fallback: false, fetched_at: now)
        end

        start_time = proto_to_time(day_info.start_time)
        end_time   = proto_to_time(day_info.end_time)

        Log.info format(
          '[SCHEDULE] Расписание %s на %s загружено: %s - %s МСК',
          exchange,
          date_str,
          (start_time.getutc + MSK_OFFSET).strftime('%H:%M'),
          (end_time.getutc + MSK_OFFSET).strftime('%H:%M')
        )

        DaySchedule.new(
          date_str: date_str,
          trading_day: true,
          start_time: start_time,
          end_time: end_time,
          fallback: false,
          fetched_at: now
        )
      rescue => e
        Log.warn "[SCHEDULE] Не удалось получить расписание #{exchange} из API (#{e.message}). Используем резервное расписание."
        build_fallback_schedule(date_str, msk_now, now)
      end

      def build_fallback_schedule(date_str, msk_now, now)
        if msk_now.saturday? || msk_now.sunday?
          return DaySchedule.new(date_str: date_str, trading_day: false, fallback: true, fetched_at: now)
        end

        DaySchedule.new(
          date_str: date_str,
          trading_day: true,
          start_time: Time.iso8601("#{date_str}T10:00:00+03:00"),
          end_time: Time.iso8601("#{date_str}T18:40:00+03:00"),
          fallback: true,
          fetched_at: now
        )
      end

      def proto_to_time(ts)
        return nil unless ts

        Time.at(ts.seconds, ts.nanos / 1000.0).utc
      end
    end
  end
end
