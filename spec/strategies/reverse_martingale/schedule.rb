module Strategies
  module ReverseMartingale
    class Schedule
      SKIP_OPEN_MINUTES              = 5   # пропускаем первые 5 минут после открытия (10:00 -> 10:05)
      STOP_NEW_BEFORE_CLOSE_MINUTES  = 100 # за 1 ч 40 мин до закрытия перестаем начинать новые циклы (17:00)
      SOFT_EXIT_BEFORE_CLOSE_MINUTES = 40  # за 40 мин до закрытия включаем мягкий безубыток (18:00)
      FORCE_CLOSE_BEFORE_CLOSE_MIN   = 5   # за 5 мин до закрытия принудительно закрываем всё (18:35)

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
        return :closed unless Services::SessionSchedule.open?(now)

        since_open = Services::SessionSchedule.minutes_since_open(now)
        to_close   = Services::SessionSchedule.minutes_to_close(now)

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
