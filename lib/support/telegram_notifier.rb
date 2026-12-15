require 'net/http'
require 'uri'
require 'json'

module Support
  class TelegramNotifier
    API_BASE = 'https://api.telegram.org'.freeze

    class << self
      def notify(text, parse_mode: 'HTML')
        return unless enabled?

        ensure_worker!
        @queue << { text: text, parse_mode: parse_mode }
      end

      def enabled?
        !bot_token.empty? && !chat_id.empty?
      end

      def flush(timeout_sec: 5)
        return unless @queue

        deadline = Time.now + timeout_sec
        sleep 0.05 while !@queue.empty? && Time.now < deadline
      end

      private

      def bot_token = ENV.fetch('TELEGRAM_BOT_TOKEN', '').strip
      def chat_id   = ENV.fetch('TELEGRAM_CHAT_ID', '').strip

      def ensure_worker!
        @mutex ||= Mutex.new
        @mutex.synchronize do
          return if @worker&.alive?

          @queue  ||= Queue.new
          @worker = Thread.new do
            loop do
              payload = @queue.pop
              send_request(payload[:text], payload[:parse_mode])
            rescue => e
              Log.warn "[TELEGRAM] Ошибка фонового потока отправки: #{e.message}" if defined?(Log)
            end
          end
        end
      end

      def send_request(text, parse_mode)
        uri  = URI("#{API_BASE}/bot#{bot_token}/sendMessage")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = true
        http.open_timeout = 3
        http.read_timeout = 5

        req = Net::HTTP::Post.new(uri.request_uri, 'Content-Type' => 'application/json')
        req.body = {
          chat_id: chat_id,
          text: text,
          parse_mode: parse_mode,
          disable_web_page_preview: true
        }.to_json

        response = http.request(req)
        unless response.is_a?(Net::HTTPSuccess)
          Log.warn "[TELEGRAM] HTTP #{response.code}: #{response.body}" if defined?(Log)
        end
      rescue => e
        Log.warn "[TELEGRAM] Не удалось доставить сообщение: #{e.message}" if defined?(Log)
      end
    end
  end
end
