# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../spec_helper'

# The setup window is a Lich::WebUI::ListSettingsForm. These load the real
# BlackArts::Setup class into a sandbox module with a stand-in form class that
# records its options, then drive normalize as a Save would, with the draft a
# browser submission produces.
RSpec.describe 'BlackArts::Setup (WebUI)' do
  let(:path) { find_lic_source('BlackArts.lic', from: __dir__) }
  let(:source) { File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n") }
  let(:setup_source) { source[/^  class Setup\n.*?^  end\n(?=end\n+# Main)/m] || raise('BlackArts::Setup not found') }

  let(:form_stub) do
    Class.new do
      attr_reader :options

      def initialize(**options)
        @options = options
      end
    end
  end

  let(:namespace) do
    stub = form_stub
    Module.new.tap do |ns|
      webui = Module.new { define_singleton_method(:refresh) { |*| nil } }
      webui.const_set(:ListSettingsForm, stub)
      ns.const_set(:Lich, Module.new).const_set(:WebUI, webui)
      ns.const_set(:Script, Module.new { define_singleton_method(:current) { :script } })
      ns.const_set(:BlackArts, Module.new { define_singleton_method(:get_script_version) { '2.0.0' } })
      ns.module_eval(setup_source, path)
    end
  end

  let(:guilds) { ['Closest', "Wehnimer's Landing", "Wehnimer's Landing", "Ta'Vaalor"] }
  let(:availability) { {} }

  def setup_for(settings)
    namespace.const_get(:Setup).new(settings, owner: :script, profiles: %w[hunting mining], guilds: guilds, availability: availability)
  end

  # What an untouched window submits: the form's initial values.
  def draft_for(setup)
    Marshal.load(Marshal.dump(setup.form.options[:values]))
  end

  def save(setup, draft)
    setup.send(:normalize, draft)
  end

  it 'saves the stored settings unchanged when nothing was edited' do
    setup = setup_for(guild_pause: 60, home_guild: "Ta'Vaalor", home_guild_name: "Ta'Vaalor", use_wracking: true)
    draft = draft_for(setup) # opening fills empty buy/sell lists with their defaults, as GTK did
    before = Marshal.load(Marshal.dump(setup.instance_variable_get(:@settings)))
    expect(save(setup, draft)).to eq(before)
  end

  describe 'home guild' do
    it 'offers a guild listed twice under distinct values' do
      setup = setup_for({})
      options = setup.form.options[:fields].find { |f| f[:key] == :home_guild }[:options]
      expect(options.map { |o| o[:value] }).to eq(['Closest', 'guild-choice-1', 'guild-choice-2', "Ta'Vaalor"])
    end

    it 'saves the guild name, not the internal choice value, for a guild listed twice' do
      setup = setup_for({})
      draft = draft_for(setup)
      draft[:home_guild] = 'guild-choice-2'
      saved = save(setup, draft)
      expect(saved[:home_guild]).to eq("Wehnimer's Landing")
      expect(saved[:home_guild_name]).to eq("Wehnimer's Landing")
    end

    it 'keeps home_guild_name in step with the selected guild' do
      setup = setup_for(home_guild: 'Closest', home_guild_name: 'Closest')
      draft = draft_for(setup)
      draft[:home_guild] = "Ta'Vaalor"
      expect(save(setup, draft).values_at(:home_guild, :home_guild_name)).to eq(["Ta'Vaalor", "Ta'Vaalor"])
    end
  end

  it 'strips surrounding spaces from text inputs, as the GTK entries did' do
    setup = setup_for({})
    draft = draft_for(setup)
    draft[:guild_pause] = '  45 '
    draft[:shadow_drop_item] = ' gem '
    expect(save(setup, draft).values_at(:guild_pause, :shadow_drop_item)).to eq(%w[45 gem])
  end

  describe 'bigshot profiles' do
    # The profile names the window offers when it reads the real folder.
    def offered(*entries)
      Dir.mktmpdir do |data|
        folder = File.join(data, 'GSIV', 'Tester', 'bigshot_profiles')
        FileUtils.mkdir_p(folder)
        entries.each { |entry| FileUtils.touch(File.join(folder, entry)) }
        namespace.const_set(:DATA_DIR, data)
        namespace.const_set(:XMLData, Module.new { define_singleton_method(:game) { 'GSIV' } })
        namespace.const_set(:Char, Module.new { define_singleton_method(:name) { 'Tester' } })
        setup = namespace.const_get(:Setup).new({}, owner: :script, guilds: guilds, availability: availability)
        setup.form.options[:fields].find { |f| f[:key] == :profile_a }[:options].map { |o| o[:value] }
      end
    end

    it 'skips .ini files, not profiles whose name contains "ini"' do
      expect(offered('hunt.yaml', 'mining.yaml', 'twinings.yaml', 'default.ini')).to contain_exactly('', 'hunt', 'mining', 'twinings')
    end

    # The window refuses to open on a select with two equal values.
    it 'offers a name once when two entries share it' do
      expect(offered('hunt.yaml', 'hunt')).to contain_exactly('', 'hunt')
    end
  end

  describe 'disabled controls' do
    let(:availability) { { use_wracking: false, 'forage_options:use_506' => false } }

    # A browser may leave disabled controls out of a submission; the draft then
    # holds nil for them.
    it 'keeps the stored value of a disabled checkbox' do
      setup = setup_for(use_wracking: true)
      draft = draft_for(setup)
      draft[:use_wracking] = nil
      expect(save(setup, draft)[:use_wracking]).to be(true)
    end

    it 'keeps a disabled entry of a checkbox list' do
      setup = setup_for(forage_options: ['use_506'])
      draft = draft_for(setup)
      draft[:'forage_options:use_506'] = nil
      expect(save(setup, draft)[:forage_options]).to eq(['use_506'])
    end
  end

  it 'does not register controls the layout never shows' do
    keys = setup_for({}).form.options[:fields].map { |f| f[:key] }
    expect(keys).not_to include(:home_guild_name, *('a'..'j').map { |l| :"profile_name_#{l}" })
  end
end
