require 'tmpdir'

RSpec.describe Services::StateArchiver do
  it 'reads file by path, calculates summary, appends it, and moves file to archive' do
    Dir.mktmpdir do |tmp_dir|
      storage = Services::StateStorage.new(
        account_id: 'acc-1',
        ticker: 'VTBR',
        strategy_id: 'vtbr_02_045',
        dir: tmp_dir
      )

      storage.save(strategy_id: 'vtbr_02_045', lot_size: 10, completed_cycles: 0, last_order_id: 'ord-1', last_side: 'buy', last_qty: 1, last_price: 55.0, last_reason: 'Первый вход по рынку')
      storage.save(strategy_id: 'vtbr_02_045', lot_size: 10, completed_cycles: 0, last_order_id: 'ord-2', last_side: 'sell', last_qty: 3, last_price: 54.8, last_reason: 'Переворот (-0.36%)')
      storage.save(strategy_id: 'vtbr_02_045', lot_size: 10, completed_cycles: 1, last_order_id: 'ord-3', last_side: 'buy', last_qty: 2, last_price: 54.5, last_reason: 'Тейк-профит (+0.55%)')

      archive_path = described_class.call(storage.file_path)

      expect(File.exist?(storage.file_path)).to be(false)
      expect(File.exist?(archive_path)).to be(true)
      expect(archive_path).to include('/archive/')

      summary = JSON.parse(File.readlines(archive_path, chomp: true).last, symbolize_names: true)
      expect(summary).to include(
        event: 'summary',
        strategy_id: 'vtbr_02_045',
        completed_cycles: 1,
        total_trades: 3,
        reversals: 1,
        gross_pnl_rub: 4.0
      )
    end
  end
end
