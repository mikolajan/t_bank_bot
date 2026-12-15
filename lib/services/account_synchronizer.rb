module Services
  class AccountSynchronizer
    LOOKBACK_DAYS = [1, 7, 14].freeze

    STATUS_FILL      = :EXECUTION_REPORT_STATUS_FILL
    STATUS_CANCELLED = :EXECUTION_REPORT_STATUS_CANCELLED
    STATUS_REJECTED  = :EXECUTION_REPORT_STATUS_REJECTED

    def self.call(operations_service:, account_id:, instrument:, storage: nil, orders_service: nil)
      new(
        operations_service: operations_service,
        account_id: account_id,
        instrument: instrument,
        storage: storage,
        orders_service: orders_service
      ).call
    end

    def initialize(operations_service:, account_id:, instrument:, storage: nil, orders_service: nil)
      @operations_service = operations_service
      @account_id         = account_id
      @instrument_uid     = instrument.uid
      @lot_size           = [instrument.lot.to_i, 1].max
      @storage            = storage
      @orders_service     = orders_service
    end

    def call
      return sync_from_storage if @storage

      lots  = fetch_current_lots
      price = lots.zero? ? nil : fetch_last_execution_price

      [lots, price]
    end

    private

    def sync_from_storage
      saved = @storage.load
      return [0, nil, 0] unless saved

      lots             = saved[:lots].to_i
      price            = saved[:entry_price]&.to_f
      completed_cycles = saved[:completed_cycles].to_i

      if @orders_service
        if saved[:pending_order_id]
          lots, price, completed_cycles = resolve_by_order_id(
            saved: saved, lots: lots, price: price, completed_cycles: completed_cycles
          )
        elsif saved[:pending_client_order_id] && saved[:pending_side]
          lots, price, completed_cycles = resolve_by_client_order_id(
            saved: saved, lots: lots, price: price, completed_cycles: completed_cycles
          )
        end
      end

      [lots, price, completed_cycles]
    end

    def resolve_by_order_id(saved:, lots:, price:, completed_cycles:)
      order_state = @orders_service.get_order_state(
        account_id: @account_id,
        order_id: saved[:pending_order_id]
      )
      apply_order_report(order_state, saved: saved, lots: lots, price: price, completed_cycles: completed_cycles)
    end

    def resolve_by_client_order_id(saved:, lots:, price:, completed_cycles:)
      method_name = saved[:pending_side].to_sym == :buy ? :buy_market : :sell_market
      response = @orders_service.public_send(
        method_name,
        account_id: @account_id,
        instrument_id: @instrument_uid,
        quantity: saved[:pending_quantity].to_i,
        order_id: saved[:pending_client_order_id]
      )
      apply_order_report(response, saved: saved, lots: lots, price: price, completed_cycles: completed_cycles)
    rescue => e
      Log.warn "[SYNC] Идемпотентный повтор #{saved[:pending_client_order_id]} не подтвержден: #{e.message}"
      [lots, price, completed_cycles, nil]
    end

    def apply_order_report(report, saved:, lots:, price:, completed_cycles:)
      case report.execution_report_status
      when STATUS_FILL
        new_lots   = saved[:target_lots].to_i
        new_cycles = saved[:cycle_finished] ? completed_cycles + 1 : completed_cycles
        fill_price = extract_order_fill_price(report) || price
        order_id   = report.respond_to?(:order_id) && !report.order_id.to_s.empty? ? report.order_id : saved[:pending_order_id]

        if order_id && saved[:pending_side]
          @storage.save(
            saved.merge(
              status: :ready,
              lots: new_lots,
              entry_price: new_lots.zero? ? nil : fill_price,
              completed_cycles: new_cycles,
              pending_client_order_id: nil,
              pending_order_id: nil,
              pending_side: nil,
              pending_reason: nil,
              pending_quantity: 0,
              target_lots: 0,
              cycle_finished: false,
              pending_force_stop: false,
              last_order_id: order_id,
              last_side: saved[:pending_side],
              last_qty: saved[:pending_quantity].to_i,
              last_price: fill_price&.round(4),
              last_reason: saved[:pending_reason],
              updated_at: Time.now.iso8601
            )
          )
        end

        [new_lots, new_lots.zero? ? nil : fill_price, new_cycles]
      when STATUS_CANCELLED, STATUS_REJECTED
        [lots, price, completed_cycles]
      else
        Log.warn "[SYNC] Заявка в промежуточном статусе: #{report.execution_report_status}"
        [lots, price, completed_cycles]
      end
    end

    def extract_order_fill_price(report)
      money = report.average_position_price || report.executed_order_price
      return nil unless money

      val = proto_money_to_float(money) / @lot_size
      val.positive? ? val : nil
    end

    def fetch_current_lots
      securities = @operations_service.get_positions(account_id: @account_id)
      active_security = securities.find { |s| s.instrument_uid == @instrument_uid }

      return 0 unless active_security

      active_security.balance.to_i / @lot_size
    end

    def fetch_last_execution_price
      now = Time.now

      LOOKBACK_DAYS.each do |days|
        from_time = now - (days * 24 * 60 * 60)
        items = @operations_service.get_operations_by_cursor(
          account_id: @account_id,
          instrument_id: @instrument_uid,
          from_time: from_time,
          to_time: now,
          limit: 5
        )

        last_trade = items.max_by { |item| item.date.seconds }
        return proto_money_to_float(last_trade.price) if last_trade
      end

      raise "Позиция открыта, но сделка в истории за последние #{LOOKBACK_DAYS.last} дней не найдена!"
    end

    def proto_money_to_float(money_value)
      money_value.units.to_f + (money_value.nano.to_f / 1_000_000_000)
    end
  end
end
