# frozen_string_literal: true

require_relative '../../spec_helper'

# RSpec for ELoot::Loot.pool_full_recovery? (the sell-in-place recovery decision).
#
# eloot.lic cannot be required standalone -- it depends on the Lich runtime (GameObj,
# Script, Spell, Map, ...) and executes a main block on load. Rather than copy the
# predicate here (which would silently drift from the shipped code), the spec extracts
# the real method body from eloot.lic and evaluates it into a bare module. The predicate
# is pure -- all state is passed as arguments -- so it needs no Lich runtime to exercise.
# If the source or method cannot be found, the spec fails loudly instead of passing on a
# stale copy. Path lookup and extraction use the shared helpers in spec/spec_helper.rb;
# nothing else from there is needed since this predicate takes no Lich globals at all.

RSpec.describe 'ELoot::Loot.pool_full_recovery?' do
  # Extract only the pure predicate from eloot.lic and eval it into an isolated module.
  # (The full script cannot be required standalone; it needs the Lich runtime and runs a
  # main block on load. The predicate takes only plain arguments, so it needs no runtime.)
  # Sourcing the real method keeps this spec from drifting from the shipped code; if the
  # source or method cannot be found, it fails loudly rather than passing on a stale copy.
  let(:predicate) do
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    body = extract_lic_method(File.read(path), 'pool_full_recovery?', source_path: path)

    Module.new { module_eval(body) }
  end

  # Fully-passing baseline; each example overrides only the field under test.
  let(:base) do
    { room_tags: ['locksmith pool', 'town'], sell_allowed: true, attempted: false }
  end

  def recover?(**overrides)
    predicate.pool_full_recovery?(**base.merge(overrides))
  end

  context 'at a locksmith pool, selling allowed, first attempt' do
    it 'runs the recovery' do
      expect(recover?).to be true
    end
  end

  context 'room matching' do
    it 'matches a plain "locksmith" tag, not only "locksmith pool"' do
      expect(recover?(room_tags: ['locksmith'])).to be true
    end

    it 'is case-insensitive' do
      expect(recover?(room_tags: ['LOCKSMITH POOL'])).to be true
    end

    it 'does not recover away from a locksmith room' do
      expect(recover?(room_tags: ['town', 'bank'])).to be false
    end

    it 'does not recover with no room tags' do
      expect(recover?(room_tags: [])).to be false
    end
  end

  context 'guards' do
    it 'does not recover during a standalone pool command (sell not allowed)' do
      expect(recover?(sell_allowed: false)).to be false
    end

    it 'does not recover if recovery already ran for this box' do
      expect(recover?(attempted: true)).to be false
    end
  end

  context 'guard precedence (a failing guard wins even at a locksmith pool)' do
    it 'sell_allowed:false overrides an otherwise-eligible state' do
      expect(recover?(sell_allowed: false, attempted: false)).to be false
    end

    it 'attempted:true overrides an otherwise-eligible state' do
      expect(recover?(attempted: true, sell_allowed: true)).to be false
    end
  end
end

# RSpec for ELoot::Loot.sell_box_contents -- the batching step of the sell-in-place
# recovery. Routes every remaining box item through Sell.check_items (stubbed here to
# the same per-item eligibility contract the real method has: an array of shop tags, or
# empty when nothing there sells it) and visits each distinct shop once, not once per
# item -- the whole point of selling in a batch instead of one item at a time.
RSpec.describe 'ELoot::Loot.sell_box_contents' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:item_class) { Struct.new(:id, :name, :noun) }
  let(:calls) { [] }

  # item name => Sell.check_items(items: [item]) result, so each context only has to
  # say where an item sells rather than restub the whole method.
  let(:routing) { {} }

  let(:box_contents) { [] }
  let(:box) { Struct.new(:id, :name, :contents).new('box-1', 'a strongbox', box_contents) }

  # Shops the current town hasn't got (ELoot.nearest_shop returns nil for these).
  let(:unavailable_shops) { [] }

  # The box sits in the right hand; `hand` is whatever is in the left (at most one item).
  # drag fills it unless the id is undraggable; a sale empties it unless the item is in
  # unsold (appraise leaves it) or paid_in_note (a bond note replaces it).
  let(:hand) { [] }
  let(:undraggable) { [] }
  let(:unsold) { [] }
  let(:paid_in_note) { [] }
  let(:wont_fit_back) { [] }
  let(:notes_fit) { true }
  let(:note) { item_class.new('note-1', 'a Northwatch bond note', 'note') }

  let(:harness) do
    recorder = calls
    routes = routing
    missing = unavailable_shops
    left = hand
    stuck = undraggable
    kept = unsold
    noted = paid_in_note
    no_room = wont_fit_back
    fits = notes_fit
    bond = note
    the_box = box
    empty = item_class.new(nil, 'Empty')
    settle = lambda do |item|
      left.clear unless kept.include?(item.name)
      left.replace([bond]) if noted.include?(item.name)
    end

    mod = Module.new
    mod.define_singleton_method(:go2) { |place| recorder << [:go2, place] }
    mod.define_singleton_method(:in_hand?) { |item| item.id == the_box.id || left.any? { |h| h.id == item.id } }
    mod.define_singleton_method(:get_command) do |cmd, _regex, **_kw|
      recorder << [:put, cmd]
      left.clear unless no_room.any? { |id| cmd.include?("##{id} ") }
      []
    end
    data_obj = Object.new
    data_obj.define_singleton_method(:put_regex) { /put/ }
    mod.define_singleton_method(:data) { data_obj }
    mod.define_singleton_method(:counted_sell_excluded?) { |_| false }
    # Mirrors ELoot.nearest_shop: nil when the town hasn't got the shop.
    mod.define_singleton_method(:nearest_shop) { |shop| missing.include?(shop) ? nil : "#{shop}-room" }
    mod.const_set(:ELoot, mod)

    gameobj = Module.new
    gameobj.define_singleton_method(:right_hand) { the_box }
    gameobj.define_singleton_method(:left_hand) { left.first || empty }
    mod.const_set(:GameObj, gameobj)

    room = Module.new
    current = Module.new
    current.define_singleton_method(:find_nearest_by_tag) { |shop| "#{shop}-room" }
    current.define_singleton_method(:dijkstra) { [nil, Hash.new(0)] }
    room.define_singleton_method(:current) { current }
    room.define_singleton_method(:[]) do |room_id|
      Struct.new(:tags).new([room_id.to_s.sub(/-room\z/, '')])
    end
    mod.const_set(:Room, room)

    inventory = Module.new
    inventory.define_singleton_method(:drag) do |item|
      recorder << [:drag, item.name]
      left.replace([item]) unless stuck.include?(item.id)
    end
    inventory.define_singleton_method(:single_drag) do |item, on_full: :pause|
      recorder << [:single_drag, item.name, on_full]
      left.clear if fits
    end
    mod.const_set(:Inventory, inventory)

    mod.define_singleton_method(:protect_keep_counts) { |_| }
    mod.define_singleton_method(:check_items) { |items:| routes[items.first.name] || [] }
    mod.define_singleton_method(:appraise) do |item, place, _data, stow: true|
      recorder << [:appraise, item.name, place]
      recorder << [:appraise_stowed] if stow
      settle.call(item)
    end
    mod.define_singleton_method(:sell_item) do |item, place, _data|
      recorder << [:sell_item, item.name, place]
      settle.call(item)
    end
    mod.const_set(:Sell, mod)

    mod.module_eval(extract_lic_method(source, 'sell_box_contents', source_path: eloot_path))
    mod
  end

  let(:data) { Hash.new(0) }

  before { $sell_ignore = [] }

  context 'nothing in the box sells anywhere' do
    let(:box_contents) { [item_class.new('1', 'a marble-lined runic codex')] }
    let(:routing) { { 'a marble-lined runic codex' => [] } }

    it 'never travels' do
      harness.sell_box_contents(box, data)

      expect(calls).to be_empty
    end
  end

  context 'several items split across two shops' do
    let(:nugget) { item_class.new('1', 'a gold nugget') }
    let(:bracer) { item_class.new('2', 'a platinum bracer') }
    let(:ingot) { item_class.new('3', 'a gold ingot') }
    let(:box_contents) { [nugget, bracer, ingot] }
    let(:routing) do
      {
        'a gold nugget'     => ['gemshop'],
        'a platinum bracer' => ['gemshop', 'pawnshop'],
        'a gold ingot'      => ['gemshop']
      }
    end

    it 'visits the gemshop exactly once for every item routed there' do
      harness.sell_box_contents(box, data)

      expect(calls.count { |c| c.first == :go2 }).to eq(1)
      expect(calls).to include(
        [:drag, 'a gold nugget'], [:appraise, 'a gold nugget', 'Gemshop'],
        [:drag, 'a platinum bracer'], [:appraise, 'a platinum bracer', 'Gemshop'],
        [:drag, 'a gold ingot'], [:appraise, 'a gold ingot', 'Gemshop']
      )
    end
  end

  context 'an item sellable only at the pawnshop, alongside a gemshop-only item' do
    let(:spur) { item_class.new('1', 'a drake yierka-spur') }
    let(:orb) { item_class.new('2', 'a shimmering blue orb') }
    let(:box_contents) { [spur, orb] }
    let(:routing) do
      { 'a drake yierka-spur' => ['pawnshop'], 'a shimmering blue orb' => ['gemshop'] }
    end

    it 'makes one trip per distinct shop, not one per item' do
      harness.sell_box_contents(box, data)

      expect(calls.select { |c| c.first == :go2 }).to contain_exactly([:go2, 'pawnshop-room'], [:go2, 'gemshop-room'])
    end
  end

  # v2.11.9 regression: this recovery picks its shops with its own nearest-shop lookup
  # rather than going through Sell.go_sell, so it did not get go_sell's Hinterwilds
  # skip. At the Hinterwilds locksmith pool -- which is where this code runs -- a box
  # holding a pawnshop-only item would walk the character to Icemule Trace mid-hunt.
  context 'in a town without a pawnshop (Hinterwilds locksmith pool)' do
    let(:unavailable_shops) { ['pawnshop'] }
    let(:spur) { item_class.new('1', 'a drake yierka-spur') }
    let(:orb) { item_class.new('2', 'a shimmering blue orb') }
    let(:box_contents) { [spur, orb] }
    let(:routing) do
      { 'a drake yierka-spur' => ['pawnshop'], 'a shimmering blue orb' => ['gemshop'] }
    end

    it 'does not leave town for the pawnshop' do
      harness.sell_box_contents(box, data)

      expect(calls.select { |c| c.first == :go2 }).to contain_exactly([:go2, 'gemshop-room'])
    end

    it 'still sells what the town can buy' do
      harness.sell_box_contents(box, data)

      expect(calls).to include([:appraise, 'a shimmering blue orb', 'Gemshop'])
    end

    it 'leaves the unsellable item in the box' do
      harness.sell_box_contents(box, data)

      expect(calls.map { |c| c[1] }).not_to include('a drake yierka-spur')
    end
  end

  context 'when nothing in the box can be sold in this town' do
    let(:unavailable_shops) { ['pawnshop'] }
    let(:box_contents) { [item_class.new('1', 'a drake yierka-spur')] }
    let(:routing) { { 'a drake yierka-spur' => ['pawnshop'] } }

    it 'never travels at all' do
      harness.sell_box_contents(box, data)

      expect(calls).to be_empty
    end
  end

  context 'sellable somewhere other than the two appraisal shops' do
    let(:crate) { item_class.new('1', 'a battered antique faewood crate') }
    let(:box_contents) { [crate] }
    let(:routing) { { 'a battered antique faewood crate' => ['consignment'] } }

    it 'sells it directly rather than appraising it' do
      harness.sell_box_contents(box, data)

      expect(calls).to include([:go2, 'consignment-room'], [:sell_item, 'a battered antique faewood crate', 'consignment'])
    end
  end

  context 'an item already queued elsewhere ($sell_ignore)' do
    let(:ring) { item_class.new('1', 'a gold ring') }
    let(:box_contents) { [ring] }
    let(:routing) { { 'a gold ring' => ['gemshop'] } }

    before { $sell_ignore = ['1'] }

    it 'is skipped entirely' do
      harness.sell_box_contents(box, data)

      expect(calls).to be_empty
    end
  end

  # The pool recovery could not put a stuck item back in the box, so it is sold
  # straight out of hand rather than dragged (which would free the box's hand).
  context 'an item already in hand' do
    let(:orb) { item_class.new('1', 'a heavy quartz orb') }
    let(:hand) { [orb] }
    let(:routing) { { 'a heavy quartz orb' => ['gemshop'] } }

    it 'sells it without dragging' do
      harness.sell_box_contents(box, data, [orb])

      expect(calls).to eq([[:go2, 'gemshop-room'], [:appraise, 'a heavy quartz orb', 'Gemshop']])
    end
  end

  context 'an item that could not be picked up' do
    let(:gone) { item_class.new('1', 'a gold ingot') }
    let(:box_contents) { [gone] }
    let(:undraggable) { ['1'] }
    let(:routing) { { 'a gold ingot' => ['gemshop'] } }

    it 'is not appraised' do
      harness.sell_box_contents(box, data)

      expect(calls.map(&:first)).not_to include(:appraise)
    end
  end

  # v2.14.2: an item over the appraisal limit was stowed into the full containers.
  context 'an item that appraises above the limit' do
    let(:plate) { item_class.new('1', 'some vultite full plate') }
    let(:ring) { item_class.new('2', 'a gold ring') }
    let(:box_contents) { [plate, ring] }
    let(:unsold) { ['some vultite full plate'] }
    let(:routing) { { 'some vultite full plate' => ['pawnshop'], 'a gold ring' => ['pawnshop'] } }

    it 'goes back in the box instead of a container, and selling carries on' do
      harness.sell_box_contents(box, data)

      expect(calls).not_to include([:appraise_stowed])
      expect(calls).to include([:put, 'put #1 in #box-1'], [:appraise, 'a gold ring', 'Pawnshop'])
    end

    context 'and will not fit back in the box' do
      let(:wont_fit_back) { ['1'] }

      it 'stops before the next drag can free the box hand' do
        harness.sell_box_contents(box, data)

        expect(calls).not_to include([:drag, 'a gold ring'])
      end
    end
  end

  # v2.14.2: a pawnshop short on silver pays with a bond note, left in hand.
  context 'a sale paid with a bond note' do
    let(:staff) { item_class.new('1', 'an orase runestaff') }
    let(:dress) { item_class.new('2', 'a pink dress') }
    let(:box_contents) { [staff, dress] }
    let(:paid_in_note) { ['an orase runestaff'] }
    let(:routing) { { 'an orase runestaff' => ['pawnshop'], 'a pink dress' => ['pawnshop'] } }

    it 'stows the note, never putting it in the box' do
      harness.sell_box_contents(box, data)

      expect(calls).to include([:single_drag, 'a Northwatch bond note', :signal], [:drag, 'a pink dress'])
      expect(calls).not_to include([:put, 'put #note-1 in #box-1'])
    end

    context 'when the note will not fit anywhere' do
      let(:notes_fit) { false }

      it 'stops selling with the note still in hand' do
        harness.sell_box_contents(box, data)

        expect(calls).not_to include([:drag, 'a pink dress'])
      end
    end
  end
end

