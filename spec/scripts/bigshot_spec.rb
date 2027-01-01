# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require_relative '../spec_helper'

# Specs for bigshot.lic. We do NOT load the .lic file: it needs the whole
# Lich runtime (Settings, XMLData, Spell, GTK, DRb ...). Instead the real
# method/class bodies are extracted from scripts/bigshot.lic and evaluated
# against stubs, so these specs exercise production code and fail if that
# code changes shape. Path lookup and loud-failure-on-miss extraction use
# the shared helpers in spec/spec_helper.rb.
#
# This file covers three independent slices of bigshot, each kept in its
# own namespaced module (BigshotPrioritySpec, BigshotCreatureAdapterSpec,
# BigshotLootingWatchSpec) with its own Harness rather than one shared
# harness:
#   - Priority Hunt targeting/ranking (BigshotPrioritySpec) needs a
#     Creature/GameObj pairing shaped around room rosters and ranking.
#   - The BigshotCreature adapter and native crtrStatus/HP/UCS reads
#     (BigshotCreatureAdapterSpec) need a richer CreatureInstance double
#     (statuses, flags, low_hp/fatal_crit/smote/ucs) that priority's tests
#     never touch.
#   - looting_watch's own-pause-vs-watched-script-pause race
#     (BigshotLootingWatchSpec) needs a Script double that can actually
#     block a thread, which has nothing to do with room state at all.
# Merging these into one shared harness would blur what each section is
# actually asserting and risk one section's stub state leaking into
# another's; keeping them separately namespaced (as they were as separate
# files) avoids that while still living under this repo's one-spec-per-
# script convention.
#
# Deliberately no NilClass patch here. Lich patches NilClass#method_missing to
# return nil (lich-5 lib/common/class_exts/nilclass.rb), which is what let the
# removed room-composition cache paper over nil comparisons. This code must not
# depend on that.
#
# Deliberately no shared GameObj stub from spec_helper.rb either: each
# section below nests its own GameObj inside its own Harness, per
# spec_helper.rb's own header note that a shared top-level GameObj stub
# would corrupt the real, top-level GameObj class spec/gameobj-data
# exercises directly.
#
# Phase 1 of the GameObj -> Creature/Combat migration moved the room-creature
# source of truth from GameObj.targets to Lich::Gemstone::Creature.targets,
# behind a BigshotCreature adapter that still exposes GameObj-shaped
# .status/.type (by delegating to the matching GameObj entry). This harness
# models both halves: a Creature stub standing in for the room roster, and a
# GameObj stub standing in for the matching entries the adapter falls back to.

module BigshotPrioritySpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  BIGSHOT_CREATURE_SRC = extract(/^class BigshotCreature\n.*?^end$/m, 'BigshotCreature')
  BS_TARGETS_SRC = extract(/^  def bs_targets\(\*filters\).*?^  end$/m, 'bs_targets')
  BS_HOSTILE_SRC = extract(/^  def bs_hostile_creatures\(\*filters\).*?^  end$/m, 'bs_hostile_creatures')
  UNREPORTED_TARGET_SRC = extract(/^  def unreported_target\?\(creature\).*?^  end$/m, 'unreported_target?')
  BS_ROOM_CREATURES_SRC = extract(/^  def bs_room_creatures\(\*filters\).*?^  end$/m, 'bs_room_creatures')
  PRIORITY_SRC = extract(/^  def priority\(target\).*?^  end$/m, 'priority')
  MATCHERS_SRC = extract(/^  def priority_matchers\n.*?^  end$/m, 'priority_matchers')
  RANK_SRC = extract(/^  def priority_rank\(npc, matchers\).*?^  end$/m, 'priority_rank')
  SORT_NPCS_SRC = extract(/^  def sort_npcs\(\).*?^  end$/m, 'sort_npcs')
  FIND_TARGET_SRC = extract(/^  def find_target\(target, just_entered = false\).*?^  end$/m, 'find_target')
  BOONS_SRC = extract(/^  def invalid_target_with_boons\(creature, assess = true\).*?^  end$/m,
                      'invalid_target_with_boons')
  DO_HUNT_RETARGET_SRC = extract(/^        if !priority\(target\)\n.*?^        end$/m,
                                 'do_hunt retarget block')
  FOLLOWER_RETARGET_SRC = extract(/^          if !\$bigshot_bandits && bs\.PRIORITY && !bs\.priority\(target\)\n.*?^          end$/m,
                                  'follower retarget block')
  EACHTARGET_SRC = extract(/^  def cmd_eachtarget\(command, npc\).*?^  end$/m, 'cmd_eachtarget')

  # GameObj-shaped fixture data (id/name/noun/type/status). Registered both as
  # the GameObj stub's lookup-by-id entry (what BigshotCreature#status/#type
  # fall back to) and as the source for the Creature stub's room roster, so a
  # single fixture describes "the same creature" the way both real systems
  # would report it.
  NpcFixture = Struct.new(:id, :name, :noun, :type, :status) do
    def to_s
      name
    end
  end

  class Harness
    # Stubs for the Lich globals the extracted bodies reach for. Nested here so
    # constant lookup inside the eval'd method bodies finds these, not the real
    # classes other specs load.

    # Minimal double for Lich::Gemstone::Creature::CreatureInstance. Only the
    # members id/noun/name are used by the method bodies extracted in this
    # file; crtr_flag?/has_status?/valid_target?/template are stubbed to
    # sensible defaults since nothing here reaches them (check_state_condition,
    # which does use them for the crtrStatus command checks, is not extracted
    # in this spec).
    FakeCreatureInstance = Struct.new(:id, :noun, :name, :flags) do
      def crtr_flag?(key)
        !!(flags || {})[key.to_sym]
      end

      def ever_hostile?
        !!(flags || {})[:ever_hostile]
      end

      def crtr_flags?
        !(flags || {}).empty?
      end

      def has_status?(_name)
        false
      end

      def valid_target?
        true
      end

      def template
        nil
      end
    end

    module Creature
      class << self
        attr_writer :room_targets

        def targets(*_filters)
          (@room_targets || []).dup
        end

        def in_room(*_filters)
          (@room_targets || []).dup
        end

        def [](id)
          (@room_targets || []).find { |c| c.id.to_i == id.to_i }
        end
      end
    end

    module GameObj
      class << self
        attr_writer :registry

        # Every fixture here is also a Creature instance, so the
        # bs_hostile_creatures GameObj bridge finds nothing to add - which is
        # what we want for the ranking tests.
        def targets
          []
        end

        def [](id)
          (@registry || {})[id]
        end
      end
    end

    module CharSettings
      class << self
        attr_accessor :store

        def [](key)
          store[key]
        end
      end
    end

    module XMLData
      class << self
        attr_accessor :current_target_id, :current_target_ids
      end
    end

    attr_accessor :PRIORITY, :TARGETS, :QUICKHUNT_TARGETS, :BOONS_IGNORE, :BOON_CACHE
    attr_reader :check_boons_calls, :fputs, :cmd_calls

    def initialize
      @PRIORITY = true
      @TARGETS = {}
      @QUICKHUNT_TARGETS = {}
      @BOONS_IGNORE = []
      @BOON_CACHE = {}
      @check_boons_calls = []
      @fputs = []
      @cmd_calls = []
      @unpickable = []
      @DEBUG_COMBAT = false
      @DEBUG_COMMANDS = false
      CharSettings.store = { 'untargetable' => [], 'targetable' => [] }
      GameObj.registry = {}
      Creature.room_targets = []
      XMLData.current_target_id = nil
      XMLData.current_target_ids = []
    end

    def fput(command)
      @fputs << command
      XMLData.current_target_id = Regexp.last_match(1) if command =~ /\Atarget #(\d+)\z/
    end

    # Records what cmd_eachtarget asks of cmd. The other half of the contract,
    # that cmd honours check_priority, is locked by a source expectation below.
    def cmd(command, npc = nil, _stance_dance = true, check_priority: true)
      @cmd_calls << { command: command, npc: npc, check_priority: check_priority }
    end

    # Registers each fixture as both a GameObj entry (what the BigshotCreature
    # adapter's .status/.type fall back to) and a Creature room-roster entry
    # (what bs_targets/bs_room_creatures/Creature.targets iterate).
    def room(*fixtures)
      GameObj.registry = fixtures.each_with_object({}) { |f, h| h[f.id] = f }
      # hostile so bs_hostile_creatures keeps them; these fixtures stand in for
      # live attackable creatures.
      Creature.room_targets = fixtures.map do |f|
        FakeCreatureInstance.new(f.id.to_i, f.noun, f.name, { hostile: true })
      end
    end

    def untargetable(*names)
      CharSettings.store['untargetable'] = names
    end

    # find_target refuses these, standing in for the reasons valid_target? can
    # reject a creature that priority cannot see (ignored boons, flee checks).
    def cannot_pick(name)
      @unpickable << name
    end

    def debug_msg(*); end

    # Stands in for the real check_boons, which sends "assess #id" to the game
    # on a cache miss. Recording calls lets us prove priority never gets here.
    def check_boons(creature)
      @check_boons_calls << creature.id
      @BOON_CACHE[creature.id]
    end

    # Stands in for valid_target?, which probes the game with "target #id".
    def valid_target?(target, _just_entered = false)
      return false if target.nil?

      !@unpickable.include?(target.name)
    end

    eval(BIGSHOT_CREATURE_SRC)
    eval(BS_TARGETS_SRC)
    eval(BS_HOSTILE_SRC)
    eval(UNREPORTED_TARGET_SRC)
    eval(BS_ROOM_CREATURES_SRC)
    eval(PRIORITY_SRC)
    eval(MATCHERS_SRC)
    eval(RANK_SRC)
    eval(SORT_NPCS_SRC)
    eval(FIND_TARGET_SRC)
    eval(BOONS_SRC)
    eval(EACHTARGET_SRC)

    # Runs the real do_hunt retarget block with target bound as a local.
    def do_hunt_retarget(target)
      instance_eval("lambda { |target| #{DO_HUNT_RETARGET_SRC}\n target }", __FILE__, __LINE__).call(target)
    end

    # Runs the real follower retarget block, which reaches the script through bs.
    def follower_retarget(target)
      eval("lambda { |bs, target| #{FOLLOWER_RETARGET_SRC}\n target }").call(self, target)
    end
  end

  module Creatures
    def mastiff
      NpcFixture.new('101', 'stone mastiff', 'mastiff', 'aggressive npc', nil)
    end

    def mystic
      NpcFixture.new('102', 'illoke mystic', 'mystic', 'aggressive npc', nil)
    end

    def giant
      NpcFixture.new('103', 'stone giant', 'giant', 'aggressive npc', nil)
    end

    def shaman
      NpcFixture.new('104', 'illoke shaman', 'shaman', 'aggressive npc boon', nil)
    end

    def troll
      NpcFixture.new('105', 'ice troll', 'troll', 'aggressive npc', nil)
    end

    def second_mastiff
      NpcFixture.new('106', 'stone mastiff', 'mastiff', 'aggressive npc', nil)
    end

    # From the reported thrash: order was valravn, angargeist, disir
    def valravn
      NpcFixture.new('280414583', 'eyeless black valravn', 'valravn', 'aggressive npc', nil)
    end

    def angargeist
      NpcFixture.new('280405751', 'roiling crimson angargeist', 'angargeist', 'aggressive npc', nil)
    end

    def disir
      NpcFixture.new('280394883', 'shining winged disir', 'disir', 'aggressive npc', nil)
    end

    def draugr
      NpcFixture.new('280394876', 'withered shadow-cloaked draugr', 'draugr', 'aggressive npc', nil)
    end
  end
end

RSpec.describe 'bigshot Priority Hunt' do
  include BigshotPrioritySpec::Creatures

  let(:bs) { BigshotPrioritySpec::Harness.new }

  before do
    $bigshot_bandits = false
    $bigshot_quick = false
    # user-ordered list: mystic outranks mastiff, which outranks giant
    bs.TARGETS = { 'illoke mystic' => 'f', 'stone mastiff' => 'f', 'stone giant' => 'd' }
  end

  describe '#priority' do
    it 'returns false when there is no target' do
      bs.room(mastiff)
      expect(bs.priority(nil)).to be false
    end

    it 'does not interrupt bandit hunting' do
      $bigshot_bandits = true
      bs.room(mystic, mastiff)
      expect(bs.priority(mastiff)).to be true
    end

    it 'does not interrupt when Priority Hunt is disabled' do
      bs.PRIORITY = false
      bs.room(mystic, mastiff)
      expect(bs.priority(mastiff)).to be true
    end

    it 'accepts the target when it is the highest ranked creature in the room' do
      bs.room(mastiff, giant)
      expect(bs.priority(mastiff)).to be true
    end

    it 'rejects the target when a higher ranked creature is in the room' do
      bs.room(mastiff, mystic)
      expect(bs.priority(mastiff)).to be false
    end

    it 'accepts the target when a lower ranked creature joins the room' do
      bs.room(mastiff)
      expect(bs.priority(mastiff)).to be true

      bs.room(mastiff, giant)
      expect(bs.priority(mastiff)).to be true
    end

    it 'rejects the target on a later call, after the same room was already evaluated' do
      bs.room(mastiff)
      expect(bs.priority(mastiff)).to be true

      bs.room(mastiff, mystic)
      expect(bs.priority(mastiff)).to be false
    end

    it 'keeps rejecting the target while the higher ranked creature stays in the room' do
      bs.room(mastiff, mystic)
      expect(Array.new(5) { bs.priority(mastiff) }).to eq([false, false, false, false, false])
    end

    it 'accepts the target again once the higher ranked creature is gone' do
      bs.room(mastiff, mystic)
      expect(bs.priority(mastiff)).to be false

      bs.room(mastiff)
      expect(bs.priority(mastiff)).to be true
    end

    it 'ignores creatures on the untargetable list' do
      bs.untargetable('illoke mystic')
      bs.room(mastiff, mystic)
      expect(bs.priority(mastiff)).to be true
    end

    it 'accepts the target when none of the configured creatures are in the room' do
      bs.room(troll)
      expect(bs.priority(troll)).to be true
    end

    it 'matches a list entry against the creature noun' do
      bs.TARGETS = { 'mystic' => 'f', 'stone mastiff' => 'f' }
      bs.room(mastiff, mystic)

      expect(bs.priority(mystic)).to be true
      expect(bs.priority(mastiff)).to be false
    end

    it 'anchors matching so a partial list entry cannot claim a creature find_target could not pick' do
      bs.TARGETS = { 'illoke' => 'a', 'stone mastiff' => 'f' }
      bs.room(mastiff, mystic)

      expect(bs.sort_npcs.map(&:name)).to eq(['stone mastiff'])
      expect(bs.priority(mastiff)).to be true
    end

    it 'never assesses boons, because a priority check must not send commands' do
      bs.BOONS_IGNORE = ['spell warded']
      bs.TARGETS = { 'illoke shaman' => 'a', 'stone mastiff' => 'f' }
      bs.room(mastiff, shaman)

      expect(bs.priority(mastiff)).to be false
      expect(bs.check_boons_calls).to be_empty
    end

    it 'skips creatures whose already-assessed boons are on the ignore list' do
      bs.BOONS_IGNORE = ['spell warded']
      bs.BOON_CACHE['104'] = ['spell warded']
      bs.TARGETS = { 'illoke shaman' => 'a', 'stone mastiff' => 'f' }
      bs.room(mastiff, shaman)

      expect(bs.priority(mastiff)).to be true
    end
  end

  describe 'rank comparison' do
    # Creature.targets is rebuilt from the room roster on every call, so the
    # current target can be momentarily missing from it (e.g. between XML
    # updates). Ranking off the list rather than off list membership keeps
    # that from handing the fight to a lower ranked creature.
    it 'keeps the current target when the target itself is missing from the roster' do
      bs.room(giant)
      expect(bs.priority(mastiff)).to be true
    end

    it 'switches when a higher ranked creature is in the roster and the target is not' do
      bs.room(mystic)
      expect(bs.priority(mastiff)).to be false
    end

    it 'prefers a listed creature over an unlisted target' do
      bs.room(giant)
      expect(bs.priority(troll)).to be false
    end

    it 'does not treat a second creature matching the same entry as an interrupt' do
      bs.room(mastiff, second_mastiff)
      expect(bs.priority(mastiff)).to be true
      expect(bs.priority(second_mastiff)).to be true
    end
  end

  describe 'the reported retarget thrash' do
    before do
      bs.TARGETS = { 'valravn' => 'a', 'angargeist' => 'b', 'disir' => 'c' }
    end

    it 'settles on the angargeist once the valravn is known to be untargetable' do
      bs.untargetable('eyeless black valravn')
      bs.room(angargeist, disir, valravn)

      expect(bs.priority(angargeist)).to be true
      expect(bs.do_hunt_retarget(angargeist).name).to eq('roiling crimson angargeist')
    end

    it 'does not hand the fight to the disir when the angargeist drops out of the roster' do
      bs.untargetable('eyeless black valravn')
      bs.room(disir)

      expect(bs.priority(angargeist)).to be true
      expect(bs.do_hunt_retarget(angargeist).name).to eq('roiling crimson angargeist')
    end

    it 'keeps the angargeist while the valravn is still unclassified but unpickable' do
      bs.room(angargeist, disir, valravn)
      bs.cannot_pick('eyeless black valravn')

      # the valravn outranks everything, so the check does report an interrupt
      expect(bs.priority(angargeist)).to be false
      # but selection cannot pick it, so the fight stays on the angargeist
      expect(bs.do_hunt_retarget(angargeist).name).to eq('roiling crimson angargeist')
    end
  end

  describe 'do_hunt retargeting' do
    it 'switches to the higher ranked creature when one arrives mid fight' do
      bs.room(mastiff, mystic)
      expect(bs.do_hunt_retarget(mastiff).name).to eq('illoke mystic')
    end

    it 'stays on the current target when nothing outranks it' do
      bs.room(mastiff, giant)
      expect(bs.do_hunt_retarget(mastiff).name).to eq('stone mastiff')
    end

    it 'keeps the current target when the higher ranked creature cannot be picked' do
      bs.room(mastiff, mystic)
      bs.cannot_pick('illoke mystic')

      expect(bs.find_target(nil)).to be_nil
      expect(bs.do_hunt_retarget(mastiff).name).to eq('stone mastiff')
    end
  end

  describe 'follower retargeting' do
    it 'switches to the higher ranked creature through the accessor, not an unset ivar' do
      bs.room(mastiff, mystic)
      expect(bs.follower_retarget(mastiff).name).to eq('illoke mystic')
    end

    it 'honours the follower Priority Hunt setting' do
      bs.PRIORITY = false
      bs.room(mastiff, mystic)
      expect(bs.follower_retarget(mastiff).name).to eq('stone mastiff')
    end

    it 'keeps the current target when the higher ranked creature cannot be picked' do
      bs.room(mastiff, mystic)
      bs.cannot_pick('illoke mystic')
      expect(bs.follower_retarget(mastiff).name).to eq('stone mastiff')
    end
  end

  describe 'eachtarget sweeps' do
    # From the reported log: routine "eachtarget wandolier guarded noreserve" in a
    # room holding an angargeist (rank 1), a disir (rank 2) and a draugr (rank 12).
    # Each creature was targeted and then skipped, because the per-creature cmd
    # call hit the priority gate.
    before do
      bs.TARGETS = { 'valravn' => 'b', 'angargeist' => 'a', 'disir' => 'b', 'draugr' => 'a' }
      bs.room(angargeist, draugr, disir)
    end

    it 'issues the command against every creature in the room, not only the highest ranked one' do
      bs.cmd_eachtarget('wandolier guarded noreserve', angargeist)

      expect(bs.cmd_calls.map { |call| call[:npc].name })
        .to eq(['roiling crimson angargeist', 'withered shadow-cloaked draugr', 'shining winged disir'])
    end

    it 'asks cmd to skip the priority gate for creatures inside the sweep' do
      bs.cmd_eachtarget('wandolier guarded noreserve', angargeist)

      expect(bs.cmd_calls.map { |call| call[:check_priority] }).to all(be false)
    end

    it 'restores the original target after the sweep' do
      bs.cmd_eachtarget('wandolier guarded noreserve', angargeist)

      expect(bs.fputs.last).to eq("target ##{angargeist.id}")
    end

    it 'still skips creatures that cannot be picked' do
      bs.cannot_pick('shining winged disir')
      bs.cmd_eachtarget('wandolier guarded noreserve', angargeist)

      expect(bs.cmd_calls.map { |call| call[:npc].name }).not_to include('shining winged disir')
    end

    it 'keeps the priority gate on every other cmd caller' do
      expect(BigshotPrioritySpec::SOURCE).to match(/^    return if check_priority && @PRIORITY && !priority\(npc\)$/)
      expect(BigshotPrioritySpec::SOURCE).to match(/^  def cmd\(command, npc = nil, stance_dance = true, check_priority: true\)$/)
    end
  end

  describe 'the removed room snapshot cache' do
    it 'leaves no reference to the room composition globals or the snapshot thread' do
      expect(BigshotPrioritySpec::SOURCE).not_to match(/current_room_npcs|room_npcs_last_check|npc_room_check/)
    end
  end
end

