require 'json'
require 'fileutils'

module Services
  class StateStorage
    DEFAULT_DIR = File.expand_path('../../log/states', __dir__)

    attr_reader :file_path, :account_id

    def initialize(account_id:, ticker:, strategy_id:, dir: DEFAULT_DIR)
      FileUtils.mkdir_p(dir)
      @account_id = account_id
      safe_name   = [account_id, ticker, strategy_id].map { |s| s.to_s.gsub(/[^a-zA-Z0-9_-]/, '_') }.join('_')
      @file_path  = File.join(dir, "#{safe_name}.jsonl")
    end

    def load
      return nil unless File.exist?(@file_path)

      last_line = File.readlines(@file_path, chomp: true).reject(&:empty?).last
      return nil unless last_line

      JSON.parse(last_line, symbolize_names: true)
    rescue JSON::ParserError => e
      Log.warn "[STORAGE] Повреждена запись в #{@file_path}: #{e.message}. Игнорируем."
      nil
    end

    def all_records
      return [] unless File.exist?(@file_path)

      File.readlines(@file_path, chomp: true).reject(&:empty?).filter_map do |line|
        JSON.parse(line, symbolize_names: true)
      rescue JSON::ParserError
        nil
      end
    end

    def save(data)
      File.open(@file_path, 'a') { |f| f.puts(data.to_json) }
    end

    def clear!
      File.delete(@file_path) if File.exist?(@file_path)
    end
  end
end
