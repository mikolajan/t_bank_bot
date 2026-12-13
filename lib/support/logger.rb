require 'logger'

module Support
  module Logger
    @line_dirty  = false
    @stdout_lock = Mutex.new

    COLORS = {
      green: "\e[32m",
      red:   "\e[31m",
      reset: "\e[0m"
    }.freeze

    def self.logger
      @logger ||= ::Logger.new($stdout).tap do |log|
        log.formatter = proc do |severity, datetime, _progname, msg|
          @stdout_lock.synchronize do
            prefix = @line_dirty ? "\n" : ''
            @line_dirty = false

            line = "[#{datetime.strftime('%Y-%m-%d %H:%M:%S')}] [#{severity}] #{msg}"
            "#{prefix}#{apply_color(line, Thread.current[:log_color])}\n"
          end
        end
        log.level = ENV.fetch('LOG_LEVEL', 'INFO')
      end
    end

    def self.info_green(msg) = with_color(:green) { logger.info(msg) }
    def self.info_red(msg)   = with_color(:red)   { logger.info(msg) }

    def self.update_line(msg)
      @stdout_lock.synchronize do
        $stdout.print "\r#{msg}\e[K"
        $stdout.flush
        @line_dirty = true
      end
    end

    def self.with_color(color)
      Thread.current[:log_color] = color
      yield
    ensure
      Thread.current[:log_color] = nil
    end

    def self.apply_color(text, color)
      return text if color.nil? || !$stdout.tty?

      "#{COLORS[color]}#{text}#{COLORS[:reset]}"
    end
  end
end
