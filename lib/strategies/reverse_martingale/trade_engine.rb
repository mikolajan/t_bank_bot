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

        reached_max_cycles = @max_cycles.positive? && @state.completed_cycles >= @max_cycles
        should_stop        = @state.lots.zero? && (reached_max_cycles || @state.pending_force_stop)

        if @state.lots.zero?
          @state.entry_price = nil
          @state.reset_pending!

          if should_stop
            @state.status = :stopped
            Log.info "[STATE] Позиция закрыта по цене #{fill_price.round(4)}. Достигнут лимит циклов (#{@state.completed_cycles}/#{@max_cycles}). Статус: STOPPED"
          else
            @state.status = :ready
            Log.info "[STATE] Позиция закрыта по цене #{fill_price.round(4)}. Циклов: #{@state.completed_cycles}. Готов к новому циклу (READY)"
          end
        else
          @state.entry_price = fill_price
          @state.reset_pending!
          @state.status = :ready
          Log.info "[STATE] Позиция обновлена: #{@state.position_label} по цене #{fill_price.round(4)}. Циклов: #{@state.completed_cycles}. Статус: READY"
        end
      end
    end
  end
end
