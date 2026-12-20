# frozen_string_literal: true

require 'socket'
require 'tmpdir'
require_relative '../spec_helper'

# Spec for ubersuite_webui_frontend.lic. The script draws one Lich WebUI page from a
# model (plain hashes built from the game each tick). Its modules are
# evaluated here, without the entry point that opens the window, and every
# page is built through the REAL lich-5 WebUI TreeBuilder from the local or
# CI-pinned checkout (see lich5_path in spec_helper.rb). TreeBuilder#build
# validates the whole tree against the WebUI schema exactly as a live
# refresh does, and one bad value (a negative width, a nil text) refuses
# the entire page, so "it builds" is the point. Every top-level name the
# script defines starts with UberSuite or USC_. Without a checkout the
# examples skip.
module UberSuiteWebUISpec
  SOURCE_PATH = find_lic_source('ubersuite_webui_frontend.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH)
  MODULES_SRC = extract_from_source(SOURCE, /\A.*?(?=^args = Script\.current\.vars)/m, label: 'modules', source_path: SOURCE_PATH)

  def self.load_webui
    root = lich5_path
    return false unless root && File.exist?(File.join(root, 'lib/webui.rb'))

    require File.join(root, 'lib/webui')
    true
  rescue LoadError => e
    warn "ubersuite_webui_frontend_spec: lich-5 WebUI did not load: #{e.message}"
    false
  end

  WEBUI = load_webui
  TOPLEVEL_BINDING.eval(MODULES_SRC, SOURCE_PATH) if WEBUI && !defined?(::UberSuiteWebUI)
  # A new character's empty settings store, inside the module (found before any
  # top-level CharSettings), so the saved defaults and migrations run as on a
  # first start.
  ::UberSuiteWebUI.const_set(:CharSettings, {}) if WEBUI && !::UberSuiteWebUI.const_defined?(:CharSettings, false)
  ART_DIR = Dir.mktmpdir('ubersuite_webui_frontend_spec')

  def self.suite = ::UberSuiteWebUI

  # The art the script draws for itself on first run (no optional packs).
  def self.art
    @art ||= suite::Art.ensure(ART_DIR, doll: nil).transform_values { |n| "/files/t/#{n}" }.merge(prefix: '/files/t/')
  end

  # A character who just logged in: nothing known yet.
  def self.fresh_model(**extra)
    { scale: 1.0, show: {}, today: 0, per_hour: 0, pulse: 0, room: nil, silver: 0, bounty: 0,
      health: [0, 0], mana: [0, 0], stamina: [0, 0], spirit: [0, 0], atp_next: 0, atp_total: 0,
      tp_value: 0, tp_text: '', mind_value: 0, mind_text: '', stance_value: 0, stance_text: '',
      enc_value: 0, enc_text: '', percentcap: 0.0, resources: nil, essence: nil, wounds: {},
      background: '#1b212d', design: 'l6', suite: {} }.merge(extra)
  end

  STATUSES = %w[stunned prone webbed asleep calmed frozen held].freeze
  BADGES = %w[bolt.stun down.prone web.web zzz.sleep moon.calm flake.frozen chain.held].freeze

  # A busy room: a fight, a group, wounds and effects.
  def self.busy_model(**extra)
    creature = lambda do |id, name, noun, target, statuses = [], badges = []|
      { id: id, name: name, full: name, noun: noun, icon: 'claw.creature', fam: 'troll', statuses: statuses,
        badges: badges, badge_emojis: [], badge_lich: [], hp: [40, 100], target: target, dead: false }
    end
    fresh_model(
      room: 1, health: [150, 300], mana: [20, 200], stamina: [90, 120], spirit: [8, 10],
      stance_value: 100, stance_text: 'defensive', mind_value: 40, mind_text: 'becoming numbed',
      wounds: { 'head' => [2, 0], 'leftArm' => [0, 3], 'rightLeg' => [1, 1] },
      suite: {
        hands: [['RIGHT', 'a steel broadsword', nil], ['LEFT', 'a wooden shield', nil], ['PREP', nil, nil]],
        room: { lich: '1', uid: '100', title: 'A Clearing', exits: %w[n s e w], extra: '' },
        players: { count: 2, list: [
          { name: 'Adventurer', icon: 'cross.cleric', prof: 'cleric', badges: [], group: true, tip: 'Adventurer - Cleric' },
          { name: 'Healer', icon: 'mend.empath', prof: 'empath', badges: ['bolt.stun'], group: false, tip: 'Healer - Empath' }
        ] },
        creatures: { counts: [['claw.creature', 3, 'Creatures'], ['hazard.hazard', 0, 'No hazards'], ['skull.dead', 1, 'Dead']],
                     lines: [],
                     list: [creature.('1', 'a cave troll', 'troll', true, STATUSES, BADGES),
                            creature.('2', 'a very long-named grizzled mountain troll chieftain', 'chieftain', false, %w[prone], %w[down.prone]),
                            creature.('3', 'a hill troll', 'troll', false),
                            { id: '4', name: 'a forest troll', noun: 'troll', icon: 'skull.dead', statuses: ['dead'], badges: [],
                              hp: nil, target: false, dead: true }] }
      }
    ).merge(extra)
  end

  # Builds the page as Lich::WebUI does on refresh; raises on any schema fault.
  def self.build(model, window: [1500, 900])
    tb = Lich::WebUI::TreeBuilder.new(owner: Object.new, page_id: 'ubersuite', title: 'UberSuite',
                                      root_props: { bare: true, theme: :dark, size: window })
    suite.render(tb, { window: window }.merge(model), art, Queue.new)
    tb.build
  end

  # Every layer of every composite on the validated page.
  def self.layers(model, window: [1500, 900])
    build(model, window: window).each.select { |c| c.type.to_s == 'composite' }.flat_map { |c| Array(c.props[:layers]) }
  end
end

RSpec.describe 'ubersuite_webui_frontend.lic' do
  before { skip 'needs a lich-5 checkout with WebUI (LICH5_PATH)' unless UberSuiteWebUISpec::WEBUI }

  let(:spec) { UberSuiteWebUISpec }
  let(:suite) { UberSuiteWebUISpec.suite }

  describe 'source' do
    it 'keeps the header within the repository scan window' do
      head = UberSuiteWebUISpec::SOURCE.byteslice(0, 20_000)
      expect(head).to include("\n=end")
      expect(head).to match(/^\s*Version: \d+\.\d+\.\d+$/)
      expect(head).to match(/^\s*game: Gemstone$/)
    end

    it 'matches the VERSION constant to the header' do
      header = UberSuiteWebUISpec::SOURCE[/^\s*Version: (\S+)$/, 1]
      expect(suite::VERSION).to eq(header)
    end
  end

  describe 'pages' do
    it 'draws a fresh character with no art packs in every layout' do
      (['l6'] + suite::BOARD_KEYS).each do |design|
        expect { spec.build(spec.fresh_model(design: design)) }.not_to raise_error, design
      end
    end

    it 'draws a busy room in every layout' do
      (['l6'] + suite::BOARD_KEYS).each do |design|
        expect { spec.build(spec.busy_model(design: design)) }.not_to raise_error, design
      end
    end

    it 'draws statuses as icons, emoji and text at both ends of the text size' do
      %w[icons emoji text].product([0.75, 2.0]).each do |mode, font|
        expect { spec.build(spec.busy_model(icons: mode, font: font)) }.not_to raise_error, "#{mode} #{font}"
      end
    end

    it 'draws the largest icons and text in every layout and window without a negative size' do
      sizes = { effects: 72, creatures: 72, players: 72 }
      (['l6'] + suite::BOARD_KEYS).product([[1500, 900], [640, 480], [320, 240]], [0.75, 2.0]).each do |design, window, font|
        tag = "#{design} #{window.inspect} font #{font}"
        all = spec.layers(spec.busy_model(design: design, font: font, icon_sizes: sizes), window: window)
        expect(all.size).to be > 50, tag
        bad = all.select do |l|
          %i[w h].any? { |k| (v = l[k]).is_a?(Numeric) && v.negative? }
        end
        expect(bad).to be_empty, "#{tag}: #{bad.first.inspect}"
      end
    end

    it 'draws every paper doll choice' do
      suite::DOLL_CHOICES.each do |doll|
        %w[male female].each do |gender|
          expect { spec.build(spec.busy_model(doll: doll, gender: gender)) }.not_to raise_error, "#{doll} #{gender}"
        end
      end
    end
  end

  describe 'the target row' do
    let(:target) { spec.busy_model[:suite][:creatures][:list].first }

    def target_row(width, creature)
      layers = []
      suite.in_window('creatures') { suite.target_row(layers, spec.art, creature, 0, width) }
      layers
    end

    it 'shows every status it has room for and counts the rest' do
      suite.apply_icon_sizes(spec.busy_model)
      Thread.current[:ubersuite_status] = 'icons'
      wide = target_row(600, target)
      expect(wide.count { |l| l[:kind] == :image && l[:w] == suite.target_badge_px }).to eq(UberSuiteWebUISpec::STATUSES.size)
      expect(wide.none? { |l| l[:kind] == :label && l[:text].to_s.start_with?('+') }).to be(true)

      narrow = target_row(190, target)
      more = narrow.find { |l| l[:kind] == :label && l[:text].to_s.start_with?('+') }
      shown = narrow.count { |l| l[:kind] == :image && l[:w] == suite.target_badge_px }
      expect(more).not_to be_nil
      expect(shown + more[:text].delete('+').to_i).to eq(UberSuiteWebUISpec::STATUSES.size)
    ensure
      Thread.current[:ubersuite_status] = nil
    end

    it 'names every status in its tip' do
      tip = target_row(190, target).find { |l| l[:kind] == :region }[:label]
      UberSuiteWebUISpec::STATUSES.each { |s| expect(tip).to include(s) }
    end
  end

  describe 'the AS/CS/DS/TD part' do
    offense = <<~TXT.lines
      Adventurer, your offensive stats are as follows:
        Attack Strength (AS):
               Blunt: 593 / 207
           Spell Aim: 428
        Casting Strength (CS):
          Minor Spiritual: 453
    TXT
    defense = <<~TXT.lines
      Adventurer, your defensive stats are as follows:
        Evade, Block, Parry, and Defense Strength (DS):
          Melee:
            Total: 528 DS, 22% avoidance
          Spell:
            Total: 610 DS, 11% avoidance
          Ranged:
            Total: 575 DS, 11% avoidance
        Target Defense (TD) and Cast vs. Armor (CvA):
            Generic = TD: +300 - CvA: -6 == 306
    TXT

    let(:stats) { UberSuiteCombatStats }

    before do
      stats.reset!
      stats.store(stats.parse_offense(offense), stats.parse_defense(defense), asked: true, stance: 0)
      stats.observe("You swing a mace at a troll!\n  AS: +832 vs DS: +300 with AvD: +1 + d100 roll: +5 = +538")
    end

    after do
      suite.settings.delete('combat-show')
      suite.settings.delete('combat-order')
    end

    # The board with the part on it and its right-click menu.
    def board_page
      spec.build(spec.busy_model(l6: suite.l6_view, styles: suite.style_view, dialog: suite.dialog_view,
                                 suite: spec.busy_model[:suite].merge(combat: suite.combat_state)))
    end

    def menu_item(tree, key)
      menu = tree.each.find { |c| c.props[:key] == 'l6cm_bonuses' }
      menu&.children&.find { |c| c.props[:key] == key }
    end

    it 'shows the reading and the average of the rolls seen' do
      cs = suite.combat_state
      pas = cs[:items].find { |i| i[:short] == 'pAS' }
      expect(pas[:cur]).to eq('593')
      expect(pas[:avg]).to eq('832')
    end

    it 'draws in every show and order, and the menu marks the one in use' do
      suite::COMBAT_SHOWS.product(suite::COMBAT_ORDERS).each do |show, order|
        suite.combat_set('combat-show', show)
        suite.combat_set('combat-order', order)
        tree = nil
        expect { tree = board_page }.not_to raise_error, "#{show} #{order}"
        expect(menu_item(tree, "cshow_#{show}").props[:checked]).to be(true), "#{show} #{order}"
        expect(menu_item(tree, "corder_#{order}").props[:disabled]).to eq(show != 'both'), "#{show} #{order}"
      end
    end

    it 'refuses a choice it does not know' do
      suite.combat_set('combat-show', 'sometimes')
      expect(suite.combat_state[:show]).to eq('both')
    end
  end

  describe 'the character manager (CHECK IN at an inn)' do
    let(:mgr) { UberSuiteCharManager }

    after { mgr.instance_variable_set(:@open, false) }

    it 'is open from its title until you check back out or a room shows' do
      mgr.instance_variable_set(:@open, false)
      mgr.observe("GEMSTONE IV CHARACTER MANAGER SYSTEM\nCharacter: Adventurer\n     4. Done\nEnter selection and press enter:\n")
      expect(mgr.open?).to be(true)
      mgr.observe('<style id="roomName" /><style id=""/><compass></compass><prompt time="1">I&gt;</prompt>')
      mgr.observe('That is not a valid skill number.')
      expect(mgr.open?).to be(true)
      mgr.observe('Leaving your room, you check back out of the Raging Thrak Inn, wander over to the front desk.')
      expect(mgr.open?).to be(false)
      mgr.observe('GEMSTONE IV CHARACTER MANAGER SYSTEM')
      mgr.observe("[Raging Thrak Inn, Front Desk]\nObvious exits: north")
      expect(mgr.open?).to be(false)
    end

    it 'opens only for the title on a line of its own, not for a player who says it' do
      stub_const('DownstreamHook', Class.new { def self.add(*) = nil; def self.remove(*) = nil })
      mgr.instance_variable_set(:@open, false)
      mgr.observe(%(<preset id='speech'>Mallory says</preset>, "GEMSTONE IV CHARACTER MANAGER SYSTEM"))
      mgr.observe('Mallory traces GEMSTONE IV CHARACTER MANAGER SYSTEM in the dirt.')
      expect(mgr.open?).to be(false)
      mgr.start(['Mallory says, "GEMSTONE IV CHARACTER MANAGER SYSTEM"'])
      expect(mgr.open?).to be(false)
      mgr.observe("<output class=\"mono\"/>\nGEMSTONE IV CHARACTER MANAGER SYSTEM\nCharacter: Adventurer\n")
      expect(mgr.open?).to be(true)
    ensure
      mgr.stop
    end

    it 'holds the AS/CS/DS/TD reading while it is open' do
      mgr.instance_variable_set(:@open, true)
      allow(suite).to receive(:combat_shown?).and_return(true)
      expect(UberSuiteCombatStats).not_to receive(:tick)
      suite.combat_tick
    end
  end

  describe 'the ROUNDTIME part' do
    let(:end_ms) { 1_900_000_000_000 }

    def clock(total, ends) = { clock: true, total: total, start_ms: ends - (total * 1000), end_ms: ends }

    def rt_layers(rt, width = 170, height = 84)
      suite.l6_part_layers('rt', { rt: { layout: 'auto', cast_on: true }.merge(rt) }, spec.art, width, height)
    end

    # The part alone in a composite, validated as a refresh validates it.
    def validate(layers)
      tb = Lich::WebUI::TreeBuilder.new(owner: Object.new, page_id: 'rt', title: 'RT', root_props: { bare: true })
      tb.composite(key: 'rt', width: 170, height: 84, layers: layers)
      tb.build
    end

    after { suite.instance_variable_set(:@rt_clock, nil) }

    it 'steps its rings and seconds where the WebUI has no time-driven layers' do
      suite.instance_variable_set(:@rt_clock, false)
      gauge = { secs: 3, total: 5, step: (3 / 5.0 * suite::RtArt::DIAL_STEPS).ceil }
      layers = rt_layers(style: 'dial', hard: gauge, cast: { secs: 0, step: 0, total: 0 })
      expect(layers.select { |l| l[:kind] == :label }.map { |l| l[:text] }).to include('3')
      expect(layers.none? { |l| l.key?(:sweep) || l.key?(:countdown) || l.key?(:shown_until) }).to be(true)
      expect { validate(layers) }.not_to raise_error
    end

    it 'hands the countdown to the browser clock in every look' do
      rt = { hard: clock(5, end_ms), cast: clock(10, end_ms + 3000) }
      suite::RT_STYLES.each do |style|
        layers = rt_layers(rt.merge(style: style))
        counts = layers.select { |l| l[:countdown] }
        expect(counts.map { |l| l[:countdown] }).to eq([{ end: end_ms }, { end: end_ms + 3000 }]), style
        # Each drawn layer has its time: the running look until the end, the
        # idle look from it, and a block or sand frame inside that window.
        drawn = layers.select { |l| %i[image label bar].include?(l[:kind]) }
        expect(drawn.all? { |l| l[:shown_until] || l[:shown_from] }).to be(true), style
        expect(drawn.all? { |l| !(l[:shown_until] && l[:shown_from]) || l[:shown_from] < l[:shown_until] }).to be(true), style
        expect(drawn.select { |l| l[:shown_from] && !l[:shown_until] }.map { |l| l[:shown_from] }.uniq).to eq([end_ms, end_ms + 3000]), style
      end
      ring = rt_layers(rt.merge(style: 'dial')).select { |l| l[:sweep] }
      expect(ring.map { |l| l[:sweep] }).to eq([{ start: end_ms - 5000, end: end_ms }, { start: end_ms - 7000, end: end_ms + 3000 }])
    end

    it 'holds the gauge still for the whole roundtime, so the page is not redrawn as it counts' do
      allow(suite).to receive(:rt_clock?).and_return(true)
      offset = 0.0
      stub_const("XMLData", Module.new)
      XMLData.define_singleton_method(:server_time_offset) { offset }
      suite.instance_variable_set(:@rt_seen, nil)
      ends = Time.now.to_f + 4.6
      first = suite.rt_gauge(:hard, ends)
      expect(first).to include(clock: true, total: 5)
      offset = 0.3
      expect(suite.rt_gauge(:hard, ends)).to eq(first)
      offset = -5.0
      expect(suite.rt_gauge(:hard, ends)).to eq(secs: 0, step: 0, total: 5)
    end

    it 'validates its time-driven layers where the WebUI has them' do
      skip 'this lich-5 checkout has no time-driven composite layers' unless suite.rt_clock?

      rt = { hard: clock(5, end_ms), cast: clock(10, end_ms + 3000) }
      suite::RT_STYLES.each do |style|
        expect { validate(rt_layers(rt.merge(style: style))) }.not_to raise_error, style
      end
    end
  end

  describe 'buff and debuff rings' do
    let(:end_ms) { 1_900_000_000_000 }
    let(:timed) do
      { name: 'Bleeding', icon: 'drop.debuff', color: :debuff, time: ' ', tip: 'Bleeding: ends at 1:00:00 PM',
        clock: { start_ms: end_ms - 20_000, end_ms: end_ms } }
    end
    let(:posture) { { name: 'Sitting', icon: 'chair.posture', color: :posture, time: '', tip: 'Sitting' } }

    after { suite.instance_variable_set(:@fx_clock, nil) }

    it 'turns the ring and counts the time by the browser clock' do
      layers = []
      suite.effects_icons(layers, spec.art, 0, 1, [timed, posture], 'fx', 'none', 300, nil, nil, 'buffs')
      ring = layers.find { |l| l[:sweep] }
      expect(ring[:sweep]).to eq(start: end_ms - 20_000, end: end_ms)
      expect(ring[:src]).to end_with(suite::Icons.ring_name(suite::Icons::RING_STEPS))
      expect(layers.count { |l| l[:kind] == :image && l[:src].end_with?(suite::Icons.ring_name(0)) }).to eq(1)
      expect(layers.select { |l| l[:countdown] }.map { |l| l[:countdown] }).to eq([{ end: end_ms, format: 'compact' }])
      text = []
      suite.effects_text(text, 0, 60, [timed, posture], 'fx', 'none', 300, nil, nil)
      expect(text.select { |l| l[:countdown] }.map { |l| l[:countdown] }).to eq([{ end: end_ms, format: 'compact' }])
    end

    it 'keeps the stepped ring and time where the WebUI cannot count compact times' do
      stepped = timed.except(:clock).merge(ring: 12, time: '10s')
      layers = []
      suite.effects_icons(layers, spec.art, 0, 1, [stepped], 'fx', 'none', 300, nil, nil, 'buffs')
      expect(layers.none? { |l| l[:sweep] || l[:countdown] }).to be(true)
      expect(layers.map { |l| l[:text] }).to include('10s')
    end

    it 'validates where the WebUI has the compact countdown' do
      skip 'this lich-5 checkout has no compact countdown' unless suite.fx_clock?

      %w[icons emoji text].each do |mode|
        model = spec.busy_model(icons: mode)
        model[:suite][:effects] = [timed, posture]
        expect { spec.build(model) }.not_to raise_error, mode
      end
    end
  end

  describe 'Tab in the command line' do
    let(:settings) { suite.settings }

    after { settings.delete('tab-target') }

    def tab(map) = map.find { |k| k[:code] == 'Tab' && k[:state].zero? }

    it 'is handed over while the command line has the focus, unless switched off' do
      expect(tab(suite.macro_keymap(recall: true))).to eq(code: 'Tab', state: 0, in_text: true)
      expect(tab(suite.macro_keymap(recall: false))).to be_nil
      settings['tab-target'] = false
      expect(tab(suite.macro_keymap(recall: true))).to be_nil
    end

    it 'sends TARGET NEXT, and Shift+Tab is left to move the focus' do
      expect(suite).to receive(:macro_send).with('target next').once
      suite.macro_pressed('Tab', 0)
      suite.macro_pressed('Tab', 1)
    end
  end

  describe 'SETTINGS and the dialogs' do
    let(:settings) { suite.settings }

    before do
      allow(suite).to receive(:msg)
      allow(suite).to receive(:voice_names).and_return([])
    end

    after do
      suite.dialog_close
      %w[dialog-geo rt-style rt-layout story-times story-buffer creature-icons background on-top].each { |k| settings.delete(k) }
    end

    # The dialog as the page draws it, through the real builder.
    def dialog_tree(page_w = 1400)
      tb = Lich::WebUI::TreeBuilder.new(owner: Object.new, page_id: 't', title: 't')
      tb.overlay(key: 'l6', positioned: true) { UberSuiteWebUISpec.suite.dialog_box(self, Queue.new, UberSuiteWebUISpec.suite.dialog_view, 1.0, page_w, 900, page_w) }
      tb.build.each.to_h { |c| [c.props[:key].to_s, c] }
    end

    def box(tree, kind) = tree.find { |k, _| k.start_with?("dlg_#{kind}_") }.last

    it 'has a tab for the whole window and for each part, each option once' do
      suite.dialog_open('settings')
      v = suite.dialog_view
      names = v[:sections].map { |s| s[:name] }
      expect(names.first).to eq('Whole window')
      expect(names).to include('Story', 'Command line', 'Bars', 'Doll', 'Creatures', 'Roundtime', 'AS/CS/DS/TD', 'Map', 'Screen reader')
      keys = suite.settings_section_fields(v[:sections]).map { |f| f[:key] }
      expect(keys).to eq(keys.uniq)
      expect(keys).to include('design', 'font-scale', 'links', 'story-times', 'rt-style', 'combat-order', 'quick-look', 'reader-rate')
      expect(keys).not_to include('display-silver', 'display-bounty', 'display-room', 'display-atp', 'display-tp', 'display-percentcap')
      whole = v[:sections].first
      expect(suite.settings_section_fields([whole]).map { |f| f[:key] }.grep(/\Astory-/)).to be_empty
      expect(dialog_tree["dlg_stabs_#{v[:rev]}"].props[:vertical]).to be(true)
    end

    it 'offers message formatting and the familiar speech copy as two choices' do
      suite.dialog_open('settings')
      feeds = suite.dialog_view[:sections].find { |s| s[:name] == 'Speech and feeds' }
      expect(suite.settings_section_fields([feeds]).map { |f| f[:key] }).to include('messaging', 'familiar-speech')
      expect(suite::SETTINGS_AT_START).to include('messaging', 'familiar-speech')
    end

    it 'hooks the stream only for what is switched on' do
      hooks = {}
      hook_class = Class.new do
        define_singleton_method(:add) { |name, action, **_how| hooks[name] = action }
        define_singleton_method(:remove) { |name| hooks.delete(name) }
      end
      stub_const('DownstreamHook', hook_class)
      messaging = ::UberSuiteMessaging
      line = "Arlen just bit the dust!\n"
      allow(messaging).to receive(:messaging_transform).and_return('marked')
      allow(messaging).to receive(:messaging_frontend_text) { |text| text }

      messaging.start(mark_messages: false, familiar_speech: false)
      expect(hooks).to be_empty
      messaging.start(mark_messages: true, familiar_speech: false)
      expect(hooks.values.first.call(line)).to eq('marked')
      stub_const('UberSuiteMessaging::MESSAGING_SAGA_FRONTEND', true)
      messaging.start(mark_messages: false, familiar_speech: true)
      expect(hooks.values.first.call(line)).to eq(line)
    ensure
      messaging&.stop
    end

    it 'keeps each value as its field takes it on Okay' do
      suite.dialog_open('settings')
      suite.dialog_handle([:dialog, :ok, { 'rt-style' => 'blocks', 'rt-layout' => 'sideways', 'story-times' => true,
                                           'story-buffer' => 999_999, 'creature-icons' => 30.4, 'background' => 'nonsense' }])
      expect(settings['rt-style']).to eq('blocks')
      expect(settings['rt-layout']).not_to eq('sideways')
      expect(settings['story-times']).to be(true)
      expect(settings['story-buffer']).to eq(suite::STORY_KEEP_RANGE.last)
      expect(settings['creature-icons']).to eq(30)
      expect(settings['background']).not_to eq('nonsense')
      expect(suite.dialog_view).to be_nil
    end

    it 'moves a dialog by its title and grows it by its corner, and remembers both' do
      suite.dialog_open('settings')
      x0, y0 = box(dialog_tree, 'settings').placement.values_at(:x, :y)
      suite.l6_handle([:l6, :press, 'dlg', :dlg_move, 500, 40, 1.0, 0, 0, 1])
      expect(suite.l6_handle([:l6, :release, 580, 90])).to eq(:dialog)
      expect(box(dialog_tree, 'settings').placement.values_at(:x, :y)).to eq([x0 + 80, y0 + 50])
      suite.l6_handle([:l6, :press, 'dlg', :dlg_size, 900, 600, 1.0, 0, 0, 1])
      suite.l6_handle([:l6, :release, 1000, 800])
      tree = dialog_tree
      expect(box(tree, 'settings').props[:width]).to eq(suite::DIALOG_W + 100)
      expect(tree['dlg_ss_0'].props[:height]).to eq(suite::SETTINGS_SCROLL_H + 200)
      suite.dialog_close
      suite.dialog_open('settings')
      expect(suite.dialog_view[:geo]).to include(w: suite::DIALOG_W + 100, grow: 200)
      suite.l6_handle([:l6, :press, 'dlg', :dlg_move, 500, 40, 1.0, 0, 0, 2])
      expect(suite.dialog_view[:geo]).to be_nil
    end

    it 'builds every dialog moved and grown' do
      settings['dialog-geo'] = suite::DIALOG_TITLES.keys.to_h { |k| [k, { 'x' => 10, 'y' => 10, 'w' => 900, 'grow' => 300 }] }
      (suite::DIALOG_TITLES.keys - ['training']).each do |kind|
        suite.dialog_close
        suite.dialog_open(kind)
        tree = dialog_tree
        expect(tree).to include('dlg_move', 'dlg_size')
        expect(box(tree, kind).props[:width]).to eq(900), kind
        # Taller too: its list or box by the 300 pixels, or blank room above the buttons.
        tall = tree.values.any? { |c| c.type.to_s == 'scroll' && c.props[:height].to_i >= 300 }
        expect(tall || tree['dlg_spacer']&.props&.dig(:height) == 300).to be(true), kind
      end
    end

    it 'takes a colour pasted into the colour box without Enter' do
      suite.dialog_open('highlights')
      suite.dialog_handle([:dialog, :select, suite::STORY_PRESET_TABLE.keys.index('exits')])
      paste = lambda do |value|
        q = Queue.new
        tb = Lich::WebUI::TreeBuilder.new(owner: Object.new, page_id: 't', title: 't')
        tb.overlay(key: 'l6', positioned: true) { UberSuiteWebUISpec.suite.dialog_box(self, q, UberSuiteWebUISpec.suite.dialog_view, 1.0, 1400, 900, 1400) }
        tb.build
        _, change = tb.bindings.find { |(cid, event), _| cid.include?('text_input:dlg_hex_') && event.to_s == 'change' }
        change.call(Struct.new(:payload).new({ value: value }))
        suite.dialog_handle(q.pop) until q.empty?
        suite.dialog_view[:presets]['exits']['color']
      end
      expect(paste.call('#7faaff')).to eq('#7faaff')
      expect(paste.call(' 3366CC ')).to eq('#3366cc')
      expect(paste.call('#7fa')).to eq('#3366cc') # a part of a colour waits
      expect(suite.dialog_view[:error]).to be_nil
      suite.dialog_handle([:dialog, :ok, {}])
      expect(suite.story_presets['exits']['color']).to eq('#3366cc')
    ensure
      settings.delete('presets')
    end
  end

  describe 'the resolution layouts' do
    it 'keeps the fight around the story: roundtime under the bars, every part but Bigshot on the large ones' do
      suite::BOARDS.each do |key, _name, _kind, width, height|
        r = suite.board_defaults(key)
        board_h = height - suite::BOARD_CHROME - suite::L6_TOP
        expect(r.values.all? { |x, y, w, h| x >= 0 && y >= 0 && x + w <= width && y + h <= board_h }).to be(true), key
        expect(r.keys).to include('story', 'prompt', 'bars', 'rt', 'doll', 'creatures', 'hazards'), key
        expect(r['rt'][0]).to eq(r['bars'][0]), key
        expect(r).not_to have_key('bigshot')
        expect(r.keys.sort).to eq((suite::L6_IDS - %w[bigshot]).sort), key unless suite::BOARDS_SMALL.include?(key)
      end
      expect(suite::BOARD_KEYS).to include('d3840x2160', 'v2160x3840')
    end
  end

  describe 'bounty button navigation' do
    let(:creatures) { UberSuiteCreatures }
    let(:commands) { [] }
    let(:messages) { [] }

    before do
      stub_const('Script', LichStub::Script)
      allow(Script).to receive(:running).and_return([])
      allow(creatures).to receive(:running?).with('go2').and_return(false)
      allow(creatures).to receive(:refresh_bounty_ui)
      allow(creatures).to receive(:put) { |command| commands << command }
      allow(creatures).to receive(:respond) { |message| messages << message }
    end

    def click_bounty_button(command)
      previous = %i[@own_creatures @creature_clock].to_h { |key| [key, suite.instance_variable_get(key)] }
      suite.instance_variable_set(:@own_creatures, true)
      suite.instance_variable_set(:@creature_clock, {})
      allow(creatures).to receive(:bounty_action_cmd).and_return(command)
      suite.handle_region('cw_action').value
    ensure
      previous.each { |key, value| suite.instance_variable_set(key, value) }
    end

    it 'stows and asks after a successful guild trip only' do
      npc = double('taskmaster')
      allow(creatures).to receive(:find_origin_turnin_npc).and_return(npc)
      allow(creatures).to receive(:ask_bounty_and_sync) { |target| commands << [:ask, target] }
      allow(Script).to receive(:run).with('go2', 'advguild').and_return(nil, double('finished go2'))

      click_bounty_button('*cwguild')
      refused_commands = commands.dup
      commands.clear
      click_bounty_button('*cwguild')

      expect([refused_commands, commands]).to eq([[], ['stow all', [:ask, npc]]])
      expect(messages).to contain_exactly(/go2 did not start.*press the bounty button again/)
    end

    it 'stops before stowing or looking for the gem dealer when go2 misses the configured shop' do
      previous = %i[@cw_bounty_task_type @cw_bounty_location].to_h { |key| [key, creatures.instance_variable_get(key)] }
      creatures.instance_variable_set(:@cw_bounty_task_type, :gem)
      creatures.instance_variable_set(:@cw_bounty_location, 'Cold River')
      stub_const('Room', class_double('Room', current: double('wrong room', id: 1, uid: [2], title: 'Wrong room')))
      allow(creatures).to receive(:capture_gem_origin_context)
      allow(creatures).to receive(:find_origin_gem_npc)
      allow(Script).to receive(:run).with('go2', 'u7503259').and_return(double('finished go2'))

      click_bounty_button('*cwgem')

      expect(commands).to be_empty
      expect(creatures).not_to have_received(:find_origin_gem_npc)
      expect(messages).to contain_exactly(/go2 did not reach u7503259.*press the bounty button again/)
    ensure
      previous.each { |key, value| creatures.instance_variable_set(key, value) }
    end
  end

  describe 'the BIGSHOT part' do
    let(:dir) { Dir.mktmpdir('bigshot_profiles') }
    let(:shown) { { rects: { 'bigshot' => [0, 0, 260, 240] } } }

    before do
      stub_const('UserVars', LichStub::UserVars)
      LichStub::UserVars.reset!
      LichStub::UserVars.op = { 'profile_current' => 'DeadPits', 'hunting_room_id' => '200' }
      File.write(File.join(dir, 'Kresh Warrens.yaml'), { 'hunting_room_id' => '100' }.to_yaml)
      File.write(File.join(dir, 'DeadPits.yaml'), { 'hunting_room_id' => '200' }.to_yaml)
      allow(suite).to receive(:bigshot_dir).and_return(dir)
      allow(suite).to receive(:msg)
      suite.instance_variable_set(:@bigshot_profiles, nil)
    end

    after { FileUtils.rm_rf(dir) }

    def wait_idle
      100.times { break unless suite.instance_variable_get(:@bigshot_busy); sleep 0.01 }
    end

    def validate(layers)
      tb = Lich::WebUI::TreeBuilder.new(owner: Object.new, page_id: 'bs', title: 'BS', root_props: { bare: true })
      tb.composite(key: 'bs', width: 260, height: 240, layers: layers)
      tb.build
    end

    it 'starts hidden and costs nothing while hidden' do
      expect(suite.l6_default_on?('bigshot')).to be(false)
      expect(suite.bigshot_state({ rects: {} })).to be_nil
    end

    it 'lists the profiles, the one in use lit, and builds' do
      allow(suite).to receive(:bigshot_scripts).and_return([nil, nil])
      s = suite.bigshot_state(shown)
      expect(s[:profiles]).to eq(['DeadPits', 'Kresh Warrens'])
      layers = suite.l6_part_layers('bigshot', { bigshot: s }, spec.art, 260, 240)
      keys = layers.select { |l| l[:kind] == :region }.map { |l| l[:key] }
      expect(keys).to eq(%w[bgs_hunt bgs_setup bgs_p_0 bgs_p_1])
      expect { validate(layers) }.not_to raise_error
    end

    it 'loads a profile whose name has spaces' do
      allow(suite).to receive(:bigshot_scripts).and_return([nil, nil])
      suite.bigshot_state(shown)
      suite.handle_region('bgs_p_1')
      wait_idle
      expect(LichStub::UserVars.op).to include('profile_current' => 'Kresh Warrens', 'hunting_room_id' => '100')
    end

    it 'restarts a hunting bigshot with the profile picked, as it was started' do
      hunt = double('bigshot', name: 'bigshot', vars: ['bounty', 'bounty'])
      allow(suite).to receive(:bigshot_scripts).and_return([hunt, nil])
      allow(suite).to receive(:bigshot_stop)
      allow(suite).to receive(:bigshot_start)
      suite.bigshot_state(shown)
      suite.handle_region('bgs_p_1')
      wait_idle
      expect(suite).to have_received(:bigshot_stop)
      expect(suite).to have_received(:bigshot_start).with(['bounty'])
      expect(LichStub::UserVars.op['profile_current']).to eq('Kresh Warrens')
    end

    it 'reports a refused profile restart and clears the busy state' do
      hunt = double('stopping bigshot', name: 'bigshot', vars: ['bounty', 'bounty'])
      stub_const('Script', LichStub::Script)
      allow(Script).to receive(:running).and_return([hunt], [hunt], [hunt], [])
      allow(hunt).to receive(:kill)
      allow(hunt).to receive(:join).with(suite::BIGSHOT_STOP_WAIT).and_return(nil)
      allow(suite).to receive(:start_script).with('bigshot', ['bounty']).and_return(nil)

      suite.bigshot_state(shown)
      suite.handle_region('bgs_p_1').value

      expect(hunt).to have_received(:join).with(suite::BIGSHOT_STOP_WAIT)
      expect(suite).to have_received(:start_script).with('bigshot', ['bounty'])
      expect(suite).to have_received(:msg).with(/Bigshot did not start.*press HUNT again/).once
      expect(suite.bigshot_state(shown)[:busy]).to be_nil
    end

    it 'dims SETUP while hunting and answers a click without starting setup' do
      allow(suite).to receive(:bigshot_scripts).and_return([double('hunting bigshot'), nil])
      allow(suite).to receive(:start_script)

      state = suite.bigshot_state(shown)
      layers = suite.l6_part_layers('bigshot', { bigshot: state }, spec.art, 260, 240)
      suite.handle_region('bgs_setup')

      expect { validate(layers) }.not_to raise_error
      expect(layers).to include(a_hash_including(text: 'SETUP', foreground: suite.rgb(150, 158, 172, 0.5)))
      expect(layers).to include(a_hash_including(key: 'bgs_setup', label: 'Stop hunting first.', activates: true))
      expect(suite).to have_received(:msg).with('Stop hunting first.').once
      expect(suite).not_to have_received(:start_script)
    end

    it 'leaves the settings alone while bigshot\'s setup window is open' do
      allow(suite).to receive(:bigshot_scripts).and_return([nil, double('setup')])
      suite.bigshot_state(shown)
      suite.handle_region('bgs_p_1')
      wait_idle
      expect(LichStub::UserVars.op['profile_current']).to eq('DeadPits')
    end
  end

  describe 'paper dolls' do
    it 'centres each figure in its part' do
      %w[male female outline robed custom].each do |kind|
        d = suite::DOLLS.fetch(kind)
        width = (d[:box][2] - d[:box][0]) * suite.doll_scale(kind)
        left = suite.doll_left(kind)
        expect((suite::DOLL_AREA_W - width - (2 * left)).abs).to be <= 1.0, kind
      end
    end

    it 'picks the silhouette that matches the character, and a drawn doll without the pack' do
      expect(suite.doll_choice('auto')).to eq('auto')
      expect(suite::DOLL_CHOICES).to include('male', 'female', 'outline', 'robed', 'custom', 'figure')
    end
  end

  describe 'as the launcher frontend' do
    # The switch at the top of the module, run again as a fresh start would.
    let(:switch) { UberSuiteWebUISpec::SOURCE.delete("\r")[/^  if \$frontend\.to_s == FRONTEND_ENTRY .*?^  end$/m] }
    let(:frontend) { Module.new { class << self; attr_accessor :client; end } }

    around do |example|
      saved = [$frontend, ARGV.dup]
      example.run
    ensure
      $frontend = saved[0]
      ARGV.replace(saved[1])
    end

    before do
      stub_const('Lich::Common::Frontend', frontend)
      Lich.define_singleton_method(:log) { |*| nil } unless Lich.respond_to?(:log)
    end

    it 'reports Saga once started from the UberSuite entry, and a restarted suite still knows' do
      $frontend = 'ubersuite'
      suite.module_eval(switch)
      expect(frontend.client).to eq('saga')
      $frontend = 'saga' # what Frontend.client= does in Lich
      expect(suite.frontend_entry?).to be(true)
      expect(suite.sole_frontend?).to be(true)
    end

    it 'leaves every other frontend as it is' do
      $frontend = 'stormfront'
      ARGV.replace([])
      suite.module_eval(switch)
      expect(frontend.client).to be_nil
      expect(suite.frontend_entry?).to be(false)
      expect(suite.sole_frontend?).to be(false)
    end
  end

  describe 'picking a bigshot profile while hunting' do
    let(:dir) { Dir.mktmpdir('ubersuite_bigshot_spec') }
    let(:hunt) { double('bigshot', vars: ['bigshot quick', 'quick'], kill: nil) }
    let(:uservars) { Struct.new(:op).new(:untouched) }

    before do
      stub_const('UserVars', uservars)
      allow(suite).to receive(:bigshot_dir).and_return(dir)
      allow(suite).to receive(:bigshot_scripts).and_return([hunt, nil])
      allow(suite).to receive(:settings).and_return({})
      allow(suite).to receive(:bigshot_job) { |_doing, &blk| blk.call }
      allow(suite).to receive(:bigshot_stop) { hunt.kill }
      allow(suite).to receive(:bigshot_start)
      allow(suite).to receive(:msg)
    end

    after { FileUtils.rm_rf(dir) }

    it 'leaves bigshot hunting when the profile cannot be read' do
      File.write(File.join(dir, 'bad.yaml'), "a: [unclosed\n")
      suite.bigshot_pick('bad')
      suite.bigshot_pick('gone')
      expect(hunt).not_to have_received(:kill)
      expect(suite).not_to have_received(:bigshot_start)
      expect(uservars.op).to eq(:untouched)
      expect(suite).to have_received(:msg).with(/could not be read/).twice
    end

    it 'stops, loads and starts again with a profile it can read' do
      File.write(File.join(dir, 'good.yaml'), { 'hunting_stance' => 'offensive' }.to_yaml)
      suite.bigshot_pick('good')
      expect(hunt).to have_received(:kill)
      expect(uservars.op).to include('hunting_stance' => 'offensive', 'profile_current' => 'good')
      expect(suite).to have_received(:bigshot_start).with(['quick'])
    end
  end

  describe 'the befriend list request' do
    after do
      suite.instance_variable_get(:@friends_thread)&.kill
      %i[@friends_thread @friends_due @friends_asked].each { |v| suite.instance_variable_set(v, nil) }
    end

    # A hook calls friends_fetch on Lich's thread; a thread started there is not the script's.
    it 'starts no thread where it is asked for; the loop does, once it is due' do
      asked = []
      allow(suite).to receive(:friends_ask) { |c| asked << c; [] }
      allow(suite).to receive(:settings).and_return({})
      allow(suite).to receive(:save_settings)
      suite.instance_variable_set(:@friends_thread, nil)
      suite.friends_fetch(delay: 30)
      expect(suite.instance_variable_get(:@friends_thread)).to be_nil
      suite.friends_tick
      expect(suite.instance_variable_get(:@friends_thread)).to be_nil
      suite.friends_fetch
      suite.friends_tick
      suite.instance_variable_get(:@friends_thread).join(2)
      expect(asked).to eq(['befriend list all'])
      expect(suite.instance_variable_get(:@friends_due)).to be_nil
    end
  end

  describe 'the Frontends tab entry' do
    let(:dir) { Dir.mktmpdir('ubersuite_frontend_spec') }
    let(:path) { File.join(dir, 'ubersuite_webui', 'connector.rb') }
    let(:other) { { 'label' => 'Mine', 'command' => 'mine.exe', 'arguments' => [], 'capabilities' => [] } }
    # Lich's FrontendSettings, as far as the suite uses it: the whole file read and replaced.
    let(:settings) do
      Class.new do
        attr_reader :conf

        def initialize(conf) = @conf = conf
        def load! = Marshal.load(Marshal.dump(@conf))
        def replace!(builtins:, custom:) = @conf = { 'version' => 1, 'builtins' => builtins, 'custom' => custom }
      end.new({ 'version' => 1, 'builtins' => { 'wrayth' => { 'command' => 'w.exe' } }, 'custom' => { 'mine' => other } })
    end

    before do
      allow(suite).to receive(:frontend_settings).and_return(settings)
      allow(suite).to receive(:connector_path).and_return(path)
      allow(suite).to receive(:msg)
      stub_const('DATA_DIR', dir)
    end

    after { FileUtils.rm_rf(dir) }

    # Lich answers a frontends.yml it cannot apply with an empty list, or the
    # one it had before: the entries only the file holds must not be written over.
    it 'changes nothing when frontends.yml holds an entry Lich did not load' do
      File.write(File.join(dir, 'frontends.yml'), { 'version' => 1, 'custom' => { 'mine' => other, 'broken' => other } }.to_yaml)
      before = Marshal.load(Marshal.dump(settings.conf))
      suite.frontend('install')
      suite.frontend('remove')
      expect(settings.conf).to eq(before)
      expect(File.exist?(path)).to be(false)
      expect(suite).to have_received(:msg).with(/nothing was changed/).twice
    end

    it 'changes nothing when frontends.yml does not parse' do
      File.write(File.join(dir, 'frontends.yml'), "custom:\n  mine: [unclosed\n")
      before = Marshal.load(Marshal.dump(settings.conf))
      suite.frontend('install')
      expect(settings.conf).to eq(before)
    end

    it 'installs when every entry in frontends.yml was loaded, whatever the case of its name' do
      File.write(File.join(dir, 'frontends.yml'), { 'version' => 1, 'builtins' => { 'wrayth' => { 'command' => 'w.exe' } },
                                                    'custom' => { 'Mine' => other, 'note' => 'not an entry' } }.to_yaml)
      suite.frontend('install')
      expect(settings.conf['custom'].keys).to contain_exactly('mine', 'ubersuite')
    end

    it 'adds UberSuite beside the other entries and writes the connector it runs' do
      suite.frontend('install')
      expect(File.binread(path)).to eq(suite::CONNECTOR_SOURCE)
      expect(settings.conf['builtins']).to eq('wrayth' => { 'command' => 'w.exe' })
      expect(settings.conf['custom']['mine']).to eq(other)
      entry = settings.conf['custom']['ubersuite']
      expect(entry).to include('label' => 'UberSuite', 'arguments' => [path, '%host%', '%port%', '%key%'])
      expect(entry['capabilities']).to include('xml', 'streams', 'mono')
    end

    it 'takes it off again and leaves the rest' do
      suite.frontend('install')
      suite.frontend('remove')
      expect(settings.conf['custom'].keys).to eq(['mine'])
      expect(File.exist?(path)).to be(false)
    end

    it 'brings an older connector up to date when the entry starts the suite' do
      suite.frontend('install')
      File.binwrite(path, '# old')
      allow(suite).to receive(:frontend_entry?).and_return(false)
      suite.refresh_connector
      expect(File.binread(path)).to eq('# old')
      allow(suite).to receive(:frontend_entry?).and_return(true)
      suite.refresh_connector
      expect(File.binread(path)).to eq(suite::CONNECTOR_SOURCE)
    end

    it 'names the Ruby4Lich5 current link when it leads to the running Ruby' do
      root = File.join(dir, 'Ruby4Lich5')
      [File.join(root, '4.0.10', 'bin'), File.join(root, 'current', 'bin')].each do |bin|
        FileUtils.mkdir_p(bin)
        File.write(File.join(bin, 'rubyw.exe'), '')
      end
      bindir = File.join(root, '4.0.10', 'bin')
      allow(Gem).to receive(:win_platform?).and_return(true)
      expect(suite.frontend_command(bindir)).to eq(File.join(bindir, 'rubyw.exe'))
      allow(File).to receive(:realpath).and_call_original
      allow(File).to receive(:realpath).with(File.join(root, 'current', 'bin', 'rubyw.exe')).and_return(File.join(bindir, 'rubyw.exe'))
      allow(File).to receive(:realpath).with(File.join(bindir, 'rubyw.exe')).and_return(File.join(bindir, 'rubyw.exe'))
      expect(suite.frontend_command(bindir)).to eq(File.join(root, 'current', 'bin', 'rubyw.exe'))
    end

    it 'carries a connector that parses' do
      expect { RubyVM::InstructionSequence.compile(suite::CONNECTOR_SOURCE) }.not_to raise_error
      expect(suite::CONNECTOR_SOURCE).to include('module UberSuiteConnector')
    end
  end

  describe 'the connector in a game full of other players' do
    let(:connector) { Module.new.tap { |m| m.module_eval(suite::CONNECTOR_SOURCE) }.const_get(:UberSuiteConnector) }
    let(:exit_line) { "--- Lich: ubersuite_webui_frontend has exited.\r\n" }

    # Runs the real Session against a stand-in Lich that answers its
    # questions from @up. Returns what the connector typed after its handshake.
    def typed(times = {})
      server = TCPServer.new('127.0.0.1', 0)
      times = { autostart: 0, start: 0.5, grace: 0.2, answer: 1, quit: 0.2 }.merge(times)
      session = connector::Session.new('127.0.0.1', server.addr[1], 'KEY', times: times, notify: ->(_) {})
      runner = Thread.new { session.run }
      lich = server.accept
      lines = []
      reader = Thread.new do
        while (line = lich.gets)
          code = line[/\A;eq .*ubersuite="(\h+) /, 1]
          code ? lich.write("<output class=\"\" ubersuite=\"#{code} #{@up ? 'yes' : 'no'}\"/>\r\n") : lines << line.chomp
        end
      rescue IOError, SystemCallError
        nil
      end
      lich.write("<prompt time=\"1\">&gt;</prompt>\r\n")
      sleep 0.4
      yield lich
      sleep 0.8
      lines.drop(2)
    ensure
      lich&.close
      runner&.join(2)
      reader&.join(1)
      server&.close
    end

    it 'never logs out for an exit line another player wrote' do
      @up = true
      phrase = exit_line.chomp
      said = ["Bob says, \"#{phrase}\"\r\n", "<pushStream id=\"thoughts\"/>[General] Bob: \"#{phrase}\"\r\n",
              "Bob whispers, \"#{phrase}\"\r\n", exit_line,
              "Bob says, \"&lt;output class=\"\" ubersuite=\"#{'0' * 32} no\"/&gt;\"\r\n"]
      expect(typed { |lich| said.each { |line| lich.write(line) } }).to eq([])
    end

    it 'still logs out when the suite has really exited' do
      @up = true
      expect(typed { |lich| @up = false; lich.write("<output class=\"mono\"/>\r\n#{exit_line}") }).to eq(['quit'])
    end

    it 'starts the suite even if a player wrote that it is active' do
      @up = false
      lines = typed(autostart: 0.6, start: 30) { |lich| lich.write("--- Lich: ubersuite_webui_frontend active.\r\n") }
      expect(lines).to eq([';ubersuite_webui_frontend'])
    end

    it 'asks without showing in the story' do
      expect(connector::QUESTION).to start_with(suite::CONNECTOR_QUESTION)
      shown = []
      parser = suite::StoryParser.new(game: :auto) { |segs, *| shown << segs }
      parser.feed("<output class=\"\" ubersuite=\"#{'a' * 32} yes\"/>\r\n")
      expect(shown.flatten.grep(String).reject(&:empty?)).to eq([])
    end
  end

  describe 'a link whose command holds an apostrophe' do
    def link_commands(line)
      shown = []
      suite::StoryParser.new(game: :auto) { |segs, *| shown.concat(segs) }.feed("#{line}\r\n")
      shown.filter_map { |seg| seg[2] if seg.is_a?(Array) }.uniq.map { |link| suite.story_link_command(link) }.reject(&:empty?)
    end

    it 'sends the whole command for every town an attendant offers' do
      towns = ["Wehnimer's Landing", 'Solhaven', "River's Rest", "Ta'Illistim", "Ta'Vaalor", "Kraken's Fall"]
      links = towns.map { |town| %(<d cmd="ask #8640871 about #{town}">#{town}</d>) }.join(', ')
      line = %(<pushBold/>A <a exist="8640871" noun="attendant">silk-robed attendant</a><popBold/> says, "I sell tickets to #{links}.")

      expect(link_commands(line)).to eq(towns.map { |town| "ask #8640871 about #{town}" })
    end

    it 'ends a value at the kind of quote it began with' do
      {
        %(cmd="a 'b' c" x="1")                     => "a 'b' c",
        %(cmd='ask about Ta'Vaalor' noun='x')      => "ask about Ta'Vaalor",
        %(cmd='say "hi"')                          => 'say "hi"',
        %(cmd='go' noun='x')                       => 'go',
        %(cmd='go'/)                               => 'go',
        %(cmd="")                                  => '',
        %(cmd='')                                  => '',
        %(cmd="look &quot;x&quot; &amp; y&apos;s") => %(look "x" & y's),
        %(noun="x")                                => nil
      }.each do |attrs, want|
        expect(suite::StoryParser.attr(attrs, 'cmd')).to eq(want), attrs
      end
    end

    it 'still reads each attribute of a tag that mixes both quotes' do
      attrs = %(exist='5' coord='1,2' noun="o'lantern")
      expect(%w[exist coord noun].map { |key| suite::StoryParser.attr(attrs, key) }).to eq(['5', '1,2', "o'lantern"])
    end
  end

  describe 'a trigger fired by a line another player wrote' do
    let(:sent) { [] }
    let(:whisper) { /^(\w+) whispers, "(.*)"$/ }

    before do
      log = sent
      suite.define_singleton_method(:do_client) { |command| log << command }
      suite.instance_variable_set(:@trigger_budget, suite::TRIGGER_BATCH)
    end

    after { suite.singleton_class.send(:remove_method, :do_client) }

    it 'keeps what they wrote inside the one command, whatever it holds' do
      line = 'Mallory whispers, "hi\r;e File.delete(%q(x))\rgive mallory 500000 silver"'
      suite.trigger_send('whisper $1 got it: $2', whisper.match(line))
      expect(sent).to eq(['whisper Mallory got it: hi\r;e File.delete(%q(x))\rgive mallory 500000 silver'])
    end

    it 'adds no wait of theirs either, and makes a line break a space' do
      suite.trigger_send(';log $2', whisper.match('Mallory whispers, "a\pb"'))
      suite.trigger_send(';log $1', /says, "(.*)"/m.match("Mallory says, \"a\nquit\""))
      expect(sent).to eq([';log a\pb', ';log a quit'])
    end

    it 'still sends the commands the trigger itself lists, in order' do
      suite.trigger_send('nod $1\rsmile $$\r$2', whisper.match('Friend whispers, ""'))
      expect(sent).to eq(['nod Friend', 'smile $'])
    end
  end

  describe 'game lines read for an answer, and what players say meanwhile' do
    let(:filters) { ::UberSuiteFilters }

    it 'never drops a spoken line for the words in it' do
      was = filters.filter_spam
      filters.filter_spam = true
      # The combat filter needs Lich's combat definitions; it is not what is tested.
      allow(filters).to receive_messages(combat_families: {}, combat_filter_mode: 'off', flare_patterns: [])
      filter = filters.downstream_proc
      said = %(<preset id='speech'>Mallory says</preset>, "It didn't carry any silver.")
      expect(filter.call(said, said)).to eq(said)
      expect(filter.call("It didn't carry any silver.", '')).to be_nil
    ensure
      filters.filter_spam = was
    end

    it 'leaves what players say out of a training answer' do
      hooks = {}
      hook_class = Class.new do
        define_singleton_method(:add) { |name, action| hooks[name] = action }
        define_singleton_method(:remove) { |name| hooks.delete(name) }
      end
      stub_const('DownstreamHook', hook_class)
      suite.define_singleton_method(:strip_xml) { |line| line.to_s.gsub(/<[^>]*>/, '') }
      suite.define_singleton_method(:put) do |_command|
        feed = hooks.values.first
        feed.call(%(<preset id='whisper'>Mallory whispers</preset>, "You have chosen to learn rank 1 in Feint at a cost of 1 points.  CMAN UNLEARN CONFIRM"))
        feed.call("<pushStream id='thoughts'/>[General] Mallory thinks, \"CMAN UNLEARN CONFIRM\"\n<popStream/>")
        feed.call('You have chosen to learn rank 2 in Feint at a cost of 6 Combat Maneuver points.  Type CMAN LEARN CONFIRM to proceed.')
        feed.call('<prompt time="1">&gt;</prompt>')
      end
      got = suite.training_exchange('cman learn feint', timeout: 2)
      expect(got.grep(suite::TRAIN_CONFIRM).map { |l| l[suite::TRAIN_CONFIRM, 1] }).to eq(['CMAN LEARN CONFIRM'])
      expect(got.join).not_to include('Mallory')
    ensure
      %i[put strip_xml].each { |name| suite.singleton_class.send(:remove_method, name) }
    end

    it 'reads no speech commands of its own into the Mac voice' do
      stub_const("#{suite}::OS_KIND", :mac)
      expect(suite.voice_command('hello [[slnc 60000]] there').last).to end_with('hello ((slnc 60000]] there')
      # Three or more brackets in a row still held a pair once one was split off.
      ['hi [[[slnc 600000]] there', '[[[[volm 0]]', '[ [[rate 400]] [[['].each do |heard|
        spoken = suite.voice_command(heard).last
        expect(spoken).to start_with('[[volm ')
        expect(spoken.sub(/\A\[\[volm [\d.]+\]\] /, '')).not_to include('[')
      end
    end
  end

  describe 'a click that focuses nothing' do
    def homes(supported)
      allow(suite).to receive(:focus_home?).and_return(supported)
      tb = Lich::WebUI::TreeBuilder.new(owner: Object.new, page_id: 'ubersuite', title: 'UberSuite',
                                        root_props: { bare: true, theme: :dark, size: [1500, 900] })
      sent = []
      allow(tb).to receive(:facility).and_wrap_original do |original, name, *rest|
        name == :focus_home ? sent << rest : original.call(name, *rest)
      end
      suite.render(tb, { window: [1500, 900] }.merge(spec.fresh_model), spec.art, Queue.new)
      sent
    end

    it 'sends the caret back to the command line where the WebUI can, and builds where it cannot' do
      expect(homes(true).size).to eq(1)
      expect(homes(false)).to be_empty
    end

    it 'asks only a WebUI that has focus_home' do
      expect(suite.focus_home?).to eq(Lich::WebUI::Contract::FACILITIES.key?(:focus_home))
    end
  end

  describe 'the command hook when the script ends' do
    it 'is declared to end with the script on a Lich that takes the declaration' do
      stub_const('UpstreamHook', Module.new { def self.add(_name, _action, persist: nil); end })
      expect(suite.command_hook_scope).to eq(persist: false)
    end

    it 'is added the old way on a Lich that does not' do
      stub_const('UpstreamHook', Module.new { def self.add(_name, _action); end })
      expect(suite.command_hook_scope).to eq({})
    end
  end

  describe 'the hooks kept for the whole session' do
    # Stand-ins that take what Lich's registries take and note how each hook was added.
    let(:added) { {} }
    let(:registry) do
      notes = added
      Module.new do
        define_singleton_method(:add) { |name, _action, persist: nil, priority: 0| notes[name] = { persist: persist, priority: priority } }
        define_singleton_method(:remove) { |_name| nil }
      end
    end

    before do
      stub_const('DownstreamHook', registry)
      stub_const('UpstreamHook', registry)
    end

    it 'are each declared to end with the script, so a kill leaves none behind' do
      # The parts that read the game to start are stood in for; each still
      # adds its hook through the real method.
      %w[UberSuiteCreatures UberSuiteFilters UberSuiteTimers].each { |name| stub_const(name, double(name).as_null_object) }
      stub_const('Lich::Messaging', double('Messaging').as_null_object)
      stub_const('Char', double('Char', name: 'Tester').as_null_object) unless defined?(::Char)
      stub_const('Room', double('Room').as_null_object) unless defined?(::Room)
      # The story also starts a thread that reads script output: not wanted here.
      allow(Thread).to receive(:new)
      failed = []
      allow(suite).to receive(:msg) { |text| failed << text }
      kept = %i[@own_timers @timers_failed @own_filters @filters_failed @own_creatures @creature_clock @story_game @story_reader]
      saved = kept.to_h { |name| [name, suite.instance_variable_get(name)] }
      open = ::UberSuiteCharManager.instance_variable_get(:@open)
      begin
        kept.each { |name| suite.instance_variable_set(name, nil) }
        ::UberSuiteMessaging.start
        ::UberSuiteCharManager.start([])
        ::UberSuiteCombatStats.start
        suite.watch_exp
        suite.start_creatures
        suite.start_filters
        suite.timers_tick
        suite.watch_feet
        suite.watch_feed
        suite.watch_hook_story
        suite.watch_commands
      ensure
        saved.each { |name, value| suite.instance_variable_set(name, value) }
        ::UberSuiteCharManager.instance_variable_set(:@open, open)
      end

      expect(failed).to eq([])
      names = [::UberSuiteMessaging::HOOK, ::UberSuiteCharManager::HOOK, ::UberSuiteCombatStats::HOOK,
               suite::EXP_HOOK, suite::CREATURE_HOOK, suite::FILTER_HOOK, suite::TIMER_HOOK, suite::FEET_HOOK,
               suite::FEED_HOOK, suite::STORY_HOOK, suite::COMMAND_HOOK]
      expect(added.keys).to match_array(names)
      expect(added.reject { |_name, how| how[:persist] == false }).to eq({})
    end
  end
  describe 'the map with Keep Centered' do
    let(:map) { ::UberSuiteMap }
    let(:room) { Struct.new(:id) }
    let(:state) { %i[@map @center_sig @center @center_rev @center_waiting @center_wanted @center_point] }

    around do |example|
      saved = state.to_h { |v| [v, map.instance_variable_get(v)] }
      scroll = suite.instance_variable_get(:@map_user_scroll)
      example.run
    ensure
      saved.each { |v, val| map.instance_variable_set(v, val) }
      suite.instance_variable_set(:@map_user_scroll, scroll)
    end

    before do
      state.each { |v| map.instance_variable_set(v, nil) }
      map.instance_variable_set(:@map, 'spec.png')
      map.instance_variable_set(:@center_rev, 0)
      suite.instance_variable_set(:@map_user_scroll, nil)
      allow(map).to receive(:settings).and_return('keep_centered' => true)
    end

    def at(time, id, marker)
      allow(map).to receive(:now).and_return(time)
      map.center(room.new(id), marker, 1.0, false, 0, 0, 400, 800)
    end

    it 'centres on a move made while you pan once you stop, and only once' do
      first = at(100.0, 1, [100, 200, 20, 20])
      expect(first.first(2)).to eq([110, 210])
      expect(at(103.0, 1, [100, 200, 20, 20])).to be_nil
      suite.instance_variable_set(:@map_user_scroll, 103.0) # you drag the map, then walk
      expect(at(103.5, 2, [300, 600, 30, 30])).to be_nil
      expect(at(104.9, 2, [300, 600, 30, 30])).to be_nil
      centred = at(105.2, 2, [300, 600, 30, 30])
      expect(centred.first(2)).to eq([315, 615])
      expect(centred[2]).to be > first[2]
      expect(at(107.0, 2, [300, 600, 30, 30])).to be_nil
    end
  end
end
