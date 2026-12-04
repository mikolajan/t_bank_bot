RSpec.describe Services::OrderProcessor do
  let(:v1)             { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:orders_service) { instance_double(v1::Client::OrdersService) }
  let(:instrument)     { v1::Instrument.new(uid: 'uid-sber', ticker: 'SBER', lot: 10) }

  subject(:processor) do
    described_class.new(
      orders_service: orders_service,
      account_id: 'acc-123',
      instrument: instrument
    )
  end

  describe '#execute' do
    it 'sends a market buy order and returns order_id' do
      response = v1::PostOrderResponse.new(order_id: 'ord-buy-1')

      expect(orders_service).to receive(:buy_market)
        .with(account_id: 'acc-123', instrument_id: 'uid-sber', quantity: 3)
        .and_return(response)

      result = processor.execute(side: :buy, quantity: 3, reason: 'Initial entry')
      expect(result).to eq('ord-buy-1')
    end

    it 'sends a market sell order and returns order_id' do
      response = v1::PostOrderResponse.new(order_id: 'ord-sell-2')

      expect(orders_service).to receive(:sell_market)
        .with(account_id: 'acc-123', instrument_id: 'uid-sber', quantity: 6)
        .and_return(response)

      result = processor.execute(side: :sell, quantity: 6, reason: 'Reverse position')
      expect(result).to eq('ord-sell-2')
    end

    it 'raises ArgumentError when side is unknown' do
      expect {
        processor.execute(side: :hold, quantity: 1, reason: 'Invalid')
      }.to raise_error(ArgumentError)
    end
  end
end
