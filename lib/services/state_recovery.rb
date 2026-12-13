require 'json'

module Services
  class StateRecovery
    def self.call(dir: StateStorage::DEFAULT_DIR, orders_service: nil)
      new(dir: dir, orders_service: orders_service).call
    end

    def initialize(dir: StateStorage::DEFAULT_DIR, orders_service: nil)
      @dir            = dir
      @orders_service = orders_service
    end

    def call
      return [] unless Dir.exist?(@dir)

      recovered_configs = []

      Dir.glob(File.join(@dir, '*.jsonl')).sort.each do |file_path|
        record = read_last_record(file_path)
        next unless record

        strategy_id = record[:strategy_id] || File.basename(file_path, '.jsonl')

        if record[:status].to_s == 'stopped' || record[:event].to_s == 'summary'
          Log.info "[RECOVERY] Найден завершенный файл состояния [#{strategy_id}]. Переносим в архив..."
          StateArchiver.call(file_path, orders_service: @orders_service)
          next
        end

        options = (record[:options] || {}).transform_keys(&:to_sym)
        if options[:instrument_uid].to_s.empty?
          Log.warn "[RECOVERY] В файле #{file_path} отсутствует instrument_uid для [#{strategy_id}]. Пропускаем."
          next
        end

        Log.info "[RECOVERY] Восстанавливаем стратегию [#{strategy_id}] (статус: #{record[:status]}, лоты: #{record[:lots]}, циклов: #{record[:completed_cycles]})"

        recovered_configs << options.merge(
          strategy_id: strategy_id,
          account_id: record[:account_id]
        ).compact
      end

      recovered_configs
    end

    private

    def read_last_record(file_path)
      last_line = File.readlines(file_path, chomp: true).reject(&:empty?).last
      return nil unless last_line

      JSON.parse(last_line, symbolize_names: true)
    rescue JSON::ParserError => e
      Log.warn "[RECOVERY] Повреждена запись в #{file_path}: #{e.message}"
      nil
    end
  end
end
