# frozen_string_literal: true

require_relative '../spec_helper'

# Spec for version.lic: the lines that say what draws Lich's windows. A Lich
# that uses Gtk reports the Gtk and Cairo versions. A Lich that uses the WebUI
# reports whether it is on and the browser its windows open in.
#
# The script prints its report when it loads, so only its module is evaluated,
# without the call that starts it, next to stand-ins for the parts of Lich it
# reads.
module VersionSpec
  SOURCE_PATH = find_lic_source('version.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(SOURCE, /^module VersionScript\n.*?^end\n/m, label: 'module VersionScript', source_path: SOURCE_PATH)

  CHROME = '/usr/bin/google-chrome'
  BRAVE = '/opt/brave/brave'
  MISSING = '/opt/old/chrome'

  # Resolved lexically from inside VersionScript.
  module Lich
    class << self
      attr_accessor :saved_browser

      def db = self

      # Stands in for the settings table, which has no row until a path is saved.
      def get_first_value(sql)
        raise "unexpected query: #{sql}" unless sql.include?("name='webui_launcher_browser_path'")

        saved_browser
      end
    end
  end

  module_eval(MODULE_SRC, SOURCE_PATH, SOURCE[/\A.*?(?=^module VersionScript$)/m].count("\n") + 1)

  # The WebUI library as a Lich that only carries it has it: a script can turn
  # it on, but Lich itself never records a choice at startup.
  def self.carried_webui(enabled:)
    Module.new do
      define_singleton_method(:presentation_enabled?) { enabled }
    end
  end

  # The WebUI of a Lich that uses it for its windows. Lookups answer the way
  # Lich's do: a path that is not installed raises an error worded for players.
  def self.active_webui(enabled: true, mac: false, helper_built: true, installed: [CHROME, BRAVE], found: CHROME)
    error = Class.new(StandardError)
    helper = '/lich/LichWebUI'
    launcher = Module.new do
      define_singleton_method(:browser_override) do |argument, environment|
        next [argument, :argument] if argument

        value = environment['LICH_WEBUI_BROWSER'].to_s.strip
        value.empty? ? [nil, nil] : [value, :environment]
      end
      define_singleton_method(:resolve_browser_path) { |path, origin: :argument| origin && path }
      define_singleton_method(:verify_browser_path) do |path, origin: :argument|
        next if path.nil? || installed.include?(path)

        raise error, "#{origin == :environment ? 'LICH_WEBUI_BROWSER names' : 'the configured browser'} '#{path}', which does not exist"
      end
      define_singleton_method(:command_for) do |_url|
        chosen, = browser_override(nil, ENV)
        next [chosen] if chosen
        next [helper] if mac && helper_built

        found ? [found] : raise(error, 'Google Chrome or Chromium is required')
      end
    end

    carried_webui(enabled: enabled).tap do |webui|
      webui.define_singleton_method(:presentation_disabled?) { !enabled }
      webui.const_set(:Error, error)
      webui.const_set(:BrowserLauncher, launcher)
      webui.const_set(:NativeHost, Module.new { define_singleton_method(:mac?) { mac } }).const_set(:EXECUTABLE, helper)
      webui.const_set(:Contract, Module.new).const_set(:VERSION, '2.55.0')
    end
  end
end

RSpec.describe 'version.lic' do
  let(:script) { VersionSpec::VersionScript }
  let(:report) { script.gui_report }

  around do |example|
    variable = ENV.delete('LICH_WEBUI_BROWSER')
    example.run
  ensure
    ENV['LICH_WEBUI_BROWSER'] = variable
    VersionSpec::Lich.saved_browser = nil
  end

  def use_webui(webui)
    stub_const('VersionSpec::Lich::WebUI', webui)
  end

  context 'on a Lich that uses Gtk' do
    before do
      allow(script).to receive(:gtk_version).and_return('3.24.52')
      allow(script).to receive(:module_version).with(:Cairo).and_return('1.18.6')
    end

    let(:gtk_lines) { { 'Gtk version' => '3.24.52', 'Cairo version' => '1.18.6' } }

    it 'reports the Gtk and Cairo versions when there is no WebUI library' do
      expect(report).to eq(gtk_lines)
    end

    it 'reports them when the WebUI library is there but off' do
      use_webui(VersionSpec.carried_webui(enabled: false))

      expect(report).to eq(gtk_lines)
    end

    it 'reports them when a script has turned the WebUI on' do
      use_webui(VersionSpec.carried_webui(enabled: true))

      expect(report).to eq(gtk_lines)
    end
  end

  context 'on a Lich that uses the WebUI' do
    it 'reports the WebUI and the browser found automatically, without Gtk or Cairo' do
      use_webui(VersionSpec.active_webui)

      expect(report).to eq(
        'WebUI'         => 'on (contract 2.55.0)',
        'WebUI browser' => '/usr/bin/google-chrome (found automatically)'
      )
    end

    it 'reports only that the WebUI is off when Lich was started with --no-gui' do
      use_webui(VersionSpec.active_webui(enabled: false))
      VersionSpec::Lich.saved_browser = VersionSpec::BRAVE

      expect(report).to eq('WebUI' => 'off (--no-gui)')
    end

    it 'names LICH_WEBUI_BROWSER when it chose the browser' do
      use_webui(VersionSpec.active_webui)
      ENV['LICH_WEBUI_BROWSER'] = VersionSpec::BRAVE

      expect(report['WebUI browser']).to eq('/opt/brave/brave (from LICH_WEBUI_BROWSER)')
    end

    it 'gives the reason when LICH_WEBUI_BROWSER names a missing browser' do
      use_webui(VersionSpec.active_webui)
      ENV['LICH_WEBUI_BROWSER'] = VersionSpec::MISSING

      expect(report['WebUI browser']).to eq("not usable: LICH_WEBUI_BROWSER names '/opt/old/chrome', which does not exist")
    end

    it 'gives the reason when no browser is found' do
      use_webui(VersionSpec.active_webui(found: nil))

      expect(report['WebUI browser']).to eq('not usable: Google Chrome or Chromium is required')
    end

    it 'names the Mac window helper' do
      use_webui(VersionSpec.active_webui(mac: true))

      expect(report['WebUI browser']).to eq('Mac window helper')
    end

    it 'says so when a browser stands in for a Mac window helper that could not be built' do
      use_webui(VersionSpec.active_webui(mac: true, helper_built: false))

      expect(report['WebUI browser']).to eq('/usr/bin/google-chrome (found automatically; the Mac window helper could not be built)')
    end

    it "adds the browser saved in the launcher's Settings and keeps it apart from script windows" do
      use_webui(VersionSpec.active_webui)
      VersionSpec::Lich.saved_browser = VersionSpec::BRAVE

      expect(report).to include(
        'WebUI browser'    => '/usr/bin/google-chrome (found automatically)',
        'Launcher browser' => '/opt/brave/brave'
      )
    end

    it 'marks a saved browser that Lich skips because it is missing' do
      use_webui(VersionSpec.active_webui)
      VersionSpec::Lich.saved_browser = VersionSpec::MISSING

      expect(report['Launcher browser']).to eq('/opt/old/chrome (not usable, skipped)')
    end

    it 'leaves the launcher line out when the saved path was cleared' do
      use_webui(VersionSpec.active_webui)
      VersionSpec::Lich.saved_browser = ''

      expect(report).not_to have_key('Launcher browser')
    end

    it 'still reports when a lookup is not there' do
      webui = VersionSpec.active_webui
      webui::BrowserLauncher.singleton_class.undef_method(:resolve_browser_path)
      use_webui(webui)
      VersionSpec::Lich.saved_browser = VersionSpec::BRAVE

      expect(report).to eq('WebUI' => 'on (contract 2.55.0)', 'WebUI browser' => 'error', 'Launcher browser' => 'error')
    end
  end

  it 'fits its labels in the column the report uses' do
    use_webui(VersionSpec.active_webui)
    VersionSpec::Lich.saved_browser = VersionSpec::BRAVE

    expect(script.format_report(report, 20)).to eq(
      [
        'WebUI...............: on (contract 2.55.0)',
        'WebUI browser.......: /usr/bin/google-chrome (found automatically)',
        'Launcher browser....: /opt/brave/brave'
      ]
    )
  end
end
