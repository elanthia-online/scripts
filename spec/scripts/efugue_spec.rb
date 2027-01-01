# Spec for efugue.lic: the game-text patterns against real Fugue Elanthians
# lines (taken from game logs), the POINT flow against a scripted fake game,
# and the walk built from a small fake map.

require_relative '../spec_helper'

module EfugueSpec
  SOURCE_PATH = find_lic_source('efugue.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(SOURCE, /^module FugueElanthians\n.*?^end\n/m, label: 'module FugueElanthians', source_path: SOURCE_PATH)

  # Everything FugueElanthians reaches by constant lookup resolves here first,
  # so no top-level GameObj/Room is defined for other specs to trip on.
  module Harness
    Obj = Struct.new(:id, :noun, :name)

    class StringProc
      def initialize(&block)
        @block = block
      end

      def call = @block.call
    end

    module GameObj
      class << self
        attr_accessor :right_hand, :left_hand, :npcs

        def reset!
          @right_hand = @left_hand = nil
          @npcs = []
        end
      end
    end

    FakeRoom = Struct.new(:id, :title, :wayto)

    module Room
      class << self
        attr_accessor :current_id

        def rooms = (@rooms ||= {})
        def reset! = (@rooms = {})
        def list = rooms.values
        def [](id) = rooms[id.to_i]
        def current = rooms[current_id]

        # @param id [Integer]
        # @param title [String]
        # @param ways [Hash{Integer => String, StringProc}]
        def add(id, title, ways)
          rooms[id] = FakeRoom.new(id, [title], ways.transform_keys(&:to_s))
        end
      end
    end

    module Script
      class << self
        def runs = (@runs ||= [])
        def reset! = (@runs = [])

        def run(name, args)
          runs << [name, args]
          Room.current_id = args.to_i if name == 'go2'
        end
      end
    end

    module Lich
      module Messaging
        class << self
          def output = (@output ||= [])
          def msg(_type, text) = output << text
        end
      end
    end
  end
end

Object.send(:remove_const, :FugueElanthians) if defined?(FugueElanthians)
EfugueSpec::Harness.module_eval(EfugueSpec::MODULE_SRC, EfugueSpec::SOURCE_PATH)

RSpec.describe EfugueSpec::Harness::FugueElanthians do
  harness = EfugueSpec::Harness
  obj = harness::Obj

  # Real lines from game logs.
  found = 'You point at the elf, unsure how to bring peace to the hapless soul.  A gruff male voice emanates within your head, ' \
          'stating, "You stumbled across another unfortunate that could not handle the pressure, I see.  We will send someone to ' \
          'collect him soon.  To care for his needs, of course."'
  lines = {
    found: found,
    four_left: '[You need to find 4 more tormented denizens to receive the daily prize.]',
    one_left: '[You need to find 1 more tormented denizen to receive the daily prize.]',
    prize: %(A gruff male voice echoes in your mind.  "You have alerted us to 5 tormented denizens today.  For your diligence, you've been awarded this prize."  A wax-sealed velvet-lined package pops into your hands.),
    already: 'You have already discovered the kobold and realize you cannot help her further.',
    host: 'You point at a Nyessemian host!',
    # Another player quoting the prize line.
    prize_speech: %(Bob says, "You have alerted us to 5 tormented denizens today.  For your diligence, you've been awarded this prize.")
  }

  # Every kind on the Ring Loop's weathered wooden board (December 2026), plus
  # the despairing, crushed and possessed ones seen in June 2026.
  board = [
    'tormented child', 'tormented villager', 'tormented half-elf', 'tormented dark elf', 'tormented dwarf',
    'tormented giantman', 'tormented sylvankind', 'tormented half-krolvin', 'tormented erithian', 'tormented aelotoi',
    'tormented shopkeeper', 'tormented constable', 'tormented knight', 'tormented priest', 'tyrannized mage',
    'tyrannized kobold', 'tyrannized krolvin', 'tyrannized pirate', 'hopeless emperor', 'hopeless cryptkeeper',
    'despairing empress', 'crushed magnate', 'possessed outlander'
  ]

  describe 'game text' do
    it 'matches every denizen kind and nothing else in Nyessem' do
      board.each { |name| expect(name).to match(described_class::DENIZEN) }
      ['Nyessemian host', 'Maivaldius family retainer', 'robe-clad boy', 'Pickasso disk'].each do |name|
        expect(name).not_to match(described_class::DENIZEN)
      end
    end

    it 'reads the POINT replies' do
      expect(lines[:found]).to match(described_class::FOUND)
      expect(lines[:four_left][described_class::REMAINING, :left]).to eq('4')
      expect(lines[:one_left][described_class::REMAINING, :left]).to eq('1')
      expect(lines[:prize]).to match(described_class::PRIZE)
      expect(lines[:already]).to match(described_class::ALREADY)
      expect(lines[:host]).to match(described_class::NOT_ONE)
      [:found, :already, :host].each { |key| expect(lines[key]).to match(described_class::POINT_RESPONSE) }
      expect(lines[:found]).not_to match(described_class::NOT_ONE)
      expect(lines[:prize_speech]).not_to match(described_class::PRIZE)
    end
  end

  # A scripted game: each POINT gets the next queued reply (nil when it
  # doesn't match the pattern, as a timeout), and get? hands out the lines
  # that follow it.
  let(:sent) { [] }
  let(:replies) { [] }
  let(:stream) { [] }

  before do
    harness::GameObj.reset!
    harness::Room.reset!
    harness::Script.reset!
    harness::Lich::Messaging.output.clear
    described_class.instance_variable_set(:@pointed, {})
    described_class.instance_variable_set(:@found, 0)
    described_class.instance_variable_set(:@uncounted, 0)
    described_class.instance_variable_set(:@grounds, nil)

    game = self
    described_class.define_singleton_method(:dothistimeout) do |command, _timeout, pattern|
      game.sent << command
      reply = game.replies.shift
      reply.is_a?(String) && reply.match?(pattern) ? reply : nil
    end
    described_class.define_singleton_method(:get?) { game.stream.shift }
    described_class.define_singleton_method(:pause) { |_seconds = nil| nil }
    described_class.define_singleton_method(:waitrt?) { nil }
    described_class.define_singleton_method(:move) do |way|
      game.sent << way
      harness::Room.current_id = harness::Room.current.wayto.find { |_, w| w == way }&.first.to_i
    end
  end

  describe '.point_at' do
    let(:elf) { obj.new('120736370', 'elf', 'tormented elf') }

    # An uncounted point waits out the result timeout; keep that short here.
    before { stub_const('EfugueSpec::Harness::FugueElanthians::RESULT_SECONDS', 0.05) }

    it 'counts a denizen when the countdown follows' do
      replies << lines[:found]
      stream << lines[:four_left]
      expect(described_class.point_at(elf)).to be_nil
      expect(sent).to eq(['point #120736370'])
      expect(described_class.instance_variable_get(:@found)).to eq(1)
      expect(described_class.instance_variable_get(:@uncounted)).to eq(0)
    end

    it 'stops on the prize' do
      replies << lines[:found]
      stream << lines[:prize]
      expect(described_class.point_at(elf)).to eq(:done)
    end

    it 'skips the lines in between to find the countdown' do
      replies << lines[:found]
      stream.push('A tormented elf continues to stir and tremble.', lines[:one_left])
      expect(described_class.point_at(elf)).to be_nil
      expect(described_class.instance_variable_get(:@uncounted)).to eq(0)
    end

    it 'moves straight on from one already found, without counting it either way' do
      replies << lines[:already]
      expect(described_class.point_at(elf)).to be_nil
      expect(described_class.instance_variable_get(:@found)).to eq(0)
      expect(described_class.instance_variable_get(:@uncounted)).to eq(0)
    end

    it 'never points at the same one twice' do
      harness::GameObj.npcs = [elf, obj.new('9', 'host', 'Nyessemian host')]
      expect(described_class.denizens).to eq([elf])
      replies << lines[:found]
      stream << lines[:four_left]
      described_class.point_at(elf)
      expect(described_class.denizens).to be_empty
    end

    it "doesn't stop on another player quoting the prize line" do
      replies << lines[:found]
      stream.push(lines[:prize_speech], lines[:four_left])
      expect(described_class.point_at(elf)).to be_nil
      expect(described_class.instance_variable_get(:@found)).to eq(1)
    end

    it 'counts a point with no reply toward giving up, so a day already done stops' do
      npcs = (1..3).map { |n| obj.new(n.to_s, 'elf', 'tormented elf') }
      expect(npcs.map { |npc| described_class.point_at(npc) }).to eq([nil, nil, :done])
      expect(sent.size).to eq(3)
      expect(harness::Lich::Messaging.output.first).to include("the game didn't answer")
      expect(harness::Lich::Messaging.output.last).to include('You may already have')
    end

    it 'still counts a lagged point whose countdown comes after the reply timed out' do
      stream << lines[:four_left]
      expect(described_class.point_at(elf)).to be_nil
      expect(described_class.instance_variable_get(:@found)).to eq(1)
      expect(described_class.instance_variable_get(:@uncounted)).to eq(0)
    end

    it 'counts an unexpected reply toward giving up, but not a denizen that has gone' do
      replies.push(lines[:host], 'What were you referring to?')
      described_class.point_at(elf)
      described_class.point_at(obj.new('2', 'elf', 'tormented elf'))
      expect(described_class.instance_variable_get(:@uncounted)).to eq(1)
    end

    it 'gives up after three uncounted points in a row, and a counted one resets the run' do
      npcs = (1..5).map { |n| obj.new(n.to_s, 'elf', 'tormented elf') }
      2.times { replies << lines[:found] }
      expect(described_class.point_at(npcs[0])).to be_nil
      expect(described_class.point_at(npcs[1])).to be_nil
      replies << lines[:found]
      stream << lines[:four_left]
      expect(described_class.point_at(npcs[2])).to be_nil
      expect(described_class.instance_variable_get(:@uncounted)).to eq(0)
      3.times { replies << lines[:found] }
      expect(described_class.point_at(npcs[3])).to be_nil
      expect(described_class.point_at(npcs[4])).to be_nil
      expect(described_class.point_at(obj.new('6', 'elf', 'tormented elf'))).to eq(:done)
      expect(described_class.instance_variable_get(:@found)).to eq(1)
    end
  end

  describe 'walking' do
    before do
      tunnel = harness::StringProc.new { harness::Room.current_id = 3 }
      harness::Room.add(1, '[Nyessem, Ring Loop]', { 2 => 'north', 3 => tunnel, 9 => 'go portal' })
      harness::Room.add(2, '[Nyessem, Ring Loop]', { 1 => 'south', 4 => 'east' })
      harness::Room.add(3, '[Nyessem, Baths]', { 1 => 'go tunnel' })
      harness::Room.add(4, '[Nyessem, Dark Island]', { 2 => 'west' })
      harness::Room.add(9, '[Brayern Island, Portal Dais]', { 1 => 'go portal' })
      harness::Room.current_id = 1
    end

    it 'walks every event-ground room and comes back, skipping the empty far rooms' do
      route = described_class.build_route
      expect(route).to eq([2, 1, 3, 1])
      expect(route).not_to include(4, 9)
    end

    it 'reads the map fresh each run' do
      expect(described_class.grounds).to contain_exactly(1, 2, 3)
      harness::Room.add(5, '[Nyessem, Gardens East]', { 1 => 'go opening' })
      expect(described_class.grounds).to contain_exactly(1, 2, 3, 5)
    end

    it 'plans nothing from outside the grounds' do
      harness::Room.current_id = 9
      expect(described_class.build_route).to eq([])
    end

    it 'takes plain and scripted steps, and falls back to go2' do
      described_class.walk_to(2)
      expect(harness::Room.current_id).to eq(2)
      harness::Room.current_id = 1
      described_class.walk_to(3)
      expect(harness::Room.current_id).to eq(3)
      described_class.walk_to(2)
      expect(harness::Script.runs).to eq([['go2', '2']])
    end
  end

  describe '.hands_free!' do
    it 'empties full hands and reports whether it worked' do
      harness::GameObj.right_hand = obj.new('5', 'package', 'velvet-lined package')
      described_class.define_singleton_method(:empty_hands) { harness::GameObj.right_hand = nil }
      expect(described_class.hands_free!).to be(true)

      harness::GameObj.left_hand = obj.new('6', 'rock', 'heavy rock')
      described_class.define_singleton_method(:empty_hands) { nil }
      expect(described_class.hands_free!).to be(false)
    end
  end

  it 'reloads without already-initialized constant warnings' do
    expect { EfugueSpec::Harness.module_eval(EfugueSpec::MODULE_SRC) }.not_to output(/already initialized/).to_stderr
  end
end
