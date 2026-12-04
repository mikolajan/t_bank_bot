module Services
  class AccountSynchronizer
    LOOKBACK_DAYS = [1, 7, 14].freeze

    def self.call(operations_service:, account_id:, instrument:)
      new(
        operations_service: operations_service,
        account_id: account_id,
        instrument: instrument
      ).call
    end

    def initialize(operations_service:, account_id:, instrument:)
      @operations_service = operations_service
      @account_id         = account_id
      @instrument_uid     = instrument.uid
      @lot_size           = [instrument.lot.to_i, 1].max
    end

    def call
      lots  = fetch_current_lots
      price = lots.zero? ? nil : fetch_last_execution_price

      [lots, price]
    end

    private

    def fetch_current_lots
      securities = @operations_service.get_positions(account_id: @account_id)
      active_security = securities.find { |s| s.instrument_uid == @instrument_uid }

      return 0 unless active_security

      active_security.balance.to_i / @lot_size
    end

    def fetch_last_execution_price
      now = Time.now

      LOOKBACK_DAYS.each do |days|
        from_time = now - (days * 24 * 60 * 60)
        items = @operations_service.get_operations_by_cursor(
          account_id: @account_id,
          instrument_id: @instrument_uid,
          from_time: from_time,
          to_time: now,
          limit: 5
        )

        last_trade = items.max_by { |item| item.date.seconds }
        return proto_money_to_float(last_trade.price) if last_trade
      end

      raise "Позиция открыта, но сделка в истории за последние #{LOOKBACK_DAYS.last} дней не найдена!"
    end

    def proto_money_to_float(money_value)
      money_value.units.to_f + (money_value.nano.to_f / 1_000_000_000)
    end
  end
end
