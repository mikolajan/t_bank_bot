RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::MarketDataStreamService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::MarketDataStreamService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::MarketDataStreamService::Stub).to receive(:new).and_return(stub)
    allow(Support::Logger).to receive(:update_line)
    allow(service).to receive(:t).and_return('SBER: 305.5')
  end

  describe '#listen_last_prices' do
    it 'subscribes to instrument_ids, skips invalid ticks, and yields valid instrument_uid and float price' do
      ping_response = v1::MarketDataResponse.new(
        ping: v1::Ping.new
      )
      empty_uid_response = v1::MarketDataResponse.new(
        last_price: v1::LastPrice.new(
          instrument_uid: '',
          price: v1::Quotation.new(units: 100, nano: 0)
        )
      )
      nil_price_response = v1::MarketDataResponse.new(
        last_price: v1::LastPrice.new(
          instrument_uid: 'uid-sber',
          price: nil
        )
      )
      valid_response = v1::MarketDataResponse.new(
        last_price: v1::LastPrice.new(
          instrument_uid: 'uid-sber',
          ticker: 'SBER',
          price: v1::Quotation.new(units: 305, nano: 500_000_000)
        )
      )

      expect(stub).to receive(:market_data_server_side_stream) do |request, metadata:|
        expect(request).to be_a(v1::MarketDataServerSideStreamRequest)
        sub = request.subscribe_last_price_request
        expect(sub.subscription_action).to eq(:SUBSCRIPTION_ACTION_SUBSCRIBE)
        expect(sub.instruments.map(&:instrument_id)).to contain_exactly('uid-sber', 'uid-gazp')
        expect(metadata).to eq(channel.metadata)

        [ping_response, empty_uid_response, nil_price_response, valid_response]
      end

      yielded_ticks = []
      service.listen_last_prices('uid-sber', 'uid-gazp') do |uid, price|
        yielded_ticks << [uid, price]
      end

      expect(yielded_ticks).to eq([['uid-sber', 305.5]])
    end
  end
end
