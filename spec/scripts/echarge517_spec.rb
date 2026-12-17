# frozen_string_literal: true

# Spec for echarge517.lic's Parse module: the game replies it acts on for
# Charge Item (517), Phase (704), Elemental Detection (405), grot t'kel, scroll
# invoking and bard RECALL (gswiki pages, the lines ucharge.lic and
# chargeitem.lic act on, and lines from game logs), and the command options.

require_relative '../spec_helper'

module Echarge517Spec
  SOURCE_PATH = find_lic_source('echarge517.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  PARSE_SRC = extract_from_source(SOURCE, /^  module Parse\n.*?\n  end\n(?=\n  # One inventory item)/m,
                                  label: 'module Parse', source_path: SOURCE_PATH)

  module Harness; end
  Harness.module_eval(PARSE_SRC, SOURCE_PATH)
  Parse = Harness::Parse

  module Charging
    Parse = Echarge517Spec::Parse
  end
  Charging.module_eval(extract_lic_method(SOURCE, 'charge_item', source_path: SOURCE_PATH), SOURCE_PATH)
end

RSpec.describe 'echarge517.lic Parse' do
  parse = Echarge517Spec::Parse

  describe '.rub_result' do
    it 'reads the wiki success lines, with and without a count' do
      lines = ['You gesture over the pulsating orb while holding a blue crystal near it.',
               'A strand of pure essence leaps from the orb and onto the crystal!',
               'The blue crystal glows with a bright hue as the fingers of essence caress it.']
      expect(parse.rub_result(lines)).to eq([:added, nil])
      expect(parse.rub_result(['You successfully add 3 additional charges to the small statue.'])).to eq([:added, 3])
    end

    it 'does not take "Nothing else seems to happen." alone as a full item' do
      expect(parse.rub_result(['You do not have enough mana.', 'Nothing else seems to happen.']).first).to eq(:no_mana)
      expect(parse.rub_result(['You are unable to add any more charges.', 'Nothing else seems to happen.']).first).to eq(:full)
    end

    it 'puts a green flare ahead of everything else' do
      lines = ['You gesture over the pulsating orb while holding a blue crystal near it.',
               'A strand of pure essence leaps from the orb and onto the crystal!',
               'It flares a sickening green and then goes dim.']
      expect(parse.rub_result(lines).first).to eq(:greened)
    end

    it 'waits for the player reply when a bystander rub ends in a green flare' do
      bystander = ['Someone gestures over the pulsating orb while holding a hollowed small statue near it.',
                   'A strand of pure essence leaps from the orb and onto the statue!',
                   'It flares a sickening green and then goes dim.']
      expect(bystander.grep(parse::RUB_START)).to be_empty
      expect(parse.rub_result([bystander.last])).to eq([:unknown, nil])
      expect(parse.rub_result(["The orb isn't properly prepared for recharging.", bystander.last])).to eq([:not_ready, nil])
      expect('You gesture over the pulsating orb while holding a small statue near it.').to match(parse::RUB_START)
    end

    it 'reads the other outcomes' do
      expect(parse.rub_result(["The orb isn't properly prepared for recharging."]).first).to eq(:not_ready)
      expect(parse.rub_result(['You gesture over the pulsating orb while holding a blue crystal near it.',
                               'You are unable to properly channel the flows.']).first).to eq(:flows)
      expect(parse.rub_result(['What were you referring to?']).first).to eq(:no_orb)
      expect(parse.rub_result(['Something odd happens.']).first).to eq(:unknown)
      expect(parse.rub_result(nil).first).to eq(:no_reply)
    end
  end

  describe '.orb_result' do
    it 'reads casts at the orb' do
      expect(parse.orb_result(['You gesture at a pulsating orb.', 'It grows in size!', 'Cast Roundtime 3 Seconds.'])).to eq(:grew)
      expect(parse.orb_result(['You gesture at a pulsating orb.',
                               'It shines brightly for a moment, flickering in color and humming tones of enchantment!'])).to eq(:ready)
      expect(parse.orb_result(['The orb is already prepared for charging.'])).to eq(:ready)
      expect(parse.orb_result(['You are unable to concentrate completely.', 'The pulsating orb shrinks somewhat.'])).to eq(:slipped)
      expect(parse.orb_result(['The pulsating orb suddenly implodes into nothing but some lingering smoke!'])).to eq(:gone)
      expect(parse.orb_result(['The pulsating orb quickly implodes into oblivion.'])).to eq(:gone)
    end

    it 'sees a gem become an orb' do
      expect('The star ruby quickly expands into a blue pulsating orb!').to match(parse::MADE_ORB)
    end
  end

  describe '.pour_result' do
    it 'reads the grot t\'kel replies' do
      expect(parse.pour_result(['You pour your potion on the feystone.', 'You carefully work the liquid in until it is all absorbed.',
                                'That was the last drop.'])).to eq(:ok)
      expect(parse.pour_result(['You pour your potion on the ruby.', 'The potion evaporates.'])).to eq(:not_orb)
      expect(parse.pour_result(['You pour your potion on the ruby.'])).to eq(:unknown)
    end

    it 'ignores a bystander pour before the caster reply' do
      bystander = 'Someone attempts to work the liquid into the surface of the dried wiregrass ankle-cuff, but it quickly rolls off and evaporates.'
      success = 'You carefully work the liquid in until it is all absorbed.'
      expect(bystander).not_to match(parse::POUR_START)
      expect(parse.pour_result([bystander])).to eq(:unknown)
      expect(parse.pour_result([bystander, success])).to eq(:ok)
    end

    it 'recognizes an explicitly first-person evaporation without a pour preamble' do
      # Candidate wording based on the observed third-person response.
      failure = 'You attempt to work the liquid into the ruby, but it quickly rolls off and evaporates.'
      expect(failure).to match(parse::POUR_START)
      expect(parse.pour_result([failure])).to eq(:not_orb)
    end
  end

  describe '.phase_result' do
    it 'tells an orb gem from a normal one' do
      expect(parse.phase_result(['You gesture at a chunk of turbid aortic amber.',
                                 'The amber becomes somewhat insubstantial and appears lighter.'])).to eq(:orb)
      expect(parse.phase_result(['You gesture at a chunk of turbid aortic amber.',
                                 'A chunk of turbid aortic amber resists the effects of your magic!'])).to eq(:not)
      unshift = ['You gesture at a shifting turbid aortic amber.',
                 'Your turbid aortic amber flickers in and out of existence for a moment but then stabilizes.  It seems heavier.',
                 'Cast Roundtime 3 Seconds.']
      expect(parse.phase_result(unshift)).to eq(:unshifted)
      expect(parse.phase_result(['You gesture at a ruby.'])).to eq(:unknown)
      expect(parse.phase_result(['I could not find what you were referring to.'])).to eq(:missing)
    end
  end

  describe 'scrolls' do
    it 'reads an invoke, and a scroll that fades after it' do
      ok = ['  1d100: 87 + Modifiers: 380 == 467',
            'You raise the charred scroll and gesture to invoke the Phase spell.',
            'Sparks begin to fly between the charred scroll and your fingers.  With a sudden burst of enthusiasm, the sparks jump into your hand and a charged feeling surrounds you.']
      expect(parse.invoke_result(ok)).to eq([:ready, nil])
      faded = ok + ['As your voice fades, so too does the ink on the scroll, leaving a blank space where the Phase spell had previously been written.']
      expect(parse.invoke_result(faded)).to eq([:ready, 'Phase'])
      expect(parse.invoke_result(['You must be holding or wearing something off of which to invoke.']).first).to eq(:no_scroll)
      expect(parse.invoke_result(['Invoke which spell?  That is not a valid spell.']).first).to eq(:no_scroll)
      expect(parse.invoke_result(['You raise the charred scroll and gesture to invoke the Phase spell.']).first).to eq(:unknown)
      expect(ok.first).to match(parse::INVOKE_START)
    end

    it 'lists the spells a read shows' do
      lines = ['It takes you a moment to focus on the aged scroll.', 'On the aged scroll you see',
               '    (704) Phase in vibrant ink', '    (1102) Limb Repair']
      expect(parse.scroll_spells(lines)).to eq([[704, 'Phase', true], [1102, 'Limb Repair', false]])
      expect(lines.first).to match(parse::READ_START)
      expect(parse.scroll_spells(['There are 3 spells inscribed on the vellum.'])).to eq([])
    end
  end

  describe '.hindered?' do
    it 'sees a spell lost to armor' do
      lines = ['You gesture at a chunk of turbid aortic amber.',
               '[Spell Hindrance for some ensigiled cuirbouilli leathers is 6% with current Armor Use skill, d100= 5]',
               'Your armor prevents the spell from working correctly.',
               'Cast Roundtime 3 Seconds.']
      expect(parse.hindered?(lines)).to be_truthy
      expect(parse.hindered?(['You gesture at a chunk of turbid aortic amber.',
                              'A chunk of turbid aortic amber resists the effects of your magic!'])).to be_falsey
      expect(parse.hindered?(nil)).to be_falsey
    end
  end

  describe '.charges' do
    it 'reads the count and the wizard estimate' do
      lines = ['You sense that the small statue holds the spell Spirit Warding I with 12 charges.',
               "You estimate you're skilled enough to push this item to a maximum of 30 charges in a single session."]
      expect(parse.charges(lines)).to eq([12, 30])
      expect(parse.charges(['... with 1 charge.'])).to eq([1, nil])
      expect(parse.charges(nil)).to eq([nil, nil])
    end

    it 'reads the ceiling of a mage empowerable item' do
      lines = ['You gesture at a fire pearl inset platinum bracelet.',
               'You sense that the bracelet is a magic item that holds the spell "Prayer of Protection" with 14 charges.',
               'It is a mage empowerable item.',
               'You determine the inset platinum bracelet can hold an additional 401 charges.',
               'Given enough time, you feel as though you could push this item to 67 charges.']
      expect(parse.charges(lines)).to eq([14, 67])
      expect(parse.merchant_only?(lines)).to be_falsey
    end

    it 'knows an item only a merchant restores' do
      merchant = ['You gesture at a blue thanot amulet.',
                  'You sense that the amulet is a magic item that holds the spell "Call Familiar" with 29 charges.',
                  'You detect that a blue thanot amulet can be recharged to its original capacity by a merchant.',
                  'Cast Roundtime 3 Seconds.']
      expect(parse.merchant_only?(merchant)).to be_truthy
      expect(parse.charges(merchant)).to eq([29, nil])
      chargeable = ['You sense that the small statue holds the spell Spirit Warding I with 12 charges.',
                    "You estimate you're skilled enough to push this item to a maximum of 30 charges in a single session."]
      expect(parse.merchant_only?(chargeable)).to be_falsey
    end
  end

  describe 'command options' do
    it 'matches item names and reads --max' do
      expect(parse.name_matches?('small statue', 'stat')).to be_truthy
      expect(parse.name_matches?('backpack', 'pack')).to be_falsey
      expect(parse.name_matches?('heavy quartz orb', 'quartz orb')).to be_truthy
      expect(parse.max_option('small statue, quartz orb --max=20')).to eq(['small statue, quartz orb', 20])
      expect(parse.max_option('statue')).to eq(['statue', nil])
    end

    it 'splits a list of items with their targets' do
      expect(parse.item_specs('small statue 20, quartz orb')).to eq([['small statue', 20], ['quartz orb', nil]])
      expect(parse.item_specs('statue, cube --max=15')).to eq([['statue', 15], ['cube', 15]])
      expect(parse.item_specs('statue 10, cube --max=15')).to eq([['statue', 10], ['cube', 15]])
      expect(parse.item_specs('#204475777')).to eq([['#204475777', nil]])
      expect(parse.item_specs('  ')).to eq([])
    end

    it 'reads "gems" as the non-orb gems and "all" as every gem' do
      expect(parse.kind_word('orbs')).to eq('orb')
      expect(parse.kind_word('Orb')).to eq('orb')
      expect(parse.kind_word('gems')).to eq('not')
      expect(parse.kind_word('normal')).to eq('not')
      expect(parse.kind_word('unchecked')).to eq('unchecked')
      expect(parse.kind_word('all')).to eq('all')
      expect(parse.kind_word('rubies')).to be_nil
    end
  end

  describe '.item_info' do
    it 'reads a mage empowerable bracelet' do
      info = parse.item_info(['You gesture at a fire pearl inset platinum bracelet.',
                              'You sense that the bracelet is a magic item that holds the spell "Prayer of Protection" with 14 charges.',
                              'It is a mage empowerable item.',
                              'You determine the inset platinum bracelet can hold an additional 401 charges.',
                              'Given enough time, you feel as though you could push this item to 67 charges.'])
      expect(info).to eq({ 'spell' => 'Prayer of Protection', 'charges' => 14, 'ceiling' => 67, 'capacity' => 401,
                           'kind' => 'empowerable' })
    end

    it 'reads an enhancive crown' do
      info = parse.item_info(['You sense that the crown is a magic item that holds the spell "Elemental Defense I" with 20 charges.',
                              'You sense that the gold crown has enhancive properties.',
                              'It is a mage empowerable item.',
                              'You determine the gold crown can hold an additional 1260 charges.',
                              'Given enough time, you feel as though you could push this item to 524 charges.'])
      expect(info['kind']).to eq('empowerable')
      expect(info['enhancive']).to be_truthy
      expect(info.values_at('charges', 'ceiling', 'capacity')).to eq([20, 524, 1260])
    end

    it 'reads a rechargeable statue and its wear' do
      info = parse.item_info(['You sense that the statue is a magic item that holds the spell "Spirit Guard" with 3 charges.',
                              'It is a mage rechargeable item.',
                              "You estimate you're skilled enough to push this item to a maximum of 24 charges in a single session.",
                              'The statue can take a few more sessions, but is showing signs of wear.'])
      expect(info['kind']).to eq('rechargeable')
      expect(info['ceiling']).to eq(24)
      expect(info['wear']).to eq('The statue can take a few more sessions, but is showing signs of wear.')
    end

    it 'reads merchant-only, blank and standard items' do
      merchant = parse.item_info(['You sense that the amulet is a magic item that holds the spell "Call Familiar" with 29 charges.',
                                  'You detect that a blue thanot amulet can be recharged to its original capacity by a merchant.'])
      expect(merchant).to eq({ 'spell' => 'Call Familiar', 'charges' => 29, 'merchant' => true, 'kind' => 'merchant' })
      blank = parse.item_info(['You sense that this is a magical item.  There seems to be no spells or charges but the flows of essence are strangely attracted to it.  You estimate that it can contain an exceptional amount of mana and it is not well suited for duplicating.',
                               'You detect that a pointed rod can be recharged to its original capacity by a merchant.'])
      expect(blank['kind']).to eq('blank')
      expect(blank['mana']).to eq('exceptional')
      expect(blank['no_duplicate']).to be_truthy
      expect(blank['merchant']).to be_truthy
      expect(blank['spell']).to be_nil
      standard = parse.item_info(['You sense that the X holds the spell "Spirit Barrier" with 3 charges and it is not well suited for duplicating.'])
      expect(standard['kind']).to eq('standard')
    end

    it 'reads bard RECALL lines' do
      info = parse.item_info(["As you recall the bard's song, you feel a faint resonating vibration from the polished golden sun in your hand, and you learn something about it...",
                              "It is currently imbedded with the Phoen's Strength spell.",
                              'It has 40 charges.  It is empowered and can be charged for an additional 40.',
                              'It will persist after its last magical charge has been expended.'])
      expect(info).to eq({ 'spell' => "Phoen's Strength", 'charges' => 40, 'capacity' => 40, 'after_last' => 'persists',
                           'kind' => 'empowerable' })
      blank = parse.item_info(['It is a magical item which could be imbedded with a spell.', 'It has 0 charges.  It is rechargeable.'])
      expect(blank['kind']).to eq('rechargeable')
      expect(blank['charges']).to eq(0)
      expect(parse.item_info(["You are unable to recall the stone cube's loresong.  Perhaps a bard should work on it first?"])).to eq({})
      expect(parse.item_info(nil)).to be_nil
    end

    it 'reads a self-recharging pin and a reply 405 cannot read' do
      pin = parse.item_info(['You gesture at a gleaming knight pin.',
                             'You sense that the knight pin is a magic item that contains the Bravery spell with 4 charges out of total of 4 when fully charged.  It recharges a single use roughly every 360 minutes.'])
      expect(pin).to eq({ 'spell' => 'Bravery', 'charges' => 4, 'ceiling' => 4, 'recharge_minutes' => 360, 'kind' => 'self' })
      fog = parse.item_info(['You gesture at a crystal amulet.',
                             "The essence swirls as it flows in a fog of chaotic patterns around the amulet.  You can't make any sense from the patterns."])
      expect(fog).to eq({ 'kind' => 'unreadable' })
    end
  end

  it 'reloads without constant warnings' do
    expect { Echarge517Spec::Harness.module_eval(Echarge517Spec::PARSE_SRC, Echarge517Spec::SOURCE_PATH) }
      .not_to output.to_stderr
  end
