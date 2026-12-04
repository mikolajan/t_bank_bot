RSpec.describe Services::InstrumentSetup do
  let(:v1)                  { Tinkoff::Public::Invest::Api::Contract::V1 }
  let(:instruments_service) { instance_double(v1::Client::InstrumentsService) }
  let(:sber_instrument)     { v1::Instrument.new(uid: 'uid-sber', ticker: 'SBER', name: 'Sberbank') }

  describe '.call' do
    context 'when instrument_uid is provided' do
      it 'fetches the instrument by UID without prompting' do
        response = v1::InstrumentResponse.new(instrument: sber_instrument)

        expect(instruments_service).to receive(:get_instrument_by)
          .with(id_type: v1::InstrumentIdType::INSTRUMENT_ID_TYPE_UID, id: 'uid-sber')
          .and_return(response)
        expect(Prompt).not_to receive(:ask)

        result = described_class.call(instruments_service, instrument_uid: 'uid-sber')
        expect(result.instrument).to eq(sber_instrument)
      end

      it 'raises an error when instrument is not found by UID' do
        allow(instruments_service).to receive(:get_instrument_by).and_return(nil)

        expect {
          described_class.call(instruments_service, instrument_uid: 'unknown-uid')
        }.to raise_error(RuntimeError)
      end
    end

    context 'when instrument_uid is missing (interactive search)' do
      it 'searches by query, filters only TQBR instruments, and prompts user to select' do
        otc_share  = v1::InstrumentShort.new(uid: 'uid-otc', ticker: 'SBER', name: 'Sber OTC', class_code: 'SPBXM')
        tqbr_share = v1::InstrumentShort.new(uid: 'uid-sber', ticker: 'SBER', name: 'Sberbank', class_code: 'TQBR')
        search_res = v1::FindInstrumentResponse.new(instruments: [otc_share, tqbr_share])

        expect(Prompt).to receive(:ask).and_return('SBER')
        expect(instruments_service).to receive(:find_instrument)
          .with(query: 'SBER', instrument_kind: v1::InstrumentType::INSTRUMENT_TYPE_SHARE)
          .and_return(search_res)
        expect(Prompt).to receive(:select) do |_label, choices|
          expect(choices.map { |c| c[:value] }).to contain_exactly(tqbr_share)
          tqbr_share
        end

        result = described_class.call(instruments_service, instrument_uid: nil)
        expect(result.instrument).to eq(tqbr_share)
      end

      it 'returns nil instrument when user enters exit' do
        expect(Prompt).to receive(:ask).and_return('exit')

        result = described_class.call(instruments_service, instrument_uid: '')
        expect(result.instrument).to be_nil
      end
    end
  end
end
