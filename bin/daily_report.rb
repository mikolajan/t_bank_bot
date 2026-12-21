# docker compose run --rm trading_bot bundle exec ruby bin/daily_report.rb
# docker compose run --rm trading_bot bundle exec ruby bin/daily_report.rb 20261214

require "json"

date_prefix = ARGV[0] || Time.now.strftime("%Y%m%d")
files = Dir.glob("log/states/archive/#{date_prefix}_*.jsonl").sort

if files.empty?
  puts "Архивов за #{date_prefix} не найдено."
  exit
end

puts format("%-35s | %-6s | %-6s | %-7s | %-9s | %-9s | %-9s",
            "Стратегия", "Циклов", "Сделок", "Перев.", "Валовый", "Комиссия", "Чистый PnL")
puts "-" * 100

tot_cycles = tot_trades = tot_rev = 0
tot_gross = tot_comm = tot_net = 0.0

files.each do |path|
  lines = File.readlines(path, chomp: true).reject(&:empty?)
  summary = lines.reverse.map { |l| JSON.parse(l, symbolize_names: true) rescue nil }
                  .find { |r| r && r[:event] == "summary" }
  next unless summary

  tot_cycles += summary[:completed_cycles].to_i
  tot_trades += summary[:total_trades].to_i
  tot_rev    += summary[:reversals].to_i
  tot_gross  += summary[:gross_pnl_rub].to_f
  tot_comm   += summary[:commission_rub].to_f
  tot_net    += summary[:net_pnl_rub].to_f

  puts format("%-35s | %6d | %6d | %7d | %+8.2f₽ | %8.2f₽ | %+8.2f₽",
              summary[:strategy_id],
              summary[:completed_cycles],
              summary[:total_trades],
              summary[:reversals],
              summary[:gross_pnl_rub],
              summary[:commission_rub],
              summary[:net_pnl_rub])
end

puts "-" * 100
puts format("%-35s | %6d | %6d | %7d | %+8.2f₽ | %8.2f₽ | %+8.2f₽",
            "ИТОГО (#{files.size})", tot_cycles, tot_trades, tot_rev, tot_gross, tot_comm, tot_net)
