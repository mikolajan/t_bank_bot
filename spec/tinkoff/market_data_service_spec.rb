RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::MarketDataService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::MarketDataService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::MarketDataService::Stub).to receive(:new).and_return(stub)
  end

  describe '#get_last_prices' do
    it 'sends GetLastPricesRequest with instrument_ids and returns last_prices array' do
      last_price = v1::LastPrice.new(
        instrument_uid: 'uid-sber',
        price: v1::Quotation.new(units: 305, nano: 500_000_000)
      )
      response = v1::GetLastPricesResponse.new(last_prices: [last_price])

      expect(stub).to receive(:get_last_prices) do |request, metadata:|
        expect(request).to be_a(v1::GetLastPricesRequest)
        expect(request.instrument_id).to contain_exactly('uid-sber', 'uid-gazp')
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_last_prices('uid-sber', 'uid-gazp')
      expect(result).to contain_exactly(last_price)
    end

    it 'returns nil when response is nil' do
      expect(stub).to receive(:get_last_prices).and_return(nil)

      expect(service.get_last_prices('uid-sber')).to be_nil
    end
  end
end
