require 'securerandom'

module Tinkoff
  module Public
    module Invest
      module Api
        module Contract
          module V1
            module Client
              class OrdersService < BaseService
                DIRECTION_BUY  = V1::OrderDirection::ORDER_DIRECTION_BUY
                DIRECTION_SELL = V1::OrderDirection::ORDER_DIRECTION_SELL
                TYPE_MARKET    = V1::OrderType::ORDER_TYPE_MARKET

                def buy_market(account_id:, instrument_id:, quantity:)
                  post_market_order(
                    account_id: account_id,
                    instrument_id: instrument_id,
                    quantity: quantity,
                    direction: DIRECTION_BUY
                  )
                end

                def sell_market(account_id:, instrument_id:, quantity:)
                  post_market_order(
                    account_id: account_id,
                    instrument_id: instrument_id,
                    quantity: quantity,
                    direction: DIRECTION_SELL
                  )
                end

                private

                def post_market_order(account_id:, instrument_id:, quantity:, direction:)
                  request = build_request(
                    :PostOrderRequest,
                    instrument_id: instrument_id,
                    quantity: quantity.to_i,
                    direction: direction,
                    account_id: account_id,
                    order_type: TYPE_MARKET,
                    order_id: SecureRandom.uuid
                  )

                  execute_rpc(:post_order, request)
                end
              end
            end
          end
        end
      end
    end
  end
end
