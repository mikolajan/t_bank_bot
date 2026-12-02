RSpec.describe Tinkoff::Public::Invest::Api::Contract::V1::Client::InstrumentsService do
  let(:v1)      { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:channel) { double('GrpcChannel', endpoint: 'localhost:443', credentials: :this_channel_is_insecure, metadata: { 'authorization' => 'Bearer token' }) }
  let(:stub)    { instance_double(v1::InstrumentsService::Stub) }

  subject(:service) { described_class.new(channel) }

  before do
    allow(v1::InstrumentsService::Stub).to receive(:new).and_return(stub)
  end

  describe '#get_instrument_by' do
    it 'sends InstrumentRequest with id_type and id and returns InstrumentResponse' do
      id_type    = v1::InstrumentIdType::INSTRUMENT_ID_TYPE_UID
      instrument = v1::Instrument.new(uid: 'uid-sber', ticker: 'SBER')
      response   = v1::InstrumentResponse.new(instrument: instrument)

      expect(stub).to receive(:get_instrument_by) do |request, metadata:|
        expect(request).to be_a(v1::InstrumentRequest)
        expect(request.id_type).to eq(:INSTRUMENT_ID_TYPE_UID)
        expect(request.id).to eq('uid-sber')
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.get_instrument_by(id_type: id_type, id: 'uid-sber')
      expect(result.instrument.ticker).to eq('SBER')
    end
  end

  describe '#find_instrument' do
    it 'sends FindInstrumentRequest with query and instrument_kind and returns FindInstrumentResponse' do
      kind     = v1::InstrumentType::INSTRUMENT_TYPE_SHARE
      short    = v1::InstrumentShort.new(uid: 'uid-sber', ticker: 'SBER', class_code: 'TQBR')
      response = v1::FindInstrumentResponse.new(instruments: [short])

      expect(stub).to receive(:find_instrument) do |request, metadata:|
        expect(request).to be_a(v1::FindInstrumentRequest)
        expect(request.query).to eq('SBER')
        expect(request.instrument_kind).to eq(:INSTRUMENT_TYPE_SHARE)
        expect(metadata).to eq(channel.metadata)
        response
      end

      result = service.find_instrument(query: 'SBER', instrument_kind: kind)
      expect(result.instruments).to contain_exactly(short)
    end
  end
end
