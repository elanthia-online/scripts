# frozen_string_literal: true

require_relative '../spec_helper'

# repository.lic can't be loaded outside Lich; this drives the real window
# class with a stand-in for Lich::WebUI whose window never opens.
RSpec.describe 'repository gui' do
  path = find_lic_source('repository.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  setup_src = extract_from_source(source, /^    class Setup\n.*?^    end\n/m, label: 'RepositoryGUI::Setup', source_path: path)

  # Records each control's options and runs the nested blocks.
  recorder = Class.new do
    attr_reader :calls

    def initialize = @calls = {}

    def method_missing(name, **options)
      (@calls[name] ||= []) << options
      yield if block_given?
    end

    def respond_to_missing?(*) = true
  end

  let(:gui) do
    host = Module.new
    host.const_set(:Script, Module.new { define_singleton_method(:current) { nil } })
    host.const_set(:Lich, Module.new).const_set(:WebUI, Module.new do
      %i[page refresh start callback_scheduler open].each { |name| define_singleton_method(name) { |*, **| nil } }
    end)
    host.module_eval(setup_src, path)
    host::Setup.define_method(:echo) { |*| nil }
    host::Setup.new([['header'], script('go2.lic'), script('other.lic')])
  end

  def script(name) = [name, 'GS', '1024', '0', 'someone', '5', '0', '0', '', '']

  # The table as the window draws it.
  define_method(:table) do
    ui = recorder.new
    gui.render(ui)
    ui.calls[:table].first
  end

  it 'selects a listed script' do
    gui.select('r0')
    expect(gui.link).to start_with('download go2.lic ')
  end

  it 'clears the selection when a late click names a script the search hides' do
    gui.select('r0')
    gui.set_search('go2')
    gui.select('r1')
    expect(gui.link).to be_nil
    expect(table[:selected] - table[:rows].map { |row| row[:key] }).to be_empty
  end

  it 'binds sort_change, so Lich keeps the sort when a click redraws the list' do
    expect(table[:on]).to include(:sort_change)
  end
end