# RSpec for ELoot::Loot.pool_direct_sell_recovery -- the sell-in-place recovery itself.
# stow_box_item runs this once per box (see pool_full_recovery? above), not once per
# item, so it has to settle the whole box's remaining contents in one pass: sell
# whatever sell_box_contents can, then either the box is empty (trash it and clear the
# rest of the run's backlog) or something is left with nowhere to sell it (hand off to
# the existing disk-park recovery instead of pausing outright).
RSpec.describe 'ELoot::Loot.pool_direct_sell_recovery' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:hand_class) { Struct.new(:id, :name, :noun) }
  let(:empty_hand) { hand_class.new(nil, 'Empty') }
  let(:box_contents) { [] }
  let(:box) { Struct.new(:id, :name, :contents).new('box-1', 'a strongbox', box_contents) }
  let(:calls) { [] }
  let(:data) { Hash.new(0) }

  # sell_box_contents removes whatever it sold from the box; the spec controls the
  # outcome directly by handing sell_box_contents a block that mutates box_contents.
  let(:drains_box) { true }
  let(:right_hand) { empty_hand }

  let(:harness) do
    recorder = calls
    drains = drains_box
    contents = box_contents
    the_box = box
    empty = empty_hand
    right = right_hand

    mod = Module.new
    mod.define_singleton_method(:msg) { |**kw| recorder << [:msg, kw] }
    mod.define_singleton_method(:go2) { |place| recorder << [:go2, place] }
    mod.define_singleton_method(:get_command) { |cmd, _regex, **kw| recorder << [:get_command, cmd, kw]; [] }
    mod.define_singleton_method(:in_hand?) { |item| item.id == the_box.id }
    data_obj = Object.new
    data_obj.define_singleton_method(:put_regex) { /put/ }
    data_obj.define_singleton_method(:sacks_full=) { |val| recorder << [:sacks_full=, val] }
    mod.define_singleton_method(:data) { data_obj }
    mod.define_singleton_method(:reset_disk_full) { recorder << [:reset_disk_full] }
    mod.const_set(:ELoot, mod)

    room = Module.new
    current = Module.new
    current.define_singleton_method(:id) { 'pool-room' }
    room.define_singleton_method(:current) { current }
    mod.const_set(:Room, room)

    gameobj = Module.new
    gameobj.define_singleton_method(:right_hand) { right }
    gameobj.define_singleton_method(:left_hand) { empty }
    mod.const_set(:GameObj, gameobj)

    inventory = Module.new
    inventory.define_singleton_method(:drag) { |item| recorder << [:drag, item.name] }
    mod.const_set(:Inventory, inventory)

    script = Module.new
    current_script = Object.new
    current_script.define_singleton_method(:name) { 'eloot' }
    current_script.define_singleton_method(:vars) { ['start'] }
    script.define_singleton_method(:current) { current_script }
    mod.const_set(:Script, script)

    mod.define_singleton_method(:sell_box_contents) do |b, _data, items = nil|
      recorder << (items ? [:sell_box_contents, b.name, items.map(&:name)] : [:sell_box_contents, b.name])
      next if items

      contents.clear if drains
    end
    mod.define_singleton_method(:pool_sell_recovery) do |b, location, _data|
      recorder << [:pool_sell_recovery, b.name, location]
      :recovered
    end
    mod.define_singleton_method(:box_loot) { |*args| recorder << [:box_loot, *args] }
    mod.const_set(:Loot, mod)

    sell = Module.new
    sell.define_singleton_method(:save_trash_box) { |b| recorder << [:save_trash_box, b.name] }
    sell.define_singleton_method(:sell) { |**kw| recorder << [:sell, kw] }
    mod.const_set(:Sell, sell)

    mod.module_eval(extract_lic_method(source, 'pool_direct_sell_recovery', source_path: eloot_path))
    mod
  end

  context 'sell_box_contents drains the box completely' do
    let(:box_contents) { [] }
    let(:drains_box) { true }

    it 'trashes the box, runs a general sell trip, and returns to the pool room' do
      result = harness.pool_direct_sell_recovery(box, 'Icemule Trace', data)

      expect(result).to eq(:recovered)
      expect(calls).to include(
        [:sell_box_contents, 'a strongbox'],
        [:save_trash_box, 'a strongbox'],
        [:sell, { skip_boxes: true }],
        [:reset_disk_full]
      )
      expect(calls.map(&:first)).not_to include(:pool_sell_recovery, :box_loot)

      # sell_box_contents (freeing the box) must happen before it's trashed, which
      # must happen before the general sell trip clears the rest of the backlog.
      order = calls.map(&:first)
      expect(order.index(:sell_box_contents)).to be < order.index(:save_trash_box)
      expect(order.index(:save_trash_box)).to be < order.index(:sell)

      # The full tracking is cleared before the sell trip (as a plain sell run does), so
      # a container the trip empties can take the note a shop pays with.
      expect(order.index(:sacks_full=)).to be < order.index(:sell)
      expect(order.index(:reset_disk_full)).to be < order.index(:sell)
      expect(order.rindex(:sacks_full=)).to be > order.index(:sell)

      # Ends back at the pool room, ready for pool_return's loop to continue.
      expect(calls.select { |c| c.first == :go2 }.last).to eq([:go2, 'pool-room'])
    end
  end

  context 'sell_box_contents leaves something with nowhere to sell it' do
    let(:box_contents) { [Struct.new(:id, :name).new('99', 'an ascension jewel')] }
    let(:drains_box) { false }

    it 'hands off to the disk-park recovery instead of trashing the box' do
      result = harness.pool_direct_sell_recovery(box, 'Icemule Trace', data)

      expect(result).to eq(:recovered)
      expect(calls).to include([:pool_sell_recovery, 'a strongbox', 'Icemule Trace'])
      expect(calls.map(&:first)).not_to include(:save_trash_box, :sell)
    end
  end

  # v2.14.2: the stuck item would not go back in the box, leaving both hands full.
  context 'the stuck item is still in hand after trying to return it' do
    let(:right_hand) { hand_class.new('7', 'a heavy quartz orb') }

    it 'sells the stuck item before the rest of the box' do
      harness.pool_direct_sell_recovery(box, 'Icemule Trace', data)

      sells = calls.select { |c| c.first == :sell_box_contents }
      expect(sells).to eq([[:sell_box_contents, 'a strongbox', ['a heavy quartz orb']], [:sell_box_contents, 'a strongbox']])
    end
  end

  context 'a bond note is in hand' do
    let(:right_hand) { hand_class.new('8', 'a Northwatch bond note', 'note') }

    it 'is not put in the box' do
      harness.pool_direct_sell_recovery(box, 'Icemule Trace', data)

      expect(calls).not_to include(a_collection_including(:get_command, 'put #8 in #box-1'))
    end
  end
end

RSpec.describe 'ELoot disk-backed box routing' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  it 'seeds the current run disk even when the persistent hook already exists' do
    disk_obj = Struct.new(:id).new('disk-1')
    data = Struct.new(:settings, :disk).new({ use_disk: true }, nil)

    disk = Module.new
    disk.define_singleton_method(:mine) { disk_obj }

    game_obj = Module.new
    game_obj.define_singleton_method(:[]) { |_id| disk_obj }

    downstream_hook = Module.new
    downstream_hook.define_singleton_method(:list) { ['eloot_diskintegration'] }
    downstream_hook.define_singleton_method(:add) { |_name, _action, persist: false| persist }

    eloot = Module.new
    eloot.const_set(:ELoot, eloot)
    eloot.const_set(:Disk, disk)
    eloot.const_set(:GameObj, game_obj)
    eloot.const_set(:DownstreamHook, downstream_hook)
    eloot.define_singleton_method(:data) { data }
    eloot.module_eval(extract_lic_method(source, 'disk_usage', source_path: eloot_path))

    eloot.disk_usage

    expect(data.disk).to equal(disk_obj)
  end

  # Runs the real locksmith_pool against stubbed hands, containers and worker.
  # `stashed` are the boxes find_boxes sees once the disk has arrived; only those can
  # be dragged, like the game, where a box not in a container comes back "Get what?".
  # Each give is recorded with the id of the box in the right hand at the time, and the
  # confirmed give takes that box.
  def run_pool(stashed:, passed: [], right: nil, left: nil)
    box_obj = Struct.new(:id, :type, :name)
    empty = box_obj.new(nil, '', 'Empty')
    rec = Struct.new(:dragged, :gives, :find_boxes_calls).new([], [], 0)

    game_obj = Module.new
    game_obj.singleton_class.attr_accessor :right_hand, :left_hand
    game_obj.right_hand = right || empty
    game_obj.left_hand = left || empty

    disk_ready = false

    inventory = Module.new
    inventory.define_singleton_method(:free_hands) do |both: false|
      next unless both

      game_obj.right_hand = empty
      game_obj.left_hand = empty
    end
    inventory.define_singleton_method(:drag) do |item|
      rec.dragged << item
      game_obj.right_hand = item if disk_ready && stashed.include?(item)
    end
    inventory.define_singleton_method(:single_drag) { |_item| nil }

    loot = Module.new
    loot.define_singleton_method(:box_loot) { |*| nil }

    data = Struct.new(:settings, :silver_breakdown).new(
      {
        use_standard_tipping: true,
        use_incremental_tipping: false,
        sell_locksmith_pool_tip_percent: true,
        sell_locksmith_pool_tip: 15
      },
      Hash.new(0)
    )

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }
    eloot.define_singleton_method(:f2p?) { false }
    eloot.define_singleton_method(:msg) { |**| nil }
    eloot.define_singleton_method(:reset_disk_full) { nil }
    eloot.define_singleton_method(:go2) { |_destination| nil }
    eloot.define_singleton_method(:find_worker) { Struct.new(:id).new('worker-1') }
    eloot.define_singleton_method(:wait_for_disk) { disk_ready = true }
    eloot.define_singleton_method(:wait_rt) { nil }
    eloot.define_singleton_method(:box_unphase) { |item| item }
    eloot.define_singleton_method(:find_boxes) do
      rec.find_boxes_calls += 1
      disk_ready ? stashed : []
    end

    sell = Module.new
    sell.const_set(:Sell, sell)
    sell.const_set(:ELoot, eloot)
    sell.const_set(:GameObj, game_obj)
    sell.const_set(:Inventory, inventory)
    sell.const_set(:Loot, loot)
    sell.define_singleton_method(:fput) do |command|
      next unless command == 'swap'

      game_obj.right_hand, game_obj.left_hand = game_obj.left_hand, game_obj.right_hand
    end
    sell.define_singleton_method(:dothistimeout) do |command, _timeout, _match|
      if command.end_with?('confirm')
        game_obj.right_hand = empty
      else
        rec.gives << game_obj.right_hand.id
      end
      'takes your box, totaling 150 silvers'
    end
    sell.module_eval(extract_lic_method(source, 'pool_box_order', source_path: eloot_path))
    sell.module_eval(extract_lic_method(source, 'locksmith_pool', source_path: eloot_path))

    sell.locksmith_pool(passed)
    rec
  end

  let(:box_class) { Struct.new(:id, :type, :name) }

  it 'rescans boxes after the disk arrives at the locksmith pool' do
    box = box_class.new('box-1', 'box', 'a waterlogged coffer')

    rec = run_pool(stashed: [box])

    expect(rec.find_boxes_calls).to eq(1)
    expect(rec.dragged).to eq([box])
  end

  # v2.14.2: from a live log. The held haon trunk was handed in on the maoral trunk's
  # turn, then its own turn failed to find it and gave with an empty hand.
  it 'hands in a box already in hand on its own turn, then the stashed ones' do
    held = box_class.new('haon', 'box', 'haon trunk')
    stashed = box_class.new('maoral', 'box', 'scarred maoral trunk')

    rec = run_pool(stashed: [stashed], passed: [held], left: held)

    expect(rec.gives).to eq(%w[haon maoral])
    expect(rec.dragged).to eq([stashed])
  end
end

# RSpec for ELoot::Loot.loot_specials (box-context stow routing).
#
# box_loot drains loot_specials before loot_regular, so items that loot_specials handles
# (orbs, cursed items, keepers, uncommon weapons/armor, clothing) never reached the
# locksmith pool full-container recovery that v2.11.0 wired into loot_regular alone --
# they paused the script mid-pool-return instead. These specs pin the routing.
#
# Same approach as the predicate spec above: the real method body is extracted from
# eloot.lic and evaluated into a bare module alongside named stubs for the Lich runtime
# pieces it touches. Sourcing the shipped method keeps this from drifting; if the source
# or method cannot be found the spec fails loudly rather than passing on a stale copy.

RSpec.describe 'ELoot::Loot.loot_specials' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:method_body) { extract_lic_method(File.read(eloot_path), 'loot_specials', source_path: eloot_path) }

  # A minimal GameObj stand-in -- only the readers loot_specials touches.
  let(:obj_class) { Struct.new(:name, :type, :id) }

  def obj(name, type, id = '1')
    obj_class.new(name, type, id)
  end

  # Every collaborator call, in order, so the specs can assert on routing rather than
  # on internal state.
  let(:calls) { [] }

  # Queued return values for Loot.stow_box_item: nil means the item fit normally,
  # :recovered means a sell-and-resume recovery re-looted the whole box.
  let(:stow_results) { [nil] }

  # Mirrors the shipped defaults closely enough to exercise the real branch conditions.
  let(:allowed_special_types) { %w[box clothing collectible cursed jewelry food breakable] }
  let(:loot_types) { %w[box clothing collectible coins cursed food gem jewelry magic uncommon valuable] }

  # Named stubs (not a loose double) so an argument-list change in eloot.lic fails here.
  let(:harness) do
    recorder = calls
    queued = stow_results
    types = loot_types
    special = allowed_special_types

    data = Object.new
    data.define_singleton_method(:loot_exclude_regex) { /black ora|urglaes/ }
    data.define_singleton_method(:loot_keep_regex) { /keepsake/ }
    data.define_singleton_method(:allowed_special_types) { special }
    data.define_singleton_method(:settings) { { loot_types: types } }
    data.define_singleton_method(:charm) { nil }

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }
    eloot.define_singleton_method(:msg) { |**_kw| nil }
    # decurse returns true for anything not cursed; that is the path under test.
    eloot.define_singleton_method(:decurse) { |_thing| true }
    eloot.define_singleton_method(:get_res) do |command, _regex|
      recorder << [:get_res, command]
      nil
    end

    inventory = Module.new
    inventory.define_singleton_method(:open_loot_containers) { |_objs| nil }
    inventory.define_singleton_method(:free_hand) { nil }
    inventory.define_singleton_method(:single_drag) do |thing|
      recorder << [:single_drag, thing.name]
      nil
    end

    stats = Module.new
    stats.define_singleton_method(:level) { 1 }

    loot = Module.new
    loot.define_singleton_method(:bag_loot) do |thing|
      recorder << [:bag_loot, thing.name]
      nil
    end
    loot.define_singleton_method(:stow_box_item) do |thing, box, location, data_arg, sell_recovered|
      recorder << [:stow_box_item, thing.name, box&.name, location, data_arg, sell_recovered]
      queued.shift
    end

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:Inventory, inventory)
    mod.const_set(:Loot, loot)
    mod.const_set(:Stats, stats)
    mod.module_eval(method_body)
    mod
  end

  let(:box) { obj('white oak strongbox', 'box', '10244306') }
  let(:orb) { obj('heavy quartz orb', 'magic', '10244314') } # special: matches the orb rule
  let(:earcuff) { obj('sunstone earcuff', 'clothing', '10244316') } # special: allowed_special_types
  let(:mica) { obj('large piece of mica', 'gem', '10244313') } # not special: left for loot_regular

  context 'in a box-looting flow (box context supplied)' do
    it 'stows through stow_box_item so the pool recovery can fire, not straight to single_drag' do
      remaining = harness.loot_specials([orb, mica], box: box, location: 'Icemule Trace', data: {}, sell_recovered: false)

      expect(calls).to eq([[:stow_box_item, 'heavy quartz orb', 'white oak strongbox', 'Icemule Trace', {}, false]])
      expect(remaining).to eq([mica])
    end

    it 'threads sell_recovered through so a recovery cannot re-enter for the same box' do
      harness.loot_specials([orb], box: box, location: 'Icemule Trace', data: {}, sell_recovered: true)

      expect(calls.first.last).to be true
    end

    it 'still routes silver coins to the coin command rather than a stow' do
      coins = obj('some silver coins', 'coins', '10244308')

      harness.loot_specials([coins], box: box)

      expect(calls).to eq([[:get_res, 'get coins']])
    end

    it 'still leaves excluded items for loot_regular without touching them' do
      excluded = obj('black ora bar', 'valuable', '10244309')

      remaining = harness.loot_specials([excluded], box: box)

      expect(calls).to be_empty
      expect(remaining).to eq([excluded])
    end
  end

  context 'when a recovery re-loots the whole box' do
    let(:stow_results) { [:recovered] }

    it 'reports :recovered rather than an empty list, which would mean "nothing left"' do
      remaining = harness.loot_specials([orb, earcuff], box: box, location: 'Icemule Trace', data: {})

      expect(remaining).to eq(:recovered)
    end

    it 'never reports :recovered as a bare empty list, which callers cannot distinguish' do
      remaining = harness.loot_specials([orb, earcuff], box: box, location: 'Icemule Trace', data: {})

      expect(remaining).not_to eq([])
    end

    it 'stops processing the stale item list instead of working items twice' do
      harness.loot_specials([orb, earcuff], box: box, location: 'Icemule Trace', data: {})

      expect(calls.count { |c| c.first == :stow_box_item }).to eq(1)
      expect(calls).not_to include([:bag_loot, 'sunstone earcuff'])
    end
  end

  context 'outside a box-looting flow (room looting, critter bags)' do
    it 'keeps the existing single_drag behavior and never consults the pool recovery' do
      remaining = harness.loot_specials([orb, mica])

      expect(calls).to eq([[:single_drag, 'heavy quartz orb']])
      expect(remaining).to eq([mica])
    end

    it 'looks inside clothing for critter bags before stowing it' do
      remaining = harness.loot_specials([earcuff])

      expect(calls).to eq([[:bag_loot, 'sunstone earcuff'], [:single_drag, 'sunstone earcuff']])
      expect(remaining).to eq([])
    end
  end
end

# RSpec for the box-looting call sites.
#
# The v2.11.0 defect was not a broken method -- stow_box_item and pool_full_recovery? were
# both correct. It was a call site that never routed to them: box_loot drained
# loot_specials first and passed it no box context. A unit spec on loot_specials cannot
# catch box_loot forgetting to pass that context, so the wiring is asserted here against
# the shipped source.

