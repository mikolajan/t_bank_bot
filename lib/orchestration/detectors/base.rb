module Orchestration
  module Detectors
    class Base
      def initialize(orchestrator:, instrument_uids:)
        @orchestrator    = orchestrator
        @instrument_uids = Array(instrument_uids)
        @subscriptions   = []
      end

      def start
        @instrument_uids.each do |uid|
          @subscriptions << Brokers::Registry.subscribe(
            Brokers::MarketDataStreamBroker,
            uid,
            self,
            :handle_new_price
          )
        end
        self
      end

      def stop
        @subscriptions.each do |sub|
          Brokers::Registry.unsubscribe(
            Brokers::MarketDataStreamBroker,
            sub[:key],
            self
          )
        end
        @subscriptions.clear
      end

      def handle_new_price(uid, price, now = Time.now)
        return unless @instrument_uids.include?(uid)

        signal = evaluate(uid, price.to_f, now)
        @orchestrator.on_signal(signal) if signal
      rescue => e
        Log.error "[DETECTOR:#{detector_name}] Ошибка обработки цены для #{uid}: #{e.message}" if defined?(Log)
      end

      def detector_name
        self.class.name.split('::').last.downcase
      end

      protected

      # Переопределяется в конкретных детекторах; должен вернуть Hash сигнала или nil
      def evaluate(_uid, _price, _now)
        raise NotImplementedError, "#{self.class.name} должен реализовать метод #evaluate"
      end
    end
  end
end
