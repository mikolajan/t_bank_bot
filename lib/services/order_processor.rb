require 'securerandom'

module Services
  class OrderProcessor
    MIN_INTERVAL_SEC = 0.35

    @throttle_mutex  = Mutex.new
    @last_request_at = nil

    class << self
      def throttle
        @throttle_mutex.synchronize do
          if @last_request_at
            elapsed = monotonic_now - @last_request_at
            sleep(MIN_INTERVAL_SEC - elapsed) if elapsed < MIN_INTERVAL_SEC
          end

          result = yield
          @last_request_at = monotonic_now
          result
        end
      end

      def reset_throttle!
        @throttle_mutex.synchronize { @last_request_at = nil }
      end

      private

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end

    class OrderRejectedError < StandardError
      def market_closed?
        message.match?(/недоступн|закрыт|аукцион|ликвидн|30079|30042|30052/i)
      end

      def asset_mismatch?
        message.match?(/недостаточн|актив|баланс|марж|30049|30034|30043/i)
      end

      def price_limit?
        message.match?(/планк|коридор|волатильн|30057|30058/i)
      end

      def rate_limited?
        message.match?(/RESOURCE_EXHAUSTED|Too Many Requests|лимит запрос|429|Код 8\b|code\s*8\b/i)
      end

      def network_error?
        message.match?(/UNAVAILABLE|DEADLINE_EXCEEDED|INTERNAL|таймаут|соедин/i)
      end
    end

    def initialize(orders_service:, account_id:, instrument:, strategy_id: nil)
      @orders_service = orders_service
      @account_id     = account_id
      @instrument     = instrument
      @strategy_id    = strategy_id
    end

    def execute(order, order_id: SecureRandom.uuid)
      side     = order.fetch(:side)
      quantity = order.fetch(:quantity)
      message  = "[#{@strategy_id}] [ORDER] #{order[:reason]} -> #{side.upcase} #{quantity} лот(ов) #{@instrument.ticker}"

      response = self.class.throttle do
        case side
        when :buy
          Support::Logger.info_green(message)
          @orders_service.buy_market(
            account_id: @account_id,
            instrument_id: @instrument.uid,
            quantity: quantity,
            order_id: order_id
          )
        when :sell
          Support::Logger.info_red(message)
          @orders_service.sell_market(
            account_id: @account_id,
            instrument_id: @instrument.uid,
            quantity: quantity,
            order_id: order_id
          )
        else
          raise ArgumentError, "Неизвестное направление заявки: #{side}"
        end
      end

      response.order_id
    rescue ArgumentError
      raise
    rescue => e
      raise OrderRejectedError, e.message
    end
  end
end
