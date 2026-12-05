module Services
  class OrderProcessor
    def initialize(orders_service:, account_id:, instrument:)
      @orders_service = orders_service
      @account_id     = account_id
      @instrument     = instrument
    end

    def execute(order)
      side     = order.fetch(:side)
      quantity = order.fetch(:quantity)
      message  = "[ORDER] #{order[:reason]} -> #{side.upcase} #{quantity} лот(ов) #{@instrument.ticker}"

      response = case side
                 when :buy
                   Support::Logger.info_green(message)
                   @orders_service.buy_market(account_id: @account_id, instrument_id: @instrument.uid, quantity: quantity)
                 when :sell
                   Support::Logger.info_red(message)
                   @orders_service.sell_market(account_id: @account_id, instrument_id: @instrument.uid, quantity: quantity)
                 else
                   raise ArgumentError, "Неизвестное направление заявки: #{side}"
                 end

      response.order_id
    end
  end
end
