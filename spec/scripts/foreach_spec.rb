# frozen_string_literal: true

require_relative '../spec_helper'

module ForeachSpec
  SOURCE_PATH = find_lic_source('foreach.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)
  HOLDING_SRC = extract_lic_method(SOURCE, 'holding?', source_path: SOURCE_PATH)
  RESOLVE_SRC = extract_lic_method(SOURCE, 'resolve_move_target', source_path: SOURCE_PATH)
  EXECUTE_MOVE_SRC = extract_lic_method(SOURCE, 'execute_move_command', source_path: SOURCE_PATH)
  GIVEITEM_SRC = extract_lic_method(SOURCE, 'giveitem_pattern', source_path: SOURCE_PATH)
  CONSTS_SRC = extract_from_source(SOURCE, /MOVE_PAUSE_PATTERN \|\|= .*?MOVE_PUT_RESULT \|\|= [^\n]+/m, label: 'MOVE constants', source_path: SOURCE_PATH)

  FakeItem = Struct.new(:id, :noun, :name)
  EMPTY_HAND = FakeItem.new(nil, nil, 'Empty')

  module Harness
    class << self
      attr_accessor :inv, :loot, :right_hand, :left_hand, :commands, :replies, :echoes, :paused_count
    end

    def self.reset!
      self.inv = []
      self.loot = []
      self.right_hand = EMPTY_HAND
      self.left_hand = EMPTY_HAND
      self.commands = []
      self.replies = []
      self.echoes = []
      self.paused_count = 0
    end

    module GameObj
      def self.inv = Harness.inv
      def self.loot = Harness.loot
      def self.right_hand = Harness.right_hand
      def self.left_hand = Harness.left_hand
    end

    module ForeachScript
      def self.echo(msg) = Harness.echoes << msg
      def self.pause_script = (Harness.paused_count += 1)

      def self.dothistimeout(cmd, timeout, pattern)
        Harness.commands << [cmd, timeout, pattern]
        Harness.replies.shift
      end

      def self.waitfor(*)
        raise 'unbounded waitfor must not be used for move commands'
      end
    end

    module_eval <<~RUBY, __FILE__, __LINE__ + 1
      module ForeachScript
        #{CONSTS_SRC}
        #{HOLDING_SRC}
        #{RESOLVE_SRC}
        #{EXECUTE_MOVE_SRC}
        #{GIVEITEM_SRC}
      end
    RUBY
  end
end

RSpec.describe 'foreach.lic' do
  let(:harness) { ForeachSpec::Harness }
  let(:mod) { ForeachSpec::Harness::ForeachScript }
  let(:item) { ForeachSpec::FakeItem }

  before { harness.reset! }

  describe 'resolve_move_target' do
    it 'resolves an unambiguous worn container (including scripted containers) to its #id and caches it' do
      harness.inv = [
        item.new('583598010', 'cape', 'tartan-lined azure cape'),
        item.new('583598011', 'bag', 'polar bearskin pelt bag')
      ]
      cache = {}

      expect(mod.resolve_move_target('my cape', cache)).to eq('#583598010')
      expect(cache['my cape']).to eq('#583598010')
      expect(mod.resolve_move_target('my azure cape', {})).to eq('#583598010')
    end

    it 'does not match mid-name adjectives instead of the noun' do
      harness.inv = [
        item.new('20', 'shield', 'barrel-stave shield'),
        item.new('21', 'pouch', 'leather belt pouch')
      ]
      harness.loot = [item.new('777', 'barrel', 'large oak barrel')]

      expect(mod.resolve_move_target('barrel', {})).to eq('#777')
      expect(mod.resolve_move_target('my belt', {})).to eq('my belt')
    end

    it 'prefers a held container over a room container of the same noun and skips ambiguous matches' do
      harness.right_hand = item.new('301', 'coffer', 'iron-bound coffer')
      harness.loot = [item.new('302', 'coffer', 'weathered coffer')]

      expect(mod.resolve_move_target('coffer', {})).to eq('#301')

      harness.inv = [item.new('303', 'coffer', 'silver coffer')]
      expect(mod.resolve_move_target('coffer', {})).to eq('coffer')
    end

    it 'does not guess when multiple worn containers match' do
      harness.inv = [
        item.new('10', 'pouch', 'red leather pouch'),
        item.new('11', 'pouch', 'blue leather pouch')
      ]
      cache = {}

      expect(mod.resolve_move_target('my pouch', cache)).to eq('my pouch')
      expect(cache).to be_empty
    end

    it 'leaves special targets (locker, ground, floor, disk) untouched' do
      harness.loot = [item.new('99', 'disk', 'Dayzed disk')]
      cache = {}

      %w[locker ground floor disk].each do |special|
        expect(mod.resolve_move_target(special, cache)).to eq(special)
      end
    end
  end

  describe 'execute_move_command' do
    it 'uses dothistimeout and returns :ok when hand-empty XML arrives' do
      harness.replies = ['<right>Empty</right>']

      status = mod.execute_move_command('_drag #1 #2', mod::MOVE_DRAG_RESULT)
      expect(status).to eq(:ok)
      expect(harness.commands.first[0..1]).to eq(['_drag #1 #2', 5])
      expect(harness.paused_count).to eq(0)
    end

    it 'pauses the script on full/closed/free-hand refusals and timeouts instead of filling both hands' do
      refusals = [
        "Your strongbox won't fit in the azure cape.",
        'That is closed.',
        "You can't put your diamond in the ashen wool cloak.  It's closed!",
        'You need a free hand to pick that up.',
        'You are unable to hold the number of items that an uncut diamond would add.',
        'You are unable to handle the additional load an iron-bound fel box would add.',
        "You can't pick that up!",
        nil
      ]

      refusals.each do |reply|
        harness.reset!
        harness.replies = [reply]
        expect(mod.execute_move_command('_drag #1 #2', mod::MOVE_DRAG_RESULT)).to eq(:paused)
        expect(harness.paused_count).to eq(1)
      end
    end

    it 'skips without pausing when an item is already missing, but pauses if the item is still in hand (missing destination)' do
      ['I could not find what you were referring to.', 'Get what?'].each do |reply|
        harness.reset!
        harness.replies = [reply]
        expect(mod.execute_move_command('_drag #1 #2', mod::MOVE_DRAG_RESULT)).to eq(:skip)
        expect(harness.paused_count).to eq(0)
      end

      harness.reset!
      harness.right_hand = item.new('581872723', 'strongbox', 'enruned haon strongbox')
      harness.replies = ['I could not find what you were referring to.']
      expect(mod.execute_move_command('put #581872723 in disk', mod::MOVE_PUT_RESULT, held_item_id: '581872723')).to eq(:paused)
      expect(harness.paused_count).to eq(1)
    end

    it 'does not match web entanglement or group-join closed messages as move failures' do
      expect("You can't do that while entangled in a web.").not_to match(mod::MOVE_DRAG_RESULT)
      expect("You can't do that while entangled in a web.").not_to match(mod::MOVE_PUT_RESULT)
      expect('Nodyre tried to join your group, but your group status is closed.').not_to match(mod::MOVE_DRAG_RESULT)
      expect('<right exist="581872723" noun="strongbox">enruned haon strongbox</right>').not_to match(mod::MOVE_DRAG_RESULT)
    end
  end

  describe 'giveitem_pattern' do
    it 'matches accepted, declined, expired, and failed offers while escaping regex metacharacters' do
      rx = mod.giveitem_pattern('Nodyre')
      expect('<a exist="-1" noun="Nodyre">Nodyre</a> has accepted your offer and is now holding a box.').to match(rx)
      expect('<a exist="-1" noun="Nodyre">Nodyre</a> has declined the offer.').to match(rx)
      expect('Your offer to <a exist="-1" noun="Nodyre">Nodyre</a> has expired.').to match(rx)
      expect("What is it you're trying to give?").to match(rx)

      meta_rx = mod.giveitem_pattern('A.B')
      expect('<a exist="-1" noun="A.B">A.B</a> has accepted your offer.').to match(meta_rx)
      expect('<a exist="-1" noun="AXB">AXB</a> has accepted your offer.').not_to match(meta_rx)
    end
  end
end
