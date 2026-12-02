RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::UsersService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::UsersService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::UsersService::Stub).to receive(:new).and_return(stub)
  end

  describe '#get_accounts' do
    it 'sends GetAccountsRequest and returns accounts list' do
      account  = v1::Account.new(id: 'acc-123', name: 'Sandbox Account', status: :ACCOUNT_STATUS_OPEN)
      response = v1::GetAccountsResponse.new(accounts: [account])

      expect(stub).to receive(:get_accounts) do |request, metadata:|
        expect(request).to be_a(v1::GetAccountsRequest)
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_accounts
      expect(result).to contain_exactly(account)
    end
  end
end