RSpec.describe 'ELoot box-looting call sites' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  let(:box_loot) { extract_lic_method(source, 'box_loot', source_path: eloot_path) }
  let(:box_loot_ground) { extract_lic_method(source, 'box_loot_ground', source_path: eloot_path) }

  it 'box_loot hands the box to loot_specials so a full-container stow can recover' do
    expect(box_loot).to match(/Loot\.loot_specials\([^)]*\bbox:\s*box\b/)
  end

  it 'box_loot hands sell_recovered to loot_specials so a recovery cannot re-enter' do
    expect(box_loot).to match(/Loot\.loot_specials\([^)]*\bsell_recovered:\s*sell_recovered\b/)
  end

  it 'box_loot hands loot_specials the same location and data it hands loot_regular' do
    expect(box_loot).to match(/Loot\.loot_specials\([^)]*\blocation:\s*location\b/)
    expect(box_loot).to match(/Loot\.loot_specials\([^)]*\bdata:\s*data\b/)
  end

  it 'box_loot_ground hands the box to loot_specials, matching its loot_regular call' do
    expect(box_loot_ground).to match(/Loot\.loot_specials\([^)]*\bbox:\s*box\b/)
  end

  # A completed recovery re-loots the box through a nested box_loot, which finalizes it.
  # Finalizing again re-issues trash and drag commands against a box that is already gone.
  # box_loot cannot be exercised without the Lich runtime, so the guard is asserted
  # structurally: the :recovered exits must come before the finalization call.
  context 'double finalization after a completed recovery' do
    it 'box_loot returns on :recovered before it reaches Sell.save_trash_box' do
      guard = box_loot.index(/^ +return if .*== :recovered$/)
      finalize = box_loot.index(/Sell\.save_trash_box/)

      expect(guard).not_to be_nil, 'box_loot has no :recovered guard'
      expect(finalize).not_to be_nil, 'box_loot no longer finalizes the box'
      expect(guard).to be < finalize
    end

    it 'box_loot guards both the loot_specials and the loot_regular result' do
      expect(box_loot.scan(/^ +return if .*== :recovered$/).length).to eq(2)
    end

    it 'box_loot_ground skips to the next box on :recovered before its inline cleanup' do
      guard = box_loot_ground.index(/^ +next if .*== :recovered$/)
      cleanup = box_loot_ground.index(/toss_cmd = /)

      expect(guard).not_to be_nil, 'box_loot_ground has no :recovered guard'
      expect(cleanup).not_to be_nil, 'box_loot_ground no longer cleans up the box'
      expect(guard).to be < cleanup
    end

    it 'box_loot_ground guards both the loot_specials and the loot_regular result' do
      expect(box_loot_ground.scan(/^ +next if .*== :recovered$/).length).to eq(2)
    end

    it 'loot_regular actually returns the :recovered it documents, not nil' do
      loot_regular = extract_lic_method(source, 'loot_regular', source_path: eloot_path)

      expect(loot_regular).to match(/return :recovered if/)
      expect(loot_regular).not_to match(/^ +return if .*== :recovered$/)
    end
  end
end

# RSpec for ELoot::Sell.town_openable? and the box routing that depends on it.
#
# "case" boxes cannot be opened by the town locksmith -- it ignores them even when the box
# is held in hand -- so only the locksmith pool or a player locksmith can open them.
# Routing one to town burns a silver withdrawal and a trip on every sell run and the box
# never opens, so the predicate and the routing are pinned here.

RSpec.describe 'ELoot::Sell.town_openable?' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  let(:method_bodies) do
    %w[town_openable? remember_town_refusal].map do |name|
      body = source[/^ {4}def self\.#{Regexp.escape(name)}[\s\S]*?^ {4}end$/]
      raise "#{name} could not be extracted from eloot.lic" unless body

      body
    end.join("\n\n")
  end

  let(:pool_only_nouns) do
    line = source[/^ {4}POOL_ONLY_NOUNS = .*$/]
    raise 'POOL_ONLY_NOUNS could not be extracted from eloot.lic' unless line

    line
  end

  let(:obj_class) { Struct.new(:name, :noun) }

  def obj(name, noun)
    obj_class.new(name, noun)
  end

  # Fresh per example so a remembered refusal cannot leak between them.
  let(:refused) { [] }

  let(:harness) do
    store = refused

    data = Object.new
    data.define_singleton_method(:town_refused) { store }
    data.define_singleton_method(:town_refused=) { |v| store.replace(Array(v)) }

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }
    eloot.define_singleton_method(:msg) { |**_kw| nil }

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.module_eval("#{pool_only_nouns}\n#{method_bodies}")
    mod.const_set(:Sell, mod)
    mod
  end

  context 'the static pool-only rule' do
    it 'refuses "case" boxes, which the town locksmith ignores even when held' do
      expect(harness.town_openable?(obj('a gilded delicate case', 'case'))).to be false
      expect(harness.town_openable?(obj('a crude stained case', 'case'))).to be false
    end

    it 'still allows the box nouns the town locksmith does open' do
      %w[box chest coffer strongbox trunk].each do |noun|
        expect(harness.town_openable?(obj("an acid-pitted steel #{noun}", noun))).to be true
      end
    end

    it 'does not refuse a box merely for sharing a case adjective' do
      expect(harness.town_openable?(obj('a gilded delicate coffer', 'coffer'))).to be true
    end

    it 'treats an object with no noun as openable rather than raising' do
      expect(harness.town_openable?(Object.new)).to be true
    end
  end

  context 'the learned refusal safety net' do
    it 'refuses a box name the NPC already ignored this run' do
      box = obj('a scorched cracked trunk', 'trunk')
      expect(harness.town_openable?(box)).to be true

      harness.remember_town_refusal(box)

      expect(harness.town_openable?(box)).to be false
    end

    it 'records each refused name once' do
      box = obj('a scorched cracked trunk', 'trunk')

      3.times { harness.remember_town_refusal(box) }

      expect(refused).to eq(['a scorched cracked trunk'])
    end

    it 'does not refuse other boxes that happen to be present' do
      harness.remember_town_refusal(obj('a scorched cracked trunk', 'trunk'))

      expect(harness.town_openable?(obj('an acid-pitted steel chest', 'chest'))).to be true
    end
  end
end

RSpec.describe 'ELoot::Sell.process_boxes routing' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  let(:process_boxes) { extract_lic_method(source, 'process_boxes', source_path: eloot_path) }
  let(:locksmith) { extract_lic_method(source, 'locksmith', source_path: eloot_path) }
  let(:locksmith_open) { extract_lic_method(source, 'locksmith_open', source_path: eloot_path) }

  # process_boxes cannot be exercised without the Lich runtime, so the routing invariants
  # are asserted against the shipped source.
  it 'never hands the raw box list to the town locksmith' do
    expect(process_boxes).not_to match(/Sell\.locksmith\(boxes\)/)
  end

  it 'filters the town locksmith list through town_openable?' do
    expect(process_boxes).to match(/town_boxes = boxes\.select \{ \|box\| Sell\.town_openable\?\(box\) \}/)
    expect(process_boxes).to match(/Sell\.locksmith\(town_boxes\)/)
  end

  it 'pools only the pool-only boxes when the gem bounty diverts the rest to town' do
    expect(process_boxes).to match(/Sell\.locksmith_pool\(boxes\.reject \{ \|box\| Sell\.town_openable\?\(box\) \}\)/)
  end

  it 'checks the pool is usable before routing pool-only boxes to it' do
    expect(process_boxes).to match(/Sell\.pool_available\?/)
  end

  it 'reports boxes it is keeping when the pool was unavailable' do
    expect(process_boxes).to match(/pool_needed\.any\?/)
  end

  it 'skips known-refused boxes inside the locksmith activator loop' do
    expect(locksmith).to match(/next unless Sell\.town_openable\?\(box\)/)
  end

  it 'distinguishes an in-hand refusal from a timeout and remembers it' do
    expect(locksmith_open).to match(/ignores you/)
    expect(locksmith_open).to match(/Sell\.remember_town_refusal\(box\)/)
    expect(locksmith_open).to match(/ELoot\.in_hand\?\(box\)/)
  end
end

# RSpec for the "Locksmith Priority" setting (Pool First / Locksmith First), which only
# matters when both sell_locksmith and sell_locksmith_pool are enabled. process_boxes'
# locksmith_first gating is asserted structurally, same as the rest of process_boxes -- it
# cannot be exercised without the Lich runtime. Sell.route_town_then_pool has no navigation
# of its own, though, so it is exercised for real against a small stand-in for Sell/ELoot.

RSpec.describe 'ELoot::Sell locksmith_priority routing' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  let(:process_boxes) { extract_lic_method(source, 'process_boxes', source_path: eloot_path) }
  let(:route_town_then_pool_body) { extract_lic_method(source, 'route_town_then_pool', source_path: eloot_path) }

  it 'defaults locksmith_priority to pool, so existing setups keep their current behavior' do
    line = source[/^\s*locksmith_priority: \{ default: '(\w+)' \},$/, 1]
    expect(line).to eq('pool')
  end

  context 'process_boxes locksmith_first gating' do
    it 'only takes the locksmith-first path with both routes enabled and no gem-bounty override' do
      expect(process_boxes).to match(/locksmith_first = !skip_for_gem_bounty && pool_enabled && town_enabled &&/)
      expect(process_boxes).to match(/ELoot\.data\.settings\[:locksmith_priority\] == 'locksmith'/)
    end

    it 'routes through route_town_then_pool only on the locksmith-first path' do
      expect(process_boxes).to match(/if locksmith_first\s*\n\s*boxes = Sell\.route_town_then_pool\(boxes\)/)
    end

    it 'still reports leftover boxes the same way regardless of which path ran' do
      expect(process_boxes).to match(/pool_needed = boxes\.reject \{ \|box\| Sell\.town_openable\?\(box\) \}/)
    end
  end

  context 'route_town_then_pool' do
    let(:obj_class) { Struct.new(:name, :noun) }

    def obj(name, noun)
      obj_class.new(name, noun)
    end

    let(:calls) { [] }
    let(:town_openable) { {} } # box name => bool, defaults to true
    let(:find_boxes_queue) { [] } # successive ELoot.find_boxes return values
    let(:pool_available) { true }
    let(:always_check_pool) { false } # ELoot.data.settings[:always_check_pool]

    let(:harness) do
      log = calls
      openable = town_openable
      queue = find_boxes_queue
      avail = pool_available
      always_check = always_check_pool

      eloot = Module.new
      eloot.define_singleton_method(:find_boxes) { queue.shift || [] }
      eloot.define_singleton_method(:data) { Struct.new(:settings).new({ always_check_pool: always_check }) }

      mod = Module.new
      mod.const_set(:ELoot, eloot)
      mod.define_singleton_method(:town_openable?) { |box| openable.fetch(box.name, true) }
      mod.define_singleton_method(:locksmith) { |boxes| log << [:locksmith, boxes.map(&:name)] }
      mod.define_singleton_method(:pool_available?) do
        log << [:pool_available?]
        avail
      end
      mod.define_singleton_method(:locksmith_pool) { |boxes| log << [:locksmith_pool, boxes.map(&:name)] }
      mod.define_singleton_method(:pool_return) { log << [:pool_return] }
      mod.const_set(:Sell, mod)
      mod.module_eval(route_town_then_pool_body)
      mod
    end

    it 'sends only town-openable boxes to the town locksmith first' do
      openable_box = obj('a steel strongbox', 'strongbox')
      pool_only_box = obj('a delicate case', 'case')
      town_openable[pool_only_box.name] = false
      find_boxes_queue.replace([[], []])

      harness.route_town_then_pool([openable_box, pool_only_box])

      expect(calls.first).to eq([:locksmith, ['a steel strongbox']])
    end

    it 'refreshes from the room before deciding what to pool, not the pre-town list' do
      box = obj('a steel strongbox', 'strongbox')
      # Still present after the town run (e.g. a mid-run refusal), gone after the pool.
      find_boxes_queue.replace([[box], []])

      harness.route_town_then_pool([box])

      expect(calls).to include([:locksmith_pool, ['a steel strongbox']])
      expect(calls).to include([:pool_return])
    end

    it 'does not visit the pool when nothing is left after town' do
      box = obj('a steel strongbox', 'strongbox')
      find_boxes_queue.replace([[]])

      harness.route_town_then_pool([box])

      expect(calls.map(&:first)).not_to include(:locksmith_pool)
    end

    context 'when always_check_pool is set and nothing is left to drop off' do
      let(:always_check_pool) { true }

      it 'still checks the pool for returns, without a drop-off attempt' do
        box = obj('a steel strongbox', 'strongbox')
        find_boxes_queue.replace([[]])

        harness.route_town_then_pool([box])

        expect(calls.map(&:first)).not_to include(:locksmith_pool)
        expect(calls).to include([:pool_return])
      end
    end

    context 'when always_check_pool is not set and nothing is left to drop off' do
      it 'does not check the pool for returns' do
        box = obj('a steel strongbox', 'strongbox')
        find_boxes_queue.replace([[]])

        harness.route_town_then_pool([box])

        expect(calls.map(&:first)).not_to include(:pool_return)
      end
    end

    context 'when the pool is unavailable' do
      let(:pool_available) { false }

      it 'does not visit the pool' do
        box = obj('a delicate case', 'case')
        town_openable[box.name] = false
        find_boxes_queue.replace([[box]])

        harness.route_town_then_pool([box])

        expect(calls.map(&:first)).not_to include(:locksmith_pool)
      end
    end

    it 'returns whatever is still present after both routes have run' do
      box = obj('a steel strongbox', 'strongbox')
      leftover = [box]
      find_boxes_queue.replace([[box], leftover])

      result = harness.route_town_then_pool([box])

      expect(result).to equal(leftover)
    end
  end
end

# RSpec for ELoot::Sell.gem_bounty_override? (extracted so process_boxes and box_in_hand
# cannot drift out of sync on what counts as the gem-bounty override).

RSpec.describe 'ELoot::Sell.gem_bounty_override?' do
  let(:eloot_path) do
    path = [
      File.expand_path('eloot.lic', __dir__), # delivered alongside the spec
      File.expand_path('../eloot.lic', __dir__),
      File.expand_path('../../eloot.lic', __dir__),
      File.expand_path('../scripts/eloot.lic', __dir__),
      File.expand_path('../../../scripts/eloot.lic', __dir__) # spec/scripts/eloot/ -> scripts/
    ].find { |p| File.exist?(p) }
    raise "eloot.lic not found (looked relative to #{__dir__})" unless path

    path
  end

  let(:source) { File.read(eloot_path) }

  let(:method_body) do
    body = source[/^ {4}def self\.gem_bounty_override\?[\s\S]*?^ {4}end$/]
    raise "gem_bounty_override? could not be extracted from #{eloot_path}" unless body

    body
  end

  let(:gem_task) { true }
  let(:setting) { true }

  let(:harness) do
    task_gem = gem_task
    setting_val = setting

    data = Object.new
    data.define_singleton_method(:settings) { { locksmith_when_gem_bounty: setting_val } }

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }

    task = Object.new
    task.define_singleton_method(:gem?) { task_gem }

    bounty = Module.new
    bounty.define_singleton_method(:task) { task }

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:Bounty, bounty)
    mod.module_eval(method_body)
    mod
  end

  it 'is true when a gem bounty is active and the override setting is on' do
    expect(harness.gem_bounty_override?).to be true
  end

  context 'gem bounty active, override setting off' do
    let(:setting) { false }

    it 'returns false' do
      expect(harness.gem_bounty_override?).to be false
    end
  end

  context 'override setting on, no gem bounty active' do
    let(:gem_task) { false }

    it 'returns false' do
      expect(harness.gem_bounty_override?).to be false
    end
  end

  context 'neither condition holds' do
    let(:gem_task) { false }
    let(:setting) { false }

    it 'returns false' do
      expect(harness.gem_bounty_override?).to be false
    end
  end
end

# RSpec for ELoot::Sell.box_in_hand's Locksmith Priority handling (v2.11.3/v2.11.4).
#
# box_in_hand previously always tried the locksmith pool first, ignoring the
# Locksmith Priority setting entirely, and could walk a pool-only box to the town
# locksmith on the final fallback. This exercises the real method body -- unlike
# locksmith/locksmith_open, box_in_hand's own collaborators (GameObj, ELoot::Inventory,
# Sell.locksmith/locksmith_pool/town_openable?/gem_bounty_override?) are all easily
# stubbed, with no direct Lich-runtime primitives (dothistimeout, fput, move) in its
# own body, so it does not need to fall back to structural-only assertions.

