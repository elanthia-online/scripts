# frozen_string_literal: true

require_relative '../spec_helper'

module EherbsNeedsHealingSpec
  SOURCE_PATH = find_lic_source('eherbs.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)
  UTILITY_SRC = %w[needs_healing? next_herb_type].map do |name|
    extract_lic_method(SOURCE, name, source_path: SOURCE_PATH)
  end.join("\n")

  module Harness
    class << self
      attr_accessor :wounds, :scars, :health, :max_health, :poison, :disease, :data
    end

    module Wounds
      %i[head neck torso limbs nerves leftArm rightArm leftHand rightHand leftEye rightEye nsys].each do |area|
        define_singleton_method(area) { Harness.wounds.fetch(area, 0) }
      end
    end

    module Scars
      %i[head neck torso limbs nerves leftArm rightArm leftHand rightHand leftEye rightEye leye reye nsys].each do |area|
        define_singleton_method(area) { Harness.scars.fetch(area, 0) }
      end
    end

    module Char
      def self.health = Harness.health
      def self.max_health = Harness.max_health
      def self.percent_health = ((Harness.health.to_f / Harness.max_health) * 100).to_i
    end

    module EHerbs
      def self.data = Harness.data

      module Utility
        def self.checkpoison = Harness.poison
        def self.checkdisease = Harness.disease
      end
    end

    EHerbs::Utility.module_eval(UTILITY_SRC, SOURCE_PATH)
  end
end

RSpec.describe 'eherbs.lic Utility.needs_healing?' do
  let(:utility) { EherbsNeedsHealingSpec::Harness::EHerbs::Utility }

  before(:each) do
    EherbsNeedsHealingSpec::Harness.wounds = {}
    EherbsNeedsHealingSpec::Harness.scars = {}
    EherbsNeedsHealingSpec::Harness.health = 300
    EherbsNeedsHealingSpec::Harness.max_health = 300
    EherbsNeedsHealingSpec::Harness.poison = false
    EherbsNeedsHealingSpec::Harness.disease = false
    EherbsNeedsHealingSpec::Harness.data = {
      skippable: [],
      spellcast_only: false,
      ranged_only: false,
      skip_scars: false,
      areas: { 'head' => 'head', 'neck' => 'head', 'torso' => 'organ', 'limbs' => 'limb', 'nerves' => 'nerve' }
    }
  end

  it 'returns false when healthy with no wounds, scars, poison, or disease' do
    expect(utility.needs_healing?).to be(false)
    expect(utility.next_herb_type).to be_nil
  end

  it 'returns true when poisoned at full health with no wounds or scars' do
    EherbsNeedsHealingSpec::Harness.poison = true
    expect(utility.needs_healing?).to be(true)
    expect(utility.next_herb_type).to eq('poison')
  end

  it 'returns true when diseased at full health with no wounds or scars' do
    EherbsNeedsHealingSpec::Harness.disease = true
    expect(utility.needs_healing?).to be(true)
    expect(utility.next_herb_type).to eq('disease')
  end

  it 'still returns true for wounds, scars, or missing health > 7' do
    EherbsNeedsHealingSpec::Harness.health = 292
    expect(utility.needs_healing?).to be(true)
    expect(utility.next_herb_type).to eq('blood')

    EherbsNeedsHealingSpec::Harness.health = 300
    EherbsNeedsHealingSpec::Harness.wounds = { head: 1 }
    expect(utility.needs_healing?).to be(true)
    expect(utility.next_herb_type).to eq('minor head wound')
  end
end
