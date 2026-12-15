require 'time'

module Services
  class SessionSchedule
    MSK_OFFSET         = 3 * 3600 # UTC+3
    DEFAULT_EXCHANGE   = 'MOEX'.freeze
    FALLBACK_RETRY_SEC = 300
    DAYS_TO_FETCH      = 3

    DaySchedule = Struct.new(
      :date_str,
      :trading_day,
      :full_start_time,
      :full_end_time,
      :main_start_time,
      :main_end_time,
      :fallback,
      :fetched_at,
      keyword_init: true
    )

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

      # Идет ли сейчас основная торговая сессия (regular_trading_session_main)
      def main_session_open?(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return false unless day.trading_day && day.main_start_time && day.main_end_time

        now >= day.main_start_time && now < day.main_end_time
      end

      # Открыта ли площадка (включая аукционы открытия/закрытия)
      def open?(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return false unless day.trading_day && day.full_start_time && day.full_end_time

        now >= day.full_start_time && now < day.full_end_time
      end

      def minutes_since_main_open(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return nil unless day.trading_day && day.main_start_time

        ((now - day.main_start_time) / 60.0).floor
      end

      def minutes_to_main_close(now = Time.now, exchange: default_exchange)
        day = schedule_for(now, exchange: exchange)
        return nil unless day.trading_day && day.main_end_time

        ((day.main_end_time - now) / 60.0).ceil
      end

      def less_than_to_main_close?(minutes:, now: Time.now, exchange: default_exchange)
        remaining = minutes_to_main_close(now, exchange: exchange)
        return true if remaining.nil?

        remaining <= minutes
      end

      def reset_cache!
        init_state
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
        msk_now   = now.getutc + MSK_OFFSET
        date_str  = msk_now.strftime('%Y-%m-%d')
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

        start_of_day = Time.iso8601("#{date_str}T00:00:00+03:00")
        from_time    = [now, start_of_day].max
        to_time      = Time.iso8601("#{date_str}T23:59:59+03:00") + (DAYS_TO_FETCH - 1) * 86_400

        from_ts = Google::Protobuf::Timestamp.new(seconds: from_time.to_i)
        to_ts   = Google::Protobuf::Timestamp.new(seconds: to_time.to_i)

        response = @instruments_service.trading_schedules(exchange: exchange, from: from_ts, to: to_ts)
        schedule = response.exchanges.find { |e| e.exchange.to_s.upcase == exchange.to_s.upcase } || response.exchanges.first

        raise "Пустое расписание для площадки #{exchange}" unless schedule&.days&.any?

        schedule.days.each do |day_info|
          d_time = proto_to_time(day_info.date)
          next unless d_time

          d_str = (d_time.getutc + MSK_OFFSET).strftime('%Y-%m-%d')
          @cache["#{exchange}:#{d_str}"] = build_day_schedule(day_info, d_str, now, exchange)
        end

        @cache["#{exchange}:#{date_str}"] || build_fallback_schedule(date_str, msk_now, now)
      rescue => e
        Log.warn "[SCHEDULE] Не удалось получить расписание #{exchange} из API (#{e.message}). Используем резервное расписание."
        build_fallback_schedule(date_str, msk_now, now)
      end

      def build_day_schedule(day_info, d_str, now, exchange)
        unless day_info.is_trading_day
          Log.info "[SCHEDULE] Биржа #{exchange} (#{d_str}): выходной / неторговый день."
          return DaySchedule.new(date_str: d_str, trading_day: false, fallback: false, fetched_at: now)
        end

        main_interval = day_info.intervals&.find { |i| i.type == 'regular_trading_session_main' }&.interval
        main_start    = proto_to_time(main_interval&.start_ts) || proto_to_time(day_info.start_time)
        main_end      = proto_to_time(main_interval&.end_ts)   || proto_to_time(day_info.end_time)

        all_starts = [proto_to_time(day_info.start_time), *(day_info.intervals || []).map { |i| proto_to_time(i.interval&.start_ts) }].compact
        all_ends   = [proto_to_time(day_info.end_time),   *(day_info.intervals || []).map { |i| proto_to_time(i.interval&.end_ts) }].compact
        full_start = all_starts.min || main_start
        full_end   = all_ends.max   || main_end

        Log.info format(
          '[SCHEDULE] Расписание %s на %s: основная %s - %s МСК (полная %s - %s МСК)',
          exchange,
          d_str,
          fmt_msk(main_start),
          fmt_msk(main_end),
          fmt_msk(full_start),
          fmt_msk(full_end)
        )

        DaySchedule.new(
          date_str: d_str,
          trading_day: true,
          full_start_time: full_start,
          full_end_time: full_end,
          main_start_time: main_start,
          main_end_time: main_end,
          fallback: false,
          fetched_at: now
        )
      end

      def build_fallback_schedule(date_str, msk_now, now)
        if msk_now.saturday? || msk_now.sunday?
          return DaySchedule.new(date_str: date_str, trading_day: false, fallback: true, fetched_at: now)
        end

        main_start = Time.iso8601("#{date_str}T09:10:00+03:00")
        main_end   = Time.iso8601("#{date_str}T18:55:00+03:00")

        DaySchedule.new(
          date_str: date_str,
          trading_day: true,
          full_start_time: main_start,
          full_end_time: main_end,
          main_start_time: main_start,
          main_end_time: main_end,
          fallback: true,
          fetched_at: now
        )
      end

      def proto_to_time(ts)
        return nil unless ts

        Time.at(ts.seconds, ts.nanos / 1000.0).utc
      end

      def fmt_msk(time)
        return '--:--' unless time

        (time.getutc + MSK_OFFSET).strftime('%H:%M')
      end
    end
  end
end