RSpec.describe 'ELoot::Sell.box_in_hand' do
  let(:eloot_path) do
    path = [
      File.expand_path('eloot.lic', __dir__), # delivered alongside the spec
      File.expand_path('../eloot.lic', __dir__),
      File.expand_path('../../eloot.lic', __dir__),
      File.expand_path('../scripts/eloot.lic', __dir__),
      File.expand_path('../../../scripts/eloot.lic', __dir__) # spec/scripts/eloot/ -> scripts/
    ].find { |p| File.exist?(p) }
    raise "eloot.lic not found (looked relative to #{__dir__})" unless path

    path
  end

  let(:source) { File.read(eloot_path) }

  let(:method_body) do
    body = source[/^ {4}def self\.box_in_hand\b[\s\S]*?^ {4}end$/]
    raise "box_in_hand could not be extracted from #{eloot_path}" unless body

    body
  end

  let(:hand_class) { Struct.new(:type, :noun, :id) }

  def hand(type, noun = 'strongbox', id = '111')
    hand_class.new(type, noun, id)
  end

  let(:empty_hand) { hand('Empty', nil, nil) }

  # Mutable hand state: the fake GameObj reads these, and the fake Sell.locksmith
  # (never Sell.locksmith_pool -- see note below) can clear whichever hand holds the
  # box under test, simulating a successful town open.
  let(:right) { hand('box') }
  let(:left) { empty_hand }

  let(:calls) { [] }
  let(:pool_enabled) { true }
  let(:town_enabled) { true }
  let(:priority) { 'pool' }
  let(:gem_bounty_override) { false }
  let(:town_openable) { true }

  # What Sell.locksmith_pool does to the hand it's given: :clear removes the box
  # (accepted), :noop leaves it (declined/full). Only :noop is used below -- whether
  # a single-box pool give-away leaves both hands truly empty afterward is a
  # pre-existing, unrelated question this spec does not need to settle; every
  # scenario here either never reaches the pool call or treats it as a decline,
  # which is exactly what "pool is full" already covers.
  let(:pool_result) { :noop }

  # How many Sell.locksmith calls fail to clear the box (table/bell/keys/chime not
  # found, etc.) before one finally succeeds. 0 means the very first call succeeds,
  # matching every pre-v2.11.9 scenario below. A value >= the number of calls
  # box_in_hand actually makes means town never succeeds at all.
  let(:town_open_failures) { 0 }

  let(:harness) do
    r = right
    l = left
    log = calls
    settings_hash = {
      sell_locksmith_pool: pool_enabled,
      sell_locksmith: town_enabled,
      locksmith_priority: priority
    }
    override = gem_bounty_override
    openable = town_openable
    pool_res = pool_result
    empty = empty_hand
    remaining_failures = town_open_failures

    gameobj = Module.new
    gameobj.define_singleton_method(:right_hand) { r }
    gameobj.define_singleton_method(:left_hand) { l }

    data = Object.new
    data.define_singleton_method(:settings) { settings_hash }

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }
    eloot.define_singleton_method(:msg) { |**kw| log << [:msg, kw] }

    inventory = Module.new
    inventory.define_singleton_method(:free_hands) { |**kw| log << [:free_hands, kw] }
    eloot.const_set(:Inventory, inventory)

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:GameObj, gameobj)
    mod.define_singleton_method(:town_openable?) { |_item| openable }
    mod.define_singleton_method(:gem_bounty_override?) { override }
    mod.define_singleton_method(:locksmith) do |items|
      log << [:locksmith, items.map(&:noun)]

      if remaining_failures.positive?
        remaining_failures -= 1
        next
      end

      items.each do |it|
        l = empty if l.equal?(it)
        r = empty if r.equal?(it)
      end
    end
    mod.define_singleton_method(:locksmith_pool) do |items, dep|
      log << [:locksmith_pool, items.map(&:noun), dep]
      next unless pool_res == :clear

      items.each do |it|
        l = empty if l.equal?(it)
        r = empty if r.equal?(it)
      end
    end
    mod.define_singleton_method(:exit) { raise 'exit called' }
    mod.const_set(:Sell, mod)
    mod.module_eval(method_body)
    mod
  end

  # Only entries relevant to routing order/coverage; free_hands/msg noise filtered out.
  def routing_calls(calls)
    calls.select { |c| %i[locksmith locksmith_pool].include?(c.first) }
  end

  context 'default priority (pool), both routes enabled, box is town-openable' do
    it 'tries the pool before the town locksmith' do
      harness.box_in_hand

      expect(routing_calls(calls).first).to eq([:locksmith_pool, ['strongbox'], true])
    end

    it 'falls through to town once the pool declines it' do
      harness.box_in_hand

      expect(routing_calls(calls).map(&:first)).to eq(%i[locksmith_pool locksmith])
    end
  end

  context 'Locksmith Priority set to town first, both routes enabled' do
    let(:priority) { 'locksmith' }

    it 'tries the town locksmith before ever touching the pool' do
      harness.box_in_hand

      expect(routing_calls(calls)).to eq([[:locksmith, ['strongbox']]])
    end
  end

  # v2.11.9: the first town attempt failing to clear the box (no table/bell/keys/chime
  # found, an empty "look", etc. -- anything short of a real per-box refusal, which
  # town_openable? already screens out) used to fall straight into the unconditional
  # pool loop below, shipping the box to the pool on the very first hiccup even with
  # Locksmith Priority set to town first.
  context 'Locksmith Priority set to town first, the first town attempt fails to clear the box' do
    let(:priority) { 'locksmith' }
    let(:town_open_failures) { 1 }

    it 'gives town a second try instead of falling back to the pool immediately' do
      harness.box_in_hand

      expect(routing_calls(calls)).to eq([[:locksmith, ['strongbox']], [:locksmith, ['strongbox']]])
    end

    it 'never touches the pool once the second town attempt succeeds' do
      harness.box_in_hand

      expect(routing_calls(calls).map(&:first)).not_to include(:locksmith_pool)
    end
  end

  context 'Locksmith Priority set to town first, town keeps failing to clear the box' do
    let(:priority) { 'locksmith' }
    let(:town_open_failures) { 999 }

    it 'retries town at most once before falling back to the pool, rather than looping forever' do
      begin
        harness.box_in_hand
      rescue RuntimeError
        nil
      end

      calls_before_pool = routing_calls(calls).take_while { |c| c.first == :locksmith }
      expect(calls_before_pool.length).to eq(2)
    end
  end

  context 'gem-bounty override active, even with default Locksmith Priority (pool)' do
    let(:priority) { 'pool' }
    let(:gem_bounty_override) { true }

    it 'still tries the town locksmith first -- this is the bug this override fixes' do
      harness.box_in_hand

      expect(routing_calls(calls)).to eq([[:locksmith, ['strongbox']]])
    end
  end

  context 'Locksmith Priority set to town first, but the box is pool-only (e.g. a case)' do
    let(:priority) { 'locksmith' }
    let(:town_openable) { false }

    it 'never sends a pool-only box to town, even with town-first priority' do
      expect { harness.box_in_hand }.to raise_error('exit called')

      expect(routing_calls(calls).map(&:first)).not_to include(:locksmith)
      expect(routing_calls(calls).map(&:first)).to include(:locksmith_pool)
    end
  end

  context 'only the pool is enabled (sell_locksmith is off)' do
    let(:town_enabled) { false }
    let(:priority) { 'locksmith' } # should have no effect with only one route enabled
    let(:gem_bounty_override) { true } # same -- neither can turn on a disabled route

    it 'never calls the town locksmith at all' do
      expect { harness.box_in_hand }.to raise_error('exit called')

      expect(routing_calls(calls).map(&:first)).not_to include(:locksmith)
    end
  end

  context 'the pool is full and the box is pool-only, so nothing can process it' do
    let(:town_openable) { false }

    it 'does not walk it to town as a last resort' do
      expect { harness.box_in_hand }.to raise_error('exit called')

      expect(routing_calls(calls).map(&:first)).not_to include(:locksmith)
    end

    it 'reports it instead of silently giving up' do
      begin
        harness.box_in_hand
      rescue RuntimeError
        nil
      end

      expect(calls).to include([:msg, { text: ' Not able to process the box in your hand. Exiting...', space: true }])
    end
  end

  it 'threads the deposit flag through to the pool' do
    harness.box_in_hand(false)

    expect(calls).to include([:locksmith_pool, ['strongbox'], false])
  end
end

# RSpec for the insufficient-silver retry in Sell.locksmith/locksmith_open (v2.11.4).
#
# The retry previously recursed with the configured locksmith_withdraw_amount every
# time, which withdraws-and-fails forever if that setting is smaller than the box's
# actual fee. locksmith/locksmith_open cannot be exercised without the Lich runtime
# (dothistimeout, ELoot.get_command, Room, move, ...), so -- same as the rest of
# process_boxes' routing above -- this is pinned structurally against the shipped
# source rather than executed.

