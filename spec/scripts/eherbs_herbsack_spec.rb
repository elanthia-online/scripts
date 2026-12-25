# frozen_string_literal: true

require_relative '../spec_helper'

# Spec for how eherbs.lic turns a typed container name into a worn container.
# ";eherbs set herbsack" and the lookups eherbs does when it runs used to match
# by different rules (issue #2642), so a setting accepted for one container could
# pick another at run time, or none. eherbs.lic can't be required standalone, so
# the real method bodies are extracted and evaluated against stubs. The container
# pairs are the ones listed in the issue. Nothing here was captured from the game.
module EherbsHerbsackSpec
  SOURCE_PATH = find_lic_source('eherbs.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)

  UTILITY_SRC = %w[match_herbsack find_herbsack settings_herbsack].map { |name| extract_lic_method(SOURCE, name, source_path: SOURCE_PATH) }.join("\n")
  INVENTORY_SRC = extract_lic_method(SOURCE, 'herb_container_contents_load', source_path: SOURCE_PATH)

  class Exited < StandardError; end

  module Harness
    UserVars = LichStub::UserVars

    class << self
      attr_accessor :inv, :room, :said
    end

    class GameObj
      attr_reader :id, :noun, :name, :contents

      def initialize(id, noun, name)
        @id = id
        @noun = noun
        @name = name
        @contents = []
      end

      def self.inv = Harness.inv
      def self.room_desc = Harness.room
      def self.loot = []
    end

    module Script
      def self.current = Struct.new(:name).new('eherbs')
    end

    # What every extracted method may call on itself.
    module Game
      def echo(msg) = Harness.said << msg
      def _respond(msg) = Harness.said << msg
      def exit = raise(Exited)
    end

    module EHerbs
      def self.data = (@data ||= {})

      module Msg
        def self.debug_msg(_msg) = nil
        def self.monsterbold(msg) = msg
      end
    end

    module_eval <<~RUBY, __FILE__, __LINE__ + 1
      module EHerbs
        module Utility
          extend Game
          def self.determine_survival_kit(_sack) = nil
          #{UTILITY_SRC}
        end

        module Inventory
          extend Game
          def self.open_single_container(_sack) = nil
          #{INVENTORY_SRC}
        end
      end
    RUBY
  end

  # The inventories and settings from the issue's table: each setting is one that
  # ";eherbs set herbsack" accepts as matching exactly one container.
  CASES = [
    { inv: [['hip-satchel', 'leather hip-satchel'], ['satchel', 'canvas satchel']], setting: 'satchel', want: 'canvas satchel' },
    { inv: [['satchel', 'Canvas satchel']], setting: 'canvas satchel', want: 'Canvas satchel' },
    { inv: [['satchel', 'dark canvas herb satchel']], setting: 'canvas satchel', want: 'dark canvas herb satchel' },
    { inv: [['kit', 'survival kit (large)']], setting: 'survival kit (large)', want: 'survival kit (large)' },
    { inv: [['kit', 'kit (large']], setting: 'kit (large', want: 'kit (large' }
  ].freeze
end

RSpec.describe 'eherbs.lic herb container lookup' do
  let(:harness) { EherbsHerbsackSpec::Harness }
  let(:utility) { harness::EHerbs::Utility }
  let(:inventory) { harness::EHerbs::Inventory }
  let(:data) { harness::EHerbs.data }

  before do
    LichStub.reset_all!
    harness.inv = []
    harness.room = []
    harness.said = []
    data.clear
    data[:survival_kit] = false
    data[:drinkable] = /potion/
  end

  def wear(pairs)
    harness.inv = pairs.each_with_index.map { |(noun, name), i| harness::GameObj.new((100 + i).to_s, noun, name) }
  end

  EherbsHerbsackSpec::CASES.each do |row|
    context "wearing #{row[:inv].map(&:last).join(', ')} with the herbsack set to \"#{row[:setting]}\"" do
      before { wear(row[:inv]) }

      it "set herbsack accepts it" do
        utility.settings_herbsack(['', 'set', 'herbsack', *row[:setting].split(' ')])
        expect(harness::UserVars.herbsack).to eq(row[:setting])
      end

      it "uses the #{row[:want]} when eherbs runs" do
        data[:herb_container] = row[:setting]
        expect(utility.find_herbsack.name).to eq(row[:want])
        expect(data[:herb_sack].name).to eq(row[:want])
      end

      it "uses the #{row[:want]} when the name is given on the command line" do
        inventory.herb_container_contents_load(row[:setting])
        expect(data[:herb_sack].name).to eq(row[:want])
      end
    end
  end

  describe 'set herbsack' do
    it 'accepts words that carry punctuation' do
      wear([['pack', 'small, battered leather pack']])
      utility.settings_herbsack(%w[x set herbsack small, battered])
      expect(harness::UserVars.herbsack).to eq('small, battered')
    end

    it 'refuses a name two containers match, and saves nothing' do
      wear([['cloak', 'grey cloak'], ['cloak', 'blue cloak']])
      utility.settings_herbsack(%w[cloak set herbsack cloak])
      expect(harness.said.last).to include('multiple containers')
      expect(harness::UserVars.herbsack).to be_nil
    end

    it 'refuses a name nothing matches' do
      wear([['cloak', 'grey cloak']])
      utility.settings_herbsack(%w[sack set herbsack sack])
      expect(harness.said.last).to include('failed to find a container')
      expect(harness::UserVars.herbsack).to be_nil
    end

    it 'refuses the start of a word, which eherbs has never found when it runs' do
      wear([['backpack', 'leather backpack']])
      utility.settings_herbsack(%w[back set herbsack back])
      expect(harness.said.last).to include('failed to find a container')
    end
  end

  describe 'when eherbs runs' do
    it 'still finds a setting whose words carry punctuation' do
      wear([['pack', 'small, battered leather pack']])
      data[:herb_container] = 'small, battered'
      expect(utility.find_herbsack.name).to eq('small, battered leather pack')
    end

    it 'still refuses the start of a word next to punctuation' do
      wear([['backpack', 'small, battered leather backpack']])
      data[:herb_container] = 'battered, back'
      expect { utility.find_herbsack }.to raise_error(EherbsHerbsackSpec::Exited)
    end

    it 'still finds a setting that is one word from the middle of the name' do
      wear([['pouch', 'small herb pouch']])
      data[:herb_container] = 'herb'
      expect(utility.find_herbsack.name).to eq('small herb pouch')
    end

    it 'takes the first container worn when a second one now matches too' do
      wear([['cloak', 'grey cloak'], ['cloak', 'blue cloak']])
      data[:herb_container] = 'cloak'
      expect(utility.find_herbsack.name).to eq('grey cloak')
    end

    it 'says so and stops when nothing worn matches' do
      wear([['cloak', 'grey cloak']])
      data[:herb_container] = 'satchel'
      expect { utility.find_herbsack }.to raise_error(EherbsHerbsackSpec::Exited)
      expect(harness.said.last).to include('unable to find container "satchel"')
    end
  end

  describe 'a container named on the command line' do
    it 'is looked for in the room when nothing worn has that word' do
      wear([['cloak', 'chestnut cloak']])
      expect { inventory.herb_container_contents_load('chest') }.to raise_error(EherbsHerbsackSpec::Exited)
      expect(harness.said.last).to include('Not able to find a chest')
      expect(data[:herb_sack]).to be_nil
    end

    it 'matches a worn container whatever the capitals' do
      wear([['satchel', 'Canvas satchel']])
      inventory.herb_container_contents_load('SATCHEL')
      expect(data[:herb_sack].name).to eq('Canvas satchel')
    end
  end
end
