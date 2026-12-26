# Spec for BlackArts.lic's mushroom forage names: the game names several
# mushrooms longer than it accepts in a FORAGE command ("golden hook mushroom"
# is foraged as "golden mushroom"), so fix_name has to shorten the item name
# and normalize_herb has to lengthen the forage name back for room tag lookups.

require_relative '../spec_helper'

module BlackArtsSpec
  SOURCE_PATH = find_lic_source('BlackArts.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  METHODS = %w[mushroom_forage_names normalize_herb fix_name].map do |name|
    extract_lic_method(SOURCE, name, source_path: SOURCE_PATH)
  end

  # Nested under the spec module so the real BlackArts namespace is never touched.
  module Util
    BlackArtsSpec::METHODS.each { |src| module_eval(src) }
  end
end

RSpec.describe 'BlackArts mushroom forage names' do
  util = BlackArtsSpec::Util

  mappings = {
    'black hook mushroom'     => 'black mushroom',
    'black trafel mushroom'   => 'trafel mushroom',
    'golden hook mushroom'    => 'golden mushroom',
    'red trafel mushroom'     => 'red mushroom',
    'soft white mushroom'     => 'soft mushroom',
    'white hook mushroom'     => 'white mushroom',
    'withered black mushroom' => 'withered mushroom',
  }

  it 'maps every mushroom the game names longer than FORAGE accepts' do
    expect(util.mushroom_forage_names).to eq(mappings)
  end

  mappings.each do |full, short|
    it "forages for #{full} as #{short}" do
      expect(util.fix_name(full)).to eq(short)
    end

    it "looks up #{short} by its full name #{full}" do
      expect(util.normalize_herb(short)).to eq(full)
    end

    it "leaves the full name #{full} alone when normalizing" do
      expect(util.normalize_herb(full)).to eq(full)
    end
  end

  it 'does not shorten a mushroom the game already accepts by its full name' do
    expect(util.fix_name('trollear mushroom')).to eq('trollear mushroom')
  end
end

# The No Alchemy setting ("Only accept tasks that require no alchemy to
# complete.") is about guild tasks. ;blackarts check/make/prepare ask for a
# recipe by name, so they still have to find the stow containers and the
# cauldron, drop the cauldron to light it, and pick it up afterwards.
module BlackArtsNoAlchemySpec
  SOURCE = BlackArtsSpec::SOURCE
  SOURCE_PATH = BlackArtsSpec::SOURCE_PATH

  Item = Struct.new(:id, :noun, :name, :contents) do
    def to_s = noun
  end
  Data = Struct.new(:settings, :sacks, :cauldron, :start_town, :visited_towns, :west_guilds, :east_guilds,
                    :cities, :current_admin, :sea_water_vial, :sea_water_flask)
  FakeRoom = Struct.new(:id) do
    def find_nearest_by_tag(_tag) = 228
  end

  class << self
    attr_accessor :sent, :stored, :vars
  end

  module BlackArts
    class << self
      attr_accessor :data
    end
  end

  module Script
    def self.current = Struct.new(:vars).new(BlackArtsNoAlchemySpec.vars)
    def self.exists?(_name) = true
  end

  module GameObj
    class << self
      attr_accessor :loot, :room_desc, :inv
    end
  end

  module Room
    def self.current = FakeRoom.new(228)
    def self.[](id) = FakeRoom.new(id)
  end

  module Char
    def self.prof = 'Sorcerer'
  end

  module UserVars
    def self.mapdb_fwi_trinket = nil
  end

  module Inventory
    def self.drag(_item) = nil
    def self.open_single_container(_sack) = nil

    def self.store_item(sack, item)
      BlackArtsNoAlchemySpec.stored << [sack.noun, item.noun]
      true
    end
  end

  module Util
    def self.msg(*) = nil

    def self.get_res(command, _pattern)
      BlackArtsNoAlchemySpec.sent << command
      'You drop a small cauldron.'
    end

    def self.get_lines(command, _pattern)
      BlackArtsNoAlchemySpec.sent << command
      return [] unless command == 'stow list'

      ['You have the following containers set as stow targets:',
       '  <a exist="11" noun="cloak">a dark cloak</a> (default)',
       '  <a exist="12" noun="satchel">a leather satchel</a> (reagent)',
       '  <a exist="13" noun="pouch">a herb pouch</a> (herb)',
       '<output class="mono"/>']
    end

    %w[skip_alchemy? set_variables].each do |name|
      module_eval(extract_lic_method(BlackArtsNoAlchemySpec::SOURCE, name, source_path: BlackArtsNoAlchemySpec::SOURCE_PATH))
    end
  end

  module Guild
    %w[drop_cauldron get_cauldron].each do |name|
      module_eval(extract_lic_method(BlackArtsNoAlchemySpec::SOURCE, name, source_path: BlackArtsNoAlchemySpec::SOURCE_PATH))
    end
  end
end

RSpec.describe 'BlackArts No Alchemy setting' do
  ns = BlackArtsNoAlchemySpec
  item = ns::Item

  let(:cauldron) { item.new('21', 'cauldron', 'small iron cauldron') }
  let(:satchel) do
    item.new('12', 'satchel', 'leather satchel',
             [cauldron, item.new('22', 'mortar', 'stone mortar'), item.new('23', 'vial', 'sea water vial'),
              item.new('24', 'flask', 'sea water flask')])
  end
  let(:settings) { { no_alchemy: true, buy_reagents: false, skill_types: [], home_guild: 'Closest' } }

  before do
    ns.sent = []
    ns.stored = []
    ns.vars = []
    ns::GameObj.loot = []
    ns::GameObj.room_desc = []
    ns::GameObj.inv = [item.new('11', 'cloak', 'dark cloak', []), satchel, item.new('13', 'pouch', 'herb pouch', [])]
    ns::BlackArts.data = ns::Data.new(settings, {}, nil, nil, [], [], [], [], nil, /sea water vial/, /sea water flask/)
  end

  # Script.current.vars for ";blackarts <typed>".
  def run_as(typed)
    BlackArtsNoAlchemySpec.vars = typed.empty? ? [] : [typed] + typed.split
  end

  def loaded_sacks
    BlackArtsNoAlchemySpec::BlackArts.data.sacks
  end

  describe 'which runs it applies to' do
    ['make flask of pure water', 'prepare tincture of acantha x5', 'check tincture of acantha', 'MAKE flask',
     'forage acantha leaf x5', 'clean', 'cleanup'].each do |typed|
      it "does not apply to ;blackarts #{typed}" do
        run_as(typed)
        expect(ns::Util.skip_alchemy?).to be(false)
      end
    end

    ['', 'buy', 'suggest', 'setup', 'load', 'remove alchemy'].each do |typed|
      it "applies to ;blackarts #{typed}".strip do
        run_as(typed)
        expect(ns::Util.skip_alchemy?).to be(true)
      end

      it "leaves ;blackarts #{typed}".strip + ' alone when the setting is off' do
        settings[:no_alchemy] = false
        run_as(typed)
        expect(ns::Util.skip_alchemy?).to be(false)
      end
    end
  end

  describe 'finding the containers and the cauldron at startup' do
    it 'finds them for ;blackarts make' do
      run_as('make flask of pure water')
      ns::Util.set_variables
      expect(loaded_sacks.keys).to contain_exactly('default', 'reagent', 'herb', 'cauldron')
      expect(loaded_sacks['cauldron']).to be(cauldron)
    end

    it 'finds them for ;blackarts make when reagent buying is on too' do
      settings[:buy_reagents] = true
      run_as('make flask of pure water')
      ns::Util.set_variables
      expect(loaded_sacks['cauldron']).to be(cauldron)
    end

    ['clean', 'forage acantha leaf x5'].each do |typed|
      it "finds the containers but not the cauldron for ;blackarts #{typed}" do
        run_as(typed)
        ns::Util.set_variables(false)
        expect(loaded_sacks.keys).to contain_exactly('default', 'reagent', 'herb')
      end
    end

    it 'still skips both for a guild task run' do
      run_as('')
      ns::Util.set_variables
      expect(loaded_sacks).to be_empty
      expect(ns.sent).to be_empty
    end

    it 'still skips the cauldron for a guild task run that buys reagents' do
      settings[:buy_reagents] = true
      run_as('')
      ns::Util.set_variables
      expect(loaded_sacks.keys).to contain_exactly('default', 'reagent', 'herb')
    end
  end

  describe 'dropping and picking up the cauldron' do
    before { loaded_sacks.merge!('reagent' => satchel, 'cauldron' => cauldron) }

    it 'drops the cauldron for ;blackarts make' do
      run_as('make flask of pure water')
      ns::Guild.drop_cauldron
      expect(ns.sent).to include('drop cauldron')
      expect(ns::BlackArts.data.cauldron).to be(cauldron)
    end

    it 'drops the cauldron for ;blackarts prepare' do
      run_as('prepare tincture of acantha')
      ns::Guild.drop_cauldron
      expect(ns.sent).to include('drop cauldron')
    end

    it 'picks the cauldron back up for ;blackarts make' do
      satchel.contents.delete(cauldron)
      ns::BlackArts.data.cauldron = cauldron
      run_as('make flask of pure water')
      ns::Guild.get_cauldron
      expect(ns.stored).to eq([%w[satchel cauldron]])
      expect(ns::BlackArts.data.cauldron).to be_nil
    end

    [true, false].each do |no_alchemy|
      it "picks nothing up for ;blackarts clean when no cauldron was looked for (No Alchemy #{no_alchemy ? 'on' : 'off'}, reagent buying on)" do
        settings[:no_alchemy] = no_alchemy
        settings[:buy_reagents] = true
        loaded_sacks.delete('cauldron')
        run_as('clean')
        expect { ns::Guild.get_cauldron }.not_to raise_error
        expect(ns.stored).to be_empty
        expect(ns.sent).to be_empty
      end
    end

    it 'still leaves the cauldron alone on a guild task run' do
      satchel.contents.delete(cauldron)
      run_as('')
      ns::Guild.drop_cauldron
      ns::Guild.get_cauldron
      expect(ns.sent).to be_empty
      expect(ns.stored).to be_empty
    end

    it 'drops the cauldron on a guild task run when the setting is off' do
      settings[:no_alchemy] = false
      run_as('')
      ns::Guild.drop_cauldron
      expect(ns.sent).to include('drop cauldron')
    end
  end
end
