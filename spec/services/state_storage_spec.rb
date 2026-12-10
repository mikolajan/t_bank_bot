require 'tmpdir'

RSpec.describe Services::StateStorage do
  it 'appends records, loads last record, and clears file' do
    Dir.mktmpdir do |tmp_dir|
      storage = described_class.new(
        account_id: 'acc-1',
        ticker: 'VTBR',
        strategy_id: 'rm_02_045',
        dir: tmp_dir
      )

      expect(storage.load).to be_nil

      storage.save(lots: 1, entry_price: 55.5, completed_cycles: 0)
      storage.save(lots: -2, entry_price: 55.3, completed_cycles: 0)

      expect(storage.all_records.size).to eq(2)
      expect(storage.load).to include(lots: -2, entry_price: 55.3)

      storage.clear!
      expect(storage.load).to be_nil
    end
  end
end
