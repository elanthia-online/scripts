# frozen_string_literal: true

require_relative '../spec_helper'

module ForeachSpec
  SOURCE_PATH = find_lic_source('foreach.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)
  RESOLVE_SRC = extract_lic_method(SOURCE, 'resolve_move_target', source_path: SOURCE_PATH)
  CONSTS_SRC = extract_from_source(SOURCE, /MOVE_FAIL_PATTERN \|\|= .*?MOVE_PUT_RESULT \|\|= [^\n]+/m, label: 'MOVE constants', source_path: SOURCE_PATH)

  FakeItem = Struct.new(:id, :noun, :name)

  module Harness
    class << self
      attr_accessor :inv, :loot
    end

    def self.reset!
      self.inv = []
      self.loot = []
    end

    module GameObj
      def self.inv = Harness.inv
      def self.loot = Harness.loot
    end

    module_eval <<~RUBY, __FILE__, __LINE__ + 1
      module ForeachScript
        #{CONSTS_SRC}
        #{RESOLVE_SRC}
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
    end

    it 'does not guess when multiple containers match' do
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

    it 'resolves an unambiguous room container when not prefixed with my' do
      harness.loot = [item.new('777', 'barrel', 'large oak barrel')]
      cache = {}

      expect(mod.resolve_move_target('barrel', cache)).to eq('#777')
      expect(mod.resolve_move_target('my barrel', {})).to eq('my barrel')
    end
  end

  describe 'move result patterns' do
    it 'matches full/closed container refusals and empty-hand XML without hanging' do
      expect("Your strongbox won't fit in the azure cape.").to match(mod::MOVE_DRAG_RESULT)
      expect("Your strongbox won't fit in the azure cape.").to match(mod::MOVE_PUT_RESULT)
      expect('The azure cape is closed.').to match(mod::MOVE_DRAG_RESULT)
      expect('<right>Empty</right>').to match(mod::MOVE_DRAG_RESULT)
      expect('<right exist="581872723" noun="strongbox">enruned haon strongbox</right>').not_to match(mod::MOVE_DRAG_RESULT)
    end
  end

  describe 'edge-case bug fixes in source' do
    it 'checks checkcastrt > 0 for waitcastrt? and uses @stormfront in pause' do
      expect(ForeachSpec::SOURCE).to include('statusbar.status_until("Waiting for Cast RT", checkcastrt > 0)')
      expect(ForeachSpec::SOURCE).not_to include('if $stormfront')
    end

    it 'escapes recipient name and handles declined/expired offers in giveitem' do
      expect(ForeachSpec::SOURCE).to include('Regexp.escape(recipient)')
      expect(ForeachSpec::SOURCE).to include('has declined the offer')
      expect(ForeachSpec::SOURCE).to include('has expired')
    end
  end
end
