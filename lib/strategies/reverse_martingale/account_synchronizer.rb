module Strategies
  module ReverseMartingale
    class AccountSynchronizer
      TRADE_TYPES = %i[OPERATION_TYPE_BUY OPERATION_TYPE_SELL].freeze

      def initialize(operations_service:, account_id:, instrument:)
        @operations_service = operations_service
        @account_id         = account_id
        @instrument_uid     = instrument.uid
        @lot_size           = [instrument.lot.to_i, 1].max
      end

      # Возвращает [signed_lots, price], например: [1, 305.4] или [-2, 304.8] или [0, nil]
      def fetch_current_state
        lots  = fetch_current_lots
        price = lots.zero? ? nil : fetch_last_execution_price

        [lots, price]
      end

      private

      def fetch_current_lots
        securities = @operations_service.get_positions(account_id: @account_id)
        active_security = securities.find { |s| s.instrument_uid == @instrument_uid }

        return 0 unless active_security

        # Переводим штуки (акции) в лоты
        active_security.balance.to_i / @lot_size
      end

      def fetch_last_execution_price
        from_time = Time.now - (14 * 24 * 60 * 60)

        operations = @operations_service.get_operations(
          account_id: @account_id,
          from_time: from_time,
          to_time: Time.now
        )

        last_trade = operations.select do |op|
          op.instrument_uid == @instrument_uid &&
            TRADE_TYPES.include?(op.operation_type) &&
            op.state == :OPERATION_STATE_EXECUTED
        end.max_by { |op| op.date.seconds }

        raise 'Позиция открыта, но сделка в истории за 14 дней не найдена!' unless last_trade

        proto_money_to_float(last_trade.price)
      end

      def proto_money_to_float(money_value)
        money_value.units.to_f + (money_value.nano.to_f / 1_000_000_000)
      end
    end
  end
end
