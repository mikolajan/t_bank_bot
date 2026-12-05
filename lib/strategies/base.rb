module Strategies
  class Base
    TinkoffClient = Tinkoff::Public::Invest::Api::Contract::V1::Client

    class << self
      def call(channel, **options) = new(channel, **options).tap(&:call)

      def inherited(subclass)
        super
        strategies << subclass
      end

      def strategies = @strategies ||= []

      def title
        key = name.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
                  .gsub(/([a-z\d])([A-Z])/, '\1_\2')
                  .downcase
                  .gsub('::', '.')
        I18n.t("#{key}.title")
      end
    end

    def title = self.class.title

    def initialize(channel, **options)
      @channel       = channel
      @options       = options
      @subscriptions = []
    end

    def call
      init_services
      start
    end

    def stop
      subs = @subscriptions.dup
      @subscriptions.clear

      Thread.new do
        subs.each do |broker_class, key|
          Brokers::Registry.unsubscribe(broker_class: broker_class, key: key, strategy: self)
        end
      end.join
    end

    protected

    def users_service       = @users_service       ||= TinkoffClient::UsersService.new(@channel)
    def instruments_service = @instruments_service ||= TinkoffClient::InstrumentsService.new(@channel)
    def orders_service      = @orders_service      ||= TinkoffClient::OrdersService.new(@channel)
    def operations_service  = @operations_service  ||= TinkoffClient::OperationsService.new(@channel)

    def init_services; end

    def start
      raise NotImplementedError, "#{self.class} must implement #start"
    end

    def subscribe_to(broker_class, key)
      @subscriptions << [broker_class, key]
      Brokers::Registry.subscribe(
        broker_class: broker_class,
        channel: @channel,
        key: key,
        strategy: self
      )
    end
  end
end
