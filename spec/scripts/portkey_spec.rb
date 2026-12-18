# frozen_string_literal: true

require 'rspec'

RSpec.describe 'portkey.lic' do
  # Stand-in for a map room: +paths+ maps a destination id to the path there.
  def fake_room(*fields)
    @fake_room ||= Struct.new(:id, :location, :tags, :paths, :nearest) do
      def path_to(room) = paths[room.id]
      def find_nearest_by_tag(_tag) = nearest
    end
    @fake_room.new(*fields)
  end

  let(:landing) { fake_room(228, "Wehnimer's Landing", ['town'], {}, 8634) }
  let(:vaalor) { fake_room(3519, "Ta'Vaalor", ['town'], {}, 5883) }
  let(:rooms) { { 8634 => fake_room(8634), 5883 => fake_room(5883) } }

  before do
    source = File.read(File.expand_path('../../scripts/portkey.lic', __dir__))
    # The World module only: the rest needs a running Lich and a game.
    body = source[/^module Portkey\n  module World\n.*?^  end\nend\n/m] or raise 'Portkey::World not found'
    map = double('Map', list: [landing, vaalor])
    room = double('Room')
    allow(room).to receive(:[]) { |id| rooms.fetch(id) }
    allow(room).to receive(:current) { @here }
    stub_const('Map', map)
    stub_const('Room', room)
    stub_const('Portkey', Object.new.instance_eval("#{body}\nPortkey", 'portkey.lic', 1))
  end

  def standing_in(paths)
    @here = fake_room(1, 'somewhere', [], paths)
  end

  it 'is in region when a chronomage is reachable without a boundary crossing' do
    standing_in(8634 => [1, 2, 3], 5883 => [1, 1014, 4])
    expect(Portkey::World.in_region).to be(true)
  end

  it 'is out of region when every path crosses a boundary or does not exist' do
    standing_in(8634 => [1, 10119, 3], 5883 => nil)
    expect(Portkey::World.in_region).to be_falsey
  end

  it 'checks from the room of this run, not the room of the run before' do
    standing_in(8634 => [1, 2, 3], 5883 => nil)
    expect(Portkey::World.in_region).to be(true)
    standing_in(8634 => [9, 6274, 3], 5883 => [9, 991, 4])
    expect(Portkey::World.in_region).to be_falsey
  end
end
