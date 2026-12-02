RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::OrdersStreamService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::OrdersStreamService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::OrdersStreamService::Stub).to receive(:new).and_return(stub)
  end

  describe '#listen_trades' do
    it 'subscribes to account_ids, skips ping messages, and yields order_trades' do
      ping_response = v1::TradesStreamResponse.new(
        ping: v1::Ping.new
      )
      order_trades = v1::OrderTrades.new(
        order_id: 'ord-123',
        account_id: 'acc-1',
        instrument_uid: 'uid-sber'
      )
      valid_response = v1::TradesStreamResponse.new(
        order_trades: order_trades
      )

      expect(stub).to receive(:trades_stream) do |request, metadata:|
        expect(request).to be_a(v1::TradesStreamRequest)
        expect(request.accounts).to contain_exactly('acc-1', 'acc-2')
        expect(metadata).to eq(channel.metadata)

        [ping_response, nil, valid_response]
      end

      yielded_events = []
      service.listen_trades('acc-1', 'acc-2') do |event|
        yielded_events << event
      end

      expect(yielded_events).to contain_exactly(order_trades)
    end
  end
end
