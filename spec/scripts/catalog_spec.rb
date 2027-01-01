# frozen_string_literal: true

require_relative '../spec_helper'
require 'sequel'
require 'tmpdir'

# Spec for catalog.lic. The whole CatalogDB module is extracted and
# module_eval'd into a Harness namespace (catalog.lic runs its CLI on load and
# needs a live game). Store and Query run against an in-memory SQLite
# database; Scan uses stubbed game replies.
module CatalogSpec
  SOURCE_PATH = find_lic_source('catalog.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)

  # GEM LIST ALL, from the game
  GEM_LIST = [
    '',
    "Gemstone 1: <d cmd='gem unequip 1'>an asymmetrical cerulean jewel</d><pushBold/> (equipped)<popBold/> (greater binding)",
    "    * <d cmd='gem info flareres'>Flare Resonance</d> (Rank 5 of 5)",
    '    * Lost Arcanum',
    '    * Charged Presence',
    '',
    'Gemstone 2: a knapped pale blue jewel (equipped) (greater binding)',
    '    * Stamina Prism (Rank 4 of 5)',
    '    * Blood Boil',
    '',
    'Gemstone 3: a glossy sea blue jewel (equipped) (lesser binding)',
    '    * Twist the Knife (Rank 1 of 5)',
    '    * Infusion of Acid',
    '',
    'Gemstone 4: a triangular mahogany jewel (equipped) (greater binding)',
    '    * Hinterwilds: Warden of the Damned (Rank 1 of 5)',
    "    * Ephemera's Extension (Rank 2 of 5)",
    '',
    'Gemstone 5: a faceted amaranth jewel (equipped) (lesser binding)',
    '    * Binding Shot',
    '    * Ether Flux',
    '',
    'Gemstone 6: a polished indigo jewel (lesser binding)',
    "    * Geomancer's Spite",
    '',
    'Gemstone 7: a glossy snow white jewel (lesser binding)',
    "    * Journey's Beginning"
  ].freeze

  FakeItem = Struct.new(:id, :noun, :name, :long, :flags, :children, :parent_item) do
    def contents = children
    def type = CatalogSpec::Harness::GameObj.new(id, noun, name).type
  end

  module Harness
    DATA_DIR = Dir.tmpdir
    LICH_DIR = Dir.tmpdir
    Settings = {}

    # Lich::Messaging as it behaves for an XML front end
    module Lich
      module Messaging
        def self.xml_encode(msg) = msg.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;')
        def self.msg_format(_type, msg, encode: true) = "<preset id='whisper'>#{encode ? xml_encode(msg) : msg}</preset>"
      end
    end

    # Types the specs need, by noun.
    class GameObj
      TYPES = { 'jar' => 'jar', 'compendium' => 'uncommon', 'orb' => 'magic,uncommon', 'diamond' => 'gem', 'sapphire' => 'gem', 'broadsword' => 'weapon', 'pouch' => 'container' }.freeze

      def initialize(_id, noun, _name)
        @noun = noun
      end

      def type
        TYPES[@noun]
      end
    end

    module_eval(extract_from_source(SOURCE, /^module CatalogDB\n.*?^end\n/m, label: 'CatalogDB', source_path: SOURCE_PATH), SOURCE_PATH)
  end
end

# Lich adds this to Numeric; Output uses it for amounts.
unless 1.respond_to?(:with_commas)
  class Integer
    def with_commas = to_s.reverse.scan(/\d{1,3}/).join(',').reverse
  end
end

RSpec.describe 'catalog' do
  # an exit ends rspec with status 0, so one that no example expects must fail
  around do |example|
    example.run
  rescue SystemExit
    raise 'the script exited'
  end

  let(:catalog) { CatalogSpec::Harness::CatalogDB }
  let(:parse) { catalog::Parse }

  it 'lists every constant it defines for removal on rerun' do
    listed = CatalogSpec::SOURCE.scan(/%i\[([^\]]*)\]\.each \{ \|name\| remove_const/).flatten.flat_map(&:split)
    assigned = CatalogSpec::SOURCE.scan(/^ +([A-Z][A-Za-z_]*) = /).flatten
    expect(assigned - listed).to be_empty
  end

  describe 'Parse' do
    it 'reads TICKET BALANCE' do
      lines = [
        "You take a moment to recall the alternative currencies you've collected...",
        '',
        '         General - 500 tickets.',
        '  Duskruin Arena - 44,068 bloodscrip.',
        '            Reim - 480 ethereal scrip.',
        '       Ebon Gate - 27,374 soul shards.',
        '     Rumor Woods - 21,995 raikhen.'
      ]
      expect(parse.tickets(lines)).to eq([
                                           { source: 'General', currency: 'tickets', amount: 500 },
                                           { source: 'Duskruin Arena', currency: 'bloodscrip', amount: 44_068 },
                                           { source: 'Reim', currency: 'ethereal scrip', amount: 480 },
                                           { source: 'Ebon Gate', currency: 'soul shards', amount: 27_374 },
                                           { source: 'Rumor Woods', currency: 'raikhen', amount: 21_995 }
                                         ])
    end

    it 'reads EVENT ENTRIES' do
      lines = [
        '             Event Entries',
        ' --------------------------------------',
        '  Duskruin Entries:                  0',
        '  Ebon Gate Entries:                 2',
        '  Rumor Woods Entries:               0',
        '  Inquisitor Entries:                0',
        '  Trials of Lumnis Entries:      1,000',
        '',
        'To create physical entries, type EVENT ENTRIES {type} {amount}.  Current options include: DUSKRUIN  RUMOR  EBON  LUMNIS  INQUISITOR'
      ]
      expect(parse.entries(lines)).to eq([
                                           { event: 'Duskruin', amount: 0 },
                                           { event: 'Ebon Gate', amount: 2 },
                                           { event: 'Rumor Woods', amount: 0 },
                                           { event: 'Inquisitor', amount: 0 },
                                           { event: 'Trials of Lumnis', amount: 1000 }
                                         ])
    end

    it 'reads GEM LIST ALL, one row per property' do
      rows = parse.gemstones(CatalogSpec::GEM_LIST)
      expect(rows.size).to eq(13)
      expect(rows[0]).to eq(slot: 1, jewel: 'asymmetrical cerulean jewel', equipped: true, binding: 'greater binding',
                            property: 'Flare Resonance', mnemonic: 'flareres', rank: 5, max_rank: 5)
      expect(rows[1].values_at(:property, :rank, :max_rank)).to eq(['Lost Arcanum', 0, 0])
      expect(rows.last.values_at(:slot, :equipped, :binding, :property)).to eq([7, false, 'lesser binding', "Journey's Beginning"])
    end

    it 'keeps a gemstone with no properties yet' do
      expect(parse.gemstones(['Gemstone 1: a plain jewel']).map { |r| r[:property] }).to eq([''])
    end

    it 'reads a property rarity from GEM INFO' do
      lines = ['<output class="mono"/>', '', 'Property:    Flare Resonance', 'Mnemonic:    flareres', 'Description: Something.', 'Rarity:      Common']
      expect(parse.gem_rarity(lines)).to eq('common')
    end

    it 'reads no gemstones when they are not unlocked' do
      expect(parse.gemstones(['You have not yet unlocked Gemstones.'])).to eq([])
    end

    describe 'real game captures' do
      it 'reads BANK ACCOUNT with several banks, and with none' do
        lines = ['You currently have the following amounts on deposit:', ' ', '     First Elanith Secured Bank: 94,617,567',
                 '      Vornavis Bank of Solhaven: 153,346,435', "             Kraken's Fall Bank: 2,060,141",
                 '                          Total: 250,024,143', ' ', 'You currently have 0 inter-town bank transfer options available.']
        expect(parse.bank(lines).map { |r| r[:amount] }).to eq([94_617_567, 153_346_435, 2_060_141])
        expect(parse.bank(['You currently have the following amounts on deposit:', '', 'You currently have no open bank accounts.'])).to eq([])
      end

      it 'reads TICKET BALANCE with none' do
        expect(parse.tickets(["You take a moment to recall the alternative currencies you've collected...", '',
                              "You haven't collected any alternative currencies."])).to eq([])
      end

      it 'reads EVENT ENTRIES with the options footer' do
        lines = ['  Ebon Gate Entries:                13', 'To create physical entries, type EVENT ENTRIES {type} {amount}.',
                 'Current options:', '    DUSKRUIN  RUMOR  EBON  LUMNIS  INQUISITOR']
        expect(parse.entries(lines)).to eq([{ event: 'Ebon Gate', amount: 13 }])
      end

      it 'reads GEM LIST ALL with gaps, unbound gems, colons in names, and the footer' do
        lines = ['', 'Gemstone 3: a broken silver-sheened jewel', "    * Slayer's Fortitude (Rank 1 of 5)",
                 'Gemstone 9: a sinuous crystalline jewel', "    * Charl's Dominion: Perfect Conduction",
                 '', 'See GEM SLOTS ALL to view your equipped Gemstones.']
        rows = parse.gemstones(lines)
        expect(rows.map { |r| r.values_at(:slot, :equipped, :binding, :property, :rank) }).to eq([
                                                                                                   [3, false, '', "Slayer's Fortitude", 1], [9, false, '', "Charl's Dominion: Perfect Conduction", 0]
                                                                                                 ])
      end

      it 'reads LUMNIS INFO on 5x with more cycles queued' do
        lines = ['You have 7,299 points of quintupled experience remaining on your Gift of Lumnis, followed by additional cycles of increased experience.  It is scheduled to refresh in 2 days, 2 hours and 36 minutes.',
                 ' ', 'Your Gift of Lumnis is scheduled to start on Wednesdays at 14:00, in-game time.',
                 'You last used a Lumnis scheduling option on Wed Jun  3 13:46:25 ET 2026.  You must wait six months from then to use another Lumnis scheduling option.',
                 'You have 3 available uses of LUMNIS SCHEDULE.', ' ', 'You have made 480 recent donations to the Temple of Lumnis.']
        info = parse.lumnis(lines, 1000)
        expect(info.values_at(:status, :quintuple, :quadruple, :triple, :double, :total)).to eq(['active', 7299, 7300, 7300, 7300, 29_199])
        expect(info[:refresh_at]).to eq(1000 + (2 * 86_400) + (2 * 3600) + (36 * 60))
        expect(info.values_at(:start_day, :start_time, :last_schedule)).to eq(['Wednesday', '14:00', 'Wed Jun  3 13:46:25 ET 2026'])
      end

      it 'reads LUMNIS INFO when expired' do
        lines = ['Your Gift of Lumnis has expired for this week.  It is scheduled to refresh in 23 hours and 36 minutes.']
        info = parse.lumnis(lines, 0)
        expect(info.values_at(:status, :total, :refresh_at)).to eq(['expired', 0, (23 * 3600) + (36 * 60)])
      end

      it 'refills 2x and 3x on restart, and 4x and 5x only after Temple donations' do
        restart = 'Your Gift of Lumnis will restart as soon as you absorb experience.'
        none = parse.lumnis([restart, 'You have not made any recent donations to the Temple of Lumnis.'])
        donated = parse.lumnis([restart, 'You have made 480 recent donations to the Temple of Lumnis.'])
        expect(none.values_at(:status, :quintuple, :quadruple, :triple, :double)).to eq(['restart', 0, 0, 7300, 7300])
        expect(donated.values_at(:quintuple, :quadruple, :triple, :double, :total)).to eq([7300, 7300, 7300, 7300, 29_200])
      end

      it 'reads Legendary rarity from GEM INFO' do
        lines = ['', 'Property:    Charged Presence', 'Mnemonic:    charged', 'Description: Your attacks...', 'Rarity:      Legendary']
        expect(parse.gem_rarity(lines)).to eq('legendary')
      end
    end

    it 'reads BANK ACCOUNT without the total' do
      lines = [
        'You currently have the following amounts on deposit:',
        '  First Elanith Secured Bank: 12,345',
        '  Great Bank of Kharam-Dzu: 100',
        '  Total: 12,445',
        'You currently have 3 inter-town bank transfer options available.'
      ]
      expect(parse.bank(lines)).to eq([
                                        { bank: 'First Elanith Secured Bank', amount: 12_345 },
                                        { bank: 'Great Bank of Kharam-Dzu', amount: 100 }
                                      ])
    end

    it 'calls lapis lazuli in a jar lapis' do
      lines = ['  On an armor stand:', '      a glass jar containing blue lapis lazuli (5/50)', 'Obvious items: 1']
      expect(parse.manifest(lines, 11)[0].last.values_at(:name, :noun)).to eq(['blue lapis lazuli', 'lapis'])
    end

    it 'reads a free account single bank line' do
      line = 'You currently have an account with the Icemule Trace Bank in the amount of 2,000 silver.'
      expect(parse.bank([line])).to eq([{ bank: 'Icemule Trace Bank', amount: 2000 }])
    end

    it 'reads the locker town from LOCKER INFO, using the usual town name' do
      lines = [
        'Tysong, your locker information is as follows:',
        ' ',
        'Your locker is currently located in the town of Vornavis.',
        ' ',
        'You currently have unlimited access to locker runners.  This access will expire on 4/12/2031 11:17:08 CST.',
        ' ',
        'You have purchased the following permanent additional locker slots:',
        'Vornavis: +750'
      ]
      expect(parse.locker(lines)).to eq('Solhaven')
      expect(parse.locker(['You possess lockers in the following towns:'])).to eq('multi')
      expect(parse.locker(['WARNING: You currently possess lockers in multiple towns.  However, you are no longer eligible for them.'])).to eq('multi')
    end

    it 'uses the usual names of Teras Isle and River\'s Rest lockers' do
      { 'the town of Kharam Dzu' => 'Teras Isle', 'the town of Kharam-Dzu' => 'Teras Isle', 'the County of Torre' => "River's Rest",
        'the town of the County of Torre' => "River's Rest", 'the town of Icemule Trace' => 'Icemule Trace' }.each do |place, town|
        expect(parse.locker(["Your locker is currently located in #{place}."])).to eq(town)
      end
    end

    describe '.look_contents' do
      def items(*args)
        parse.look_contents(*args).map(&:to_a)
      end

      it 'reads the items a LOOK IN reply links' do
        lines = ['In the <a exist="5" noun="bag">gold paper bag</a> you see <a exist="6" noun="ring">a gold ring</a> and <a exist="7" noun="gem">a blue gem</a>.']
        expect(items(lines)).to eq([['6', 'ring', 'gold ring', 'gold ring', 1], ['7', 'gem', 'blue gem', 'blue gem', 1]])
        expect(items(['There is nothing in there.'])).to eq([])
      end

      it 'keeps the words around a link with the right item' do
        lines = ['In the <a exist="5" noun="chest">chest</a> you see <a exist="6" noun="coins">some silver coins</a>, a heavy gold griffon talon <a exist="7" noun="necklace">necklace</a>, ' \
                 'a <a exist="8" noun="knife">vultite knife</a> with a raven and feather pommel and an <a exist="9" noun="orb">indigo orb</a>.']
        expect(items(lines).map { |i| i[3] }).to eq(['silver coins', 'heavy gold griffon talon necklace', 'vultite knife with a raven and feather pommel', 'indigo orb'])
      end

      it 'reads a sorted reply (FLAG SORTEDVIEW ON), with identical items counted' do
        lines = [
          'In the <a exist="5" noun="sack">burlap sack</a>:',
          '<pushBold/>Gems [4]:<popBold/> a <a exist="6" noun="dreamstone">slice of grey dreamstone</a> (3), a <a exist="7" noun="scoria">ruby scoria</a>',
          '<pushBold/>Magic Items [2]:<popBold/> a <a exist="8" noun="jar">short glass jar</a> containing uncut emeralds (2)',
          'Total items: 6'
        ]
        expect(items(lines)).to eq([
                                     ['6', 'dreamstone', 'slice of grey dreamstone', 'slice of grey dreamstone', 3],
                                     ['7', 'scoria', 'ruby scoria', 'ruby scoria', 1],
                                     ['8', 'jar', 'short glass jar', 'short glass jar containing uncut emeralds', 2]
                                   ])
      end

      it "prefers the container's own item tags, and ignores other containers'" do
        lines = [
          %q(<container id='5' title='Sack'/><clearContainer id="5"/><inv id='5'>In the <a exist="5" noun="sack">sack</a>:</inv><inv id='5'> a <a exist="6" noun="gem">blue gem</a></inv>) +
            %q(<inv id='5'> a <a exist="7" noun="gem">blue gem</a></inv><inv id='9'> a <a exist="10" noun="rock">rock</a></inv>In the <a exist="5" noun="sack">burlap sack</a>:),
          '<pushBold/>Gems [2]:<popBold/> a <a exist="6" noun="gem">blue gem</a> (2)',
          'Total items: 2'
        ]
        expect(items(lines, '5')).to eq([['6', 'gem', 'blue gem', 'blue gem', 1], ['7', 'gem', 'blue gem', 'blue gem', 1]])
      end

      it "leaves out an herb kit's list of doses" do
        lines = ['In the <a exist="5" noun="kit">herb kit</a> you see a <a exist="6" noun="vial">glass vial</a>.  ' \
                 'The <a exist="5" noun="kit">kit</a> contains DOSEs of the following solid herbs: <a exist="7" noun="acantha">acantha</a> (36), <a exist="8" noun="ambrominas">ambrominas</a> (10).']
        expect(items(lines).map(&:first)).to eq(['6'])
      end
    end

    describe '.locker_open' do
      it 'finds the trunk a trapdoor reveals, and the item count' do
        lines = [
          'You open the locker.',
          'A click can be heard as <a exist="9" noun="trapdoor">trapdoor</a> opens to reveal <a exist="42" noun="trunk">a dark stained antique oak trunk</a> bound in wrought iron.',
          ' ',
          'Your locker is currently holding 155 items out of a maximum of 800.  Your family vault is currently holding 11 items out of a maximum of 25.'
        ]
        holding, container = parse.locker_open(lines)
        expect([holding, container.instance_variable_get(:@noun)]).to eq([155, 'trunk'])
      end

      it 'uses the locker itself when it is the container' do
        lines = ['You open <a exist="7" noun="locker">your locker</a>.', 'Your locker is currently holding 3 items out of a maximum of 100.']
        expect(parse.locker_open(lines)[1].instance_variable_get(:@noun)).to eq('locker')
      end

      it 'finds no locker away from one' do
        expect(parse.locker_open(['What were you referring to?'])).to eq([nil, nil])
      end
    end

    it 'turns account types into subscriptions' do
      expect(%w[FREE NORMAL PREMIUM PLATINUM].map { |t| parse.subscription(t) }).to eq(%w[f2p standard premium premium])
    end

    it 'makes plural item names singular' do
      expect(parse.singular('uncut diamonds')).to eq('uncut diamond')
      expect(parse.singular('blue rubies')).to eq('blue ruby')
      expect(parse.singular('pieces of glass')).to eq('piece of glass')
      expect(parse.singular('rounds of milky amber')).to eq('round of milky amber')
      expect(parse.singular('pinchs of electrum dust')).to eq('pinch of electrum dust')
      expect(parse.singular('lumps of grey ambergris')).to eq('lump of grey ambergris')
    end

    describe '.manifest' do
      let(:lines) do
        [
          "Thinking back, you recall the following items in your locker in Wehnimer's Landing:",
          '  On an armor stand:',
          '      some full leather (registered)',
          '  In a magical item bin:',
          '      a glass jar containing uncut diamonds (12/50)',
          '      a leather pouch',
          '        a blue sapphire',
          'Obvious items: 4'
        ]
      end

      it 'reads paths, flags and jar contents' do
        rows, shown, read = parse.manifest(lines, 11)
        expect([shown, read]).to eq([4, 4])
        expect(rows.map { |r| r.values_at(:path, :name, :amount, :stack, :status, :registered) }).to eq([
                                                                                                          ['stand', 'full leather', 1, '', '', true],
                                                                                                          ['bin', 'glass jar containing uncut diamonds', 1, '', 'partial', false],
                                                                                                          ['bin > jar', 'uncut diamond', 12, 'jar', '', false],
                                                                                                          ['bin', 'leather pouch', 1, '', '', false],
                                                                                                          ['bin > pouch', 'blue sapphire', 1, '', '', false]
                                                                                                        ])
      end
    end

    it 'reads a numbered manifest, with links to get each item' do
      lines = [
        "Thinking back, you recall the contents of your locker in Icemule Trace:",
        '<pushBold/>In a deep chest:',
        "<popBold/> <d cmd='locker get 1'>1</d>     a twisted black fishing pole (marked)",
        '        a wire-fringed lilac and white lure',
        " <d cmd='locker get 10'>10</d>    a nacreous pearl bangle",
        'Obvious items:  3'
      ]
      rows, shown, read = parse.manifest(lines, 15)
      expect([shown, read]).to eq([3, 3])
      expect(rows.map { |row| row.values_at(:path, :name, :marked) }).to eq([['chest', 'twisted black fishing pole', true],
                                                                             ['chest > pole', 'wire-fringed lilac and white lure', false],
                                                                             ['chest', 'nacreous pearl bangle', false]])
    end

    it 'reads bags of holding and tackle boxes' do
      sack = ['This <a exist="5" noun="sack">treasure sack</a> has multiple pockets and storage units sewn inside.', '1.   some bloodstained vellum (5)', '2.   a gold key (1)']
      expect(parse.boh(sack).map(&:values)).to eq([['bloodstained vellum', 5, nil], ['gold key', 1, nil]])
      box = ['Sifting through the trays of your <a exist="5" noun="box">tackle box</a>, you mentally catalog each in turn:', '1.  a skull-shaped lure with granite eyes<pushBold/> (25 pieces)',
             '<popBold/>2.  a blown glass weight<pushBold/> (24 pieces, one of which is ready for plucking)', '<popBold/>3.  a ball of dark wire<pushBold/> (2 pieces)']
      expect(parse.boh(box).map { |row| row.values_at(:amount, :type) }).to eq([[25, 'fishing lure'], [24, 'fishing weight'], [2, 'fishing']])
    end

    it 'reads registered/marked/hidden from INVENTORY FULL by item id' do
      lines = [
        'You are currently wearing:',
        '  a <a exist="101" noun="cloak">voluminous mist tartan cloak</a> lined in silver-tipped aquerne (registered) (marked)',
        '      a <a exist="102" noun="cube">solid moonstone cube</a>',
        '      a <a exist="103" noun="orb">shimmering indigo orb</a> (marked)',
        ' ',
        '(Items: 3)'
      ]
      expect(parse.inventory_flags(lines)).to eq(
        '101' => { marked: true, registered: true, hidden: false },
        '102' => { marked: false, registered: false, hidden: false },
        '103' => { marked: true, registered: false, hidden: false }
      )
    end

    it "drops the game's uncommon tag from item types" do
      expect(parse.item_type('bronze-bound compendium', 'compendium')).to eq('unknown')
      expect(parse.item_type('indigo orb', 'orb')).to eq('magic')
    end

    it 'turns an inventory tree into rows' do
      pack = CatalogSpec::FakeItem.new('1', 'pack', 'a pack', 'a scuffed pack', [], [], nil)
      gem = CatalogSpec::FakeItem.new('2', 'diamond', 'an uncut diamond', nil, ['marked'], [], pack)
      pack.children << gem
      rows = parse.tree_rows(pack, 2)
      expect(rows.map { |r| r.values_at(:level, :path, :name, :type, :marked) }).to eq([
                                                                                         [0, '', 'scuffed pack', 'unknown', false],
                                                                                         [1, 'pack', 'uncut diamond', 'gem', true]
                                                                                       ])
    end
  end

  describe 'Store and Query' do
    let(:db) { catalog::Store.connect }
    let(:store) { catalog::Store }

    before do
      store.db = db
      @account = store.save_account('Acct', 'premium', 100)
      @xan = store.save_character('Xanlin', 'GS3', { account_id: @account, prof: 'Wizard', level: 100 }, 100)
      @bob = store.save_character('Bob', 'GS3', { account_id: @account }, 100)
    end

    after { store.db = nil }

    def item(name, **fields)
      { location_id: 2, level: 0, path: '', type: 'gem', name: name, noun: name.split.last, amount: 1,
        stack: '', status: '', marked: false, registered: false, hidden: false }.merge(fields)
    end

    def sync_items(character_id, rows, now, location_id: 2)
      owner = { account_id: @account, character_id: character_id, game: 'GS3', location_id: location_id }
      store.sync(:item, owner, store::ITEM_KEY, rows.map { |r| r.merge(location_id: location_id) }, now)
    end

    describe 'catalog commands' do
      let(:cli) { catalog::CLI }
      let(:scan) { catalog::Scan }

      before do
        stub_const('CatalogSpec::Harness::XMLData', double(game: 'GS3', name: 'Xanlin'))
        stub_const('CatalogSpec::Harness::Settings', {})
        allow(catalog).to receive(:say)
        allow(catalog::Output).to receive(:print)
        allow(cli).to receive(:print_changes)
      end

      def refused(*args)
        expect(catalog).to receive(:say).with(kind_of(String), 'warn')
        expect { cli.run(args) }.to raise_error(SystemExit)
      end

      it 'saves carried contents in their own location' do
        jar = CatalogSpec::FakeItem.new('1', 'jar', 'jar', 'a jar containing gems', [], [])
        snap = double(right_hand: jar, left_hand: nil, worn: [], at_feet: [])
        stub_const('CatalogSpec::Harness::Lich::Common::Inventory', double(refresh: snap))
        allow(scan).to receive_messages(inventory_flags: {}, look_in: ['Inside the jar you see 2 portions of gems. It is mostly empty.'])
        rows = scan.inventory
        expect(rows.fetch(1).last).to include(stack: 'jar', amount: 2, location_id: 1)
        expect(rows.fetch(2)).to be_empty
      end

      describe '.boh_rows' do
        let(:row) { item('treasure sack', item: double(id: '5')) }
        let(:gazed) { ['You gaze with interest at the <a exist="5" noun="sack">treasure sack</a>.'] }

        # answers commands like issue_command: from the first line that matches
        def replies(look:, gaze:)
          sent = []
          allow(scan).to receive(:command) do |cmd, start, **|
            sent << cmd
            (cmd.start_with?('gaze') ? gaze : look).drop_while { |line| !line.match?(start) }
          end
          sent
        end

        it 'gazes at a bag that says nothing to LOOK IN' do
          sent = replies(look: ['Nothing useful.'], gaze: ['Fashioned from silk, it holds:', '1.  a gold key (3)'])
          expect(scan.boh_rows(row).map { |r| r.values_at(:name, :amount) }).to eq([['gold key', 3]])
          expect(sent).to eq(['look in #5', 'gaze #5'])
        end

        it 'reads an ordinary or closed container as holding nothing' do
          replies(look: ['In the <a exist="5" noun="sack">treasure sack</a> you see a <a exist="6" noun="gem">blue gem</a>.'], gaze: gazed)
          expect(scan.boh_rows(row)).to eq([])
          replies(look: ['That is closed.'], gaze: gazed)
          expect(scan.boh_rows(row)).to eq([])
        end

        it 'keeps what was saved when LOOK IN is lost and GAZE says nothing about the contents' do
          [gazed, []].each do |gaze|
            replies(look: [], gaze: gaze)
            expect { scan.boh_rows(row) }.to throw_symbol(:unreadable)
          end
        end
      end

      it 'reads nested standard-locker containers with FLAG SORTEDVIEW on' do
        allow(scan).to receive_messages(open_container: true, close_container: [])
        expect(scan).to receive(:look_in).with('6', 'in locker').and_return(['In the <a exist="6" noun="pouch">pouch</a>:', '<pushBold/>Gems [3]:<popBold/> a <a exist="7" noun="diamond">uncut diamond</a> (3)', 'Total items: 3'])
        root = ['In the <a exist="5" noun="trunk">trunk</a>:', '<pushBold/>Containers [1]:<popBold/> a <a exist="6" noun="pouch">silk pouch</a> stitched with stars', 'Total items: 1']
        rows = scan.locker_rows(double(id: '5'), [], root)
        expect(rows.map { |row| row.values_at(:path, :name, :type, :amount) }).to eq([['', 'silk pouch stitched with stars', 'container', 1], ['pouch', 'uncut diamond', 'gem', 3]])
      end

      it 'reads an empty container and a non-container in a standard locker as holding nothing' do
        stub_const('CatalogSpec::Harness::GameObj', Class.new(CatalogSpec::Harness::GameObj) { def contents = [] })
        allow(scan).to receive_messages(open_container: true, close_container: [])
        allow(scan).to receive(:look_in).and_return(['There is nothing in there.'], ['', 'A plain pouch.'])
        root = ['In the <a exist="5" noun="trunk">trunk</a> you see a <a exist="6" noun="pouch">silk pouch</a> and a <a exist="7" noun="pouch">wool pouch</a>.']
        expect(scan.locker_rows(double(id: '5'), [], root).map { |row| row[:name] }).to eq(['silk pouch', 'wool pouch'])
      end

      it "doesn't take someone else's action for a reply" do
        look = scan.about('77', scan::LOOK_START)
        open = scan.about('77', scan::OPEN_START)
        other = ['<a exist="-5" noun="Someone">Someone</a> put a <a exist="8" noun="crystal">black crystal</a> in a <a exist="9" noun="pack">pack</a>.', 'You also see a <a exist="9" noun="disk">disk</a>.']
        expect(other.grep(look) + other.grep(open)).to be_empty
        expect('In the <a exist="77" noun="pack">pack</a>:').to match(look)
        expect('You flip open the lid on your <a exist="77" noun="censer">censer</a>.').to match(open)
      end

      it 'looks again when a blank line starts something other than the reply' do
        jar = ['Inside the jar you see 2 portions of gems.  It is full.']
        allow(scan).to receive(:command).and_return(['', 'You also see a <a exist="9" noun="disk">disk</a>.'], jar)
        expect(scan.look_in('77')).to eq(jar)
        allow(scan).to receive(:command).and_return(['', 'Finely stitched gauntlets.'])
        expect(scan.look_in('77')).to eq(['', 'Finely stitched gauntlets.'])
      end

      it 'stores boolean switches and reads a legacy zero as on' do
        settings = CatalogSpec::Harness::Settings
        settings['stack'] = 0
        expect(catalog.setting('stack')).to be(true)
        cli.run(['--stack=on'])
        expect(settings['stack']).to be(true)
        cli.run(['--jar=off'])
        expect(settings['jar']).to be(false)
      end

      it 'deletes only the requested character and game' do
        sync_items(@xan, [item('diamond')], 100)
        %w[banks word char=Bob char!=Bob game!=GS3 type=gem limit=1].each { |arg| refused('delete', 'char=Xanlin', arg) }
        refused('delete', 'banks', 'char=Xanlin')
        refused('delete', 'char!=Xanlin')
        refused('delete', 'char=X_nlin')
        refused('delete', 'char=X%')
        refused('delete', 'char=Xanlin', 'game=GS3', 'game=GS3')
        expect(db[:item].count).to eq(1)
        cli.run(%w[delete inventory CHAR=xan* GAME=gs3])
        expect(db[:item].count).to eq(0)
        expect(db[:character].count).to eq(2)
        cli.run(%w[delete character=Xanlin])
        expect(db[:character].select_map(:name)).to eq(['Bob'])
      end

      it 'locks before reading and tolerates a concurrent rarity insert' do
        version = db.fetch('PRAGMA user_version')
        allow(db).to receive(:fetch).with('PRAGMA user_version').and_return(double(single_value: 0), version)
        expect(db).to receive(:transaction).with(mode: :immediate).at_least(3).times.and_call_original
        store.create_schema(db)
        sync_items(@xan, [item('diamond')], 100)
        store.save_row(:resource, @xan, { weekly: 5 }, 100)
        allow(scan).to receive(:read) do
          expect(db.in_transaction?).to be(false)
          db[:gemstone_property].insert(mnemonic: 'test', rarity: 'common')
          'common'
        end
        scan.gem_rarities([{ mnemonic: 'test' }])
        expect(db[:gemstone_property].count).to eq(1)
      end

      it 'resets in place only with exact confirmation' do
        allow(FileUtils).to receive(:rm_f)
        refused('reset', 'confirm', 'extra')
        locations = db[:location].all
        db.run("CREATE TRIGGER stop_reset BEFORE DELETE ON account BEGIN SELECT RAISE(ABORT, 'busy'); END")
        expect(catalog).to receive(:say).with(/could not reset/, 'warn')
        cli.run(%w[reset confirm])
        expect(db[:character].count).to eq(2)
        db.run('DROP TRIGGER stop_reset')
        cli.run(%w[reset confirm])
        expect(db[:account].count).to eq(0)
        expect(db[:location].all).to eq(locations)
      end

      it 'preserves saved data on missing replies and retries inspections once' do
        allow(scan).to receive_messages(account: ['', 'standard'], character: {}, command: [])
        cli.run(%w[refresh character])
        expect(db[:account].where(name: '').count).to eq(0)
        expect(scan.locker_info).to be_nil
        expect(scan).to receive(:command).with('open #1', anything, timeout: 3).twice.and_return([])
        expect { scan.open_container(1) }.to throw_symbol(:unreadable)
        row = item('jar', item: double(id: 2))
        allow(scan).to receive(:look_in).and_return(['That is closed.'], ['The jar is empty.'])
        scan.jar_rows(row)
        expect(row[:status]).to eq('')
        scan.jar_rows(row)
        expect(row[:status]).to eq('empty')
      end

      it 'moves character items but leaves the family vault on the old account' do
        sync_items(@xan, [item('diamond')], 100)
        sync_items(nil, [item('orb')], 100, location_id: catalog::FAMILY_VAULT)
        other = store.save_account('New', 'premium', 200)
        store.save_character('Xanlin', 'GS3', { account_id: other }, 200)
        expect(db[:item].to_hash(:name, :account_id)).to eq('diamond' => other, 'orb' => @account)
      end

      it 'keeps otherwise identical full and partial jars separate' do
        sync_items(@xan, [item('jar', status: 'full'), item('jar', status: 'partial')], 100)
        expect(db[:item].select_map(:status)).to contain_exactly('full', 'partial')
      end

      it 'distributes saved flags by quantity' do
        sync_items(@xan, [item('orb', marked: true, amount: 2), item('orb')], 100)
        rows = Array.new(3) { item('orb', marked: nil) }
        store.fill_flags({ character_id: @xan, location_id: 2 }, rows)
        expect(rows.map { |row| row[:marked] }).to contain_exactly(true, true, false)
      end

      it 'keeps the marks of a jar refilled inside a closed container' do
        sync_items(@xan, [item('jar', status: 'partial', marked: true), item('jar', status: 'empty')], 100)
        rows = [item('jar', status: 'full', marked: nil), item('jar', status: 'empty', marked: nil)]
        store.fill_flags({ character_id: @xan, location_id: 2 }, rows.reverse)
        expect(rows.map { |row| row[:marked] }).to eq([true, false])
      end

      it 'reports bad input before sending commands and orders by 5x' do
        expect(scan).not_to receive(:account)
        refused('refresh', 'banks')
        refused('refresh', 'bank', 'extra')
        %w(/[/ orderby=bogus limit=0 limit=-2 limit=3x).each { |arg| refused('item', arg) }
        cli.run(%w[lumnis orderby=5x])
        sync_items(@xan, [item('diamond')], 100)
        allow(FileUtils).to receive(:mkdir_p).and_raise(Errno::EACCES)
        refused('export', 'item', 'dir=/tmp')
      end

      it 'applies single value rules to every list member' do
        sync_items(@xan, [item('deep blue diamond', type: 'magic,gem')], 100)
        cli.run(%w[item char=xanlin|bob name=BLUE*|red* type=GEM|weapon])
        expect(catalog::Output).to have_received(:print).with(anything, [include('deep blue diamond')], 'item', highlight: anything)
        expect(cli.value('|red')).to eq(['red'])
      end

      it 'highlights real text before XML encoding' do
        line = catalog::Output.table([:item], [['& lamp']], highlight: /amp/)[3]
        expect(line).to eq("&amp; l<preset id='whisper'>amp</preset>")
      end

      it 'omits subtotals when ordering splits a type' do
        rows = [%w[gem 1], %w[gem 2], %w[weapon 3], %w[gem 4]]
        expect(catalog::Query.add_totals(rows, %i[type qty], 'sum', 'item')).to eq(rows)
      end

      it 'keeps export directory and file separate' do
        sync_items(@xan, [item('diamond')], 100)
        allow(FileUtils).to receive(:mkdir_p)
        expect(catalog::Output).to receive(:export).with(anything, anything, '/tmp/x.csv', 'csv')
        cli.run(%w[export item dir=/tmp file=x.csv])
      end

      it 'counts a single Lumnis donation' do
        lines = ['Your Gift of Lumnis will restart as soon as you absorb experience.', 'You have made 1 recent donation to the Temple of Lumnis.']
        expect(parse.lumnis(lines)[:total]).to eq(29_200)
      end

      it 'ignores a previous restart on a resource refresh' do
        store.save_row(:lumnis, @xan, { status: 'restart' }, 100)
        allow(scan).to receive_messages(account: ['Acct', 'premium'], character: {}, resource: { weekly: 123 })
        cli.run(%w[refresh resource])
        expect(db[:resource].get(:weekly)).to eq(123)
      end

      it 'makes jar material names singular' do
        expect(parse.singular('chunks fragments slivers spindles')).to eq('chunk fragment sliver spindle')
      end

      it 'distinguishes flocked from locked' do
        allow(scan).to receive(:command).and_return(['You open the flocked pouch.'], ['It is locked.'])
        expect(scan.open_container(1)).to be(true)
        expect(scan.open_container(2)).to be(false)
      end

      it 'closes containers that open with their own message' do
        allow(scan).to receive(:command).and_return(['You flip open the lid on your <a exist="7" noun="censer">steel censer</a>.'], ["The lid's already open."])
        expect(scan.open_container(7)).to be(true)
        expect(scan.open_container(7)).to be(false)
      end

      it 'discloses temporary inventory opens' do
        expect(CatalogSpec::SOURCE.split('=end').first).to include('open and reclose containers')
      end

      it 'rejects truncated commands and countless manifests' do
        stub_const('CatalogSpec::Harness::Lich::Util', double(issue_command: ['Thinking back, you recall']))
        expect(scan.command('locker manifest', /Thinking/)).to eq([])
        allow(scan).to receive(:command).and_return(['Thinking back, you recall'])
        expect(scan.manifest(11, 'Town')).to be_nil
        allow(scan).to receive(:command).and_return(['There are no items in this locker.'])
        expect(scan.manifest(11, 'Town')).to eq([])
      end

      it 'restores locker state even without a count' do
        expect(scan).to receive(:command).with('open locker', anything, timeout: 5).and_return(['You open the locker.'])
        expect(scan).to receive(:command).with('close locker', anything)
        expect(scan.standard_locker).to be_nil
      end

      it 'closes a locker that opened with another message' do
        expect(scan).to receive(:command).with('open locker', anything, timeout: 5).and_return(['A trapdoor swings aside.  Your locker is currently holding 0 items.'])
        expect(scan).to receive(:command).with('close locker', anything)
        expect(scan.standard_locker).to be_nil
      end

      it 'avoids nil room lookups and uses a nearby town' do
        room = double(location: nil, find_nearest_by_tag: 7)
        rooms = stub_const('CatalogSpec::Harness::Room', double)
        allow(rooms).to receive(:current).and_return(nil, room)
        expect(rooms).to receive(:[]).with(7).and_return(double(location: 'Solhaven'))
        expect(scan.area).to be_nil
        expect(scan.area).to eq('Solhaven')
      end

      it 'joins sorter and restarts it even if closing fails' do
        sorter = double(name: 'sorter')
        stub_const('CatalogSpec::Harness::Script', double(running?: true, list: [sorter]))
        allow(scan).to receive(:command).with('open locker', anything, timeout: 5).and_return(['You open the locker.'])
        allow(scan).to receive(:command).with('close locker', anything).and_raise(IOError)
        allow(parse).to receive(:locker_open).and_return([0, double(id: 1)])
        allow(scan).to receive_messages(look_in: [], locker_rows: [])
        expect(sorter).to receive(:kill).ordered
        expect(sorter).to receive(:join).with(5).ordered.and_return(sorter)
        expect(scan).to receive(:start_script).with('sorter').ordered
        expect { scan.standard_locker }.to raise_error(IOError)
      end
    end

    it 'keeps first_seen, moves last_seen, and counts what changed' do
      expect(sync_items(@xan, [item('uncut diamond'), item('uncut diamond'), item('blue sapphire')], 100))
        .to eq(inserted: 2, updated: 0, deleted: 0)
      expect(db[:item].where(name: 'uncut diamond').get(:amount)).to eq(2)

      expect(sync_items(@xan, [item('uncut diamond'), item('green emerald')], 200))
        .to eq(inserted: 1, updated: 1, deleted: 1)
      diamond = db[:item].where(name: 'uncut diamond').first
      expect(diamond.values_at(:amount, :first_seen, :last_seen)).to eq([1, 100, 200])
      expect(db[:item].select_order_map(:name)).to eq(['green emerald', 'uncut diamond'])
    end

    it 'keeps saved flags for items whose flags were not seen (closed containers)' do
      sync_items(@xan, [item('drake dagger', path: 'cloak', marked: true), item('star ruby', path: 'cloak')], 100)
      unknown = { marked: nil, registered: nil, hidden: nil }
      rows = [item('drake dagger', path: 'cloak', **unknown), item('new gem', path: 'cloak', **unknown)]
      store.fill_flags({ account_id: @account, character_id: @xan, game: 'GS3', location_id: 2 }, rows)
      expect(rows.map { |r| [r[:name], r[:marked]] }).to eq([['drake dagger', true], ['new gem', false]])
      expect(sync_items(@xan, rows, 200)).to eq(inserted: 1, updated: 0, deleted: 1)
      expect(db[:item].where(name: 'drake dagger').get(:first_seen)).to eq(100)
    end

    it 'keeps family vault items on the account, apart from the characters' do
      sync_items(nil, [item('vault gem')], 100, location_id: catalog::FAMILY_VAULT)
      sync_items(@xan, [], 100, location_id: catalog::FAMILY_VAULT)
      expect(db[:item].where(character_id: nil).count).to eq(1)
    end

    it 'shrinks the database file as rows are deleted' do
      Dir.mktmpdir do |dir|
        file_db = catalog::Store.connect(File.join(dir, 'catalog.db3'))
        expect(file_db.fetch('PRAGMA auto_vacuum').single_value).to eq(1)
        file_db.disconnect
      end
    end

    it 'counts a single-row save as inserted, then updated only when it changes' do
      lumnis = { status: '', triple: 10, double: 0, total: 20, start_day: '', start_time: '', last_schedule: '' }
      expect(store.save_row(:lumnis, @xan, lumnis, 100)).to eq(inserted: 1, updated: 0, deleted: 0)
      expect(store.save_row(:lumnis, @xan, lumnis, 200)).to eq(inserted: 0, updated: 0, deleted: 0)
      expect(store.save_row(:lumnis, @xan, lumnis.merge(triple: 5), 300)).to eq(inserted: 0, updated: 1, deleted: 0)
    end

    it 'deletes a character with everything saved for it' do
      sync_items(@xan, [item('uncut diamond')], 100)
      store.sync(:silver, { character_id: @xan }, %i[bank], [{ bank: 'Teras', amount: 5 }], 100)
      db[:character].where(id: @xan).delete
      expect([db[:item].count, db[:silver].count]).to eq([0, 0])
    end

    describe 'queries' do
      let(:cli) { catalog::CLI }

      before do
        sync_items(@xan, [item('uncut diamond', amount: 3), item('glass jar', type: 'jar', status: 'full', marked: true)], 100)
        sync_items(@bob, [item('uncut diamond')], 100)
        sync_items(nil, [item('blue sapphire')], 100, location_id: catalog::FAMILY_VAULT)
      end

      def run(action, target, *args)
        filters, extras = cli.parse(args)
        filters << { name: 'game', op: '=', value: 'GS3' }
        catalog::Query.run(db, action, target, filters, extras)
      end

      it 'searches item names, with * as a wildcard' do
        _headers, rows = run('query', 'item', 'unc*mond')
        expect(rows.map { |r| [r[0], r[3]] }).to eq([['Bob', 1], ['Xanlin', 3]])
      end

      it 'filters by character, flag and regex' do
        expect(run('query', 'item', 'char=xan*', 'm=y')[1].map(&:last)).to eq(['glass jar'])
        expect(run('query', 'item', 'char=xan')[1]).to be_empty
        expect(run('query', 'item', '/^(BLUE|glass) /')[1].map(&:last)).to eq(['blue sapphire', 'glass jar'])
        expect(run('query', 'item', 'name!=/diamond/')[1].size).to eq(2)
      end

      it 'shows family vault items under the account name' do
        expect(run('query', 'item', 'loc=fam')[1].map(&:first)).to eq(['Acct'])
      end

      it 'adds up items by type with a total' do
        headers, rows = run('sum', 'item', 'type=gem')
        expect(headers).to eq(%i[type qty item])
        expect(rows).to eq([['gem', 4, 'uncut diamond'], ['gem', 1, 'blue sapphire'], ['gem', 5, 'total']])
      end

      it 'adds up bank accounts with a grand total' do
        store.sync(:silver, { character_id: @xan }, %i[bank], [{ bank: 'Teras', amount: 5 }], 100)
        store.sync(:silver, { character_id: @bob }, %i[bank], [{ bank: 'Teras', amount: 7 }], 100)
        rows = run('sum', 'bank')[1]
        expect(rows.map { |r| r[0..1] }).to eq([['Teras', 12], ['grand total', 12]])
        expect(rows[0][2].split(', ')).to contain_exactly('Bob', 'Xanlin')
      end

      it 'lists event entries' do
        store.sync(:entries, { character_id: @xan }, %i[event], [{ event: 'Ebon Gate', amount: 2 }], 100)
        expect(run('query', 'entries', 'amount>0')[1].map { |r| r[0..2] }).to eq([['Xanlin', 'Ebon Gate', 2]])
      end

      it 'lists gemstones and who has each property' do
        gem_rows = parse.gemstones(CatalogSpec::GEM_LIST)
        store.sync(:gemstone, { character_id: @xan }, %i[slot jewel property], gem_rows, 100)
        store.sync(:gemstone, { character_id: @bob }, %i[slot jewel property], gem_rows.first(1), 100)
        headers, rows = run('query', 'gemstones', 'char=Xanlin')
        expect(headers).to eq(%i[name gem eq binding jewel properties])
        expect(rows.first[0..4]).to eq(['Xanlin', 1, true, 'greater', 'asymmetrical cerulean jewel'])
        expect(rows.first[5].split(', ')).to contain_exactly('Flare Resonance (5/5)', 'Lost Arcanum', 'Charged Presence')
        db[:gemstone_property].insert(mnemonic: 'flareres', rarity: 'common')
        flare = run('sum', 'gemstones', 'flare*')[1]
        expect(flare.map { |r| r[0..2] }).to eq([['Flare Resonance', 'common', 2]])
        expect(flare[0][3].split(', ')).to contain_exactly('Bob', 'Xanlin')
        expect(run('query', 'gemstones', 'rarity=common')[1].map { |r| r[0..1] }).to contain_exactly(['Xanlin', 1], ['Bob', 1])
        expect(run('query', 'gemstones', 'equipped=n')[1].map { |r| r[1] }).to eq([6, 7])
      end

      it 'counts carried items on the character list' do
        headers, rows = run('query', 'character')
        expect(rows.to_h { |r| [r[headers.index(:name)], r[headers.index(:inv)]] }).to eq('Bob' => 1, 'Xanlin' => 4)
      end
    end
  end

  describe 'CLI' do
    let(:cli) { catalog::CLI }

    it 'takes abbreviated actions and targets' do
      args = %w[q i golden]
      expect([cli.take(args, cli::ACTIONS), cli.take(args, cli::TARGETS), args]).to eq(['query', 'item', ['golden']])
      expect(cli.abbreviation('inv', cli::TARGETS)).to eq('inventory')
      expect(cli.abbreviation('l', cli::TARGETS)).to eq('locker')
      expect(%w[silver scrip].map { |w| cli.abbreviation(w, cli::TARGETS) }).to eq(%w[bank tickets])
    end

    it 'treats a whole target name with no action as a query of it' do
      expect(%w[item inv bank gemstones].map { |word| cli.command([word]) }).to eq([
                                                                                     ['query', nil, 'item'], ['query', nil, 'inventory'],
                                                                                     ['query', nil, 'bank'], ['query', nil, 'gemstones']
                                                                                   ])
      args = %w[i golden]
      expect([cli.command(args), args]).to eq([['query', nil, 'item'], %w[i golden]])
      args = %w[silver wand]
      expect([cli.command(args), args]).to eq([['query', nil, 'item'], %w[silver wand]])
      expect(cli.command(%w[export sum bank])).to eq(%w[export sum bank])
      expect(cli.command(%w[refresh])).to eq(['refresh', nil, 'all'])
    end

    it 'splits filters, extras and search words' do
      filters, extras = cli.parse(['t=gem', 'qty>5', 'c=Xan|Bob', 'orderby="qty-"', 'limit=3', 'golden', 'glim'])
      expect(filters).to eq([
                              { name: 'type', op: '=', value: 'gem' },
                              { name: 'amount', op: '>', value: 5 },
                              { name: 'character', op: '=', value: %w[Xan Bob] },
                              { name: 'search', op: '=', value: 'golden glim' }
                            ])
      expect(extras).to eq(orderby: 'qty desc', limit: 3)
    end

    it 'keeps a regex with spaces together' do
      filters, = cli.parse(['name=/blue', 'star/', 'gem'])
      expect(filters.map { |f| f[:value] }).to eq([/blue star/, 'gem'])
    end
  end

  describe 'Output' do
    it 'highlights matches through Lich::Messaging, and leaves plain text when the front end has no markup' do
      rows = [['Fry', 'pack > gift', 'weathered bronze disc']]
      xml = catalog::Output.table(%i[name path item], rows, highlight: /disc/i)
      plain = catalog::Output.table(%i[name path item], rows, highlight: /disc/i, markup: false)
      expect(xml[3]).to eq("Fry  | pack &gt; gift | weathered bronze <preset id='whisper'>disc</preset>")
      expect(plain[3]).to eq('Fry  | pack > gift | weathered bronze disc')
    end

    it 'shows a refresh time as a countdown' do
      expect(catalog::Output.countdown(1000 + 86_400 + 3600 + 120, 1000)).to eq('1d 01h 02m')
      expect([catalog::Output.countdown(0, 1000), catalog::Output.countdown(500, 1000)]).to eq(['', 'now'])
    end

    it 'shows change counts as numbers, not dates' do
      lines = catalog::Output.table(%i[table inserted updated deleted], [['lumnis', 0, 1, 0]], dates: [])
      expect(lines[3]).to eq('lumnis |        0 |       1 |       0')
    end

    it 'right-aligns numbers and marks flags' do
      lines = catalog::Output.table(%i[name qty m item], [['Xanlin', 1234, true, 'uncut diamond']])
      expect(lines[1]).to eq('name   |   qty | m | item')
      expect(lines[3]).to eq('Xanlin | 1,234 | Y | uncut diamond')
    end
  end
end
