require 'tmpdir'

RSpec.describe Services::AccountSynchronizer do
  let(:v1)                 { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:operations_service) { double('OperationsService') }
  let(:orders_service)     { double('OrdersService') }
  let(:instrument)         { double('Instrument', uid: 'uid-vtbr', ticker: 'VTBR', lot: 10) }

  def money(price)
    units = price.to_i
    nano  = ((price - units) * 1_000_000_000).round
    v1::MoneyValue.new(units: units, nano: nano, currency: 'rub')
  end

  describe 'when storage is provided (multi-strategy recovery mode)' do
    it 'returns [0, nil, 0] when storage file does not exist yet' do
      Dir.mktmpdir do |tmp_dir|
        storage = Services::StateStorage.new(account_id: 'acc-1', ticker: 'VTBR', strategy_id: 's1', dir: tmp_dir)

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-1',
          instrument: instrument,
          storage: storage,
          orders_service: orders_service
        )

        expect(result).to eq([0, nil, 0])
      end
    end

    it 'restores saved position directly when there are no pending orders' do
      Dir.mktmpdir do |tmp_dir|
        storage = Services::StateStorage.new(account_id: 'acc-1', ticker: 'VTBR', strategy_id: 's1', dir: tmp_dir)
        storage.save(lots: -2, entry_price: 299.4, completed_cycles: 3, pending_order_id: nil, pending_client_order_id: nil)

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-1',
          instrument: instrument,
          storage: storage,
          orders_service: orders_service
        )

        expect(result).to eq([-2, 299.4, 3])
      end
    end

    it 'resolves filled pending_order_id via get_order_state' do
      Dir.mktmpdir do |tmp_dir|
        storage = Services::StateStorage.new(account_id: 'acc-1', ticker: 'VTBR', strategy_id: 's1', dir: tmp_dir)
        storage.save(
          lots: 1,
          entry_price: 300.0,
          completed_cycles: 0,
          pending_order_id: 'broker-ord-55',
          target_lots: -2,
          cycle_finished: false
        )

        report = double(
          'OrderState',
          execution_report_status: :EXECUTION_REPORT_STATUS_FILL,
          average_position_price: money(2994.0),
          executed_order_price: nil
        )
        expect(orders_service).to receive(:get_order_state)
          .with(account_id: 'acc-1', order_id: 'broker-ord-55')
          .and_return(report)

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-1',
          instrument: instrument,
          storage: storage,
          orders_service: orders_service
        )

        expect(result).to eq([-2, 299.4, 0])
      end
    end

    it 'resolves interrupted send via idempotent retry using pending_client_order_id' do
      Dir.mktmpdir do |tmp_dir|
        storage = Services::StateStorage.new(account_id: 'acc-1', ticker: 'VTBR', strategy_id: 's1', dir: tmp_dir)
        storage.save(
          lots: -2,
          entry_price: 299.4,
          completed_cycles: 1,
          pending_client_order_id: 'client-uuid-777',
          pending_order_id: nil,
          pending_side: 'buy',
          pending_quantity: 2,
          target_lots: 0,
          cycle_finished: true
        )

        report = double(
          'PostOrderResponse',
          execution_report_status: :EXECUTION_REPORT_STATUS_FILL,
          average_position_price: money(2980.0),
          executed_order_price: nil
        )
        expect(orders_service).to receive(:buy_market)
          .with(account_id: 'acc-1', instrument_id: 'uid-vtbr', quantity: 2, order_id: 'client-uuid-777')
          .and_return(report)

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-1',
          instrument: instrument,
          storage: storage,
          orders_service: orders_service
        )

        expect(result).to eq([0, nil, 2])
      end
    end
  end
end
