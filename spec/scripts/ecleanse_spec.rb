# frozen_string_literal: true

require_relative '../spec_helper'
require 'securerandom'
require 'stringio'
require 'fileutils'
require 'tmpdir'
require 'yaml'

# Spec for ecleanse.lic's disarm tracking (UserVars.last_disarm) and the
# RECOVER ITEM search loop. ecleanse.lic can't be required standalone, so the
# real method bodies are extracted and evaluated under Harness::Ecleanse::Action
# and System, against stubs that stand in for the game. The expected game text
# comes from character logs of the 2026-11-05 lost-handaxe incident.
module EcleanseSpec
  SOURCE_PATH = find_lic_source('ecleanse.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)

  ACTION_METHODS = %w[
    recovery_enabled? record_disarm queue_recover disarm_list disarm_tracked? disarm_add disarm_remove
    disarm_remove_room disarm_remove_found spied_item same_item? disarm_report disarm_recover recovered? recover
    telekinetic_recover avoid_webs avoid_globe avoid_runestone dispel_cloud beseech_debuffs beseech_backoff_until
    beseech_backoff_until= rally_backoff_until rally_backoff_until= immobilized_event immobilized_event_seq
    immobilized_event= stone_fist_event stone_fist_event_seq stone_fist_event= beseech_ready? rally_1040_ready?
    use_beseech use_rally_1040 remove_web_bound remove_stun
  ].freeze

  ACTION_SRC = ACTION_METHODS.map { |name| extract_lic_method(SOURCE, name, source_path: SOURCE_PATH) }.join("\n")
  SET_HOOKS_SRC = extract_lic_method(SOURCE, 'set_hooks', source_path: SOURCE_PATH)
  DISARM_CONSTANTS_SRC = extract_from_source(SOURCE, /DISARM_MAX = \d+\n.*?DISARM_LOCK \|\|= Mutex\.new/m, label: 'DISARM constants', source_path: SOURCE_PATH)

  Hand = Struct.new(:id, :noun, :name)
  EMPTY_HAND = Hand.new(nil, nil, 'Empty')
  FakeRoom = Struct.new(:id, :title)
  FakeSpell = Struct.new(:num) do
    def known? = Harness.known_spells.include?(num)
    def active? = Harness.active_spells.include?(num)
    def affordable? = Harness.affordable_spells.include?(num)
    def cast = Harness.commands << :"cast_#{num}"
  end

  module Harness
    UserVars = LichStub::UserVars

    class << self
      attr_accessor :held, :downstream_priority, :recover_regex, :current_room, :right_hand, :left_hand, :rooms, :replies, :commands, :notes, :downstream, :upstream, :dying, :dead,
                    :known_spells, :active_spells, :affordable_spells, :stunned, :webbed, :bound, :sleeping, :silenced, :cutthroat, :debuffs, :stamina, :known_cmans, :available_feats,
                    :prepped_spell
    end

    def self.reset!
      self.current_room = FakeRoom.new(34183, ['[Kresh Warrens, Hewn Tunnel]'])
      self.right_hand = EMPTY_HAND
      self.left_hand = EMPTY_HAND
      self.rooms = { 34183 => current_room }
      self.replies = []
      self.commands = []
      self.notes = []
      self.dying = []
      self.dead = false
      self.held = []
      self.known_spells = []
      self.active_spells = []
      self.affordable_spells = []
      self.stunned = false
      self.webbed = false
      self.bound = false
      self.sleeping = false
      self.silenced = false
      self.cutthroat = false
      self.debuffs = []
      self.stamina = 100
      self.known_cmans = []
      self.available_feats = []
      self.prepped_spell = 'None'
      $fill_hands_actions = []
    end

    # Lich::Stash's stack: each empty_hands pushes one frame of gets, and each
    # fill_hands pops the newest frame and runs it. A get with no free hand does nothing.
    def self.stash_held
      frame = held.map { |item| proc { held << item if held.size < 2 } }
      held.clear
      $fill_hands_actions.push(frame)
    end

    module Room
      def self.current = Harness.current_room
      def self.[](id) = Harness.rooms.fetch(id) { raise "looked up room #{id.inspect}" unless id.is_a?(Integer) }
    end

    module GameObj
      def self.right_hand = Harness.right_hand
      def self.left_hand = Harness.left_hand
      def self.loot = []
    end

    module Lich
      module Util
        def self.issue_command(*_args, **_kwargs) = []
      end
    end

    module Spell
      def self.[](num) = FakeSpell.new(num)
    end

    module Feat
      def self.weapon_bonding = 0
      def self.available?(name, _opts = nil, **_) = Harness.available_feats.include?(name)
      def self.use(name) = Harness.commands << :"feat_#{name}"
    end

    module CMan
      def self.known?(name) = Harness.known_cmans.include?(name)
      def self.available?(name, _opts = nil, **_) = Harness.known_cmans.include?(name)
    end

    module Char
      def self.stamina = Harness.stamina
    end

    module Effects
      module Debuffs
        def self.active?(name) = Harness.debuffs.include?(name)
      end

      module Cooldowns
        def self.active?(_name) = false
      end
    end

    module ReadyList
      def self.valid? = true
    end

    module Script
      def self.current = Struct.new(:name).new('ecleanse')
    end

    module DownstreamHook
      def self.add(_name, hook, priority: 0)
        Harness.downstream_priority = priority
        Harness.downstream = hook
      end

      def self.remove(_name) = nil
    end

    module UpstreamHook
      def self.add(_name, hook) = Harness.upstream = hook
      def self.remove(_name) = nil
    end

    module Ecleanse
      # Only what v2.3.6's Data had: it survives a script restart, so an upgrade
      # mid-session runs this code against a Data built by the older version.
      Data = Struct.new(:settings, :recover_stuff, :recover_stuff_seq, :event_stack, :creature, :hive_trap_room, :dispel, :webs, :web, :globe, :runestone, :cloud, :breeze_wind, :target_regex, :bad_targets)

      class << self
        attr_accessor :data
      end

      module Util
        def self.msg(_type, text) = Harness.notes << text
        def self.wait_rt = nil

        def self.get_command(command, regex)
          Harness.commands << command
          Harness.recover_regex = regex
          reply = Harness.replies.shift || []
          reply.each { |line| Harness.held << line[/(\w+) and recover it!/, 1] if line.include?('and recover it!') }
          reply
        end

        def self.able_to_cast = false
      end

      module System
        def self.scripts_pause = Harness.commands << :pause
        def self.scripts_resume = Harness.commands << :resume
      end

      module Action
        def self.go2(_room) = Harness.commands << :go2
        def self.settle_room = nil
        def self.change_stance(_stance) = nil

        def self.empty_hands
          Harness.commands << :empty_hands
          Harness.stash_held
        end

        def self.fill_hands
          Harness.commands << :fill_hands
          $fill_hands_actions.pop&.each(&:call)
        end

        def self.kneeling? = true
        def self.standing? = true
        def self.dead? = Harness.dead
        def self.sleeping? = Harness.sleeping
        def self.silenced? = Harness.silenced
        def self.cutthroat? = Harness.cutthroat
        def self.checkstunned = Harness.stunned
        def self.checkwebbed = Harness.webbed
        def self.checkbound = Harness.bound
        def self.checkroom(_name) = nil
        def self.checkhidden = false
        def self.checkprep = Harness.prepped_spell
        def self.waitrt? = nil
        def self.waitcastrt? = nil
        def self.sleep(_secs) = nil
        def self.wait_until = nil
        def self.mana_pulse(spell_id) = Harness.commands << :"mana_pulse_#{spell_id}"

        def self.dothistimeout(cmd, _timeout, _rx)
          Harness.commands << cmd
          Harness.replies.shift
        end

        def self.exit = raise('recover must not exit the daemon')
        def self.fput(command) = Harness.commands << command
      end
    end

    module_eval <<~RUBY, __FILE__, __LINE__ + 1
      module Ecleanse
        module Action
          #{DISARM_CONSTANTS_SRC}
          #{ACTION_SRC}
        end

        module System
          def self.before_dying(&block) = Harness.dying << block
          #{SET_HOOKS_SRC}
        end
      end
    RUBY
  end
end

RSpec.describe 'ecleanse run more than once in a session' do
  # Each extracted piece is the real source, evaluated twice into one module the
  # way a second ;ecleanse re-evaluates the file.
  def run_twice(source, edited_source = source)
    target = Module.new
    warnings = StringIO.new
    original = [$stderr, $VERBOSE]
    $stderr = warnings
    $VERBOSE = true
    target.module_eval(source)
    target.module_eval(edited_source)
    [target, warnings.string]
  ensure
    $stderr, $VERBOSE = original
  end

  let(:source) { EcleanseSpec::SOURCE }
  let(:action_guard) { source[/^    %i\[DISARM_MAX\]\.each.*$/] }
  let(:action_constants) { "#{action_guard}\n#{EcleanseSpec::DISARM_CONSTANTS_SRC}" }
  let(:capped_collection) { extract_lic_module(source, 'CappedCollection', kind: 'class') }

  it 'does not warn about CappedCollection constants' do
    _target, warnings = run_twice(capped_collection)

    expect(warnings).not_to include('already initialized')
  end

  it 'does not warn about Action constants' do
    _target, warnings = run_twice(action_constants)

    expect(warnings).not_to include('already initialized')
  end

  it 'picks up a changed limit rather than keeping the first run\'s value' do
    target, = run_twice(action_constants, action_constants.sub('DISARM_MAX = 20', 'DISARM_MAX = 50'))

    expect(target.const_get(:DISARM_MAX)).to eq(50)
  end

  it 'keeps the same lock' do
    target = Module.new
    target.module_eval(action_constants)
    lock = target.const_get(:DISARM_LOCK)
    target.module_eval(action_constants)

    expect(target.const_get(:DISARM_LOCK)).to equal(lock)
  end
end

RSpec.describe 'ecleanse disarm tracking' do
  let(:harness) { EcleanseSpec::Harness }
  let(:action) { harness::Ecleanse::Action }
  let(:user_vars) { LichStub::UserVars }

  def spy(name) = ['You intently search the area, sifting through the rocks and stones.', "You spy a #{name} and recover it!", 'Roundtime: 5 sec.']

  def items = action.disarm_list.map { |entry| entry[:item] }

  before do
    user_vars.reset!
    harness.reset!
    harness::Ecleanse.data = harness::Ecleanse::Data.new({ recover_disarmed: true }, {}, 0, [])
    $lich_char_regex = Regexp.union(',', ';')
  end

  describe 'the saved list' do
    it 'saves what was lost, where and when' do
      action.disarm_add('handaxe')

      entry = user_vars.last_disarm.first
      expect(entry).to include(item: 'handaxe', room: 34183, title: '[Kresh Warrens, Hewn Tunnel]')
      expect(entry[:at]).to be_within(5).of(Time.now.to_i)
    end

    it 'reads the room number older versions stored as an empty list, and replaces it' do
      user_vars.last_disarm = 34183
      expect(action.disarm_list).to eq([])

      action.disarm_add('handaxe')
      expect(items).to eq(['handaxe'])
    end

    it 'cycles out the oldest once 20 are saved' do
      22.times { |n| action.disarm_add("weapon#{n}") }

      expect(items.size).to eq(20)
      expect(items.first).to eq('weapon2')
      expect(items.last).to eq('weapon21')
    end

    it 'gives two disarms in the same second their own entries' do
      first = action.disarm_add('broadsword')
      second = action.disarm_add('handaxe')

      action.disarm_remove(first)
      expect(action.disarm_list.map { |entry| entry[:id] }).to eq([second])
    end

    it 'is not corrupted by a disarm landing while another is being removed' do
      ids = Array.new(20) { |n| action.disarm_add("weapon#{n}") }
      adder = Thread.new { 10.times { |n| action.disarm_add("new#{n}") } }
      ids.first(10).each { |id| action.disarm_remove(id) }
      adder.join

      expect(items).to include(*Array.new(10) { |n| "new#{n}" })
    end
  end

  describe '.spied_item / .same_item?' do
    it 'reads the plain game line' do
      expect(action.spied_item(spy('xazkruvrixis broadsword'))).to eq('a xazkruvrixis broadsword')
    end

    it 'prefers the noun on the XML line, including nouns with spaces' do
      line = 'You spy a <a exist="123" noun="Hammer of Kai">Hammer of Kai</a> and recover it!'
      expect(action.spied_item([line])).to eq('Hammer of Kai')
    end

    it 'returns nil when nothing was recovered' do
      expect(action.spied_item(['You find nothing recoverable.'])).to be_nil
    end

    it 'tells the handaxe from the broadsword' do
      expect(action.same_item?('a xazkruvrixis handaxe', 'handaxe')).to be(true)
      expect(action.same_item?('a xazkruvrixis broadsword', 'handaxe')).to be(false)
      expect(action.same_item?('a xazkruvrixis handaxes', 'handaxe')).to be(false)
    end
  end

  describe '.recover' do
    it 'keeps searching when it finds an earlier disarm, and clears both (21:38 incident)' do
      action.disarm_add('broadsword')
      key = action.record_disarm('handaxe')
      harness.replies = [spy('xazkruvrixis broadsword'), spy('xazkruvrixis handaxe')]

      action.recover(key)

      expect(harness.commands.count('recover item')).to eq(2)
      expect(user_vars.last_disarm).to eq([])
    end

    it 'skips a queued recovery whose weapon already turned up during another search' do
      first = action.record_disarm('broadsword')
      second = action.record_disarm('handaxe')
      harness.replies = [spy('xazkruvrixis handaxe'), spy('xazkruvrixis broadsword')]

      action.recover(first)
      commands_after_first = harness.commands.dup
      action.recover(second)

      expect(user_vars.last_disarm).to eq([])
      expect(harness.commands).to eq(commands_after_first)
    end

    it 'leaves a found weapon with no saved entry alone and keeps looking' do
      key = action.record_disarm('handaxe')
      harness.replies = [spy('old falchion'), spy('xazkruvrixis handaxe')]

      action.recover(key)

      expect(harness.commands.count('recover item')).to eq(2)
      expect(user_vars.last_disarm).to eq([])
    end

    it 'only clears a found weapon from the room it was found in' do
      elsewhere = harness.current_room
      harness.current_room = EcleanseSpec::FakeRoom.new(999, ['[Elsewhere]'])
      action.disarm_add('broadsword')
      harness.current_room = elsewhere
      key = action.record_disarm('handaxe')
      harness.replies = [spy('xazkruvrixis broadsword'), spy('xazkruvrixis handaxe')]

      action.recover(key)

      expect(items).to eq(['broadsword'])
    end

    it 'stops at once when too injured to search, keeps the entry and restores the hands (18:57 incident)' do
      key = action.record_disarm('broadsword')
      harness.replies = [["You're not in any condition to be searching around!"]]

      action.recover(key)

      expect("You're not in any condition to be searching around!").to match(harness.recover_regex)
      expect(harness.commands.count('recover item')).to eq(1)
      expect(harness.commands.count(:fill_hands)).to eq(1)
      expect(items).to eq(['broadsword'])
      expect(harness.notes.last).to include('disarmrecover')
    end

    it 'keeps the entry when ten searches come up empty' do
      key = action.record_disarm('handaxe')
      harness.replies = Array.new(10) { ['You continue to intently search the area, sifting through the rocks and stones.'] }

      action.recover(key)

      expect(harness.commands.count('recover item')).to eq(10)
      expect(items).to eq(['handaxe'])
    end

    it 'forgets every disarm saved for a room the game says has nothing to recover' do
      elsewhere = harness.current_room
      harness.current_room = EcleanseSpec::FakeRoom.new(999, ['[Elsewhere]'])
      action.disarm_add('falchion')
      harness.current_room = elsewhere
      action.disarm_add('broadsword')
      key = action.record_disarm('handaxe')
      harness.replies = [['You find nothing recoverable.']]

      action.recover(key)

      expect(harness.commands.count('recover item')).to eq(1)
      expect(items).to eq(['falchion'])
    end

    it 'only forgets the searched-for disarm when the room is unmapped' do
      harness.current_room = EcleanseSpec::FakeRoom.new(nil, [])
      action.disarm_add('broadsword')
      key = action.record_disarm('handaxe')
      harness.replies = [['You find nothing recoverable.']]

      action.recover(key)

      expect(items).to eq(['broadsword'])
    end

    it 'keeps trying when "nothing recoverable" comes from outside the disarm room' do
      key = action.record_disarm('handaxe')
      harness.current_room = EcleanseSpec::FakeRoom.new(999, ['[Elsewhere]'])
      harness.replies = Array.new(10) { ['You find nothing recoverable.'] }

      action.recover(key)

      expect(harness.commands.count('recover item')).to eq(10)
      expect(items).to eq(['handaxe'])
    end

    context 'when the search finds an earlier disarm and has to stash it to keep going' do
      let(:replies) do
        [
          spy('xazkruvrixis broadsword'),
          ['In order to recover something, you need a free hand.'],
          spy('xazkruvrixis handaxe')
        ]
      end

      it 'gives what was being held the free hand, leaving the found weapon stowed' do
        harness.held = ['shield']
        key = action.record_disarm('handaxe')
        harness.replies = replies

        action.recover(key)

        expect(harness.held).to contain_exactly('handaxe', 'shield')
        expect($fill_hands_actions).to eq([])
      end

      it 'ends up holding both weapons when nothing else was being held (21:38 incident)' do
        key = action.record_disarm('handaxe')
        harness.replies = replies

        action.recover(key)

        expect(harness.held).to contain_exactly('handaxe', 'broadsword')
        expect($fill_hands_actions).to eq([])
      end
    end
  end

  describe '.record_disarm' do
    it 'tracks nothing when recovery is turned off' do
      harness::Ecleanse.data.settings[:recover_disarmed] = false

      expect(action.record_disarm('handaxe')).to be_nil
      expect(user_vars.last_disarm).to be_nil
    end
  end

  describe '.disarm_report' do
    it 'lists what is still lost, newest first' do
      action.disarm_add('broadsword')
      action.disarm_add('handaxe')

      action.disarm_report

      expect(harness.notes.map { |note| note[/\w+/] }).to eq(%w[handaxe broadsword])
      expect(harness.notes.first).to include('Room 34183 [Kresh Warrens, Hewn Tunnel] - 0 min ago')
    end

    it 'says so when nothing is saved' do
      action.disarm_report

      expect(harness.notes).to eq([' No unrecovered disarms.'])
    end
  end

  describe '.disarm_recover' do
    it 'goes back for the most recent disarm' do
      action.disarm_add('broadsword')
      action.disarm_add('handaxe')
      harness.replies = [spy('xazkruvrixis handaxe')]

      action.disarm_recover

      expect(harness.commands).to include(:go2, 'recover item')
      expect(items).to eq(['broadsword'])
    end

    it 'says so when nothing is saved' do
      action.disarm_recover

      expect(harness.commands).to eq([])
      expect(harness.notes.last).to include('No unrecovered disarms')
    end

    it 'does not go anywhere while dead' do
      action.disarm_add('handaxe')
      harness.dead = true

      action.disarm_recover

      expect(harness.commands).to eq([])
      expect(items).to eq(['handaxe'])
    end

    it 'never looks up a nil room' do
      harness.current_room = EcleanseSpec::FakeRoom.new(nil, nil)
      action.disarm_add('handaxe')

      action.disarm_recover

      expect(harness.commands).to eq([])
      expect(harness.notes.last).to include("Can't find the room")
    end
  end

  describe 'the game and client hooks' do
    let(:data) { harness::Ecleanse.data }

    before { harness::Ecleanse::System.set_hooks }

    it 'watches for disarms ahead of other scripts\' hooks' do
      expect(harness.downstream_priority).to eq(100)
    end

    it 'saves a ground disarm as soon as the game reports it' do
      line = %(You swing your <a exist="1" noun="handaxe">xazkruvrixis handaxe</a> at a chitinous kiramon myrmidon.  The weapon rebounds off of the hardened chitin of the myrmidon's exoskeleton and is wrenched from your hand.  It slides along the ground and disappears into the shadows!)

      harness.downstream.call(line)

      expect(items).to eq(['handaxe'])
      expect(data.event_stack.map { |event| event[:event] }).to eq([:recover])
    end

    it 'does not save webbed or telekinetic disarms, which RECOVER ITEM cannot fetch later' do
      harness.downstream.call(%(The webbing entangles your <a exist="1" noun="handaxe">handaxe</a>, rendering it useless))
      harness.downstream.call(%(Your <a exist="1" noun="handaxe">handaxe</a> tears free from your hands and floats))

      expect(action.disarm_list).to eq([])
      expect(data.event_stack.map { |event| event[:event] }).to eq(%i[recover_weapon_webbing telekinetic_recover])
    end

    [';ecleanse disarmrecover', '<c>;ecleanse disarmrecover', ',ecleanse disarmrecover', ';force ecleanse disarmrecover'].each do |typed|
      it "takes #{typed.inspect} for the running script" do
        expect(harness.upstream.call(typed)).to be_nil
        expect(data.event_stack).to eq([:disarm_recover])
      end
    end

    it 'queues one retry however many times it is typed' do
      2.times { harness.upstream.call(';ecleanse disarmrecover') }

      expect(data.event_stack).to eq([:disarm_recover])
    end

    [';ecleanse last disarm', ';force ecleanse last disarm'].each do |typed|
      it "takes #{typed.inspect} for the running script" do
        expect(harness.upstream.call(typed)).to be_nil
        expect(data.event_stack).to eq([:disarm_report])
      end
    end

    [';ecleanse list', ';bigshot disarmrecover', ';bigshot last disarm', 'recover item'].each do |typed|
      it "passes #{typed.inspect} through" do
        expect(harness.upstream.call(typed)).to eq(typed)
        expect(data.event_stack).to eq([])
      end
    end
  end

  describe 'status recovery, raw XML immobilization hooks, and pulse throttling' do
    let(:data) { harness::Ecleanse.data }

    before do
      action.beseech_backoff_until = nil
      action.rally_backoff_until = nil
      action.immobilized_event = false
      action.stone_fist_event = false
      harness::Ecleanse::System.set_hooks
    end

    it 'matches raw XML immobilization lines with leading tags and floor/ground nets' do
      lines = [
        '<indicator id="IconKNEELING" visible="n"/><indicator id="IconPRONE" visible="y"/>No longer able to fight this odd paralysis, you collapse to the ground, as limp as an old washrag.',
        '<pushBold/>Overcome by the waves of evil emanating from a magna vereri, your arms fall slack at your side and you find yourself unable to move.',
        '<indicator id="IconKNEELING" visible="y"/>You drop to your knees in utter despair!  Overcome by the foul stench of pure evil emanating from a skeletal dreadsteed, your arms fall slack at your sides and feel your limbs slipping away as an utter and complete fear seizes a suffocating control of your mind and body!',
        '<indicator id="IconWEBBED" visible="y"/>Suddenly, a carefully concealed net springs up from the floor, completely entangling you!',
        'Suddenly, a carefully concealed net springs up from the ground, completely entangling you!',
        'An unseen force envelops you, restricting all movement.',
        '<indicator id="IconSTANDING" visible="y"/>Your muscles seize spasmodically as dread overwhelms you!'
      ]

      lines.each do |line|
        data.event_stack.clear
        action.immobilized_event = false
        harness.downstream.call(line)
        expect(data.event_stack).to eq([:remove_web_bound]), "expected match for #{line}"
        expect(action.immobilized_event).to be(true)
      end

      harness.downstream.call('<pushBold/>The restricting force enveloping you fades away.')
      expect(action.immobilized_event).to be(false)
    end

    it 'tracks Stone Fist grip separately so Berserk and Escape Artist do not fire on it' do
      data.settings = { use_berserk_webbed: true, avoid_webs: true, use_1635: false, use_stunned1040: false }
      harness.known_cmans = ['Berserk']
      harness.available_feats = ['escapeartist']

      harness.downstream.call('<indicator id="IconROOTED" visible="y"/>You try to avoid the enormous hand, but it soon catches you with a loose grip that quickly tightens.')
      expect(data.event_stack).to eq([:remove_web_bound])
      expect(action.stone_fist_event).to be(true)
      expect(action.immobilized_event).to be(false)

      action.remove_web_bound
      expect(harness.commands).to eq([])
    end

    it 're-checks immobilization before Berserk or Escape Artist in remove_web_bound' do
      data.settings = { use_berserk_webbed: true, avoid_webs: true }
      harness.known_cmans = ['Berserk']
      harness.available_feats = ['escapeartist']
      harness.webbed = false
      harness.bound = false

      action.remove_web_bound
      expect(harness.commands).to eq([])
    end

    it 'throttles repeated mana_pulse calls when 1635 or 1040 stays unaffordable' do
      data.settings = { use_1635: true, use_stunned1040: true }
      harness.known_spells = [1635, 1040]
      harness.affordable_spells = []

      expect(action.beseech_ready?).to be(false)
      expect(action.beseech_ready?).to be(false)
      expect(action.rally_1040_ready?).to be(false)
      expect(action.rally_1040_ready?).to be(false)

      expect(harness.commands).to eq(%i[mana_pulse_1635 mana_pulse_1040])
    end

    it 'prioritizes stun, web/bind, and calm ahead of poison and disease in main_loop' do
      main_loop_src = extract_lic_method(EcleanseSpec::SOURCE, 'main_loop', source_path: EcleanseSpec::SOURCE_PATH)
      conditions_block = main_loop_src[/conditions = \[(.*?^\s+\])/m, 1]
      events = conditions_block.scan(/:(\w+)/).flatten.map(&:to_sym)

      expect(events.index(:remove_stun)).to be < events.index(:remove_poison)
      expect(events.index(:remove_web_bound)).to be < events.index(:remove_poison)
      expect(events.index(:remove_calm)).to be < events.index(:remove_poison)
      expect(events.index(:remove_stun)).to be < events.index(:remove_disease)
    end

    it 'exposes beseech_debuffs without relying on attributes stored in Ecleanse.data' do
      expect(action.beseech_debuffs).to eq(%w[Curse Interference])
    end

    it 'includes Condemn in both @debuffs and remove_magical dispellable_debuffs' do
      expect(EcleanseSpec::SOURCE).to match(/@debuffs\s*=\s*\/.*Condemn.*\//)
      rm_src = extract_lic_method(EcleanseSpec::SOURCE, 'remove_magical', source_path: EcleanseSpec::SOURCE_PATH)
      expect(rm_src).to include('"Condemn"')
    end

    it 'preserves a second bind arriving while remove_web_bound is still running' do
      data.settings = { use_1635: true, use_stunned1040: false }
      harness.known_spells = [1635]
      harness.affordable_spells = [1635]
      harness.replies = [
        'Your petition to Voln has been heard and you feel a renewed freedom as a restricting force is abolished from you.',
        'Your petition to Voln has been heard and you feel a renewed freedom as a restricting force is abolished from you.'
      ]

      action.immobilized_event = true
      allow(action).to receive(:use_beseech).and_wrap_original do |orig, &blk|
        res = orig.call(&blk)
        # Simulate a second bind arriving right after the first beseech completes
        action.immobilized_event = true if harness.commands.count('beseech') == 1
        res
      end

      action.remove_web_bound
      expect(action.immobilized_event).to be(true)

      action.remove_web_bound
      expect(action.immobilized_event).to be(false)
      expect(harness.commands.count('beseech')).to eq(2)
    end

    describe 'telekinetic_recover exit guards' do
      let(:dispel_spell) { double('Dispel', num: 119, affordable?: true) }

      before(:each) do
        data.settings = { recover_disarmed: false, recover_telekinetic: true }
        data.dispel = dispel_spell
        allow(EcleanseSpec::Harness::Ecleanse::Util).to receive(:able_to_cast).and_return(true)
        allow(EcleanseSpec::Harness::Ecleanse::Util).to receive(:get_lines).and_return(['You glance down at your empty hands.'])
      end

      it 'stops immediately when Cast at what? is returned' do
        allow(dispel_spell).to receive(:cast).with("at kut'zikokra").and_return('Cast at what?')
        key = action.record_disarm("kut'zikokra", track: false, setting: :recover_telekinetic)

        action.telekinetic_recover(key)
        expect(dispel_spell).to have_received(:cast).once
      end

      it 'stops when the character dies or changes rooms' do
        calls = 0
        allow(dispel_spell).to receive(:cast) do
          calls += 1
          harness.current_room = EcleanseSpec::FakeRoom.new(99_999, ['[Elsewhere]']) if calls == 2
          'You gesture.'
        end
        key = action.record_disarm("kut'zikokra", track: false, setting: :recover_telekinetic)

        action.telekinetic_recover(key)
        expect(calls).to eq(2)

        harness.current_room = EcleanseSpec::FakeRoom.new(34_183, ['[Room]'])
        harness.dead = true
        key2 = action.record_disarm("kut'zikokra", track: false, setting: :recover_telekinetic)
        expect(dispel_spell).to receive(:cast).never
        action.telekinetic_recover(key2)
      end

      it 'caps retries at 15 attempts when recovery never succeeds and logs a notice' do
        allow(dispel_spell).to receive(:cast).and_return('You gesture.')
        key = action.record_disarm("kut'zikokra", track: false, setting: :recover_telekinetic)

        action.telekinetic_recover(key)
        expect(dispel_spell).to have_received(:cast).exactly(15).times
        expect(harness.notes).to include(a_string_including("unable to recover kut'zikokra"))
      end

      it 'does not burn attempts while waiting for mana, then recovers once affordable' do
        checks = 0
        allow(dispel_spell).to receive(:affordable?) do
          checks += 1
          checks > 20
        end
        allow(dispel_spell).to receive(:cast).with("at kut'zikokra") do
          harness.right_hand = double('Item', id: '2', noun: "kut'zikokra", name: "ethereal kut'zikokra")
          'You gesture.'
        end
        key = action.record_disarm("kut'zikokra", track: false, setting: :recover_telekinetic)

        action.telekinetic_recover(key)
        expect(checks).to eq(21)
        expect(dispel_spell).to have_received(:cast).once
        expect(harness.notes).to be_empty
      end

      it 'stops after the 120s deadline when mana never recovers and logs a notice' do
        t = Time.at(1_700_000_000)
        allow(Time).to receive(:now) do
          now = t
          t += 45
          now
        end
        allow(dispel_spell).to receive(:affordable?).and_return(false)
        expect(dispel_spell).not_to receive(:cast)
        key = action.record_disarm("kut'zikokra", track: false, setting: :recover_telekinetic)

        action.telekinetic_recover(key)
        expect(harness.notes).to include(a_string_including("unable to recover kut'zikokra"))
      end
    end

    it 'reloads profile before setup, list, and startup to preserve migrated keys across in-session updates' do
      dispatch = EcleanseSpec::SOURCE[/case Script\.current\.vars\[0\].*?\z/m]
      expect(dispatch).to match(/when \/\^setup\$\/i(?:(?!^  when ).)*?Ecleanse\.load\(Ecleanse\.load_profile\)\s+Ecleanse::Setup\.new/m)
      expect(dispatch).to match(/when \/list\/\s+Ecleanse\.load\(Ecleanse\.load_profile\)\s+Ecleanse::Setup\.new/)
      expect(dispatch).to match(/when nil\s+Ecleanse\.load\(Ecleanse\.load_profile\)/)
    end

    it 'matches the 1040 self-rally failure message in use_rally_1040' do
      rally_src = extract_lic_method(EcleanseSpec::SOURCE, 'use_rally_1040', source_path: EcleanseSpec::SOURCE_PATH)
      pattern = rally_src[/rally_regex = \/(.+?)\/i/, 1]
      regex = Regexp.new(pattern, Regexp::IGNORECASE)

      expect('You attempt to call out with a rallying cry, but are unable to properly focus your thoughts.').to match(regex)
      expect('The air shimmers around you as you let loose with a rallying cry!').to match(regex)
    end

    it 'fires telekinetic and weapon-webbing recovery independently of physical recover_disarmed' do
      data.settings = { recover_disarmed: false, recover_telekinetic: true, recover_weapon_webbing: true }

      harness.downstream.call('Your <a exist="1" noun="katana">white ora katana</a> is knocked from your grasp!')
      expect(data.event_stack).to eq([])

      harness.downstream.call('Your <a exist="2" noun="kut\'zikokra">ethereal kut\'zikokra</a> tears free from your hands and floats threateningly in the air around you!')
      expect(data.event_stack.map { |e| e[:event] }).to eq([:telekinetic_recover])
      expect(data.recover_stuff.values.last[:noun]).to eq("kut'zikokra")

      data.event_stack.clear
      harness.downstream.call('The webbing entangles your <a exist="3" noun="katana">white ora katana</a>, rendering it useless!')
      expect(data.event_stack.map { |e| e[:event] }).to eq([:recover_weapon_webbing])
    end

    it 'inherits recover_disarmed for legacy profiles missing split telekinetic/webbing keys' do
      data.settings = { recover_disarmed: true }
      expect(action.recovery_enabled?(:recover_telekinetic)).to be(true)
      expect(action.recovery_enabled?(:recover_weapon_webbing)).to be(true)

      data.settings = { recover_disarmed: true, recover_telekinetic: false }
      expect(action.recovery_enabled?(:recover_telekinetic)).to be(false)
      expect(action.recovery_enabled?(:recover_weapon_webbing)).to be(true)
    end

    describe 'room-hazard dispels and Song of Peace (1011)' do
      let(:dispel_spell) { double('Spell417', num: 417, affordable?: true) }
      let(:web_spell) { double('Spell209', num: 209, affordable?: true) }
      let(:breeze_spell) { double('Spell612', num: 612, affordable?: true) }
      let(:target_ok) { 'Suspecting that someone is the origin of the hazard, you turn your attention towards it!' }

      before do
        data.settings = { dispel_magic: true, avoid_webs: true, break_runestone: true }
        data.dispel = dispel_spell
        data.webs = web_spell
        data.breeze_wind = breeze_spell
        data.web = Struct.new(:id, :name).new('101', 'sticky web')
        data.globe = Struct.new(:id, :name).new('584085169', 'unearthly silvery blue globe')
        data.runestone = Struct.new(:id, :name).new('202', 'pale hovering runestone')
        data.cloud = Struct.new(:id, :name).new('303', 'boiling acid cloud')
        data.target_regex = /Suspecting that/
        data.bad_targets = []
        allow(EcleanseSpec::Harness::Ecleanse::Util).to receive(:able_to_cast).and_return(true)
      end

      %i[avoid_webs avoid_globe avoid_runestone dispel_cloud].each do |method_name|
        it "skips #{method_name} while Song of Peace (1011) is active" do
          harness.active_spells = [1011]
          harness.replies = [target_ok]
          expect(dispel_spell).not_to receive(:cast)
          expect(web_spell).not_to receive(:cast)
          expect(breeze_spell).not_to receive(:cast)

          action.public_send(method_name)
          expect(harness.commands).to eq([])
        end
      end

      it 'releases any leftover prepared spell after avoid_webs cast' do
        harness.replies = [target_ok]
        allow(web_spell).to receive(:cast) { harness.prepped_spell = 'Untrammel' }

        action.avoid_webs
        expect(web_spell).to have_received(:cast).with('at #101')
        expect(harness.commands).to include('release')
      end

      it 'releases any leftover prepared spell after avoid_globe cast' do
        allow(dispel_spell).to receive(:cast) { harness.prepped_spell = 'Elemental Dispel' }

        action.avoid_globe
        expect(dispel_spell).to have_received(:cast).with('at #584085169')
        expect(harness.commands).to include('release')
      end

      it 'releases any leftover prepared spell after dispel_cloud dispel cast' do
        harness.replies = [target_ok]
        allow(dispel_spell).to receive(:cast) { harness.prepped_spell = 'Elemental Dispel' }

        action.dispel_cloud
        expect(dispel_spell).to have_received(:cast).with('at #303')
        expect(harness.commands).to include('release')
      end

      it 'releases any leftover prepared spell after dispel_cloud breeze/wind cast' do
        data.cloud = Struct.new(:id, :name).new('304', 'cloud of acidic mist')
        allow(breeze_spell).to receive(:cast) { harness.prepped_spell = 'Breeze' }

        action.dispel_cloud
        expect(breeze_spell).to have_received(:cast).with('at #304')
        expect(harness.commands).to include('release')
      end

      it 'breaks runestones with any weapon verb and stops immediately on shatter' do
        harness.replies = [target_ok]
        allow(EcleanseSpec::Harness::GameObj).to receive(:loot).and_return([data.runestone])
        calls = 0
        allow(EcleanseSpec::Harness::Lich::Util).to receive(:issue_command) do |cmd, start_rx, end_rx, **_opts|
          calls += 1
          expect(cmd).to eq('attack #202')
          expect('You slash the hovering runestone, knocking free a few chunks of pale stone!').to match(start_rx)
          expect('You punch the hovering runestone, knocking free a few chunks of pale stone!').to match(start_rx)
          expect('Light and hue depart the hovering runestone in a rainbowed flash.  It crashes to the ground and shatters into pale dust.').to match(end_rx)
          [
            'You slash the hovering runestone, knocking free a few chunks of pale stone!',
            'Light and hue depart the hovering runestone in a rainbowed flash.  It crashes to the ground and shatters into pale dust.'
          ]
        end

        action.avoid_runestone
        expect(calls).to eq(1)
        expect(data.runestone).to be_nil
      end

      it 'skips attacking a runestone that already left GameObj.loot before the swing' do
        harness.replies = [target_ok]
        allow(EcleanseSpec::Harness::GameObj).to receive(:loot).and_return([])
        expect(EcleanseSpec::Harness::Lich::Util).not_to receive(:issue_command)

        action.avoid_runestone
        expect(data.runestone).to be_nil
      end

      it 'breaks immediately on What were you referring to? during avoid_runestone' do
        harness.replies = [target_ok]
        allow(EcleanseSpec::Harness::GameObj).to receive(:loot).and_return([data.runestone])
        calls = 0
        allow(EcleanseSpec::Harness::Lich::Util).to receive(:issue_command) do |_cmd, start_rx, end_rx, **_opts|
          calls += 1
          expect('What were you referring to?').to match(start_rx)
          expect('What were you referring to?').to match(end_rx)
          ['What were you referring to?']
        end

        action.avoid_runestone
        expect(calls).to eq(1)
        expect(data.runestone).to be_nil
      end
    end
  end
end

RSpec.describe 'ecleanse loading its settings' do
  data_src = extract_lic_module(EcleanseSpec::SOURCE, 'Data', kind: 'class', source_path: EcleanseSpec::SOURCE_PATH)

  let(:data) do
    unknown = Struct.new(:known?).new(false)
    host = Module.new
    host.const_set(:Spell, Module.new { define_singleton_method(:[]) { |_number| unknown } })
    host.const_set(:Ecleanse, Module.new).const_set(:CappedCollection, Class.new)
    host.module_eval(data_src, EcleanseSpec::SOURCE_PATH)
    host::Data
  end

  { "'bigshot, eloot'" => %w[bigshot eloot go2], "'go2,eloot'" => %w[go2 eloot], "''" => %w[go2], '123' => %w[123 go2] }.each do |written, expected|
    it "reads Stop Scripts written as #{written} in ecleanse.yaml" do
      settings = YAML.unsafe_load(":stop_scripts: #{written}\n:safe_room: 228\n")
      expect(data.new(settings).settings[:script_list]).to eq(expected)
    end
  end
end

RSpec.describe 'ecleanse setup window' do
  setup_src = extract_lic_module(EcleanseSpec::SOURCE, 'Setup', kind: 'class', source_path: EcleanseSpec::SOURCE_PATH)

  # Lich's SettingsForm as far as start uses it: Save runs normalize over the
  # edited draft and returns it; Cancel or closing the window returns nil.
  form_class = Class.new do
    class << self
      attr_accessor :edits, :fields, :layout
    end

    def initialize(values:, normalize:, fields:, layout:, **)
      @values = values
      @normalize = normalize
      self.class.fields = fields
      self.class.layout = layout
    end

    def show = self
    def wait = self.class.edits && @normalize.call(@values.merge(self.class.edits))
  end

  let(:data_dir) { Dir.mktmpdir('ecleanse-setup') }
  let(:file) { File.join(data_dir, 'GSIV', 'Someone', 'ecleanse.yaml') }
  let(:messages) { [] }
  let(:form) { Class.new(form_class) }
  let(:known) { true }
  let(:host) do
    can = known
    ability = Module.new { define_singleton_method(:known?) { |_name| can } }
    maneuvers = ability.dup.tap { |m| m.define_singleton_method(:stun_maneuvers) { can ? 5 : 0 } }
    spell = Struct.new(:known?).new(can)
    Module.new.tap do |target|
      { CMan: maneuvers, Feat: ability, DATA_DIR: data_dir,
        Spell: Module.new { define_singleton_method(:[]) { |_number| spell } },
        Util: Module.new { define_singleton_method(:get_script_version) { '3.0.0' } },
        Script: Module.new { define_singleton_method(:current) { nil } },
        XMLData: Struct.new(:game).new('GSIV'), Char: Struct.new(:name).new('Someone') }.each { |name, value| target.const_set(name, value) }
      lich = target.const_set(:Lich, Module.new)
      lines = messages
      lich.const_set(:Messaging, Module.new { define_singleton_method(:msg) { |_style, text| lines << text } })
      lich.const_set(:WebUI, Module.new).const_set(:SettingsForm, form)
      target.module_eval(setup_src, EcleanseSpec::SOURCE_PATH)
      target::Setup.define_method(:respond) { |*| nil }
    end
  end
  # The settings as a character who has saved them once has them.
  let(:saved) { host::Setup.new({}).settings.dup }

  before { FileUtils.mkdir_p(File.dirname(file)) }

  after { FileUtils.rm_rf(data_dir) }

  def start(edits)
    form.edits = edits
    host::Setup.new(saved).start
  end

  it 'has every setting in the window once, but for the two it keeps itself' do
    start(nil)
    keys = form.fields.map { |field| field[:key] }
    expect(keys).to match_array(saved.keys - %i[version script_list])

    drawn = []
    page = Class.new { define_method(:method_missing) { |*, **, &block| block&.call } }.new
    form.layout.call(page, ->(_ui, key) { drawn << key }, ->(*, **) {})
    expect(drawn).to match_array(keys)
  end

  it 'writes nothing on Cancel' do
    expect(start(nil)).to be_nil
    expect(File).not_to exist(file)
    expect(messages.join).to include('WITHOUT saving')
  end

  it 'writes nothing on Save when nothing changed' do
    start({})
    expect(File).not_to exist(file)
    expect(messages.join).to include('No changes were made')
  end

  it 'writes the changed settings on Save' do
    start(safe_room: ' 228 ', dispel_magic: true)
    expect(YAML.unsafe_load_file(file)).to eq(saved.merge(safe_room: '228', dispel_magic: true))
  end

  it 'keeps at most one stun maneuver' do
    start(use_stance2: true, use_flee: true, use_hide: true)
    expect(YAML.unsafe_load_file(file).slice(:use_stance1, :use_stance2, :use_flee, :use_hide))
      .to eq(use_stance1: false, use_stance2: true, use_flee: false, use_hide: false)
  end

  context 'when the only ability the character knows is Divine Intervention (1635)' do
    let(:known) { false }

    before do
      host.const_get(:Spell).define_singleton_method(:[]) { |number| Struct.new(:known?).new(number == 1635) }
    end

    it 'offers only the cures beseech can do' do
      keys = %i[use_1635 cleanse_poison cleanse_disease cleanse_grounded cleanse_magical dispel_magic dispel_clouds use_stunned1040]
      result = start(keys.to_h { |key| [key, true] })
      expect(result.slice(*keys)).to eq(
        use_1635: true, cleanse_poison: true, cleanse_disease: true, cleanse_grounded: true, cleanse_magical: true,
        dispel_magic: false, dispel_clouds: false, use_stunned1040: false
      )
    end
  end

  it 'saves the telekinetic and webbing recovery options apart from physical disarms' do
    start(recover_disarmed: false, recover_telekinetic: true, recover_weapon_webbing: true)
    expect(YAML.unsafe_load_file(file)).to include(recover_disarmed: false, recover_telekinetic: true, recover_weapon_webbing: true)
  end

  it 'offers Stunman Stance1 from 3 ranks of Stun Maneuvers' do
    ranks = 2
    host.const_get(:CMan).define_singleton_method(:stun_maneuvers) { ranks }
    expect(start(use_stance1: true)).to include(use_stance1: false)
    ranks = 3
    expect(start(use_stance1: true)).to include(use_stance1: true)
  end

  context 'when the character knows none of the abilities' do
    let(:known) { false }

    it 'keeps options it cannot use off' do
      result = start(use_1635: true, use_flee: true, recover_disarmed: true)
      expect(result).to include(use_1635: false, use_flee: false, recover_disarmed: true)
    end
  end

  it 'does not warn about its constants when run again in a session' do
    warnings = StringIO.new
    original = [$stderr, $VERBOSE]
    $stderr = warnings
    $VERBOSE = true
    host.module_eval(setup_src, EcleanseSpec::SOURCE_PATH)
    expect(warnings.string).not_to include('already initialized')
  ensure
    $stderr, $VERBOSE = original
  end
end