# Spec for bigshot.lic's Phase 2 native crtrStatus/HP/UCS reads.
#
# Same extraction-and-eval approach as BigshotPrioritySpec above, but a
# separate Harness: this section exercises a different slice of bigshot -
# the BigshotCreature adapter boundary and the helpers that read
# Combat::Tracker data (dead_or_gone?, gone?, creature_backed?,
# npc_has_status?, npc_crtr_flag?, npc_low_hp?, npc_fatal_crit?,
# npc_smote?, npc_ucs_position, npc_ucs_tierup, leader_target?) - rather
# than targeting/ranking. Kept independent of BigshotPrioritySpec's Harness
# so neither section's stub state can leak into the other.
module BigshotCreatureAdapterSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  BIGSHOT_CREATURE_SRC = extract(/^class BigshotCreature\n.*?^end$/m, 'BigshotCreature')
  BS_ROOM_CREATURES_SRC = extract(/^  def bs_room_creatures\(\*filters\).*?^  end$/m, 'bs_room_creatures')
  BS_HOSTILE_SRC = extract(/^  def bs_hostile_creatures\(\*filters\).*?^  end$/m, 'bs_hostile_creatures')
  UNREPORTED_TARGET_SRC = extract(/^  def unreported_target\?\(creature\).*?^  end$/m, 'unreported_target?')
  BS_TARGETS_SRC = extract(/^  def bs_targets\(\*filters\).*?^  end$/m, 'bs_targets')
  CREATURE_BACKED_SRC = extract(/^  def creature_backed\?\(npc\).*?^  end$/m, 'creature_backed?')
  DEAD_OR_GONE_SRC = extract(/^  def dead_or_gone\?\(npc\).*?^  end$/m, 'dead_or_gone?')
  GONE_SRC = extract(/^  def gone\?\(npc\).*?^  end$/m, 'gone?')
  NPC_HAS_STATUS_SRC = extract(/^  def npc_has_status\?\(npc, status_name\).*?^  end$/m, 'npc_has_status?')
  NPC_CRTR_FLAG_SRC = extract(/^  def npc_crtr_flag\?\(npc, flag\).*?^  end$/m, 'npc_crtr_flag?')
  NPC_FROZEN_SRC = extract(/^  def npc_frozen\?\(npc\).*?^  end$/m, 'npc_frozen?')
  NPC_PRONE_SRC = extract(/^  def npc_prone\?\(npc\).*?^  end$/m, 'npc_prone?')
  PRONE_CONSTS_SRC = extract(/^  PRONE \|\|=.*?^  PRONE_STATUSES \|\|=.*?$/m, 'PRONE constants')
  NPC_LOW_HP_SRC = extract(/^  def npc_low_hp\?\(npc, threshold = 25\).*?^  end$/m, 'npc_low_hp?')
  NPC_FATAL_CRIT_SRC = extract(/^  def npc_fatal_crit\?\(npc\).*?^  end$/m, 'npc_fatal_crit?')
  NPC_SMOTE_SRC = extract(/^  def npc_smote\?\(npc\).*?^  end$/m, 'npc_smote?')
  NPC_UCS_POSITION_SRC = extract(/^  def npc_ucs_position\(npc\).*?^  end$/m, 'npc_ucs_position')
  NPC_UCS_TIERUP_SRC = extract(/^  def npc_ucs_tierup\(npc\).*?^  end$/m, 'npc_ucs_tierup')
  LEADER_TARGET_SRC = extract(/^  def leader_target\?\n.*?^  end$/m, 'leader_target?')

  # Configurable double for CreatureInstance. statuses/flags start empty so
  # each test opts in only to the state it's asserting on - a status/flag
  # that isn't set behaves exactly like the real has_status?/crtr_flag?
  # default (false).
  FakeCreatureInstance = Struct.new(:id, :noun, :name, :statuses, :flags, :low_hp, :fatal_crit, :smote, :ucs_pos, :ucs_tierup, :valid_target_override) do
    def initialize(*)
      super
      self.statuses ||= []
      self.flags ||= {}
    end

    def has_status?(status_name)
      statuses.include?(status_name.to_s)
    end

    def crtr_flag?(key)
      !!flags[key.to_sym]
    end

    # lich-5's sticky "was <crtrStatus> ever hostile" flag. The stickiness
    # itself is lich-5's to test; here a test just sets flags[:ever_hostile].
    def ever_hostile?
      !!flags[:ever_hostile]
    end

    # Real CreatureInstance#crtr_flags? is true once any <crtrStatus> has
    # been seen; a key present as false still counts as seen.
    def crtr_flags?
      !flags.empty?
    end

    # Real CreatureInstance#valid_target? is false whenever the guessed
    # max_hp/damage_taken heuristic says #dead? - independently of the live
    # <crtrStatus> dead flag. valid_target_override lets a test put the
    # double into that same divergent state without a real damage model.
    def valid_target?
      return valid_target_override unless valid_target_override.nil?

      !crtr_flag?(:dead)
    end

    def template
      nil
    end

    def low_hp?(_threshold = 25)
      !!low_hp
    end

    def fatal_crit?
      !!fatal_crit
    end

    def smote?
      !!smote
    end

    def ucs_position
      ucs_pos
    end
  end

  # A bare GameObj-shaped double with no .creature accessor at all - what
  # leader_target? falls back to when GameObj.target has no matching Creature
  # registry entry, and the shape creature_backed? must recognize as false.
  RawGameObj = Struct.new(:id, :noun, :name, :status, :type) do
    def to_s
      name
    end
  end

  class Harness
    module Creature
      class << self
        attr_writer :room_targets, :registry

        def in_room(*_filters)
          (@room_targets || []).dup
        end

        def [](id)
          (@registry || {})[id.to_i]
        end
      end
    end

    module XMLData
      class << self
        attr_accessor :current_target_ids
      end
    end

    module GameObj
      class << self
        attr_accessor :target
        attr_accessor :registry
        attr_writer :target_list

        def [](id)
          (@registry || {})[id]
        end

        # Stands in for the real GameObj.targets, which bs_hostile_creatures
        # bridges from for creatures Creature cannot represent (bandits).
        def targets
          (@target_list || []).dup
        end
      end
    end

    def initialize
      Creature.room_targets = []
      Creature.registry = {}
      GameObj.registry = {}
      GameObj.target = nil
      GameObj.target_list = []
      XMLData.current_target_ids = []
    end

    # Registers a creature in both the Creature id registry and the current
    # room roster, wrapped for the methods under test the way bs_room_creatures
    # would wrap it.
    def room(*fake_creatures)
      Creature.room_targets = fake_creatures
      Creature.registry = fake_creatures.each_with_object({}) { |c, h| h[c.id] = c }
    end

    def wrap(fake_creature)
      BigshotCreature.new(fake_creature)
    end

    eval(BIGSHOT_CREATURE_SRC)
    eval(BS_ROOM_CREATURES_SRC)
    eval(BS_HOSTILE_SRC)
    eval(UNREPORTED_TARGET_SRC)
    eval(BS_TARGETS_SRC)
    eval(CREATURE_BACKED_SRC)
    eval(DEAD_OR_GONE_SRC)
    eval(GONE_SRC)
    eval(NPC_HAS_STATUS_SRC)
    eval(NPC_CRTR_FLAG_SRC)
    eval(PRONE_CONSTS_SRC)
    eval(NPC_FROZEN_SRC)
    eval(NPC_PRONE_SRC)
    eval(NPC_LOW_HP_SRC)
    eval(NPC_FATAL_CRIT_SRC)
    eval(NPC_SMOTE_SRC)
    eval(NPC_UCS_POSITION_SRC)
    eval(NPC_UCS_TIERUP_SRC)
    eval(LEADER_TARGET_SRC)
  end

  RSpec.describe 'BigshotCreature adapter and native crtrStatus/HP/UCS reads' do
    subject(:bs) { Harness.new }

    # bigshot's PRONE constant, as evaluated into the harness.
    def described_class_prone_regex
      Harness::PRONE
    end

    let(:goblin) { FakeCreatureInstance.new(201, 'goblin', 'a snarling goblin') }

    describe '#creature_backed?' do
      it 'is true for a BigshotCreature wrapping a real CreatureInstance' do
        expect(bs.creature_backed?(bs.wrap(goblin))).to be true
      end

      it 'is false for a bare GameObj-shaped double with no .creature accessor' do
        raw = RawGameObj.new('201', 'goblin', 'a snarling goblin', nil, 'aggressive npc')
        expect(bs.creature_backed?(raw)).to be false
      end

      it 'is false for nil' do
        expect(bs.creature_backed?(nil)).to be false
      end
    end

    describe '#status (BigshotCreature, no matching GameObj entry yet)' do
      it 'is "dead" when the live dead flag is set' do
        goblin.flags[:dead] = true
        bs.room(goblin)

        expect(bs.wrap(goblin).status).to eq('dead')
      end

      it 'is nil for a live, present creature' do
        bs.room(goblin)

        expect(bs.wrap(goblin).status).to be_nil
      end

      it 'does NOT synthesize "gone" from valid_target? for a live creature the damage heuristic misjudges' do
        # Regression guard: real CreatureInstance#valid_target? is false
        # whenever the guessed max_hp/damage_taken heuristic says #dead?,
        # independently of the live <crtrStatus> dead flag. Synthesizing
        # "gone" from that would feed straight into dead_or_gone?/gone? and
        # misreport a live creature - the exact failure mode this migration
        # exists to avoid (see the module-level migration notes).
        goblin.valid_target_override = false
        bs.room(goblin)

        expect(bs.wrap(goblin).status).to be_nil
        expect(bs.dead_or_gone?(bs.wrap(goblin))).to be false
        expect(bs.gone?(bs.wrap(goblin))).to be false
      end
    end

    describe '#dead_or_gone?' do
      it 'is true when the live dead flag is set, regardless of room presence' do
        goblin.flags[:dead] = true
        bs.room(goblin)

        expect(bs.dead_or_gone?(bs.wrap(goblin))).to be true
      end

      it 'does NOT report a live creature as gone merely because it dropped out of the room roster' do
        # Creature.clear_room fires on every room-objs refresh and only
        # re-registers an object when a fresh <crtrStatus> arrives for it or
        # its id is in the client's target dropdown. Treating roster absence
        # as death made bigshot abandon live creatures for a tick.
        bs.room # empty roster, but the creature is alive and has no dead flag

        expect(bs.dead_or_gone?(bs.wrap(goblin))).to be false
      end

      it 'is true when the GameObj status says gone' do
        bs.room(goblin)
        Harness::GameObj.registry = { '201' => RawGameObj.new('201', 'goblin', 'a snarling goblin', 'gone', nil) }

        expect(bs.dead_or_gone?(bs.wrap(goblin))).to be true
      end

      it 'is false for a live, present creature' do
        bs.room(goblin)

        expect(bs.dead_or_gone?(bs.wrap(goblin))).to be false
      end

      it 'falls back to the GameObj status regex for a non-creature-backed npc' do
        raw = RawGameObj.new('201', 'goblin', 'a snarling goblin', 'dead', 'aggressive npc')
        expect(bs.dead_or_gone?(raw)).to be true

        raw.status = nil
        expect(bs.dead_or_gone?(raw)).to be false
      end

      it 'is true for nil' do
        expect(bs.dead_or_gone?(nil)).to be true
      end
    end

    describe '#gone?' do
      it 'does NOT trivially return true for an already-dead creature still in the room' do
        # Regression guard: gone? must stay narrower than dead_or_gone? or the
        # dead_npcs loot loop (which only ever holds already-dead entries)
        # would skip every corpse instead of looting it.
        goblin.flags[:dead] = true
        bs.room(goblin)

        expect(bs.gone?(bs.wrap(goblin))).to be false
      end

      it 'is true once the GameObj status says gone, not merely on roster absence' do
        bs.room # roster absence alone must not count
        expect(bs.gone?(bs.wrap(goblin))).to be false

        Harness::GameObj.registry = { '201' => RawGameObj.new('201', 'goblin', 'a snarling goblin', 'gone', nil) }
        expect(bs.gone?(bs.wrap(goblin))).to be true
      end
    end

    describe '#npc_has_status?' do
      it 'reads the live status list' do
        goblin.statuses << 'stunned'

        expect(bs.npc_has_status?(bs.wrap(goblin), 'stunned')).to be true
        expect(bs.npc_has_status?(bs.wrap(goblin), 'webbed')).to be false
      end

      it 'degrades to false rather than raising for a non-creature-backed npc' do
        raw = RawGameObj.new('201', 'goblin', 'a snarling goblin', nil, nil)
        expect { bs.npc_has_status?(raw, 'stunned') }.not_to raise_error
        expect(bs.npc_has_status?(raw, 'stunned')).to be false
      end
    end

    describe '#npc_crtr_flag?' do
      it 'reads the live classification flags' do
        goblin.flags[:mini_boss] = true

        expect(bs.npc_crtr_flag?(bs.wrap(goblin), :mini_boss)).to be true
        expect(bs.npc_crtr_flag?(bs.wrap(goblin), :ascended)).to be false
      end
    end

    describe '#npc_frozen? ("frozen" is the immobilized status)' do
      it 'reads the native immobilized status, which the legacy string match misses' do
        # The room text renders this as "(immobile)", so GameObj's status
        # string never contains "frozen" for an XML-driven immobilize.
        goblin.statuses << 'immobilized'
        bs.room(goblin)
        Harness::GameObj.registry = { '201' => RawGameObj.new('201', 'goblin', 'a snarling goblin', 'immobile', nil) }

        expect(bs.npc_frozen?(bs.wrap(goblin))).to be true
      end

      it 'still honours the legacy GameObj "frozen" string as a fallback' do
        bs.room(goblin) # no immobilized status set
        Harness::GameObj.registry = { '201' => RawGameObj.new('201', 'goblin', 'a snarling goblin', 'frozen', nil) }

        expect(bs.npc_frozen?(bs.wrap(goblin))).to be true
      end

      it 'is false when the creature is neither' do
        bs.room(goblin)

        expect(bs.npc_frozen?(bs.wrap(goblin))).to be false
      end

      it 'is false for a nil npc rather than raising' do
        expect(bs.npc_frozen?(nil)).to be false
      end
    end

    describe '#npc_prone? (crtrStatus carries several statuses; GameObj.status carries one)' do
      it 'sees prone on a creature whose room text advertises a different status' do
        # Straight from a real feed line:
        #   <crtrStatus exist="153281570" hostile="1" stunned="1" prone="1" inferior="1"/>
        #   ...<a exist="153281570" noun="dybbuk">dybbuk</a> that appears stunned.
        # The parser assigns a single capture, so GameObj.status is "stunned"
        # even though the creature is also prone. The old regex also returned
        # true here (because "stunned" is itself in PRONE); this asserts the
        # native read reaches the same answer from the accurate source.
        dybbuk = FakeCreatureInstance.new(153281570, 'dybbuk', 'a dybbuk')
        dybbuk.flags[:hostile] = true
        dybbuk.flags[:inferior] = true
        dybbuk.statuses.push('stunned', 'prone')
        bs.room(dybbuk)
        Harness::GameObj.registry = {
          '153281570' => RawGameObj.new('153281570', 'dybbuk', 'a dybbuk', 'stunned', nil)
        }

        expect(bs.npc_prone?(bs.wrap(dybbuk))).to be true
      end

      it 'catches a prone creature whose single status annotation is NOT in the PRONE regex' do
        # The case the string match misses outright rather than by luck.
        creature = FakeCreatureInstance.new(501, 'dybbuk', 'a dybbuk')
        creature.statuses << 'prone'
        bs.room(creature)
        Harness::GameObj.registry = {
          '501' => RawGameObj.new('501', 'dybbuk', 'a dybbuk', 'disoriented', nil)
        }

        expect(bs.npc_prone?(bs.wrap(creature))).to be true
      end

      it 'treats immobilized as prone, covering frozen/entangled/held in place' do
        creature = FakeCreatureInstance.new(502, 'goblin', 'a snarling goblin')
        creature.statuses << 'immobilized'
        bs.room(creature)

        expect(bs.npc_prone?(bs.wrap(creature))).to be true
      end

      it 'agrees with the old regex on a prone-only creature, which really renders "lying down"' do
        # Measured from real GS4 logs: prone alone renders
        # "that is lying down.", so GameObj.status is "lying down" and the
        # old ^lying regex matched it too. Both paths must say true - this
        # guards against anyone "fixing" one of them apart from the other.
        creature = FakeCreatureInstance.new(503, 'worm', 'a carrion worm')
        creature.statuses << 'prone'
        bs.room(creature)
        Harness::GameObj.registry = {
          '503' => RawGameObj.new('503', 'worm', 'a carrion worm', 'lying down', nil)
        }

        expect(bs.npc_prone?(bs.wrap(creature))).to be true
      end

      it 'sees prone that the status string masks behind "dead"' do
        # The one masking case the string cannot express, from real logs:
        #   <crtrStatus ... hostile="1" dead="1" prone="1"/> ... "that appears dead."
        # dead_or_gone? gates before this matters, but the native read is
        # the only path that can see it.
        corpse = FakeCreatureInstance.new(504, 'fanatic', 'a triton fanatic')
        corpse.statuses << 'prone'
        corpse.flags[:dead] = true
        bs.room(corpse)
        Harness::GameObj.registry = {
          '504' => RawGameObj.new('504', 'fanatic', 'a triton fanatic', 'dead', nil)
        }

        wrapped = bs.wrap(corpse)
        expect(wrapped.status =~ described_class_prone_regex).to be_nil # string cannot see it
        expect(bs.npc_prone?(wrapped)).to be true
      end

      it 'falls back to the regex for an npc with no CreatureInstance behind it' do
        # Bridged bandits and leader_target?'s fallback have no statuses to
        # read, so the status string is all there is. "lying down" is the
        # room-players phrasing for the same state crtrStatus calls prone.
        raw = RawGameObj.new('88802', 'bandit', 'a grizzled bandit', 'lying down', nil)

        expect(bs.creature_backed?(raw)).to be false
        expect(bs.npc_prone?(raw)).to be true
      end

      it 'is false for an upright creature, and nil-safe' do
        bs.room(goblin)

        expect(bs.npc_prone?(bs.wrap(goblin))).to be false
        expect(bs.npc_prone?(nil)).to be false
      end
    end

    describe 'HP/UCS readers' do
      it 'npc_low_hp? reads the tracked low-HP state' do
        goblin.low_hp = true
        expect(bs.npc_low_hp?(bs.wrap(goblin))).to be true
      end

      it 'npc_fatal_crit? reads the tracked fatal-crit flag' do
        goblin.fatal_crit = true
        expect(bs.npc_fatal_crit?(bs.wrap(goblin))).to be true
      end

      it 'npc_smote? reads the tracked smite state' do
        goblin.smote = true
        expect(bs.npc_smote?(bs.wrap(goblin))).to be true
      end

      it 'npc_ucs_position/npc_ucs_tierup read the tracked UCS state' do
        goblin.ucs_pos = 2
        goblin.ucs_tierup = 'kick'

        wrapped = bs.wrap(goblin)
        expect(bs.npc_ucs_position(wrapped)).to eq(2)
        expect(bs.npc_ucs_tierup(wrapped)).to eq('kick')
      end

      it 'all degrade to a safe default rather than raising for a non-creature-backed npc' do
        raw = RawGameObj.new('201', 'goblin', 'a snarling goblin', nil, nil)

        expect(bs.npc_low_hp?(raw)).to be false
        expect(bs.npc_fatal_crit?(raw)).to be false
        expect(bs.npc_smote?(raw)).to be false
        expect(bs.npc_ucs_position(raw)).to be_nil
        expect(bs.npc_ucs_tierup(raw)).to be_nil
      end
    end

    describe '#leader_target?' do
      it 'returns nil when the client has no selected target' do
        Harness::GameObj.target = nil
        expect(bs.leader_target?).to be_nil
      end

      it 'wraps the selected target in BigshotCreature when a Creature registry entry exists' do
        bs.room(goblin)
        Harness::GameObj.target = RawGameObj.new('201', 'goblin', 'a snarling goblin', nil, nil)

        result = bs.leader_target?
        expect(bs.creature_backed?(result)).to be true
        expect(result.name).to eq('a snarling goblin')
      end

      it 'falls back to the raw GameObj when no Creature registry entry exists yet' do
        raw = RawGameObj.new('999', 'orc', 'a hulking orc', nil, nil)
        bs.room # instantiates bs (which resets GameObj.target) before we set it below
        Harness::GameObj.target = raw

        result = bs.leader_target?
        expect(bs.creature_backed?(result)).to be false
        expect(result).to equal(raw)
      end
    end

    describe 'targeting must not depend on Combat::Tracker HP estimates' do
      # CreatureInstance#valid_target? (and therefore Creature.targets) is
      # false once #dead? is true, where #dead? means
      # `max_hp - damage_taken <= 0`. damage_taken is accumulated by
      # Combat::Tracker from every damage number in the feed, is never reset,
      # and max_hp is often a guess (131 of 611 bundled templates carry
      # max_hp: nil -> fallback/400). Group hunting over-attributes damage
      # roughly per-member. If bigshot trusted that, a live creature would
      # silently vanish from its target list mid-fight.
      it 'keeps a creature the tracker believes is dead when the game has not flagged it dead' do
        tracker_thinks_dead = FakeCreatureInstance.new(301, 'kraken', 'an ancient kraken')
        tracker_thinks_dead.flags[:hostile] = true
        # simulates damage_taken >= max_hp with no <crtrStatus> dead flag
        def tracker_thinks_dead.valid_target? = false

        bs.room(tracker_thinks_dead)

        expect(bs.bs_hostile_creatures.map(&:id)).to include(301)
        expect(bs.bs_targets.map(&:id)).to include('301')
      end

      it 'drops a creature the game itself flags dead over <crtrStatus>' do
        really_dead = FakeCreatureInstance.new(302, 'goblin', 'a snarling goblin')
        really_dead.flags[:hostile] = true
        really_dead.flags[:dead] = true

        bs.room(really_dead)

        expect(bs.bs_hostile_creatures).to be_empty
      end

      it 'excludes appendages and animated decoys, as GameObj.targets did' do
        # These only ever lived in should_flee?/gameobj_npc_check inside
        # bigshot - neither is on the sort_npcs -> find_target selection path -
        # so dropping them here would let bigshot attack a severed limb.
        arm = FakeCreatureInstance.new(401, 'arm', 'severed troll arm')
        arm.flags[:hostile] = true
        # Real GS creature names carry no leading article (the bundled
        # templates are 'animated guardian', 'animated slush', ...), so
        # upstream's anchored /^animated\b/ does fire on them.
        decoy = FakeCreatureInstance.new(402, 'guardian', 'animated guardian')
        decoy.flags[:hostile] = true
        slush = FakeCreatureInstance.new(403, 'slush', 'animated slush')
        slush.flags[:hostile] = true
        kraken = FakeCreatureInstance.new(404, 'tentacle', 'ghostly kraken tentacle')
        kraken.flags[:hostile] = true

        bs.room(arm, decoy, slush, kraken)

        ids = bs.bs_hostile_creatures.map(&:id)
        expect(ids).not_to include(401)
        expect(ids).not_to include(402)
        # carve-outs upstream keeps, so we keep them too
        expect(ids).to include(403)
        expect(ids).to include(404)
      end

      it 'drops a non-hostile creature' do
        bystander = FakeCreatureInstance.new(303, 'child', 'a frightened child')

        bs.room(bystander)

        expect(bs.bs_hostile_creatures).to be_empty
      end

      it 'keeps a creature that turns sympathetic after being seen hostile' do
        # <crtrStatus> is a full snapshot, not a delta: casting Sympathy 1120
        # replaces a creature's hostile="1" with sympathetic="1" in the very
        # next tag - no hostile flag at all - even though it is still fully
        # engaged in combat. Requiring hostile alone made bigshot break off
        # mid-fight the instant Sympathy landed. lich-5's ever_hostile? is
        # what makes this trustworthy: the creature was seen hostile first.
        nymph = FakeCreatureInstance.new(304, 'nymph', 'a sea nymph')
        nymph.flags[:sympathetic] = true
        nymph.flags[:ever_hostile] = true
        bs.room(nymph)

        expect(bs.bs_hostile_creatures.map(&:id)).to include(304)
      end

      it 'drops a creature that is sympathetic but was never seen hostile' do
        # The failure mode ever_hostile? exists to prevent: sympathetic alone
        # is not proof of hostility, so a creature the game never once
        # flagged hostile must not become attackable just because it later
        # (or always) carries sympathetic.
        never_hostile = FakeCreatureInstance.new(306, 'nymph', 'a sea nymph')
        never_hostile.flags[:sympathetic] = true

        bs.room(never_hostile)

        expect(bs.bs_hostile_creatures).to be_empty
      end

      it 'keeps a fresh mount in the target dropdown that has sent no crtrStatus yet' do
        # Live capture: the rider's tag arrives with rider="1", but its
        # mastodon sends nothing until first harmed, even though it is in
        # the dropdown.
        mount = FakeCreatureInstance.new(437850810, 'mastodon', 'heavily armored battle mastodon')
        bs.room(mount)
        Harness::XMLData.current_target_ids = ['437850810']

        expect(bs.bs_hostile_creatures.map(&:id)).to include(437850810)
      end

      it 'drops a creature with no crtrStatus that is not in the target dropdown' do
        mount = FakeCreatureInstance.new(437850810, 'mastodon', 'heavily armored battle mastodon')
        bs.room(mount)

        expect(bs.bs_hostile_creatures).to be_empty
      end

      it 'trusts crtrStatus over the dropdown once the game has reported the creature' do
        # hostile present as false = the feed spoke and said "not hostile".
        calmed = FakeCreatureInstance.new(308, 'mastodon', 'heavily armored battle mastodon')
        calmed.flags[:hostile] = false
        bs.room(calmed)
        Harness::XMLData.current_target_ids = ['308']

        expect(bs.bs_hostile_creatures).to be_empty
      end

      it 'still drops a sympathetic creature the game flags dead, even if once hostile' do
        dead_sympathetic = FakeCreatureInstance.new(305, 'nymph', 'a sea nymph')
        dead_sympathetic.flags[:sympathetic] = true
        dead_sympathetic.flags[:ever_hostile] = true
        dead_sympathetic.flags[:dead] = true
        bs.room(dead_sympathetic)

        expect(bs.bs_hostile_creatures).to be_empty
      end
    end

    describe 'GameObj-only targets (bandits) must still reach the targeting pipeline' do
      # bandit_track manufactures its quarry with GameObj.new_npc after
      # scraping a manual "look", because bandits never appear in the normal
      # room feed. Creature.register is therefore never called for them, and
      # they could not carry crtr_flag?(:hostile) even if it were, since that
      # flag only ever comes from a <crtrStatus> tag they never send. Sourcing
      # targets purely from Creature silently broke $bigshot_bandits: the
      # bandit was found, added to XMLData.current_target_ids, and then never
      # targeted.
      let(:bandit) { RawGameObj.new('88801', 'bandit', 'a grizzled bandit', nil, 'aggressive npc') }

      it 'bridges in a GameObj target that Creature has no instance for' do
        bs.room # Creature knows about nothing at all
        Harness::GameObj.target_list = [bandit]

        expect(bs.bs_hostile_creatures).to include(bandit)
        expect(bs.bs_targets.map(&:id)).to include('88801')
      end

      it 'hands the bridged GameObj through unwrapped, and it degrades safely' do
        bs.room
        Harness::GameObj.target_list = [bandit]

        picked = bs.bs_targets.find { |t| t.id == '88801' }
        expect(picked).not_to be_nil # else the assertions below pass vacuously
        expect(picked).to equal(bandit) # handed through, not wrapped
        expect(bs.creature_backed?(picked)).to be false
        expect { bs.npc_has_status?(picked, 'stunned') }.not_to raise_error
        expect(bs.npc_has_status?(picked, 'stunned')).to be false
      end

      it 'does not double-list a creature Creature already knows about' do
        # Anything Creature can represent stays on the native roster, so the
        # stale client-dropdown behavior this migration escaped cannot leak
        # back in for ordinary creatures.
        goblin.flags[:hostile] = true
        bs.room(goblin)
        Harness::GameObj.target_list = [RawGameObj.new('201', 'goblin', 'a snarling goblin', nil, nil)]

        expect(bs.bs_hostile_creatures.size).to eq(1)
        expect(bs.bs_hostile_creatures.first).to equal(goblin)
      end
    end

    describe 'GameObj.npcs presence checks that must NOT be migrated to Creature.in_room' do
      # lib/common/xmlparser.rb only registers a room object into Creature
      # (and re-marks it present on every subsequent room-objs refresh, which
      # fires far more often than a full room change) when a live
      # <crtrStatus> tag arrives for it or its id is in the client's target
      # dropdown (XMLData.current_target_ids). GameObj.npcs has no such gate.
      # A corpse that stops getting <crtrStatus> updates post-mortem, or a
      # named-but-not-currently-hostile NPC (a bounty rescue target, a feared
      # creature that hasn't aggroed yet), can be a real, present room object
      # while invisible to Creature.in_room/bs_room_creatures. These specific
      # call sites were migrated to Creature.in_room and then reverted after
      # tracing that gate in the real parser source - this guards against a
      # future re-migration repeating the mistake without knowing why.
      it 'keeps loot()/need_to_loot?/should_flee?/the bounty child-rescue check on GameObj.npcs' do
        expect(SOURCE).to match(/dead_npcs = GameObj\.npcs\.find_all \{ \|i\| i\.status == 'dead' && i\.type !~ \/escort\/i \}/)
        expect(SOURCE).to match(/break unless GameObj\.npcs\.any\? \{ \|npc\| npc\.status == 'dead' && npc\.type !~ \/escort\/i \}/)
        expect(SOURCE).to match(/GameObj\.npcs\.any\? \{ \|i\| @ALWAYS_FLEE_FROM\.include\?\(i\.noun\) or @ALWAYS_FLEE_FROM\.include\?\(i\.name\) \}/)
        expect(SOURCE).to match(/GameObj\.npcs\.find \{ \|n\| n\.name =~ \/child\/i \}/)
        expect(SOURCE).to match(/GameObj\.npcs\.any\? \{ \|npc\| npc\.name =~ \/\\\\bchild\\\\b\/ \}/)
      end
    end
  end