RSpec.describe 'ELoot::Sell.locksmith insufficient-silver retry' do
  let(:eloot_path) do
    path = [
      File.expand_path('eloot.lic', __dir__), # delivered alongside the spec
      File.expand_path('../eloot.lic', __dir__),
      File.expand_path('../../eloot.lic', __dir__),
      File.expand_path('../scripts/eloot.lic', __dir__),
      File.expand_path('../../../scripts/eloot.lic', __dir__) # spec/scripts/eloot/ -> scripts/
    ].find { |p| File.exist?(p) }
    raise "eloot.lic not found (looked relative to #{__dir__})" unless path

    path
  end

  let(:source) { File.read(eloot_path) }

  def method_body(source, name)
    body = source[/^ {4}def self\.#{Regexp.escape(name)}\b[\s\S]*?^ {4}end$/]
    raise "#{name} could not be extracted from eloot.lic" unless body

    body
  end

  let(:locksmith) { method_body(source, 'locksmith') }
  let(:locksmith_open) { method_body(source, 'locksmith_open') }

  it 'accepts a withdraw_amount/retries override and threads retries into locksmith_open' do
    expect(locksmith).to match(/def self\.locksmith\(boxes, withdraw_amount: .*, retries: 0\)/)
    expect(locksmith).to match(/Sell\.locksmith_open\(box, activator, retries: retries\)/)
  end

  it 'gives up after exactly one retry instead of withdrawing forever' do
    expect(locksmith_open).to match(/def self\.locksmith_open\(box, activator, retries: 0\)/)
    expect(locksmith_open).to match(/if retries\.positive\?/)
  end

  it 'leaves the box for the pool or a player locksmith when the retry is exhausted' do
    give_up = locksmith_open[/if retries\.positive\?[\s\S]*?^ {12}end$/]
    expect(give_up).not_to be_nil, 'could not find the retries-exhausted branch'
    expect(give_up).to match(/Leaving it for the pool or a player locksmith/)
    expect(give_up).not_to match(/Sell\.locksmith/)
  end

  it 'withdraws at least the quoted fee, not just the (possibly too small) configured amount' do
    expect(locksmith_open).to match(/quoted_fee = res\[\/Gimme \(\[\\d,\]\+\) silvers\/, 1\]/)
    expect(locksmith_open).to match(
      /withdraw_amount = \[quoted_fee, ELoot\.data\.settings\[:locksmith_withdraw_amount\]\]\.compact\.max/
    )
  end

  it 'retries through Sell.locksmith rather than recursing into locksmith_open directly' do
    expect(locksmith_open).not_to match(/return Sell\.locksmith_open\(box, activator\)/)
    expect(locksmith_open).to match(/return Sell\.locksmith\(\[box\], withdraw_amount: withdraw_amount, retries: retries \+ 1\)/)
  end

  it 'only records the town-locksmith fee and open once payment is accepted, not merely quoted' do
    expect(locksmith_open).to match(/if result =~ \/accepts\/ && quoted_fee/)
    expect(locksmith_open).to match(/ELoot\.data\.silver_breakdown\["Town Locksmith"\] -= quoted_fee/)
    expect(locksmith_open).to match(/ELoot\.data\.silver_breakdown\["Town Open"\] \+= 1/)
  end

  it 'checks the payment result before touching the silver breakdown, so a successful retry cannot double-count' do
    pay_call_pos = locksmith_open.index("result = dothistimeout('pay'")
    breakdown_pos = locksmith_open.index('ELoot.data.silver_breakdown["Town Locksmith"]')

    expect(pay_call_pos).not_to be_nil
    expect(breakdown_pos).not_to be_nil
    expect(breakdown_pos).to be > pay_call_pos
  end
end

# RSpec for the gem_bounty_override? dedup: process_boxes must go through the same
# predicate as box_in_hand rather than keeping its own inline copy, or the two can
# silently drift apart again the way box_in_hand's did before v2.11.4.

RSpec.describe 'ELoot::Sell.process_boxes gem-bounty predicate reuse' do
  let(:eloot_path) do
    path = [
      File.expand_path('eloot.lic', __dir__), # delivered alongside the spec
      File.expand_path('../eloot.lic', __dir__),
      File.expand_path('../../eloot.lic', __dir__),
      File.expand_path('../scripts/eloot.lic', __dir__),
      File.expand_path('../../../scripts/eloot.lic', __dir__) # spec/scripts/eloot/ -> scripts/
    ].find { |p| File.exist?(p) }
    raise "eloot.lic not found (looked relative to #{__dir__})" unless path

    path
  end

  let(:source) { File.read(eloot_path) }

  let(:process_boxes) do
    body = source[/^ {4}def self\.process_boxes\b[\s\S]*?^ {4}end$/]
    raise "process_boxes could not be extracted from #{eloot_path}" unless body

    body
  end

  it 'computes skip_for_gem_bounty from the shared predicate' do
    expect(process_boxes).to match(/skip_for_gem_bounty = Sell\.gem_bounty_override\? && town_enabled && boxes\.any\?/)
  end
end

# RSpec for ELoot.marked_unsellable? and ELoot.toss (the trash/drop helper).
#
# box_loot_ground and Sell.save_trash_box each carried their own inline copies of the
# same trash/drop-and-check-hand logic (once for a single item, once retried up to 4
# times for a box), and Sell.dump_herbs_junk carried a third copy that polled instead of
# waiting on roundtime. ELoot.toss consolidates all three into one helper, parameterized
# on attempts/poll/notify_on_keep, with a mark-status safety check in front of every
# attempt so a marked item is never sent to trash/drop in the first place.
#
# Same approach as the specs above: the real method bodies are extracted from eloot.lic
# and evaluated into a bare module alongside named stubs for the collaborators they call
# (ELoot.get_res, ELoot.msg, ELoot.in_hand?, ELoot.wait_rt, and the global fput). Sourcing
# the shipped methods keeps this from drifting; if the source or a method cannot be found
# the spec fails loudly rather than passing on a stale copy.

RSpec.describe 'ELoot.marked_unsellable?' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  let(:method_body) { extract_lic_method(source, 'marked_unsellable?', source_path: eloot_path) }

  let(:obj_class) { Struct.new(:name, :id) }

  def obj(name, id = '60982408')
    obj_class.new(name, id)
  end

  let(:calls) { [] }

  # What the game sends back in response to the "mark <item> status" command, as the
  # single matching line get_command would hand back. Each context below overrides
  # this with one of the two real responses (or nil, for "no matching line found") to
  # drive the branch under test.
  let(:response) { nil }

  let(:harness) do
    recorder = calls
    reply = response

    mod = Module.new
    mod.define_singleton_method(:get_command) do |command, _regex, **kw|
      recorder << [:get_command, command, kw]
      reply.nil? ? [] : [reply]
    end
    mod.define_singleton_method(:msg) { |**kw| recorder << [:msg, kw] }
    mod.module_eval(method_body)
    mod.const_set(:ELoot, mod)
    mod
  end

  it 'asks for the item mark status by id' do
    harness.marked_unsellable?(obj('a dark mithril lockpick', '60982408'))

    expect(calls.map { |c| c[0..1] }).to include([:get_command, 'mark #60982408 status'])
  end

  it 'asks silently, without echoing the command or its response to the player' do
    harness.marked_unsellable?(obj('a dark mithril lockpick', '60982408'))

    expect(calls.find { |c| c.first == :get_command }.last).to eq(silent: true, quiet: true)
  end

  context 'when the item is not marked' do
    let(:response) { 'Your dark mithril lockpick is not marked as unsellable.' }

    it 'returns false' do
      expect(harness.marked_unsellable?(obj('a dark mithril lockpick'))).to be false
    end

    it 'does not report anything about it' do
      harness.marked_unsellable?(obj('a dark mithril lockpick'))

      expect(calls.none? { |c| c.first == :msg }).to be true
    end
  end

  context 'when the item has been marked as unsellable' do
    let(:response) { 'Your sage green silk cloak has been marked as unsellable.' }

    it 'returns true' do
      expect(harness.marked_unsellable?(obj('a sage green silk cloak'))).to be true
    end

    it 'reports which item it is keeping' do
      harness.marked_unsellable?(obj('a sage green silk cloak'))

      expect(calls.last).to eq([:msg, { type: 'info', text: ' a sage green silk cloak is marked as unsellable, keeping it.' }])
    end
  end

  context 'when no line matches (lag, an unrelated line, a timeout)' do
    let(:response) { nil }

    it 'fails open rather than blocking a legitimate toss' do
      expect(harness.marked_unsellable?(obj('a dark mithril lockpick'))).to be false
    end
  end
end

RSpec.describe 'ELoot.toss' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  let(:method_body) { extract_lic_method(source, 'toss', source_path: eloot_path) }

  let(:obj_class) { Struct.new(:name, :id) }
  let(:item) { obj_class.new('a rusty dagger', '12345') }

  let(:fput_calls) { [] }
  let(:wait_rt_calls) { [] }

  # The item "leaves hand" once fput has been called `disposed_after` times. A value
  # larger than `attempts` means it never leaves hand within the attempts under test.
  let(:disposed_after) { 1 }
  let(:marked) { false }

  let(:harness) do
    fputs = fput_calls
    waits = wait_rt_calls
    need = disposed_after
    is_marked = marked

    mod = Module.new
    mod.define_singleton_method(:marked_unsellable?) { |_obj| is_marked }
    mod.define_singleton_method(:fput) { |cmd| fputs << cmd }
    mod.define_singleton_method(:in_hand?) { |_obj| fputs.length < need }
    mod.define_singleton_method(:wait_rt) { waits << true }
    mod.module_eval(method_body)
    mod.const_set(:ELoot, mod)
    mod
  end

  context 'when the item is marked as unsellable' do
    let(:marked) { true }

    it 'never attempts to toss it' do
      harness.toss(item, 'trash')

      expect(fput_calls).to be_empty
    end

    it 'returns false so the caller stows it back' do
      expect(harness.toss(item, 'trash')).to be false
    end
  end

  context 'when unmarked and disposed on the first attempt' do
    it 'issues the toss command with the item id' do
      harness.toss(item, 'trash')

      expect(fput_calls).to eq(['trash #12345'])
    end

    it 'uses the given toss_cmd verbatim (drop vs trash)' do
      harness.toss(item, 'drop')

      expect(fput_calls).to eq(['drop #12345'])
    end

    it 'returns true' do
      expect(harness.toss(item, 'trash')).to be true
    end

    it 'waits on roundtime by default' do
      harness.toss(item, 'trash')

      expect(wait_rt_calls.length).to eq(1)
    end
  end

  context 'when unmarked but still in hand after the only attempt (attempts: 1 default)' do
    let(:disposed_after) { 2 }

    it 'returns false' do
      expect(harness.toss(item, 'trash')).to be false
    end

    it 'only tries once' do
      harness.toss(item, 'trash')

      expect(fput_calls.length).to eq(1)
    end

    it 'stays silent by default (notify_on_keep: false)' do
      recorder = fput_calls
      mod = harness
      msgs = []
      mod.define_singleton_method(:msg) { |**kw| msgs << kw }

      mod.toss(item, 'trash')

      expect(msgs).to be_empty
      expect(recorder.length).to eq(1) # sanity: the attempt still happened
    end

    it 'reports it when notify_on_keep is true' do
      mod = harness
      msgs = []
      mod.define_singleton_method(:msg) { |**kw| msgs << kw }

      mod.toss(item, 'trash', notify_on_keep: true)

      expect(msgs).to eq([{ type: 'info', text: " #{item.name} isn't trashed so maybe its special...keeping it." }])
    end
  end

  context 'with attempts: 4 (the box-toss retry)' do
    context 'and it never leaves hand' do
      let(:disposed_after) { 99 }

      it 'tries exactly 4 times, no more' do
        harness.toss(item, 'trash', attempts: 4)

        expect(fput_calls.length).to eq(4)
      end

      it 'returns false' do
        expect(harness.toss(item, 'trash', attempts: 4)).to be false
      end
    end

    context 'and it leaves hand on the 3rd attempt' do
      let(:disposed_after) { 3 }

      it 'stops retrying once it is gone, instead of always spending all 4' do
        harness.toss(item, 'trash', attempts: 4)

        expect(fput_calls.length).to eq(3)
      end

      it 'returns true' do
        expect(harness.toss(item, 'trash', attempts: 4)).to be true
      end
    end
  end

  context 'with poll: true (dump_herbs_junk\'s fast in-hand poll)' do
    it 'never waits on roundtime' do
      harness.toss(item, 'trash', poll: true)

      expect(wait_rt_calls).to be_empty
    end

    it 'still disposes correctly' do
      expect(harness.toss(item, 'trash', poll: true)).to be true
    end

    context 'when the item survives' do
      let(:disposed_after) { 2 }

      it 'still returns false' do
        expect(harness.toss(item, 'trash', poll: true)).to be false
      end
    end
  end

  it 'checks mark status before ever attempting a toss' do
    mark_check = method_body.index(/marked_unsellable\?/)
    retry_loop = method_body.index(/attempts\.times/)

    expect(mark_check).not_to be_nil
    expect(retry_loop).not_to be_nil
    expect(mark_check).to be < retry_loop
  end
end

# RSpec for the trash/drop call-site refactor (box_loot_ground, Sell.save_trash_box,
# Sell.dump_herbs_junk). Before this, all 5 call sites carried their own copy of the
# fput/wait/check-hand sequence; a unit spec on ELoot.toss alone cannot catch a call site
# drifting back to an inline copy, so the wiring is pinned here against the shipped
# source, the same way the box-looting call sites above are pinned.

RSpec.describe 'ELoot trash/drop call sites' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  let(:source) { File.read(eloot_path) }

  # box_loot_ground/save_trash_box/dump_herbs_junk sit at different nesting
  # depths (Loot vs Sell vs top-level ELoot); extract_lic_method matches
  # whatever indentation each is actually written at.
  let(:box_loot_ground) { extract_lic_method(source, 'box_loot_ground', source_path: eloot_path) }
  let(:save_trash_box) { extract_lic_method(source, 'save_trash_box', source_path: eloot_path) }
  let(:dump_herbs_junk) { extract_lic_method(source, 'dump_herbs_junk', source_path: eloot_path) }

  it 'routes every trash/drop call site through the shared helper' do
    expect(source.scan(/ELoot\.toss\(/).length).to eq(5)
  end

  # Single-quoted deliberately: this is a literal substring match against the source
  # text, not interpolation. Double-quoting would try to interpolate a `toss_cmd`
  # local that doesn't exist in this spec and raise NameError.
  it 'leaves the raw toss command in exactly one place: inside the helper itself' do
    expect(source.scan('fput("#{toss_cmd}').length).to eq(1) # rubocop:disable Lint/InterpolationCheck
  end

  it 'box_loot_ground tosses box contents with the 1-attempt default, and the box itself with 4' do
    expect(box_loot_ground).to match(/Inventory\.single_drag\(item\) unless ELoot\.toss\(item, toss_cmd\)/)
    expect(box_loot_ground).to match(/ELoot\.toss\(box, toss_cmd, attempts: 4\)/)
  end

  it 'save_trash_box tosses box contents with the 1-attempt default, and the box itself with 4' do
    expect(save_trash_box).to match(/Inventory\.single_drag\(item\) unless ELoot\.toss\(item, toss_cmd\)/)
    expect(save_trash_box).to match(/ELoot\.toss\(box, toss_cmd, attempts: 4\)/)
  end

  it 'dump_herbs_junk keeps its fast poll and keep-notification behavior' do
    expect(dump_herbs_junk).to match(/ELoot\.toss\(item, toss_cmd, poll: true, notify_on_keep: true\)/)
  end
end

RSpec.describe 'ELoot unskinnable-list management' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }
  let(:settings) { { unskinnable: ['massive troll king', 'greater earth elemental'] } }
  let(:data) { Struct.new(:settings).new(settings) }
  let(:messages) { [] }

  let(:eloot) do
    data_object = data
    message_log = messages
    method_body = extract_lic_method(source, 'manage_unskinnable', source_path: eloot_path)

    Module.new do
      singleton_class.attr_accessor :save_count
      self.save_count = 0

      const_set(:ELoot, self)
      define_singleton_method(:data) { data_object }
      define_singleton_method(:save_profile) { |**| self.save_count += 1 }
      define_singleton_method(:msg) { |**message| message_log << message }
      module_eval(method_body)
    end
  end

  it 'clears the learned list and persists once' do
    eloot.manage_unskinnable('')

    expect(settings[:unskinnable]).to be_empty
    expect(eloot.save_count).to eq(1)
    expect(messages.last[:text]).to include('Cleared 2 creatures')
  end

  it 'does not rewrite an already-empty list' do
    settings[:unskinnable].clear

    eloot.manage_unskinnable('')

    expect(eloot.save_count).to eq(0)
    expect(messages.last[:text]).to include('already empty')
  end

  it 'removes one exact creature case-insensitively and preserves the rest' do
    eloot.manage_unskinnable('Massive Troll King')

    expect(settings[:unskinnable]).to eq(['greater earth elemental'])
    expect(eloot.save_count).to eq(1)
    expect(messages.last[:text]).to include('Massive Troll King')
  end

  it 'does not persist when the requested creature is absent' do
    eloot.manage_unskinnable('stone giant')

    expect(settings[:unskinnable]).to contain_exactly('massive troll king', 'greater earth elemental')
    expect(eloot.save_count).to eq(0)
    expect(messages.last[:type]).to eq('error')
  end

  it 'strips surrounding whitespace from the requested creature' do
    eloot.manage_unskinnable('  greater earth elemental  ')

    expect(settings[:unskinnable]).to eq(['massive troll king'])
    expect(eloot.save_count).to eq(1)
    expect(messages.last[:text]).to include('greater earth elemental')
  end
end

# Regression coverage for a jewelry-typed item (e.g. "plain velvet headband") whose
# `sellable` still lists the pawnshop, but the gemshop's jeweler declines it as not
# their specialty ("That's not quite my field... I only deal in gems and jewelry"),
# rather than quoting a too-high price. Before this fix Sell.appraise treated that as
# an ordinary "no offer" and just stowed the item back, with no way to ever attempt
# the pawnshop -- the item would cycle through every future sell run untouched. This
# also covers the `skip_jewelry_guard:` escape hatch Sell.appraise now takes so the
# pawnshop retry pass can actually appraise/sell an item its own jewelry/Pawnshop
# early-return would otherwise unconditionally block.
#
# Same extraction approach as the rest of this file: real method bodies pulled from
# eloot.lic and module_eval'd into a bare harness alongside named stubs for their
# collaborators (ELoot.get_command/msg/ensure_items/data, StowList, Inventory,
# Sell.sell_item), so the spec fails loudly instead of silently drifting if the
# shipped logic changes shape.
RSpec.describe 'ELoot::Sell.appraise' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:item_class) { Struct.new(:id, :name, :type, :sellable) }
  let(:data_class) { Struct.new(:settings, :over_max, :pawn_recheck, :jewelry_wrong_shop) }

  let(:settings) { { sell_appraise_gemshop: 14_999, sell_appraise_pawnshop: 4_999, sell_pawn_recheck: false } }
  let(:data) { data_class.new(settings, [], [], []) }

  # What the game sends back in response to the "appraise <item>" command, as the
  # single matching line get_command would hand back. Each context overrides this
  # with one of the real merchant responses to drive the branch under test.
  let(:response) { nil }

  let(:calls) { [] }

  # '' means no appraisal container is set. When one is, store_item succeeds (the item
  # leaves the hand) unless appraisal_container_full.
  let(:appraisal_container) { '' }
  let(:appraisal_container_full) { false }

  let(:harness) do
    recorder = calls
    reply = response
    data_obj = data
    container = appraisal_container
    container_full = appraisal_container_full
    in_hand = [true]

    mod = Module.new
    mod.define_singleton_method(:get_command) do |command, _regex, **kw|
      recorder << [:get_command, command, kw]
      reply.nil? ? [] : [reply]
    end
    mod.define_singleton_method(:msg) { |**kw| recorder << [:msg, kw] }
    mod.define_singleton_method(:ensure_items) { |**kw| recorder << [:ensure_items, kw] }
    mod.define_singleton_method(:data) { data_obj }
    mod.define_singleton_method(:in_hand?) { |_item| in_hand.first }
    mod.const_set(:ELoot, mod)

    stow_list = Module.new
    stow_list.define_singleton_method(:stow_list) { Hash.new('').merge(appraisal_container: container) }
    mod.const_set(:StowList, stow_list)

    inventory = Module.new
    inventory.define_singleton_method(:single_drag) do |item|
      recorder << [:single_drag, item.name]
      in_hand[0] = false
    end
    inventory.define_singleton_method(:store_item) do |bag, item|
      recorder << [:store_item, bag, item.name]
      in_hand[0] = container_full
      !container_full
    end
    mod.const_set(:Inventory, inventory)

    mod.module_eval(extract_lic_method(source, 'parse_appraisal', source_path: eloot_path))
    mod.define_singleton_method(:sell_item) { |item, place, _data| recorder << [:sell_item, item.name, place] }
    mod.module_eval(extract_lic_method(source, 'appraise', source_path: eloot_path))
    mod.const_set(:Sell, mod)
    mod
  end

  context 'the gemshop declines an item as not its specialty' do
    let(:response) { 'The jeweler Etaenia says, "That\'s not quite my field, Renian.  I only deal in gems and jewelry."' }
    let(:headband) { item_class.new('112890498', 'a plain velvet headband', 'jewelry', 'gemshop,pawnshop') }

    it 'queues the item for a pawnshop sell attempt' do
      harness.appraise(headband, 'Gemshop')

      expect(data.jewelry_wrong_shop).to eq([headband])
    end

    it 'stows the item back rather than leaving it in hand' do
      harness.appraise(headband, 'Gemshop')

      expect(calls).to include([:single_drag, 'a plain velvet headband'])
    end

    it 'does not record it as over_max or queue it for the appraise-only pawn recheck' do
      harness.appraise(headband, 'Gemshop')

      expect(data.over_max).to be_empty
      expect(data.pawn_recheck).to be_empty
    end

    context 'when the item is not declared sellable at the pawnshop' do
      let(:headband) { item_class.new('112890498', 'a plain velvet headband', 'jewelry', 'gemshop') }

      it 'does not queue it (nowhere else to sell it)' do
        harness.appraise(headband, 'Gemshop')

        expect(data.jewelry_wrong_shop).to be_empty
      end
    end
  end

  context 'the gemshop refuses an item as too valuable (distinct from "not my field")' do
    let(:response) { 'The jeweler says, "I\'m not buying anything this valuable today."' }
    let(:ring) { item_class.new('1', 'a platinum ring', 'jewelry', 'gemshop,pawnshop') }

    it 'does not queue it for the wrong-shop pawnshop retry' do
      harness.appraise(ring, 'Gemshop')

      expect(data.jewelry_wrong_shop).to be_empty
    end
  end

  context 'the jewelry/Pawnshop early-return guard' do
    let(:necklace) { item_class.new('1', 'a gold necklace', 'jewelry', 'gemshop,pawnshop') }

    it 'blocks appraisal at the pawnshop by default' do
      harness.appraise(necklace, 'Pawnshop')

      expect(calls).to be_empty
    end

    it 'is bypassed with skip_jewelry_guard: true, so the pawnshop retry pass can still appraise it' do
      harness.appraise(necklace, 'Pawnshop', skip_jewelry_guard: true)

      expect(calls.map(&:first)).to include(:get_command)
    end
  end

  context 'a sold item still tags over_max with the note it was appraised with' do
    let(:response) { 'The jeweler says, "I\'ll give you 50,000 for it if you want to sell it."' }
    let(:necklace) { item_class.new('1', 'a gold necklace', 'jewelry', 'gemshop,pawnshop') }

    it 'carries the note through into the over_max record when over limit' do
      harness.appraise(necklace, 'Pawnshop', skip_jewelry_guard: true, note: 'gemshop declined (not jewelry), over pawnshop limit')

      expect(data.over_max.first[:note]).to eq('gemshop declined (not jewelry), over pawnshop limit')
    end
  end

  # v2.14.2: the locksmith pool recovery appraises with stow: false because its regular
  # bags are full. An item it doesn't sell must not be stowed there, but the appraisal
  # container is a separate bag and is still tried.
  context 'with stow: false (locksmith pool recovery)' do
    let(:plate) { item_class.new('1', 'some vultite full plate', 'armor', 'gemshop,pawnshop') }

    context 'an over-limit item and an appraisal container with room' do
      let(:response) { 'The jeweler says, "I\'ll give you 50,000 for it if you want to sell it."' }
      let(:appraisal_container) { 'leather satchel' }

      it 'stores it in the appraisal container and reports it as stowed there' do
        harness.appraise(plate, 'Gemshop', stow: false)

        expect(calls).to include([:store_item, 'leather satchel', 'some vultite full plate'])
        expect(calls.map(&:first)).not_to include(:single_drag)
        expect(data.over_max.first[:stowed]).to eq('leather satchel')
      end
    end

    context 'an over-limit item and a full appraisal container' do
      let(:response) { 'The jeweler says, "I\'ll give you 50,000 for it if you want to sell it."' }
      let(:appraisal_container) { 'leather satchel' }
      let(:appraisal_container_full) { true }

      it 'leaves it in hand without claiming it was stowed' do
        harness.appraise(plate, 'Gemshop', stow: false)

        expect(calls.map(&:first)).not_to include(:single_drag)
        expect(data.over_max.first).not_to have_key(:stowed)
      end
    end

    context 'an over-limit item with no appraisal container' do
      let(:response) { 'The jeweler says, "I\'ll give you 50,000 for it if you want to sell it."' }

      it 'leaves it in hand' do
        harness.appraise(plate, 'Gemshop', stow: false)

        expect(calls.map(&:first)).not_to include(:single_drag, :store_item)
        expect(data.over_max.first).not_to have_key(:stowed)
      end
    end

    context 'the gemshop refuses it as too valuable, with pawn recheck on' do
      let(:response) { 'The jeweler says, "I\'m not buying anything this valuable today."' }
      let(:settings) { { sell_appraise_gemshop: 14_999, sell_appraise_pawnshop: 4_999, sell_pawn_recheck: true } }

      it 'does not queue it for the recheck while it is going back in the box' do
        harness.appraise(plate, 'Gemshop', stow: false)

        expect(data.pawn_recheck).to be_empty
      end
    end

    context 'the gemshop says it is not its specialty' do
      let(:response) { 'The jeweler Etaenia says, "That\'s not quite my field, Renian.  I only deal in gems and jewelry."' }

      it 'neither stows it nor queues it for the pawnshop retry' do
        harness.appraise(plate, 'Gemshop', stow: false)

        expect(calls.map(&:first)).not_to include(:single_drag)
        expect(data.jewelry_wrong_shop).to be_empty
      end
    end
  end

  # The same over-limit item through the normal sell trip (stow: true).
  context 'an over-limit item when the appraisal container is full' do
    let(:response) { 'The jeweler says, "I\'ll give you 50,000 for it if you want to sell it."' }
    let(:appraisal_container) { 'leather satchel' }
    let(:appraisal_container_full) { true }
    let(:plate) { item_class.new('1', 'some vultite full plate', 'armor', 'gemshop,pawnshop') }

    it 'does not report it as stowed there' do
      harness.appraise(plate, 'Gemshop')

      expect(data.over_max.first).not_to have_key(:stowed)
    end
  end
end

