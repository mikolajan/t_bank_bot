module Services
  class SessionSchedule
    def initialize(
      enabled: true,
      session_start: '10:05',
      stop_new_cycle: '17:00',
      soft_exit_time: '18:00',
      force_close: '18:35'
    )
      @enabled        = enabled
      @start_mins     = parse_minutes(session_start)
      @stop_new_mins  = parse_minutes(stop_new_cycle)
      @soft_exit_mins = parse_minutes(soft_exit_time)
      @close_mins     = parse_minutes(force_close)
    end

    # Возвращает режим работы для текущего времени:
    # :open_new    - разрешено открывать новые циклы (10:05 - 17:00 МСК)
    # :finish_only - только доигрываем текущий цикл (17:00 - 18:00 МСК)
    # :soft_exit   - доигрываем + закрываем при выходе серии в безубыток (18:00 - 18:35 МСК)
    # :closed      - вне торговой сессии или выходные (закрыть позицию и ждать)
    def mode(now = Time.now)
      return :open_new unless @enabled
      return :closed if now.saturday? || now.sunday?

      mins = now.hour * 60 + now.min
      return :closed      if mins < @start_mins || mins >= @close_mins
      return :open_new    if mins < @stop_new_mins
      return :finish_only if mins < @soft_exit_mins

      :soft_exit
    end

    def summary
      return '24/7' unless @enabled

      format(
        '%s-%s МСК (новые до %s, мягкий выход %s, пн-пт)',
        fmt(@start_mins), fmt(@close_mins), fmt(@stop_new_mins), fmt(@soft_exit_mins)
      )
    end

    private

    def parse_minutes(hh_mm)
      h, m = hh_mm.to_s.split(':').map(&:to_i)
      h * 60 + m
    end

    def fmt(total_mins) = format('%02d:%02d', total_mins / 60, total_mins % 60)
  end
end
