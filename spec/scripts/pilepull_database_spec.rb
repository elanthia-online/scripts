# Spec for how pilepull.lic opens its shared SQLite file.
#
# The .lic file is not loaded: it needs the Lich runtime and opens the
# database at load time. The real lines are extracted from the script and
# evaluated in a scratch module, once per simulated run, with Lich and Sequel
# stubbed.

require_relative '../spec_helper'

module PilepullDatabaseSpec
  PATH = find_lic_source('pilepull.lic', from: __dir__)
  SCRIPT = File.read(PATH).gsub("\r\n", "\n")
  SOURCE = extract_from_source(SCRIPT, /^    def self\.open_database\(file\)\n.*?^    Self = database unless .*?$/m,
                               label: 'open_database', source_path: PATH)
  DATASET = extract_from_source(SCRIPT, /^    Transactions = Self\[:rewards\] unless .*$/, label: 'Transactions', source_path: PATH)

  RSpec.describe 'pilepull.lic database connection' do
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
        scope.module_eval(SOURCE, 'pilepull.lic')
        scope.const_get(:Self)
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
      scope.const_set(:Self, plain)
      silence_warnings { scope.module_eval(SOURCE, 'pilepull.lic') }
      expect(scope.const_get(:Self)).to equal(safe)
    end

    it 'keeps the first connection on a Lich without the helper' do
      expect(Sequel).to receive(:sqlite).once.and_return(plain)
      expect(run_twice).to eq([plain, plain])
    end

    it 'does the same on a Lich whose helper has no protection yet (5.17.3 to 5.22)' do
      unprotected_helper
      expect(Sequel).to receive(:sqlite).once.and_return(plain)
      expect(run_twice).to eq([plain, plain])
      expect(Lich).not_to have_received(:open_sequel_sqlite)
    end

    it 'rebuilds the dataset when the connection is replaced' do
      helper_returns(safe)
      allow(plain).to receive(:[]).with(:rewards).and_return(double('old dataset', db: plain))
      fresh = double('dataset', db: safe)
      allow(safe).to receive(:[]).with(:rewards).and_return(fresh)
      scope.const_set(:Self, plain)
      scope.const_set(:Transactions, plain[:rewards])
      silence_warnings do
        scope.module_eval(SOURCE, 'pilepull.lic')
        scope.module_eval(DATASET, 'pilepull.lic')
      end
      expect(scope.const_get(:Transactions)).to equal(fresh)
      scope.module_eval(DATASET, 'pilepull.lic')
      expect(scope.const_get(:Transactions)).to equal(fresh)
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
