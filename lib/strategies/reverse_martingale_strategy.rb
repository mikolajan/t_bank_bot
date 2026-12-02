module Strategies
  class ReverseMartingaleStrategy < Base
    OrdersClient = Tinkoff::Public::Invest::Api::Contract::V1::Client

    def initialize(channel)
      super
      @lock = Mutex.new
    end

    def handle_new_price(uid, price)
      return if uid != @instrument.uid

      need_resync = false

      @lock.synchronize do
        if @engine.timed_out?
          Log.warn '[TIMEOUT] Превышено время ожидания сделки из стрима. Запускаем ресинхронизацию...'
          need_resync = true
        else
          order = @engine.on_price(price)
          return unless order

          order_id = @order_processor.execute(order)
          @engine.register_pending_order(order_id)
        end
      end

      sync_account_state! if need_resync
    rescue OrdersClient::OrdersService::OrderRejectedError => e
      handle_rejection(e)
    rescue => e
      Log.error "Ошибка обработки цены в #{self.class.title}: #{e.message}"
      Log.error e.backtrace.first(5).join("\n")
    end

    def handle_order_trades(order_trades)
      @lock.synchronize do
        @engine.on_trade(order_trades)
      end
    rescue => e
      Log.error "Ошибка обработки сделки из стрима: #{e.message}"
      Log.error e.backtrace.first(5).join("\n")
    end

    private

    def init_grpc_services
      @users_service       = OrdersClient::UsersService.new(@channel)
      @instruments_service = OrdersClient::InstrumentsService.new(@channel)
      @orders_service      = OrdersClient::OrdersService.new(@channel)
      @operations_service  = OrdersClient::OperationsService.new(@channel)
    end

    def init_services
      @account    = Services::AccountSetup.call(@users_service).account
      @instrument = Services::InstrumentSetup.call(@instruments_service).instrument

      @engine          = ReverseMartingale::Engine.new(lot_size: @instrument.lot)
      @order_processor = ReverseMartingale::OrderProcessor.new(
        orders_service: @orders_service,
        account_id: @account.id,
        instrument: @instrument
      )
      @synchronizer = ReverseMartingale::AccountSynchronizer.new(
        operations_service: @operations_service,
        account_id: @account.id,
        instrument: @instrument
      )
    end

    def start
      Log.info "Запуск стратегии #{self.class.title} по инструменту #{@instrument.ticker} [UID: #{@instrument.uid}]"

      sync_account_state!

      # Сначала подписываемся на стрим сделок, затем на котировки
      subscribe_to(Brokers::OrdersStreamBroker, @account.id)
      subscribe_to(Brokers::MarketDataStreamBroker, @instrument.uid)
    end

    def sync_account_state!
      signed_lots, last_price = @synchronizer.fetch_current_state
      @lock.synchronize do
        @engine.sync_state(signed_lots: signed_lots, price: last_price)
      end
    end

    def handle_rejection(error)
      need_resync = false

      @lock.synchronize do
        Log.warn "[REJECT] #{error.message}"

        if error.market_closed?
          @engine.on_order_rejected(cooldown_sec: 60)
          Log.info '[COOLDOWN] Торги недоступны. Пауза 60 секунд.'
        elsif error.asset_mismatch?
          @engine.on_order_rejected(cooldown_sec: 30)
          need_resync = true
        else
          @engine.on_order_rejected(cooldown_sec: 15)
        end
      end

      sync_account_state! if need_resync
    end
  end
end
