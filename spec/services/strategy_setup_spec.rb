RSpec.describe Services::StrategySetup do
  let(:strategy_class) { Strategies::ReverseMartingaleStrategy }

  before do
    allow(Strategies::Base).to receive(:strategies).and_return([strategy_class])
  end

  describe '.call' do
    it 'prompts user to select a strategy from registered strategies and returns it' do
      expect(Prompt).to receive(:select).and_return(strategy_class)

      result = described_class.call
      expect(result.strategy).to eq(strategy_class)
    end
  end
end
