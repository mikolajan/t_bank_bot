module Strategies
  module ReverseMartingale
    class State
      ORDER_TIMEOUT_SEC = 10

      attr_accessor :status, :lots, :entry_price, :cooldown_until, :completed_cycles,
                    :pending_order_id, :order_sent_at, :expected_lots, :filled_lots,
                    :last_trade_price, :target_lots, :cycle_finished, :pending_force_stop

      def initialize
        @status           = :ready # :ready, :waiting, :cooldown, :stopped
        @lots             = 0      # > 0 LONG, < 0 SHORT, 0 FLAT
        @entry_price      = nil
        @cooldown_until   = nil
        @completed_cycles = 0
        reset_pending!
      end

      def sync!(signed_lots:, price:)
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

      def flat?
        @lots.zero?
      end

      def stopped?
        @status == :stopped
      end

      def timed_out?
        @status == :waiting && @order_sent_at && (Time.now - @order_sent_at) > ORDER_TIMEOUT_SEC
      end

      def register_pending_order(order_id)
        @pending_order_id = order_id
        @order_sent_at    = Time.now
      end

      def enter_cooldown!(cooldown_sec: 30)
        reset_pending!
        @cooldown_until = Time.now + cooldown_sec
        @status         = :cooldown
      end

      def reset_pending!
        @pending_order_id   = nil
        @order_sent_at      = nil
        @expected_lots      = 0
        @filled_lots        = 0
        @last_trade_price   = nil
        @target_lots        = 0
        @cycle_finished     = false
        @pending_force_stop = false
      end

      def pnl_ratio(current_price)
        return 0.0 if @entry_price.nil? || @entry_price <= 0 || @lots.zero?

        sign = @lots.positive? ? 1 : -1
        sign * (current_price - @entry_price) / @entry_price
      end

      def position_label(signed_lots = @lots)
        dir = signed_lots.positive? ? 'LONG' : 'SHORT'
        "#{dir} #{signed_lots.abs} лот(ов)"
      end
    end
  end
end