# retry_wrong_shop_jewelry_at_pawnshop's whole purpose (its second commit, added after
# review) is the start_silvers/silver_check wrapper that folds ordinary per-item pawnshop
# sale proceeds into the breakdown -- Sell.sell_item only records proceeds itself when a
# bulk-sale note is produced, so without this wrapper silvers earned here would silently
# vanish from the final report. Exercised directly (Sell.appraise stubbed out) so a future
# edit that drops or misplaces the wrapper fails a test instead of only showing up as a
# short breakdown total in a live session.
RSpec.describe 'ELoot::Sell.retry_wrong_shop_jewelry_at_pawnshop' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:item_class) { Struct.new(:id, :name, :type, :sellable) }
  let(:hand_class) { Struct.new(:id) }
  let(:data_class) { Struct.new(:settings, :over_max, :pawn_recheck, :jewelry_wrong_shop, :silver_breakdown) }

  let(:headband) { item_class.new('1', 'a plain velvet headband', 'jewelry', 'gemshop,pawnshop') }
  let(:queued) { [headband] }
  let(:pawn_found) { true }
  # Whether the current town lacks a pawnshop entirely (the Hinterwilds case, v2.11.9).
  let(:shop_unavailable) { false }
  # [before, after] ELoot.silver_check readings the wrapper diffs -- a 250 silver gain.
  let(:silver_sequence) { [1000, 1250] }
  let(:calls) { [] }

  let(:data) { data_class.new({}, [], [], queued, Hash.new(0)) }

  let(:harness) do
    recorder = calls
    data_obj = data
    silvers = silver_sequence.dup
    found = pawn_found
    unavailable = shop_unavailable
    hand_item = headband
    hand_struct = hand_class

    mod = Module.new
    mod.define_singleton_method(:msg) { |**kw| recorder << [:msg, kw] }
    mod.define_singleton_method(:go2) { |place| recorder << [:go2, place] }
    mod.define_singleton_method(:silver_check) { silvers.shift }
    mod.define_singleton_method(:data) { data_obj }
    # Two distinct cases the method handles differently: the town hasn't got a pawnshop
    # at all (clear the queue -- it can never succeed here), vs. no pawnshop reachable
    # (leave it queued for a later run, the pre-existing behaviour).
    mod.define_singleton_method(:shop_unavailable_in_town?) do |shop|
      recorder << [:shop_check, shop]
      unavailable
    end
    mod.define_singleton_method(:nearest_shop) { |_shop| found ? 'pawnshop-room' : nil }
    mod.const_set(:ELoot, mod)

    inventory = Module.new
    inventory.define_singleton_method(:drag) { |item| recorder << [:drag, item.name] }
    mod.const_set(:Inventory, inventory)

    game_obj = Module.new
    game_obj.define_singleton_method(:right_hand) { hand_struct.new(hand_item.id) }
    game_obj.define_singleton_method(:left_hand) { hand_struct.new(nil) }
    mod.const_set(:GameObj, game_obj)

    mod.define_singleton_method(:appraise) { |item, place, _data, **kw| recorder << [:appraise, item.id, place, kw] }
    mod.module_eval(extract_lic_method(source, 'retry_wrong_shop_jewelry_at_pawnshop', source_path: eloot_path))
    mod.const_set(:Sell, mod)
    mod
  end

  it 'does nothing when the queue is empty' do
    mod = harness
    empty_data = data_class.new({}, [], [], [], Hash.new(0))
    mod.define_singleton_method(:data) { empty_data }

    mod.retry_wrong_shop_jewelry_at_pawnshop

    expect(calls).to be_empty
  end

  # v2.11.9: the Hinterwilds (Coldriver Village) has no pawnshop at all, and this retry
  # used to route to the nearest one anywhere on the map -- walking the character to
  # Icemule Trace mid-hunt. It now defers to the same town guard Sell.go_sell uses.
  context 'when the town has no pawnshop (Hinterwilds)' do
    let(:shop_unavailable) { true }

    it 'never travels, and never reads silver_check' do
      harness.retry_wrong_shop_jewelry_at_pawnshop

      expect(calls.map(&:first)).not_to include(:go2)
      expect(calls.map(&:first)).not_to include(:drag)
      expect(calls.map(&:first)).not_to include(:appraise)
      expect(silver_sequence).to eq([1000, 1250])
    end

    it 'says why it skipped' do
      harness.retry_wrong_shop_jewelry_at_pawnshop

      msg = calls.find { |c| c.first == :msg }
      expect(msg[1][:text]).to match(/no pawnshop in this town/i)
    end

    it 'clears the queue so it does not re-report every sell run' do
      harness.retry_wrong_shop_jewelry_at_pawnshop

      expect(data.jewelry_wrong_shop).to be_empty
    end

    it 'checks the guard before looking for a room' do
      harness.retry_wrong_shop_jewelry_at_pawnshop

      expect(calls.first).to eq([:shop_check, 'pawnshop'])
    end
  end

  context 'when no pawnshop is nearby' do
    let(:pawn_found) { false }

    it 'reports it and leaves the queue untouched, without ever reading silver_check' do
      harness.retry_wrong_shop_jewelry_at_pawnshop

      expect(data.jewelry_wrong_shop).to eq([headband])
      expect(calls.map(&:first)).not_to include(:go2, :appraise)
    end
  end

  it 'adds the pawnshop silver delta to the breakdown' do
    harness.retry_wrong_shop_jewelry_at_pawnshop

    expect(data.silver_breakdown['Pawnshop']).to eq(250)
  end

  it 'clears the retry queue after processing' do
    harness.retry_wrong_shop_jewelry_at_pawnshop

    expect(data.jewelry_wrong_shop).to eq([])
  end

  it 'drags each item and re-appraises it at the pawnshop with the guard bypassed' do
    harness.retry_wrong_shop_jewelry_at_pawnshop

    expect(calls).to include([:drag, 'a plain velvet headband'])
    expect(calls).to include([:appraise, '1', 'Pawnshop', { skip_jewelry_guard: true, note: 'gemshop declined (not jewelry), over pawnshop limit' }])
  end
end

# Sell.over_max_rows renders the "Over Max Value" breakdown table. It groups records
# with no :note together, then groups notes into their own subheadings -- originally
# just the one "Gemshop refused, pawn appraisals:" case, now generalized so a second,
# distinct note (added for the gemshop-declined-as-not-jewelry case above) gets its
# own heading instead of being merged into the first one under a misleading label.
RSpec.describe 'ELoot::Sell.over_max_rows' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:harness) do
    mod = Module.new
    eloot = Module.new
    eloot.define_singleton_method(:capitalize_words) { |s| s.split.map(&:capitalize).join(' ') }
    eloot.define_singleton_method(:format_number) { |n| n.to_s }
    mod.const_set(:ELoot, eloot)
    mod.module_eval(extract_lic_method(source, 'over_max_rows', source_path: eloot_path))
    mod
  end

  it 'returns an empty array for no records' do
    expect(harness.over_max_rows([])).to eq([])
    expect(harness.over_max_rows(nil)).to eq([])
  end

  it 'lists un-noted records under the plain header, most valuable first' do
    records = [
      { item: 'a small gem', value: 100, raw: '100', stowed: nil },
      { item: 'a large gem', value: 500, raw: '500', stowed: nil }
    ]

    rows = harness.over_max_rows(records)

    expect(rows).to include(['A Large Gem', '   500'])
    expect(rows.index(['A Large Gem', '   500'])).to be < rows.index(['A Small Gem', '   100'])
  end

  it 'gives each distinct note its own subheading, not a shared one' do
    records = [
      { item: 'a heavy diamond', value: 900_000, raw: '900,000', stowed: nil, note: 'gemshop refused, pawn appraisal' },
      { item: 'a plain velvet headband', value: 200, raw: '200', stowed: nil, note: 'gemshop declined (not jewelry), over pawnshop limit' }
    ]

    rows = harness.over_max_rows(records)

    expect(rows).to include(['Gemshop refused, pawn appraisals:', ''])
    expect(rows).to include(['Gemshop declined (not jewelry), over pawnshop limit:', ''])
    expect(rows).to include(['A Heavy Diamond', '   900,000'])
    expect(rows).to include(['A Plain Velvet Headband', '   200'])
  end

  it 'falls back to a capitalized version of the note text for an unmapped note' do
    records = [{ item: 'a mystery item', value: 10, raw: '10', stowed: nil, note: 'some future refusal reason' }]

    rows = harness.over_max_rows(records)

    expect(rows).to include(['Some future refusal reason:', ''])
  end
end

# Minimal stand-ins for the Lich/ELoot state ELoot.shop_unavailable_in_town? reads.
# Defined at file scope rather than inside the describe block (rubocop's
# Lint/ConstantDefinitionInBlock) and namespaced so they cannot collide with any other
# spec's stubs in the same rspec process -- see spec_helper.rb on why a top-level stub
# of a real Lich constant would be unsafe here.
module ShopGuardHarness
  # Hinterwilds/Coldriver Village town room uid, as tagged in the Gemstone map data.
  HINTERWILDS_UID = 7503205
  # Icemule Trace town room uid, standing in for "any normal town with a pawnshop".
  ICEMULE_UID = 2300

  # Shops the Hinterwilds does not have.
  MISSING_SHOPS = %w[pawnshop collectibles collectible consignment chronomage].freeze
  # Shops it does have, which must never be skipped.
  PRESENT_SHOPS = %w[gemshop furrier locksmith].freeze

  class FakeRoom
    attr_reader :uid

    def initialize(uid)
      @uid = [uid]
    end
  end

  # Stands in for Room.current.find_nearest_by_tag("town") -> id, then Room[id].uid.first
  module Room
    class << self
      attr_accessor :town_id, :rooms

      def current
        self
      end

      def find_nearest_by_tag(tag)
        tag == 'town' ? town_id : nil
      end

      def [](id)
        rooms[id]
      end
    end
    self.rooms = {}
  end

  module ELoot
    class << self
      attr_accessor :data
    end

    Settings = Struct.new(:settings)
  end
end

# RSpec for ELoot.shop_unavailable_in_town? -- the guard that keeps a sell run from
# leaving the Hinterwilds (Coldriver Village) to reach a shop the town does not have.
#
# Background: the Hinterwilds has only a gemshop, a furrier and the locksmith pool. Its
# main sell trip (Sell.go_sell) always skipped pawnshop/collectibles/consignment/
# chronomage there, but the pawnshop retries added in v2.11.7 did their own
# find_nearest_by_tag("pawnshop") lookup -- which is map-wide, not town-scoped -- and so
# walked the character all the way to Icemule Trace. This predicate is the single shared
# guard every shop-routing path now goes through.
#
# As with the specs above, the real method is extracted from eloot.lic rather than copied,
# so it cannot drift from the shipped code.
RSpec.describe 'ELoot.shop_unavailable_in_town?' do
  let(:guard) do
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    source = File.read(path)
    body = extract_lic_method(source, 'shop_unavailable_in_town?', source_path: path)
    # The predicate reads the HINTERWILDS_TOWN_UID constant defined alongside it in
    # eloot.lic; mirror it from the source so this spec fails loudly if that constant is
    # renamed or its value changed, rather than passing against a stale hardcoded number.
    uid = extract_from_source(source, /HINTERWILDS_TOWN_UID \|\|= \d+/, label: 'HINTERWILDS_TOWN_UID', source_path: path)

    mod = Module.new
    mod.const_set(:Room, ShopGuardHarness::Room)
    mod.const_set(:ELoot, ShopGuardHarness::ELoot)
    mod.module_eval(uid)
    mod.module_eval(body)
    mod
  end

  # Places the character in a town and sets the "Sell in FWI" travel-to-sell opt-in.
  def in_town(uid, sell_fwi: false)
    ShopGuardHarness::Room.town_id = uid
    ShopGuardHarness::Room.rooms = { uid => ShopGuardHarness::FakeRoom.new(uid) }
    ShopGuardHarness::ELoot.data = ShopGuardHarness::ELoot::Settings.new({ sell_fwi: sell_fwi })
  end

  context 'in the Hinterwilds (Coldriver Village)' do
    before { in_town(ShopGuardHarness::HINTERWILDS_UID) }

    ShopGuardHarness::MISSING_SHOPS.each do |shop|
      it "skips #{shop}, which the town does not have" do
        expect(guard.shop_unavailable_in_town?(shop)).to be true
      end
    end

    ShopGuardHarness::PRESENT_SHOPS.each do |shop|
      it "still routes to #{shop}, which the town does have" do
        expect(guard.shop_unavailable_in_town?(shop)).to be false
      end
    end

    it 'honours the Sell in FWI opt-in and allows the trip' do
      in_town(ShopGuardHarness::HINTERWILDS_UID, sell_fwi: true)

      expect(guard.shop_unavailable_in_town?('pawnshop')).to be false
    end
  end

  context 'in a town that has a pawnshop' do
    before { in_town(ShopGuardHarness::ICEMULE_UID) }

    (ShopGuardHarness::MISSING_SHOPS + ShopGuardHarness::PRESENT_SHOPS).each do |shop|
      it "routes to #{shop} normally" do
        expect(guard.shop_unavailable_in_town?(shop)).to be false
      end
    end
  end

  context 'when no town can be found (unmapped area)' do
    before do
      ShopGuardHarness::Room.town_id = nil
      ShopGuardHarness::Room.rooms = {}
      ShopGuardHarness::ELoot.data = ShopGuardHarness::ELoot::Settings.new({ sell_fwi: false })
    end

    it 'does not skip the shop, leaving the callers\' existing nil-room handling to decide' do
      expect(guard.shop_unavailable_in_town?('pawnshop')).to be false
    end
  end

  context 'argument handling' do
    before { in_town(ShopGuardHarness::HINTERWILDS_UID) }

    it 'accepts a symbol shop name' do
      expect(guard.shop_unavailable_in_town?(:pawnshop)).to be true
    end

    it 'returns false for nil rather than raising' do
      expect(guard.shop_unavailable_in_town?(nil)).to be false
    end
  end
end

# ELoot.nearest_shop folds the town guard into the shop lookup itself, so a sell path
# gets the Hinterwilds skip by construction rather than having to remember a separate
# check. Verified here against the real method body, with find_nearest_by_tag stubbed,
# since its whole contract is "nil means don't go".
RSpec.describe 'ELoot.nearest_shop' do
  let(:lookup) do
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    source = File.read(path)
    body = extract_lic_method(source, 'nearest_shop', source_path: path)

    mod = Module.new
    mod.module_eval(body)
    mod
  end

  # Stubs the guard and the underlying map lookup independently.
  def with(unavailable:, found: 'pawnshop-room')
    mod = lookup
    eloot = Module.new
    eloot.define_singleton_method(:shop_unavailable_in_town?) { |_shop| unavailable }
    room = Module.new
    current = Module.new
    current.define_singleton_method(:find_nearest_by_tag) { |_shop| found }
    room.define_singleton_method(:current) { current }
    mod.const_set(:ELoot, eloot) unless mod.const_defined?(:ELoot, false)
    mod.const_set(:Room, room) unless mod.const_defined?(:Room, false)
    mod
  end

  it 'returns the nearest room when the town has the shop' do
    expect(with(unavailable: false).nearest_shop('pawnshop')).to eq('pawnshop-room')
  end

  it 'returns nil when the town has not got the shop, without consulting the map' do
    expect(with(unavailable: true).nearest_shop('pawnshop')).to be_nil
  end

  it 'returns nil when the shop is allowed but unreachable' do
    expect(with(unavailable: false, found: nil).nearest_shop('pawnshop')).to be_nil
  end
end

# RSpec for ELoot::Hoard.hoarding_list's single-item filter.
#
# hoarding_list(single) previously matched with an unanchored, unescaped
# `item.name =~ /#{single}/`, a plain substring search. Any reagent/gem whose
# name is a substring of another's (e.g. "ayanad crystal" inside
# "t'ayanad crystal") was incorrectly swept into the other's result, so
# store_items would drag the wrong reagent into an already-labeled jar and the
# game would reject it ("already contains ayanad crystals, so you think
# better of mixing in your t'ayanad crystal"). Exercises the real method body
# with fake containers/data -- hoarding_list's own collaborators (StowList,
# Inventory.open_single_container, ELoot.data) are all easily stubbed.

RSpec.describe 'ELoot::Hoard.hoarding_list' do
  let(:eloot_path) do
    path = [
      File.expand_path('eloot.lic', __dir__), # delivered alongside the spec
      File.expand_path('../eloot.lic', __dir__),
      File.expand_path('../../eloot.lic', __dir__),
      File.expand_path('../scripts/eloot.lic', __dir__),
      File.expand_path('../../../scripts/eloot.lic', __dir__) # spec/scripts/eloot/ -> scripts/
    ].find { |p| File.exist?(p) }
    raise "eloot.lic not found (looked relative to #{__dir__})" unless path

    path
  end

  let(:source) { File.read(eloot_path) }

  let(:method_body) do
    body = source[/^ {4}def self\.hoarding_list\b[\s\S]*?^ {4}end$/]
    raise "hoarding_list could not be extracted from #{eloot_path}" unless body

    body
  end

  let(:item_class) { Struct.new(:name, :type, :id) }
  let(:data_class) { Struct.new(:container_settings, :hoard_type, :settings, :items_to_hoard, :sell_keep_counts) }

  let(:container_items) do
    [
      item_class.new('ayanad crystal', 'reagent', 'id-ayanad'),
      item_class.new("t'ayanad crystal", 'reagent', "id-t'ayanad"),
      item_class.new('essence of water', 'reagent', 'id-essence')
    ]
  end

  let(:harness) do
    items = container_items
    container = Struct.new(:contents).new(items)

    data = data_class.new([:pouch], 'alchemy', { alchemy_horde_use_overflow: false }, nil)

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }

    stow_list = Module.new
    stow_list.define_singleton_method(:stow_list) { { pouch: container } }

    inventory = Module.new
    inventory.define_singleton_method(:open_single_container) { |_c| }

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:StowList, stow_list)
    mod.const_set(:Inventory, inventory)
    mod.module_eval(method_body)
    mod
  end

  before { $sell_ignore = [] }

  it "does not confuse a reagent name that is a substring of another's (ayanad crystal / t'ayanad crystal)" do
    expect(harness.hoarding_list('ayanad crystal').map(&:name)).to eq(['ayanad crystal'])
  end

  it "still finds the longer name on its own, not swept up by the shorter one" do
    expect(harness.hoarding_list("t'ayanad crystal").map(&:name)).to eq(["t'ayanad crystal"])
  end

  it 'still matches by exact name as before for reagents with no overlap' do
    expect(harness.hoarding_list('essence of water').map(&:name)).to eq(['essence of water'])
  end
