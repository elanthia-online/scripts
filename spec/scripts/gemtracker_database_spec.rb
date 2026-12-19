# Spec for how gemtracker.lic opens its shared SQLite file.
#
# The .lic file is not loaded: it needs the Lich runtime and opens the
# database at load time. The real lines are extracted from the script and
# evaluated in a scratch module, once per simulated run, with Lich and Sequel
# stubbed.

require_relative '../spec_helper'

module GemtrackerDatabaseSpec
  PATH = find_lic_source('gemtracker.lic', from: __dir__)
  SCRIPT = File.read(PATH).gsub("\r\n", "\n")
  SOURCE = extract_from_source(SCRIPT, /^  def self\.open_database\(file\)\n.*?^  DB = database unless .*?$/m,
                               label: 'open_database', source_path: PATH)

  RSpec.describe 'gemtracker.lic database connection' do
    let(:scope) { Module.new.tap { |m| m.instance_variable_set(:@file, 'shared.db') } }
    let(:safe) { double('helper connection') }
    let(:plain) { double('plain connection') }

    before do
      stub_const('Sequel', Module.new)
      stub_const('Lich', Module.new)
      allow(Sequel).to receive(:sqlite).and_return(plain)
    end

    def helper_returns(*connections)
      stub_const('Lich::SQLiteBusyWait', Module.new)
      Lich.define_singleton_method(:open_sequel_sqlite) { |_file| nil }
      allow(Lich).to receive(:open_sequel_sqlite).with('shared.db').and_return(*connections)
    end

    # Lich 5.17.3 to 5.22: the helper exists, but it is plain Sequel with a
    # busy timeout and has none of the 5.23.0 protection.
    def unprotected_helper
      Lich.define_singleton_method(:open_sequel_sqlite) { |_file| nil }
      allow(Lich).to receive(:open_sequel_sqlite)
    end

    def run_twice
      Array.new(2) do
        scope.module_eval(SOURCE, 'gemtracker.lic')
        scope.const_get(:DB)
      end
    end

    it "opens the file with Lich's helper once and keeps it for later runs" do
      helper_returns(safe, double('never used'))
      expect(run_twice).to eq([safe, safe])
      expect(Lich).to have_received(:open_sequel_sqlite).once
      expect(Sequel).not_to have_received(:sqlite)
    end

    it 'replaces a connection an older version of the script left in the session' do
      helper_returns(safe)
      scope.const_set(:DB, plain)
      silence_warnings { scope.module_eval(SOURCE, 'gemtracker.lic') }
      expect(scope.const_get(:DB)).to equal(safe)
    end

    it 'opens a connection on each run on a Lich without the helper, as before' do
      second = double('second plain connection')
      expect(Sequel).to receive(:sqlite).twice.and_return(plain, second)
      expect(run_twice).to eq([plain, second])
    end

    it 'does the same on a Lich whose helper has no protection yet (5.17.3 to 5.22)' do
      unprotected_helper
      second = double('second plain connection')
      expect(Sequel).to receive(:sqlite).twice.and_return(plain, second)
      expect(run_twice).to eq([plain, second])
      expect(Lich).not_to have_received(:open_sequel_sqlite)
    end

    def silence_warnings
      verbose = $VERBOSE
      $VERBOSE = nil
      yield
    ensure
      $VERBOSE = verbose
    end
  end
end
