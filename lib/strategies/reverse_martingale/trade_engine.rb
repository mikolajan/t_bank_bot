module Strategies
  module ReverseMartingale
    class TradeEngine
      def initialize(state:, lot_size:, max_cycles: 0)
        @state      = state
        @lot_size   = [lot_size.to_i, 1].max
        @max_cycles = max_cycles.to_i
      end

      def call(order_trades)
        return false unless @state.status == :waiting
        return false if @state.pending_order_id.nil? || order_trades.order_id != @state.pending_order_id

        order_trades.trades.each do |trade|
          @state.filled_lots     += trade.quantity.to_i
          @state.last_trade_price = (trade.price.units.to_f + (trade.price.nano.to_f / 1_000_000_000)) / @lot_size
        end

        return false if @state.filled_lots < @state.expected_lots

        commit_new_position(@state.last_trade_price)
        true
      end

      private

      def commit_new_position(fill_price)
        @state.completed_cycles += 1 if @state.cycle_finished
        @state.lots              = @state.target_lots

        @state.last_filled_order = {
          last_order_id: @state.pending_order_id,
          last_side: @state.pending_side,
          last_qty: @state.expected_lots,
          last_price: fill_price.round(4),
          last_reason: @state.pending_reason
        }

        reached_max_cycles = @max_cycles.positive? && @state.completed_cycles >= @max_cycles
        force_stopped      = @state.pending_force_stop
        pending_reason     = @state.pending_reason
        should_stop        = @state.lots.zero? && (reached_max_cycles || force_stopped)
        cycles_progress    = @max_cycles.positive? ? "#{@state.completed_cycles}/#{@max_cycles}" : @state.completed_cycles.to_s

        if @state.lots.zero?
          @state.entry_price = nil
          @state.reset_pending!

          if should_stop
            @state.status = :stopped
            stop_reason = if pending_reason.to_s.start_with?('Лимит лотов')
                            "Аварийная остановка на цикле #{cycles_progress}: достигнут лимит лотов"
                          elsif reached_max_cycles
                            "Все циклы выполнены (#{cycles_progress})"
                          else
                            pending_reason || 'Торговая сессия завершена'
                          end

            Log.info "[#{@state.strategy_id}] [STATE] Позиция закрыта по цене #{fill_price.round(4)}. #{stop_reason}. Статус: STOPPED"

            if pending_reason.to_s.start_with?('Лимит лотов')
              Support::TelegramNotifier.notify(
                "⚠️ <b>Аварийный стоп</b> <code>#{@state.strategy_id}</code>\n" \
                "#{stop_reason}\nЦена закрытия: #{fill_price.round(4)}"
              )
            end
          else
            @state.status = :ready
            Log.info "[#{@state.strategy_id}] [STATE] Позиция закрыта по цене #{fill_price.round(4)}. Завершено циклов: #{cycles_progress}. Ожидание входа в цикл #{@state.completed_cycles + 1} (READY)"
          end
        else
          @state.entry_price = fill_price
          @state.reset_pending!
          @state.status = :ready
          next_cycle_label = @max_cycles.positive? ? "#{@state.completed_cycles + 1}/#{@max_cycles}" : (@state.completed_cycles + 1).to_s
          Log.info "[#{@state.strategy_id}] [STATE] Позиция обновлена: #{@state.position_label} по цене #{fill_price.round(4)}. Цикл: #{next_cycle_label}. Статус: READY"
        end

        @state.persist!
      end
    end
  end
end
