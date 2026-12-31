# frozen_string_literal: true

require_relative '../spec_helper'

module EherbsNeedsHealingSpec
  SOURCE_PATH = find_lic_source('eherbs.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)
  UTILITY_SRC = %w[needs_healing? next_herb_type].map do |name|
    extract_lic_method(SOURCE, name, source_path: SOURCE_PATH)
  end.join("\n")

  EHERBS_SRC = %w[
    blood_tier herb_in_category? location_stocked? type_stocked_at?
    current_herbalist_location buyable_herb_type? fill_herb_types known_herbs
  ].map do |name|
    extract_lic_method(SOURCE, name, source_path: SOURCE_PATH)
  end.join("\n")

  FakeRoom = Struct.new(:id, :location, :nearest_herbalist, :nearest_town) do
    def find_nearest_by_tag(tag)
      case tag
      when 'herbalist' then nearest_herbalist
      when 'town' then nearest_town
      end
    end
  end

  module Harness
    class << self
      attr_accessor :wounds, :scars, :health, :max_health, :poison, :disease, :data, :current_room, :rooms
    end

    module Room
      def self.current = Harness.current_room
      def self.[](id) = Harness.rooms[id]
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

    EHerbs.module_eval(EHERBS_SRC, SOURCE_PATH)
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

  it 'returns false when poisoned or diseased at full health in blood_only mode' do
    EherbsNeedsHealingSpec::Harness.data[:blood_only] = true
    EherbsNeedsHealingSpec::Harness.poison = true
    expect(utility.needs_healing?).to be(false)

    EherbsNeedsHealingSpec::Harness.poison = false
    EherbsNeedsHealingSpec::Harness.disease = true
    expect(utility.needs_healing?).to be(false)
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

RSpec.describe 'eherbs.lic locally stocked disease cure buying' do
  let(:eherbs) { EherbsNeedsHealingSpec::Harness::EHerbs }

  before(:each) do
    pinefar_infirmary = EherbsNeedsHealingSpec::FakeRoom.new(2782, 'the Pinefar Trading Post', 2782, 2777)
    pinefar_forest = EherbsNeedsHealingSpec::FakeRoom.new(2800, 'the Pinefar Forest', 2782, 2777)
    icemule = EherbsNeedsHealingSpec::FakeRoom.new(2300, 'Icemule Trace', 2406, 2300)

    EherbsNeedsHealingSpec::Harness.rooms = {
      2782 => pinefar_infirmary,
      2777 => pinefar_infirmary,
      2800 => pinefar_forest,
      2300 => icemule,
      2406 => icemule
    }
    EherbsNeedsHealingSpec::Harness.current_room = icemule
  end

  it 'recognizes disease cures as stocked only at locations that sell them (Pinefar)' do
    expect(eherbs.type_stocked_at?('the Pinefar Trading Post', 'disease')).to be(true)
    expect(eherbs.type_stocked_at?('Icemule Trace', 'disease')).to be(false)
    expect(eherbs.type_stocked_at?('the Pinefar Trading Post', 'poison')).to be(false)
  end

  it 'includes disease in fill_herb_types only when stocked locally' do
    expect(eherbs.fill_herb_types('the Pinefar Trading Post')).to include('disease')
    expect(eherbs.fill_herb_types('Icemule Trace')).not_to include('disease')
  end

  it 'allows buy_missing for disease in Pinefar and adjacent rooms, but blocks it elsewhere and for poison' do
    expect(eherbs.buyable_herb_type?('disease', 'the Pinefar Trading Post')).to be(true)
    expect(eherbs.buyable_herb_type?('disease', 'Icemule Trace')).to be(false)
    expect(eherbs.buyable_herb_type?('poison', 'the Pinefar Trading Post')).to be(false)
    expect(eherbs.buyable_herb_type?('minor head wound', 'Icemule Trace')).to be(true)

    EherbsNeedsHealingSpec::Harness.current_room = EherbsNeedsHealingSpec::Harness.rooms[2800]
    expect(eherbs.current_herbalist_location).to eq('the Pinefar Trading Post')
    expect(eherbs.buyable_herb_type?('disease')).to be(true)

    landing = EherbsNeedsHealingSpec::FakeRoom.new(325, "the town of Wehnimer's Landing", 325, 228)
    distant_pinefar = EherbsNeedsHealingSpec::FakeRoom.new(9999, 'the Pinefar Trading Post', 325, 228)
    EherbsNeedsHealingSpec::Harness.rooms[325] = landing
    EherbsNeedsHealingSpec::Harness.rooms[9999] = distant_pinefar
    EherbsNeedsHealingSpec::Harness.current_room = distant_pinefar

    expect(eherbs.current_herbalist_location).to eq("the town of Wehnimer's Landing")
    expect(eherbs.fill_herb_types).not_to include('disease')
    expect(eherbs.buyable_herb_type?('disease')).to be(false)
  end
end
