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

                def buy_market(account_id:, instrument_id:, quantity:, order_id: SecureRandom.uuid)
                  post_market_order(
                    account_id: account_id,
                    instrument_id: instrument_id,
                    quantity: quantity,
                    direction: DIRECTION_BUY,
                    order_id: order_id
                  )
                end

                def sell_market(account_id:, instrument_id:, quantity:, order_id: SecureRandom.uuid)
                  post_market_order(
                    account_id: account_id,
                    instrument_id: instrument_id,
                    quantity: quantity,
                    direction: DIRECTION_SELL,
                    order_id: order_id
                  )
                end

                def get_order_state(account_id:, order_id:)
                  request = build_request(
                    :GetOrderStateRequest,
                    account_id: account_id,
                    order_id: order_id
                  )

                  execute_rpc(:get_order_state, request)
                end

                private

                def post_market_order(account_id:, instrument_id:, quantity:, direction:, order_id:)
                  request = build_request(
                    :PostOrderRequest,
                    instrument_id: instrument_id,
                    quantity: quantity.to_i,
                    direction: direction,
                    account_id: account_id,
                    order_type: TYPE_MARKET,
                    order_id: order_id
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
