require 'json'

module Services
  class DailySummaryNotifier
    def self.call(date = Time.now)
      new(date).call
    end

    def initialize(date = Time.now)
      @date_prefix = date.strftime('%Y%m%d')
      @date_label  = date.strftime('%d.%m.%Y')
    end

    def call
      archive_dir = File.expand_path('../../log/states/archive', __dir__)
      files       = Dir.glob(File.join(archive_dir, "#{@date_prefix}_*.jsonl")).sort
      return if files.empty?

      summaries = files.filter_map { |path| extract_summary(path) }
      return if summaries.empty?

      tot_cycles = summaries.sum { |s| s[:completed_cycles].to_i }
      tot_trades = summaries.sum { |s| s[:total_trades].to_i }
      tot_rev    = summaries.sum { |s| s[:reversals].to_i }
      tot_gross  = summaries.sum { |s| s[:gross_pnl_rub].to_f }
      tot_comm   = summaries.sum { |s| s[:commission_rub].to_f }
      tot_net    = summaries.sum { |s| s[:net_pnl_rub].to_f }

      icon = tot_net >= 0 ? '📈' : '📉'
      lines = [
        "#{icon} <b>Итоги торгового дня (#{@date_label})</b>",
        "Запусков: <b>#{summaries.size}</b> | Циклов: <b>#{tot_cycles}</b> | Сделок: <b>#{tot_trades}</b> | Перев.: <b>#{tot_rev}</b>",
        "Валовый PnL: <b>#{format('%+.2f', tot_gross)} ₽</b>",
        "Комиссия: <b>-#{format('%.2f', tot_comm)} ₽</b>",
        "Чистый итог: <b>#{format('%+.2f', tot_net)} ₽</b>",
        '',
        '<b>По стратегиям:</b>'
      ]

      summaries.each do |s|
        net  = s[:net_pnl_rub].to_f
        mark = net >= 0 ? '🟢' : '🔴'
        lines << "#{mark} <code>#{s[:strategy_id]}</code>: <b>#{format('%+.2f', net)} ₽</b> (циклов: #{s[:completed_cycles]}, перев.: #{s[:reversals]})"
      end

      Support::TelegramNotifier.notify(lines.join("\n"))
    rescue => e
      Log.warn "[DAILY_SUMMARY] Не удалось сформировать вечерний отчет: #{e.message}" if defined?(Log)
    end

    private

    def extract_summary(path)
      lines = File.readlines(path, chomp: true).reject(&:empty?)
      lines.reverse
           .filter_map { |l| JSON.parse(l, symbolize_names: true) rescue nil }
           .find { |r| r[:event] == 'summary' }
    end
  end
end
