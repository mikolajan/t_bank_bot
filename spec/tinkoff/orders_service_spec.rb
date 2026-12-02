RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::OrdersService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::OrdersService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::OrdersService::Stub).to receive(:new).and_return(stub)
    allow(SecureRandom).to receive(:uuid).and_return('550e8400-e29b-41d4-a716-446655440000')
  end

  describe '#buy_market' do
    it 'sends PostOrderRequest with BUY direction and MARKET order_type' do
      response = v1::PostOrderResponse.new(
        order_id: '550e8400-e29b-41d4-a716-446655440000',
        execution_report_status: :EXECUTION_REPORT_STATUS_FILL
      )

      expect(stub).to receive(:post_order) do |request, metadata:|
        expect(request).to be_a(v1::PostOrderRequest)
        expect(request.account_id).to eq('acc-123')
        expect(request.instrument_id).to eq('uid-sber')
        expect(request.quantity).to eq(3)
        expect(request.direction).to eq(:ORDER_DIRECTION_BUY)
        expect(request.order_type).to eq(:ORDER_TYPE_MARKET)
        expect(request.order_id).to eq('550e8400-e29b-41d4-a716-446655440000')
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.buy_market(account_id: 'acc-123', instrument_id: 'uid-sber', quantity: 3)
      expect(result).to eq(response)
    end
  end

  describe '#sell_market' do
    it 'sends PostOrderRequest with SELL direction and MARKET order_type' do
      response = v1::PostOrderResponse.new(
        order_id: '550e8400-e29b-41d4-a716-446655440000',
        execution_report_status: :EXECUTION_REPORT_STATUS_FILL
      )

      expect(stub).to receive(:post_order) do |request, metadata:|
        expect(request).to be_a(v1::PostOrderRequest)
        expect(request.account_id).to eq('acc-123')
        expect(request.instrument_id).to eq('uid-sber')
        expect(request.quantity).to eq(5)
        expect(request.direction).to eq(:ORDER_DIRECTION_SELL)
        expect(request.order_type).to eq(:ORDER_TYPE_MARKET)
        expect(request.order_id).to eq('550e8400-e29b-41d4-a716-446655440000')
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.sell_market(account_id: 'acc-123', instrument_id: 'uid-sber', quantity: 5)
      expect(result).to eq(response)
    end
  end
end
