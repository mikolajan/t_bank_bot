# docker compose run --rm trading_bot bundle exec ruby bin/render_channels_html.rb

require 'json'
require 'fileutils'
require 'time'

log_dir = File.expand_path('../log', __dir__)
tmp_dir = File.expand_path('../tmp', __dir__)
FileUtils.mkdir_p(tmp_dir)

date_str = ARGV[0] || Dir.glob(File.join(log_dir, 'channels_*.jsonl'))
                         .map { |f| File.basename(f)[/\d{4}-\d{2}-\d{2}/] }
                         .compact
                         .max

unless date_str
  puts 'Не найдено ни одного файла log/channels_YYYY-MM-DD.jsonl'
  exit 1
end

in_path = File.join(log_dir, "channels_#{date_str}.jsonl")
unless File.exist?(in_path)
  puts "Файл #{in_path} не найден."
  exit 1
end

events = File.readlines(in_path).filter_map { |l| JSON.parse(l, symbolize_names: true) rescue nil }

detected_by_id = {}
resolved_by_id = {}

events.each do |ev|
  if ev[:event] == 'detected'
    detected_by_id[ev[:id]] = ev
  elsif ev[:event] == 'resolved'
    resolved_by_id[ev[:id]] = ev
  end
end

channels = detected_by_id.values.map do |det|
  res = resolved_by_id[det[:id]]
  det.merge(
    outcome: res ? res[:outcome] : 'open',
    exit_price: res ? res[:exit_price] : nil,
    resolved_at: res ? res[:resolved_at] : nil,
    result_pct: res ? res[:result_pct] : nil,
    duration_min: res ? res[:duration_min] : nil
  )
end

if channels.empty?
  puts "В файле #{in_path} пока нет зафиксированных каналов."
  exit 0
end

out_path = File.join(tmp_dir, "channels_#{date_str}.html")

html = <<~HTML
  <!DOCTYPE html>
  <html lang="ru">
  <head>
    <meta charset="UTF-8">
    <title>Найденные каналы MOEX — #{date_str}</title>
    <script src="https://unpkg.com"></script>
    <style>
      body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 24px; }
      h1 { font-size: 22px; margin-bottom: 20px; color: #f8fafc; }
      .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(620px, 1fr)); gap: 24px; }
      .card { background: #1e293b; border: 1px solid #334155; border-radius: 12px; padding: 16px; box-shadow: 0 4px 12px rgba(0,0,0,0.3); }
      .header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 10px; }
      .title { font-size: 16px; font-weight: 700; }
      .badge { padding: 4px 10px; border-radius: 6px; font-size: 12px; font-weight: 700; text-transform: uppercase; }
      .bounce { background: #065f46; color: #6ee7b7; }
      .breakout { background: #7f1d1d; color: #fca5a5; }
      .expired, .open { background: #334155; color: #cbd5e1; }
      .meta { font-size: 13px; color: #94a3b8; margin-bottom: 12px; line-height: 1.5; }
      .chart-box { width: 100%; height: 320px; }
    </style>
  </head>
  <body>
    <h1>Найденные горизонтальные каналы за #{date_str} (всего: #{channels.size})</h1>
    <div class="grid" id="grid"></div>

    <script>
      const channels = #{JSON.generate(channels)};
      const grid = document.getElementById('grid');

      channels.forEach((ch, idx) => {
        const card = document.createElement('div');
        card.className = 'card';

        const timeStr = (ch.detected_at || '').slice(11, 16);
        const dirLabel = ch.direction === 'long' ? '🟢 LONG (от пола)' : '🔴 SHORT (от потолка)';
        const outcomeText = ch.outcome === 'bounce'
          ? `✅ ОТСКОК (${ch.result_pct > 0 ? '+' : ''}${ch.result_pct}% за ${ch.duration_min}м)`
          : ch.outcome === 'breakout'
          ? `❌ ПРОБОЙ (${ch.result_pct}% за ${ch.duration_min}м)`
          : `⏳ ${ch.outcome}`;

        card.innerHTML = `
          <div class="header">
            <div class="title">${ch.ticker} · ${timeStr} МСК · Окно ${ch.lookback_bars || 40}м · ${dirLabel}</div>
            <span class="badge ${ch.outcome}">${outcomeText}</span>
          </div>
          <div class="meta">
            Ширина: <b>${ch.width_pct}%</b> | Пол: <b>${ch.floor_price}</b> | Потолок: <b>${ch.ceil_price}</b> |
            Вход: <b>${ch.entry_price}</b> | Цель: <b>${ch.target_price}</b> | Стоп: <b>${ch.stop_price}</b>
          </div>
          <div class="chart-box" id="chart-${idx}"></div>
        `;
        grid.appendChild(card);

        const bars = ch.bars || [];
        if (bars.length === 0) {
          document.getElementById(`chart-${idx}`).innerHTML = '<div style="padding:40px;color:#64748b;">Нет сохранённых свечей для этого канала</div>';
          return;
        }

        const chart = LightweightCharts.createChart(document.getElementById(`chart-${idx}`), {
          layout: { background: { color: '#0f172a' }, textColor: '#cbd5e1' },
          grid: { vertLines: { color: '#1e293b' }, horzLines: { color: '#1e293b' } },
          timeScale: { timeVisible: true, secondsVisible: false }
        });

        const series = chart.addCandlestickSeries({
          upColor: '#10b981', downColor: '#ef4444', borderVisible: false,
          wickUpColor: '#10b981', wickDownColor: '#ef4444'
        });

        const baseDate = ch.date_str || '2026-12-24';
        const candleData = bars.map((b, i) => {
          const ts = Math.floor(new Date(`${baseDate}T${b.t}:00+03:00`).getTime() / 1000) + i;
          return { time: ts, open: b.o, high: b.h, low: b.l, close: b.c };
        });

        series.setData(candleData);

        series.createPriceLine({ price: ch.ceil_price, color: '#ef4444', lineWidth: 2, lineStyle: 0, title: 'Потолок' });
        series.createPriceLine({ price: ch.floor_price, color: '#10b981', lineWidth: 2, lineStyle: 0, title: 'Пол' });
        series.createPriceLine({ price: ch.target_price, color: '#38bdf8', lineWidth: 1, lineStyle: 2, title: 'Цель' });
        series.createPriceLine({ price: ch.stop_price, color: '#f59e0b', lineWidth: 1, lineStyle: 2, title: 'Стоп' });

        chart.timeScale().fitContent();
      });
    </script>
  </body>
  </html>
HTML

File.write(out_path, html)
puts "Готово! Откройте файл в браузере: #{out_path}"
