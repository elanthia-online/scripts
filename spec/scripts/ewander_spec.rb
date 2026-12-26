# frozen_string_literal: true

# Spec for ewander.lic's --compass option: which map exits count as compass
# moves, which exit the standard mover picks, and how the arguments are read.

require_relative '../spec_helper'

module EwanderSpec
  SOURCE_PATH = find_lic_source('ewander.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(SOURCE, /^module EWander\n.*?^end\n/m, label: 'module EWander', source_path: SOURCE_PATH)

  # EWander's constant lookups resolve here first, so nothing is defined at top level.
  module Harness
    # Stands in for Lich's StringProc: callable, with its source in _dump.
    MapProc = Struct.new(:_dump) do
      def call = Harness.calls << _dump
    end

    RoomStub = Struct.new(:wayto, :timeto, :id)

    module Room
      class << self
        attr_accessor :current
      end
    end

    module CharSettings
      def self.store = (@store ||= {})
      def self.[](key) = store[key]

      def self.[]=(key, value)
        store[key] = value
      end
    end

    def self.calls = (@calls ||= [])

    module_eval(MODULE_SRC, SOURCE_PATH)
  end

  Movement = Harness::EWander::Movement
  CLI = Harness::EWander::CLI
  Loops = Harness::EWander::Loops
end

RSpec.describe 'ewander.lic --compass' do
  def map_proc(source) = EwanderSpec::Harness::MapProc.new(source)

  describe 'Movement.compass_move?' do
    subject(:movement) { EwanderSpec::Movement }

    %w[north south east west northeast northwest southeast southwest up down out ne sw u].each do |dir|
      it "accepts #{dir}" do
        expect(movement.compass_move?(dir)).to be(true)
      end
    end

    ['go lift', 'go door', 'climb ladder', 'go north', 'swim north'].each do |way|
      it "rejects #{way}" do
        expect(movement.compass_move?(way)).to be(false)
      end
    end

    [
      "move 'north'; waitrt?",
      'move("out")',
      "fput 'kneel' unless kneeling?; move 'east'",
      "haste.cast if haste.affordable?; fput 'west'",
      "sleep 0.2; echo 'trying not to slip...'; move 'southwest'"
    ].each do |source|
      it "accepts the map proc #{source}" do
        expect(movement.compass_move?(map_proc(source))).to be(true)
      end
    end

    [
      "move 'go gate'; move 'north'",
      "if checkspell(112) then move 'north' else move 'swim north' end",
      "dirs = ['north']; move dirs[0]; move 'north'",
      "waitfor \"the cab grinds to a clunky halt\"; move('out');",
      "while line = get;if line=~ /ashore!/;fput 'out';break;end;end",
      "disk = Spell[511]; wait_until { disk.affordable? }; disk.cast; move 'up'",
      "fput 'stand'",
      'true'
    ].each do |source|
      it "rejects the map proc #{source}" do
        expect(movement.compass_move?(map_proc(source))).to be(false)
      end
    end

    it 'rejects a plain Proc, whose source cannot be read' do
      expect(movement.compass_move?(proc {})).to be(false)
    end
  end

  describe 'Movement.wander!' do
    subject(:movement) { EwanderSpec::Movement }

    let(:moves) { [] }
    let(:echoes) { [] }

    before do
      movement.wander_rooms.clear
      EwanderSpec::Harness.calls.clear
      EwanderSpec::Harness::CharSettings.store.clear
      movement.clear_stuck
      sent = moves
      said = echoes
      allow(movement).to receive(:checkroom).and_return('[Skyship, Cages]')
      allow(movement).to receive(:wait_while)
      allow(movement).to receive(:sleep)
      allow(movement).to receive(:move) { |dir| sent << dir }
      allow(movement).to receive(:echo) { |text| said << text }
    end

    def stand_in(wayto, id: 100)
      EwanderSpec::Harness::Room.current = EwanderSpec::Harness::RoomStub.new(wayto, {}, id)
    end

    it 'never takes the elevator with compass on' do
      stand_in({ '1' => 'go lift', '2' => 'north', '3' => 'out' })
      20.times { movement.wander!(compass: true) }
      expect(moves.uniq).to contain_exactly('north', 'out')
    end

    it 'still takes the elevator without it' do
      stand_in({ '1' => 'go lift', '2' => 'north' })
      2.times { movement.wander! }
      expect(moves).to contain_exactly('go lift', 'north')
    end

    it 'runs a compass exit that is a map proc' do
      stand_in({ '1' => 'go lift', '2' => map_proc("move 'north'; waitrt?") })
      movement.wander!(compass: true)
      expect(EwanderSpec::Harness.calls).to eq(["move 'north'; waitrt?"])
    end

    it 'still honours boundaries' do
      EwanderSpec::Harness::CharSettings['boundary'] = ['2']
      stand_in({ '2' => 'north', '3' => 'south' })
      3.times { movement.wander!(compass: true) }
      expect(moves.uniq).to eq(['south'])
    end

    it 'stays put when there is no compass exit, and says so once' do
      stand_in({ '1' => 'go lift' })
      3.times { movement.wander!(compass: true) }
      expect(moves).to be_empty
      expect(echoes).to contain_exactly(/no usable exit from room 100/)
    end

    it 'says so when every exit is a boundary' do
      EwanderSpec::Harness::CharSettings['boundary'] = ['1']
      stand_in({ '1' => 'north' })
      movement.wander!
      expect(echoes).to contain_exactly(/no usable exit from room 100/)
    end

    it 'says so again for another room, and after moving on and coming back' do
      [[100, 'go lift'], [200, 'go lift'], [300, 'north'], [200, 'go lift']].each do |id, way|
        stand_in({ '1' => way }, id: id)
        movement.wander!(compass: true)
      end
      expect(echoes.map { |text| text[/room (\d+)/, 1] }).to eq(%w[100 200 200])
    end
  end

  describe 'CLI.run' do
    def run(*args)
      EwanderSpec::CLI.run(Struct.new(:vars).new(args.empty? ? [] : [args.join(' '), *args]))
    end

    before do
      allow(EwanderSpec::Loops).to receive(:wander_any_target)
      allow(EwanderSpec::Loops).to receive(:wander_named_targets)
    end

    it 'leaves compass off by default' do
      run
      expect(EwanderSpec::Loops).to have_received(:wander_any_target).with(compass: false)
      run('kobold', 'rat')
      expect(EwanderSpec::Loops).to have_received(:wander_named_targets).with(%w[kobold rat], compass: false)
    end

    it 'turns compass on for any targetable npc' do
      run('--compass')
      expect(EwanderSpec::Loops).to have_received(:wander_any_target).with(compass: true)
    end

    [%w[--compass kobold rat], %w[kobold --compass rat], %w[kobold rat --COMPASS]].each do |args|
      it "keeps the names and their order in #{args.join(' ')}" do
        run(*args)
        expect(EwanderSpec::Loops).to have_received(:wander_named_targets).with(%w[kobold rat], compass: true)
      end
    end
  end
end
