# frozen_string_literal: true

require_relative '../spec_helper'

# Save in ;eherbs setup, mid-session with a stock % set, re-detects the herb
# container and works out the stock targets again. eherbs.lic can't be loaded
# outside Lich, so its real setup branch, Setup class and lookups run here
# against stubs, with a stand-in for Lich's SettingsForm.
RSpec.describe 'eherbs setup with a stock %' do
  path = find_lic_source('eherbs.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  extract = ->(pattern, label) { extract_from_source(source, pattern, label: label, source_path: path) }

  stock_src = extract.call(/^  # Doses to stock at 100%.*?^  @@min_stock_doses \|\|= default_stock_doses\n/m, 'the stock defaults')
  setup_src = extract_lic_module(source, 'Setup', kind: 'class', source_path: path)
  load_src = extract_lic_method(source, 'load', source_path: path)
  utility_src = %w[match_herbsack find_herbsack determine_survival_kit].map { |name| extract_lic_method(source, name, source_path: path) }.join("\n")
  branch_src = extract.call(/^  elsif Script\.current\.vars\[1\] == 'setup'\n\K.*?(?=^    exit\n)/m, 'the setup branch')

  container = Struct.new(:id, :noun, :name, :contents)

  let(:containers) { [container.new('1', 'satchel', 'canvas satchel', []), container.new('2', 'kit', 'herb kit', [])] }
  let(:saved) { { herb_container: 'satchel', stock: 50, distiller: false } }

  # What the form returns on Save.
  let(:edits) { {} }
  let(:analyzed) { [] }

  let(:eherbs) do
    worn = containers
    changes = -> { edits }
    stored = saved
    asked = analyzed
    form = Class.new do
      define_method(:initialize) { |values:, normalize:, **| @result = -> { normalize.call(values.merge(changes.call)) } }
      define_method(:show) { self }
      define_method(:wait) { @result.call }
    end
    host = Module.new
    host.const_set(:GameObj, container)
    container.define_singleton_method(:inv) { worn }
    host.const_set(:Script, Module.new { define_singleton_method(:current) { nil } })
    host.const_set(:Society, Struct.new(:status, :rank).new('', 0))
    host.const_set(:Spell, Module.new { define_singleton_method(:[]) { |_number| Struct.new(:known?).new(false) } })
    lich = host.const_set(:Lich, Module.new)
    lich.const_set(:API, Module.new { define_singleton_method(:webui_page) { nil } })
    lich.const_set(:WebUI, Module.new { define_singleton_method(:presentation_enabled?) { true } }).const_set(:SettingsForm, form)
    host.module_eval(<<~RUBY, path)
      module EHerbs
        @@data = nil
        @@survival_kit = nil
        def self.survival_kit=(value)
          @@survival_kit = value
        end
        def self.data = @@data
        def self.min_stock_doses = @@min_stock_doses
        module Msg
          def self.debug_msg(_msg) = nil
        end
        #{stock_src}
        #{load_src}
        #{setup_src}
        module Utility
          #{utility_src}
        end
        def self.run_setup
          #{branch_src}
        end
      end
    RUBY
    host::EHerbs.define_singleton_method(:save_eherbs_settings) { |settings| stored.merge!(settings.slice(:herb_container, :stock, :distiller)) }
    host::EHerbs.define_singleton_method(:load_eherbs_settings) do
      stored.merge(min_stock_doses: min_stock_doses, prices: { 'someone' => {} })
    end
    # The herb kit is a tier 3 Survivalist's Kit; the satchel is an ordinary container.
    host::EHerbs::Utility.define_singleton_method(:get_lines) do |command, _pattern|
      asked << command
      command.end_with?('#2') ? ["This is a Survivalist's Kit, which is a specialized container", 'Capacity: 3/5 upgrades'] : ['You analyze it.']
    end
    host::EHerbs
  end

  # eherbs has looked at the herb container once this session.
  before do
    eherbs.load(eherbs.load_eherbs_settings)
    eherbs::Utility.find_herbsack
    analyzed.clear
  end

  def save(**changed)
    edits.replace(changed)
    eherbs.run_setup
  end

  it 'starts at the stock % of the normal amounts' do
    expect(eherbs.data[:min_stock_doses]).to include('blood' => 25, 'major blood' => 10)
  end

  it 'works out the targets for a Survivalist\'s Kit when only the Herb Sack changes' do
    save(herb_container: 'kit')
    expect(eherbs.data[:survival_kit]).to be(true)
    expect(eherbs.data[:min_stock_doses].values.uniq).to eq([50])
    expect(analyzed).to eq(['analyze #2'])
  end

  it 'works the targets out from the normal amounts each time, not from the last ones' do
    save(stock: '100')
    expect(eherbs.data[:min_stock_doses]).to include('blood' => 50, 'major blood' => 20)
    save(stock: '50')
    expect(eherbs.data[:min_stock_doses]).to include('blood' => 25, 'major blood' => 10)
  end

  it 'goes back to an ordinary container\'s amounts after a kit' do
    save(herb_container: 'kit')
    save(herb_container: 'satchel')
    expect(eherbs.data[:min_stock_doses]).to include('blood' => 25, 'major blood' => 10)
  end

  it 'keeps the herbalist prices' do
    save(buy_missing: true)
    expect(eherbs.data).to include(buy_missing: true, prices: { 'someone' => {} })
  end
end
