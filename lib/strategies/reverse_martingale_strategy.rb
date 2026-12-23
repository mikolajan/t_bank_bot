require 'securerandom'

module Strategies
  class ReverseMartingaleStrategy < Base
    DEFAULT_BASE_LOTS         = Integer(ENV.fetch('RM_BASE_LOTS', 1))
    DEFAULT_TAKE_PROFIT_PCT   = 0.95..1.25
    DEFAULT_REVERSE_STEP_PCT  = 0.42..0.55
    DEFAULT_MAX_REVERSALS     = Integer(ENV.fetch('RM_MAX_REVERSALS', 2))
    DEFAULT_MAX_CYCLES        = Integer(ENV.fetch('RM_MAX_CYCLES', 1))
    DEFAULT_INITIAL_DIRECTION = ENV.fetch('RM_INITIAL_DIRECTION', 'long').strip.downcase.to_sym

    attr_reader :state

    def initialize(channel, **options)
      super
      @lock          = Mutex.new
      @finished_once = false
    end

    def handle_new_price(uid, price)
      return if uid != @instrument.uid

      need_resync  = false
      should_stop  = false
      session_mode = @schedule.mode

      @lock.synchronize do
        if @state.timed_out?
          Log.warn "[#{@strategy_id}] [TIMEOUT] Превышено время ожидания сделки из стрима. Запускаем ресинхронизацию..."
          need_resync = true
        else
          order = @price_engine.call(price, session_mode: session_mode)
          if order
            client_order_id = SecureRandom.uuid
            @state.register_client_order(client_order_id)

            order_id = @order_processor.execute(order, order_id: client_order_id)
            @state.register_pending_order(order_id)
          else
            should_stop = @state.stopped?
          end
        end
      end

      if should_stop
        finish_strategy!('Торговая сессия завершена')
      elsif need_resync
        sync_account_state!
      end
    rescue Services::OrderProcessor::OrderRejectedError => e
      handle_rejection(e)
    rescue => e
      Log.error "[#{@strategy_id}] Ошибка обработки цены в #{title}: #{e.message}"
      Log.error e.backtrace.first(5).join("\n")
    end

    def handle_order_trades(order_trades)
      should_stop = false

      @lock.synchronize do
        @trade_engine.call(order_trades)
        should_stop = @state.stopped?
      end

      if should_stop
        finish_strategy!("Стратегия #{title} завершила торговый цикл")
      end
    rescue => e
      Log.error "[#{@strategy_id}] Ошибка обработки сделки из стрима: #{e.message}"
      Log.error e.backtrace.first(5).join("\n")
    end

    def stopped?
      @state ? @state.stopped? : true
    end

    private

    def init_services
      @account = Services::AccountSetup.call(
        users_service,
        account_id: @options.fetch(:account_id, ENV['RM_INVEST_ACCOUNT_ID'])
      ).account

      @instrument = @options[:instrument] || Services::InstrumentSetup.call(
        instruments_service,
        instrument_uid: @options.fetch(:instrument_uid, ENV['RM_INVEST_INSTRUMENT_UID'])
      ).instrument

      @schedule = ReverseMartingale::Schedule.new

      base_lots         = @options.fetch(:base_lots, DEFAULT_BASE_LOTS).to_i
      max_reversals     = @options.fetch(:max_reversals, DEFAULT_MAX_REVERSALS).to_i
      max_cycles        = @options.fetch(:max_cycles, DEFAULT_MAX_CYCLES).to_i
      initial_direction = @options.fetch(:initial_direction, DEFAULT_INITIAL_DIRECTION).to_sym

      raw_step         = @options.fetch(:reverse_step_pct, DEFAULT_REVERSE_STEP_PCT)
      raw_tp           = @options.fetch(:take_profit_pct, DEFAULT_TAKE_PROFIT_PCT)
      reverse_step_pct = sample_pct(raw_step)
      take_profit_pct  = sample_tp(raw_tp, (reverse_step_pct * 2.2).round(2))

      @strategy_id = @options.fetch(:strategy_id) do
        build_strategy_id(reverse_step_pct, take_profit_pct)
      end

      @storage = Services::StateStorage.new(
        account_id: @account.id,
        ticker: @instrument.ticker,
        strategy_id: @strategy_id
      )

      @state = ReverseMartingale::State.new(
        storage: @storage,
        strategy_id: @strategy_id,
        lot_size: @instrument.lot,
        account_id: @account.id,
        options: {
          instrument_uid: @instrument.uid,
          base_lots: base_lots,
          take_profit_pct: take_profit_pct,
          reverse_step_pct: reverse_step_pct,
          max_reversals: max_reversals,
          max_cycles: max_cycles,
          initial_direction: initial_direction
        }
      )

      @price_engine = ReverseMartingale::PriceEngine.new(
        state:             @state,
        base_lots:         base_lots,
        take_profit_pct:   take_profit_pct,
        reverse_step_pct:  reverse_step_pct,
        max_reversals:     max_reversals,
        max_cycles:        max_cycles,
        initial_direction: initial_direction
      )

      @trade_engine = ReverseMartingale::TradeEngine.new(
        state:      @state,
        lot_size:   @instrument.lot,
        max_cycles: max_cycles
      )

      @order_processor = Services::OrderProcessor.new(
        orders_service: orders_service,
        account_id: @account.id,
        instrument: @instrument,
        strategy_id: @strategy_id
      )
    end

    def build_strategy_id(step_pct, tp_pct)
      timestamp = (@options[:started_at] || Time.now).strftime('%d%m%Y%H%M%S')
      source    = @options[:detector].to_s.strip
      source    = 'rm' if source.empty?
      step_str  = step_pct.to_s.tr('.', '')
      tp_str    = tp_pct.to_s.tr('.', '')

      "#{timestamp}_#{source}_#{@instrument.ticker}_#{step_str}_#{tp_str}"
    end

    def sample_pct(value)
      value.is_a?(::Range) ? rand(value).round(2) : value.to_f
    end

    def sample_tp(value, min_tp)
      if value.is_a?(::Range)
        low  = [value.begin.to_f, min_tp].max
        high = [value.end.to_f, low].max
        rand(low..high).round(2)
      else
        value.to_f
      end
    end

    def finish_strategy!(reason = 'Торговый цикл завершен')
      already_finished = @lock.synchronize do
        next true if @finished_once

        @finished_once = true
        false
      end
      return if already_finished

      Services::StateArchiver.call(@storage.file_path, orders_service: orders_service)
      log_balance(stage: :final)
      Log.info "[#{@strategy_id}] #{reason}. Стратегия #{title} остановлена."
      stop
    end

    def start
      Log.info "[#{@strategy_id}] Запуск стратегии #{title} по инструменту #{@instrument.ticker} [UID: #{@instrument.uid}]"
      Log.info "[#{@strategy_id}] [PARAMS] #{@price_engine.summary}"

      Support::TelegramNotifier.notify(
        "🚀 <b>Старт стратегии</b> <code>#{@strategy_id}</code>\n" \
        "Инструмент: <b>#{@instrument.ticker}</b>\n" \
        "Параметры: #{@price_engine.summary}"
      )

      log_balance(stage: :initial)
      sync_account_state!

      subscribe_to(Brokers::OrdersStreamBroker, @account.id)
      subscribe_to(Brokers::MarketDataStreamBroker, @instrument.uid)
    end

    def sync_account_state!
      signed_lots, last_price, completed_cycles = Services::AccountSynchronizer.call(
        operations_service: operations_service,
        account_id: @account.id,
        instrument: @instrument,
        storage: @storage,
        orders_service: orders_service
      )

      @lock.synchronize do
        @state.sync!(signed_lots: signed_lots, price: last_price, completed_cycles: completed_cycles)
      end
    end

    def handle_rejection(error)
      need_resync = false

      @lock.synchronize do
        Log.warn "[#{@strategy_id}] [REJECT] #{error.message}"

        if error.market_closed?
          @state.enter_cooldown!(cooldown_sec: 60)
          Log.info "[#{@strategy_id}] [COOLDOWN] Торги недоступны или нет ликвидности. Пауза 60 секунд."
        elsif error.rate_limited?
          @state.enter_cooldown!(cooldown_sec: 60)
          Log.info "[#{@strategy_id}] [COOLDOWN] Превышен лимит запросов API. Пауза 60 секунд."
        elsif error.price_limit?
          @state.enter_cooldown!(cooldown_sec: 45)
          Log.info "[#{@strategy_id}] [COOLDOWN] Цена на планке / ограничение волатильности. Пауза 45 секунд."
        elsif error.network_error?
          @state.enter_cooldown!(cooldown_sec: 10)
          need_resync = true
          Log.info "[#{@strategy_id}] [COOLDOWN] Сетевой сбой или таймаут gRPC. Пауза 10 секунд и сверка позиции."
        elsif error.asset_mismatch?
          @state.enter_cooldown!(cooldown_sec: 30)
          need_resync = true
          Support::TelegramNotifier.notify(
            "🚨 <b>Ошибка баланса/активов</b> <code>#{@strategy_id}</code>\n#{error.message}"
          )
          Log.info "[#{@strategy_id}] [COOLDOWN] Недостаточно средств/активов. Пауза 30 секунд и сверка позиции."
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
        Log.info format('[%s] [BALANCE] Стартовый баланс портфеля: %.2f RUB', @strategy_id, balance)
      else
        diff = balance - @initial_balance.to_f
        Log.info format('[%s] [BALANCE] Итоговый баланс портфеля: %.2f RUB (результат: %+.2f RUB)', @strategy_id, balance, diff)
      end
    rescue => e
      Log.warn "[#{@strategy_id}] [BALANCE] Не удалось получить баланс (#{stage}): #{e.message}"
    end
  end
end
