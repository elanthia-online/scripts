# frozen_string_literal: true

require_relative '../spec_helper'

# alias.lic can't be loaded outside Lich, so these run its real ;alias setup
# blocks: the setup run of the script, and the service's answer to ;alias setup.
RSpec.describe 'alias setup' do
  path = find_lic_source('alias.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  setup_run = extract_from_source(source, /^if Script\.current\.vars\[1\] =~ \/\^setup\$\/i\n.*?^end\n/m, label: 'the setup run', source_path: path)
  open_setup = extract_from_source(source, /^    if args == 'setup'\n.*?(?=^    elsif)/m, label: 'the hook\'s setup branch', source_path: path)

  running_script = Struct.new(:name, :vars)

  let(:service) { ['alias-service'] }
  let(:sent) { [] }
  let(:started) { [] }
  let(:messages) { [] }
  let(:others) { [] }

  # window: what happens while the window is open; returns whether it saved.
  def host(window = -> { false })
    hooks = service
    commands = sent
    starts = started
    lines = messages
    scripts = others
    current = running_script_named('alias', [nil, 'setup'])
    Module.new do
      const_set(:UpstreamHook, Module.new { define_singleton_method(:list) { hooks } })
      const_set(:Script, Module.new do
        define_singleton_method(:current) { current }
        define_singleton_method(:running) { scripts }
        define_singleton_method(:hidden) { [] }
        define_singleton_method(:start) { |*args| starts << args }
      end)
      const_set(:AliasSetup, Class.new do
        define_singleton_method(:unavailable_reason) { nil }
        define_method(:initialize) { |*| nil }
        define_method(:run) { window.call }
      end)
      define_singleton_method(:do_client) { |line| commands << line }
      define_singleton_method(:respond) { |line| lines << line }
      define_singleton_method(:exit) { throw :done, :exited }
      # The service's own running? matches by prefix, as Lich's does.
      define_singleton_method(:running?) { |name| scripts.any? { |s| s.name.start_with?(name) } }
    end
  end

  define_method(:running_script_named) { |name, vars = []| running_script.new(name, vars) }

  define_method(:run_setup) do |window|
    target = host(window)
    target.module_eval("def self.setup_run(db, character, update_regex)\n#{setup_run}\n:became_the_service\nend", path)
    catch(:done) { target.setup_run(nil, 'gsiv_someone', -> {}) }
  end

  define_method(:ask_service) do
    target = host
    target.module_eval("def self.ask(args)\n#{open_setup}end\nend", path)
    target.ask('setup')
  end

  it 'leaves the service stopped when ;alias stop ran while the window was open' do
    expect(run_setup(-> { service.clear; false })).to eq(:exited)
    service << 'alias-service'
    expect(run_setup(-> { service.clear; true })).to eq(:exited)
    expect(sent).to be_empty
  end

  it 'ends with the window, reloading after a save, while the service runs' do
    expect(run_setup(-> { false })).to eq(:exited)
    expect(sent).to be_empty
    expect(run_setup(-> { true })).to eq(:exited)
    expect(sent.join).to end_with('alias reload')
  end

  it 'goes on to become the service when none was running' do
    service.clear
    expect(run_setup(-> { false })).to eq(:became_the_service)
  end

  it 'opens the window while a script whose name only starts with alias runs' do
    others << running_script_named('aliasbackup')
    ask_service
    expect(started).to eq([%w[alias setup]])
  end

  it 'says so when the window is already open' do
    others << running_script_named('Alias')
    ask_service
    expect(started).to be_empty
    expect(messages.join).to include('already open')
  end
end
