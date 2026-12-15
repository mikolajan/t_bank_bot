require 'json'
require 'fileutils'
require 'time'

module Services
  class StateArchiver
    def self.call(file_path, orders_service: nil)
      new(file_path, orders_service: orders_service).call
    end

    def initialize(file_path, orders_service: nil)
      @file_path      = file_path
      @orders_service = orders_service
    end

    def call
      return nil unless @file_path && File.exist?(@file_path)

      records = read_records
      return nil if records.empty?

      summary = build_summary(records)
      log_summary(summary)

      File.open(@file_path, 'a') { |f| f.puts(summary.merge(archived_at: Time.now.iso8601).to_json) }
      move_to_archive(summary[:strategy_id])
    end

    private

    def read_records
      File.readlines(@file_path, chomp: true).reject(&:empty?).filter_map do |line|
        JSON.parse(line, symbolize_names: true)
      rescue JSON::ParserError
        nil
      end
    end

    def build_summary(records)
      last        = records.last
      strategy_id = last[:strategy_id] || 'unknown'
      lot_size    = [last[:lot_size].to_i, 1].max

      trades    = records.select { |r| r[:last_order_id] }
      reversals = trades.count { |r| r[:last_reason].to_s.start_with?('Переворот') }

      cash_flow = trades.sum do |r|
        amount = r[:last_price].to_f * r[:last_qty].to_i * lot_size
        r[:last_side].to_s == 'sell' ? amount : -amount
      end

      open_lots = last[:lots].to_i
      if open_lots != 0 && last[:entry_price]
        cash_flow += open_lots * last[:entry_price].to_f * lot_size
      end

      order_ids  = trades.map { |r| r[:last_order_id] }.uniq
      commission = fetch_real_commission(last[:account_id], order_ids)

      {
        event: 'summary',
        strategy_id: strategy_id,
        completed_cycles: last[:completed_cycles].to_i,
        total_trades: trades.size,
        reversals: reversals,
        gross_pnl_rub: cash_flow.round(2),
        commission_rub: commission.round(2),
        net_pnl_rub: (cash_flow - commission).round(2)
      }
    end

    def fetch_real_commission(account_id, order_ids)
      return 0.0 if @orders_service.nil? || account_id.nil? || order_ids.empty?

      order_ids.sum do |order_id|
        order_state = @orders_service.get_order_state(account_id: account_id, order_id: order_id)
        money = order_state.executed_commission || order_state.initial_commission
        money ? (money.units.to_f + (money.nano.to_f / 1_000_000_000)).abs : 0.0
      end
    rescue => e
      Log.warn "[STATE_ARCHIVER] Не удалось получить комиссию из API (#{e.message})."
      0.0
    end

    def move_to_archive(strategy_id)
      archive_dir = File.join(File.dirname(@file_path), 'archive')
      FileUtils.mkdir_p(archive_dir)

      timestamp    = Time.now.strftime('%Y%m%d_%H%M%S')
      archive_path = File.join(archive_dir, "#{timestamp}_#{File.basename(@file_path)}")
      File.rename(@file_path, archive_path)

      Log.info "[#{strategy_id}] Лог сессии перенесен в архив: #{archive_path}"
      archive_path
    end

    def log_summary(summary)
      Log.info format(
        '[%s] [SUMMARY] Циклов: %d | Сделок: %d (переворотов: %d) | Валовый PnL: %+.2f RUB | Комиссия: -%.2f RUB | Заработано чисто: %+.2f RUB',
        summary[:strategy_id],
        summary[:completed_cycles],
        summary[:total_trades],
        summary[:reversals],
        summary[:gross_pnl_rub],
        summary[:commission_rub],
        summary[:net_pnl_rub]
      )

      emoji = summary[:net_pnl_rub] >= 0 ? '✅' : '🔻'
      Support::TelegramNotifier.notify(
        "#{emoji} <b>Итог дня</b> <code>#{summary[:strategy_id]}</code>\n" \
        "Циклов: <b>#{summary[:completed_cycles]}</b> | Сделок: #{summary[:total_trades]} (перев.: #{summary[:reversals]})\n" \
        "Валовый PnL: #{format('%+.2f RUB', summary[:gross_pnl_rub])}\n" \
        "Комиссия: -#{format('%.2f RUB', summary[:commission_rub])}\n" \
        "Чистый итог: <b>#{format('%+.2f RUB', summary[:net_pnl_rub])}</b>"
      )
    end
  end
end
