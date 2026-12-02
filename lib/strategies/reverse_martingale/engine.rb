module Strategies
  module ReverseMartingale
    class Engine
      BASE_LOTS         = Integer(ENV.fetch('RM_BASE_LOTS', 1))
      TAKE_PROFIT_RATIO = Float(ENV.fetch('RM_TAKE_PROFIT_PCT', 0.45)) / 100.0
      REVERSE_RATIO     = Float(ENV.fetch('RM_REVERSE_STEP_PCT', 0.20)) / 100.0
      MAX_LOTS          = Integer(ENV.fetch('RM_MAX_LOTS', 16))
      INITIAL_DIRECTION = ENV.fetch('RM_INITIAL_DIRECTION', 'long').strip.downcase.to_sym
      ORDER_TIMEOUT_SEC = 10

      def initialize(lot_size:)
        @lot_size       = [lot_size.to_i, 1].max
        @status         = :ready # :ready, :waiting, :cooldown
        @direction      = nil    # :long, :short или nil
        @lots           = 0
        @entry_price    = nil
        @cooldown_until = nil
        reset_pending!
      end

      # Загрузка состояния из AccountSynchronizer при старте или после сбоя
      def sync_state(signed_lots:, price:)
        if signed_lots.zero?
          @direction   = nil
          @lots        = 0
          @entry_price = nil
        else
          @direction   = signed_lots.positive? ? :long : :short
          @lots        = signed_lots.abs
          @entry_price = price.to_f
        end
        reset_pending!
        @status = :ready
      end

      # Проверка, не завис ли ордер в статусе :waiting слишком долго
      def timed_out?
        @status == :waiting && @order_sent_at && (Time.now - @order_sent_at) > ORDER_TIMEOUT_SEC
      end

      # 1. Реакция на новый тик цены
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
            side: direction_to_side(INITIAL_DIRECTION),
            quantity: BASE_LOTS,
            target_direction: INITIAL_DIRECTION,
            target_lots: BASE_LOTS,
            reason: 'Первый вход по рынку'
          )
        end

        pnl_ratio = calculate_pnl_ratio(price)

        # Тейк-профит (+0.45%): переворот в противоположную сторону базовым лотом (1)
        if pnl_ratio >= TAKE_PROFIT_RATIO
          new_dir = opposite_direction
          return prepare_order(
            side: direction_to_side(new_dir),
            quantity: @lots + BASE_LOTS,
            target_direction: new_dir,
            target_lots: BASE_LOTS,
            reason: "Тейк-профит (+#{(pnl_ratio * 100).round(3)}%): разворот в #{new_dir.upcase} #{BASE_LOTS} лот"
          )
        end

        # Стоп-переворот (-0.20%): разворот с удвоением объема
        if pnl_ratio <= -REVERSE_RATIO
          new_dir   = opposite_direction
          next_lots = @lots * 2

          if next_lots > MAX_LOTS
            return prepare_order(
              side: direction_to_side(new_dir),
              quantity: @lots,
              target_direction: nil,
              target_lots: 0,
              reason: "Лимит лотов (#{MAX_LOTS}): закрытие позиции (#{(pnl_ratio * 100).round(3)}%)"
            )
          end

          return prepare_order(
            side: direction_to_side(new_dir),
            quantity: @lots + next_lots,
            target_direction: new_dir,
            target_lots: next_lots,
            reason: "Переворот (#{(pnl_ratio * 100).round(3)}%): закрытие #{@lots} + открытие #{next_lots}"
          )
        end

        nil
      end

      # 2. Фиксация order_id после отправки ордера на биржу
      def register_pending_order(order_id)
        @pending_order_id = order_id
        @order_sent_at    = Time.now
      end

      # 3. Обработка сделок из TradesStream (фиксация по последней цене сделки)
      def on_trade(order_trades)
        return false unless @status == :waiting
        return false if @pending_order_id.nil? || order_trades.order_id != @pending_order_id

        order_trades.trades.each do |trade|
          @filled_lots     += trade.quantity.to_i
          @last_trade_price = (trade.price.units.to_f + (trade.price.nano.to_f / 1_000_000_000)) / @lot_size
        end

        # Ждем, пока исполнятся все лоты ордера
        return false if @filled_lots < @expected_lots

        commit_new_position(@last_trade_price)
        true
      end

      # 4. Обработка отказа биржи
      def on_order_rejected(cooldown_sec: 30)
        reset_pending!
        @cooldown_until = Time.now + cooldown_sec
        @status         = :cooldown
      end

      def flat?
        @direction.nil? || @lots <= 0
      end

      private

      def prepare_order(side:, quantity:, target_direction:, target_lots:, reason:)
        @status           = :waiting
        @expected_lots    = quantity
        @target_direction = target_direction
        @target_lots      = target_lots
        @filled_lots      = 0
        @last_trade_price = nil

        { side: side, quantity: quantity, reason: reason }
      end

      def commit_new_position(fill_price)
        if @target_direction.nil? || @target_lots <= 0
          @direction   = nil
          @lots        = 0
          @entry_price = nil
          Log.info "[STATE] Позиция закрыта по цене #{fill_price.round(4)}. Статус: READY"
        else
          @direction   = @target_direction
          @lots        = @target_lots
          @entry_price = fill_price
          Log.info "[STATE] Позиция обновлена: #{@direction.upcase} #{@lots} лот(ов) по цене #{fill_price.round(4)}. Статус: READY"
        end

        reset_pending!
        @status = :ready
      end

      def reset_pending!
        @pending_order_id = nil
        @order_sent_at    = nil
        @expected_lots    = 0
        @filled_lots      = 0
        @last_trade_price = nil
        @target_direction = nil
        @target_lots      = 0
      end

      def calculate_pnl_ratio(current_price)
        return 0.0 if @entry_price.nil? || @entry_price <= 0

        case @direction
        when :long  then (current_price - @entry_price) / @entry_price
        when :short then (@entry_price - current_price) / @entry_price
        else 0.0
        end
      end

      def opposite_direction
        @direction == :long ? :short : :long
      end

      def direction_to_side(direction)
        direction == :long ? :buy : :sell
      end
    end
  end
end
