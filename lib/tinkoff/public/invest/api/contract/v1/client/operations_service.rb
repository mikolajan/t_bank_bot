module Tinkoff
  module Public
    module Invest
      module Api
        module Contract
          module V1
            module Client
              class OperationsService < BaseService
                TRADE_TYPES = %i[OPERATION_TYPE_BUY OPERATION_TYPE_SELL].freeze

                def get_portfolio(account_id:, currency: :RUB)
                  request = build_request(:PortfolioRequest, account_id: account_id, currency: currency)
                  execute_rpc(:get_portfolio, request)
                end

                def get_positions(account_id:)
                  request = build_request(:PositionsRequest, account_id: account_id)
                  execute_rpc(:get_positions, request).securities
                end

                def get_operations(account_id:, from_time:, to_time:)
                  from_ts = Google::Protobuf::Timestamp.new(seconds: from_time.to_i)
                  to_ts   = Google::Protobuf::Timestamp.new(seconds: to_time.to_i)

                  request = build_request(
                    :OperationsRequest,
                    account_id: account_id,
                    from: from_ts,
                    to: to_ts,
                    state: :OPERATION_STATE_EXECUTED
                  )
                  execute_rpc(:get_operations, request).operations
                end

                def get_operations_by_cursor(account_id:, instrument_id:, from_time:, to_time:, limit: 10)
                  from_ts = Google::Protobuf::Timestamp.new(seconds: from_time.to_i)
                  to_ts   = Google::Protobuf::Timestamp.new(seconds: to_time.to_i)

                  request = build_request(
                    :GetOperationsByCursorRequest,
                    account_id: account_id,
                    instrument_id: instrument_id,
                    from: from_ts,
                    to: to_ts,
                    state: :OPERATION_STATE_EXECUTED,
                    operation_types: TRADE_TYPES,
                    limit: limit
                  )
                  execute_rpc(:get_operations_by_cursor, request).items
                end
              end
            end
          end
        end
      end
    end
  end
end
