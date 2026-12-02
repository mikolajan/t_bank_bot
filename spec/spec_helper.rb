require 'zeitwerk'
require 'logger'

# 1. Загружаем сгенерированные Protobuf-классы (как в main.rb)
generated_path = File.expand_path('../generated', __dir__)
$LOAD_PATH.unshift(generated_path)
Dir.glob(File.join(generated_path, '*_pb.rb')).each do |file|
  require File.basename(file, '.rb')
end

# 2. Заглушаем глобальный Log, чтобы не засорять вывод тестов
Log = Logger.new(File::NULL) unless defined?(Log)

# 3. Загружаем расширения Tinkoff (OrdersService, OperationsService и др.)
tinkoff_extensions_path = File.expand_path('../lib/tinkoff', __dir__)
Dir.glob(File.join(tinkoff_extensions_path, '**/*.rb')).each { |f| require f }

# 4. Настраиваем автозагрузчик Zeitwerk для lib/
loader = Zeitwerk::Loader.new
loader.push_dir(File.expand_path('../lib', __dir__))
loader.ignore(tinkoff_extensions_path)
loader.setup

Object.include(Support::I18nContext)

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
end
