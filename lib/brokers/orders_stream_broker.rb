module Brokers
  class OrdersStreamBroker < Base
    def listen_stream
      stream.listen_trades(key) do |order_trades|
        reset_reconnect_delay
        broadcast_to_subscribers { |strategy| strategy.handle_order_trades(order_trades) }
      end
    end
  end
end
