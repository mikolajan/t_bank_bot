module Tinkoff
  module Public
    module Invest
      module Api
        module Contract
          module V1
            module Client
              class OrdersStreamService < BaseService
                def listen_trades(*account_ids)
                  request = build_request(:TradesStreamRequest, accounts: account_ids)
                  responses = @stub.trades_stream(request, metadata: @channel.metadata)

                  responses.each do |response|
                    next unless response&.order_trades

                    yield(response.order_trades) if block_given?
                  end
                end
              end
            end
          end
        end
      end
    end
  end
end
