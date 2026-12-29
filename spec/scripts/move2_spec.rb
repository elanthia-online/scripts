# frozen_string_literal: true

require_relative '../spec_helper'

module Move2Spec
  SOURCE_PATH = find_lic_source('move2.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)

  module Harness
    class << self
      attr_accessor :current_room, :rooms, :uid_map, :dijkstra_args, :moved, :vars
    end

    def self.reset!
      self.current_room = nil
      self.rooms = {}
      self.uid_map = {}
      self.dijkstra_args = nil
      self.moved = []
      self.vars = []
    end

    module Script
      def self.current
        Struct.new(:name, :vars).new('move2', Harness.vars)
      end
    end

    module Room
      def self.current = Harness.current_room
      def self.[](id) = Harness.rooms[id.to_i]
    end

    module Map
      def self.ids_from_uid(uid) = Harness.uid_map[uid] || []

      def self.dijkstra(src, dst)
        Harness.dijkstra_args = [src, dst]
        [{ 101 => 100 }, { 101 => 1 }]
      end
    end

    def self.echo(_msg) = nil
    def self.waitrt? = nil

    def self.move(dir)
      Harness.moved << dir
      Harness.current_room = Harness.rooms[101]
    end
  end
end

RSpec.describe 'move2.lic' do
  before { Move2Spec::Harness.reset! }

  def run_move2(arg)
    room1 = Struct.new(:id, :wayto).new(100, { '101' => 'north' })
    room2 = Struct.new(:id, :wayto).new(101, {})

    Move2Spec::Harness.current_room = room1
    Move2Spec::Harness.rooms = { 100 => room1, 101 => room2 }
    Move2Spec::Harness.uid_map = { 4577119 => [101] }
    Move2Spec::Harness.vars = [arg, arg]

    old_path = $step2_path
    $step2_path = nil
    begin
      Move2Spec::Harness.module_eval(Move2Spec::SOURCE, Move2Spec::SOURCE_PATH, 1)
    ensure
      $step2_path = old_path
    end
  end

  it 'resolves a u##### real ID, passes destination_room.id to Map.dijkstra, and moves one step' do
    run_move2('u4577119')

    expect(Move2Spec::Harness.dijkstra_args).to eq([100, 101])
    expect(Move2Spec::Harness.moved).to eq(['north'])
  end

  it 'preserves numeric Lich room ID behavior' do
    run_move2('101')

    expect(Move2Spec::Harness.dijkstra_args).to eq([100, 101])
    expect(Move2Spec::Harness.moved).to eq(['north'])
  end
end
