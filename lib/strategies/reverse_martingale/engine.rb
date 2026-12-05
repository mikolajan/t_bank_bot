module Strategies
  module ReverseMartingale
    class Engine
      ORDER_TIMEOUT_SEC = 10

      def initialize(
        lot_size:,
        base_lots: 1,
        take_profit_pct: 0.45,
        reverse_step_pct: 0.20,
        max_lots: 16,
        max_cycles: 0,
        initial_direction: :long
      )
        @lot_size          = [lot_size.to_i, 1].max
        @base_lots         = base_lots.to_i
        @take_profit_ratio = take_profit_pct.to_f / 100.0
        @reverse_ratio     = reverse_step_pct.to_f / 100.0
        @max_lots          = max_lots.to_i
        @max_cycles        = max_cycles.to_i
        @initial_sign      = initial_direction.to_s.strip.downcase == 'short' ? -1 : 1

        @status           = :ready # :ready, :waiting, :cooldown, :stopped
        @lots             = 0      # > 0 LONG, < 0 SHORT, 0 FLAT
        @entry_price      = nil
        @cooldown_until   = nil
        @completed_cycles = 0
        reset_pending!
      end

      def summary
        cycles_label = @max_cycles.positive? ? @max_cycles : '∞'
        dir_label    = @initial_sign.positive? ? 'LONG' : 'SHORT'

        format(
          'база: %d лот(ов) | тейк: +%.2f%% | переворот: -%.2f%% | макс. лотов: %d | циклов: %s | старт: %s',
          @base_lots,
          @take_profit_ratio * 100,
          @reverse_ratio * 100,
          @max_lots,
          cycles_label,
          dir_label
        )
      end

      def sync_state(signed_lots:, price:)
        @lots        = signed_lots.to_i
        @entry_price = @lots.zero? ? nil : price.to_f
        reset_pending!
        @status = :ready

        if @lots.zero?
          Log.info '[SYNC] Позиция на счете отсутствует (FLAT). Статус: READY'
        else
          Log.info "[SYNC] Синхронизировано со счетом: #{position_label(@lots)} по цене #{@entry_price.round(4)}. Статус: READY"
        end
      end

      def timed_out?
        @status == :waiting && @order_sent_at && (Time.now - @order_sent_at) > ORDER_TIMEOUT_SEC
      end

      def stopped?
        @status == :stopped
      end

      def flat?
        @lots.zero?
      end

      def on_price(price)
        return nil if price.nil? || price <= 0

        if @status == :cooldown
          return nil if Time.now < @cooldown_until
          @status = :ready
        end

        return nil unless @status == :ready

        # Первый вход по рынку
        if flat?
          return prepare_order(
            target_lots: @initial_sign * @base_lots,
            cycle_finished: false,
            reason: 'Первый вход по рынку'
          )
        end

        pnl_ratio     = calculate_pnl_ratio(price)
        opposite_sign = @lots.positive? ? -1 : 1

        # Тейк-профит
        if pnl_ratio >= @take_profit_ratio
          last_cycle = @max_cycles.positive? && (@completed_cycles + 1 >= @max_cycles)

          if last_cycle
            return prepare_order(
              target_lots: 0,
              cycle_finished: true,
              reason: "Тейк-профит (+#{(pnl_ratio * 100).round(3)}%): закрытие #{@lots.abs} лот(ов) (финальный цикл #{@completed_cycles + 1}/#{@max_cycles})"
            )
          end

          next_target = opposite_sign * @base_lots
          return prepare_order(
            target_lots: next_target,
            cycle_finished: true,
            reason: "Тейк-профит (+#{(pnl_ratio * 100).round(3)}%): разворот в #{position_label(next_target)} (цикл #{@completed_cycles + 1})"
          )
        end

        # Стоп-переворот с удвоением объема
        if pnl_ratio <= -@reverse_ratio
          next_abs_lots = @lots.abs * 2

          if next_abs_lots > @max_lots
            return prepare_order(
              target_lots: 0,
              cycle_finished: true,
              reason: "Лимит лотов (#{@max_lots}): закрытие #{@lots.abs} лот(ов) (#{(pnl_ratio * 100).round(3)}%)"
            )
          end

          next_target = opposite_sign * next_abs_lots
          return prepare_order(
            target_lots: next_target,
            cycle_finished: false,
            reason: "Переворот (#{(pnl_ratio * 100).round(3)}%): #{@lots} -> #{next_target} лот(ов)"
          )
        end

        nil
      end

      def register_pending_order(order_id)
        @pending_order_id = order_id
        @order_sent_at    = Time.now
      end

      def on_trade(order_trades)
        return false unless @status == :waiting
        return false if @pending_order_id.nil? || order_trades.order_id != @pending_order_id

        order_trades.trades.each do |trade|
          @filled_lots     += trade.quantity.to_i
          @last_trade_price = (trade.price.units.to_f + (trade.price.nano.to_f / 1_000_000_000)) / @lot_size
        end

        return false if @filled_lots < @expected_lots

        commit_new_position(@last_trade_price)
        true
      end

      def on_order_rejected(cooldown_sec: 30)
        reset_pending!
        @cooldown_until = Time.now + cooldown_sec
        @status         = :cooldown
      end

      private

      def prepare_order(target_lots:, cycle_finished:, reason:)
        delta = target_lots - @lots
        return nil if delta.zero?

        @status           = :waiting
        @expected_lots    = delta.abs
        @target_lots      = target_lots
        @cycle_finished   = cycle_finished
        @filled_lots      = 0
        @last_trade_price = nil

        {
          side: delta.positive? ? :buy : :sell,
          quantity: delta.abs,
          reason: reason
        }
      end

      def commit_new_position(fill_price)
        @completed_cycles += 1 if @cycle_finished
        @lots              = @target_lots
        reached_max_cycles = @max_cycles.positive? && @completed_cycles >= @max_cycles

        if @lots.zero?
          @entry_price = nil
          reset_pending!

          if reached_max_cycles
            @status = :stopped
            Log.info "[STATE] Позиция закрыта по цене #{fill_price.round(4)}. Достигнут лимит циклов (#{@completed_cycles}/#{@max_cycles}). Статус: STOPPED"
          else
            @status = :ready
            Log.info "[STATE] Позиция закрыта по цене #{fill_price.round(4)}. Циклов: #{@completed_cycles}. Готов к новому циклу (READY)"
          end
        else
          @entry_price = fill_price
          reset_pending!
          @status = :ready
          Log.info "[STATE] Позиция обновлена: #{position_label(@lots)} по цене #{fill_price.round(4)}. Циклов: #{@completed_cycles}. Статус: READY"
        end
      end

      def reset_pending!
        @pending_order_id = nil
        @order_sent_at    = nil
        @expected_lots    = 0
        @filled_lots      = 0
        @last_trade_price = nil
        @target_lots      = 0
        @cycle_finished   = false
      end

      def calculate_pnl_ratio(current_price)
        return 0.0 if @entry_price.nil? || @entry_price <= 0 || @lots.zero?

        sign = @lots.positive? ? 1 : -1
        sign * (current_price - @entry_price) / @entry_price
      end

      def position_label(signed_lots)
        dir = signed_lots.positive? ? 'LONG' : 'SHORT'
        "#{dir} #{signed_lots.abs} лот(ов)"
      end
    end
  end
end
