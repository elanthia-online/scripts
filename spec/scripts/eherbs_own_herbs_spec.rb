# frozen_string_literal: true

require_relative '../spec_helper'
require 'timeout'

# Spec for ";eherbs in <container>" when that container lacks a herb (issue
# #1660): eherbs went straight to the herbalist, although the herbsack held the
# herb. eherbs.lic can't be required standalone, so the real method bodies are
# extracted and run against a small model of the game: containers holding herbs,
# two hands, and the commands eherbs sends moving herbs between them. The game
# text in the model is shaped to fit the script's own patterns; nothing here was
# captured from the game.
module EherbsOwnHerbsSpec
  SOURCE_PATH = find_lic_source('eherbs.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)

  ACTIONS_SRC = %w[use_herbs find_herb track_missing].map { |name| extract_lic_method(SOURCE, name, source_path: SOURCE_PATH) }.join("\n")
  INVENTORY_SRC = %w[herb_container_contents_load stow_herb drag_to_hand drag_to_container own_herbs find_own_herb own_kit? stow_place survival_contents].map { |name| extract_lic_method(SOURCE, name, source_path: SOURCE_PATH) }.join("\n")
  KIT_SRC = extract_lic_method(SOURCE, 'determine_survival_kit', source_path: SOURCE_PATH)
  CLOSE_SRC = extract_from_source(SOURCE, /^  dothistimeout "close .*\n(?:  dothistimeout "close .*\n)*(?=  Actions\.deposit if)/, label: 'closing lines', source_path: SOURCE_PATH)

  HERBS = [
    { name: 'some acantha leaf', short_name: 'acantha leaf', type: 'blood' },
    { name: 'some wolifrew lichen', short_name: 'wolifrew lichen', type: 'minor nerve wound' },
    { name: 'some ambrominas leaf', short_name: 'ambrominas leaf', type: 'minor limb wound' }
  ].freeze

  class Exited < StandardError; end

  module Harness
    class << self
      attr_accessor :things, :worn, :room, :needs, :sent, :trips, :bought, :said, :closed_sacks, :kits
    end

    # A herb or a container. `at` is where it is: a container's id, :right, :left, or :eaten.
    class GameObj
      attr_reader :id, :noun, :name
      attr_accessor :at

      def initialize(id, noun, name, at = nil)
        @id = id
        @noun = noun
        @name = name
        @at = at
      end

      def type = 'herb'
      def to_s = noun
      def contents = Harness.things.select { |thing| thing.at == id }

      def self.inv = Harness.worn
      def self.room_desc = Harness.room
      def self.loot = []
      def self.right_hand = Harness.hand(:right)
      def self.left_hand = Harness.hand(:left)
      def self.new_inv(id, _noun, _name, _container) = Harness.things.find { |thing| thing.id == id }
      def self.[](id) = (Harness.room + Harness.worn).find { |obj| obj.id == id }
    end

    EMPTY_HAND = GameObj.new(nil, nil, 'Empty')

    def self.hand(side) = things.find { |thing| thing.at == side } || EMPTY_HAND

    def self.put(noun, name, at)
      thing = GameObj.new((things.size + 1).to_s, noun, name, at)
      things << thing
      thing
    end

    # The game's side of every command the extracted methods send.
    def self.game(command)
      sent << command
      case command
      when /^look (in|on) #(\d+)$/
        sack = (room + worn).find { |obj| obj.id == Regexp.last_match(2) }
        link = %(<a exist="#{sack.id}" noun="#{sack.noun}">#{sack.name}</a>)
        if kits.key?(sack.id)
          doses = things.select { |thing| thing.at == "dose:#{sack.id}" }.map { |herb| %( <a exist="#{herb.id}" noun="#{herb.noun}">#{herb.name}</a> (5)) }
          %(In the #{link}: The #{link} contains DOSEs of:#{doses.join(',')}.)
        else
          links = sack.contents.map { |herb| %(<a exist="#{herb.id}" noun="#{herb.noun}">#{herb.name}</a>) }
          %(#{Regexp.last_match(1).capitalize} the #{link} you see #{links.join(', ')}.)
        end
      when /^analyze #(\d+)$/
        kits.fetch(Regexp.last_match(1), 'You analyze it and learn nothing of note.')
      when /^_drag #(\d+) (right|left)$/
        things.find { |thing| thing.id == Regexp.last_match(1) }.at = Regexp.last_match(2).to_sym
        'You pick up the herb.'
      when /^put #(\d+) (in|on) #(\d+)$/
        things.find { |thing| thing.id == Regexp.last_match(1) }.at = Regexp.last_match(3)
        'You put the herb away.'
      when /^(?:eat|drink) (my )?(\S+)$/
        held = %i[right left].map { |side| hand(side) }.find { |thing| thing.noun == Regexp.last_match(2) }
        herb = held || (things.find { |thing| thing.noun == Regexp.last_match(2) && room.any? { |obj| obj.id == thing.at } } unless Regexp.last_match(1))
        needs.delete(HERBS.find { |known| known[:name] == herb.name }[:type])
        'You take a bite.'
      end
    end

    module Wounds
      def self.leftArm = 0
      def self.rightArm = 0
    end

    module Char
      def self.health = 100
      def self.max_health = 100
    end

    # What every extracted method may call on itself.
    module Game
      def fput(command) = Harness.game(command)
      def dothistimeout(command, _seconds, _pattern) = Harness.game(command)
      def respond(msg = '') = Harness.said << msg
      def _respond(msg = '') = Harness.said << msg
      def checkright = !Harness.hand(:right).id.nil?
      def checkleft = !Harness.hand(:left).id.nil?
      def exit = raise(Exited)
    end

    module EHerbs
      def self.data = (@data ||= {})
      def self.known_herbs = HERBS

      class << self
        attr_accessor :survival_kit, :min_stock_doses

        def default_stock_doses = { 'blood' => 10 }
      end

      module Msg
        def self.monsterbold(msg) = msg
        def self.debug_msg(_msg) = nil
      end

      module Utility
        # The next wound to treat, leaving out the ones eherbs gave up on for want of a herb.
        def self.next_herb_type
          gave_up = { 'blood' => /blood/, 'nerves' => /nerve/, 'limbs' => /limb/ }.values_at(*EHerbs.data[:skippable]).compact
          Harness.needs.find { |type| gave_up.none? { |area| type =~ area } }
        end

        def self.go2(place) = Harness.trips << place
        def self.get_res(command, _pattern) = Harness.game(command)
        def self.get_lines(command, _pattern) = [Harness.game(command)]
        def self.wait_rt = nil
        def self.check_silver = 5000
      end
    end

    module_eval <<~RUBY, __FILE__, __LINE__ + 1
      module EHerbs
        module Actions
          extend Game
          def self.cast_spells = nil
          def self.withdraw = nil

          # The herbalist hands over a herb of the wanted type.
          def self.buy_herb(herb_type)
            Harness.bought << herb_type
            Harness.put('herb', HERBS.find { |known| known[:type] == herb_type }[:name], :right)
          end
          #{ACTIONS_SRC}
        end

        module Utility
          #{KIT_SRC}
        end

        module Inventory
          extend Game
          def self.free_hand = nil

          # A closed herbsack is opened, and flagged to be closed again afterwards.
          def self.open_single_container(sack)
            EHerbs.data[:close_herbsack] = true if Harness.closed_sacks.delete(sack.id)
          end
          #{INVENTORY_SRC}
        end

        # The script's own closing lines, as the end of a run.
        module Cleanup
          extend Game
          def self.run
            #{CLOSE_SRC}
          end
        end
      end
    RUBY
  end
end

RSpec.describe 'eherbs.lic healing from a container named on the command line' do
  let(:harness) { EherbsOwnHerbsSpec::Harness }
  let(:data) { harness::EHerbs.data }
  let(:bin) { harness::GameObj.new('900', 'bin', 'stone bin') }
  let(:cloak) { harness::GameObj.new('800', 'cloak', 'grey cloak') }

  # A wound the model never heals would keep the script's loop going for good.
  around { |example| Timeout.timeout(10) { example.run } }

  before do
    harness.things = []
    harness.worn = [cloak]
    harness.room = [bin]
    harness.needs = []
    harness.sent = []
    harness.trips = []
    harness.bought = []
    harness.said = []
    harness.closed_sacks = []
    harness.kits = {}
    harness::EHerbs.survival_kit = nil
    harness::EHerbs.min_stock_doses = {}
    data.clear
    data.merge!(buy_missing: true, blood_only: false, herb_container: 'cloak', herb_sack: bin, preposition: 'in',
                return_to_stow: true, start_room: Struct.new(:id).new(228), used_herbs: [], skippable: [],
                drinkable: /\b(?:potion|tea|elixir|brew|tincture|ale|soup|porter)\b/i, no_get: false,
                survival_kit: false, use_potions: false, use_yaba: false, silvers: 5000, close_herbsack: false)
  end

  # ";eherbs in bin" from the point the wounds are known to the end of the run.
  def heal
    harness::EHerbs::Actions.use_herbs
    harness::EHerbs::Inventory.stow_herb
    harness::EHerbs::Cleanup.run
  end

  context 'when the bin lacks the herb and the herbsack has it' do
    let!(:lichen) { harness.put('lichen', 'some wolifrew lichen', bin.id) }
    let!(:leaf) { harness.put('leaf', 'some acantha leaf', cloak.id) }

    before { harness.needs = ['blood'] }

    it 'uses the herb from the herbsack instead of buying one' do
      heal
      expect(harness.needs).to be_empty
      expect(harness.bought).to be_empty
      expect(harness.trips).not_to include('herbalist')
      expect(harness.sent).to include("_drag ##{leaf.id} right", 'eat my leaf')
    end

    it 'puts what is left back in the herbsack, not in the bin' do
      heal
      expect(leaf.at).to eq(cloak.id)
      expect(harness.sent).to include("put ##{leaf.id} in ##{cloak.id}")
    end

    it 'keeps the bin as the container in use' do
      heal
      expect(data[:herb_sack]).to equal(bin)
      expect(data[:preposition]).to eq('in')
    end

    it 'still eats its own herb from the hand under --no-get' do
      data[:no_get] = true
      heal
      expect(harness.sent).to include("_drag ##{leaf.id} right", 'eat my leaf')
      expect(leaf.at).to eq(cloak.id)
    end

    it 'closes a herbsack it had to open, and leaves the bin alone' do
      harness.closed_sacks = [cloak.id]
      heal
      expect(harness.sent).to include("close ##{cloak.id}")
      expect(harness.sent).not_to include("close ##{bin.id}")
    end

    it 'does not touch the herbsack when buying missing herbs is off' do
      data[:buy_missing] = false
      heal
      expect(leaf.at).to eq(cloak.id)
      expect(harness.sent.grep(/_drag/)).to be_empty
      expect(harness.said.join).to include('Missing herb for blood')
    end

    it 'buys as before when the herbsack is not set' do
      data[:herb_container] = nil
      heal
      expect(harness.bought).to eq(['blood'])
      expect(leaf.at).to eq(cloak.id)
    end

    it 'buys as before when the herbsack is not worn' do
      data[:herb_container] = 'satchel'
      heal
      expect(harness.bought).to eq(['blood'])
    end

    it 'buys as before when the herbsack setting cannot be read as a pattern' do
      data[:herb_container] = 'kit (large'
      heal
      expect(harness.bought).to eq(['blood'])
    end
  end

  context 'when the bin has one herb and the herbsack the other' do
    let!(:lichen) { harness.put('lichen', 'some wolifrew lichen', bin.id) }
    let!(:leaf) { harness.put('leaf', 'some acantha leaf', cloak.id) }

    it 'takes each from where it is and puts each back where it came from' do
      harness.needs = ['minor nerve wound', 'blood']
      heal
      expect(harness.needs).to be_empty
      expect(harness.bought).to be_empty
      expect(lichen.at).to eq(bin.id)
      expect(leaf.at).to eq(cloak.id)
    end

    it 'does the same when the herbsack herb is needed first' do
      harness.needs = ['blood', 'minor nerve wound']
      heal
      expect(harness.needs).to be_empty
      expect(harness.bought).to be_empty
      expect(lichen.at).to eq(bin.id)
      expect(leaf.at).to eq(cloak.id)
    end

    it 'takes the bin herb, not the herbsack one, when both have it' do
      spare = harness.put('lichen', 'some wolifrew lichen', cloak.id)
      harness.needs = ['minor nerve wound']
      heal
      expect(harness.sent).to include("_drag ##{lichen.id} right")
      expect(harness.sent).not_to include("_drag ##{spare.id} right")
    end
  end

  context 'when the container named is worn too' do
    let(:backpack) { harness::GameObj.new('600', 'backpack', 'leather backpack') }
    let!(:lichen) { harness.put('lichen', 'some wolifrew lichen', backpack.id) }
    let!(:leaf) { harness.put('leaf', 'some acantha leaf', cloak.id) }

    before do
      harness.worn = [cloak, backpack]
      data[:herb_sack] = backpack
      data[:return_to_stow] = false
      harness.needs = ['blood']
    end

    { 'both' => %w[800 600], 'only the herbsack' => %w[800], 'only the named container' => %w[600], 'neither' => [] }.each do |which, closed|
      it "closes #{which} when it had to open #{which}" do
        harness.closed_sacks = closed.dup
        heal
        expect(harness.bought).to be_empty
        expect(harness.sent.grep(/^close/)).to match_array(closed.map { |id| "close ##{id}" })
      end
    end
  end

  context 'when the herbsack is a survival kit and no kit check has run yet' do
    let(:kit) { harness::GameObj.new('700', 'kit', 'survival kit') }
    let(:backpack) { harness::GameObj.new('600', 'backpack', 'leather backpack') }
    let!(:dose) { harness.put('leaf', 'some acantha leaf', "dose:#{kit.id}") }

    before do
      harness.kits[kit.id] = "You analyze the kit. It is a Survivalist's Kit, which is a specialized container. Capacity: 3/5 doses. It has the Liquid Extractor unlock."
      data.merge!(herb_container: 'kit', survival_kit: nil, stock: '50', min_stock_doses: { 'blood' => 10 })
      harness::EHerbs.min_stock_doses = { 'blood' => 10 }
      harness.needs = ['blood']
    end

    context 'with a worn container that is not a kit named on the command line' do
      before do
        harness.worn = [kit, backpack]
        data[:herb_sack] = backpack
        data[:return_to_stow] = false
      end

      it 'uses the dose from the kit instead of buying' do
        heal
        expect(harness.needs).to be_empty
        expect(harness.bought).to be_empty
        expect(harness.sent).to include("_drag ##{dose.id} right")
      end

      it 'keeps what it learned about the named container' do
        heal
        expect(data[:survival_kit]).to be(false)
        expect(data[:distiller]).to be(false)
        expect(data[:herb_sack]).to equal(backpack)
      end

      it 'asks the kit what it is once, however many herbs are missing' do
        harness.needs = ['blood', 'minor nerve wound', 'minor limb wound']
        heal
        expect(harness.sent.count("analyze ##{kit.id}")).to eq(1)
        expect(harness.bought).to eq(['minor nerve wound', 'minor limb wound'])
      end
    end

    context 'with the bin named on the command line' do
      before { harness.worn = [kit] }

      it 'uses the dose from the kit instead of buying' do
        heal
        expect(harness.needs).to be_empty
        expect(harness.bought).to be_empty
      end

      it 'leaves the kit, distiller and stock settings as they were, so the bin is not treated as a kit afterwards' do
        heal
        expect(data[:survival_kit]).to be_nil
        expect(data[:distiller]).to be_nil
        expect(data[:min_stock_doses]).to eq('blood' => 10)
        expect(harness::EHerbs.survival_kit).to be_nil
        expect(data[:herb_sack]).to equal(bin)
      end
    end
  end

  context 'when neither the bin nor the herbsack has the herb' do
    before do
      harness.put('lichen', 'some wolifrew lichen', bin.id)
      harness.put('lichen', 'some wolifrew lichen', cloak.id)
      harness.needs = ['blood']
    end

    it 'buys it' do
      heal
      expect(harness.trips).to include('herbalist')
      expect(harness.bought).to eq(['blood'])
      expect(harness.needs).to be_empty
    end
  end

  context 'on a plain run from the herbsack' do
    before do
      data[:herb_sack] = cloak
      data[:return_to_stow] = false
      harness.put('lichen', 'some wolifrew lichen', cloak.id)
      harness.needs = ['blood']
    end

    it 'buys a missing herb as before and puts it in the herbsack' do
      heal
      expect(harness.bought).to eq(['blood'])
      expect(harness.things.last.at).to eq(cloak.id)
    end
  end
end
