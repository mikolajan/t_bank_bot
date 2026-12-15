require 'tmpdir'

RSpec.describe 'Order recovery during restart and accurate PnL archiving' do
  let(:v1)          { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:instrument)  { double('Instrument', uid: 'uid-vtbr', ticker: 'VTBR', lot: 10) }
  let(:ops_service) { double('OperationsService') }
  let(:orders_srv)  { double('OrdersService') }

  def build_money(price)
    units = price.to_i
    nano  = ((price - units) * 1_000_000_000).round
    v1::MoneyValue.new(units: units, nano: nano, currency: 'rub')
  end

  around do |example|
    Dir.mktmpdir do |tmp_dir|
      @dir = tmp_dir
      example.run
    end
  end

  it 'records filled order on sync after restart and calculates exact PnL in StateArchiver' do
    storage = Services::StateStorage.new(
      account_id: 'acc-1',
      ticker: 'VTBR',
      strategy_id: 'vtbr_restart_test',
      dir: @dir
    )

    # 1. До перезапуска: вход LONG 4 лота по 54.00 (40 акций * 54.00 = -2160.00 RUB)
    state = Strategies::ReverseMartingale::State.new(
      storage: storage,
      strategy_id: 'vtbr_restart_test',
      lot_size: 10,
      account_id: 'acc-1'
    )
    state.lots = 4
    state.entry_price = 54.00
    state.last_filled_order = {
      last_order_id: 'ord-open',
      last_side: 'buy',
      last_qty: 4,
      last_price: 54.00,
      last_reason: 'Вход'
    }
    state.persist!

    # 2. Отправлен закрывающий ордер SELL 4, и в этот момент контейнер перезапустился
    state.last_filled_order     = nil
    state.status                = :waiting
    state.pending_order_id      = 'ord-close'
    state.pending_side          = :sell
    state.expected_lots         = 4
    state.target_lots           = 0
    state.cycle_finished        = true
    state.pending_reason        = 'Лимит лотов (4): закрытие 4 лот(ов)'
    state.persist!

    # 3. После рестарта биржа подтверждает исполнение ord-close по 53.90 (40 акций * 53.90 = +2156.00 RUB)
    order_report = double(
      'OrderState',
      execution_report_status: :EXECUTION_REPORT_STATUS_FILL,
      order_id: 'ord-close',
      average_position_price: build_money(539.0),
      executed_order_price: build_money(539.0),
      executed_commission: build_money(0.50),
      initial_commission: build_money(0.50)
    )
    allow(orders_srv).to receive(:get_order_state)
      .with(account_id: 'acc-1', order_id: 'ord-close')
      .and_return(order_report)
    allow(orders_srv).to receive(:get_order_state)
      .with(account_id: 'acc-1', order_id: 'ord-open')
      .and_return(order_report)

    lots, price, cycles = Services::AccountSynchronizer.call(
      operations_service: ops_service,
      account_id: 'acc-1',
      instrument: instrument,
      storage: storage,
      orders_service: orders_srv
    )

    expect([lots, price, cycles]).to eq([0, nil, 1])

    # 4. Восстановленный стейт завершает синхронизацию и архивируется с точным PnL (-4.00 RUB валовый, -5.00 RUB чистый)
    recovered_state = Strategies::ReverseMartingale::State.new(
      storage: storage,
      strategy_id: 'vtbr_restart_test',
      lot_size: 10,
      account_id: 'acc-1'
    )
    recovered_state.sync!(signed_lots: lots, price: price, completed_cycles: cycles)

    archive_path = Services::StateArchiver.call(storage.file_path, orders_service: orders_srv)
    summary = File.readlines(archive_path, chomp: true).map { |l| JSON.parse(l, symbolize_names: true) }.last

    expect(summary[:total_trades]).to eq(2)
    expect(summary[:gross_pnl_rub]).to eq(-4.0)
    expect(summary[:commission_rub]).to eq(1.0)
    expect(summary[:net_pnl_rub]).to eq(-5.0)
  end
end
