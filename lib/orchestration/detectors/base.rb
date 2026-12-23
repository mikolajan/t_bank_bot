module Orchestration
  module Detectors
    class Base
      def self.title
        "Детектор (#{name.split('::').last})"
      end

      def title
        self.class.title
      end

      attr_reader :instrument, :disabled_until

      def initialize(orchestrator:, instrument:, channel: nil)
        @orchestrator   = orchestrator
        @instrument     = instrument
        @channel        = channel
        @subscription   = nil
        @disabled_until = nil
      end

      def enabled?(now = Time.now)
        return true if @disabled_until.nil?

        if now >= @disabled_until
          enable!
          true
        else
          false
        end
      end

      def enable!
        return if @disabled_until.nil?

        @disabled_until = nil
        Log.info "[DETECTOR:#{detector_name}] Включен (#{@instrument.ticker})" if defined?(Log)
      end

      def disable!(reason = nil, until_time: nil)
        new_until = until_time || Float::INFINITY
        return if @disabled_until == new_until

        @disabled_until = new_until
        suffix = reason ? " — #{reason}" : ''
        until_label = new_until.finite? ? " до #{new_until.strftime('%H:%M:%S')}" : ''
        Log.info "[DETECTOR:#{detector_name}] На паузе (#{@instrument.ticker})#{until_label}#{suffix}" if defined?(Log)
      end

      def start
        return self if @subscription

        @orchestrator.register_detector(self) if @orchestrator.respond_to?(:register_detector)

        @subscription = Brokers::Registry.subscribe(
          broker_class: Brokers::MarketDataStreamBroker,
          channel: @channel,
          key: @instrument.uid,
          strategy: self
        )
        self
      end

      def stop
        return unless @subscription

        Brokers::Registry.unsubscribe(
          broker_class: Brokers::MarketDataStreamBroker,
          key: @instrument.uid,
          strategy: self
        )
        @subscription = nil
      end

      def handle_new_price(uid, price, now = Time.now)
        return unless enabled?(now)
        return if uid != @instrument.uid

        signal = evaluate(@instrument, price.to_f, now)
        @orchestrator.on_signal(signal) if signal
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
