RSpec.describe Services::OrderProcessor do
  let(:orders_service) { double('OrdersService') }
  let(:instrument)     { double('Instrument', uid: 'uid-vtbr', ticker: 'VTBR') }

  subject(:processor) do
    described_class.new(
      orders_service: orders_service,
      account_id: 'acc-1',
      instrument: instrument
    )
  end

  describe '#execute' do
    it 'executes buy market order with provided order_id and returns broker order_id' do
      response = double('PostOrderResponse', order_id: 'broker-ord-123')
      expect(orders_service).to receive(:buy_market)
        .with(account_id: 'acc-1', instrument_id: 'uid-vtbr', quantity: 2, order_id: 'client-uuid-1')
        .and_return(response)

      result = processor.execute({ side: :buy, quantity: 2, reason: 'Вход' }, order_id: 'client-uuid-1')
      expect(result).to eq('broker-ord-123')
    end

    it 'executes sell market order and returns broker order_id' do
      response = double('PostOrderResponse', order_id: 'broker-ord-456')
      expect(orders_service).to receive(:sell_market)
        .with(account_id: 'acc-1', instrument_id: 'uid-vtbr', quantity: 3, order_id: 'client-uuid-2')
        .and_return(response)

      result = processor.execute({ side: :sell, quantity: 3, reason: 'Переворот' }, order_id: 'client-uuid-2')
      expect(result).to eq('broker-ord-456')
    end

    it 'raises ArgumentError on unknown side' do
      expect {
        processor.execute({ side: :hold, quantity: 1, reason: 'Тест' })
      }.to raise_error(ArgumentError)
    end

    it 'wraps service errors into OrderRejectedError' do
      allow(orders_service).to receive(:buy_market).and_raise(RuntimeError, '30079: Инструмент недоступен')

      expect {
        processor.execute({ side: :buy, quantity: 1, reason: 'Вход' })
      }.to raise_error(described_class::OrderRejectedError, /30079/)
    end
  end

  describe described_class::OrderRejectedError do
    it 'detects market_closed?' do
      expect(described_class.new('30079: Инструмент недоступен для торгов').market_closed?).to be(true)
      expect(described_class.new('Биржа закрыта').market_closed?).to be(true)
      expect(described_class.new('Недостаточно активов').market_closed?).to be(false)
    end

    it 'detects asset_mismatch?' do
      expect(described_class.new('30049: Недостаточно активов для заявки').asset_mismatch?).to be(true)
      expect(described_class.new('Превышен лимит маржи').asset_mismatch?).to be(true)
      expect(described_class.new('Биржа закрыта').asset_mismatch?).to be(false)
    end

    it 'detects price_limit?' do
      expect(described_class.new('30057: Цена за пределами планки').price_limit?).to be(true)
      expect(described_class.new('Ограничение волатильности').price_limit?).to be(true)
      expect(described_class.new('Биржа закрыта').price_limit?).to be(false)
    end

    it 'detects rate_limited?' do
      expect(described_class.new('gRPC error: RESOURCE_EXHAUSTED').rate_limited?).to be(true)
      expect(described_class.new('HTTP 429 Too Many Requests').rate_limited?).to be(true)
      expect(described_class.new('Биржа закрыта').rate_limited?).to be(false)
    end

    it 'detects network_error?' do
      expect(described_class.new('gRPC error: DEADLINE_EXCEEDED').network_error?).to be(true)
      expect(described_class.new('gRPC error: UNAVAILABLE').network_error?).to be(true)
      expect(described_class.new('Таймаут соединения').network_error?).to be(true)
      expect(described_class.new('Биржа закрыта').network_error?).to be(false)
    end
  end
end
