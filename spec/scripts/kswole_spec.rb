# frozen_string_literal: true

require_relative '../spec_helper'

module KSwoleSpec
  SOURCE_PATH = find_lic_source('kswole.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)
  RUN_SRC = extract_lic_method(SOURCE, 'run', source_path: SOURCE_PATH)

  module Harness
    class << self
      attr_accessor :lines, :replies, :commands, :avail_feats, :known_feats, :avail_shields,
                    :debuffs, :buffs, :cooldowns, :stunned, :sleeping, :muckled, :silenced, :cutthroat,
                    :known_spells, :affordable_spells, :running_scripts, :paused_scripts,
                    :raise_on_dothistimeout, :raise_on_force_channel
    end

    def self.reset!
      self.lines = []
      self.replies = []
      self.commands = []
      self.avail_feats = []
      self.known_feats = []
      self.avail_shields = []
      self.debuffs = []
      self.buffs = []
      self.cooldowns = []
      self.stunned = false
      self.sleeping = false
      self.muckled = false
      self.silenced = false
      self.cutthroat = false
      self.known_spells = []
      self.affordable_spells = []
      self.running_scripts = []
      self.paused_scripts = []
      self.raise_on_dothistimeout = false
      self.raise_on_force_channel = false
    end

    module Feat
      def self.available?(name) = Harness.avail_feats.include?(name)
      def self.known?(name) = Harness.known_feats.include?(name)
    end

    module Shield
      def self.available?(name) = Harness.avail_shields.include?(name)
    end

    module Effects
      module Debuffs
        def self.active?(name) = Harness.debuffs.include?(name)
      end

      module Buffs
        def self.active?(name) = Harness.buffs.include?(name)
      end

      module Cooldowns
        def self.active?(name) = Harness.cooldowns.include?(name)
      end
    end

    FakeSpell = Struct.new(:num) do
      def known? = Harness.known_spells.include?(num)
      def affordable? = Harness.affordable_spells.include?(num)

      def force_channel(target)
        raise 'channel error' if Harness.raise_on_force_channel

        Harness.commands << :"force_channel_#{num}_#{target}"
      end
    end

    module Spell
      def self.[](num) = FakeSpell.new(num)
    end

    module Char
      def self.name = 'Aoimoku'
    end

    module Script
      def self.running?(name) = Harness.running_scripts.include?(name)
      def self.pause(name) = Harness.paused_scripts << [:pause, name]
      def self.unpause(name) = Harness.paused_scripts << [:unpause, name]
    end

    class KSwole
      @creature_spell_preps = /^An? (?:.*)\bbanshee raises her voice/
      @dispelable_debuffs = ['Web', 'Calm']
      @scripts_to_pause = ['bigshot']

      def self.non_ks = nil
      def self.get = Harness.lines.shift
      def self.checkdead = false
      def self.checkstunned = Harness.stunned
      def self.sleeping? = Harness.sleeping
      def self.muckled? = Harness.muckled
      def self.silenced? = Harness.silenced
      def self.cutthroat? = Harness.cutthroat
      def self.waitcastrt? = nil
      def self.waitrt? = nil
      def self.sleep(_secs) = nil
      def self.fput(cmd) = Harness.commands << [:fput, cmd]

      def self.dothistimeout(cmd, _timeout, _rx)
        raise 'timeout error' if Harness.raise_on_dothistimeout

        Harness.commands << [:dothistimeout, cmd]
        reply = Harness.replies.shift
        Harness.debuffs.clear if cmd == 'feat dispel' && reply.to_s.include?('scouring away')
        reply
      end

      def self.wait
        raise 'wait must not be called on feat absorb cooldown'
      end
    end

    module_eval <<~RUBY, __FILE__, __LINE__ + 1
      class KSwole
        #{RUN_SRC}
      end
    RUBY
  end
end

RSpec.describe 'kswole.lic' do
  let(:harness) { KSwoleSpec::Harness }
  let(:kswole) { KSwoleSpec::Harness::KSwole }
  let(:prep_line) { 'A flickering mist-wreathed banshee raises her voice in a shrill, eerie song.' }
  let(:dispel_ok) { 'You reach for the emptiness within.  A single, hollow note reverberates through your core, resonating outward and scouring away the energies that cling to you.' }

  before { harness.reset! }

  it 'does not freeze in wait on feat absorb cooldown and still dispels active debuffs on the same line' do
    harness.avail_feats = ['Absorb Magic', 'Dispel Magic']
    harness.lines = [prep_line]
    harness.replies = [
      'You strain, but the void within remains stubbornly out of reach.  You need more time.',
      dispel_ok
    ]
    harness.debuffs = ['Web']

    kswole.run

    expect(harness.commands).to eq(
      [
        [:dothistimeout, 'feat absorb'],
        [:dothistimeout, 'feat dispel']
      ]
    )
  end

  it 'still dispels active debuffs on the same line after a refused shield mind' do
    harness.avail_shields = ['Shield Mind']
    harness.avail_feats = ['Dispel Magic']
    harness.lines = [prep_line]
    harness.replies = [
      'You cannot muster the necessary focus to shield your mind and soul quite so soon.',
      dispel_ok
    ]
    harness.debuffs = ['Calm']

    kswole.run

    expect(harness.commands).to eq(
      [
        [:dothistimeout, 'shield mind'],
        [:dothistimeout, 'feat dispel']
      ]
    )
  end

  it 'skips feat absorb while sleeping' do
    harness.avail_feats = ['Absorb Magic']
    harness.sleeping = true
    harness.lines = [prep_line]

    kswole.run
    expect(harness.commands).to eq([])
  end

  it 'skips shield mind while Assaulting or muckled' do
    harness.avail_shields = ['Shield Mind']
    harness.buffs = ['Assaulting']
    harness.lines = [prep_line]

    kswole.run
    expect(harness.commands).to eq([])

    harness.reset!
    harness.avail_shields = ['Shield Mind']
    harness.muckled = true
    harness.lines = [prep_line]

    kswole.run
    expect(harness.commands).to eq([])
  end

  it 'skips Mental Acuity 1218 when silenced or cutthroat' do
    %i[silenced cutthroat].each do |flag|
      harness.reset!
      harness.known_feats = ['Mental Acuity']
      harness.known_spells = [1218]
      harness.affordable_spells = [1218]
      harness.debuffs = ['Calm']
      harness.public_send(:"#{flag}=", true)
      harness.lines = ['Some ambient line.']

      kswole.run
      expect(harness.commands).to eq([])
    end
  end

  it 'allows feat dispel while webbed/muckled, but skips it while sleeping' do
    harness.avail_feats = ['Dispel Magic']
    harness.debuffs = ['Web']
    harness.muckled = true
    harness.lines = ['Some ambient line.']
    harness.replies = [dispel_ok]

    kswole.run
    expect(harness.commands).to eq([[:dothistimeout, 'feat dispel']])

    harness.reset!
    harness.avail_feats = ['Dispel Magic']
    harness.debuffs = ['Web']
    harness.sleeping = true
    harness.lines = ['Some ambient line.']

    kswole.run
    expect(harness.commands).to eq([])
  end

  it 'unpauses paused scripts via ensure if shield mind or Mental Acuity 1218 raises' do
    harness.avail_shields = ['Shield Mind']
    harness.running_scripts = ['bigshot']
    harness.raise_on_dothistimeout = true
    harness.lines = [prep_line]

    expect { kswole.run }.to raise_error('timeout error')
    expect(harness.paused_scripts).to eq([[:pause, 'bigshot'], [:unpause, 'bigshot']])

    harness.reset!
    harness.known_feats = ['Mental Acuity']
    harness.known_spells = [1218]
    harness.affordable_spells = [1218]
    harness.debuffs = ['Calm']
    harness.running_scripts = ['bigshot']
    harness.raise_on_force_channel = true
    harness.lines = ['Some ambient line.']

    expect { kswole.run }.to raise_error('channel error')
    expect(harness.paused_scripts).to eq([[:pause, 'bigshot'], [:unpause, 'bigshot']])
  end
end
