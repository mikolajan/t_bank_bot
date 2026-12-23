# docker compose run --rm trading_bot bundle exec ruby bin/analyze_stats.rb

require 'json'

COMM_PER_SIDE = 0.055 # 0.055% на сторону (0.11% за круг)

log_dir = File.expand_path('../log', __dir__)

dates = if ARGV.any?
          ARGV
        else
          Dir.glob(File.join(log_dir, '{impulses,channels}_*.jsonl'))
             .map { |f| File.basename(f)[/\d{4}-\d{2}-\d{2}/] }
             .compact
             .uniq
             .sort
        end

if dates.empty?
  puts "В папке #{log_dir} пока нет файлов статистики за выбранные даты."
  exit 0
end

puts "=== 1. СВОДНАЯ СТАТИСТИКА ИМПУЛЬСОВ (#{dates.join(', ')}) ==="
imp_resolved = dates.flat_map do |d|
  path = File.join(log_dir, "impulses_#{d}.jsonl")
  next [] unless File.exist?(path)

  File.readlines(path)
      .filter_map { |l| JSON.parse(l, symbolize_names: true) rescue nil }
      .select { |e| e[:event] == 'resolved' }
end

if imp_resolved.any?
  puts format(
    '%-6s | %-12s | %-5s | %-4s | %-4s | %-5s | %-9s | %-9s',
    'Тикер', 'Профиль', 'Всего', 'Тейк', 'Стоп', 'Вечер', 'Валовый%', 'Чистый%'
  )
  puts '-' * 74

  imp_resolved.group_by { |r| [r[:ticker], "#{r[:threshold_pct]}% / #{r[:window_min]}m"] }.sort.each do |(ticker, prof), list|
    tp    = list.count { |r| r[:outcome] == 'take_profit' }
    sl    = list.count { |r| r[:outcome] == 'stop_loss' }
    eod   = list.count { |r| r[:outcome] == 'eod' }
    gross = list.sum { |r| r[:net_lots_pct].to_f }
    comm  = list.sum do |r|
      sides = case r[:reversals].to_i
              when 0 then 2
              when 1 then 6
              else 14
              end
      sides * COMM_PER_SIDE
    end
    net = gross - comm

    puts format(
      '%-6s | %-12s | %5d | %4d | %4d | %5d | %+8.2f%% | %+8.2f%%',
      ticker, prof, list.size, tp, sl, eod, gross, net
    )
  end
else
  puts 'Завершённых импульсов не найдено.'
end

puts "\n=== 2. СВОДНАЯ СТАТИСТИКА КАНАЛОВ (#{dates.join(', ')}) ==="
ch_resolved = dates.flat_map do |d|
  path = File.join(log_dir, "channels_#{d}.jsonl")
  next [] unless File.exist?(path)

  File.readlines(path)
      .filter_map { |l| JSON.parse(l, symbolize_names: true) rescue nil }
      .select { |e| e[:event] == 'resolved' }
end

if ch_resolved.any?
  puts format(
    '%-6s | %-5s | %-7s | %-6s | %-6s | %-5s | %-9s | %-9s',
    'Тикер', 'Окно', 'Каналов', 'Отскок', 'Пробой', 'Вечер', 'Валовый%', 'Чистый%'
  )
  puts '-' * 72

  ch_resolved.group_by { |r| [r[:ticker], r[:lookback_bars] || 25] }.sort.each do |(ticker, win), list|
    bnc   = list.count { |r| r[:outcome] == 'bounce' }
    brk   = list.count { |r| r[:outcome] == 'breakout' }
    exp   = list.count { |r| r[:outcome] == 'expired' }
    gross = list.sum { |r| r[:result_pct].to_f }
    net   = gross - (list.size * COMM_PER_SIDE * 2)

    puts format(
      '%-6s | %4dm | %7d | %6d | %6d | %5d | %+8.2f%% | %+8.2f%%',
      ticker, win, list.size, bnc, brk, exp, gross, net
    )
  end

  puts "\n=== 3. ДЕТАЛИ ПО КАЖДОМУ КАНАЛУ ==="
  ch_resolved.each do |r|
    t_str = r[:detected_at].to_s[0, 16].tr('T', ' ')
    win   = r[:lookback_bars] ? "#{r[:lookback_bars]}м" : '25м'
    puts format(
      '  %-16s | %-6s | %4s | %-5s | Шир: %5.2f%% | %s (%+.2f%% за %3d мин)',
      t_str, r[:ticker], win, r[:direction].upcase, r[:width_pct],
      r[:outcome].upcase, r[:result_pct], r[:duration_min]
    )
  end
else
  puts 'Завершённых каналов не найдено.'
end
