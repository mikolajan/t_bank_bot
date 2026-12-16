require 'time'

module Strategies
  module ReverseMartingale
    class State
      ORDER_TIMEOUT_SEC = 10

      attr_reader :strategy_id, :options
      attr_accessor :status, :lots, :entry_price, :cooldown_until, :completed_cycles,
                    :pending_client_order_id, :pending_order_id, :pending_side, :pending_reason,
                    :order_sent_at, :expected_lots, :filled_lots,
                    :last_trade_price, :target_lots, :cycle_finished, :pending_force_stop,
                    :last_filled_order

      def initialize(storage: nil, strategy_id: 'default', lot_size: 1, account_id: nil, options: {})
        @storage           = storage
        @strategy_id       = strategy_id
        @lot_size          = [lot_size.to_i, 1].max
        @account_id        = account_id || storage&.account_id
        @options           = options
        @status            = :ready # :ready, :waiting, :cooldown, :stopped
        @lots              = 0      # > 0 LONG, < 0 SHORT, 0 FLAT
        @entry_price       = nil
        @cooldown_until    = nil
        @completed_cycles  = 0
        @last_filled_order = nil
        reset_pending!
      end

      def sync!(signed_lots:, price:, completed_cycles: nil)
        @lots              = signed_lots.to_i
        @entry_price       = @lots.zero? ? nil : price.to_f
        @completed_cycles  = completed_cycles.to_i unless completed_cycles.nil?
        @last_filled_order = nil
        reset_pending!
        @status = :ready
        persist!

        if @lots.zero?
          Log.info "[#{@strategy_id}] [SYNC] Позиция стратегии отсутствует (FLAT). Циклов: #{@completed_cycles}. Статус: READY"
        else
          Log.info "[#{@strategy_id}] [SYNC] Синхронизировано: #{position_label(@lots)} по цене #{@entry_price.round(4)}. Циклов: #{@completed_cycles}. Статус: READY"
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

      def register_client_order(client_order_id)
        @pending_client_order_id = client_order_id
        @order_sent_at           = Time.now
        @last_filled_order       = nil
        persist!
      end

      def register_pending_order(order_id)
        @pending_order_id        = order_id
        @pending_client_order_id = nil
        @order_sent_at           = Time.now
        persist!
      end

      def enter_cooldown!(cooldown_sec: 30)
        reset_pending!
        @cooldown_until    = Time.now + cooldown_sec
        @status            = :cooldown
        @last_filled_order = nil
        persist!
      end

      def reset_pending!
        @pending_client_order_id = nil
        @pending_order_id        = nil
        @pending_side            = nil
        @pending_reason          = nil
        @order_sent_at           = nil
        @expected_lots           = 0
        @filled_lots             = 0
        @last_trade_price        = nil
        @target_lots             = 0
        @cycle_finished          = false
        @pending_force_stop      = false
      end

      def persist!
        return unless @storage

        payload = {
          account_id: @account_id,
          strategy_id: @strategy_id,
          options: @options,
          lot_size: @lot_size,
          status: @status,
          lots: @lots,
          entry_price: @entry_price,
          completed_cycles: @completed_cycles,
          pending_client_order_id: @pending_client_order_id,
          pending_order_id: @pending_order_id,
          pending_side: @pending_side,
          pending_quantity: @expected_lots,
          target_lots: @target_lots,
          cycle_finished: @cycle_finished,
          pending_force_stop: @pending_force_stop,
          updated_at: Time.now.iso8601
        }
        payload.merge!(@last_filled_order) if @last_filled_order

        @storage.save(payload)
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
