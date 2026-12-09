module Strategies
  class ReverseMartingaleStrategy < Base
    DEFAULT_BASE_LOTS         = Integer(ENV.fetch('RM_BASE_LOTS', 1))
    DEFAULT_TAKE_PROFIT_PCT   = Float(ENV.fetch('RM_TAKE_PROFIT_PCT', 0.45))
    DEFAULT_REVERSE_STEP_PCT  = Float(ENV.fetch('RM_REVERSE_STEP_PCT', 0.20))
    DEFAULT_MAX_LOTS          = Integer(ENV.fetch('RM_MAX_LOTS', 16))
    DEFAULT_MAX_CYCLES        = Integer(ENV.fetch('RM_MAX_CYCLES', 0))
    DEFAULT_INITIAL_DIRECTION = ENV.fetch('RM_INITIAL_DIRECTION', 'long').strip.downcase.to_sym

    def initialize(channel, **options)
      super
      @lock = Mutex.new
    end

    def handle_new_price(uid, price)
      return if uid != @instrument.uid

      need_resync  = false
      session_mode = Services::SessionSchedule.mode

      @lock.synchronize do
        if @state.timed_out?
          Log.warn '[TIMEOUT] Превышено время ожидания сделки из стрима. Запускаем ресинхронизацию...'
          need_resync = true
        else
          order = @price_engine.call(price, session_mode: session_mode)
          return unless order

          order_id = @order_processor.execute(order)
          @state.register_pending_order(order_id)
        end
      end

      sync_account_state! if need_resync
    rescue Services::OrderProcessor::OrderRejectedError => e
      handle_rejection(e)
    rescue => e
      Log.error "Ошибка обработки цены в #{title}: #{e.message}"
      Log.error e.backtrace.first(5).join("\n")
    end

    def handle_order_trades(order_trades)
      should_stop = false

      @lock.synchronize do
        @trade_engine.call(order_trades)
        should_stop = @state.stopped?
      end

      if should_stop
        log_balance(stage: :final)
        Log.info "Стратегия #{title} завершила торговый цикл и останавливается."
        stop
      end
    rescue => e
      Log.error "Ошибка обработки сделки из стрима: #{e.message}"
      Log.error e.backtrace.first(5).join("\n")
    end

    private

    def init_services
      @account = Services::AccountSetup.call(
        users_service,
        account_id: @options.fetch(:account_id, ENV['RM_INVEST_ACCOUNT_ID'])
      ).account

      @instrument = Services::InstrumentSetup.call(
        instruments_service,
        instrument_uid: @options.fetch(:instrument_uid, ENV['RM_INVEST_INSTRUMENT_UID'])
      ).instrument

      max_cycles = @options.fetch(:max_cycles, DEFAULT_MAX_CYCLES)

      @state = ReverseMartingale::State.new

      @price_engine = ReverseMartingale::PriceEngine.new(
        state:             @state,
        base_lots:         @options.fetch(:base_lots, DEFAULT_BASE_LOTS),
        take_profit_pct:   @options.fetch(:take_profit_pct, DEFAULT_TAKE_PROFIT_PCT),
        reverse_step_pct:  @options.fetch(:reverse_step_pct, DEFAULT_REVERSE_STEP_PCT),
        max_lots:          @options.fetch(:max_lots, DEFAULT_MAX_LOTS),
        max_cycles:        max_cycles,
        initial_direction: @options.fetch(:initial_direction, DEFAULT_INITIAL_DIRECTION)
      )

      @trade_engine = ReverseMartingale::TradeEngine.new(
        state:      @state,
        lot_size:   @instrument.lot,
        max_cycles: max_cycles
      )

      @order_processor = Services::OrderProcessor.new(
        orders_service: orders_service,
        account_id: @account.id,
        instrument: @instrument
      )
    end

    def start
      Log.info "Запуск стратегии #{title} по инструменту #{@instrument.ticker} [UID: #{@instrument.uid}]"
      Log.info "[PARAMS] #{@price_engine.summary}"

      log_balance(stage: :initial)
      sync_account_state!

      subscribe_to(Brokers::OrdersStreamBroker, @account.id)
      subscribe_to(Brokers::MarketDataStreamBroker, @instrument.uid)
    end

    def sync_account_state!
      signed_lots, last_price = Services::AccountSynchronizer.call(
        operations_service: operations_service,
        account_id: @account.id,
        instrument: @instrument
      )

      @lock.synchronize do
        @state.sync!(signed_lots: signed_lots, price: last_price)
      end
    end

    def handle_rejection(error)
      need_resync = false

      @lock.synchronize do
        Log.warn "[REJECT] #{error.message}"

        if error.market_closed?
          @state.enter_cooldown!(cooldown_sec: 60)
          Log.info '[COOLDOWN] Торги недоступны или нет ликвидности. Пауза 60 секунд.'
        elsif error.rate_limited?
          @state.enter_cooldown!(cooldown_sec: 60)
          Log.info '[COOLDOWN] Превышен лимит запросов API. Пауза 60 секунд.'
        elsif error.price_limit?
          @state.enter_cooldown!(cooldown_sec: 45)
          Log.info '[COOLDOWN] Цена на планке / ограничение волатильности. Пауза 45 секунд.'
        elsif error.network_error?
          @state.enter_cooldown!(cooldown_sec: 10)
          need_resync = true
          Log.info '[COOLDOWN] Сетевой сбой или таймаут gRPC. Пауза 10 секунд и сверка позиции.'
        elsif error.asset_mismatch?
          @state.enter_cooldown!(cooldown_sec: 30)
          need_resync = true
          Log.info '[COOLDOWN] Недостаточно средств/активов. Пауза 30 секунд и сверка позиции.'
        else
          @state.enter_cooldown!(cooldown_sec: 15)
        end
      end

      sync_account_state! if need_resync
    end

    def log_balance(stage:)
      money   = operations_service.get_portfolio(account_id: @account.id).total_amount_portfolio
      balance = money.units.to_f + (money.nano.to_f / 1_000_000_000)

      if stage == :initial
        @initial_balance = balance
        Log.info format('[BALANCE] Стартовый баланс портфеля: %.2f RUB', balance)
      else
        diff = balance - @initial_balance.to_f
        Log.info format('[BALANCE] Итоговый баланс портфеля: %.2f RUB (результат: %+.2f RUB)', balance, diff)
      end
    rescue => e
      Log.warn "[BALANCE] Не удалось получить баланс (#{stage}): #{e.message}"
    end
  end
end
