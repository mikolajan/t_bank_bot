module Services
  class SessionSchedule
    START_MINS     = 10 * 60 + 5  # 10:05 МСК
    STOP_NEW_MINS  = 17 * 60      # 17:00 МСК
    SOFT_EXIT_MINS = 18 * 60      # 18:00 МСК
    CLOSE_MINS     = 18 * 60 + 35 # 18:35 МСК

    # Возвращает режим работы для текущего времени:
    # :open_new    - разрешено открывать новые циклы (10:05 - 17:00 МСК)
    # :finish_only - только доигрываем текущий цикл (17:00 - 18:00 МСК)
    # :soft_exit   - доигрываем + закрываем при выходе серии в безубыток (18:00 - 18:35 МСК)
    # :closed      - вне торговой сессии или выходные (закрыть позицию и ждать)
    def self.mode(now = Time.now)
      return :closed if now.saturday? || now.sunday?

      mins = now.hour * 60 + now.min
      return :closed      if mins < START_MINS || mins >= CLOSE_MINS
      return :open_new    if mins < STOP_NEW_MINS
      return :finish_only if mins < SOFT_EXIT_MINS

      :soft_exit
    end
  end
end
