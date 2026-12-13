require 'tmpdir'

RSpec.describe Services::StateRecovery do
  around do |example|
    Dir.mktmpdir do |tmp_dir|
      @dir = tmp_dir
      example.run
    end
  end

  it 'returns options for active strategies and archives stopped ones' do
    active_storage = Services::StateStorage.new(
      account_id: 'acc-1',
      ticker: 'SBER',
      strategy_id: 'sber_active_1',
      dir: @dir
    )
    active_storage.save(
      account_id: 'acc-1',
      strategy_id: 'sber_active_1',
      status: 'ready',
      lots: -2,
      completed_cycles: 1,
      options: {
        instrument_uid: 'uid-sber',
        base_lots: 1,
        reverse_step_pct: 0.45,
        take_profit_pct: 1.0,
        max_lots: 4,
        max_cycles: 5
      }
    )

    stopped_storage = Services::StateStorage.new(
      account_id: 'acc-1',
      ticker: 'VTBR',
      strategy_id: 'vtbr_stopped_1',
      dir: @dir
    )
    stopped_storage.save(
      account_id: 'acc-1',
      strategy_id: 'vtbr_stopped_1',
      status: 'stopped',
      lots: 0,
      completed_cycles: 5,
      options: { instrument_uid: 'uid-vtbr' }
    )

    configs = described_class.call(dir: @dir)

    expect(configs.size).to eq(1)
    expect(configs.first).to include(
      strategy_id: 'sber_active_1',
      account_id: 'acc-1',
      instrument_uid: 'uid-sber',
      reverse_step_pct: 0.45,
      take_profit_pct: 1.0,
      max_lots: 4
    )

    # Активный файл остался на месте, а завершенный перенесен в archive/
    expect(File.exist?(active_storage.file_path)).to be(true)
    expect(File.exist?(stopped_storage.file_path)).to be(false)
    expect(Dir.glob(File.join(@dir, 'archive', '*vtbr_stopped_1*.jsonl')).size).to eq(1)
  end

  it 'skips corrupted lines or records without instrument_uid' do
    broken_path = File.join(@dir, 'broken.jsonl')
    File.write(broken_path, "{invalid json\n")

    no_uid_storage = Services::StateStorage.new(
      account_id: 'acc-1',
      ticker: 'VTBR',
      strategy_id: 'legacy_no_uid',
      dir: @dir
    )
    no_uid_storage.save(account_id: 'acc-1', strategy_id: 'legacy_no_uid', status: 'ready', options: {})

    expect(described_class.call(dir: @dir)).to eq([])
  end
end
