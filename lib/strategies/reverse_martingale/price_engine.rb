module Strategies
  module ReverseMartingale
    class PriceEngine
      def initialize(
        state:,
        base_lots: 1,
        take_profit_pct: 0.45,
        reverse_step_pct: 0.20,
        max_reversals: 2,
        max_cycles: 0,
        initial_direction: :long
      )
        @state             = state
        @base_lots         = base_lots.to_i
        @take_profit_ratio = take_profit_pct.to_f / 100.0
        @reverse_ratio     = reverse_step_pct.to_f / 100.0
        @max_reversals     = max_reversals.to_i
        @max_lots          = @base_lots * (2**@max_reversals)
        @max_cycles        = max_cycles.to_i
        @initial_sign      = initial_direction.to_s.strip.downcase == 'short' ? -1 : 1
      end

      def summary
        cycles_label = @max_cycles.positive? ? @max_cycles : '∞'
        dir_label    = @initial_sign.positive? ? 'LONG' : 'SHORT'

        format(
          'база: %d лот(ов) | тейк: +%.2f%% | переворот: -%.2f%% | макс. переворотов: %d (до %d лот.) | циклов: %s | старт: %s',
          @base_lots,
          @take_profit_ratio * 100,
          @reverse_ratio * 100,
          @max_reversals,
          @max_lots,
          cycles_label,
          dir_label
        )
      end

      # session_mode: :open_new, :finish_only, :soft_exit, :closed
      def call(price, session_mode: :open_new)
        return nil if price.nil? || price <= 0

        if @state.status == :cooldown
          return nil if Time.now < @state.cooldown_until
          @state.status = :ready
        end

        return nil unless @state.status == :ready

        # 1. Вне торговой сессии: закрываем позицию (если есть) и полностью завершаем стратегию
        if session_mode == :closed
          if @state.flat?
            @state.status = :stopped
            @state.persist!
            return nil
          end

          return prepare_order(
            target_lots: 0,
            cycle_finished: false,
            force_stop: true,
            reason: "Завершение торговой сессии: закрытие #{@state.lots.abs} лот(ов)"
          )
        end

        # 2. Вход в новый цикл из FLAT (только в окно :open_new)
        if @state.flat?
          return nil unless session_mode == :open_new

          return prepare_order(
            target_lots: @initial_sign * @base_lots,
            cycle_finished: false,
            reason: 'Первый вход по рынку'
          )
        end

        pnl_ratio     = @state.pnl_ratio(price)
        opposite_sign = @state.lots.positive? ? -1 : 1

        # 3. Мягкий выход в конце дня: если серия удвоений вышла в безубыток/плюс — закрываем в FLAT
        if session_mode == :soft_exit && @state.lots.abs > @base_lots && pnl_ratio >= 0.0
          return prepare_order(
            target_lots: 0,
            cycle_finished: true,
            reason: "Мягкий выход в конце дня (+#{(pnl_ratio * 100).round(3)}%): закрытие #{@state.lots.abs} лот(ов)"
          )
        end

        # 4. Тейк-профит -> переворот в противоположное направление на @base_lots (или закрытие на финальном цикле / вечером)
        if pnl_ratio >= @take_profit_ratio
          last_cycle = @max_cycles.positive? && (@state.completed_cycles + 1 >= @max_cycles)

          if last_cycle || session_mode != :open_new
            return prepare_order(
              target_lots: 0,
              cycle_finished: true,
              reason: "Тейк-профит (+#{(pnl_ratio * 100).round(3)}%): закрытие #{@state.lots.abs} лот(ов) (цикл #{@state.completed_cycles + 1})"
            )
          end

          next_target = opposite_sign * @base_lots
          return prepare_order(
            target_lots: next_target,
            cycle_finished: true,
            reason: "Тейк-профит (+#{(pnl_ratio * 100).round(3)}%): разворот в #{@state.position_label(next_target)} (цикл #{@state.completed_cycles + 1})"
          )
        end

        # 5. Стоп-переворот -> мгновенный разворот одним ордером на 3 * n (закрыть n + открыть 2n)
        if pnl_ratio <= -@reverse_ratio
          next_abs_lots = @state.lots.abs * 2

          if next_abs_lots > @max_lots
            return prepare_order(
              target_lots: 0,
              cycle_finished: true,
              force_stop: true,
              reason: "Лимит переворотов (#{@max_reversals}, макс. #{@max_lots} лот.): закрытие #{@state.lots.abs} лот(ов) (#{(pnl_ratio * 100).round(3)}%)"
            )
          end

          next_target = opposite_sign * next_abs_lots
          return prepare_order(
            target_lots: next_target,
            cycle_finished: false,
            reason: "Переворот (#{(pnl_ratio * 100).round(3)}%): #{@state.lots} -> #{next_target} лот(ов)"
          )
        end

        nil
      end

      private

      def prepare_order(target_lots:, cycle_finished:, reason:, force_stop: false)
        delta = target_lots - @state.lots
        return nil if delta.zero?

        side = delta.positive? ? :buy : :sell

        @state.status             = :waiting
        @state.pending_side       = side
        @state.pending_reason     = reason
        @state.expected_lots      = delta.abs
        @state.target_lots        = target_lots
        @state.cycle_finished     = cycle_finished
        @state.pending_force_stop = force_stop
        @state.filled_lots        = 0
        @state.last_trade_price   = nil

        {
          side: side,
          quantity: delta.abs,
          reason: reason
        }
      end
    end
  end
end
