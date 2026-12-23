module Orchestration
  class Orchestrator
    DEFAULT_MAX_TOTAL_STRATEGIES = 4
    DEFAULT_MAX_PER_SLOT         = 2
    DEFAULT_MIN_PRICE_DIFF_PCT   = 0.35
    DEFAULT_COOLDOWN_SEC         = 900 # 15 минут паузы после закрытия всех стратегий в слоте

    DEFAULT_ROUTES = {
      'impulse' => Strategies::ReverseMartingaleStrategy,
      'channel' => Strategies::ReverseMartingaleStrategy
    }.freeze

    def initialize(
      channel:,
      active_strategies:,
      routes: DEFAULT_ROUTES,
      max_total_strategies: DEFAULT_MAX_TOTAL_STRATEGIES,
      max_per_slot: DEFAULT_MAX_PER_SLOT,
      min_price_diff_pct: DEFAULT_MIN_PRICE_DIFF_PCT,
      cooldown_sec: DEFAULT_COOLDOWN_SEC,
      schedule: Strategies::ReverseMartingale::Schedule.new
    )
      @channel              = channel
      @active_strategies    = active_strategies
      @routes               = routes.transform_keys(&:to_s)
      @max_total_strategies = max_total_strategies.to_i
      @max_per_slot         = max_per_slot.to_i
      @min_price_diff_pct   = min_price_diff_pct.to_f
      @cooldown_sec         = cooldown_sec.to_i
      @schedule             = schedule
      @lock                 = Mutex.new
      @slots                = Hash.new { |h, k| h[k] = [] } # { [detector, uid] => [{ strategy:, entry_price: }, ...] }
      @detectors            = {} # { [detector_name, uid] => detector }
      @last_finished_at     = {}
    end

    def register_detector(detector)
      return unless detector&.instrument

      @lock.synchronize do
        slot_key = [detector.detector_name.to_s, detector.instrument.uid.to_s]
        @detectors[slot_key] = detector
        sync_detector_state!(slot_key, Time.now)
      end
    end

    def on_signal(signal, now = Time.now)
      return nil unless signal

      @lock.synchronize do
        cleanup_finished_strategies!(now)

        return nil unless @schedule.mode(now) == :open_new
        return nil if @active_strategies.size >= @max_total_strategies

        slot_key     = [signal[:detector].to_s, signal[:instrument].uid.to_s]
        slot_entries = @slots[slot_key]

        return nil if slot_entries.size >= @max_per_slot
        return nil if slot_entries.empty? && in_cooldown?(slot_key, now)

        signal_price = signal[:price]&.to_f
        return nil unless distinct_from_existing?(slot_entries, signal_price)

        launch_strategy(signal, slot_key, signal_price, now)
      end
    rescue => e
      Log.error "[ORCHESTRATOR] Ошибка запуска стратегии по сигналу #{signal.inspect}: #{e.message}" if defined?(Log)
      nil
    end

    def register_existing(strategy, detector: nil)
      return if strategy.nil? || strategy.stopped?

      @lock.synchronize do
        @active_strategies << strategy unless @active_strategies.include?(strategy)

        state    = strategy.respond_to?(:state) ? strategy.state : strategy.instance_variable_get(:@state)
        det_name = detector || extract_detector_name(state&.strategy_id)
        uid      = state&.options&.dig(:instrument_uid)
        price    = state&.entry_price

        if det_name && uid
          slot_key = [det_name.to_s, uid.to_s]
          already_registered = @slots[slot_key].any? { |item| item[:strategy] == strategy }
          @slots[slot_key] << { strategy: strategy, entry_price: price } unless already_registered
          sync_detector_state!(slot_key, Time.now)
        end
      end
    end

    def active_count
      @lock.synchronize do
        cleanup_finished_strategies!(Time.now)
        @active_strategies.size
      end
    end

    private

    def extract_detector_name(strategy_id)
      parts = strategy_id.to_s.split('_')
      return parts[1] if parts.size >= 3 && parts[0].match?(/\A\d{14}\z/)

      nil
    end

    def cleanup_finished_strategies!(now)
      @active_strategies.reject!(&:stopped?)

      all_keys = (@slots.keys + @detectors.keys).uniq
      all_keys.each do |slot_key|
        entries     = @slots[slot_key]
        before_size = entries.size
        entries.reject! { |item| item[:strategy].stopped? }

        if before_size.positive? && entries.empty?
          @last_finished_at[slot_key] = now
        end

        sync_detector_state!(slot_key, now)
      end
    end

    def sync_detector_state!(slot_key, now)
      detector = @detectors[slot_key]
      return unless detector

      entries = @slots[slot_key]
      if entries.size >= @max_per_slot
        detector.disable!('слот занят активной сделкой')
      elsif entries.empty? && in_cooldown?(slot_key, now)
        detector.disable!('кулдаун после закрытия сделки', until_time: @last_finished_at[slot_key] + @cooldown_sec)
      else
        detector.enable!
      end
    end

    def distinct_from_existing?(slot_entries, signal_price)
      return true if slot_entries.empty?
      return false if signal_price.nil? || signal_price <= 0

      slot_entries.all? do |item|
        existing_price = item[:entry_price]
        next true if existing_price.nil? || existing_price <= 0

        diff_pct = ((signal_price - existing_price).abs / existing_price) * 100.0
        diff_pct >= @min_price_diff_pct
      end
    end

    def in_cooldown?(slot_key, now)
      finished_at = @last_finished_at[slot_key]
      return false unless finished_at

      (now - finished_at) < @cooldown_sec
    end

    def launch_strategy(signal, slot_key, signal_price, now)
      detector_name  = signal[:detector].to_s
      strategy_class = signal[:strategy_class] || @routes.fetch(detector_name)
      options        = build_options(signal, now)

      Log.info "[ORCHESTRATOR] Сигнал #{detector_name} (#{signal[:instrument].ticker}) -> #{strategy_class} | Причина: #{signal[:reason]}" if defined?(Log)

      strategy = strategy_class.call(@channel, **options)
      @active_strategies << strategy
      @slots[slot_key] << { strategy: strategy, entry_price: signal_price }
      sync_detector_state!(slot_key, now)
      strategy
    end

    def build_options(signal, now)
      instrument = signal.fetch(:instrument)
      extra_opts = (signal[:options] || {}).dup

      {
        detector: signal[:detector].to_s,
        instrument: instrument,
        instrument_uid: instrument.uid,
        initial_direction: signal[:direction] || extra_opts[:initial_direction],
        started_at: now
      }.compact.merge(extra_opts)
    end
  end
end
