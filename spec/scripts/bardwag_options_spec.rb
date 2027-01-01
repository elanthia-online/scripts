# frozen_string_literal: true

require_relative '../spec_helper'

# bardwag reads its --sonic-weapon= and --sonic-shield= options at the top of
# the script. These run the real option blocks over a command line split the
# way Lich does it: vars[0] is the whole line, the rest are its words.
RSpec.describe 'bardwag --sonic-weapon= and --sonic-shield=' do
  path = find_lic_source('bardwag.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")

  %w[weapon shield].each do |kind|
    block = source[/^if \(setting = script\.vars\[1\.\.\][^\n]*sonic\[_\\-\]#{kind}=.*?^end$/m] || raise("--sonic-#{kind} block not found")

    define_method(:"sonic_#{kind}_after") do |*words|
      script = Struct.new(:vars).new([words.join(' '), *words])
      type = eval("sonic_#{kind} = 'stored'\n#{block}\nsonic_#{kind}", binding, path)
      [type, script.vars[1..]]
    end

    it "takes the #{kind} type, without the rest of the command line" do
      expect(send(:"sonic_#{kind}_after", "--sonic-#{kind}=targe", '--save')).to eq(['targe', ['--save']])
    end

    it "clears the #{kind} type for off and none, in any case" do
      %w[off none OFF None].each do |word|
        expect(send(:"sonic_#{kind}_after", "--sonic-#{kind}=#{word}", '--save')).to eq([nil, ['--save']])
      end
    end

    it "keeps a #{kind} type that only starts with off or none" do
      expect(send(:"sonic_#{kind}_after", "--sonic-#{kind}=offhand").first).to eq('offhand')
    end

    it "keeps the stored #{kind} type when the option is not given" do
      expect(send(:"sonic_#{kind}_after", '--save').first).to eq('stored')
    end
  end
end
