RSpec.describe Services::AccountSetup do
  let(:v1)            { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:users_service) { instance_double(v1::Client::UsersService) }
  let(:account_1)     { v1::Account.new(id: 'acc-1', name: 'Main Account', status: :ACCOUNT_STATUS_OPEN) }
  let(:account_2)     { v1::Account.new(id: 'acc-2', name: 'IIS Account', status: :ACCOUNT_STATUS_OPEN) }

  before do
    allow(users_service).to receive(:get_accounts).and_return([account_1, account_2])
  end

  describe '.call' do
    context 'when account_id is provided via argument or ENV' do
      it 'selects the matching account without prompting' do
        expect(Prompt).not_to receive(:select)

        result = described_class.call(users_service, account_id: 'acc-2')
        expect(result.account).to eq(account_2)
      end

      it 'raises an error if account_id is not found' do
        expect {
          described_class.call(users_service, account_id: 'non-existent')
        }.to raise_error(RuntimeError)
      end
    end

    context 'when account_id is nil or empty' do
      it 'prompts the user to select an account interactively' do
        expect(Prompt).to receive(:select).and_return(account_1)

        result = described_class.call(users_service, account_id: nil)
        expect(result.account).to eq(account_1)
      end
    end

    context 'when user has no accounts' do
      before { allow(users_service).to receive(:get_accounts).and_return([]) }

      it 'raises an error' do
        expect {
          described_class.call(users_service, account_id: nil)
        }.to raise_error(RuntimeError)
      end
    end
  end
end
