module Tinkoff
  module Public
    module Invest
      module Api
        module Contract
          module V1
            module Client
              class MarketDataService < BaseService
                def get_last_prices(*instrument_ids)
                  request = build_request(:GetLastPricesRequest, instrument_id: instrument_ids)
                  response = execute_rpc(:get_last_prices, request)
                  response&.last_prices
                end

                def get_candles(instrument_id:, from:, to:, interval:)
                  from_ts = Google::Protobuf::Timestamp.new(seconds: from.to_i)
                  to_ts   = Google::Protobuf::Timestamp.new(seconds: to.to_i)

                  request = build_request(
                    :GetCandlesRequest,
                    instrument_id: instrument_id,
                    from: from_ts,
                    to: to_ts,
                    interval: interval
                  )
                  execute_rpc(:get_candles, request)
                end
              end
            end
          end
        end
      end
    end
  end
end