end

# Spec for bigshot.lic's looting_watch pause handling.
#
# Regression covered: looting_watch used to check only the *watched*
# script's (eloot's) pause state, never bigshot's own. When something (e.g.
# ecleanse) paused bigshot and eloot back-to-back, looting_watch would
# notice eloot's pause and return to its caller immediately, without regard
# for bigshot's own pause - letting bigshot's thread run one more loop
# iteration and race eloot's own independently-resumed thread over the next
# corpse's Script.kill. The fix adds `Script.current` at the top of the
# loop, which is the idiom lich-5 uses elsewhere (echo, fput, ...) to block
# on the calling script's own pause.
#
# The stub Script.current models that blocking with a real Mutex/
# ConditionVariable rather than sleep-based polling, and the spec
# rendezvouses with the background thread through Queues so the assertions
# are deterministic instead of racing real wall-clock timing.
module BigshotLootingWatchSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  LOOTING_WATCH_SRC = extract_from_source(SOURCE, /^  def looting_watch\(script_ran\).*?^  end$/m,
                                          label: 'looting_watch', source_path: SOURCE_PATH)

  ScriptRef = Struct.new(:name)
  Item = Struct.new(:type)

  # Stand-in for Lich's Script class. #current models bigshot's own pause
  # enforcement (Script#wait_while_paused!) with a Mutex/ConditionVariable:
  # it blocks while the "self" script (bigshot) is paused, and pushes onto
  # an optional queue right before it starts waiting, so a spec can
  # rendezvous with that moment instead of guessing at timing.
  class ScriptRegistry
    def initialize(self_name:)
      @self_name = self_name
      @mutex = Mutex.new
      @cv = ConditionVariable.new
      @entries = {}
      @current_calls = 0
      @killed = []
    end

    attr_accessor :waiting_queue
    attr_reader :current_calls, :killed

    def add(name, paused: false, running: true)
      @entries[name] = { paused: paused, running: running }
    end

    def pause(name)
      @mutex.synchronize { @entries.fetch(name)[:paused] = true }
    end

    def unpause(name)
      @mutex.synchronize do
        @entries.fetch(name)[:paused] = false
        @cv.broadcast
      end
    end

    def paused?(name)
      @entries.fetch(name)[:paused]
    end

    def running?(name)
      @entries.fetch(name)[:running]
    end

    def kill(name)
      @entries.fetch(name)[:running] = false
      @killed << name
    end

    def current
      @mutex.synchronize do
        @current_calls += 1
        if @entries.fetch(@self_name)[:paused]
          @waiting_queue&.push(:waiting)
          @cv.wait(@mutex) while @entries.fetch(@self_name)[:paused]
        end
      end
      self
    end
  end

  module Harness
    module GameObj
      class << self
        attr_accessor :right_hand, :left_hand
      end
    end

    module Script
      class << self
        attr_accessor :registry

        def current
          registry.current
        end

        def paused?(name)
          registry.paused?(name)
        end

        def running?(name)
          registry.running?(name)
        end

        def kill(name)
          registry.kill(name)
        end
      end
    end

    class Runner
      eval(BigshotLootingWatchSpec::LOOTING_WATCH_SRC)
    end
  end
end

RSpec.describe 'bigshot looting_watch' do
  include BigshotLootingWatchSpec

  let(:registry) { BigshotLootingWatchSpec::ScriptRegistry.new(self_name: 'bigshot') }
  let(:eloot) { BigshotLootingWatchSpec::ScriptRef.new('eloot') }
  let(:runner) { BigshotLootingWatchSpec::Harness::Runner.new }

  before do
    registry.add('bigshot')
    registry.add('eloot')
    BigshotLootingWatchSpec::Harness::Script.registry = registry
    BigshotLootingWatchSpec::Harness::GameObj.right_hand = BigshotLootingWatchSpec::Item.new('')
    BigshotLootingWatchSpec::Harness::GameObj.left_hand = BigshotLootingWatchSpec::Item.new('')
    $bigshot_should_rest = false
    $rest_reason = nil
  end

  after do
    $bigshot_should_rest = false
    $rest_reason = nil
  end

  it 'blocks on its own (bigshot) pause even while the watched script is also paused, ' \
     'and only returns once bigshot is unpaused' do
    registry.pause('bigshot')
    registry.pause('eloot')

    waiting = Queue.new
    returned = Queue.new
    registry.waiting_queue = waiting

    thread = Thread.new do
      runner.looting_watch(eloot)
      returned.push(:done)
    end

    waiting.pop # blocks until the thread is parked inside Script.current

    expect(returned).to be_empty
    expect(registry.killed).to be_empty

    registry.unpause('bigshot')
    returned.pop # blocks until looting_watch actually returns

    thread.join
    # eloot is paused but idle (no box in hand, no rest flag), so the loop
    # exits without killing it - matches the pre-fix behavior for this half
    # of the condition once bigshot's own pause is no longer in the way.
    expect(registry.killed).to be_empty
  end

  it 'still breaks immediately on the watched script pausing when bigshot itself was never paused' do
    registry.pause('eloot')

    runner.looting_watch(eloot)

    expect(registry.current_calls).to eq(1)
    expect(registry.killed).to be_empty
  end

  it 'kills the watched script when it stops running, independent of pause state' do
    registry.unpause('eloot')
    registry.kill('eloot')

    runner.looting_watch(eloot)

    expect(registry.current_calls).to eq(1)
  end

  it 'sets $bigshot_should_rest and the box reason when a box is in hand and eloot is paused' do
    registry.pause('eloot')
    BigshotLootingWatchSpec::Harness::GameObj.right_hand = BigshotLootingWatchSpec::Item.new('box')

    runner.looting_watch(eloot)

    expect($bigshot_should_rest).to be true
    expect($rest_reason).to eq("Box in hand, couldn't store")
    expect(registry.killed).to eq(['eloot'])
  end

  it 'kills the watched script when $bigshot_should_rest is already set and it is still running' do
    registry.unpause('eloot')
    $bigshot_should_rest = true

    runner.looting_watch(eloot)

    expect(registry.killed).to eq(['eloot'])
  end
end

# Spec for bigshot.lic's ES/EB/EC/ED Effects command checks, including the
# optional seconds-left suffix (e.g. ES"Animate Dead"60).
module BigshotEffectsCheckSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  EFFECTS_CHECK_SRC = extract_from_source(SOURCE, /^  def effects_check\(modifier\).*?^  end$/m,
                                          label: 'effects_check', source_path: SOURCE_PATH)

  # Stand-in for a Lich::Gemstone::Effects::Registry, keyed by effect name
  # to seconds remaining. Like the real one, a Regexp matches the first key
  # and time_left is in minutes.
  class FakeRegistry
    attr_accessor :seconds_left

    def initialize
      @seconds_left = {}
    end

    def active?(pattern)
      !find(pattern).nil?
    end

    def time_left(pattern)
      (find(pattern) || 0) / 60.0
    end

    private

    def find(pattern)
      @seconds_left.find { |name, _| name =~ pattern }&.last
    end
  end

  module Effects
    Spells = FakeRegistry.new
    Buffs = FakeRegistry.new
    Cooldowns = FakeRegistry.new
    Debuffs = FakeRegistry.new
  end

  class Harness
    eval(EFFECTS_CHECK_SRC)
  end
end

RSpec.describe 'bigshot Effects command checks' do
  let(:bs) { BigshotEffectsCheckSpec::Harness.new }
  let(:spells) { BigshotEffectsCheckSpec::Effects::Spells }

  before do
    BigshotEffectsCheckSpec::Effects.constants.each do |c|
      BigshotEffectsCheckSpec::Effects.const_get(c).seconds_left = {}
    end
  end

  it 'returns nil for a modifier that is not an Effects check' do
    expect(bs.effects_check('thp66')).to be_nil
  end

  context 'without a seconds suffix' do
    it 'skips ES when the spell is down and runs it when up' do
      expect(bs.effects_check('ES"Animate Dead"')).to be true
      spells.seconds_left['Animate Dead'] = 5
      expect(bs.effects_check('ES"Animate Dead"')).to be false
    end

    it 'inverts for !ES' do
      expect(bs.effects_check('!ES"Animate Dead"')).to be false
      spells.seconds_left['Animate Dead'] = 5
      expect(bs.effects_check('!ES"Animate Dead"')).to be true
    end

    it 'reads the matching registry for EB/EC/ED' do
      BigshotEffectsCheckSpec::Effects::Buffs.seconds_left['Empowered (+30)'] = 30
      BigshotEffectsCheckSpec::Effects::Cooldowns.seconds_left['Coup de Grace'] = 30
      BigshotEffectsCheckSpec::Effects::Debuffs.seconds_left['Poisoned'] = 30

      expect(bs.effects_check('EB"Empowered"')).to be false
      expect(bs.effects_check('!EC"Coup de Grace"')).to be true
      expect(bs.effects_check('ed"poisoned"')).to be false
      expect(bs.effects_check('ES"Empowered"')).to be true
    end
  end

  context 'with a seconds suffix' do
    it 'ES"x"60 runs only when the spell is up with at least 60 seconds left' do
      expect(bs.effects_check('ES"Animate Dead"60')).to be true
      spells.seconds_left['Animate Dead'] = 59
      expect(bs.effects_check('ES"Animate Dead"60')).to be true
      spells.seconds_left['Animate Dead'] = 60
      expect(bs.effects_check('ES"Animate Dead"60')).to be false
    end

    it '!ES"x"60 runs when the spell is down or has under 60 seconds left' do
      expect(bs.effects_check('!ES"Animate Dead"60')).to be false
      spells.seconds_left['Animate Dead'] = 59
      expect(bs.effects_check('!ES"Animate Dead"60')).to be false
      spells.seconds_left['Animate Dead'] = 600
      expect(bs.effects_check('!ES"Animate Dead"60')).to be true
    end
  end
end

# The once/room command registry is per-room state. It is cleared in
# reset_variables(moved = true), which prepare_for_movement runs on the
# leader and, via the :PREP_REST event, on every follower.
module BigshotCommandRegistrySpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  RESET_VARIABLES_SRC = extract(/^  def reset_variables\(moved = true\).*?^  end$/m, 'reset_variables')
  PREPARE_FOR_MOVEMENT_SRC = extract(/^  def prepare_for_movement\(move_signs = true\).*?^  end$/m,
                                     'prepare_for_movement')
  # Fails loudly if the follower loop stops routing :PREP_REST here.
  extract(/^      elsif \(event\.type == :PREP_REST\)\n        bs\.prepare_for_movement$/, 'follower :PREP_REST handler')

  class Followers
    attr_reader :events

    def initialize
      @events = []
    end

    def add_event(type)
      @events << type
    end

    def roundtime?
      false
    end
  end

  class Harness
    attr_accessor :COMMANDS_REGISTRY, :leading, :followers

    def initialize(leading:)
      @leading = leading
      @followers = Followers.new
      @COMMANDS_REGISTRY = { 123 => { 'depress(room)' => Time.now } }
      @DEBUG_SYSTEM = @DEBUG_COMBAT = false
    end

    def debug_msg(*); end
    def change_stance(*); end
    def cast_signs(*); end
    def wait_while; end
    def sleep(*); end

    def leading?
      @leading
    end

    def solo?
      false
    end

    class_eval(RESET_VARIABLES_SRC)
    class_eval(PREPARE_FOR_MOVEMENT_SRC)
  end
end

RSpec.describe 'bigshot once/room command registry' do
  it 'is cleared when a follower handles :PREP_REST' do
    bs = BigshotCommandRegistrySpec::Harness.new(leading: false)
    bs.prepare_for_movement
    expect(bs.COMMANDS_REGISTRY).to eq({})
  end

  it 'is cleared on the leader, which sends :PREP_REST to followers' do
    bs = BigshotCommandRegistrySpec::Harness.new(leading: true)
    bs.prepare_for_movement
    expect(bs.COMMANDS_REGISTRY).to eq({})
    expect(bs.followers.events).to eq([:PREP_REST])
  end

  it 'is kept when only the target changes in the same room' do
    bs = BigshotCommandRegistrySpec::Harness.new(leading: false)
    bs.reset_variables(false)
    expect(bs.COMMANDS_REGISTRY.keys).to eq([123])
  end
end

