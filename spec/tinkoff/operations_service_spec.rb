RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::OperationsService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::OperationsService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::OperationsService::Stub).to receive(:new).and_return(stub)
  end

  describe '#get_positions' do
    it 'sends a request with account_id and returns a list of securities' do
      security = v1::PositionsSecurities.new(instrument_uid: 'uid-sber', balance: 10)
      response = v1::PositionsResponse.new(securities: [security])

      expect(stub).to receive(:get_positions) do |request, metadata:|
        expect(request).to be_a(v1::PositionsRequest)
        expect(request.account_id).to eq('acc-123')
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_positions(account_id: 'acc-123')
      expect(result).to contain_exactly(security)
    end
  end

  describe '#get_operations' do
    it 'builds OperationsRequest with valid Google::Protobuf::Timestamp' do
      from_time = Time.new(2026, 12, 1, 10, 0, 0, '+03:00')
      to_time   = Time.new(2026, 12, 2, 10, 0, 0, '+03:00')

      operation = v1::Operation.new(instrument_uid: 'uid-sber', state: :OPERATION_STATE_EXECUTED)
      response  = v1::OperationsResponse.new(operations: [operation])

      expect(stub).to receive(:get_operations) do |request, metadata:|
        expect(request).to be_a(v1::OperationsRequest)
        expect(request.account_id).to eq('acc-123')
        expect(request.state).to eq(:OPERATION_STATE_EXECUTED)
        expect(request.from).to be_a(Google::Protobuf::Timestamp)
        expect(request.from.seconds).to eq(from_time.to_i)
        expect(request.to).to be_a(Google::Protobuf::Timestamp)
        expect(request.to.seconds).to eq(to_time.to_i)
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_operations(
        account_id: 'acc-123',
        from_time: from_time,
        to_time: to_time
      )

      expect(result).to contain_exactly(operation)
    end
  end

  describe '#get_operations_by_cursor' do
    it 'builds GetOperationsByCursorRequest with instrument_id, trade types, and limit' do
      from_time = Time.new(2026, 12, 1, 10, 0, 0, '+03:00')
      to_time   = Time.new(2026, 12, 2, 10, 0, 0, '+03:00')

      item     = v1::OperationItem.new(instrument_uid: 'uid-sber', state: :OPERATION_STATE_EXECUTED)
      response = v1::GetOperationsByCursorResponse.new(items: [item])

      expect(stub).to receive(:get_operations_by_cursor) do |request, metadata:|
        expect(request).to be_a(v1::GetOperationsByCursorRequest)
        expect(request.account_id).to eq('acc-123')
        expect(request.instrument_id).to eq('uid-sber')
        expect(request.state).to eq(:OPERATION_STATE_EXECUTED)
        expect(request.operation_types).to contain_exactly(:OPERATION_TYPE_BUY, :OPERATION_TYPE_SELL)
        expect(request.limit).to eq(5)
        expect(request.from).to be_a(Google::Protobuf::Timestamp)
        expect(request.from.seconds).to eq(from_time.to_i)
        expect(request.to).to be_a(Google::Protobuf::Timestamp)
        expect(request.to.seconds).to eq(to_time.to_i)
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_operations_by_cursor(
        account_id: 'acc-123',
        instrument_id: 'uid-sber',
        from_time: from_time,
        to_time: to_time,
        limit: 5
      )

      expect(result).to contain_exactly(item)
    end
  end

  describe '#get_portfolio' do
    it 'sends PortfolioRequest with account_id and currency and returns PortfolioResponse' do
      total    = v1::MoneyValue.new(currency: 'rub', units: 5000, nano: 0)
      response = v1::PortfolioResponse.new(total_amount_portfolio: total)

      expect(stub).to receive(:get_portfolio) do |request, metadata:|
        expect(request).to be_a(v1::PortfolioRequest)
        expect(request.account_id).to eq('acc-123')
        expect(request.currency).to eq(:RUB)
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_portfolio(account_id: 'acc-123')
      expect(result.total_amount_portfolio.units).to eq(5000)
    end
  end
end
