require 'time'

RSpec.describe Services::SessionSchedule do
  describe '.mode' do
    it 'returns :closed on weekends' do
      saturday = Time.iso8601('2026-12-05T12:00:00+03:00')
      sunday   = Time.iso8601('2026-12-06T12:00:00+03:00')

      expect(described_class.mode(saturday)).to eq(:closed)
      expect(described_class.mode(sunday)).to eq(:closed)
    end

    it 'returns correct modes across a weekday in MSK' do
      expect(described_class.mode(Time.iso8601('2026-12-09T10:04:00+03:00'))).to eq(:closed)
      expect(described_class.mode(Time.iso8601('2026-12-09T10:05:00+03:00'))).to eq(:open_new)
      expect(described_class.mode(Time.iso8601('2026-12-09T16:59:00+03:00'))).to eq(:open_new)
      expect(described_class.mode(Time.iso8601('2026-12-09T17:00:00+03:00'))).to eq(:finish_only)
      expect(described_class.mode(Time.iso8601('2026-12-09T18:00:00+03:00'))).to eq(:soft_exit)
      expect(described_class.mode(Time.iso8601('2026-12-09T18:35:00+03:00'))).to eq(:closed)
    end
  end
end