end

# Companion to the spec above: proves the anchored match doesn't regress the actual
# purpose of hoarding_list(single) -- gathering every physical copy of one exact
# gem/reagent name scattered across the configured hoard containers (backpack, mantle,
# overflow, ...) before jarring them together in one trip. Anchoring only narrows what
# matches (an exact match under the old unanchored /#{single}/ is still an exact match
# under /\A#{single}\z/), so duplicates of the same name across containers, and the gem
# code path specifically (not just alchemy/reagent), both still work.
RSpec.describe 'ELoot::Hoard.hoarding_list (duplicate-grouping, gem type)' do
  let(:eloot_path) do
    path = [
      File.expand_path('eloot.lic', __dir__),
      File.expand_path('../eloot.lic', __dir__),
      File.expand_path('../../eloot.lic', __dir__),
      File.expand_path('../scripts/eloot.lic', __dir__),
      File.expand_path('../../../scripts/eloot.lic', __dir__) # spec/scripts/eloot/ -> scripts/
    ].find { |p| File.exist?(p) }
    raise "eloot.lic not found (looked relative to #{__dir__})" unless path

    path
  end

  let(:source) { File.read(eloot_path) }

  let(:method_body) do
    body = source[/^ {4}def self\.hoarding_list\b[\s\S]*?^ {4}end$/]
    raise "hoarding_list could not be extracted from #{eloot_path}" unless body

    body
  end

  let(:item_class) { Struct.new(:name, :type, :id) }
  let(:data_class) { Struct.new(:container_settings, :hoard_type, :settings, :items_to_hoard, :sell_keep_counts) }

  let(:harness) do
    # Two containers, each holding its own "fire opal" -- the scenario hoarding_list(single)
    # exists for: find every copy of the same exact gem name, wherever it's stashed.
    backpack = Struct.new(:contents).new([item_class.new('fire opal', 'gem', 'id-opal-1')])
    mantle = Struct.new(:contents).new([item_class.new('fire opal', 'gem', 'id-opal-2')])

    data = data_class.new(%i[backpack mantle], 'gem', { gem_horde_use_overflow: false }, nil)

    eloot = Module.new
    eloot.define_singleton_method(:data) { data }

    stow_list = Module.new
    stow_list.define_singleton_method(:stow_list) { { backpack: backpack, mantle: mantle } }

    inventory = Module.new
    inventory.define_singleton_method(:open_single_container) { |_c| }

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:StowList, stow_list)
    mod.const_set(:Inventory, inventory)
    mod.module_eval(method_body)
    mod
  end

  before { $sell_ignore = [] }

  it 'still gathers every copy of the exact same gem name across different containers' do
    expect(harness.hoarding_list('fire opal').map(&:id)).to contain_exactly('id-opal-1', 'id-opal-2')
  end
end