end

RSpec.describe 'echarge517.lic shared-workshop charging' do
  subject(:charge) { script.charge_item(item, orb, 5) }

  let(:script) { Echarge517Spec::Charging }
  let(:item) { double('small statue', id: '200') }
  let(:orb) { double('recorded orb', id: '300') }
  let(:other_orb) { double('bystander orb', id: '301') }
  let(:shrink) { 'The pulsating orb shrinks somewhat.' }
  let(:bystander_cast) { ['Someone gestures over the pulsating orb while muttering a few arcane phrases.', shrink] }
  let(:added) { ['You successfully add 1 additional charge to the small statue.'] }

  before do
    allow(script).to receive(:to_right_hand).with(item).and_return(true)
    allow(script).to receive(:detect).with(item).and_return([3, 24, false])
    allow(script).to receive(:right_id).and_return(item.id)
    allow(script).to receive(:room_orbs).and_return([orb, other_orb])
    allow(script).to receive(:clear).and_return([])
  end

  it 'does not recast for a bystander shrink before or during a rub' do
    allow(script).to receive(:clear).and_return(bystander_cast, [])
    allow(script).to receive(:capture).with('rub #300', Echarge517Spec::Parse::RUB_START, use_fput: false)
                                      .and_return(added + bystander_cast, added)
    expect(script).not_to receive(:ready_orb)
    expect(charge).to eq([:at_limit, 3, 5, orb])
  end

  it 'rearms the only visible orb when it shrinks' do
    allow(script).to receive(:room_orbs).and_return([orb])
    allow(script).to receive(:clear).and_return([shrink], [])
    allow(script).to receive(:capture).and_return(added)
    expect(script).to receive(:ready_orb).with(orb).once.and_return(:ready)
    expect(charge).to eq([:at_limit, 3, 5, orb])
  end

  it 'rearms once when the recorded orb refuses a rub in a shared room' do
    allow(script).to receive(:capture).and_return(["The orb isn't properly prepared for recharging."])
    expect(script).to receive(:ready_orb).with(orb).once.and_return(:ready)
    expect(charge).to eq([:orb_unconfirmed, 3, 3, nil])
  end
end
