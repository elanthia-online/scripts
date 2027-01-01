# frozen_string_literal: true

# Spec for the scripts that stop on a Lich older than their header's
# "required: Lich" line by calling Lich's shared check,
# Script.require_lich_version!, instead of an inline copy (#2520).
#
# The .lic files are not loaded. The header is read with the same pattern
# lich-5 uses, and the script's own check line is evaluated against a stand-in
# Script.

require_relative '../spec_helper'

module LichVersionCheckSpec
  # script => its minimum. Script.require_lich_version! shipped in Lich 5.19.0,
  # so the seven scripts that allowed an older Lich now start there.
  MINIMUMS = {
    'banditpatrol' => '5.19.0',
    'elogin'       => '5.20.0',
    'flarelog'     => '5.19.0',
    'resource'     => '5.19.0',
    'shift'        => '5.19.0',
    'spellactive'  => '5.19.0',
    'symbolz'      => '5.19.0',
    'uberbar_eo'   => '5.19.0'
  }.freeze

  SHARED_CHECK_SINCE = Gem::Version.new('5.19.0')
  HEADER = /^[\s\t#]*required:[\s\t]*Lich[\s\t]*(?:>=?[\s\t]*)?([\d.]+)/i
  CHECK_LINE = /^\s*exit (?:if|unless) .*Script\.require_lich_version!$/

  def self.source(name)
    File.read(find_lic_source("#{name}.lic", from: __dir__)).gsub("\r\n", "\n")
  end

  RSpec.describe 'scripts using Script.require_lich_version!' do
    MINIMUMS.each do |name, minimum|
      describe "#{name}.lic" do
        let(:source) { LichVersionCheckSpec.source(name) }
        let(:check) { source[CHECK_LINE] or raise "#{name}.lic has no shared version check" }

        # Runs the script's own line; true when it stopped the script.
        def stopped?(script)
          stub_const('Script', script)
          Object.new.instance_eval(check.strip, 'script.lic')
          false
        rescue SystemExit
          true
        end

        it "declares its minimum as required: Lich >= #{minimum}" do
          header = source[/\A=begin\n.*?^=end$/m]
          expect(header.scan(HEADER).flatten).to eq([minimum])
          expect(header).not_to match(/^[\s\t#]*requires:[\s\t]*Lich/i)
        end

        it 'keeps no second copy of the minimum or of the comparison' do
          expect(source).not_to match(/Gem::Version\.new\(LICH_VERSION\)\s*<\s*Gem::Version\.new/)
          expect(source).not_to match(/lich_gem_requires|LICH_GEM_REQUIRES|LICH_REQUIRED_VERSION|REQUIRED_LICH_VERSION/)
        end

        it 'keeps running when the shared check passes' do
          expect(stopped?(double('Script', require_lich_version!: true))).to be(false)
        end

        it 'stops when the shared check fails' do
          expect(stopped?(double('Script', require_lich_version!: false))).to be(true)
        end

        it 'calls the shared check plainly, and requires a Lich that has it' do
          expect(check.strip).to eq('exit unless Script.require_lich_version!')
          expect(Gem::Version.new(minimum)).to be >= SHARED_CHECK_SINCE
        end
      end
    end
  end
end
