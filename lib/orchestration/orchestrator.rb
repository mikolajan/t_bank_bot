module Orchestration
  class Orchestrator
    DEFAULT_MAX_TOTAL_STRATEGIES = 4
    DEFAULT_MAX_PER_SLOT         = 2
    DEFAULT_MIN_PRICE_DIFF_PCT   = 0.35
    DEFAULT_COOLDOWN_SEC         = 900 # 15 минут паузы после закрытия всех стратегий в слоте

    def initialize(
      channel:,
      active_strategies:,
      max_total_strategies: DEFAULT_MAX_TOTAL_STRATEGIES,
      max_per_slot: DEFAULT_MAX_PER_SLOT,
      min_price_diff_pct: DEFAULT_MIN_PRICE_DIFF_PCT,
      cooldown_sec: DEFAULT_COOLDOWN_SEC,
      schedule: Strategies::ReverseMartingale::Schedule.new
    )
      @channel              = channel
      @active_strategies    = active_strategies
      @max_total_strategies = max_total_strategies.to_i
      @max_per_slot         = max_per_slot.to_i
      @min_price_diff_pct   = min_price_diff_pct.to_f
      @cooldown_sec         = cooldown_sec.to_i
      @schedule             = schedule
      @lock                 = Mutex.new
      @slots                = Hash.new { |h, k| h[k] = [] } # { [detector, uid] => [{ strategy:, entry_price: }, ...] }
      @last_finished_at     = {}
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

        # Регистрируем в @slots только стратегии детекторов (формат: ДДММГГГГЧЧММСС_детектор_...)
        if det_name && uid
          slot_key = [det_name.to_s, uid.to_s]
          already_registered = @slots[slot_key].any? { |item| item[:strategy] == strategy }
          @slots[slot_key] << { strategy: strategy, entry_price: price } unless already_registered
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

      @slots.each do |slot_key, entries|
        before_size = entries.size
        entries.reject! { |item| item[:strategy].stopped? }

        if before_size.positive? && entries.empty?
          @last_finished_at[slot_key] = now
        end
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
      options        = build_options(signal, now)
      strategy_class = signal.fetch(:strategy_class)

      Log.info "[ORCHESTRATOR] Запуск #{strategy_class} [#{options[:strategy_id]}] | Причина: #{signal[:reason]}" if defined?(Log)

      strategy = strategy_class.call(@channel, **options)
      @active_strategies << strategy
      @slots[slot_key] << { strategy: strategy, entry_price: signal_price }
      strategy
    end

    def build_options(signal, now)
      base_opts  = signal.fetch(:options).dup
      instrument = signal.fetch(:instrument)
      step_str   = base_opts[:reverse_step_pct].to_s.tr('.', '')
      tp_str     = base_opts[:take_profit_pct].to_s.tr('.', '')

      base_opts[:strategy_id] ||= "#{now.strftime('%d%m%Y%H%M%S')}_#{signal[:detector]}_#{instrument.ticker}_#{step_str}_#{tp_str}"
      base_opts[:instrument]  ||= instrument
      base_opts
    end
  end
end
