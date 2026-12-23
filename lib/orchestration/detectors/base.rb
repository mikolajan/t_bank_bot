module Orchestration
  module Detectors
    class Base
      def self.title
        "Детектор (#{name.split('::').last})"
      end

      def title
        self.class.title
      end

      def initialize(orchestrator:, instruments:, channel: nil)
        @orchestrator  = orchestrator
        @channel       = channel
        @instruments   = Array(instruments).each_with_object({}) { |inst, map| map[inst.uid] = inst }
        @subscriptions = []
      end

      def start
        @instruments.each_key do |uid|
          @subscriptions << Brokers::Registry.subscribe(
            broker_class: Brokers::MarketDataStreamBroker,
            channel: @channel,
            key: uid,
            strategy: self
          )
        end
        self
      end

      def stop
        @subscriptions.each do |sub|
          key = sub.is_a?(Hash) ? sub[:key] : sub
          Brokers::Registry.unsubscribe(
            broker_class: Brokers::MarketDataStreamBroker,
            key: key,
            strategy: self
          )
        end
        @subscriptions.clear
      end

      def handle_new_price(uid, price, now = Time.now)
        instrument = @instruments[uid]
        return unless instrument

        signal = evaluate(instrument, price.to_f, now)
        @orchestrator.on_signal(signal) if signal
      rescue => e
        Log.error "[DETECTOR:#{detector_name}] Ошибка обработки цены для #{uid}: #{e.message}" if defined?(Log)
      rescue => e
        Log.error "[DETECTOR:#{detector_name}] Ошибка обработки цены для #{uid}: #{e.message}\n#{e.backtrace.first(3).join("\n")}" if defined?(Log)
      end
      alias on_new_price handle_new_price
      alias call handle_new_price

      def detector_name
        self.class.name.split('::').last.downcase
      end

      protected

      def evaluate(_instrument, _price, _now)
        raise NotImplementedError, "#{self.class.name} должен реализовать метод #evaluate"
      end
    end
  end
end
