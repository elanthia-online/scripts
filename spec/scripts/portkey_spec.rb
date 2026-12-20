# frozen_string_literal: true

# Spec for portkey.lic: the region check, and what main does with an expired
# day pass.
#
# The .lic file is not loaded (it needs a running Lich and a game). The real
# World module and the real find_pass / buy_pass / main bodies are extracted
# from it. The region check runs against lich-5's own map code (path_to,
# find_nearest_by_tag) from the local or CI-pinned checkout, see
# load_lich5_map in spec_helper.rb; those examples are skipped without one.
#
# Region graph (every step takes 1 second, both ways):
#
#   3 (chronomage) - 1 (Landing, town) - 1014 (boundary) - 2 (Vaalor, town) - 4 (chronomage)
#   5 - 1                 a room in the western region
#   7 - 6274 (boundary) - 1,  7 - 991 (boundary) - 2     outside both regions
#   9 (chronomage) - 8 (Ta'Illistim, town) - 10119 (ferry, boundary) - 2
#   10 - 8                a room near Ta'Illistim
#   12 (chronomage) - 11 (Icemule, town) - 1

require_relative '../spec_helper'

module PortkeySpec
  SOURCE_PATH = find_lic_source('portkey.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  WORLD_SRC = extract_from_source(SOURCE, /^module Portkey\n  module World\n.*?^  end\nend\n/m,
                                  label: 'Portkey::World', source_path: SOURCE_PATH)
  PASS_SRC = [extract_lic_module(SOURCE, 'Outcomes', source_path: SOURCE_PATH),
              extract_lic_module(SOURCE, 'Pass', kind: 'class', source_path: SOURCE_PATH)].join("\n")
  MAIN_SRC = %w[find_pass buy_pass main].map { |name| extract_lic_method(SOURCE, name, source_path: SOURCE_PATH) }.join("\n")

  module Sandbox; end
  MAP = load_lich5_map(Sandbox)

  if MAP
    add_room = lambda do |id, location, links, tags|
      MAP.new(id, ["[Room #{id}]"], ["Room #{id}."], ['Obvious paths: none.'], [], location, nil, nil,
              links.to_h { |to| [to.to_s, 'go'] }, links.to_h { |to| [to.to_s, 1.0] }, nil, nil, tags)
    end
    add_room.call(1, "the town of Wehnimer's Landing", [3, 5, 11, 1014, 6274], ['town'])
    add_room.call(2, "the city of Ta'Vaalor", [4, 1014, 991, 10_119], ['town'])
    add_room.call(3, "Wehnimer's Landing", [1], ['chronomage'])
    add_room.call(4, 'Victory Road', [2], ['chronomage'])
    add_room.call(5, 'the Upper Trollfang', [1], [])
    add_room.call(7, 'somewhere else', [6274, 991], [])
    add_room.call(8, "Ta'Illistim", [9, 10, 10_119], ['town'])
    add_room.call(9, 'the Lost Home', [8], ['chronomage'])
    add_room.call(10, "the Lower Dragonspine", [8], [])
    add_room.call(11, 'Icemule Trace', [12, 1], ['town'])
    add_room.call(12, 'Icemule Trace', [11], ['chronomage'])
    add_room.call(10_119, 'the ferry', [2, 8], [])
    add_room.call(1014, 'the cart', [1, 2], [])
    add_room.call(6274, 'the boot', [1, 7], [])
    add_room.call(991, 'the other cart', [2, 7], [])
    # Older Lich keeps rooms in an Array indexed by id and calls nil.tags on
    # the unused ids; fill them with unconnected rooms (see go2_spec.rb).
    (0..10_119).each { |id| add_room.call(id, nil, [], []) unless MAP[id] }
  end

  RSpec.describe 'portkey.lic' do
    describe 'World.in_region' do
      before do
        skip 'no lich-5 checkout with the map code' unless MAP
        room = double('Room')
        allow(room).to receive(:[]) { |id| MAP[id] }
        allow(room).to receive(:current) { MAP[@here] }
        stub_const('Map', MAP)
        stub_const('Room', room)
        stub_const('Portkey', Object.new.instance_eval("#{WORLD_SRC}\nPortkey", SOURCE_PATH))
      end

      def in_region_from(id)
        @here = id
        Portkey::World.in_region
      end

      it 'is in region in a town and in a room that reaches one without a boundary' do
        expect([1, 2, 5].map { |id| in_region_from(id) }).to all(be(true))
      end

      it "is in region in a chronomage's own room, where the path to it is nil" do
        expect(MAP[3].path_to(MAP[3])).to be_nil
        expect([3, 4].map { |id| in_region_from(id) }).to all(be(true))
      end

      it "is in region in and near Ta'Illistim, whose route to Ta'Vaalor crosses the ferry" do
        expect(MAP[8].path_to(MAP[4])).to include(10_119)
        expect([8, 9, 10].map { |id| in_region_from(id) }).to all(be(true))
      end

      it 'is in region in Icemule, at its own chronomage and in town' do
        expect([11, 12].map { |id| in_region_from(id) }).to all(be(true))
      end

      it 'is out of region when every route to a chronomage crosses a boundary' do
        expect(in_region_from(7)).to be_falsey
      end

      it 'goes by the room of this run, not the room of the run before' do
        expect(in_region_from(1)).to be(true)
        expect(in_region_from(7)).to be_falsey
      end
    end

    describe 'World.in_region with no map loaded' do
      # Inside Lich a method call on nil returns nil (lib/common/class_exts/nilclass.rb).
      around do |example|
        NilClass.send(:define_method, :method_missing) { |*| nil }
        example.run
      ensure
        NilClass.send(:remove_method, :method_missing)
      end

      it 'is out of region, so the script stops before it looks for a pass' do
        stub_const('Map', double('Map', list: []))
        stub_const('Room', double('Room', current: nil, :[] => nil))
        world = Object.new.instance_eval("#{WORLD_SRC}\nPortkey", SOURCE_PATH)::World
        expect(world.in_region).to be_falsey
      end
    end

    describe 'Pass#use' do
      let(:log) { [] }

      def pass_for(reply)
        log = self.log
        stub_const('GameObj', double('GameObj', left_hand: double(id: '1'), right_hand: double(id: '2')))
        scope = Module.new { module_eval(PASS_SRC, SOURCE_PATH) }
        scope::Pass.class_eval do
          define_method(:dothistimeout) do |command, _seconds, _pattern|
            log << command
            command.start_with?('raise') ? reply : 'As you let go'
          end
          %i[empty_hands empty_right_hand fill_hands].each { |name| define_method(name) { log << name.to_s } }
          define_method(:fput) { |command| log << command }
        end
        scope::Pass.new(Struct.new(:id).new('100'))
      end

      it 'drops an expired pass, asks for a new one, and puts your things back' do
        expect(pass_for('The pass is expired.').use).to eq(:buy)
        expect(log).to eq(['empty_hands', 'get #100', 'raise #100', 'drop #100', 'empty_right_hand', 'fill_hands'])
      end

      it 'asks for nothing after a good pass' do
        expect(pass_for('the whirlwind of color subsides').use).not_to eq(:buy)
        expect(log.last(2)).to eq(%w[empty_right_hand fill_hands])
      end
    end

    describe 'main with an expired day pass' do
      let(:item) { Struct.new(:id, :name) }
      let(:log) { [] }
      let(:old_pass) { item.new('100', 'Chronomage day pass') }
      let(:new_pass) { item.new('200', 'Chronomage day pass') }
      let(:sack) { double('sack', id: '9', contents: [item.new('50', 'a rock'), old_pass]) }

      # A Portkey holding the real find_pass, buy_pass and main, with the game
      # around them replaced. +outcomes+ is what using each pass returns, in
      # order; +restock+ is what buying a pass puts in the sack.
      def portkey(outcomes:, restock:)
        log = self.log
        sack = self.sack
        asked = 0
        free_hand = false
        stub_const('GameObj', double('GameObj', containers: { '9' => true }, npcs: [double('clerk', id: '7', name: 'a clerk')]))
        stub_const('Script', double('Script', running?: false, current: double('script', vars: [])))
        stub_const('Lich', Module.new)
        stub_const('Lich::Util', double('Util', silver_count: 9_999))
        Module.new do
          const_set(:PASS_NAME, 'Chronomage day pass')
          const_set(:World, Module.new { def self.in_region = true })
          const_set(:ContainerCache, Module.new { const_set(:Query, Module.new { const_set(:MatchAttrs, ->(thing, attrs) { attrs.all? { |k, v| thing.send(k).eql?(v) } }) }) })
          self::ContainerCache.define_singleton_method(:fetch) { [sack] }
          # Only the script before this fix calls it; kept so this spec can be run against that version.
          self::ContainerCache.define_singleton_method(:find_container_of) { |**attrs| sack if sack.contents.any? { |i| attrs.all? { |k, v| i.send(k).eql?(v) } } }
          const_set(:Pass, Class.new do
            define_method(:initialize) { |pass| @pass = pass }
            define_method(:use) do
              log << "use #{@pass.id}"
              outcomes.shift
            end
          end)
          place = Object.new.tap { |o| o.define_singleton_method(:go2) { log << 'walk' } }
          define_singleton_method(:find_nearest_annex) { place }
          define_singleton_method(:find_nearest_chronomage) { place }
          define_singleton_method(:opposite) { 'icemule' }
          define_singleton_method(:wait_while) { nil }
          define_singleton_method(:hidden?) { false }
          define_singleton_method(:empty_hands) do
            log << 'empty_hands'
            free_hand = true
          end
          define_singleton_method(:empty_right_hand) { log << 'empty_right_hand' }
          define_singleton_method(:fill_hands) do
            log << 'fill_hands'
            free_hand = false
          end
          define_singleton_method(:respond) { |line| log << "say: #{line}" }
          define_singleton_method(:exit) { throw :script_exit }
          define_singleton_method(:fput) do |command, *|
            log << command
            next unless command.start_with?('ask #7')

            # buy_pass asks the clerk twice; the pass arrives on the first ask,
            # and only into a free hand ("You need a free hand in order for me
            # to give it to you.").
            asked += 1
            sack.contents.push(*restock.shift) if asked.odd? && free_hand
          end
          # The top-level run Lich defines: it walks through random exits.
          define_singleton_method(:run) { log << 'random walk' }
          module_eval(MAIN_SRC, SOURCE_PATH)
        end
      end

      def run_main(**setup)
        catch(:script_exit) { portkey(**setup).main }
        log
      end

      it 'buys one new pass and uses it, though the sack still lists the old one' do
        run_main(outcomes: [:buy, nil], restock: [[new_pass]])
        expect(log.grep(/^use /)).to eq(['use 100', 'use 200'])
        expect(log.grep(/^ask #7/).size).to eq(2)
        expect(log).not_to include('random walk')
      end

      it 'frees your hands before asking for a pass and fills them again after' do
        run_main(outcomes: [:buy, nil], restock: [[new_pass]])
        bought = log[log.index('use 100')..log.index('use 200')]
        expect(bought.grep(/^(ask #7|empty|fill)/).map { |line| line[/^\w+/] }).to eq(%w[empty_hands ask ask empty_right_hand fill_hands])
      end

      it 'stops with a message when the new pass is refused too' do
        run_main(outcomes: [:buy, :buy], restock: [[new_pass]])
        expect(log.grep(/^use /)).to eq(['use 100', 'use 200'])
        expect(log.last).to match(/^say: Another day pass was refused as well/)
        expect(log).not_to include('random walk')
      end

      # The retry skips only the pass just dropped, so a second expired pass in
      # the sack is used next. Nothing is bought, and the message must not say
      # that a new pass failed.
      it 'stops without buying when a second old pass is refused too' do
        sack.contents << item.new('300', 'Chronomage day pass')
        run_main(outcomes: [:buy, :buy], restock: [])
        expect(log.grep(/^use /)).to eq(['use 100', 'use 300'])
        expect(log.grep(/^ask #7/)).to be_empty
        expect(log.last).to eq('say: Another day pass was refused as well. Stopping here so no more passes are bought; run ;portkey again to buy a new one.')
      end

      it 'stops with a message when no new pass could be bought' do
        run_main(outcomes: [:buy], restock: [[]])
        expect(log.grep(/^use /)).to eq(['use 100'])
        expect(log.last).to eq('say: Could not find or buy a Chronomage day pass.')
      end

      it 'uses a good pass once and buys nothing' do
        run_main(outcomes: [nil], restock: [])
        expect(log.grep(/^use /)).to eq(['use 100'])
        expect(log.grep(/^ask /)).to be_empty
      end
    end
  end
end
