module Strategies
  module ReverseMartingale
    class Schedule
      SKIP_OPEN_MINUTES              = 70  # 09:10 + 70 мин  = 10:20 МСК (старт дневного стакана + 15 мин)
      STOP_NEW_BEFORE_CLOSE_MINUTES  = 160 # 18:55 - 175 мин = 16:15 МСК (перестаем открывать новые циклы)
      SOFT_EXIT_BEFORE_CLOSE_MINUTES = 55  # 18:55 - 55 мин  = 18:00 МСК (мягкий выход в безубыток)
      FORCE_CLOSE_BEFORE_CLOSE_MIN   = 20  # 18:55 - 20 мин  = 18:35 МСК (закрытие перед вечерним клирингом)

      def initialize(
        skip_open_minutes: SKIP_OPEN_MINUTES,
        stop_new_before_close_minutes: STOP_NEW_BEFORE_CLOSE_MINUTES,
        soft_exit_before_close_minutes: SOFT_EXIT_BEFORE_CLOSE_MINUTES,
        force_close_before_close_minutes: FORCE_CLOSE_BEFORE_CLOSE_MIN
      )
        @skip_open_min   = skip_open_minutes
        @stop_new_min    = stop_new_before_close_minutes
        @soft_exit_min   = soft_exit_before_close_minutes
        @force_close_min = force_close_before_close_minutes
      end

      def mode(now = Time.now)
        return :closed unless Services::SessionSchedule.main_session_open?(now)

        since_open = Services::SessionSchedule.minutes_since_main_open(now)
        to_close   = Services::SessionSchedule.minutes_to_main_close(now)

        return :closed      if since_open.nil? || to_close.nil?
        return :closed      if since_open < @skip_open_min
        return :closed      if to_close <= @force_close_min
        return :soft_exit   if to_close <= @soft_exit_min
        return :finish_only if to_close <= @stop_new_min

        :open_new
      end
    end
  end
end
