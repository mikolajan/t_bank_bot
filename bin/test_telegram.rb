require 'net/http'
require 'uri'
require 'json'

token   = ENV.fetch('TELEGRAM_BOT_TOKEN', '').strip
chat_id = ENV.fetch('TELEGRAM_CHAT_ID', '').strip

if token.empty? || chat_id.empty?
  puts 'Ошибка: не заданы TELEGRAM_BOT_TOKEN или TELEGRAM_CHAT_ID в .env'
  exit 1
end

uri  = URI("https://api.telegram.org/bot#{token}/sendMessage")
http = Net::HTTP.new(uri.host, uri.port)
http.use_ssl      = true
http.open_timeout = 5
http.read_timeout = 10

req = Net::HTTP::Post.new(uri.request_uri, 'Content-Type' => 'application/json')
req.body = {
  chat_id: chat_id,
  text: "🤖 <b>Тест связи с торговым ботом</b>\nКанал подключен успешно ✅",
  parse_mode: 'HTML'
}.to_json

puts "Отправляем запрос на #{uri.host} в чат #{chat_id}..."
response = http.request(req)

puts "HTTP статус: #{response.code}"
puts "Ответ API:   #{response.body.force_encoding('UTF-8').scrub}"
