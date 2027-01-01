# frozen_string_literal: true

require_relative '../../spec_helper'

RSpec.describe 'eLoot counted sell exclusions' do
  let(:path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(path) }
  let(:item) { Struct.new(:id, :name, :type, :sellable, :contents, :noun) }
  let(:statues) { (1..7).map { |id| item.new(id.to_s, 'a small statue', 'magic', 'pawnshop') } }
  let(:pack) { item.new('100', 'pack', nil, nil, statues.dup) }
  let(:outer_bag) { item.new('101', 'unsold bag', nil, nil, []) }
  let(:hands) { [] }
  let(:looked_in) { [] }
  let(:sold) { [] }
  let(:settings) { { sell_exclude: ['4 small statue'], sell_container: ['default'], sell_loot_types: ['magic'], sell_appraise_types: [] } }
  let(:eloot) { Module.new }
  let(:sell) { Module.new }
  let(:data) do
    eloot.const_get(:Data).allocate.tap do |data|
      data.settings = settings
      data.build_compiled_filters
    end
  end

  before do
    $sell_ignore = []
    stub_const('ELoot', eloot)
    stub_const('Sell', sell)
    stub_const('ReadyList', Module.new)
    stub_const('StowList', Module.new)
    stub_const('GameObj', Module.new)
    stub_const('Inventory', Module.new)
    eloot.module_eval(extract_lic_module(source, 'Data', kind: 'class', source_path: path))
    %w[sell_excluded? counted_sell_excluded?].each do |method|
      eloot.module_eval(extract_lic_method(source, method, source_path: path))
    end
    %w[check_items check_inventory protect_keep_counts known_possessions selling_type? custom_list].each do |method|
      sell.module_eval(extract_lic_method(source, method, source_path: path))
    end

    allow(eloot).to receive(:data).and_return(data)
    allow(eloot).to receive(:msg)
    allow(eloot).to receive(:go2)
    allow(eloot).to receive(:wait_rt)
    allow(eloot).to receive(:shop_unavailable_in_town?).and_return(false)
    allow(sell).to receive(:finish_sell_run)
    allow(sell).to receive(:sell_item) do |object, *_args|
      sold << object.id
      pack.contents.delete(object)
    end
    allow(ReadyList).to receive(:ready_list).and_return({})
    allow(StowList).to receive(:stow_list).and_return({ default: pack })
    allow(GameObj).to receive(:inv).and_return([pack, outer_bag])
    allow(GameObj).to receive(:right_hand) { hands.first }
    allow(GameObj).to receive(:left_hand) { hands.last if hands.length > 1 }
    allow(Inventory).to receive(:open_single_container) { |container| looked_in << container.id }
    allow(Inventory).to receive(:clear_hands)
    allow(Inventory).to receive(:return_hands)
    allow(Inventory).to receive(:free_hands)
    allow(Inventory).to receive(:drag)
  end

  after { $sell_ignore = [] }

  def start_invocation
    # Replay the real invocation boundary without loading the game-dependent entry point.
    eloot.module_eval(source[/^  ELoot\.data\.pool_command = false\n(?:  ELoot\.data\.sell_keep_items = nil\n)?/])
  end

  it 'keeps four across two invocations after two of the original keepers were used' do
    start_invocation
    sell.custom_list('small statue')
    expect(pack.contents.map(&:id)).to eq(%w[1 2 3 4])

    pack.contents.shift(2)
    pack.contents.concat((8..10).map { |id| item.new(id.to_s, 'a small statue', 'magic', 'pawnshop') })
    start_invocation
    sell.custom_list('small statue')

    expect(pack.contents.map(&:id)).to eq(%w[3 4 8 9])
    expect(sold).to eq(%w[5 6 7 10])
    expect($sell_ignore).to be_empty
  end

  it 'releases excess items when a count changes and leaves unrelated ignored IDs alone' do
    $sell_ignore << '7'
    sell.protect_keep_counts(pack.contents)
    expect(data.sell_keep_items.select { |_id, kept| kept }.keys).to eq(%w[1 2 3])

    settings[:sell_exclude] = ['2 small statue']
    data.build_compiled_filters
    sell.protect_keep_counts(pack.contents)

    expect(data.sell_keep_items.select { |_id, kept| kept }.keys).to eq(['1'])
    expect($sell_ignore).to eq(['7'])
  end

  it 'releases previously marked items when the count rule is removed' do
    sell.protect_keep_counts(pack.contents)
    expect(eloot.sell_excluded?(statues.first)).to be(true)
    settings[:sell_exclude].clear
    data.build_compiled_filters

    expect(eloot.sell_excluded?(statues.first)).to be(false)
    expect(sell.check_inventory).to eq(statues)
  end

  it 'can answer an exclusion check before the inventory pass without opening containers' do
    expect(statues.map { |statue| eloot.sell_excluded?(statue) }).to eq([true, true, true, true, false, false, false])
    expect(looked_in).to be_empty
  end

  it 'protects an unchecked candidate after a pass over an unrelated subset' do
    selling_gem = item.new('20', 'an opal', 'gem', 'gemshop')
    sell.protect_keep_counts([selling_gem])

    expect(eloot.sell_excluded?(statues.first)).to be(true)
    expect(looked_in).to be_empty
  end

  it 'does not count previously kept items that have left the visible inventory' do
    sell.protect_keep_counts(pack.contents)
    pack.contents.shift(2)
    sell.protect_keep_counts(pack.contents)

    expect(pack.contents.select { |statue| eloot.sell_excluded?(statue) }.map(&:id)).to eq(%w[3 4 5 6])
  end

  it 'counts a statue in a non-selling bag and another in a held box without double-counting either' do
    outer_bag.contents << pack.contents.pop
    hands << item.new('200', 'held box', 'box', nil, [pack.contents.pop, outer_bag.contents.first])
    sell.custom_list('small statue')

    expect(sold).to eq(%w[3 4 5])
    expect(pack.contents.map(&:id)).to eq(%w[1 2])
  end

  it 'honors plain exclusions alongside counted rules in an explicit list sale' do
    settings[:sell_exclude] << /large statue/
    data.build_compiled_filters
    pack.contents << item.new('11', 'a large statue', 'magic', 'pawnshop')
    sell.custom_list('statue')

    expect(sold).to eq(%w[5 6 7])
    expect(pack.contents.map(&:id)).to eq(%w[1 2 3 4 11])
  end

  it 'uses freshly read disk candidates instead of counting items only present in the old disk cache' do
    settings[:use_disk] = true
    data.disk = item.new('300', 'disk', nil, nil, [item.new('99', 'a small statue')])
    allow(eloot).to receive(:disk_contents).and_return([])

    sell.custom_list('small statue')

    expect(pack.contents.map(&:id)).to eq(%w[1 2 3 4])
  end

  context 'when recovering a held box with full containers at the pool' do
    let(:loot) { Module.new }
    let(:box) { item.new('200', 'a strongbox', 'box', nil, statues.first(3), 'strongbox') }

    before do
      settings[:sell_exclude] = ['2 small statue']
      data.build_compiled_filters
      pack.contents.clear
      hands << box
      loot.module_eval(extract_lic_method(source, 'sell_box_contents', source_path: path))
      stub_const('Room', Module.new)
      allow(Room).to receive(:current).and_return(double(dijkstra: [nil, { 'pawn' => 1 }]))
      allow(Room).to receive(:[]).with('pawn').and_return(double(tags: ['pawnshop']))
      allow(eloot).to receive(:nearest_shop).with('pawnshop').and_return('pawn')
      allow(eloot).to receive(:in_hand?) { |object| hands.include?(object) }
      allow(GameObj).to receive(:left_hand) { hands[1] || item.new }
      allow(Inventory).to receive(:drag) do |object|
        hands << object
        box.contents.delete(object)
      end
      allow(sell).to receive(:appraise) do |object, *_args|
        sold << object.id
        hands.delete(object)
      end
    end

    it 'routes only the excess from the box to a shop' do
      loot.sell_box_contents(box, {})

      expect(sold).to eq(['3'])
      expect(box.contents.map(&:id)).to eq(%w[1 2])
    end

    it 'counts a statue already carried outside the box toward the reserve' do
      pack.contents << box.contents.pop

      loot.sell_box_contents(box, {})

      expect(sold).to eq(['2'])
      expect((box.contents + pack.contents).map(&:id)).to eq(%w[1 3])
    end
  end

  context 'when hoarding gems from a pouch outside the sell containers' do
    let(:hoard) { Module.new }
    let(:diamonds) { (21..26).map { |id| item.new(id.to_s, 'an uncut diamond', 'gem', 'gemshop') } }

    before do
      settings[:sell_exclude] = ['2 uncut diamond']
      settings[:sell_loot_types] = ['gem']
      data.build_compiled_filters
      pack.contents.clear
      outer_bag.contents.replace(diamonds.first(3))
      data.hoard_type = 'gem'
      data.container_settings = [:pouch]
      data.use_hoarding = true
      stub_const('Hoard', hoard)
      stub_const('Room', Module.new)
      allow(Room).to receive(:current).and_return(double(id: 5))
      %w[hoard_items hoarding_list].each do |method|
        hoard.module_eval(extract_lic_method(source, method, source_path: path))
      end
      allow(StowList).to receive(:stow_list).and_return({ default: pack, pouch: outer_bag })
      allow(hoard).to receive(:set_type_vars)
      allow(hoard).to receive(:validate_hoarding_settings).and_return(true)
      allow(hoard).to receive(:need_to_hoard?).and_return(false)
      allow(hoard).to receive(:leave_locker)
    end

    it 'reserves two pouch diamonds and permits a single excess diamond to be hoarded' do
      hoard.hoard_items('gem', true)

      expect(data.items_to_hoard.map(&:id)).to eq(['23'])
      expect(hoard.hoarding_list('an uncut diamond').map(&:id)).to eq(['23'])
    end

    it 'reserves the pouch diamonds when the matching sell-sack diamonds are about to sell' do
      pack.contents.replace(diamonds.last(3))
      sell.protect_keep_counts(sell.check_inventory)
      expect(pack.contents.none? { |diamond| eloot.sell_excluded?(diamond) }).to be(true)

      hoard.hoard_items('gem')

      expect(data.items_to_hoard.map(&:id)).to eq(['23'])
      outer_bag.contents.delete(diamonds[2])
      sell.custom_list('uncut diamond')
      expect(sold).to eq(%w[24 25 26])
      expect(outer_bag.contents.map(&:id)).to eq(%w[21 22])
    end

    it 'counts diamonds in the sell sack as carried when only hoarding' do
      pack.contents.replace(diamonds.last(3))

      hoard.hoard_items('gem', true)

      expect(data.items_to_hoard.map(&:id)).to eq(%w[21 22 23])
    end

    it 'can reserve some of the gems when a plain exclusion also matches them' do
      settings[:sell_exclude] << 'uncut diamond'
      data.build_compiled_filters

      hoard.hoard_items('gem', true)

      expect(data.items_to_hoard.map(&:id)).to eq(['23'])
    end
  end
end
