# frozen_string_literal: true

require_relative '../spec_helper'
require 'rexml/document'

# Specs for cast-procs in effect-list.xml. Lich's Spell#cast evals a spell's
# cast-proc with the cast's target as a local and never passes it the cast
# options, so a cast-proc that picks an element has to read it from the target.
module EffectListSpec
  DOC = REXML::Document.new(File.read(find_lic_source('effect-list.xml', from: __dir__)))

  def self.cast_proc(num)
    REXML::XPath.first(DOC, "//spell[@number='#{num}']/cast-proc")&.text or
      raise "no cast-proc for #{num} in effect-list.xml"
  end

  module UserVars
    class << self
      attr_accessor :resist_element
    end
  end

  # Runs a cast-proc the way Spell#cast does and records the commands it sends.
  class Caster
    attr_reader :sent

    def initialize(num)
      @source = EffectListSpec.cast_proc(num)
      @sent = []
    end

    def cast(target = nil) # rubocop:disable Lint/UnusedMethodArgument -- read by the eval'd cast-proc
      eval(@source) # mirrors Lich's Spell#cast
    end

    private

    def checkprep
      'None'
    end

    def dothistimeout(cmd, *)
      @sent << cmd
    end
  end
end

RSpec.describe 'effect-list.xml Resist Nature (620) cast-proc' do
  let(:caster) { EffectListSpec::Caster.new(620) }

  before { EffectListSpec::UserVars.resist_element = 'heat' }

  it 'takes the element from the target' do
    caster.cast('cold')
    expect(caster.sent).to eq(['incant 620 cold'])
  end

  it 'strips whitespace around the element' do
    caster.cast(' lightning ')
    expect(caster.sent).to eq(['incant 620 lightning'])
  end

  it 'uses UserVars.resist_element with no target' do
    caster.cast
    expect(caster.sent).to eq(['incant 620 heat'])
  end

  it 'treats a multicast count as no element' do
    caster.cast('2')
    expect(caster.sent).to eq(['incant 620 heat'])
  end

  # Pins ^\d+$ over Mage Armor's ^\d$: a two-digit count isn't an element.
  it 'treats a multi-digit count as no element' do
    caster.cast('12')
    expect(caster.sent).to eq(['incant 620 heat'])
  end

  ['', '  ', ' 2 ', 'self', 'SELF'].each do |target|
    it "falls back to UserVars.resist_element for #{target.inspect}" do
      caster.cast(target)
      expect(caster.sent).to eq(['incant 620 heat'])
    end
  end

  it 'sends what it sent before for an Integer target' do
    caster.cast(2)
    expect(caster.sent).to eq(['incant 620 heat'])
  end

  it 'sends what it sent before for a GameObj target' do
    game_obj = Object.new
    def game_obj.to_s = 'Horibu'
    caster.cast(game_obj)
    expect(caster.sent).to eq(['incant 620 heat'])
  end
end

# Sorcerer update of 2026-12-30. Lines are from GS4 XML logs, tags removed.
RSpec.describe 'effect-list.xml sorcerer summoning spells' do
  def spell(num) = REXML::XPath.match(EffectListSpec::DOC, "//spell[@number='#{num}']")

  def message?(num, type, line)
    spell(num).first.get_elements("message[@type='#{type}']").any? { |m| line.match?(/^#{m.text}$/) }
  end

  {
    707 => ['Minor Summoning', 'attack', '7'],
    725 => ['Major Summoning', 'utility', '25'],
    730 => ['Glimpse of Misfortune', 'attack', '30'],
    750 => ['Summon Horde', 'attack', '50'],
  }.each do |num, (name, type, mana)|
    it "lists #{num} once, as #{name}" do
      expect(spell(num).map { |s| [s['name'], s['type'], s.get_elements('cost').first.text] }).to eq([[name, type, mana]])
    end
  end

  # ewaggle and bardwag cast an 'all' spell on each group member.
  it 'keeps Major Summoning (725) off group members, like the other pet spells' do
    expect([218, 725, 920].map { |num| spell(num).first['availability'] }).to all(eq('self-cast'))
  end

  it 'no longer lists the spells they replaced' do
    names = REXML::XPath.match(EffectListSpec::DOC, '//spell/@name').map(&:value)
    expect(names).not_to include('Eye Spy', 'Animate Dead')
  end

  it 'recognizes a summoned creature arriving and being dismissed (725)' do
    expect(message?(725, 'start', 'You begin shaping your shadow essence into a familiar sigil.  With a quick flick of the wrist, you send your sigil hurtling through the planes as a missive beckoning a bent-spined earth-stained skeleton to your will.')).to be true
    expect(message?(725, 'end', 'The dark threads binding a bent-spined earth-stained skeleton snap, and its bones crumble to a fine dust that disperses into the air.')).to be true
  end

  it 'recognizes a horde of either kind, on any ground (750)' do
    expect(message?(750, 'start', 'A rift tears through the veil and a torrent of imps claws its way through, frantic to reach you!')).to be true
    %w[ice dirt].each do |ground|
      expect(message?(750, 'start', "Bones claw up through the #{ground} at your call as a throng of skeletons rises to answer you!")).to be true
    end
  end

  it 'recognizes a horde of either kind leaving (750), and not as a dismissed 725 creature' do
    skeletons = 'The dark threads binding the earth-stained skeletons snap, and their bones crumble to a fine dust that disperses into the air.'
    expect(message?(750, 'end', skeletons)).to be true
    expect(message?(725, 'end', skeletons)).to be false
    expect(message?(750, 'end', 'Burning seams open beneath the grey-skinned imps and drag them out of sight, the sound of their shrieking dulling as the seams close.')).to be true
  end
end
