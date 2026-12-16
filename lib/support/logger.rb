require 'logger'
require 'fileutils'

module Support
  module Logger
    @line_dirty  = false
    @stdout_lock = Mutex.new
    @file_lock   = Mutex.new

    RETENTION_DAYS = Integer(ENV.fetch('LOG_RETENTION_DAYS', 14))

    COLORS = {
      green: "\e[32m",
      red:   "\e[31m",
      reset: "\e[0m"
    }.freeze

    def self.logger
      @logger ||= ::Logger.new($stdout).tap do |log|
        log.formatter = proc do |severity, datetime, _progname, msg|
          plain_line = "[#{datetime.strftime('%Y-%m-%d %H:%M:%S')}] [#{severity}] #{msg}"
          write_to_daily_file(datetime, plain_line)

          @stdout_lock.synchronize do
            prefix = @line_dirty ? "\n" : ''
            @line_dirty = false

            "#{prefix}#{apply_color(plain_line, Thread.current[:log_color])}\n"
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

    def self.write_to_daily_file(datetime, plain_line)
      return if ENV['APP_ENV'] == 'test' || defined?(RSpec)

      @file_lock.synchronize do
        date_str = datetime.strftime('%Y-%m-%d')
        if @current_log_date != date_str || @log_file.nil? || @log_file.closed?
          @log_file&.close
          log_dir = File.expand_path('../../log', __dir__)
          FileUtils.mkdir_p(log_dir)

          file_path = File.join(log_dir, "bot_#{date_str}.log")
          @log_file = File.open(file_path, 'a')
          @log_file.sync = true
          @current_log_date = date_str

          archive_old_logs(log_dir)
        end

        @log_file.puts(plain_line)
      end
    rescue => e
      $stderr.puts "[LOGGER ERROR] Не удалось записать в лог-файл: #{e.message}"
    end

    def self.archive_old_logs(log_dir)
      cutoff      = Time.now - (RETENTION_DAYS * 86_400)
      archive_dir = File.join(log_dir, 'archive')

      Dir.glob(File.join(log_dir, 'bot_*.log')).each do |path|
        next unless File.mtime(path) < cutoff

        FileUtils.mkdir_p(archive_dir)
        FileUtils.mv(path, File.join(archive_dir, File.basename(path)))
      end
    rescue StandardError
      nil
    end
  end
end
