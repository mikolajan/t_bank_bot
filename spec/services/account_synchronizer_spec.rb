RSpec.describe Services::AccountSynchronizer do
  let(:v1)                 { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:operations_service) { instance_double(v1::Client::OperationsService) }
  let(:instrument)         { v1::Instrument.new(uid: 'uid-sber', ticker: 'SBER', lot: 10) }

  def build_operation_item(price_units:, price_nano: 0, seconds_ago: 60)
    v1::OperationItem.new(
      instrument_uid: 'uid-sber',
      state: :OPERATION_STATE_EXECUTED,
      price: v1::MoneyValue.new(units: price_units, nano: price_nano),
      date: Google::Protobuf::Timestamp.new(seconds: Time.now.to_i - seconds_ago)
    )
  end

  describe '.call' do
    context 'when position is flat (absent or zero balance)' do
      it 'returns [0, nil] without querying operations history' do
        other_security = v1::PositionsSecurities.new(instrument_uid: 'uid-gazp', balance: 50)
        allow(operations_service).to receive(:get_positions).with(account_id: 'acc-123').and_return([other_security])
        expect(operations_service).not_to receive(:get_operations_by_cursor)

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-123',
          instrument: instrument
        )

        expect(result).to eq([0, nil])
      end
    end

    context 'when long position is open' do
      it 'converts shares to lots and returns the latest executed trade price' do
        security = v1::PositionsSecurities.new(instrument_uid: 'uid-sber', balance: 30) # 30 shares / 10 lot = 3 lots
        allow(operations_service).to receive(:get_positions).with(account_id: 'acc-123').and_return([security])

        older_trade  = build_operation_item(price_units: 300, seconds_ago: 3600)
        latest_trade = build_operation_item(price_units: 305, price_nano: 500_000_000, seconds_ago: 60)

        expect(operations_service).to receive(:get_operations_by_cursor)
          .with(hash_including(account_id: 'acc-123', instrument_id: 'uid-sber', limit: 5))
          .once
          .and_return([older_trade, latest_trade])

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-123',
          instrument: instrument
        )

        expect(result).to eq([3, 305.5])
      end
    end

    context 'when short position is open' do
      it 'returns negative lots and last trade price' do
        security = v1::PositionsSecurities.new(instrument_uid: 'uid-sber', balance: -20) # -20 shares / 10 lot = -2 lots
        allow(operations_service).to receive(:get_positions).with(account_id: 'acc-123').and_return([security])

        short_trade = build_operation_item(price_units: 299, price_nano: 400_000_000)
        allow(operations_service).to receive(:get_operations_by_cursor).and_return([short_trade])

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-123',
          instrument: instrument
        )

        expect(result).to eq([-2, 299.4])
      end
    end

    context 'with step-by-step lookback (1 -> 7 -> 14 days)' do
      before do
        security = v1::PositionsSecurities.new(instrument_uid: 'uid-sber', balance: 10)
        allow(operations_service).to receive(:get_positions).and_return([security])
      end

      it 'expands lookback window up to 14 days when recent days have no trades' do
        old_trade = build_operation_item(price_units: 290, seconds_ago: 10 * 24 * 60 * 60)

        expect(operations_service).to receive(:get_operations_by_cursor).and_return([], [], [old_trade])

        result = described_class.call(
          operations_service: operations_service,
          account_id: 'acc-123',
          instrument: instrument
        )

        expect(result).to eq([1, 290.0])
      end

      it 'raises an error if no trades are found within 14 days' do
        expect(operations_service).to receive(:get_operations_by_cursor).exactly(3).times.and_return([])

        expect {
          described_class.call(
            operations_service: operations_service,
            account_id: 'acc-123',
            instrument: instrument
          )
        }.to raise_error(RuntimeError, /14/)
      end
    end
  end
end