# RSpec for the locker selection and entry helpers behind ELoot::Hoard.go2_locker.
#
# Fixtures mirror the real GS mapdb: town-tagged rooms carry a prefixed location
# ("the town of Wehnimer's Landing", id 228) while the CHE locker rooms in that town use the
# bare name, and ~600 rooms have a `false` location. Room#dijkstra is stubbed the way
# lich-5's really behaves: given an Array destination it stops at the first one reached, so
# the stub refuses an Array argument.
RSpec.describe 'ELoot::Hoard locker selection and entry' do
  let(:room_class) do
    Struct.new(:id, :location, :tags, :town) do
      def find_nearest_by_tag(_tag) = town
    end
  end

  def room(id, location, town, *tags)
    room_class.new(id, location, tags, town)
  end

  let(:source) { File.read(find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))) }
  let(:path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }

  def extract(*names)
    names.map { |name| extract_lic_method(source, name, source_path: path) }
  end

  let(:log) { { msgs: [], go2: [], moves: [], sleeps: [], commands: [] } }
  let(:info_lines) { [] }
  let(:current) { Struct.new(:id, :distances, :previous).new(0, {}, {}) }
  let(:rooms_by_id) { {} }

  let(:harness) do
    log = self.log
    current = self.current

    eloot = Module.new
    eloot.define_singleton_method(:msg) { |text: '', **| log[:msgs] << text }
    eloot.define_singleton_method(:go2) { |place| log[:go2] << place; current.id = place if place.is_a?(Integer) }
    eloot.define_singleton_method(:wait_rt) {}
    info_lines = self.info_lines
    eloot.define_singleton_method(:get_command) { |cmd, _regex, **| log[:commands] << cmd; info_lines }
    eloot.module_eval(extract_lic_method(source, 'fwi?', source_path: path))

    room_const = Module.new
    room_const.define_singleton_method(:current) do
      current.define_singleton_method(:dijkstra) do |dest = nil|
        raise ArgumentError, 'dijkstra must not be given a destination list' if dest.is_a?(Array)

        [previous, distances]
      end
      current
    end
    rooms_by_id = self.rooms_by_id
    room_const.define_singleton_method(:[]) { |id| rooms_by_id[id] }

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:Room, room_const)
    mod.const_set(:Hoard, mod)
    mod.const_set(:LOCKER_MAX_PASSES, 6)
    mod.const_set(:LOCKER_PASS_WAIT, 10)
    mod.const_set(:LOCKER_ELSEWHERE, eval(source[%r{LOCKER_ELSEWHERE = (/.*?/i)}, 1])) # the shipped pattern, not a copy
    mod.const_set(:LOCKER_INFO, eval(source[%r{LOCKER_INFO = (/.*?/i)}, 1]))
    extract('che_locker_rooms', 'town_name', 'che_town_id_for', 'locker_info_town', 'lines_since', 'locker_elsewhere?', 'nearest_first', 'booth_room?', 'approach_step', 'take_step', 'enter_locker', 'enter_any_locker').each { |body| mod.module_eval(body) }
    mod.define_singleton_method(:respond) { |*| }
    mod.define_singleton_method(:sleep) { |secs| log[:sleeps] << secs }
    mod.define_singleton_method(:fput) { |*| }
    mod.define_singleton_method(:reget) { |*| ["You'll have to wait, Kimsy is presently using that locker booth."] }
    mod.define_singleton_method(:in_locker_room?) { false }
    mod.define_singleton_method(:locker_way_in) { 'go opening' }
    mod
  end

  describe 'che_locker_rooms' do
    let(:rooms) do
      [
        room(1, false, nil),
        room(10, "Wehnimer's Landing", 228, 'meta:che:paupers:locker'),
        room(11, "Wehnimer's Landing", 228, 'meta:che:paupers:locker'),
        room(12, "Wehnimer's Landing", 228, 'meta:che:paupers:entrance_locker'),
        room(13, "Wehnimer's Landing", 228, 'meta:che:silvergate_inn:locker'),
        room(20, 'Solhaven', 1438, 'meta:che:paupers:locker'),
        room(30, "Ta'Vaalor", 3519, 'meta:che:paupers:entrance_locker'),
        room(40, 'Mist Harbor', 3668, 'meta:che:paupers:locker')
      ]
    end

    it 'finds the house lockers when the town room and locker rooms use different location strings' do
      expect(harness.che_locker_rooms(rooms, 'paupers', 228).map(&:id)).to eq([10, 11])
      expect(harness.che_locker_rooms(rooms, 'paupers', 1438).map(&:id)).to eq([20])
    end

    it 'does not choke on rooms whose location is false' do
      expect { harness.che_locker_rooms(rooms, 'paupers', 228) }.not_to raise_error
    end

    it 'ignores other houses' do
      expect(harness.che_locker_rooms(rooms, 'silvergate_inn', 228).map(&:id)).to eq([13])
    end

    it 'falls back to entrance rooms when no locker room is mapped in the town' do
      expect(harness.che_locker_rooms(rooms, 'paupers', 3519).map(&:id)).to eq([30])
    end

    it 'finds the Mist Harbor lockers from the Isle of Four Winds town room' do
      expect(harness.che_locker_rooms(rooms, 'paupers', 3668).map(&:id)).to eq([40])
    end

    it 'returns nothing for no CHE, or a house with no lockers in town' do
      expect(harness.che_locker_rooms(rooms, 'none', 228)).to eq([])
      expect(harness.che_locker_rooms(rooms, nil, 228)).to eq([])
      expect(harness.che_locker_rooms(rooms, 'sovyn', 228)).to eq([])
    end
  end

  describe 'che_town_id_for (where a non-premium house member\'s single locker is)' do
    let(:rooms) do
      [
        room(1, false, nil),
        room(28_000, "Kraken's Fall", 28_813, 'meta:che:paupers:locker'),
        room(27_907, 'the town of Kharam-Dzu', 1932, 'meta:che:paupers:locker'),
        room(35_000, 'Icemule Trace', 2300, 'meta:che:silvergate_inn:locker'),
        room(29_000, 'Solhaven', 1438, 'meta:che:paupers:entrance_annex')
      ]
    end

    it 'finds the town room for the town LOCKER INFO names' do
      expect(harness.che_town_id_for(rooms, 'paupers', "Kraken's Fall")).to eq(28_813)
    end

    it 'treats "the town of X" and "X" as the same place, whichever side carries the prefix' do
      expect(harness.che_town_id_for(rooms, 'paupers', 'the town of Kharam-Dzu')).to eq(1932)
      expect(harness.che_town_id_for(rooms, 'paupers', 'Kharam-Dzu')).to eq(1932)
      expect(harness.che_town_id_for(rooms, 'paupers', "the town of Kraken's Fall")).to eq(28_813)
    end

    it 'is case-insensitive and only looks at the character\'s own house' do
      expect(harness.che_town_id_for(rooms, 'paupers', 'KRAKEN\'S FALL')).to eq(28_813)
      expect(harness.che_town_id_for(rooms, 'paupers', 'Icemule Trace')).to be_nil
    end

    it 'knows the game and map names that differ (Teras Isle / Kharam-Dzu, Isle of Four Winds / Mist Harbor)' do
      mist = room(16_308, 'Mist Harbor', 3668, 'meta:che:paupers:locker')
      expect(harness.che_town_id_for(rooms, 'paupers', 'the town of Teras Isle')).to eq(1932)
      expect(harness.che_town_id_for(rooms + [mist], 'paupers', 'the Isle of Four Winds')).to eq(3668)
    end

    it 'finds the Ta\'Illistim lockers the map files under "the Lost Home"' do
      lost = room(27_908, 'the Lost Home', 188, 'meta:che:paupers:locker')
      expect(harness.che_town_id_for(rooms + [lost], 'paupers', "Ta'Illistim")).to eq(188)
      expect(harness.che_town_id_for(rooms + [lost], 'paupers', 'the Lost Home')).to eq(188)
    end

    it 'is nil when the house has no lockers there, no CHE, or no town' do
      expect(harness.che_town_id_for(rooms, 'paupers', 'Solhaven')).to be_nil
      expect(harness.che_town_id_for(rooms, 'none', "Kraken's Fall")).to be_nil
      expect(harness.che_town_id_for(rooms, 'paupers', nil)).to be_nil
    end
  end

  describe 'locker_info_town' do
    it 'reads the town from LOCKER INFO once and remembers it' do
      info_lines.replace(['<prompt>', "Your locker is currently located in the town of Kraken's Fall."])
      expect(harness.locker_info_town).to eq("the town of Kraken's Fall")
      expect(harness.locker_info_town).to eq("the town of Kraken's Fall")
      expect(log[:commands]).to eq(['locker info'])
    end

    it 'is nil when the reply has no locker location, and does not ask again' do
      info_lines.replace(['<prompt>'])
      expect(harness.locker_info_town).to be_nil
      expect(harness.locker_info_town).to be_nil
      expect(log[:commands]).to eq(['locker info'])
    end
  end

  describe 'lines_since' do
    it 'returns only the lines that arrived after the first snapshot' do
      expect(harness.lines_since(%w[a b c], %w[b c d e])).to eq(%w[d e])
    end

    it 'returns everything when nothing overlaps' do
      expect(harness.lines_since(%w[a b], %w[x y])).to eq(%w[x y])
    end

    it 'returns nothing when no new lines arrived' do
      expect(harness.lines_since(%w[a b], %w[a b])).to eq([])
      expect(harness.lines_since([], [])).to eq([])
    end
  end

  describe 'a locker that is not in this town' do
    let(:lockers) { [room(1, 'x', 228), room(2, 'x', 228)] }

    before { current.distances = { 0 => 0, 1 => 1, 2 => 2 } }

    let(:elsewhere) { "You can't do that because your locker isn't here!" }

    # reget is called once before the step and once after it
    def reget_sequence(*snapshots)
      calls = 0
      harness.define_singleton_method(:reget) { |*| snapshots[[calls, snapshots.length - 1].min].tap { calls += 1 } }
    end

    it 'stops after the first attempt instead of trying every locker and every pass' do
      moves = log[:moves]
      cur = current
      harness.define_singleton_method(:move) { |_way| moves << cur.id; nil }
      reget_sequence([], [elsewhere])

      expect(harness.enter_any_locker(lockers)).to be false
      expect(moves.length).to eq(1)
      expect(log[:sleeps]).to be_empty
      expect(harness.locker_elsewhere?).to be true
      expect(log[:msgs].grep(/locker isn't in this town/)).not_to be_empty
    end

    it 'ignores the same message left over in the buffer from an earlier run' do
      harness.define_singleton_method(:move) { |_way| nil }
      reget_sequence([elsewhere], [elsewhere]) # nothing new arrived

      expect(harness.enter_any_locker(lockers)).to be false
      expect(harness.locker_elsewhere?).to be false
      expect(log[:sleeps].length).to eq(5) # ordinary busy handling: all six passes
    end

    it 'does not carry the flag into the next visit' do
      harness.define_singleton_method(:move) { |_way| nil }
      reget_sequence([], [elsewhere])
      harness.enter_any_locker(lockers)

      harness.define_singleton_method(:move) { |_way| true }
      expect(harness.enter_any_locker(lockers)).to be true
      expect(harness.locker_elsewhere?).to be false
    end
  end

  describe 'fwi?' do
    it 'does not raise for a room whose location is false' do
      expect(harness::ELoot.fwi?(room(1, false, nil))).to be_nil
      expect(harness::ELoot.fwi?(room(2, 'Mist Harbor', nil))).to be_truthy
    end
  end

  describe 'nearest_first' do
    let(:lockers) { [room(10, 'x', 228), room(11, 'x', 228), room(12, 'x', 228)] }

    it 'orders every reachable locker by path length, not just the closest' do
      current.distances = { 10 => 9, 11 => 2, 12 => 5 }
      expect(harness.nearest_first(lockers).map(&:id)).to eq([11, 12, 10])
    end

    it 'keeps the room we are standing in first without dropping the others' do
      current.distances = { 10 => 0, 11 => 3, 12 => 7 }
      expect(harness.nearest_first(lockers).map(&:id)).to eq([10, 11, 12])
    end

    it 'drops lockers that cannot be reached' do
      current.distances = { 10 => 4 }
      expect(harness.nearest_first(lockers).map(&:id)).to eq([10])
    end

    it 'returns an empty list untouched' do
      expect(harness.nearest_first([])).to eq([])
    end
  end

  describe 'enter_locker for a booth room picked from the map tags' do
    # Mist Harbor's Twilight Hall annex: booth 17580 is only reachable by "go scarlet curtain" from 17579
    let(:booth) { room(17580, 'Mist Harbor', 3668, 'meta:che:twilight_hall:locker') }
    let(:lobby_class) { Struct.new(:wayto) }

    before do
      rooms_by_id[17579] = lobby_class.new({ '17580' => 'go scarlet curtain' })
      current.previous = { 17580 => 17579 }
    end

    it 'goes to the room outside the booth, not the booth, and takes the last step itself' do
      steps = []
      harness.define_singleton_method(:move) { |way| steps << way; nil }
      expect(harness.enter_locker(booth)).to be false
      expect(log[:go2]).to eq([17579])
      expect(steps).to eq(['go scarlet curtain'])
      expect(log[:msgs].grep(/Locker at room #17580 is in use/)).not_to be_empty
    end

    it 'still takes the step when the room outside mentions a locker or counter object' do
      steps = []
      harness.define_singleton_method(:in_locker_room?) { true }
      harness.define_singleton_method(:move) { |way| steps << way; true }
      expect(harness.enter_locker(booth)).to be true
      expect(steps).to eq(['go scarlet curtain'])
    end

    it 'is done without a move when we are already standing in the booth' do
      steps = []
      cur = current
      cur.id = 17580
      harness.define_singleton_method(:move) { |way| steps << way; true }
      harness::ELoot.define_singleton_method(:go2) { |_place| }
      current.previous = { 17580 => 17579 }
      expect(harness.enter_locker(booth)).to be true
      expect(steps).to be_empty
    end

    it 'is in once the step goes through' do
      harness.define_singleton_method(:move) { |_way| true }
      expect(harness.enter_locker(booth)).to be true
    end

    it 'does not send a move if the trip to the entrance did not get us there' do
      steps = []
      harness.define_singleton_method(:move) { |way| steps << way; true }
      eloot = harness::ELoot
      eloot.define_singleton_method(:go2) { |_place| } # travel failed, still at room 0
      expect(harness.enter_locker(booth)).to be false
      expect(steps).to be_empty
    end

    it 'runs a scripted move and checks where we ended up' do
      cur = current
      rooms_by_id[17579] = lobby_class.new({ '17580' => -> { cur.id = 17580 } })
      expect(harness.enter_locker(booth)).to be true
    end

    it 'falls back to plain go2 plus the opening when there is no single last step' do
      current.previous = {}
      harness.define_singleton_method(:move) { |_way| true }
      expect(harness.enter_locker(booth)).to be true
      expect(log[:go2]).to eq([17580])
    end

    it 'keeps using go2 for the room outside a public locker' do
      outside = room(389, "Wehnimer's Landing", 228, 'publiclockers')
      harness.define_singleton_method(:move) { |_way| nil }
      expect(harness.enter_locker(outside)).to be false
      expect(log[:go2]).to eq([389])
    end
  end

  describe 'enter_any_locker' do
    let(:lockers) { [room(1, 'x', 228), room(2, 'x', 228)] }

    before { current.distances = { 0 => 0, 1 => 1, 2 => 2 } }

    def busy_until(free_room)
      cur = current
      moves = log[:moves]
      harness.define_singleton_method(:move) do |_way|
        moves << cur.id
        cur.id == free_room ? true : nil
      end
    end

    it 'goes to the next locker when the first is in use' do
      busy_until(2)
      expect(harness.enter_any_locker(lockers)).to be true
      expect(log[:go2]).to eq([1, 2])
      expect(log[:msgs].grep(/Locker at room #1 is in use/)).not_to be_empty
    end

    it 'tries every locker on every pass, even from a stale "in use" line in the buffer' do
      busy_until(nil)
      expect(harness.enter_any_locker(lockers)).to be false
      expect(log[:moves].length).to eq(2 * 6)
    end

    it 'waits between passes and gives up after six' do
      busy_until(nil)
      harness.enter_any_locker(lockers)
      expect(log[:sleeps]).to eq([10] * 5)
    end

    it 'succeeds on a later pass once a booth frees up' do
      attempts = 0
      harness.define_singleton_method(:move) { |_way| (attempts += 1) > 5 ? true : nil }
      expect(harness.enter_any_locker(lockers)).to be true
      expect(log[:sleeps]).to eq([10, 10])
    end

    it 'skips a room with no way in and carries on' do
      cur = current
      harness.define_singleton_method(:locker_way_in) { cur.id == 1 ? nil : 'go opening' }
      harness.define_singleton_method(:move) { |_way| true }
      expect(harness.enter_any_locker(lockers)).to be true
      expect(log[:msgs].grep(/No way into the locker from room #1/)).not_to be_empty
    end
  end
end

# RSpec for ELoot::Hoard.filter_inventory (;eloot list <type> <filter>).
RSpec.describe 'ELoot::Hoard.filter_inventory' do
  let(:harness) do
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    mod = Module.new
    mod.module_eval(extract_lic_method(File.read(path), 'filter_inventory', source_path: path))
    mod
  end

  let(:entries) do
    [
      { item: 'uncut diamond', count: 3, full: false },
      { item: 'small uncut diamond', count: 1, full: false },
      { item: 'blue diamond', count: 2, full: true },
      { item: 'uncut blue diamond', count: 1, full: false },
      { item: 'ruby', count: 5, full: false },
      { item: '*** empty jars ***', count: 4, full: '  -' }
    ]
  end

  def names(filter)
    harness.filter_inventory(entries, filter).map { |e| e[:item] }
  end

  it 'returns everything with no filter' do
    expect(names(nil)).to eq(entries.map { |e| e[:item] })
    expect(names('  ')).to eq(entries.map { |e| e[:item] })
  end

  it 'matches every entry containing the word' do
    expect(names('diamond')).to eq(['uncut diamond', 'small uncut diamond', 'blue diamond', 'uncut blue diamond'])
  end

  it 'matches the whole filter as a phrase, not its individual words' do
    expect(names('uncut diamond')).to eq(['uncut diamond', 'small uncut diamond'])
    expect(names('uncut diamond')).not_to include('blue diamond', 'uncut blue diamond')
  end

  it 'does not match when the words are present but not adjacent or in order' do
    expect(names('diamond uncut')).to eq([])
    expect(names('uncut diamond')).not_to include('uncut blue diamond')
  end

  it 'is case-insensitive' do
    expect(names('UnCut DIAMOND')).to eq(['uncut diamond', 'small uncut diamond'])
  end

  it 'ignores extra spacing in the filter or the name' do
    expect(names("  uncut    diamond ")).to eq(['uncut diamond', 'small uncut diamond'])
  end

  it 'returns nothing when no entry matches' do
    expect(names('emerald')).to eq([])
  end
end

# RSpec for the command dispatcher order at the bottom of eloot.lic. The `case` matches the
# whole argument string against unanchored regexes (/raid/, /pool/, ...), so the hoard
# commands, whose free-text list filter can contain any of those words, must be matched first.
RSpec.describe 'eloot command dispatcher' do
  let(:branches) do
    source = File.read(find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)))
    block = source[/^  case Script\.current\.vars\[0\]\n[\s\S]*?^  else\n/]
    raise 'could not find the command dispatcher' unless block

    block.scan(/^  when (.+)$/).flatten.map do |expr|
      expr = expr.sub(/\s+#\s.*\z/, '')
      [expr, eval(expr)] # our own source, literals only
    end
  end

  def first_branch(input)
    branches.find { |_expr, pattern| pattern === input }&.first
  end

  ['list gem diamond', 'list reagent braided rose', 'list gem pool', 'list gem setup', 'list gem options',
   'list gem debug', 'LIST Reagent raid', 'deposit gem', 'reset alchemy'].each do |input|
    it "sends '#{input}' to the hoard branch" do
      expect(first_branch(input)).to start_with('/\\A\\s*(list|deposit|reset)')
    end
  end

  it 'still sends a plain "list" to the settings list' do
    expect(first_branch('list')).to eq("'list'")
  end

  it 'still sends raid to the raid branch' do
    expect(first_branch('raid gem diamond x3')).to eq('/raid/')
  end
end

# RSpec for ELoot::Inventory.single_drag's stun handling: it waits out a stun with
# wait_while instead of the old uncapped, silent raise/rescue/retry loop.
RSpec.describe 'ELoot::Inventory.single_drag while stunned' do
  let(:bag) { Struct.new(:name).new('backpack') }
  let(:item) { Struct.new(:name, :type, :id).new('ruby', 'gem', 'id-ruby') }
  let(:log) { { stored: [], msgs: [], waited: 0 } }

  # Stunned for the first `stunned_checks` calls to stunned?, then clear
  def harness_for(stunned_checks:, store_result: true)
    log = self.log
    state = { checks: stunned_checks }
    bag = self.bag

    eloot = Module.new
    eloot.define_singleton_method(:msg) { |text: '', **| log[:msgs] << text }
    eloot.define_singleton_method(:box_phase) { |_item| }
    eloot.define_singleton_method(:data) { Struct.new(:sacks_full).new({}) }

    stow_list = Module.new
    stow_list.define_singleton_method(:stow_list) { { default: bag } }

    inventory = Module.new
    inventory.define_singleton_method(:single_drag_box) { |_item| false }
    inventory.define_singleton_method(:store_item) do |target, thing|
      raise 'boom' if store_result == :raise

      log[:stored] << [target.name, thing.name]
      store_result
    end

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.const_set(:StowList, stow_list)
    mod.const_set(:Inventory, inventory)
    mod.define_singleton_method(:stunned?) do
      state[:checks] -= 1
      state[:checks] >= 0
    end
    mod.define_singleton_method(:wait_while) do |&block|
      loop do
        break unless block.call

        log[:waited] += 1
      end
    end
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    mod.module_eval(extract_lic_method(File.read(path), 'single_drag', source_path: path))
    mod
  end

  it 'waits for the stun to clear, then stores the item once' do
    harness_for(stunned_checks: 2).single_drag(item)
    expect(log[:waited]).to eq(1)
    expect(log[:stored]).to eq([%w[backpack ruby]])
    expect(log[:msgs].grep(/stunned, waiting/)).not_to be_empty
  end

  it 'does not wait when not stunned' do
    harness_for(stunned_checks: 0).single_drag(item)
    expect(log[:waited]).to eq(0)
    expect(log[:stored]).to eq([%w[backpack ruby]])
  end

  it 'lets an error from store_item through instead of retrying it forever' do
    expect { harness_for(stunned_checks: 0, store_result: :raise).single_drag(item) }.to raise_error('boom')
  end
end

# v2.14.2: after a manual ;unpause, sacks_full still listed every bag as full, so each
# later item skipped them all and paused again without a store attempt. Runs the real
# single_drag; the player frees space while paused (after `frees_after` pauses).
RSpec.describe 'ELoot::Inventory.single_drag pause and unpause' do
  let(:bag_class) { Struct.new(:name) }
  let(:item_class) { Struct.new(:name, :type, :id) }
  let(:backpack) { bag_class.new('backpack') }
  let(:ruby) { item_class.new('ruby', 'gem', 'id-ruby') }
  let(:pearl) { item_class.new('pearl', 'gem', 'id-pearl') }
  let(:log) { { stored: [], attempts: [], pauses: 0 } }

  def harness_for(frees_after:, held: [])
    log = self.log
    bag = backpack
    space = [false]
    data = Struct.new(:sacks_full).new({ 'last cleared' => ['earlier', 1, 'start'] })

    eloot = Module.new
    eloot.define_singleton_method(:msg) { |**| nil }
    eloot.define_singleton_method(:box_phase) { |_item| nil }
    eloot.define_singleton_method(:data) { data }
    eloot.define_singleton_method(:refuse_room_operation!) { |_reason| nil }
    eloot.define_singleton_method(:reset_disk_full) { nil }
    eloot.define_singleton_method(:in_hand?) { |item| held.include?(item) }

    stow_list = Module.new
    stow_list.define_singleton_method(:stow_list) { { default: bag } }

    room = Module.new
    current_room = Struct.new(:id, :tags).new(2400, ['town'])
    room.define_singleton_method(:current) { current_room }

    game_obj = Module.new
    empty = item_class.new('Empty', nil, nil)
    game_obj.define_singleton_method(:right_hand) { empty }
    game_obj.define_singleton_method(:left_hand) { empty }

    script = Module.new
    current_script = Object.new
    current_script.define_singleton_method(:name) { 'eloot' }
    current_script.define_singleton_method(:vars) { ['sell'] }
    current_script.define_singleton_method(:pause) do
      log[:pauses] += 1
      space[0] = true if log[:pauses] >= frees_after
    end
    script.define_singleton_method(:current) { current_script }

    # Mirrors store_item: a "won't fit" marks the bag full in sacks_full.
    mod = Module.new
    mod.define_singleton_method(:single_drag_box) { |_item| false }
    mod.define_singleton_method(:store_item) do |target, thing|
      log[:attempts] << thing.name
      unless space[0]
        data.sacks_full[target.name] = ['now', 2400, thing.name]
        next false
      end

      held.delete(thing)
      log[:stored] << thing.name
      true
    end
    mod.define_singleton_method(:stunned?) { false }
    mod.const_set(:ELoot, eloot)
    mod.const_set(:StowList, stow_list)
    mod.const_set(:Room, room)
    mod.const_set(:GameObj, game_obj)
    mod.const_set(:Script, script)
    mod.const_set(:Inventory, mod)
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    mod.module_eval(extract_lic_method(File.read(path), 'single_drag', source_path: path))
    [mod, data]
  end

  it 'retries the item after the unpause, then stores the next item without pausing' do
    inventory, data = harness_for(frees_after: 1, held: [ruby, pearl])

    inventory.single_drag(ruby)
    inventory.single_drag(pearl)

    expect(log[:pauses]).to eq(1)
    expect(log[:stored]).to eq(%w[ruby pearl])
    expect(data.sacks_full['last cleared'].last).to eq('unpause')
  end

  it 'pauses once per unpause while containers stay full, and stops once space appears' do
    inventory, = harness_for(frees_after: 2, held: [ruby])

    inventory.single_drag(ruby)

    expect(log[:pauses]).to eq(2)
    expect(log[:stored]).to eq(%w[ruby])
  end

  it 'does not retry an item the player already put away' do
    inventory, = harness_for(frees_after: 1, held: [])

    inventory.single_drag(ruby)

    expect(log[:attempts]).to eq(%w[ruby])
  end

  it 'never pauses with on_full: :signal' do
    inventory, = harness_for(frees_after: 1, held: [ruby])

    expect(inventory.single_drag(ruby, on_full: :signal)).to eq(:full)
    expect(log[:pauses]).to eq(0)
  end
end

RSpec.describe 'ELoot loot_stance' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }
  let(:sent) { [] }

  let(:eloot) do
    recorder = sent
    mod = Module.new
    mod.const_set(:ELoot, mod)
    mod.const_set(:Stance, Module.new do
      const_set(:NAMES, %w[offensive advance forward neutral guarded defensive].freeze)
      define_singleton_method(:change) { |s| recorder << s }
    end)
    mod.const_set(:Effects, Module.new do
      const_set(:Debuffs, Module.new { define_singleton_method(:active?) { |_| false } })
    end)
    mod.define_singleton_method(:msg) { |**_| nil }
    mod.define_singleton_method(:seed_missing_defaults) { |_| false }
    mod.define_singleton_method(:save_profile) { nil }
    mod.module_eval(extract_lic_method(source, 'change_stance', source_path: eloot_path))
    mod.module_eval(extract_lic_method(source, 'migrate_overflow_settings', source_path: eloot_path))
    mod
  end

  it 'changes to the chosen stance' do
    eloot.change_stance('guarded')
    expect(sent).to eq(['guarded'])
  end

  it 'leaves stance alone for none or a missing setting' do
    eloot.change_stance('none')
    eloot.change_stance(nil)
    expect(sent).to be_empty
  end

  it 'migrates loot_defensive on to defensive and off to none' do
    on = { loot_defensive: true }
    off = { loot_defensive: false, loot_stance: 'none' }
    eloot.migrate_overflow_settings(on)
    eloot.migrate_overflow_settings(off)
    expect(on).to eq(loot_stance: 'defensive')
    expect(off).to eq(loot_stance: 'none')
  end
end

RSpec.describe 'ELoot::Inventory.store_item into a container with stale contents' do
  let(:item) { Struct.new(:id, :name).new('837915005', 'sturdy fel chest') }
  let(:bag) { Struct.new(:id, :name, :contents).new('834445867', 'Beelz disk', []) }
  let(:sent) { [] }

  # Disks get no contents pushes from the game, so bag.contents only changes on `look in`
  def store(look_finds_item:, in_hand: false)
    sent = self.sent
    bag = self.bag
    item = self.item

    eloot = Module.new
    eloot.define_singleton_method(:msg) { |**| }
    eloot.define_singleton_method(:in_hand?) { |_| in_hand }
    eloot.define_singleton_method(:data) { Struct.new(:put_regex, :look_regex, :sacks_full).new(/x/, /x/, {}) }
    eloot.define_singleton_method(:get_command) do |cmd, _regex, **|
      sent << cmd
      bag.contents = [item] if cmd.start_with?('look in') && look_finds_item
      ["You put a #{item.name} in the #{bag.name}."]
    end

    mod = Module.new
    mod.const_set(:ELoot, eloot)
    mod.define_singleton_method(:sleep) { |_| }
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    mod.module_eval(extract_lic_method(File.read(path), 'store_item', source_path: path))
    mod.store_item(bag, item)
  end

  it 'refreshes the container once and succeeds without re-dragging' do
    expect(store(look_finds_item: true)).to be true
    expect(sent).to eq(['_drag #837915005 #834445867', 'look in #834445867'])
  end

  it 'still gives up when the refreshed contents do not have the item' do
    expect(store(look_finds_item: false)).to be false
    expect(sent.grep(/_drag/).size).to eq(5)
  end

  it 'does not refresh while the item is still in hand' do
    expect(store(look_finds_item: true, in_hand: true)).to be false
    expect(sent.grep(/look in/)).to be_empty
  end
end

# RSpec for ELoot::Sell.pool_box_order -- the drop-off order used by locksmith_pool.
# v2.14.2 regression: a box already in hand was handed in on the first container box's
# turn, then "Can't find" when its own turn came.
RSpec.describe 'ELoot::Sell.pool_box_order' do
  let(:order) do
    path = find_lic_source('eloot.lic', from: File.expand_path('..', __dir__))
    body = extract_lic_method(File.read(path), 'pool_box_order', source_path: path)

    Module.new { module_eval(body) }
  end

  let(:obj) { Struct.new(:id, :name, :type) }
  let(:empty) { obj.new(nil, 'Empty', nil) }
  let(:held_trunk) { obj.new('1', 'haon trunk', 'box') }
  let(:sack_trunk) { obj.new('2', 'scarred maoral trunk', 'box') }
  let(:weapon) { obj.new('3', 'drake falchion', 'weapon') }

  it 'puts a box already in hand first' do
    result = order.pool_box_order(held: [empty, held_trunk], found: [sack_trunk], passed: [held_trunk])

    expect(result.map(&:id)).to eq(%w[1 2])
  end

  it 'ignores non-box items in hand' do
    result = order.pool_box_order(held: [weapon, empty], found: [sack_trunk], passed: [])

    expect(result.map(&:id)).to eq(%w[2])
  end

  it 'keeps container boxes ahead of passed-in boxes when nothing is held' do
    result = order.pool_box_order(held: [empty, empty], found: [sack_trunk], passed: [held_trunk])

    expect(result.map(&:id)).to eq(%w[2 1])
  end
end