# cast_signs walks the "signs" setting. Entries can carry extra spell options
# after the number ("520 fire", "605 evoke"); those go out through cast_spell
# as an incant. Group evokes need lore ranks, fall back to a plain cast when
# solo, and spells with a group cooldown evoke while any member is ready
# rather than while the spell is down on the caster.
module BigshotCastSignsSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  CAST_SIGNS_SRC = extract(/^  def cast_signs\(single_cast = false\).*?^  end$/m, 'cast_signs')
  CAST_SPELL_SRC = extract(/^  def cast_spell\(.*?^  end$/m, 'cast_spell')

  # The real cast-proc text Lich runs for a spell, from effect-list.xml.
  def self.cast_proc(num)
    require 'rexml/document'
    @effect_list ||= REXML::Document.new(File.read(find_lic_source('effect-list.xml', from: __dir__)))
    REXML::XPath.first(@effect_list, "//spell[@number='#{num}']/cast-proc")&.text or
      raise "no cast-proc for #{num} in effect-list.xml"
  end

  HINDRANCE = '[Spell Hindrance for Robe is 5% with current Lore ranks.]'

  class Harness
    module Char
      class << self
        attr_accessor :mana
      end
    end

    module Stats
      class << self
        attr_accessor :prof, :level
      end
    end

    module Skills
      class << self
        attr_accessor :slblessings, :elair
      end
    end

    module UserVars
      class << self
        attr_accessor :element
      end
    end

    # Bigshot's own follower tracker. Inside Bigshot a bare Group means this,
    # not the game group, so the code under test must name
    # Lich::Gemstone::Group; a bare Group.members raises here as it does live.
    class Group; end

    module Lich
      module Gemstone
        module Group
          class << self
            attr_accessor :members, :ready

            # Names a group casting would reach now; defaults to every member.
            def spell_cooldown_ready(spell)
              (ready || {}).fetch(spell.num) { members }
            end
          end
        end
      end
    end

    module Effects
      class Registry
        attr_accessor :names

        def active?(name)
          (names || []).include?(name)
        end
      end

      Cooldowns = Registry.new
      Buffs = Registry.new
    end

    # Spell double: records each cast call and spends the mana, so the
    # hindrance retry loop sees mana drop the way it does in game. With a
    # cast_proc set, cast evals it the way Lich's Spell#cast does (target as
    # a local, options never passed in) and records the commands it sends.
    class Spell
      class << self
        def book
          @book ||= {}
        end

        def [](num)
          book[num.to_i] ||= new(num.to_i)
        end
      end

      attr_accessor :num, :name, :known, :active, :mana_cost, :affordable, :group_cooldown, :last_cast, :results,
                    :cast_proc
      attr_reader :calls, :sent

      def initialize(num)
        @num = num
        @name = "Spell #{num}"
        @known = true
        @active = false
        @mana_cost = 5
        @affordable = true
        @last_cast = Time.at(0)
        @calls = []
        @sent = []
        @results = []
      end

      def known? = known
      def active? = active
      def affordable? = affordable

      def cast(*args)
        return record(:cast, *args) unless cast_proc

        target = args.first # rubocop:disable Lint/UselessAssignment -- read by the eval'd cast-proc
        record(:cast_proc, *args)
        eval(cast_proc) # mirrors Lich's Spell#cast
      end

      # Lich's force_incant is cast(nil, ...), so a cast-proc runs with no target
      def force_incant(extra = nil)
        return cast(nil) if cast_proc

        record(:force_incant, extra)
      end

      private

      def checkprep
        'None'
      end

      def dothistimeout(cmd, *)
        @sent << cmd
        'A layer of raw elemental energy forms around you.'
      end

      def record(*call)
        @calls << call
        Char.mana -= mana_cost
        results.shift || 'You gesture.'
      end
    end

    attr_accessor :SIGNS, :bard_renewal_cost

    def initialize(signs)
      @SIGNS = signs
      @DEBUG_COMMANDS = false
      @CHECK_FAVOR = false
      @USE_WRACKING = false
      @bard_renewal_cost = 0
    end

    def debug_msg(*); end
    def wrack; end

    def dead?
      false
    end

    def bard_renewal
      @bard_renewal_cost
    end

    class_eval(CAST_SPELL_SRC)
    class_eval(CAST_SIGNS_SRC)
  end
end

RSpec.describe 'bigshot cast_signs' do
  let(:h) { BigshotCastSignsSpec::Harness }

  before do
    h::Spell.book.clear
    h::Char.mana = 100
    h::Stats.prof = 'Cleric'
    h::Skills.slblessings = 0
    h::Skills.elair = 0
    h::Lich::Gemstone::Group.members = []
    h::Lich::Gemstone::Group.ready = nil
    h::Effects::Cooldowns.names = []
  end

  def cast_signs(*signs, single_cast: false)
    h.new(signs).cast_signs(single_cast)
  end

  def calls(num)
    h::Spell[num].calls
  end

  def group!(*names)
    h::Lich::Gemstone::Group.members = names
  end

  context 'with a plain spell number' do
    it 'casts it with no arguments, as before' do
      cast_signs('9903')
      expect(calls(9903)).to eq([[:cast]])
    end

    it 'skips a spell that is already active' do
      h::Spell[9903].active = true
      cast_signs('9903')
      expect(calls(9903)).to be_empty
    end

    it 'stops after the first cast with single_cast' do
      cast_signs('9903', '9904', single_cast: true)
      expect(calls(9903)).to eq([[:cast]])
      expect(calls(9904)).to be_empty
    end
  end

  context 'with extra spell options' do
    it 'incants the spell with them' do
      cast_signs('503 open')
      expect(calls(503)).to eq([[:force_incant, 'open']])
    end

    it 'applies the 515 mana check to the parsed spell number' do
      h::Spell[597].active = true
      h::Spell[520].mana_cost = 10
      h::Char.mana = 12
      cast_signs('520 fire')
      expect(calls(520)).to be_empty
    end
  end

  # Spell#cast runs a cast-proc in place of its own incant, and the proc never
  # sees the options, only the target. Mage Armor's proc reads the element
  # from the target, falling back to UserVars.element.
  describe 'Mage Armor (520), through its real cast-proc' do
    before do
      h::Spell[520].cast_proc = BigshotCastSignsSpec.cast_proc(520)
      h::UserVars.element = 'water'
    end

    it 'sends the element from the entry, not UserVars.element' do
      cast_signs('520 fire')
      expect(h::Spell[520].sent).to eq(['incant 520 fire'])
    end

    it 'still uses UserVars.element for a plain 520' do
      cast_signs('520')
      expect(h::Spell[520].sent).to eq(['incant 520 water '])
    end
  end

  describe 'Barkskin (605) evoke' do
    before { h::Skills.slblessings = 50 }

    it 'evokes for the group with 50 SL:Blessings ranks' do
      group!('Grhim')
      cast_signs('605 evoke')
      expect(calls(605)).to eq([[:force_incant, 'evoke']])
    end

    it 'plain-casts when solo' do
      cast_signs('605 evoke')
      expect(calls(605)).to eq([[:cast]])
    end

    it 'plain-casts when short on ranks' do
      group!('Grhim')
      h::Skills.slblessings = 49
      cast_signs('605 evoke')
      expect(calls(605)).to eq([[:cast]])
    end

    it 'skips the evoke under 15 mana' do
      group!('Grhim')
      h::Char.mana = 14
      cast_signs('605 evoke')
      expect(calls(605)).to be_empty
    end

    it 'stops retrying a hindered evoke below 15 mana, not 5' do
      group!('Grhim')
      h::Char.mana = 20
      h::Spell[605].results = [BigshotCastSignsSpec::HINDRANCE] * 5
      cast_signs('605 evoke')
      # 20 -> 15 (still covers 15), retry -> 10, short for an evoke: stop
      expect(calls(605).size).to eq(2)
    end

    it 'prices the 515 cooldown penalty on the 15-mana evoke, not the 5-mana cast' do
      group!('Grhim')
      h::Spell[597].active = true
      { 17 => 0, 19 => 0, 20 => 1 }.each do |mana, casts|
        h::Spell[605].calls.clear
        h::Char.mana = mana
        cast_signs('605 evoke')
        expect(calls(605).size).to eq(casts), "at #{mana} mana"
      end
    end

    it 'skips while Barkskin is on cooldown' do
      group!('Grhim')
      h::Effects::Cooldowns.names = ['Barkskin']
      cast_signs('605 evoke')
      expect(calls(605)).to be_empty
    end
  end

  describe 'group evokes with a group cooldown (211, 215, 219, 506)' do
    {
      211 => [:slblessings, 25],
      215 => [:slblessings, 35],
      219 => [:slblessings, 50],
      506 => [:elair, 50]
    }.each do |num, (lore, ranks)|
      context "#{num} evoke" do
        before do
          h::Spell[num].group_cooldown = 180
          h::Spell[num].active = true # our own long self-cast is up
          h::Skills.public_send("#{lore}=", ranks)
          group!('Grhim', 'Dicate')
        end

        it 'evokes while a member is off cooldown, even with our own self-cast up' do
          h::Lich::Gemstone::Group.ready = { num => ['Dicate'] }
          cast_signs("#{num} evoke")
          expect(calls(num)).to eq([[:force_incant, 'evoke']])
        end

        it 'waits while every member is on cooldown' do
          h::Lich::Gemstone::Group.ready = { num => [] }
          cast_signs("#{num} evoke")
          expect(calls(num)).to be_empty
        end

        it "plain-casts below #{ranks} ranks once our own cast is down" do
          h::Skills.public_send("#{lore}=", ranks - 1)
          h::Spell[num].active = false
          cast_signs("#{num} evoke")
          expect(calls(num)).to eq([[:cast]])
        end
      end
    end

    it 'checks EL:Air, not SL:Blessings, for 506' do
      h::Spell[506].group_cooldown = 240
      h::Skills.slblessings = 100
      group!('Grhim')
      cast_signs('506 evoke')
      expect(calls(506)).to eq([[:cast]])
    end

    it 'still skips 211 while we are on our own Bravery cooldown' do
      h::Spell[211].group_cooldown = 180
      h::Spell[211].name = 'Bravery'
      h::Effects::Cooldowns.names = ['Bravery']
      h::Skills.slblessings = 25
      group!('Grhim')
      cast_signs('211 evoke')
      expect(calls(211)).to be_empty
    end
  end

  describe 'hindrance retries' do
    before { h::Spell[9903].results = [BigshotCastSignsSpec::HINDRANCE] * 5 }

    it 'retries up to 3 times' do
      cast_signs('9903')
      expect(calls(9903).size).to eq(3)
    end

    it 'stops once mana would dip into the Bard song renewal reserve' do
      h::Stats.prof = 'Bard'
      h::Char.mana = 30
      bs = h.new(['9903'])
      bs.bard_renewal_cost = 20
      bs.cast_signs
      # 30 -> 25 (still covers 20 + 5), retry -> 20, below the reserve: stop
      expect(calls(9903).size).to eq(2)
    end
  end
end

# cmd_wand waves from your hands unless the command says "reserve", which
# moves the wand into the RESERVE slot first (the reverse of cmd_wandolier,
# which uses RESERVE unless told "noreserve"). It also takes a stance word.
module BigshotWandSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  CMD_WAND_SRC = extract(/^  def cmd_wand\(target, args = nil\).*?^  end$/m, 'cmd_wand')
  WAND_NAME_PATTERN_SRC = extract(/^  def wand_name_pattern\(name\).*?^  end$/m, 'wand_name_pattern')
  # cmd_wandolier must share the escaped matcher rather than build its own.
  extract(/^  def cmd_wandolier\(target, args\)(?:(?!^  end$).)*wand_name_pattern\(@WAND\[\$bigshot_wand\]\)/m,
          'cmd_wandolier uses wand_name_pattern')
  DISPATCH_SRC = extract(/^    elsif \(command =~ (\/\^wand\\b.*?\/i)\)\n      cmd_wand\(npc, \$1\)$/, 'cmd wand dispatch')
  DISPATCH_RE = Regexp.new(DISPATCH_SRC[/\/(\^wand.*?)\/i/, 1], Regexp::IGNORECASE)
  # Fails loudly if the out-of-mana fallback stops calling cmd_wand with no args.
  extract(/^      if \(@WAND_IF_OOM\)\n        cmd_wand\(target\); return;$/, 'wand_if_oom fallback')
  # Fails loudly if rest stops starting the next hunt back on the first wand type.
  extract(/^  def rest\(\)(?:(?!^  end$).)*^    \$bigshot_wand = 0$/m, 'rest resets wand index')

  Item = Struct.new(:id, :name)
  Target = Struct.new(:id)

  class Harness
    class GameObj
      class << self
        attr_accessor :right_hand, :left_hand, :reserve
      end
    end

    attr_accessor :FRESH_WAND_CONTAINER, :DEAD_WAND_CONTAINER, :WAND, :wave_result
    attr_reader :sent, :stances, :messages

    def initialize(wands_in_container: [Item.new('100', 'oaken wand')])
      @FRESH_WAND_CONTAINER = 'cloak'
      @DEAD_WAND_CONTAINER = nil
      @WAND = ['oaken wand']
      @HUNTING_STANCE = 'defensive'
      @container = wands_in_container.dup
      @sent = []
      @stances = []
      @messages = []
      @wave_result = 'd100 roll'
      GameObj.right_hand = Item.new(nil, 'Empty')
      GameObj.left_hand = Item.new(nil, 'Empty')
      GameObj.reserve = []
      $bigshot_wand = 0
    end

    def debug_msg(*); end
    def message(_color, text) = @messages << text
    def change_stance(stance) = @stances << stance
    def bs_put(cmd) = @sent << cmd

    def fput(cmd)
      @sent << cmd
      GameObj.reserve ||= [] if cmd == 'reserve list'
      return unless cmd =~ /^reserve #(\d+)$/

      held = GameObj.right_hand
      return unless held.id == Regexp.last_match(1)

      @reserved = held
      GameObj.reserve << held unless reserve_list_stale
      GameObj.right_hand = Item.new(nil, 'Empty')
    end

    def dothistimeout(cmd, _timeout, _pattern)
      @sent << cmd
      return clear_reserve(Regexp.last_match(1)) if cmd =~ /^reserve clear #(\d+)$/

      wand = @container.find { |w| cmd.include?(w.name) }
      return 'Get what?' unless wand

      @container.delete(wand)
      GameObj.right_hand = wand
      get_reply || "You remove #{wand.name}."
    end

    attr_accessor :hands_full, :reserve_list_stale

    # RESERVE CLEAR moves the item back into a hand, if one is free
    def clear_reserve(id)
      item = GameObj.reserve.find { |o| o.id == id } || (@reserved if @reserved&.id == id)
      return nil if item.nil? || hands_full

      GameObj.reserve.delete(item)
      GameObj.right_hand = item
      "You remove #{item.name} from your reserves and hold it in your hand."
    end

    def get_res(cmd, _pattern)
      @sent << cmd
      @wave_result
    end

    attr_accessor :get_reply

    class_eval(WAND_NAME_PATTERN_SRC)
    class_eval(CMD_WAND_SRC)
  end
end

RSpec.describe 'bigshot cmd_wand' do
  let(:bs) { BigshotWandSpec::Harness.new }
  let(:target) { BigshotWandSpec::Target.new('555') }

  after do
    $bigshot_wand = 0
    $bigshot_should_rest = nil
    $rest_reason = nil
  end

  describe 'command parsing' do
    it 'passes stance and reserve tokens through to cmd_wand' do
      expect('wand guarded reserve'[BigshotWandSpec::DISPATCH_RE, 1].split).to eq(%w[guarded reserve])
    end

    it 'still matches a bare "wand"' do
      expect('wand'[BigshotWandSpec::DISPATCH_RE, 1]).to eq('')
    end

    it 'does not swallow "wandolier"' do
      expect('wandolier guarded').not_to match(BigshotWandSpec::DISPATCH_RE)
    end
  end

  describe 'plain "wand" (the default)' do
    it 'gets the wand, waves it from your hand at the target and never touches RESERVE' do
      bs.cmd_wand(target)

      expect(bs.sent).to eq(['get oaken wand from my cloak', 'wave #100 at #555'])
      expect(bs.class::GameObj.right_hand.id).to eq('100')
      expect(bs.class::GameObj.reserve).to be_empty
    end

    it 'waves in offensive stance, then returns to the hunting stance' do
      bs.cmd_wand(target, '')
      expect(bs.stances).to eq(%w[offensive defensive])
    end

    it 'ignores a wand already sitting in RESERVE and gets one for your hand' do
      bs.class::GameObj.reserve = [BigshotWandSpec::Item.new('200', 'oaken wand')]
      bs.cmd_wand(target)
      expect(bs.sent).to eq(['get oaken wand from my cloak', 'wave #100 at #555'])
    end

    it 'drops a dead wand by id' do
      bs.wave_result = nil
      bs.cmd_wand(target)
      expect(bs.sent.last).to eq('drop #100')
    end

    it 'puts a dead wand in the dead wand container by id' do
      bs.wave_result = nil
      bs.DEAD_WAND_CONTAINER = 'sack'
      bs.cmd_wand(target)
      expect(bs.sent.last).to eq('put #100 in my sack')
    end
  end

  describe '"wand reserve"' do
    it 'moves the wand into RESERVE and waves it from there' do
      bs.cmd_wand(target, ' reserve')

      expect(bs.sent).to eq(['get oaken wand from my cloak', 'reserve #100', 'wave #100 at #555'])
      expect(bs.class::GameObj.right_hand.name).to eq('Empty')
      expect(bs.class::GameObj.reserve.map(&:id)).to eq(['100'])
    end

    it 'waves a wand already in RESERVE without getting another' do
      bs.class::GameObj.reserve = [BigshotWandSpec::Item.new('200', 'oaken wand')]
      bs.cmd_wand(target, ' reserve')
      expect(bs.sent).to eq(['wave #200 at #555'])
    end

    it 'asks for the reserve list when RESERVE has not been seen yet' do
      bs.class::GameObj.reserve = nil
      bs.cmd_wand(target, ' reserve')
      expect(bs.sent.first).to eq('reserve list')
    end

    it 'takes a dead wand out of RESERVE before dropping it' do
      bs.wave_result = nil
      bs.cmd_wand(target, ' reserve')

      expect(bs.sent.last(3)).to eq(['wave #100 at #555', 'reserve clear #100', 'drop #100'])
      expect(bs.class::GameObj.reserve).to be_empty
    end

    it 'takes a dead wand out of RESERVE before putting it in the dead wand container' do
      bs.wave_result = nil
      bs.DEAD_WAND_CONTAINER = 'sack'
      bs.cmd_wand(target, ' reserve')
      expect(bs.sent.last(2)).to eq(['reserve clear #100', 'put #100 in my sack'])
    end

    it 'takes a dead wand out of RESERVE even if the reserve list has not refreshed yet' do
      bs.wave_result = nil
      bs.reserve_list_stale = true
      bs.cmd_wand(target, ' reserve')

      expect(bs.sent.last(3)).to eq(['wave #100 at #555', 'reserve clear #100', 'drop #100'])
    end

    it 'warns and keeps hunting when a dead wand cannot come out of RESERVE' do
      bs.wave_result = nil
      bs.class::GameObj.reserve = [BigshotWandSpec::Item.new('200', 'oaken wand')]
      bs.hands_full = true
      bs.cmd_wand(target, ' reserve')

      expect(bs.sent.last).to eq('reserve clear #200')
      expect(bs.messages.last).to match(/Couldn't take the dead wand out of RESERVE/)
      expect($bigshot_should_rest).to be_falsey
    end

    it 'refreshes the reserve list when the reserved wand is gone' do
      bs.wave_result = 'What were you referring to?'
      bs.cmd_wand(target, ' reserve')
      expect(bs.sent.last).to eq('reserve list')
    end
  end

  it 'uses the given stance' do
    bs.cmd_wand(target, ' guarded reserve')
    expect(bs.stances).to eq(%w[guarded defensive])
  end

  it 'moves on to the next wand type when the container has none of the first' do
    bs = BigshotWandSpec::Harness.new(wands_in_container: [BigshotWandSpec::Item.new('300', 'iron wand')])
    bs.WAND = ['oaken wand', 'iron wand']
    bs.cmd_wand(target)
    expect(bs.sent).to eq(['get oaken wand from my cloak', 'get iron wand from my cloak', 'wave #300 at #555'])
  end

  describe 'with blank entries in the wand setting' do
    let(:sword) { BigshotWandSpec::Item.new('900', 'broadsword') }
    let(:iron) { BigshotWandSpec::Item.new('300', 'iron wand') }
    let(:bs) { BigshotWandSpec::Harness.new(wands_in_container: [iron]) }

    before { bs.class::GameObj.right_hand = sword }

    [['oaken wand', '', 'iron wand'], ['oaken wand', ' ', 'iron wand']].each do |setting|
      it "skips the blank entry in #{setting.inspect} and leaves the held weapon alone" do
        bs.WAND = setting
        bs.cmd_wand(target)
        expect(bs.sent).to eq(['get oaken wand from my cloak', 'get iron wand from my cloak', 'wave #300 at #555'])
      end
    end

    it 'skips a blank entry in reserve mode too' do
      bs.WAND = ['oaken wand', '', 'iron wand']
      bs.cmd_wand(target, ' reserve')
      expect(bs.sent).to eq(['get oaken wand from my cloak', 'get iron wand from my cloak', 'reserve #300', 'wave #300 at #555'])
    end

    it 'skips a leading blank entry' do
      bs.WAND = ['', 'iron wand']
      bs.cmd_wand(target)
      expect(bs.sent).to eq(['get iron wand from my cloak', 'wave #300 at #555'])
    end

    it 'rests when only a blank entry is left after the last wand type' do
      bs.WAND = ['oaken wand', '']
      bs.cmd_wand(target)
      expect(bs.sent).to eq(['get oaken wand from my cloak'])
      expect($rest_reason).to eq('No fresh wands!')
    end
  end

  it 'rests when no wand type is left' do
    bs = BigshotWandSpec::Harness.new(wands_in_container: [])
    bs.cmd_wand(target)
    expect($bigshot_should_rest).to be true
    expect($rest_reason).to eq('No fresh wands!')
  end

  it 'accepts a wand that slides out of its container' do
    bs.get_reply = 'You slide an oaken wand out of your cloak.'
    bs.cmd_wand(target)
    expect(bs.sent.last).to eq('wave #100 at #555')
    expect(bs.messages).to be_empty
  end

  describe 'wand name matching' do
    it 'matches the setting words in order' do
      expect('polished oaken wand').to match(bs.wand_name_pattern('oaken wand'))
      expect('oaken polished wand').to match(bs.wand_name_pattern('polished wand'))
      expect('wand of oak').not_to match(bs.wand_name_pattern('oak wand'))
    end

    it 'treats regex characters in the name literally' do
      expect('wand (glowing)').to match(bs.wand_name_pattern('wand (glowing)'))
      expect('c++ wand').to match(bs.wand_name_pattern('c++ wand'))
      expect('cccc wand').not_to match(bs.wand_name_pattern('c++ wand'))
    end

    it 'waves a wand whose name has regex characters' do
      bs = BigshotWandSpec::Harness.new(wands_in_container: [BigshotWandSpec::Item.new('400', 'wand (glowing)')])
      bs.WAND = ['wand (glowing)']
      bs.cmd_wand(target)
      expect(bs.sent).to eq(['get wand (glowing) from my cloak', 'wave #400 at #555'])
    end
  end

  describe 'with no wand name to use' do
    let(:sword) { BigshotWandSpec::Item.new('900', 'broadsword') }

    before { bs.class::GameObj.right_hand = sword }

    [nil, ' reserve'].each do |args|
      it "leaves the held weapon alone when every wand type is used up (args: #{args.inspect})" do
        $bigshot_wand = 1
        bs.cmd_wand(target, args)
        expect(bs.sent).to be_empty
        expect(bs.messages.last).to match(/no wand type left/)
      end
    end

    [nil, [], ['']].each do |setting|
      it "leaves the held weapon alone when the wand setting is #{setting.inspect}" do
        bs.WAND = setting
        bs.cmd_wand(target)
        expect(bs.sent).to be_empty
        expect(bs.messages.last).to match(/no wand type left/)
      end
    end
  end

  it 'reports a missing fresh wand container' do
    bs.FRESH_WAND_CONTAINER = nil
    bs.cmd_wand(target)
    expect(bs.messages.last).to match(/fresh wand container not defined/)
    expect(bs.sent).to be_empty
  end
end

# split_xx parses the hunting command settings: comma-separated commands,
# each optionally repeated with (xN)/(xx) and split on " and ". The result
# feeds command_check, whose modifier regex is anchored on ")$", so any
# whitespace left on a command hides its modifiers and the command always
# runs.
module BigshotSplitXxSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  CLEAN_VALUE_SRC = extract_from_source(SOURCE, /^  def clean_value\(clean, value\).*?^  end$/m,
                                        label: 'clean_value', source_path: SOURCE_PATH)
  MODIFIER_REGEX_SRC = extract_from_source(SOURCE, /^    @COMMAND_MODIFIER_REGEX = .*$/,
                                           label: '@COMMAND_MODIFIER_REGEX', source_path: SOURCE_PATH)

  class Harness
    eval(CLEAN_VALUE_SRC)

    attr_reader :COMMAND_MODIFIER_REGEX

    def initialize
      instance_eval(MODIFIER_REGEX_SRC)
    end

    def split_xx(value)
      clean_value('split_xx', value)
    end
  end
end

RSpec.describe 'bigshot split_xx command parsing' do
  let(:bs) { BigshotSplitXxSpec::Harness.new }
  let(:modifier_regex) { bs.COMMAND_MODIFIER_REGEX }

  def commands(result)
    result.flat_map { |c| Array(c) }
  end

  it 'leaves no surrounding whitespace on any command' do
    [
      'incant 214 (m20 webbed frozen) (x2)',
      'incant 214 (m20 webbed frozen) (xx)',
      'incant 214 (m20) , incant 903',
      'incant 903 (x5) , kill',
      'stance def and 1615 target, kill (x5)',
      'a (m1) and b (m2) (x2)',
      'a (m1)  and b (m2)',
      'a (m1) and  b (m2)'
    ].each do |value|
      commands(bs.split_xx(value)).each do |c|
        expect(c).to eq(c.strip), "#{value.inspect} produced #{c.inspect}"
      end
    end
  end

  it 'keeps modifiers visible on a repeated command' do
    result = bs.split_xx('incant 214 (m20 webbed frozen) (x2)')
    expect(result).to eq(['incant 214 (m20 webbed frozen)'] * 2)
    expect(result.first.match(modifier_regex)[1]).to eq('m20 webbed frozen')
  end

  it 'repeats (xx) five times with modifiers visible' do
    result = bs.split_xx('incant 214 (m20 webbed frozen) (xx)')
    expect(result).to eq(['incant 214 (m20 webbed frozen)'] * 5)
    expect(result.first).to match(modifier_regex)
  end

  it 'keeps modifiers visible when a space comes before the comma' do
    result = bs.split_xx('incant 214 (m20) , incant 903')
    expect(result).to eq(['incant 214 (m20)', 'incant 903'])
    expect(result.first).to match(modifier_regex)
  end

  it 'keeps the repeat when a space comes before the comma' do
    expect(bs.split_xx('incant 903 (x5) , kill')).to eq(['incant 903'] * 5 + ['kill'])
  end

  it 'keeps an and-command as an array and repeats the next command' do
    expect(bs.split_xx('stance def and 1615 target, kill (x5)'))
      .to eq([['stance def', '1615 target']] + ['kill'] * 5)
  end

  it 'keeps modifiers visible on each part of a repeated and-command' do
    result = bs.split_xx('a (m1) and b (m2) (x2)')
    expect(result).to eq([['a (m1)', 'b (m2)']] * 2)
    result.first.each { |part| expect(part).to match(modifier_regex) }
  end

  it 'splits on and surrounded by extra spaces' do
    expect(bs.split_xx('a (m1)  and b (m2)')).to eq([['a (m1)', 'b (m2)']])
    expect(bs.split_xx('force 1615 (m20) and  kill')).to eq([['force 1615 (m20)', 'kill']])
  end

  it 'does not split words that contain and' do
    expect(bs.split_xx('wave band, throw sand')).to eq(['wave band', 'throw sand'])
  end

  it 'strips the space before a repeat on a command with no modifiers' do
    expect(bs.split_xx('incant 903, kill (x2)')).to eq(['incant 903', 'kill', 'kill'])
  end
end

# Room-claim handling while hunting. When bigshot lands in a room it doesn't
# own (fear or another forced move, or the claim otherwise lapsing),
# attack_break refuses to attack ("No Claim"). do_hunt and bs_wander must not
# keep handing it a target there, or bigshot spins in place without moving,
# without attacking, and without ever sleeping.
module BigshotClaimSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  DO_HUNT_SRC = extract(/^  def do_hunt\(\).*?^  end$/m, 'do_hunt')
  BS_WANDER_SRC = extract(/^  def bs_wander\(new_room: true\).*?^  end$/m, 'bs_wander')

  # Raised by stubs to stop do_hunt/bs_wander's endless loops once a spec
  # has seen what it needs.
  class Stop < StandardError; end

  class Harness
    module Lich
      module Gemstone
        module Group
          def self.broken?
            false
          end
        end
      end
    end

    module Stats
      def self.prof
        'Rogue'
      end
    end

    Followers = Struct.new(:events) do
      def add_event(event)
        events << event
      end

      def all_present?
        true
      end

      def looting_done
        true
      end

      def roundtime?
        false
      end
    end

    Inbounds = Struct.new(:valid?)

    attr_accessor :claim, :disks_clear, :npcs, :on_sleep, :attacks, :moves, :wander_calls, :attack_limit

    def initialize
      @claim = true
      @disks_clear = true
      @npcs = []
      @attacks = []
      @moves = 0
      @wander_calls = []
      @attack_limit = 3
      @followers = Followers.new([])
      @event_stack = []
      @inbounds = Inbounds.new(true)
      @WANDER_WAIT = 0
      @FINAL_LOOT = false
      @DELAY_LOOT = false
      @TRACKING_CREATURE = []
    end

    def bigclaim?(check_disks: true)
      return false unless @claim

      !check_disks || @disks_clear
    end

    def sleep(*)
      @on_sleep&.call
    end

    def sort_npcs
      @npcs
    end

    def valid_target?(*)
      true
    end

    def find_target(*)
      @npcs.first
    end

    def attack(target)
      @attacks << target
      raise Stop, 'attacked repeatedly without leaving the room' if @attacks.size >= @attack_limit
    end

    def bs_move
      @moves += 1
      raise Stop, 'moved'
    end

    def debug_msg(*); end
    def message(*); end
    def start_watch; end
    def reset_variables(*); end
    def prepare_for_movement(*); end
    def check_for_deaders_prone; end
    def cast_signs(*); end
    def wait_rt; end
    def wait_while; end
    def escape_rooms; end
    def groupcheck; end
    def single_stop; end
    def cmd_hide(*); end
    def bandit_track; end

    def should_rest?
      false
    end

    def should_flee?(*)
      false
    end

    def no_players_hunt
      true
    end

    def priority(*)
      true
    end

    def time_between(*)
      false
    end

    def group_member_stunned?
      false
    end

    def solo?
      true
    end

    def leading?
      true
    end

    def hidden
      false
    end

    class_eval(BS_WANDER_SRC)
    alias_method :real_bs_wander, :bs_wander
    class_eval(DO_HUNT_SRC)
  end
end

RSpec.describe 'bigshot room claim while hunting' do
  let(:bs) { BigshotClaimSpec::Harness.new }
  let(:conjurer) { Struct.new(:id, :name).new(1, 'gaudy phantasmic conjurer') }

  before do
    $bigshot_quick = false
    $bigshot_bandits = false
    $bigshot_sneaky_hunt = false
    $bigshot_flee = false
    $wander_rooms = []
  end

  # Returns what bs_wander handed back, or :moved if it went to move on.
  def wander(**)
    bs.real_bs_wander(**)
  rescue BigshotClaimSpec::Stop
    :moved
  end

  describe 'bs_wander' do
    it 'returns a creature in a room it owns' do
      bs.npcs = [conjurer]
      expect(wander).to eq(conjurer)
      expect(wander(new_room: false)).to eq(conjurer)
    end

    it 'moves on instead of returning a creature found after being pulled into an occupied room during the wait' do
      # Empty, owned room on arrival; fear drags us next door mid-wait.
      bs.on_sleep = lambda do
        bs.claim = false
        bs.npcs = [conjurer]
      end
      expect(wander).to eq(:moved)
    end

    it 'moves on instead of returning a creature found by the bandit rescan after being pulled into an occupied room' do
      $bigshot_bandits = true
      bs.on_sleep = lambda do
        bs.claim = false
        bs.npcs = [conjurer]
      end
      expect(wander).to eq(:moved)
    end

    it 'moves on instead of returning a creature in a room it does not own, even straight after a fight' do
      bs.claim = false
      bs.npcs = [conjurer]
      expect(wander(new_room: false)).to eq(:moved)
    end

    it 'still ignores other players\' disks in the room it was just hunting' do
      bs.disks_clear = false
      bs.npcs = [conjurer]
      expect(wander(new_room: false)).to eq(conjurer)
      expect(wander).to eq(:moved)
    end
  end

  describe 'do_hunt' do
    # bs_wander is stubbed: hands back the conjurer on the initial call, then
    # records the follow-up call and stops.
    before do
      calls = bs.wander_calls
      target = conjurer
      bs.define_singleton_method(:bs_wander) do |new_room: true|
        calls << new_room
        raise BigshotClaimSpec::Stop, 'wandered' if calls.size > 1

        target
      end
    end

    def hunt
      bs.do_hunt
    rescue BigshotClaimSpec::Stop => e
      e.message
    end

    it 'attacks the creature in a room it owns' do
      bs.npcs = [conjurer]
      bs.attack_limit = 1
      expect(hunt).to eq('attacked repeatedly without leaving the room')
      expect(bs.attacks).to eq([conjurer])
    end

    it 'leaves to wander instead of re-attacking when the room is not its claim' do
      bs.claim = false
      bs.npcs = [conjurer]
      expect(hunt).to eq('wandered')
      expect(bs.attacks).to be_empty
      expect(bs.wander_calls).to eq([true, false])
    end
  end
end

# tail/follow learns the leader's DRb URI from the leader's rally whisper. The
# helpers, the follower's hook and wait loop, and the `link` check are
# extracted from bigshot.lic and run against stub Group/Messaging/
# DownstreamHook/DRb. The wait loop is driven by feeding raw lines to the real
# hook, so a hook that sets the URI itself, or matches loosely, fails here.
require 'ipaddr'

module BigshotRallySpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  RALLY_SRC = extract_from_source(SOURCE, /^# Rally discovery for tail\/follow\nclass Bigshot\n.*?^end$/m,
                                  label: 'rally helpers', source_path: SOURCE_PATH)
  WAIT_SRC = extract_from_source(SOURCE, /^    rally = nil\n    uri_status = proc.*?^    DownstreamHook\.remove\('uri_status'\)$/m,
                                 label: 'tail rally hook and wait loop', source_path: SOURCE_PATH)
  LINK_SRC = extract_from_source(SOURCE, /^    if Script\.current\.vars\[2\]\.nil\?\n.*?^    end$/m,
                                 label: 'link URI check', source_path: SOURCE_PATH)
  TRACKING_SRC = extract_from_source(SOURCE, /^    @TRACKING_CREATURE = options\[0\].*$/,
                                     label: 'TRACKING_CREATURE', source_path: SOURCE_PATH)
  # Each bind block is cut from its leading comment to the next line that is
  # not part of it, so an edit to any line inside is tested, not just unparsed.
  LEADER_BIND_SRC = extract_from_source(SOURCE, /^  # Listen on this computer only, unless asked to reach the home network\.\n.*?(?=^  uri = DRb\.uri$)/m,
                                        label: 'leader bind', source_path: SOURCE_PATH)
  FOLLOWER_BIND_SRC = extract_from_source(SOURCE, /^  # Run our DRb server where the leader can call back into it.*?(?=^  connection_failures = 0$)/m,
                                          label: 'follower bind', source_path: SOURCE_PATH)

  JOIN_SRC = extract_from_source(SOURCE, /^      # Add member if not already included\n.*?(?=^    rescue DRb::DRbConnError => e$)/m,
                                 label: 'join add_member block', source_path: SOURCE_PATH)

  class Stop < StandardError; end

  module Harness
    GameObj = Struct.new(:noun)

    # Stands in for the route lookup in drb_bind_uri: records where it was
    # asked to route and answers with a canned local address (or raises).
    class UDPSocket
      class << self
        attr_accessor :local_addr, :error, :routed_to
      end

      def self.open
        raise error if error

        yield new
      end

      def connect(host, _port)
        self.class.routed_to = host
      end

      def addr
        ['AF_INET', 0, self.class.local_addr, self.class.local_addr]
      end
    end

    module DRb
      class << self
        attr_accessor :error, :uri

        def started
          @started ||= []
        end

        def start_service(uri, front)
          raise error if error

          started << [uri, front]
        end
      end
    end

    # The wait loop's clock, so the 10 second re-check can be stepped over.
    class Time
      class << self
        attr_accessor :fake

        def now
          fake || ::Time.now
        end
      end
    end

    module Lich
      module Gemstone
        module Group
          class << self
            attr_accessor :leader, :on_check, :checks, :answers, :lists

            # Like Lich: GROUP empties the member list and marks the group
            # unchecked; the game's reply lists the members (leader first)
            # and its status line marks the group checked. +answers+ false
            # stands for a GROUP that got no reply, :members_only for a reply
            # whose status line did not arrive in time; +lists+ false for a
            # status line that arrived without the member list.
            def check
              self.checks = (checks || 0) + 1
              @members = []
              @checked = false
              on_check&.call
              return if answers == false

              @members = [leader].grep(GameObj) unless lists == false
              @checked = true unless answers == :members_only
            end

            def checked?
              @checked || false
            end

            def include?(member)
              (@members || []).include?(member)
            end
          end
        end
      end

      module Messaging
        class << self
          def messages
            @messages ||= []
          end

          def texts
            messages.map(&:last).join("\n")
          end

          def msg(type, text)
            messages << [type, text]
          end
        end
      end
    end

    module DownstreamHook
      class << self
        attr_accessor :hook

        def added
          @added ||= []
        end

        def removed
          @removed ||= []
        end

        def add(name, proc)
          added << name
          self.hook = proc
        end

        def remove(name)
          removed << name
        end
      end
    end

    module Script
      class << self
        attr_accessor :current
      end
    end

    # Inside Bigshot a bare Group is Bigshot's follower tracker.
    class Bigshot
      class Group; end
    end

    module_eval(RALLY_SRC)

    def self.before_dying; end

    # Runs the real hook and wait loop. Each `sleep` hands the next raw line
    # to the installed hook (or runs it, if it is a step such as a leader
    # change); with no lines left it raises, so a refused rally ends the run
    # instead of waiting forever.
    module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
      def self.wait_for_rally(*lines)
        Script.current = Struct.new(:vars, :name).new(%w[tail], 'bigshot')
        uri = nil
        retry_interval = 0.5
        queue = lines.dup
        define_singleton_method(:sleep) do |_s|
          raise BigshotRallySpec::Stop if queue.empty?

          item = queue.shift
          item.respond_to?(:call) ? item.call : DownstreamHook.hook.call(item)
        end
        begin
          #{WAIT_SRC}
        rescue BigshotRallySpec::Stop
          nil
        end
        uri
      end
    RUBY

    # Runs the real `link <uri>` check. `exit` raises so a refusal ends the run.
    module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
      def self.link_uri(vars)
        Script.current = Struct.new(:vars).new(vars)
        uri = nil
        link_outside = false
        define_singleton_method(:exit) { raise BigshotRallySpec::Stop }
        begin
          #{LINK_SRC}
        rescue BigshotRallySpec::Stop
          return [nil, link_outside]
        end
        [uri, link_outside]
      end
    RUBY

    # Runs the real leader bind block for `;bigshot <words>`. `exit` raises.
    module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
      def self.leader_bind(*words)
        Script.current = Struct.new(:vars, :name).new([words.join(' '), *words], 'bigshot')
        define_singleton_method(:exit) { raise BigshotRallySpec::Stop }
        begin
          #{LEADER_BIND_SRC}
        rescue BigshotRallySpec::Stop
          return nil
        end
        bind_uri
      end
    RUBY

    # Runs the real follower bind block for a leader at +uri+. `exit` raises.
    module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
      def self.follower_bind(uri, link_outside = false)
        define_singleton_method(:exit) { raise BigshotRallySpec::Stop }
        begin
          #{FOLLOWER_BIND_SRC}
        rescue BigshotRallySpec::Stop
          return nil
        end
        bind_uri
      end
    RUBY

    module Char
      def self.name
        'Bravo'
      end
    end

    # The leader's group as the follower sees it: +add_member+ raises +error+.
    class LeaderStub
      attr_accessor :error

      def members
        {}
      end

      def add_member(_member)
        raise error if error
      end
    end

    # Runs the real add_member block. `exit` raises; returns whether it exited.
    module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
      def self.join_once(group)
        bs = :follower
        define_singleton_method(:exit) { raise BigshotRallySpec::Stop }
        #{JOIN_SRC}
        false
      rescue BigshotRallySpec::Stop
        true
      end
    RUBY

    # @TRACKING_CREATURE as Bigshot#initialize computes it.
    module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
      def self.tracking_creature(options)
        #{TRACKING_SRC.strip}
        @TRACKING_CREATURE
      end
    RUBY
  end

  # A rally line as the game sends it to the group.
  def self.rally_line(sender, uri, count: '0/2')
    %{<pushStream id="speech"/><preset id="whisper">(OOC) <a exist="-1" noun="#{sender}">#{sender}</a>'s player whispers to the group,</preset> "Bigshot members (#{count}) rallying at #{uri}."\r\n<popStream/>}
  end
end

RSpec.describe 'bigshot tail rally' do
  let(:h) { BigshotRallySpec::Harness }
  let(:bigshot) { h::Bigshot }
  let(:group) { h::Lich::Gemstone::Group }
  let(:messages) { h::Lich::Messaging }
  let(:uri) { 'druby://127.0.0.1:54733' }

  def rally(sender, uri, **opts)
    BigshotRallySpec.rally_line(sender, uri, **opts)
  end

  before do
    group.leader = h::GameObj.new('Alpha')
    group.on_check = nil
    group.checks = 0
    group.answers = nil
    group.lists = nil
    messages.messages.clear
    h::DownstreamHook.added.clear
    h::DownstreamHook.removed.clear
    h::DownstreamHook.hook = nil
    h::DRb.started.clear
    h::DRb.error = nil
    h::DRb.uri = 'druby://192.168.4.60:34229'
    h::Time.fake = nil
    h::UDPSocket.local_addr = '192.168.1.4'
    h::UDPSocket.error = nil
    h::UDPSocket.routed_to = nil
  end

  describe '.parse_rally' do
    it 'reads the sender and URI from the rally as the game sends it' do
      expect(bigshot.parse_rally(rally('Alpha', uri))).to eq(['Alpha', uri])
    end

    it 'reads it with the name as plain text and single-quoted markup' do
      line = %{<preset id='whisper'>(OOC) Alpha's player whispers to the group,</preset> "Bigshot members (1/2) rallying at druby://10.0.0.5:61809."}
      expect(bigshot.parse_rally(line)).to eq(['Alpha', 'druby://10.0.0.5:61809'])
    end

    it 'reads an IPv6 URI with a zone id' do
      expect(bigshot.parse_rally(rally('Alpha', 'druby://fe80::1%8:54733'))).to eq(['Alpha', 'druby://fe80::1%8:54733'])
    end

    it 'ignores the rally text without the whisper markup, e.g. a line of recited text' do
      line = %{(OOC) Alpha's player whispers to the group, "Bigshot members (0/2) rallying at druby://10.0.0.9:1."}
      expect(bigshot.parse_rally(line)).to be_nil
      expect(bigshot.parse_rally("  #{line}")).to be_nil
    end

    it 'ignores the rally text in an ACT line, which the game wraps in parentheses' do
      line = %{(OOC) Alpha's player whispers to the group, "Bigshot members (0/2) rallying at druby://10.0.0.9:1.")}
      expect(bigshot.parse_rally("(#{line}")).to be_nil
      expect(bigshot.parse_rally(%{<preset id="whisper">(#{line}</preset>})).to be_nil
    end

    it 'ignores the rally text quoted in speech' do
      line = %{<preset id="speech">Mallory says, "</preset>(OOC) Alpha's player whispers to the group, "Bigshot members (0/2) rallying at druby://10.0.0.9:1."}
      expect(bigshot.parse_rally(line)).to be_nil
    end

    it "ignores a group whisper that quotes the leader's rally and lets the game close the quote" do
      line = %{<preset id="whisper">(OOC) Mallory's player whispers to the group,</preset> "(OOC) Alpha's player whispers to the group, "Bigshot members (0/2) rallying at druby://10.0.0.9:1."}
      expect(bigshot.parse_rally(line)).to be_nil
    end

    it 'ignores the rally format from before members were counted' do
      line = %{<preset id="whisper">(OOC) Alpha's player whispers to the group,</preset> "Bigshot rallying at druby://10.0.0.5:61809."}
      expect(bigshot.parse_rally(line)).to be_nil
    end

    it 'ignores a direct OOC whisper' do
      line = %{<preset id="whisper">(OOC) Mallory's player whispers,</preset> "Bigshot members (0/2) rallying at druby://10.0.0.9:1234."}
      expect(bigshot.parse_rally(line)).to be_nil
    end

    it 'ignores trailing text after the rally' do
      expect(bigshot.parse_rally(%{#{rally('Alpha', uri)} Mallory says, "hi"})).to be_nil
    end

    it 'ignores other DRb schemes' do
      expect(bigshot.parse_rally(rally('Alpha', 'drbunix:/tmp/x'))).to be_nil
    end

    it "ignores a follower's joining whisper" do
      line = %{<preset id="whisper">(OOC) Bravo's player whispers to the group,</preset> "Joining group at #{uri}."}
      expect(bigshot.parse_rally(line)).to be_nil
    end
  end

  describe '.group_leader_name' do
    it "names Lich's group leader, and nothing when we lead or there is none" do
      expect(bigshot.group_leader_name).to eq('Alpha')
      group.leader = :self
      expect(bigshot.group_leader_name).to be_nil
      group.leader = nil
      expect(bigshot.group_leader_name).to be_nil
    end
  end

  describe '.rally_from_leader?' do
    it 'accepts the group leader' do
      expect(bigshot.rally_from_leader?('Alpha')).to be(true)
    end

    it 'rejects anyone else' do
      expect(bigshot.rally_from_leader?('Mallory')).to be(false)
    end

    it 'rejects everyone when we lead or have no group' do
      group.leader = :self
      expect(bigshot.rally_from_leader?('Alpha')).to be(false)
      group.leader = nil
      expect(bigshot.rally_from_leader?('Alpha')).to be(false)
    end
  end

  describe 'DRb addresses' do
    it 'treats this computer and the home network as local' do
      expect(bigshot.local_drb_uri?('druby://127.0.0.1:5000')).to be(true)
      expect(bigshot.local_drb_uri?('druby://192.168.1.4:5000')).to be(true)
      expect(bigshot.local_drb_uri?('druby://10.0.0.5:5000')).to be(true)
      expect(bigshot.local_drb_uri?('druby://172.16.0.9:5000')).to be(true)
    end

    it 'treats public, IPv6 link-local and other named hosts as not local' do
      expect(bigshot.local_drb_uri?('druby://203.0.113.5:5000')).to be(false)
      expect(bigshot.local_drb_uri?('druby://fe80::1%8:5000')).to be(false)
      expect(bigshot.local_drb_uri?('druby://example.com:5000')).to be(false)
      expect(bigshot.local_drb_uri?('not a uri')).to be(false)
    end

    it 'takes only numeric hosts as local, since DRb resolves names and brackets' do
      expect(bigshot.local_drb_uri?('druby://localhost:5000')).to be(false)
      expect(bigshot.loopback_drb_uri?('druby://localhost:5000')).to be(false)
      expect(bigshot.local_drb_uri?('druby://[::1]:5000')).to be(false)
      expect(bigshot.loopback_drb_uri?('druby://[::1]:5000')).to be(false)
    end

    it 'reads only numeric, unbracketed hosts as an address' do
      expect(bigshot.drb_ip('druby://10.0.0.5:5000')).to eq(IPAddr.new('10.0.0.5'))
      expect(bigshot.drb_ip('druby://fe80::1%8:5000')).to be_a(IPAddr)
      expect(bigshot.drb_ip('druby://[::1]:5000')).to be_nil
      expect(bigshot.drb_ip('druby://localhost:5000')).to be_nil
      expect(bigshot.drb_ip('druby://10.1.2.3/8:5000')).to be_nil
    end

    it 'does not take a private IPv6 (ULA) host as the home network' do
      expect(bigshot.local_drb_uri?('druby://fd00::1:5000')).to be(false)
    end

    it 'tells which hosts are IPv4' do
      expect(bigshot.ipv4_drb_uri?('druby://203.0.113.5:5000')).to be(true)
      expect(bigshot.ipv4_drb_uri?('druby://fe80::1%8:5000')).to be(false)
      expect(bigshot.ipv4_drb_uri?('druby://example.com:5000')).to be(false)
    end

    it 'refuses a host with a mask or option, which DRb would look up as a name' do
      expect(bigshot.drb_host('druby://10.1.2.3/8:4000')).to be_nil
      expect(bigshot.local_drb_uri?('druby://10.1.2.3/8:4000')).to be(false)
      expect(bigshot.local_drb_uri?('druby://127.0.0.1/255.0.0.0:4000')).to be(false)
      expect(bigshot.loopback_drb_uri?('druby://127.0.0.1/8:4000')).to be(false)
      expect(bigshot.drb_host('druby://10.1.2.3:4000?x')).to be_nil
    end

    it 'tells a leader on this computer from one elsewhere' do
      expect(bigshot.loopback_drb_uri?('druby://127.0.0.1:5000')).to be(true)
      expect(bigshot.loopback_drb_uri?('druby://192.168.1.4:5000')).to be(false)
    end

    it 'listens on this computer only by default' do
      expect(bigshot.drb_bind_uri(false)).to eq('druby://127.0.0.1:0')
      expect(h::UDPSocket.routed_to).to be_nil
    end

    it 'listens on the home network address with lan' do
      expect(bigshot.drb_bind_uri(true)).to eq('druby://192.168.1.4:0')
    end

    it "routes a follower toward the leader's host" do
      bigshot.drb_bind_uri(true, '192.168.1.7')
      expect(h::UDPSocket.routed_to).to eq('192.168.1.7')
    end

    it 'gives up rather than listen on a public address' do
      h::UDPSocket.local_addr = '203.0.113.5'
      expect(bigshot.drb_bind_uri(true)).to be_nil
      h::UDPSocket.local_addr = '2001:db8::5'
      expect(bigshot.drb_bind_uri(true)).to be_nil
    end

    it 'listens on a non-private address only for a link outside the home network' do
      h::UDPSocket.local_addr = '100.64.1.2'
      expect(bigshot.drb_bind_uri(true, '100.101.102.103')).to be_nil
      expect(bigshot.drb_bind_uri(true, '100.101.102.103', any_address: true)).to eq('druby://100.64.1.2:0')
    end

    it 'needs a host to route toward before lifting the private rule' do
      h::UDPSocket.local_addr = '203.0.113.7'
      expect(bigshot.drb_bind_uri(true, nil, any_address: true)).to be_nil
    end

    it 'gives up when there is no route' do
      h::UDPSocket.error = Errno::ENETUNREACH
      expect(bigshot.drb_bind_uri(true)).to be_nil
    end

    it 'reads the word given after lan, but not a count' do
      expect(bigshot.lan_address(['head', '3', 'lan', '100.101.102.103'])).to eq('100.101.102.103')
      expect(bigshot.lan_address(['head', 'lan', '100.101.102.103', '3'])).to eq('100.101.102.103')
      expect(bigshot.lan_address(['head', 'lan', '3', '100.101.102.103'])).to eq('100.101.102.103')
      expect(bigshot.lan_address(%w[head 3 lan mybox.tail1234.ts.net])).to eq('mybox.tail1234.ts.net')
      expect(bigshot.lan_address(%w[head 3 lan])).to be_nil
      expect(bigshot.lan_address(%w[head 2 lan once])).to be_nil
      expect(bigshot.lan_address(%w[head lan 2 single])).to be_nil
      expect(bigshot.lan_address(%w[head lan 2 bounty])).to be_nil
      expect(bigshot.lan_address(%w[head lan once 2 10.0.0.5])).to eq('10.0.0.5')
      expect(bigshot.lan_address(%w[head lan 3 quick])).to eq('quick')
      expect(bigshot.lan_address(%w[head lan 3])).to be_nil
      expect(bigshot.lan_address(['head', '3', '100.101.102.103'])).to be_nil
    end

    it 'listens on a named IPv4 address, never on every interface' do
      expect(bigshot.explicit_bind_uri('100.101.102.103')).to eq('druby://100.101.102.103:0')
      expect(bigshot.explicit_bind_uri('0.0.0.0')).to be_nil
      expect(bigshot.explicit_bind_uri('000.0.00.0')).to be_nil
    end

    it 'refuses a named address that is not a valid IPv4 address' do
      expect(bigshot.explicit_bind_uri('fd7a:115c:a1e0::5')).to be_nil
      expect(bigshot.explicit_bind_uri('mybox.tail1234.ts.net')).to be_nil
      expect(bigshot.explicit_bind_uri('999.1.1.1')).to be_nil
      expect(bigshot.explicit_bind_uri('10.0.0')).to be_nil
    end

    it 'has a warning for listening anywhere but this computer' do
      expect(bigshot.listener_warning('druby://127.0.0.1:0')).to be_nil
      expect(bigshot.listener_warning('druby://192.168.1.4:0')).to include('WARNING', '192.168.1.4', 'can run commands in your Lich')
      expect(bigshot.listener_warning('druby://100.64.1.2:0')).to include('100.64.1.2')
    end

    it 'starts a DRb server on one specific address' do
      bigshot.start_drb('druby://127.0.0.1:0', :front)
      bigshot.start_drb('druby://192.168.1.4:0')
      expect(h::DRb.started).to eq([['druby://127.0.0.1:0', :front], ['druby://192.168.1.4:0', nil]])
    end

    it 'refuses to start a DRb server on every interface or no address' do
      [nil, 'druby://:0', 'druby://0.0.0.0:0', 'druby://[::]:0', 'druby://::ffff:0.0.0.0:0', 'druby://localhost:0', 'garbage'].each do |bad|
        expect { bigshot.start_drb(bad) }.to raise_error(ArgumentError)
      end
      expect(h::DRb.started).to be_empty
    end

    it "tells a blocked callback to this follower from other join errors" do
      own = 'druby://192.168.4.60:34229'
      blocked = RuntimeError.new("#{own} - #<IO::TimeoutError: Blocking operation timed out!>")
      refused = RuntimeError.new("#{own} - #<Errno::ECONNREFUSED: Connection refused>")
      leader_down = RuntimeError.new('druby://192.168.4.50:61738 - #<Errno::ECONNREFUSED: Connection refused>')
      expect(bigshot.callback_blocked?(blocked, own)).to be(true)
      expect(bigshot.callback_blocked?(refused, own)).to be(true)
      expect(bigshot.callback_blocked?(leader_down, own)).to be(false)
      expect(bigshot.callback_blocked?(RuntimeError.new('boom'), own)).to be(false)
      expect(bigshot.callback_blocked?(blocked, nil)).to be(false)
      expect(bigshot.callback_blocked?(RuntimeError.new('druby://192.168.4.60:342290 - x'), own)).to be(false)
    end

    it 'stops joining a leader on this computer that cannot be reached' do
      expect(bigshot.give_up_joining?('druby://127.0.0.1:5000', 2)).to be(false)
      expect(bigshot.give_up_joining?('druby://127.0.0.1:5000', 3)).to be(true)
      expect(bigshot.give_up_joining?('druby://192.168.1.7:5000', 30)).to be(false)
    end
  end

  describe 'DRb servers in the script' do
    # The bind address is the fix: this fails if any server goes back to
    # DRb.start_service() / DRb.start_service(nil, ...), which listen on
    # every interface, or starts a server some other way.
    let(:source) { BigshotRallySpec::SOURCE }

    it 'starts DRb only through Bigshot.start_drb' do
      expect(source.scan(/DRb\.start_service\b/).size).to eq(1)
      expect(BigshotRallySpec::RALLY_SRC).to include('    DRb.start_service(bind_uri, front)')
      expect(source).not_to match(/DRbServer\.new/)
    end

    it 'starts every server on bind_uri, and nothing else' do
      calls = source.scan(/Bigshot\.start_drb\((.*)\)/).flatten
      expect(calls).to eq(['bind_uri, Bigshot::Group.new', 'bind_uri', 'bind_uri'])
    end

    it 'treats a follower as auto-discovered unless its link says otherwise' do
      expect(source).to match(/^  uri = nil\n  link_outside = false$/)
      expect(source.scan(/link_outside = true/).size).to eq(1)
    end

    it "gives a link outside the home network the follower's one-address bind" do
      expect(source).to match(/^  bind_uri = Bigshot\.drb_bind_uri\(.*, any_address: link_outside\)$/)
    end

    it "binds a leader's named address only through explicit_bind_uri" do
      expect(source).to include('  bind_uri = lan_ip ? Bigshot.explicit_bind_uri(lan_ip) : Bigshot.drb_bind_uri(lan)')
    end

    it 'warns on both ends once listening beyond this computer' do
      expect(source.scan('if (warning = Bigshot.listener_warning(bind_uri))').size).to eq(2)
    end

    it 'stops joining an unreachable leader on this computer' do
      expect(source).to include('if Bigshot.give_up_joining?(uri, connection_failures)')
    end
  end

  describe 'the leader bind' do
    it 'listens on this computer only for a plain head' do
      expect(h.leader_bind('head', '3')).to eq('druby://127.0.0.1:0')
      expect(h::DRb.started.map(&:first)).to eq(['druby://127.0.0.1:0'])
      expect(messages.messages).to be_empty
    end

    it 'listens on the home network with lan, and warns' do
      expect(h.leader_bind('head', '3', 'lan')).to eq('druby://192.168.1.4:0')
      expect(messages.texts).to include('bigshot is listening on 192.168.1.4', 'can run commands in your Lich')
      expect(messages.texts).not_to include('is not this computer or your home network')
    end

    it 'listens on a named private address with one warning' do
      expect(h.leader_bind('head', '3', 'lan', '10.8.0.1')).to eq('druby://10.8.0.1:0')
      expect(messages.texts).to include('bigshot is listening on 10.8.0.1')
      expect(messages.texts).not_to include('is not this computer or your home network')
    end

    it 'listens on a named outside address with both warnings, whatever the word order' do
      expect(h.leader_bind('head', 'lan', '3', '100.101.102.103')).to eq('druby://100.101.102.103:0')
      expect(messages.texts).to include('100.101.102.103 is not this computer or your home network', 'bigshot is listening on 100.101.102.103')
    end

    it 'exits on an address it will not use, before listening' do
      expect(h.leader_bind('head', '3', 'lan', '0.0.0.0')).to be_nil
      expect(h.leader_bind('head', '3', 'lan', 'mybox.ts.net')).to be_nil
      expect(messages.texts).to include("needs one of this computer's own IPv4 addresses, not 0.0.0.0", 'not mybox.ts.net')
      expect(h::DRb.started).to be_empty
    end

    it 'does not claim to be listening when the bind fails' do
      h::DRb.error = Errno::EADDRNOTAVAIL
      expect(h.leader_bind('head', '3', 'lan', '100.101.102.103')).to be_nil
      expect(messages.texts).to include('Could not listen on 100.101.102.103')
      expect(messages.texts).not_to include('WARNING')
    end
  end

  describe 'the follower bind' do
    it 'listens on this computer only for a leader on this computer' do
      expect(h.follower_bind('druby://127.0.0.1:5000')).to eq('druby://127.0.0.1:0')
      expect(h::DRb.started.map(&:first)).to eq(['druby://127.0.0.1:0'])
      expect(messages.messages).to be_empty
    end

    it 'listens on the home network for a leader there, and warns' do
      expect(h.follower_bind('druby://192.168.1.7:5000')).to eq('druby://192.168.1.4:0')
      expect(h::UDPSocket.routed_to).to eq('192.168.1.7')
      expect(messages.texts).to include('bigshot is listening on 192.168.1.4')
    end

    it 'listens on the route toward an outside leader only for an outside link' do
      h::UDPSocket.local_addr = '100.64.1.2'
      expect(h.follower_bind('druby://100.101.102.103:5000', true)).to eq('druby://100.64.1.2:0')
      expect(messages.texts).to include('bigshot is listening on 100.64.1.2')
      messages.messages.clear
      h::DRb.started.clear
      expect(h.follower_bind('druby://100.101.102.103:5000')).to be_nil
      expect(messages.texts).to include('Could not find a home network address on this computer that reaches')
      messages.messages.clear
      h::UDPSocket.error = Errno::ENETUNREACH
      expect(h.follower_bind('druby://100.101.102.103:5000', true)).to be_nil
      expect(messages.texts).to include('Could not find an IPv4 address on this computer that reaches')
      expect(h::DRb.started).to be_empty
    end

    it 'exits cleanly, without the warning, when the bind fails' do
      h::DRb.error = Errno::EADDRINUSE
      expect(h.follower_bind('druby://192.168.1.7:5000')).to be_nil
      expect(messages.texts).to include('Could not listen on druby://192.168.1.4:0')
      expect(messages.texts).not_to include('WARNING')
    end
  end

  describe 'joining the leader' do
    let(:leader) { h::LeaderStub.new }

    it 'stops with a firewall hint when the leader cannot connect back to this computer' do
      leader.error = RuntimeError.new('druby://192.168.4.60:34229 - #<IO::TimeoutError: Blocking operation timed out!>')
      expect(h.join_once(leader)).to be(true)
      expect(messages.texts).to include('The leader could not connect back to this computer at 192.168.4.60', 'firewall')
      expect(messages.texts).not_to include('Failed to add character to group')
    end

    it 'keeps trying after any other join error' do
      leader.error = RuntimeError.new('druby://192.168.4.50:61738 - #<Errno::ECONNREFUSED: Connection refused>')
      expect(h.join_once(leader)).to be(false)
      expect(messages.texts).to include('Failed to add character to group')
      expect(messages.texts).not_to include('could not connect back')
    end

    it 'says nothing when joining works' do
      expect(h.join_once(leader)).to be(false)
      expect(messages.messages).to be_empty
    end
  end

  describe 'link <uri>' do
    it 'follows a leader on this computer or the home network without the trust warning' do
      expect(h.link_uri(['link druby://127.0.0.1:5000', 'link', 'druby://127.0.0.1:5000'])).to eq(['druby://127.0.0.1:5000', false])
      expect(h.link_uri(['link druby://localhost:5000', 'link', 'druby://localhost:5000'])).to eq(['druby://127.0.0.1:5000', false])
      expect(h.link_uri(['link druby://LOCALHOST:5000', 'link', 'druby://LOCALHOST:5000'])).to eq(['druby://127.0.0.1:5000', false])
      expect(h.link_uri(['link druby://192.168.1.5:5000', 'link', 'druby://192.168.1.5:5000'])).to eq(['druby://192.168.1.5:5000', false])
      expect(messages.messages).to be_empty
    end

    it 'follows a leader elsewhere, with a warning, as a link outside the home network' do
      expect(h.link_uri(['link druby://100.101.102.103:5000', 'link', 'druby://100.101.102.103:5000'])).to eq(['druby://100.101.102.103:5000', true])
      expect(messages.texts).to include('WARNING', 'not on this computer or your home network', 'Only link to a leader you trust')
      messages.messages.clear
      expect(h.link_uri(['link druby://mypc.example:5000', 'link', 'druby://mypc.example:5000'])).to eq(['druby://mypc.example:5000', true])
      expect(messages.texts).to include('WARNING')
    end

    it 'refuses a URI it cannot read' do
      ['druby:/10.0.0.5:5000', '10.0.0.5:5000', 'druby://10.0.0.5:5000?x', 'druby://10.1.2.3/8:5000'].each do |bad|
        messages.messages.clear
        expect(h.link_uri(["link #{bad}", 'link', bad])).to eq([nil, false])
        expect(messages.texts).to include('LINK needs a URI like')
      end
    end

    it 'still asks for a URI when none is given' do
      expect(h.link_uri(%w[link link])).to eq([nil, false])
      expect(messages.texts).to include('Must supply target URI')
    end
  end

  describe 'arguments that are not a creature to track' do
    it 'drops lan, follow, link, the link URI and an address' do
      expect(h.tracking_creature(['head 3 lan'])).to eq('')
      expect(h.tracking_creature(['head lan 3'])).to eq('')
      expect(h.tracking_creature(['follow'])).to eq('')
      expect(h.tracking_creature(['link druby://127.0.0.1:5000'])).to eq('')
      expect(h.tracking_creature(['head 3 lan 100.101.102.103'])).to eq('')
    end

    it 'keeps a real creature name' do
      expect(h.tracking_creature(['giant rat'])).to eq('giant rat')
    end
  end

  describe 'the follower hook and wait loop' do
    it "takes the leader's URI after checking with the game, and drops the hook" do
      expect(h.wait_for_rally(rally('Alpha', uri))).to eq(uri)
      expect(group.checks).to eq(1)
      expect(h::DownstreamHook.added).to eq(['uri_status'])
      expect(h::DownstreamHook.removed).to eq(['uri_status'])
    end

    it 'takes nothing from lines that only look like a rally' do
      said = %{<preset id="speech">Mallory says, "</preset>rallying at druby://10.0.0.9:1."}
      recited = %{(OOC) Alpha's player whispers to the group, "Bigshot members (0/2) rallying at druby://10.0.0.9:1."}
      expect(h.wait_for_rally(said, recited)).to be_nil
      expect(group.checks).to eq(0)
    end

    it 'finds the leader when Lich did not know it yet' do
      group.leader = nil
      group.on_check = -> { group.leader = h::GameObj.new('Alpha') }
      expect(h.wait_for_rally(rally('Alpha', uri))).to eq(uri)
    end

    it 'refuses a leader the game no longer reports in this room' do
      group.on_check = -> { group.leader = nil }
      expect(h.wait_for_rally(rally('Alpha', uri))).to be_nil
      expect(messages.texts).to include('Ignoring a Bigshot rally from Alpha', 'unknown')
    end

    it "refuses a rally from someone Lich wrongly took for the leader, once the game corrects it" do
      group.leader = h::GameObj.new('Mallory')
      group.on_check = -> { group.leader = h::GameObj.new('Alpha') }
      expect(h.wait_for_rally(rally('Mallory', 'druby://10.0.0.9:1'))).to be_nil
    end

    it 'asks the game again before accepting a rally inside the 10 second window' do
      group.on_check = -> { group.leader = h::GameObj.new('Alpha') }
      stale_leader = -> { group.leader = h::GameObj.new('Mallory') }
      expect(h.wait_for_rally(rally('Mallory', 'druby://10.0.0.9:1'), stale_leader, rally('Mallory', 'druby://10.0.0.9:1'))).to be_nil
      expect(group.checks).to eq(2)
    end

    it 'checks again after 10 seconds, so a leader turned down earlier is followed' do
      h::Time.fake = ::Time.at(1_000)
      group.on_check = -> { group.leader = nil }
      later = lambda {
        h::Time.fake += 11
        group.on_check = -> { group.leader = h::GameObj.new('Alpha') }
      }
      expect(h.wait_for_rally(rally('Alpha', uri), later, rally('Alpha', uri))).to eq(uri)
      expect(group.checks).to eq(2)
    end

    it 'does not ask the game again for every refused rally inside the window' do
      h::Time.fake = ::Time.at(1_000)
      expect(h.wait_for_rally(rally('Mallory', 'druby://10.0.0.9:1'), rally('Bravo', 'druby://10.0.0.9:1'))).to be_nil
      expect(group.checks).to eq(1)
    end

    it 'does not follow a rally when GROUP gets no answer, and says so once' do
      group.answers = false
      expect(h.wait_for_rally(rally('Alpha', uri), rally('Alpha', uri))).to be_nil
      expect(messages.texts.scan('No answer to GROUP').size).to eq(1)
    end

    it 'follows the next rally once GROUP is answered again' do
      group.answers = false
      answered = -> { group.answers = nil }
      expect(h.wait_for_rally(rally('Alpha', uri), answered, rally('Alpha', uri))).to eq(uri)
    end

    it 'does not take a stray group status line for the answer: the reply must list the leader' do
      group.lists = false
      expect(h.wait_for_rally(rally('Alpha', uri), rally('Alpha', uri))).to be_nil
      expect(messages.texts.scan('GROUP did not list Alpha as your group leader').size).to eq(1)
      group.lists = nil
      expect(h.wait_for_rally(rally('Alpha', uri))).to eq(uri)
    end

    it 'says so when the re-check for this rally names someone else as leader' do
      group.on_check = -> { group.leader = h::GameObj.new('Alpha') }
      stale_leader = -> { group.leader = h::GameObj.new('Mallory') }
      expect(h.wait_for_rally(rally('Mallory', 'druby://10.0.0.9:1'), stale_leader, rally('Mallory', 'druby://10.0.0.9:1'))).to be_nil
      expect(messages.texts).to include('GROUP did not list Mallory as your group leader')
    end

    it 'does not follow when the member list came but the status line did not' do
      group.answers = :members_only
      expect(h.wait_for_rally(rally('Alpha', uri))).to be_nil
      expect(messages.texts).to include('No answer to GROUP')
    end

    it "does not follow when the re-check for this rally loses its status line" do
      reply_cut_short = -> { group.answers = :members_only }
      lines = [rally('Mallory', 'druby://10.0.0.9:1'), reply_cut_short, rally('Alpha', uri)]
      expect(h.wait_for_rally(*lines)).to be_nil
      expect(group.checks).to eq(2)
    end

    it 'says GROUP went unanswered rather than naming a remembered leader' do
      group.answers = false
      expect(h.wait_for_rally(rally('Mallory', 'druby://10.0.0.9:1'))).to be_nil
      expect(messages.texts).to include('No answer to GROUP')
      expect(messages.texts).not_to include('Ignoring a Bigshot rally from Mallory')
    end

    it 'refuses a rally from someone who is not the leader' do
      expect(h.wait_for_rally(rally('Mallory', 'druby://10.0.0.9:1234'))).to be_nil
      expect(messages.texts).to include('Ignoring a Bigshot rally from Mallory')
    end

    it "takes the leader's home network URI" do
      expect(h.wait_for_rally(rally('Alpha', 'druby://192.168.1.7:5000'))).to eq('druby://192.168.1.7:5000')
    end

    it "refuses the leader's URI when it is not on this computer or the home network" do
      expect(h.wait_for_rally(rally('Alpha', 'druby://203.0.113.5:54733'))).to be_nil
      expect(messages.texts).to include("Ignoring Alpha's Bigshot rally", 'link druby://203.0.113.5:54733')
    end

    it 'does not suggest a link that cannot work for an out-of-date IPv6 rally' do
      expect(h.wait_for_rally(rally('Alpha', 'druby://fe80::1%8:54733'))).to be_nil
      expect(messages.texts).to include("Ignoring Alpha's Bigshot rally")
      expect(messages.texts).not_to include('link druby://fe80')
    end

    it 'still explains a refused URI from a sender it already turned down once' do
      group.on_check = -> { group.leader = nil }
      leader_returns = -> { group.leader = h::GameObj.new('Alpha') }
      h.wait_for_rally(rally('Alpha', uri), leader_returns, rally('Alpha', 'druby://203.0.113.5:1'))
      expect(messages.texts).to include('your group leader, as of the last GROUP check, is unknown', "Ignoring Alpha's Bigshot rally")
    end
  end
end

# Bigshot::Group#all_present? decides when the leader stops waiting for
# followers. It is extracted with its GROUP refresh helper and run against a
# stub Group tracker, room roster and clock.
module BigshotAllPresentSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  ALL_PRESENT_SRC = extract_from_source(SOURCE, /^    def all_present\?\n.*?^    def refresh_group_list\n.*?^    end\n(?:    private :refresh_group_list\n)?/m,
                                        label: 'all_present? and refresh_group_list', source_path: SOURCE_PATH)

  module Harness
    Member = Struct.new(:noun)

    # Stands in for one follower's remote Bigshot.
    class Follower
      def ping; end
    end

    module Lich
      module Gemstone
        module Claim
          module Lock
            def self.locked?
              false
            end
          end
        end

        # Lich's tracker: +members+ is what Lich currently believes, and
        # +check+ replaces it with what GROUP would report (+reply+).
        module Group
          class << self
            attr_accessor :members, :reply, :checks

            def check
              self.checks += 1
              self.members = reply.map { |noun| Member.new(noun) }
            end
          end
        end
      end
    end

    # The wait loop's clock, so the 5 second refresh limit can be stepped over.
    class Time
      class << self
        attr_accessor :fake

        def now
          fake || ::Time.now
        end
      end
    end

    # A leader-side Bigshot::Group with its follower list and room roster.
    class LeaderGroup
      attr_accessor :room

      def initialize(names)
        @members = names.to_h { |name| [name, Follower.new] }
        @room = names.dup
      end

      def member_online
        @members.each { |name, member| yield(name, member) }
      end

      def checkpcs
        room
      end

      module_eval(ALL_PRESENT_SRC)
    end
  end
end

RSpec.describe 'bigshot Bigshot::Group#all_present?' do
  let(:h) { BigshotAllPresentSpec::Harness }
  let(:group) { h::Lich::Gemstone::Group }
  let(:leader_group) { h::LeaderGroup.new(%w[Bravo]) }

  before do
    group.members = [h::Member.new('Bravo')]
    group.reply = %w[Bravo]
    group.checks = 0
    h::Time.fake = ::Time.at(1_000)
  end

  it 'is true when every follower is in the room and in the group, without sending GROUP' do
    expect(leader_group.all_present?).to be(true)
    expect(group.checks).to eq(0)
  end

  it 'is false while a follower is out of the room, without sending GROUP' do
    leader_group.room = []
    expect(leader_group.all_present?).to be(false)
    expect(group.checks).to eq(0)
  end

  it 'refreshes the group when a follower is back in the room but missing from the list' do
    group.members = []
    expect(leader_group.all_present?).to be(true)
    expect(group.checks).to eq(1)
  end

  it 'stays false if GROUP does not list them either' do
    group.members = []
    group.reply = []
    expect(leader_group.all_present?).to be(false)
    expect(group.checks).to eq(1)
  end

  it 'sends GROUP at most every 5 seconds while it waits' do
    group.members = []
    group.reply = []
    3.times { leader_group.all_present? }
    expect(group.checks).to eq(1)
    h::Time.fake += 5
    leader_group.all_present?
    expect(group.checks).to eq(2)
  end

  it 'keeps the refresh private, so followers cannot call it over DRb' do
    expect(leader_group.respond_to?(:refresh_group_list)).to be(false)
  end
end

module BigshotCondemnSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  CMD_CONDEMN_SRC = extract(/^  def cmd_condemn\(npc\).*?^  end$/m, 'cmd_condemn')
  CONDEMN_CHARGES_SRC = extract(/^  def condemn_charges.*?^  end$/m, 'condemn_charges')

  # cmd_condemn relies on cmd_spell to re-check the target after the query.
  extract(%r{^  def cmd_spell\(.*?^    return if id\.to_s !~ /902\|411/ && \(dead_or_gone\?\(target\) \|\| !still_targetable\?\(target\.id\)\)$}m,
          'cmd_spell target re-check')

  DISPATCH_SRC = extract(/^    elsif \(command =~ \/\^condemn.*?\/i\)\n      cmd_condemn\(npc\)$/,
                         'condemn dispatch')
  DISPATCH_RE = Regexp.new(DISPATCH_SRC[%r{=~ /(.*?)/i}, 1], Regexp::IGNORECASE)

  # Representative SPELL output using the wording from the game log.
  def self.spell_output(charges)
    [
      '<output class="mono"/>',
      'Current spells:',
      "You have stored enough holy magic for #{charges} out of 8 empowered casts of Condemn, with 3/7 toward your next charge.",
      '<output class=""/>',
      '<prompt time="1">&gt;</prompt>'
    ]
  end

  Target = Struct.new(:id)

  class Harness
    module Lich
      module Util
        class << self
          attr_accessor :reply, :calls
        end

        def self.quiet_command_xml(command, start_pattern, end_pattern = /<prompt/, *_rest)
          (@calls ||= []) << [command, start_pattern, end_pattern]
          reply.call
        end
      end
    end

    class SpellDouble
      attr_accessor :known

      def initialize
        @known = true
      end

      def known?
        @known
      end
    end

    class Spell
      def self.book
        @book ||= Hash.new { |h, k| h[k] = SpellDouble.new }
      end

      def self.[](num)
        book[num]
      end
    end

    attr_accessor :gone, :targetable
    attr_reader :spell_calls

    def initialize
      @gone = false
      @targetable = true
      @spell_calls = []
    end

    def debug_msg(*); end
    def dead_or_gone?(_npc) = @gone
    def still_targetable?(_id) = @targetable

    # Stands in for cmd_spell, including its target re-check.
    def cmd_spell(id:, extra:, target:, **)
      return if dead_or_gone?(target) || !still_targetable?(target.id)

      @spell_calls << [id, extra.to_s.strip, target.id.to_s]
    end

    class_eval(CMD_CONDEMN_SRC, SOURCE_PATH)
    class_eval(CONDEMN_CHARGES_SRC, SOURCE_PATH)
  end
end

RSpec.describe 'bigshot cmd_condemn' do
  let(:h) { BigshotCondemnSpec::Harness }
  let(:bs) { h.new }
  let(:npc) { BigshotCondemnSpec::Target.new('555') }

  before do
    h::Spell.book.clear
    h::Lich::Util.calls = []
    reply(BigshotCondemnSpec.spell_output(1))
  end

  def reply(lines)
    h::Lich::Util.reply = -> { lines }
  end

  def evoked
    bs.spell_calls.select { |id, extra, _| id == 309 && extra == 'evoke' }.map(&:last)
  end

  describe 'command parsing' do
    it('matches "condemn"') do
      expect('condemn').to match(BigshotCondemnSpec::DISPATCH_RE)
    end

    it 'does not match a longer word' do
      expect('condemnation').not_to match(BigshotCondemnSpec::DISPATCH_RE)
    end
  end

  it 'evokes Condemn at the target with one stored charge' do
    bs.cmd_condemn(npc)
    expect(evoked).to eq(['555'])
  end

  it 'does not evoke with zero stored charges' do
    reply(BigshotCondemnSpec.spell_output(0))
    bs.cmd_condemn(npc)
    expect(evoked).to be_empty
  end

  it 'fails closed when the SPELL query times out (empty reply)' do
    reply([])
    bs.cmd_condemn(npc)
    expect(evoked).to be_empty
  end

  it 'fails closed when the charge line is missing from SPELL output' do
    reply([
            '<output class="mono"/>',
            'Current spells:',
            '<prompt time="1">&gt;</prompt>'
          ])
    bs.cmd_condemn(npc)
    expect(evoked).to be_empty
  end

  it 'does not query SPELL when 309 is not known' do
    h::Spell[309].known = false
    bs.cmd_condemn(npc)
    expect(h::Lich::Util.calls).to be_empty
  end

  it 'does not evoke when the target dies during the SPELL query' do
    h::Lich::Util.reply = lambda {
      bs.gone = true
      BigshotCondemnSpec.spell_output(1)
    }
    bs.cmd_condemn(npc)
    expect(evoked).to be_empty
  end

  # issue_command shows lines before start_pattern on screen, so capture
  # must begin at SPELL's first line.
  it 'starts the quiet SPELL capture at the first line of SPELL output' do
    bs.cmd_condemn(npc)
    _command, start_pattern, = h::Lich::Util.calls.first
    expect(BigshotCondemnSpec.spell_output(1).first).to match(start_pattern)
  end
end

# Profile loads (CLI ";bigshot profile load", the settings window's Load
# Profile, and settings already in UserVars.op at startup) fill missing keys
# with Setup's defaults. A profile with no flee_message key left
# UserVars.op["flee_message"] nil, and the downstream monitor's
# /#{UserVars.op["flee_message"]}/i then matched every game line and set
# $bigshot_flee, so bigshot left rooms right after targeting.
module BigshotSettingsDefaultsSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  CATEGORIES_SRC = extract(/^    @@categories = \{\n.*?^    \}$/m, 'Setup @@categories')
  TRANSIENT_KEYS_SRC = extract(/^    TRANSIENT_KEYS = %i\[.*?\]\.freeze$/m, 'Setup::TRANSIENT_KEYS')
  WITH_DEFAULTS_SRC = extract(/^    def self\.with_defaults\(.*?^    end$/m, 'Setup.with_defaults')
  PROFILE_SRC = extract(/^  def self\.profile\(vars\).*?^  end$/m, 'Bigshot.profile')
  SETUP_INITIALIZE_SRC = extract(/^    def initialize\(settings\)\n.*?^    end$/m, 'Setup#initialize')
  BIGSHOT_INITIALIZE_SRC = extract(/^  def initialize\(options = nil, group = nil\)\n.*?^  end$/m, 'Bigshot#initialize')
  FLEE_MESSAGE_COND_SRC = extract(/(?<=elsif )server_string =~ \/#\{UserVars\.op\["flee_message"\]\}\/i && .*$/,
                                  'flee_message monitor condition')

  # Gtk-free stand-in for Bigshot::Setup holding the real table and helper.
  class Setup
    class_eval(CATEGORIES_SRC)
    class_eval(TRANSIENT_KEYS_SRC)
    class_eval(WITH_DEFAULTS_SRC)
  end

  module UserVars
    class << self
      attr_accessor :op
    end
  end

  # Evaluates the monitor's real flee_message condition against +op+.
  def self.flee_message_matches?(op, line)
    UserVars.op = op
    scope = binding
    scope.local_variable_set(:server_string, line)
    scope.eval(FLEE_MESSAGE_COND_SRC) ? true : false
  end
end

RSpec.describe 'bigshot Setup.with_defaults' do
  let(:setup) { BigshotSettingsDefaultsSpec::Setup }

  # Trimmed from the reported profile: no flee_message, lone_targets_only, etc.
  let(:reported_profile) do
    {
      'resting_room_id'    => '1438',
      'hunting_room_id'    => '5287',
      'hunting_boundaries' => '5644,5323,5297,5268',
      'always_flee_from'   => "pra'eda,mezic,spectral shade",
      'invalid_targets'    => '',
      'targets'            => '.*tree spirit',
      'profile_current'    => 'tree spirit',
      'flee_count'         => '3',
      'pull'               => true,
      'deader'             => false,
      'hunting_commands'   => 'incant 912, incant 903 channel evoke(xx)',
      'boons_flee'         => ['magic_resistance'],
      'flee_clouds'        => true,
      'save_profile_name'  => ''
    }
  end

  it 'fills a missing flee_message with an empty string' do
    expect(setup.with_defaults(reported_profile)['flee_message']).to eq('')
  end

  it 'stops the monitor treating every game line as a flee message' do
    line = '<dialogData id=\'Buffs\' clear=\'t\'></dialogData>'
    expect(BigshotSettingsDefaultsSpec.flee_message_matches?(reported_profile, line)).to be(true)
    expect(BigshotSettingsDefaultsSpec.flee_message_matches?(setup.with_defaults(reported_profile), line)).to be(false)
  end

  it 'still honors a configured flee_message' do
    filled = setup.with_defaults(reported_profile.merge('flee_message' => 'ground trembles'))
    expect(BigshotSettingsDefaultsSpec.flee_message_matches?(filled, 'The ground trembles violently!')).to be(true)
    expect(BigshotSettingsDefaultsSpec.flee_message_matches?(filled, 'Your disk arrives.')).to be(false)
  end

  it 'fills other keys an older profile lacks' do
    filled = setup.with_defaults(reported_profile)
    expect(filled['lone_targets_only']).to be(false)
    expect(filled['flee_webs']).to be(false)
    expect(filled['boons_ignore']).to eq([])
  end

  it 'fills deader as false, matching the runtime default' do
    expect(setup.with_defaults({})['deader']).to be(false)
  end

  it 'never overwrites existing values, including false and empty strings' do
    filled = setup.with_defaults(reported_profile.merge('pull' => false, 'flee_message' => ''))
    expect(filled['pull']).to be(false)
    expect(filled['flee_message']).to eq('')
    expect(filled['flee_count']).to eq('3')
    expect(filled['targets']).to eq('.*tree spirit')
    expect(filled['boons_flee']).to eq(['magic_resistance'])
  end

  it 'replaces nil values with defaults' do
    expect(setup.with_defaults({ 'flee_message' => nil })['flee_message']).to eq('')
  end

  it 'keeps unknown keys' do
    expect(setup.with_defaults({ 'my_custom_key' => 'x' })['my_custom_key']).to eq('x')
  end

  it 'does not add widget-only keys unless asked' do
    filled = setup.with_defaults({})
    setup::TRANSIENT_KEYS.each { |key| expect(filled).not_to have_key(key.to_s) }

    with_transient = setup.with_defaults({}, string_keys: false, include_transient: true)
    setup::TRANSIENT_KEYS.each { |key| expect(with_transient).to have_key(key) }
  end

  it 'keeps the requested key type' do
    expect(setup.with_defaults({}).keys).to all(be_a(String))
    expect(setup.with_defaults({}, string_keys: false).keys).to all(be_a(Symbol))
  end

  it 'does not modify its argument' do
    profile = reported_profile.dup
    setup.with_defaults(profile)
    expect(profile).to eq(reported_profile)
  end

  it 'treats nil settings as empty' do
    expect(setup.with_defaults(nil)['flee_message']).to eq('')
  end

  it 'does not share array defaults between filled hashes' do
    a = setup.with_defaults({})
    b = setup.with_defaults({})
    a['boons_ignore'] << 'regen'
    expect(b['boons_ignore']).to eq([])
  end

  describe 'wiring' do
    it 'fills defaults on CLI profile load' do
      expect(BigshotSettingsDefaultsSpec::PROFILE_SRC).to include('UserVars.op = Setup.with_defaults(from_file)')
    end

    it 'fills defaults when the settings window opens' do
      expect(BigshotSettingsDefaultsSpec::SETUP_INITIALIZE_SRC).to include('Setup.with_defaults(@settings, string_keys: false')
    end

    it 'fills defaults for settings already loaded when bigshot starts' do
      expect(BigshotSettingsDefaultsSpec::BIGSHOT_INITIALIZE_SRC).to include('UserVars.op = Setup.with_defaults(UserVars.op)')
    end
  end
end

# The interaction monitor's two lists (;bigshot setup, Misc tab: "Watch for
# strings (or regexes) that contain" and "....except if they also contain"),
# stored as "||"-separated text in UserVars.op.
#   - the defaults live in Setup's settings table, which bigshot, a profile
#     load and bsprofiles all read, so a missing list gets the real default and
#     an empty one is a list the player emptied
#   - one entry that is not a valid pattern must not stop the monitor
module BigshotMonitorListsSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  SEED_SRC = extract(/^if UserVars\n.*?^end$/m, 'UserVars.op startup block')
  MONITOR_PATTERN_SRC = extract(/^  def monitor_pattern\(key, list_name\).*?^  end$/m, 'monitor_pattern')
  MONITOR_INTERACTION_SRC = extract(/^  def monitor_interaction\(\).*?^  end$/m, 'monitor_interaction')

  # What a character who never edited the safe list has stored: the old
  # double-quoted default, backslashes gone.
  DAMAGED_SAFE_DEFAULT = "[(?!Private)w*]-GS(?:T|IV):||We've noted a troubling increase in bandit activity recently||inviting you to join||Dreavening"

  module UserVars
    class << self
      attr_accessor :op

      def save = nil
    end
  end

  module Char
    def self.name = 'Tester'
  end

  # What a hunt starts with when +op+ is stored: the real startup block, then
  # the real with_defaults, as Bigshot#initialize calls it.
  def self.seed(op)
    UserVars.op = op
    module_eval(SEED_SRC)
    UserVars.op = BigshotSettingsDefaultsSpec::Setup.with_defaults(UserVars.op)
  end

  # Stand-in for Bigshot holding the real monitor methods.
  class Harness
    attr_reader :warnings, :monitor_code

    class_eval(MONITOR_PATTERN_SRC)
    class_eval(MONITOR_INTERACTION_SRC)

    def initialize(enabled: true)
      @MONITOR_INTERACTION = enabled
      @warnings = []
    end

    def debug_msg(*) = nil

    def message(_type, text)
      @warnings << text
    end

    def start_exec_script(code, *)
      @monitor_code = code
    end
  end

  # Stand-in for the exec script the monitor code runs in.
  class MonitorScript
    attr_reader :echoed

    def initialize(lines)
      @lines = lines.dup
      @echoed = []
    end

    def get = @lines.shift
    def running?(_name) = true

    def echo(text)
      @echoed << text
    end

    def run(code)
      instance_eval(code)
      self
    end
  end

  # Starts the monitor with +op+ as the stored settings, feeds it +lines+ and
  # returns the lines it raised an alert for, plus the harness.
  def self.alerts(op, lines)
    UserVars.op = op
    harness = Harness.new
    harness.monitor_interaction
    script = MonitorScript.new(lines).run(harness.monitor_code)
    [script.echoed.map { |text| text.delete_prefix('AUTOBOT ALERT: ') }, harness]
  end
end

RSpec.describe 'bigshot interaction monitor lists' do
  ns = BigshotMonitorListsSpec

  def as_pattern(list)
    Regexp.new(list.gsub('||', '|'), Regexp::IGNORECASE)
  end

  describe 'default lists at startup' do
    let(:seeded) { ns.seed({}) }

    it 'stores the defaults with their backslashes' do
      expect(seeded['monitor_safe_strings']).to start_with('\[(?!Private)\w*\]-GS(?:T|IV):||We\'ve noted')
      expect(seeded['monitor_strings']).to include('[Rr](\s)*[Ee](\s)*[Pp](\s)*[Oo](\s)*[Rr](\s)*[Tt]')
    end

    it 'counts public channel chat as safe, but not a private channel' do
      safe = as_pattern(seeded['monitor_safe_strings'])
      expect(safe).to match('[General]-GSIV:Somebody: "please SEND help"')
      expect(safe).to match('[Merchant]-GST:Somebody: "selling"')
      expect(safe).not_to match('[Private]-GSIV:Somebody: "are you there?"')
    end

    it 'watches for REPORT spelled out with any whitespace' do
      expect(as_pattern(seeded['monitor_strings'])).to match("r e p\to r t")
    end

    it 'leaves a list the user emptied empty' do
      op = ns.seed({ 'monitor_strings' => '', 'monitor_safe_strings' => '' })
      expect(op['monitor_strings']).to eq('')
      expect(op['monitor_safe_strings']).to eq('')
    end

    it 'gives a loaded profile that has no lists the defaults, at the load and at later starts' do
      loaded = BigshotSettingsDefaultsSpec::Setup.with_defaults({ 'monitor_interaction' => true })
      expect(ns.seed(loaded)).to include(seeded.slice('monitor_strings', 'monitor_safe_strings'))
      expect(seeded['monitor_strings']).to start_with('SEND||POLICY')
    end

    it 'repairs a stored copy of the old safe default that lost its backslashes' do
      op = ns.seed({ 'monitor_strings' => 'SEND', 'monitor_safe_strings' => ns::DAMAGED_SAFE_DEFAULT.dup })
      expect(op['monitor_safe_strings']).to eq(seeded['monitor_safe_strings'])
      expect(op['monitor_strings']).to eq('SEND')
    end

    it 'leaves an edited safe list alone, even one built on the old default' do
      edited = "#{ns::DAMAGED_SAFE_DEFAULT}||my friend"
      expect(ns.seed({ 'monitor_safe_strings' => edited.dup })['monitor_safe_strings']).to eq(edited)
      expect(ns.seed({ 'monitor_safe_strings' => 'Dreavening' })['monitor_safe_strings']).to eq('Dreavening')
    end
  end

  describe 'building a pattern from a list' do
    let(:harness) { ns::Harness.new }

    def pattern_for(harness, list)
      BigshotMonitorListsSpec::UserVars.op = { 'monitor_strings' => list }
      harness.monitor_pattern('monitor_strings', 'watch')
    end

    it 'joins the entries' do
      expect(pattern_for(harness, 'taps you||nods to you')).to eq('taps you|nods to you')
      expect(harness.warnings).to be_empty
    end

    it 'matches nothing for an empty or missing list' do
      ['', nil, '||'].each do |list|
        source = pattern_for(harness, list)
        expect(Regexp.new(source)).not_to match('')
        expect(Regexp.new(source)).not_to match('Somebody taps you.')
      end
      expect(harness.warnings).to be_empty
    end

    it 'drops blank entries instead of matching every line' do
      expect(pattern_for(harness, 'taps you||||nods to you||')).to eq('taps you|nods to you')
    end

    it 'keeps a list that is only valid as a whole' do
      expect(pattern_for(harness, '(taps||nods to) you')).to eq('(taps|nods to) you')
      expect(harness.warnings).to be_empty
    end

    it 'leaves out an entry that is not a valid pattern and says which' do
      expect(pattern_for(harness, 'taps you||(||nods to you')).to eq('taps you|nods to you')
      expect(harness.warnings.size).to eq(1)
      expect(harness.warnings.first).to include('"("').and include('watch list').and include(';bigshot setup')
    end

    it 'matches nothing, with a warning, when the entries only clash with each other' do
      source = pattern_for(harness, '(?<who>taps) you||(nods)\1')
      expect(source).to eq('(?!)')
      expect(harness.warnings.size).to eq(1)
      expect(harness.warnings.first).to include('watch list').and include(';bigshot setup')
    end

    it 'matches nothing when no entry is valid' do
      source = pattern_for(harness, '(||[a')
      expect(source).to eq('(?!)')
      expect(harness.warnings.size).to eq(2)
    end
  end

  describe 'the running monitor' do
    let(:whisper) { 'Somebody whispers, "Are you there?"' }
    let(:chat) { '[General]-GSIV:Somebody: "SEND me a whisper"' }
    let(:swing) { 'You swing a broadsword at a kobold!' }

    it 'alerts on a watched line, not on channel chat or ordinary lines' do
      alerts, harness = ns.alerts(ns.seed({}), [swing, chat, whisper])
      expect(alerts).to eq([whisper])
      expect(harness.warnings).to be_empty
    end

    it 'ignores letter case in both lists' do
      op = { 'monitor_strings' => 'whispers,', 'monitor_safe_strings' => 'dreavening' }
      alerts, = ns.alerts(op, ['SOMEBODY WHISPERS, "HI"', 'Dreavening whispers, "Hi."'])
      expect(alerts).to eq(['SOMEBODY WHISPERS, "HI"'])
    end

    it 'still starts and alerts when one watch entry is not a valid pattern' do
      alerts, harness = ns.alerts({ 'monitor_strings' => 'whispers,||(', 'monitor_safe_strings' => 'Dreavening' }, [swing, whisper])
      expect(alerts).to eq([whisper])
      expect(harness.warnings.size).to eq(1)
    end

    it 'still starts when one safe entry is not a valid pattern' do
      alerts, harness = ns.alerts({ 'monitor_strings' => 'whispers,', 'monitor_safe_strings' => '[a||there' }, [whisper, 'Else whispers, "Hi."'])
      expect(alerts).to eq(['Else whispers, "Hi."'])
      expect(harness.warnings.first).to include('"[a"').and include('safe list')
    end

    it 'raises no alert at all with an empty watch list' do
      alerts, harness = ns.alerts({ 'monitor_strings' => '', 'monitor_safe_strings' => '' }, [swing, chat, whisper])
      expect(alerts).to be_empty
      expect(harness.warnings).to contain_exactly(a_string_including('watch list is empty'))
    end

    it 'treats nothing as safe with an empty safe list' do
      alerts, = ns.alerts({ 'monitor_strings' => 'SEND||whispers,', 'monitor_safe_strings' => '' }, [swing, chat, whisper])
      expect(alerts).to eq([chat, whisper])
    end

    it 'takes quotes, slashes and #{ in an entry as plain pattern text' do
      tricky = 'says, "hi"/bye'
      alerts, = ns.alerts({ 'monitor_strings' => "#{tricky}||\#{boom}", 'monitor_safe_strings' => '' }, [swing, "Somebody #{tricky}", "a \#{boom} b"])
      expect(alerts).to eq(["Somebody #{tricky}", "a \#{boom} b"])
    end

    it 'starts nothing when Monitor Interactions is off' do
      ns::UserVars.op = ns.seed({})
      harness = ns::Harness.new(enabled: false)
      harness.monitor_interaction
      expect(harness.monitor_code).to be_nil
    end
  end
end

RSpec.describe 'bigshot setup finding its editor' do
  path = find_lic_source('bigshot.lic', from: __dir__)
  source = File.read(path).gsub("\r\n", "\n")
  ensure_editor = extract_lic_method(source, 'ensure_editor', source_path: path)

  let(:requests) { [] }
  let(:messages) { [] }
  let(:script_dir) { Dir.mktmpdir('bigshot-editor') }

  after { FileUtils.rm_rf(script_dir) }

  # synced: whether lich5-update brings a new enough bsprofiles that Lich would run.
  def setup_host(synced:)
    asked = requests
    lines = messages
    installed = false
    host = Module.new
    { EDITOR: 'bsprofiles', EDITOR_MIN: '2.1.0', EDITOR_REPO: 'gs-scripts', SCRIPT_DIR: script_dir, UserVars: Struct.new(:tracked_scripts).new({}) }
      .each { |name, value| host.const_set(name, value) }
    host.const_set(:Script, Module.new do
      define_singleton_method(:exists?) { |_name| true }
      # With a minimum, true means the installed copy is older, as in Lich.
      define_singleton_method(:version) { |_name, min = nil| min ? !installed : '2.0.0' }
    end)
    lich = host.const_set(:Lich, Module.new)
    lich.const_set(:Messaging, Module.new { define_singleton_method(:msg) { |_style, text| lines << text } })
    lich.const_set(:Util, Module.new).const_set(:Update, Module.new do
      define_singleton_method(:request) do |line|
        asked << line
        installed = synced
      end
    end)
    host
  end

  define_method(:run_ensure_editor) do |synced:|
    host = setup_host(synced: synced)
    host.module_eval(ensure_editor, path)
    host.ensure_editor
  end

  def custom_copy(*folders)
    copy = File.join(script_dir, 'custom', *folders, 'bsprofiles.lic')
    FileUtils.mkdir_p(File.dirname(copy))
    File.write(copy, '')
    copy
  end

  [[], ['fork']].each do |folders|
    it "names an old copy in #{['scripts/custom', *folders].join('/')} instead of installing one Lich would not run" do
      copy = custom_copy(*folders)

      expect(run_ensure_editor(synced: false)).to be(false)
      expect(requests).to be_empty
      expect(messages.join).to include(copy, '2.0.0', 'needs bsprofiles 2.1.0 or newer')
    end
  end

  it 'still installs when the only custom copy is deeper than Lich looks' do
    custom_copy('archive', 'old')

    expect(run_ensure_editor(synced: true)).to be(true)
    expect(requests).to eq(['--track=gs-scripts:bsprofiles.lic', '--sync=gs-scripts'])
  end

  it 'tracks and syncs bsprofiles when there is no custom copy' do
    expect(run_ensure_editor(synced: true)).to be(true)
    expect(requests).to eq(['--track=gs-scripts:bsprofiles.lic', '--sync=gs-scripts'])
  end
end

# Sorcerer update of 2026-12-30: SACRIFICE EMPOWER/CHANNEL, and the summoning
# spells' casting rules.
module BigshotSorcererSpec
  SOURCE_PATH = find_lic_source('bigshot.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")

  def self.extract(pattern, label)
    extract_from_source(SOURCE, pattern, label: label, source_path: SOURCE_PATH)
  end

  CMD_SRC = extract(/^  def cmd_sacrifice\(target, verb = nil\).*?^  end$/m, 'cmd_sacrifice')
  SELFCAST_SRC = extract(/^  def spell_is_selfcast\?\(spell_id\).*?^  end$/m, 'spell_is_selfcast?')
  # cmd_spell down to its cooldown checks, before anything is cast
  CMD_SPELL_GATE_SRC = "#{extract(/^  def cmd_spell\(.*?^    return if \[140, .*?$/m, 'cmd_spell guards')}\n    :cast\n  end"
  DISPATCH_SRC = extract(/^    elsif \(command =~ \/\^sacrifice.*?^      cmd_sacrifice\(npc, \$1\)$/m, 'sacrifice dispatch')

  Target = Struct.new(:id)

  class Harness
    module Effects
      class Registry
        attr_accessor :names

        def active?(name) = names.include?(name)
      end
      Spells = Registry.new
      Cooldowns = Registry.new
    end

    module Resources
      class << self
        attr_accessor :shadow_essence
      end
    end

    module Char
      class << self
        attr_accessor :spirit
      end
    end

    module Lich
      module Util
        class << self
          attr_accessor :appraisal
        end

        def self.issue_command(*, **) = [appraisal]
      end
    end

    SpellDouble = Struct.new(:num, :name) do
      def known? = true
      def active? = false
      def mana_cost = 0
    end

    class Spell
      NAMES = { 597 => 'Rapid Fire Penalty', 750 => 'Summon Horde' }.freeze
      def self.[](num) = NAMES[num] && SpellDouble.new(num, NAMES[num])
    end

    attr_reader :sent

    def initialize
      @sent = []
    end

    def debug_msg(*); end
    def waitrt?; end
    def waitcastrt?; end
    def checkprep = 'None'
    def dead_or_gone?(_npc) = false
    def still_targetable?(_id) = true
    def fput(command) = @sent << command

    class_eval(CMD_SRC, SOURCE_PATH)
    class_eval(SELFCAST_SRC, SOURCE_PATH)
    class_eval(CMD_SPELL_GATE_SRC, SOURCE_PATH)
    class_eval("def dispatch(command, npc)\n#{DISPATCH_SRC.sub('elsif', 'if')}\n    end\n  end", SOURCE_PATH)
  end
end

RSpec.describe 'bigshot sacrifice and summoning commands' do
  let(:h) { BigshotSorcererSpec::Harness }
  let(:bs) { h.new }
  let(:npc) { BigshotSorcererSpec::Target.new('555') }

  before do
    h::Effects::Spells.names = ['Summon Horde']
    h::Effects::Cooldowns.names = []
    h::Resources.shadow_essence = 5
    h::Char.spirit = 10
    h::Lich::Util.appraisal = 'The troll is large in size and is enticingly frail.'
  end

  it 'sends sacrifice empower, not a plain sacrifice' do
    bs.dispatch('sacrifice empower', npc)
    expect(bs.sent).to eq(['sacrifice empower'])
  end

  # "sacrifice target" reaches the dispatch with the creature's id filled in;
  # "Sacrifice Target" arrives as "sacrifice target", since only lowercase
  # "target" is replaced.
  ['sacrifice', 'sacrifice #555', 'sacrifice target', 'SACRIFICE'].each do |command|
    it "runs a plain sacrifice at the target for #{command.inspect}" do
      bs.dispatch(command, npc)
      expect(bs.sent).to eq(['sacrifice #555'])
    end
  end

  it 'skips a plain sacrifice of a target that is not frail, on cooldown, or with too little spirit' do
    h::Lich::Util.appraisal = 'The troll is large in size.'
    bs.dispatch('sacrifice', npc)
    h::Lich::Util.appraisal = 'The troll is large in size and is enticingly frail.'
    h::Effects::Cooldowns.names = ['Sacrifice']
    bs.dispatch('sacrifice', npc)
    h::Effects::Cooldowns.names = []
    h::Char.spirit = 1
    bs.dispatch('sacrifice', npc)
    expect(bs.sent).to be_empty
  end

  ['infest', 'infest #555', 'mana', 'mana 3', 'fate', 'shift', 'teach'].each do |verb|
    it "skips sacrifice #{verb} instead of sacrificing the target" do
      bs.dispatch("sacrifice #{verb}", npc)
      expect(bs.sent).to be_empty
    end
  end

  it 'empowers with too little spirit for a plain sacrifice, or during its cooldown' do
    h::Char.spirit = 1
    h::Effects::Cooldowns.names = ['Sacrifice']
    bs.dispatch('sacrifice empower', npc)
    expect(bs.sent).to eq(['sacrifice empower'])
  end

  it 'waits for the empower cooldown' do
    h::Effects::Cooldowns.names = ['Sacrifice (Empower)']
    bs.cmd_sacrifice(npc, 'empower')
    expect(bs.sent).to be_empty
  end

  it 'keeps the two cooldowns apart' do
    h::Effects::Spells.names = ['Major Summoning']
    h::Effects::Cooldowns.names = ['Sacrifice (Empower)']
    bs.cmd_sacrifice(npc, 'channel')
    expect(bs.sent).to eq(['sacrifice channel'])
  end

  it 'does nothing with no shadow essence' do
    h::Resources.shadow_essence = 0
    bs.cmd_sacrifice(npc, 'empower')
    expect(bs.sent).to be_empty
  end

  it 'tries anyway when the essence count is unknown' do
    h::Resources.shadow_essence = nil
    bs.cmd_sacrifice(npc, 'empower')
    expect(bs.sent).to eq(['sacrifice empower'])
  end

  it 'does nothing with no minion out' do
    h::Effects::Spells.names = []
    %w[empower channel].each { |verb| bs.cmd_sacrifice(npc, verb) }
    expect(bs.sent).to be_empty
  end

  it 'does not channel into a horde' do
    bs.cmd_sacrifice(npc, 'channel')
    expect(bs.sent).to be_empty
  end

  it 'channels into an animated corpse' do
    h::Effects::Spells.names = ['Animate Dead']
    bs.cmd_sacrifice(npc, 'channel')
    expect(bs.sent).to eq(['sacrifice channel'])
  end

  # A self-cast INCANT clears the target first, and both spells refuse to cast
  # without one.
  it 'does not self-cast Minor Summoning (707) or Summon Horde (750)' do
    expect([707, 750].select { |id| bs.spell_is_selfcast?(id) }).to be_empty
  end

  it 'holds Summon Horde (750) while it is on cooldown' do
    target = BigshotSorcererSpec::Target.new('1')
    expect(bs.cmd_spell(id: 750, target: target)).to eq(:cast)
    h::Effects::Cooldowns.names = ['Summon Horde']
    expect(bs.cmd_spell(id: 750, target: target)).to be_nil
  end

  it 'skips a spell that is not in effect-list.xml' do
    expect(bs.cmd_spell(id: 799, target: BigshotSorcererSpec::Target.new('1'))).to be_nil
  end
end
