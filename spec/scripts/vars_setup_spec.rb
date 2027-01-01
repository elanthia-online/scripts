# frozen_string_literal: true

require_relative '../spec_helper'

# vars.lic can't be loaded outside Lich; this drives the real VarsSetup class
# over a stand-in for Lich's Vars.
RSpec.describe 'vars setup' do
  path = find_lic_source('vars.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  setup_src = extract_from_source(source, /^class VarsSetup\n.*?^end\n/m, label: 'class VarsSetup', source_path: path)

  let(:stored) { { 'kept' => 'old' } }
  let(:messages) { [] }
  let(:setup) do
    store = stored
    lines = messages
    host = Module.new
    host.const_set(:Vars, Module.new do
      define_singleton_method(:list) { store.dup }
      define_singleton_method(:[]=) { |name, value| value.nil? ? store.delete(name) : store[name] = value }
    end)
    host.module_eval(setup_src, path)
    host::VarsSetup.define_method(:respond) { |line| lines << line }
    host::VarsSetup.new
  end

  it 'saves edits and new variables and counts them' do
    setup.edit('v0', 'new')
    setup.add('fresh', '1')
    setup.apply
    expect(stored).to eq('kept' => 'new', 'fresh' => '1')
    expect(messages.join).to include('vars saved (2 change(s))')
  end

  it 'says a new variable set elsewhere meanwhile was not saved, and does not count it' do
    setup.edit('v0', 'new')
    setup.add('fresh', 'mine')
    stored['fresh'] = 'theirs'
    setup.apply
    expect(stored).to eq('kept' => 'new', 'fresh' => 'theirs')
    expect(messages.join).to include('fresh was set elsewhere', 'your new value was not saved', 'vars saved (1 change(s))')
  end
end
