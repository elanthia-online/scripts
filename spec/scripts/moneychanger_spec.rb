# frozen_string_literal: true

require_relative '../spec_helper'

module MoneyChangerSpec
  SOURCE_PATH = find_lic_source('moneychanger.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(
    SOURCE,
    /^class MoneyChanger\n.*?^end\n/m,
    label: 'class MoneyChanger',
    source_path: SOURCE_PATH
  )
end

RSpec.describe 'moneychanger.lic' do
  before(:all) do
    Object.send(:remove_const, :MoneyChanger) if defined?(MoneyChanger)
    eval(MoneyChangerSpec::MODULE_SRC, TOPLEVEL_BINDING, MoneyChangerSpec::SOURCE_PATH)
  end

  before(:each) do
    $lich_char = ';'
  end

  describe '.parse' do
    it 'expands k, m, and b shorthand with exact decimal arithmetic' do
      expect(MoneyChanger.parse('<c>withdraw 5k silver')).to eq('<c>withdraw 5000 silver')
      expect(MoneyChanger.parse('<c>shop sell 5.34m')).to eq('<c>shop sell 5340000')
      expect(MoneyChanger.parse('<c>shop sell 1.15m')).to eq('<c>shop sell 1150000')
      expect(MoneyChanger.parse('<c>give Tony 3M')).to eq('<c>give Tony 3000000')
      expect(MoneyChanger.parse('<c>give Tony .5m')).to eq('<c>give Tony 500000')
      expect(MoneyChanger.parse('<c>deposit 1,500k')).to eq('<c>deposit 1500000')
      expect(MoneyChanger.parse('<c>deposit 1,500.5k')).to eq('<c>deposit 1500500')
      expect(MoneyChanger.parse('<c>withdraw 2b')).to eq('<c>withdraw 2000000000')
      expect(MoneyChanger.parse('<c>mail send Bertol COD 5m')).to eq('<c>mail send Bertol COD 5000000')
      expect(MoneyChanger.parse('<c>shop sell 5k,10k')).to eq('<c>shop sell 5000,10000')
    end

    it 'expands multiple amounts independently in one command' do
      expect(MoneyChanger.parse('<c>shop sell 5k 10k 1.5m')).to eq('<c>shop sell 5000 10000 1500000')
    end

    it 'does not rewrite words, IDs, or bare dots' do
      expect(MoneyChanger.parse('<c>get 2black')).to eq('<c>get 2black')
      expect(MoneyChanger.parse('<c>get 3kit')).to eq('<c>get 3kit')
      expect(MoneyChanger.parse('<c>look #12345k')).to eq('<c>look #12345k')
      expect(MoneyChanger.parse('<c>look .m')).to eq('<c>look .m')
      expect(MoneyChanger.parse('<c>look 1.2.3m')).to eq('<c>look 1.2.3m')
      expect(MoneyChanger.parse('<c>withdraw 1,5k')).to eq('<c>withdraw 1,5k')
      expect(MoneyChanger.parse('<c>withdraw 12,3456k')).to eq('<c>withdraw 12,3456k')
    end

    it 'ignores blank commands, lich commands, and chat/speech verbs case-insensitively' do
      expect(MoneyChanger.parse("<c>\r\n")).to eq("<c>\r\n")
      expect(MoneyChanger.parse('')).to eq('')
      expect(MoneyChanger.parse(nil)).to be_nil
      expect(MoneyChanger.parse('<c>;send 5k')).to eq('<c>;send 5k')
      expect(MoneyChanger.parse('<c>SAY I owe 5k')).to eq('<c>SAY I owe 5k')
      expect(MoneyChanger.parse("<c>'I owe 5k")).to eq("<c>'I owe 5k")
      expect(MoneyChanger.parse('<c>"I owe 5k')).to eq('<c>"I owe 5k')
      expect(MoneyChanger.parse('<c>whisper Tony 5k')).to eq('<c>whisper Tony 5k')
      expect(MoneyChanger.parse('<c>lnet selling for 5m')).to eq('<c>lnet selling for 5m')
      expect(MoneyChanger.parse('<c>ooc costs 2m')).to eq('<c>ooc costs 2m')
      expect(MoneyChanger.parse('<c>act holds up 5k silvers')).to eq('<c>act holds up 5k silvers')
    end
  end
end
