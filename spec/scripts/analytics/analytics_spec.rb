# frozen_string_literal: true

require_relative '../../spec_helper'
require 'json'
require 'open3'

# analytics.lic: hunting analytics (collector, SQLite storage, reports,
# dashboard server and command line).
#
# Every example runs analytics.lic's real code, loaded up to its entry point,
# in a child process (see analytics_driver.rb for why) against a temporary
# DATA_DIR, so nothing here touches a real database. The driver replaces only
# the game and the Lich runtime (XMLData, Script, the hook sets, bank text);
# the SQL, the hooks and the report and dashboard builders are the script's
# own. Each example reads back what was written to SQLite or served over HTTP
# and compares it with fixed expected values.
#
# Not covered: the cycle state machine and the bounty hook run on timers of
# several seconds, so they are left out; the bounty rows they write are
# covered through the database API instead.
module AnalyticsSpec
  LIC_PATH = find_lic_source('analytics.lic', from: File.expand_path('..', __dir__))
  DRIVER = File.join(__dir__, 'analytics_driver.rb')

  def self.run(scenario)
    out, err, status = Open3.capture3(RbConfig.ruby, DRIVER, LIC_PATH, scenario)
    raise "analytics_driver #{scenario} failed (#{status.exitstatus}):\n#{err}#{out}" unless status.success?

    JSON.parse(out.lines.last)
  end

  # Scenarios are independent child processes; run each once and share the result
  def self.result(scenario)
    (@results ||= {})[scenario] ||= run(scenario)
  end
end

RSpec.describe 'analytics.lic' do
  def result(scenario) = AnalyticsSpec.result(scenario)

  describe 'a failed task' do
    it 'keeps the next offer with the same words as its own row' do
      rows = result('failed_offer')['rows']
      expect(rows.size).to eq(2)
      expect(rows.first.values_at(0, 2)).to eq(['lithe veiled sentinel', 'replaced'])
      expect(rows.last).to eq(['grotesque nightmare', 15, 'completed'])
    end
  end

  describe 'shop visits' do
    subject(:shops) { result('shops') }

    it 'opens a visit on entering a room the map tags as a shop, and adds the sales read there' do
      expect(shops['open']).to eq('vendor' => 'gemshop', 'silver' => 6200, 'town' => "Wehnimer's Landing")
    end

    it 'records each stop with its time, silver, spending, room and town; passing through is not a stop' do
      expect(shops['visits']).to eq([['gemshop', 60, 6200, 0, 20, "Wehnimer's Landing"],
                                     ['locksmith pool', 30, 0, 300, 30, 'Solhaven'],
                                     ['consignment', 2, 400, 0, 40, 'Solhaven'],
                                     ['priestess', 8, 0, 1200, 50, 'Solhaven'],
                                     ['api', 50, 777, nil, nil, nil],
                                     ['gemshop', 0, 2269, 0, 20, "Wehnimer's Landing"]])
    end

    it 'names a stop where silver was only paid out, all for something else, by what it was paid for' do
      # the priestess in a room the map tags locksmith pool; the pool itself keeps its tag
      expect(shops['visits'].map(&:first)).to include('priestess', 'locksmith pool')
    end

    it "names a stop's town after the nearest town room, so one town is one name" do
      # The pool's own location is "the lowlands of Marshtown"; the town room says "the free port of Solhaven"
      expect(shops['visits'].map(&:last).compact.uniq).to eq(["Wehnimer's Landing", 'Solhaven'])
    end

    it 'names an outpost with no town room close by after its own location, without its "the hamlet of"' do
      expect(shops['outpost']).to eq(["Khazar's Hold", 'Ravelin'])
    end

    it 'files a sale under the shop it happened in, and whoever spoke as the name' do
      expect(shops['sales']).to match_array([['gemshop', 'jeweler', 5000], ['consignment', 'pawnbroker', 400],
                                             ['gemshop', 'jeweler', 2269]])
    end

    it 'files a sale read the moment the character steps in under the shop, before the poll sees the move' do
      expect(shops['raced']).to eq('vendor' => 'gemshop', 'silver' => 2269)
    end

    it 'leaves visits to the selling script when track_shops is off' do
      expect(shops['off']).to be_nil
    end
  end

  describe 'the API on an unexpected error' do
    it "answers 500 with the site's CORS header, so the page can tell it from a script that isn't running" do
      expect(result('dashboard')['error_500']).to eq(['500', 'https://analytics.elanthia.online'])
    end
  end

  describe 'the writer while stopping' do
    subject(:writes) { result('close_writes') }

    it 'writes a job queued while close drains the queue, in place' do
      expect(writes['late']).to eq(1)
    end

    it 'writes a job once when a ;kill lands right after its COMMIT' do
      expect(writes.values_at('writer_alive', 'once')).to eq([false, 1])
    end
  end

  describe 'progress' do
    subject(:progress) { result('progress') }

    it 'merges EXPERIENCE and RESOURCE readings from the same second into one row' do
      expect(progress['together']).to eq(
        [{ 'fame' => 8000, 'deeds' => 14, 'deaths_sting' => 'None', 'resource_name' => 'Devotion',
           'resource_weekly' => 13_000, 'voln_favor' => 99_000 }]
      )
    end

    it 'watches EXPERIENCE output for training points, and stops watching when stopped' do
      expect(progress.values_at('hook', 'hook_removed')).to eq([true, true])
    end

    it 'writes a milestone or a new EXPERIENCE reading at once, experience alone at the hourly heartbeat' do
      # gain soon, gain later, sting changed but not seen, a new reading, another player's lines,
      # the real TP line, unchanged, heartbeat
      expect(progress['checks']).to eq([false, false, false, true, false, true, false, true])
    end

    it 'never stamps an old EXPERIENCE reading as current' do
      # The reading from before the script started isn't in the first row
      expect(progress['first']).to eq('level' => 100, 'exp' => 900_000, 'ascension_exp' => 100_000, 'until_next' => 1500,
                                      'fame' => nil, 'deeds' => nil, 'long_term_exp' => nil, 'deaths_sting' => nil,
                                      'ptp' => nil, 'lumnis' => nil)
      expect(progress['heartbeat']).to eq('exp' => 900_500, 'deaths_sting' => nil, 'fame' => nil)
    end

    it 'reads each EXPERIENCE reading from the text, even when the total is unchanged, as a row at its own time' do
      # right after a death only the sting moves, and infomon doesn't stamp an unchanged total
      expect(progress['reading']).to eq('deaths_sting' => 'Sharp', 'fame' => 7777, 'deeds' => 13, 'long_term_exp' => 61)
      expect(progress['reading_at_its_time']).to be(true)
      expect(progress['eased']).to eq('deaths_sting' => 'Light', 'fame' => 7800)
    end

    it "gives a reading's row the experience shown when it was taken, not when the row is written" do
      # EXPERIENCE: the block's own figures; RESOURCE shows none, so the bar as its block ended
      expect(progress['shown']).to eq([{ 'exp' => 900_500, 'ascension_exp' => 100_000 },
                                       { 'exp' => 902_000, 'ascension_exp' => 100_000 }])
    end

    it 'reads RESOURCE output into a row of its own, only from the block itself' do
      expect(progress['resource_check']).to be(true)
      expect(progress['resource']).to eq('resource_name' => 'Devotion', 'resource_weekly' => 12_345, 'resource_total' => 67_890,
                                         'suffused' => 4321, 'voln_favor' => 98_765, 'covert_arts_charges' => nil,
                                         'fame' => nil, 'deaths_sting' => nil)
    end

    it 'takes unspent training points only from the EXPERIENCE line itself, once' do
      expect(progress['tps']).to eq([{ 'ptp' => 36, 'mtp' => 0, 'atp' => 6 }])
    end

    it "writes the Death's Sting wearing off when it does (not when it only eases)" do
      expect(progress['gone']).to eq([0, 1])
      expect(progress['gone_row']).to eq('fame' => nil, 'deeds' => nil, 'long_term_exp' => nil)
    end

    it 'writes the first row, each reading, each due check, the sting wearing off and the last row' do
      # first, Sharp, training points, resource, heartbeat, Light, None, EXPERIENCE with RESOURCE, last
      expect(progress['rows']).to eq(9)
    end

    it 'puts EXPERIENCE and RESOURCE typed together on one row, though their output ends a second apart' do
      expect(progress['paired']).to eq([{ 'fame' => 8100, 'resource_weekly' => 13_000, 'exp' => 900_500 }])
    end

    it 'keeps regular and ascension experience apart on cycles, and gives them fame only from a fresh reading' do
      expect(progress['cycle']).to eq('exp_regular_start' => 900_500, 'exp_regular_end' => 900_500,
                                      'exp_asc_start' => 100_000, 'exp_asc_end' => 100_000, 'exp_total_start' => 1_000_000)
      expect(progress['cycle_fame']).to eq([nil, 5000])
      expect(progress['schema']).to eq('11')
    end
  end

  describe 'loading' do
    it 'can be loaded again without constant warnings' do
      expect(result('reload')['constant_warnings']).to eq([])
    end
  end

  describe 'Util and Who' do
    subject(:util) { result('util') }

    it 'reads Vornavis as Solhaven, the one town' do
      expect(util['town']).to eq(['Solhaven', 'Solhaven', 'Solhaven', "Kraken's Fall", nil, 'bandit task from Solhaven'])
    end

    it 'formats numbers and durations' do
      expect(util.values_at('fmt', 'short', 'hms', 'hm')).to eq(
        [['1,234,567', '-1,234', '12'], ['1.5M', '-2.50B', '950'], '1:02:05', ['1:02', '0:00']]
      )
    end

    it 'computes statistics, returning nil when there is nothing to compute' do
      expect(util.values_at('mode', 'median', 'percent')).to eq([2.5, [2.0, 2.5, nil], [25.0, nil]])
    end

    it 'converts binary game text to UTF-8 so SQLite stores it as text' do
      expect(util['binary_string']).to eq('UTF-8')
    end

    it "keeps VERSION the same as the header's version line" do
      expect(util['version'].uniq.size).to eq(1)
    end

    it 'identifies a character by game and name' do
      expect(util['who']).to eq(['GS3:Splinter', %w[GS3 Splinter], true, 1, false])
    end
  end

  describe 'Settings' do
    subject(:settings) { result('settings') }

    it 'writes a global file with the defaults and a character file with every setting blank, on first load' do
      expect(settings.values_at('global_path', 'path', 'written')).to eq(['analytics.yaml', 'GS3/Splinter/analytics.yaml', [true, true]])
      expect(settings.values_at('default_hunt', 'default_rest', 'rest_steps_first')).to eq(['bigshot', nil, 'go2'])
      expect(settings.values_at('round_trip', 'char_keys', 'char_blank')).to eq([true, true, true])
    end

    it 'comments every setting on its own line' do
      expect(settings['inline_comments']).to be(true)
    end

    it 'takes a filled-in character setting over the global one, key by key within a group, and false as off' do
      # rest_script: global shared_rest, character false; alerts: global no_kill 7, character drop 30
      expect(settings['custom']).to eq([nil, 7, 30, true, { 'crags' => 1234 }, 'bigshot'])
      expect(settings['inherited_rest']).to eq('shared_rest')
    end

    it "reports an unreadable character file once and uses the global settings" do
      expect(settings['broken']).to eq(['shared_rest', 7, true])
    end

    it 'uses the default for a value of the wrong kind, and says which, so it cannot stop what reads it' do
      # alerts.no_kill_minutes falls back to the global file's 7, the rest to the defaults; '30' and '9090' are numbers
      expect(settings['typed']).to eq([8, 30, true, nil, 7, 9090])
      expect(settings['typed_reported']).to eq(%w[idle_warn_minutes parse_bank weapon_loadout alerts.no_kill_minutes])
    end

    it 'leaves out a group given one value (alerts: false), says so, and keeps its settings' do
      # no_kill_minutes is the global file's 7; the port the default
      expect(settings['grouped']).to eq([7, 8080, %w[alerts dashboard]])
    end
  end

  describe 'CycleManager bigshot status' do
    subject(:signals) { result('bigshot_status') }

    it 'counts bigshot as hunting, not resting, while it hunts or is ready' do
      expect(signals.values_at('hunting', 'ready')).to eq([[false, true], [false, true]])
    end

    it 'counts bigshot as resting when its status is resting or rest_stop' do
      expect(signals.values_at('resting', 'rest_stop')).to eq([[true, true], [true, true]])
    end

    it 'gives rest time to the step script started last, the list deciding a tie' do
      expect(signals['steps']).to eq(['travel', 'bounty', 'healing', 'spells', 'spells', nil])
    end

    it 'counts a resting status as the hunt while bigshot still fights (its hunt monitor up)' do
      expect(signals['resting_in_fight']).to eq([false, true])
    end

    it 'ignores a stale status once bigshot is no longer running' do
      expect(signals.values_at('stale_after_exit', 'nil_status')).to eq([[false, false], [false, true]])
    end

    it 'can be turned off for characters that hunt with something else' do
      expect(signals['disabled']).to eq([false, true])
    end

    it 'still detects a rest script' do
      expect(signals['rest_script_still_works']).to eq([true, false])
    end

    it 'shows the status in ;analytics status' do
      expect(signals['status_line']).to eq('Bigshot status: :resting')
    end
  end

  describe 'a hunt interrupted by another script' do
    subject(:trip) { result('interrupted_hunt') }

    it "calls a hunt stopped with neither a rest nor a death 'hunt stopped', not a crash" do
      expect(trip['stopped_reason']).to eq('hunt stopped')
    end

    it 'names a death read from the game for the death script once that starts' do
      expect(trip['death_trigger']).to eq(%w[dead dead-splinter])
    end

    it "calls the rest after a death 'after death', not the reason bigshot gave before it" do
      expect(trip['after_death']).to eq('after death')
    end

    it 'counts a rest-step script running after a hunt as resting' do
      expect(trip.values_at('hunt_then_trip', 'hunt_nothing_running')).to eq([[true, false], [true, false]])
    end

    it 'keeps hunting while the hunt script runs, even with eloot running' do
      expect(trip['hunt_running']).to eq([false, true])
    end

    it 'stops counting the trip once no step has run for a while' do
      expect(trip['grace_expired']).to eq([false, false])
    end

    it 'does not start a rest from a script run by hand while idle' do
      expect(trip['idle_manual_script']).to eq([false, false])
    end

    it 'does not give the idle time after a rest the rest reason bigshot left behind' do
      expect(trip['idle_reason']).to eq(['idle', nil])
    end

    it 'names the script that stopped the hunt, on the hunt and on the rest' do
      expect(trip['reasons']).to eq(['stopped by ebounty', 'rest', 'stopped by ebounty'])
    end

    it 'keeps bigshot\'s own reason when it rested by itself' do
      expect(trip['own_rest_reason']).to eq('encumbered.')
    end
  end

  describe 'bounties finished in town' do
    subject(:town) { result('town_bounty') }

    it 'does not record a task before a hunt starts' do
      expect(town['recorded_while_not_hunting']).to eq(0)
    end

    it 'describes the reward from the task last seen' do
      expect(town['gem']).to eq(['gem', 'piece of leopard skin jasper', 'Solhaven', 9, 'completed', 4812])
    end

    it 'shows a gem or herb with its town, and other bounties by creature or area' do
      # Vornavis is Solhaven, whichever the game said
      expect(town['targets']).to eq(
        ['piece of leopard skin jasper (Solhaven)', 'Solhaven', 'blue moss (Solhaven)', 'kobold', 'opal', "Ta'Vaalor"]
      )
    end

    it 'dates the bounty from when the task was first seen, even if the reward came much later' do
      expect(town['received_before_completed']).to be(true)
    end

    it 'files the bounty under the cycle it was first seen in, and its silver under the turn-in' do
      expect(town['gem_cycles']).to eq(%w[rest-seen rest-turned-in])
    end

    it 'falls back to untracked when the task was removed, replaced or never seen' do
      expect(town['untracked']).to eq([9, 55, 100])
    end
  end

  describe 'bounty progress' do
    subject(:progress) { result('bounty_progress') }

    it 'counts what is done from the task\'s remaining count, across a restart, all of it once done, and on the reward' do
      expect(progress['cull']).to eq(
        [[11, 0, 'active'], [11, 4, 'active'], [11, 9, 'active'], [11, 11, 'active'], [11, 11, 'active'], [11, 11, 'completed']]
      )
    end

    it 'counts kills made before the hunt script started' do
      expect(progress['before_hunt']).to eq([[20, 5, 'active'], [20, 6, 'active']])
    end

    it 'keeps the first count seen for a task finished in town' do
      expect(progress['town_gem']).to eq([9, 9, 'completed'])
    end

    it 'files a dangerous task rewarded before the poll saw it spawn as the spawned task' do
      expect(progress['spawned']).to eq([%w[dangerous_spawned completed], 'dangerous_spawned'])
      expect(progress['spawned_offer']).to eq('dangerous_spawned')
    end

    it "keeps an escort offer's destination when the task poll names none" do
      expect(progress['escort']).to eq(['escort', 'Zul Logoth', nil])
    end
  end

  describe 'wording from other towns, with the line endings the game sends' do
    subject(:towns) { result('other_towns') }

    it 'records pouches paid with a bond note, a plain note or a kraken chit, and not another player\'s' do
      expect(towns['sales']).to eq([['vendor', 'Bramblefist', 122_375], ['gemcutter', nil, 45_630], ['jeweler', 'Krosane', 41_220],
                                    ['jeweler', 'Krosane', 20_910], ['vendor', 'Bushybrow', 25_000]])
    end

    it 'records a locksmith paid by name or as the merchant, a purchase, the locksmith pools and a debt' do
      expect(towns['spent']).to eq([['locksmith', 'Tisanoff', 5809], ['purchase', 'Kelph', 450], ['locksmith', 'Blackfinger', 5896],
                                    ['locksmith pool', 'worker', 2652], ['locksmith pool', 'Starling Swiftwhistle', 3052],
                                    ['debts', nil, 265]])
    end

    it "counts a fossil charm's box coins as box silver, and coins on the ground only when no corpse just had them" do
      # a crumbled corpse's coins once, and a corpse's that went unnamed when rubbed for straight after
      expect(towns['kills']).to eq([['hill troll', 700], ['infernal death knight', 322], ['tatterdemalion ghast', 513]])
      expect(towns['coins']).to eq([['floor', nil, 322], ['floor', nil, 111], ['box', 'charm', 1307]])
    end

    it 'moves the total for a teller that states no balance, and by the notes line that does' do
      expect(towns['bank']).to eq([['bank_account', nil, 1_000_000], ['deposit', 30_000, 1_030_000], ['withdraw', -25_000, 1_005_000],
                                   ['deposit', 168_005, 1_173_005]])
    end
  end

  describe 'task offers' do
    subject(:offers) { result('offers') }

    it "records every task offered, its type when the taskmaster's words settle it, what it turned out to be, and how it ended" do
      expect(offers['rows']).to eq(
        # the taskmaster says "town of Vornavis" for Solhaven's creature and bandit tasks, "Solhaven" for its gem tasks: one town
        [['creature_assignment', 'Solhaven', 'shadow of the Sanctum', 'cull', 'lithe veiled sentinel', 20, false, nil, 'completed'],
         ['bandit_assignment', 'Solhaven', nil, 'bandit', nil, nil, false, nil, 'removed'],
         ['creature_assignment', 'Solhaven', nil, nil, nil, nil, false, nil, 'removed'],
         ['escort', nil, 'Zul Logoth', 'escort', nil, nil, true, 8132, 'removed'],
         ['unknown', nil, nil, nil, nil, nil, false, nil, 'replaced'],
         ['gem_assignment', 'Solhaven', nil, 'gem', nil, nil, false, nil, 'expired']]
      )
    end

    it 'counts an offer once when BOUNTY or the bounty window repeats the taskmaster\'s words' do
      expect(offers['after_bounty_listings']).to eq(1)
    end

    it 'ignores another player\'s removal and the BOUNTY voucher listing, and keeps the task held over a restart' do
      expect(offers.values_at('kept_on_restart', 'ended')).to eq([true, true])
    end

    it 'links the kept task to its bounty and stores the taskmaster\'s words' do
      expect(offers.values_at('linked', 'described')).to eq([true, true])
    end

    it 'names each task as far as it was known' do
      expect(offers['labels']).to eq(['cull: lithe veiled sentinel', 'bandit task from Solhaven', 'creature task from Solhaven',
                                      'escort to Zul Logoth', 'Something new the taskmaster says.', 'gem task from Solhaven'])
    end

    it 'shows offers, removals and expedites in the bounty report' do
      expect(offers['report']).to eq([true, '6', '3', '1', true])
    end
  end

  describe 'boxes and spending' do
    subject(:spending) { result('spending') }

    it 'counts the boxes found on searched corpses by creature' do
      expect(spending['kills']).to eq([['flesh monstrosity', 1, 57, 0], ['scaled shaper', 1, 0, 1]])
    end

    it 'records silver spent at the locksmith (once per quote), the locksmith pool and the priestess' do
      expect(spending['spent']).to eq([['locksmith', 'Jyhm', 4033], ['locksmith pool', 'Jahck', 750], ['priestess', nil, 1200],
                                       ['warehouse', nil, 1210], ['purchase', 'Kelph', 360], ['purchase', 'Syiah Kintaru', 90]])
    end

    it "records a shop purchase only when the merchant hands it over, not another player's words" do
      expect(spending['spent'].map(&:last)).not_to include(5000)
    end

    it "pays the quote the locksmith gave you, not one given to someone else meanwhile" do
      expect(spending['spent'].first).to eq(['locksmith', 'Jyhm', 4033])
    end
  end

  describe "other players' words" do
    subject(:overheard) { result('overheard') }

    it 'records none of what is said, whispered, thought or sent over the Voln channel as this character\'s silver, kills or bank' do
      expect(overheard['kills']).to eq([])
      expect(overheard['bank']).to eq([['bank_account', 100]])
      expect(overheard['bounties']).to eq([])
      expect(overheard['offers']).to eq([])
    end

    it "still reads the NPCs' lines in the main window, after a stream that never closed and a line with a bad byte" do
      expect(overheard['silver']).to eq([['box', nil, 33], ['box', nil, 75], ['expense', 'locksmith pool', 750]])
    end
  end

  describe 'a script that hides lines from the screen' do
    subject(:filtered) { result('screen_filter') }

    it 'still has the kill counted when it hides your search line, started before analytics or after' do
      expect(filtered.values_at('kills', 'shown')).to eq([[['hive thrall', 1, 605]], [true, false, false]])
    end

    it 'runs after every analytics hook that reads the game text' do
      expect(filtered['ahead']).to be(true)
    end
  end

  describe 'silver, kills and deaths reports, death alert and backups' do
    subject(:money) { result('money_reports') }

    it 'reports silver in by source, silver out by where, and the net' do
      expect(money['silver']).to eq(%w[600 300 1,000 9,000 10,900 1 1 5,667])
    end

    it 'reports kills, boxes, box rate and silver by creature, with totals' do
      expect(money['kills']).to eq(['2', ['Total', '3', '2', '66.7%', '600', '200']])
    end

    it 'reports deaths, hunting time per death and the time between them' do
      expect(money['deaths']).to eq(%w[2 0:25 1:00])
    end

    it 'alerts on a death unless that alert is turned off' do
      expect(money['alert']).to eq([true, true])
    end

    it 'backs up to a readable copy and keeps only the newest seven' do
      expect(money['backup']).to eq([true, 7, 3, true])
    end
  end

  describe 'writing safely and cheaply' do
    subject(:writes) { result('writer_safety') }

    it 'syncs at checkpoints (synchronous = NORMAL) on every writer connection, in WAL mode' do
      expect(writes['synchronous']).to eq([1, 1, 'normal'])
    end

    it 'indexes bounties by received time' do
      expect(writes['received_index']).to be(true)
    end

    it 'keeps writing, in order, after an error in the writer itself' do
      expect(writes['survives']).to eq([true, '1', '2'])
    end

    it 'never runs a write on the caller (the game-text thread) when the writer is gone; close writes it' do
      expect(writes['writer_gone']).to eq([true, true, true, 'yes'])
    end
  end

  describe 'two characters starting on a fresh file' do
    subject(:fresh) { result('fresh_file') }

    it 'opens it in both, every time' do
      expect(fresh['opened'].first).to eq(fresh['opened'].last)
    end

    it 'waits for a session part way through making the schema, then finds it made' do
      expect(fresh['midway']).to be(true)
    end

    it 'tries the switch to WAL again when SQLite says it is busy' do
      expect(fresh['retried']).to eq([true, true])
    end
  end

  describe 'dashboard.autostart' do
    subject(:auto) { result('autostart') }

    it 'is off by default' do
      expect(auto['default']).to be(false)
    end

    it 'starts the dashboard when nothing serves it yet, and does nothing when this session already does' do
      expect(auto['fresh']).to eq([true, true])
      expect(auto['again']).to eq([true, true])
    end

    it "leaves it to another session that already serves it on the port, and says so" do
      expect(auto['elsewhere']).to eq([false, true])
    end

    it 'says the dashboard is already fed, not to change ports, when another session took the port first' do
      expect(auto['raced']).to eq([false, true, true])
    end

    it 'says the port is in use when something else holds it, and finds nothing on a free port' do
      expect(auto['taken']).to eq([false, true])
      expect(auto['nobody']).to be(false)
    end
  end

  describe 'the zone it runs in' do
    subject(:zone) { result('zone') }

    it "records Lich's UTC offset and zone name on every start, for readers in another zone" do
      expect(zone['tokyo']).to eq('utc_offset' => ['32400', true], 'zone' => ['JST', true])
      expect(zone['utc']).to eq('utc_offset' => ['0', true], 'zone' => ['UTC', true])
    end
  end

  describe 'the locksmith pool' do
    it 'counts our boxes from its list, ignoring other scripts\' notes, and a box of ours turned away for a full pool' do
      # a box ready to return is listed without its tip, and the list goes on after it
      expect(result('pool')['pool']).to eq([['worker', 4, 2, 0], ['worker', nil, nil, 1]])
    end
  end

  describe 'combat' do
    subject(:combat) { result('combat') }

    it "sums the hunt's creatures by kind, from this character's hits only, with kills and assists as the recorder credited them" do
      # [in the hunt, creature, fought, kills, assists, damage, hits, damage to its kills]; the
      # creature only another fought is left out, the three-week-old one had no cycle, and the
      # rows summed under a dropped cycle in the hunt's time are replaced, not added to
      expect(combat['rows']).to eq([[1, 'battle-scarred foot ninja', 1, 1, 0, 80, 2, 80], [1, 'foot ninja', 1, 0, 1, 20, 1, 0],
                                    [1, 'foot soldier', 2, 1, 0, 37, 2, 25], [1, 'mouser', 3, 2, 1, 25, 2, 15],
                                    [1, 'sewer rat', 3, 1, 2, 10, 2, 0]])
    end

    it 'counts a kill the recorder credited to no one, or to a bleed, as ours when only this character attacked it' do
      # mousers: bled out from our wound, and died to tremors that showed no damage, are kills;
      # the one another player hit too is an assist
      expect(combat['rows'].find { |row| row[1] == 'mouser' }.values_at(2, 3, 4)).to eq([3, 2, 1])
    end

    it 'gives no one the kill when anything else could have made it' do
      # sewer rats: a groupmate's tremors or an orphan's damage during its life leaves an assist;
      # another player's tick on one we never wounded isn't ours at all; an orphan after it died,
      # and our own spell on a target the recorder couldn't place, don't block our kill
      expect(combat['rows'].find { |row| row[1] == 'sewer rat' }.values_at(2, 3, 4)).to eq([3, 1, 2])
    end

    it 'keeps the mark for the next run' do
      expect(combat['mark']).to be(true)
    end

    it 'sums a hunt again when one of its creatures changed' do
      expect(combat['again']).to eq([25, 2])
    end

    it "prunes only the recorder's hunts that ended long ago, with every row under them" do
      expect(combat['kept']).to eq('sessions' => 1, 'creatures' => 12, 'attacks' => 22, 'flares' => 2, 'resolutions' => 0,
                                   'hits' => 18, 'statuses' => 0)
    end
  end

  describe 'a database from another build' do
    subject(:guard) { result('schema_guard') }

    it 'is refused before anything is written into it, saying what to do' do
      expect(guard['writer'].first).to be(true)
      expect(guard['writer'].last).to include('schema 6', 'this one uses 11', 'Rename or move it')
      expect(guard['untouched']).to eq(%w[cycles metadata])
    end

    it 'is refused when it has tables but no schema version' do
      expect(guard['no_version'].first).to be(true)
      expect(guard['no_version'].last).to include('schema unknown')
    end

    it 'is refused for reading too: reports say why, and the dashboard API answers 503 with the reason' do
      expect(guard.values_at('reader', 'cli', 'api')).to eq([true, true, ['503', true]])
    end

    it 'starts a fresh database in an empty file' do
      expect(guard['empty_file']).to eq('11')
    end
  end

  describe 'this login (session) report' do
    subject(:login) { result('session_report') }

    # Only the login, week and lifetime columns: today and YTD move with the clock
    let(:pick) { ->(cells) { cells.values_at(0, 2, 5) } }

    it 'starts the login at Lich\'s login time, kept over restarts within it' do
      expect(login['header']).to eq("This login: since #{login['expected_since']} (...)")
      expect(login['kept_first_seen']).to eq([true, true])
    end

    it 'shows this login next to the calendar windows and lifetime' do
      expect(login['columns'].first(6)).to eq(['This login', 'Today', 'This Week', 'This Month', 'YTD', 'Lifetime'])
    end

    it 'totals silver, exp and deaths for the login, the week and lifetime' do
      expect([pick.call(login['silver']), pick.call(login['exp']), pick.call(login['deaths'])])
        .to eq([%w[120,000 120,000 170,000], %w[2,000 2,000 2,100], %w[1 1 2]])
    end

    it 'rates silver per hour logged in, counting a hunt still running' do
      expect(login.values_at('silver_hr', 'hunting')).to eq(['57,600', '2h 0m'])
    end

    it 'finds the latest login, still live, for the report' do
      expect(login['login_ok']).to be(true)
    end
  end

  describe 'kill times' do
    subject(:kills) { result('kill_time') }

    it 'files a kill under the day and time of the search' do
      expect(kills['days']).to eq([[kills['yesterday'], 1, 25, kills['now'] - 86_400], [kills['today'], 1, 30, kills['now']]])
    end
  end

  describe 'silver drop alert' do
    subject(:drop) { result('silver_drop') }

    it "compares the silver found, not the bank's change, and alerts once a day across a restart" do
      expect(drop['alerts']).to eq(1)
      expect(drop['first']).to include('Splinter silver per hunt hour today is 10,000, 90% below the 7-day average of 100,000')
    end
  end

  describe 'long rest alert' do
    subject(:long) { result('long_rest') }

    it 'alerts once a rest has gone on for alerts.long_rest_minutes, naming the step running' do
      expect(long['counts'].first(3)).to eq([0, 1, 1])
      expect(long['first']).to include('has rested 21 minutes (bounty running)')
    end

    it 'times a rest from its start through a flap and midnight, and alerts for the next rest' do
      expect(long['counts'][3..5]).to eq([1, 1, 2])
    end

    it 'sends nothing when the setting is blank' do
      expect(long['counts'].last).to eq(2)
    end
  end

  describe 'Database when busy' do
    subject(:busy) { result('busy_database') }

    it 'retries a write that finds the database locked, once, without repeating its earlier statements' do
      expect(busy.values_at('attempts', 'rows')).to eq([3, %w[retry.a retry.b]])
    end

    it 'keeps queued writes in order and skips one that fails for another reason' do
      expect(busy['order']).to eq(%w[a broken b])
    end

    it 'reports a busy database and other failures once each' do
      expect(busy.values_at('busy_reported', 'failure_reported')).to eq([true, true])
    end

    it 'tells a busy database from other errors' do
      expect(busy['busy_tells_apart']).to eq([false, false])
    end

    it "waits for another session's write lock instead of failing a write that reads first" do
      expect(result('busy_wait')).to eq('attempts' => 1, 'busy_reported' => false, 'rows' => %w[held mine])
    end
  end

  describe 'Database' do
    subject(:database) { result('database') }

    it 'creates the database in DATA_DIR' do
      expect(database['db_in_data_dir']).to be(true)
    end

    it 'records the game and the character on every row' do
      expect(database.values_at('game_column', 'character_column')).to eq(%w[GS3 Splinter])
    end

    it 'closes a cycle with its duration and ending figures' do
      expect(database.values_at('duration_ok', 'exp_end', 'rest_reason')).to eq([true, 5100, 'Too many items'])
    end

    it 'keeps the reason a rest started with' do
      expect(database['rest_reason_kept']).to eq('Too many items')
    end

    it 'skips rest steps that took no time' do
      expect(database['rest_steps']).to eq(%w[selling travel])
    end

    it 'discards cycles that were over almost at once' do
      expect(database['short_dropped']).to be(true)
    end

    it 'adds up kills for the same creature, profile and day' do
      expect(database['kills']).to eq([2, 150])
    end

    it 'opens an existing database again' do
      expect(database['reconnect_rows']).to eq(2)
    end
  end

  describe 'bounties' do
    subject(:bounties) { result('bounties') }

    it 'records the rewards of a completed bounty' do
      expect(bounties['completed']).to eq(['completed', 11_066, 1100, 1106, 20])
    end

    it 'marks abandoned and expired bounties and leaves none active' do
      expect(bounties.values_at('abandoned', 'expired', 'active')).to eq(['abandoned', 'expired', 0])
    end
  end

  describe 'bank snapshots' do
    subject(:banks) { result('banks') }

    it 'stores each bank and a total' do
      expect(banks['banks']).to eq(["Icemule Trace", "Wehnimer's Landing", '__total__'])
    end

    it 'warns about a bank at the 2.0B cap in the log only, not Discord' do
      expect(banks.values_at('warned', 'discord_spam')).to eq([true, 0])
    end

    it 'records a bank that is no longer listed as empty' do
      expect(banks['emptied_balance']).to eq(0)
    end

    it 'computes the total change since the previous snapshot' do
      expect(banks['total_delta']).to eq(2_500_000 - 2_101_500_000)
    end
  end

  describe 'SilverManager' do
    subject(:collector) { result('collector') }

    it 'adds and removes its game hook' do
      expect(collector.values_at('hook_registered', 'hook_removed')).to eq([true, true])
    end

    it 'records each kill, ended by the prompt, the next search or stopping, with its silver' do
      expect(collector['kills']).to eq(
        [['cave troll', 612, 'GS3', 'Splinter'], ['flesh monstrosity', 531, 'GS3', 'Splinter'], ['halfling cannibal', 1234, 'GS3', 'Splinter'],
         ['hill troll', 77, 'GS3', 'Splinter'], ['hive thrall', 711, 'GS3', 'Splinter'], ['shambling lurk', 0, 'GS3', 'Splinter'],
         ['veiled sentinel', 345, 'GS3', 'Splinter']]
      )
    end

    it 'records box silver' do
      expect(collector['box']).to eq([250, 500])
    end

    it 'records coins picked up off the floor, and only that line' do
      expect(collector['floor']).to include(1111)
    end

    it "doesn't count a melted corpse's gathered coins again as floor silver" do
      # and a crumbled corpse's coins picked up with GET COINS after the prompt aren't counted again, nor
      # those of a corpse whose decay isn't named, picked up straight after; an ordinary corpse's 77, then
      # a pile of 77 a minute later, is floor silver
      expect(collector['floor']).to eq([77, 242, 531, 1111])
    end

    it 'records a vendor visit and the price per item' do
      expect(collector.values_at('visit_seconds', 'unit_price')).to eq([50, 2500])
    end
  end

  describe 'sales and bank balances read from the game text' do
    subject(:game_text) { result('game_text') }

    it 'records each vendor sale as silver, with the vendor split into type and name' do
      expect(game_text['sales']).to eq(
        [['pawnbroker', nil, 77], ['vendor', 'Walsor Gryhm', 410], ['jeweler', 'Kahlyr', 1250]]
      )
    end

    it 'records the item sold, its noun and its price' do
      expect(game_text['items']).to eq(
        [['ayanad crystal', 'crystal', 77, 'pawnbroker', nil], ['quartz orb', 'orb', 410, 'vendor', 'Walsor Gryhm'],
         ['gold ingot', 'ingot', 1250, 'jeweler', 'Kahlyr']]
      )
    end

    it 'does not count locksmith fees or the teller as sales' do
      expect(game_text['sales'].size).to eq(3)
    end

    it 'records nothing for a withdrawal that comes before any BANK ACCOUNT' do
      expect(game_text['withdraw_rows']).to eq(0)
    end

    it 'records a BANK ACCOUNT listing, then moves only the total on a deposit' do
      expect(game_text['one_bank']).to eq(
        [['Vornavis Bank of Solhaven', 422_471_304, nil, 'bank_account'], ['__total__', 422_471_304, nil, 'bank_account'],
         ['__total__', 422_476_116, 4812, 'deposit']]
      )
    end

    it 'moves the total by the amount deposited when there are several banks' do
      expect(game_text['two_bank_deposit']).to eq([['__total__', 350, 50]])
    end

    it 'does not record the output of its own BANK ACCOUNT command twice' do
      expect(game_text['command_rows']).to eq(2)
    end

    it 'ignores vendor_silver calls from scripts while sales are read from the game text' do
      expect(game_text['hook_ignored']).to eq(3)
    end

    it 'can be turned off, and then record_vendor_silver works again' do
      expect(game_text.values_at('disabled', 'hook_when_off')).to eq([true, 1])
    end
  end

  describe 'cycle and bounty writes while another session holds the database' do
    subject(:locked) { result('locked_cycle') }

    it 'moves to the rest at once, while the writes wait' do
      expect(locked['during']).to eq('state' => 'rest', 'cycle' => true, 'hunt_open' => true)
    end

    it 'closes the hunt with its real end time and reason once the lock is released' do
      expect([locked['flushed'], locked['hunt']]).to eq([true, [true, 'encumbered.', true]])
    end

    it 'records the rest from the time it started' do
      expect(locked['rest']).to eq(['rest', 'encumbered.', true])
    end

    it 'records a bounty reward that arrived during the lock' do
      expect(locked['bounty']).to eq(['completed', 300])
    end
  end

  describe 'stopping after ;kill has stopped the writer' do
    subject(:killed) { result('killed_writer') }

    it 'writes what the writer left, then what was queued while stopping, in order' do
      expect(killed.values_at('written', 'lost_reported')).to eq([[600, 'killed'], false])
    end

    it 'waits for the lock once and reports what could not be written' do
      expect([killed['stop_seconds'] < 2, killed['lost_line']])
        .to eq([true, '3 analytics write(s) were lost, the database stayed busy'])
    end
  end

  describe 'the first bank listing for a character' do
    subject(:baseline) { result('baseline') }

    it 'is taken when there is no bank total yet' do
      expect(baseline['first']).to eq([true, 3])
    end

    it 'is not taken again once there is one, or with parse_bank off' do
      expect(baseline.values_at('again', 'off')).to eq([[false, 3], [false, 0]])
    end

    it 'lets the next deposit move the total' do
      expect([baseline['types'], baseline['deposit']]).to eq([[['baseline']], [2_101_501_000, 1000]])
    end
  end

  describe 'promissory notes and gem pouches' do
    subject(:notes) { result('notes') }

    it 'records sales paid with a note, and gem pouch sales paid either way' do
      expect(notes['sales'].first(3)).to eq(
        [['diamond ring', 'ring', 22_555, 'Kahlyr'], ['gems from ruby red pouch', 'pouch', 8120, 'Kahlyr'],
         ['gems from leather gem pouch', 'pouch', 23_136, 'Kahlyr']]
      )
    end

    it 'records an item bought out of a container, and notes a vendor writes out after an offer' do
      expect(notes['sales'].drop(3)).to eq(
        [['item from sage green silk cloak', 'cloak', 819, 'Ragnoz'], ['veil iron shield', 'shield', 23_760, 'Walsor Gryhm'],
         ['black leather grimoire', 'grimoire', 21_905, nil]]
      )
    end

    it 'splits those vendors into type and name, and ignores another player\'s pouch sale' do
      expect(notes['vendors'].drop(3)).to eq([['vendor', 'Ragnoz', 819], ['vendor', 'Walsor Gryhm', 23_760], ['pawnbroker', nil, 21_905]])
    end

    it 'moves the total for note deposits, and by what the same teller\'s balances show for a note round trip' do
      expect(notes['totals']).to eq([1_515_750, 1_515_660, 1_565_660, 1_563_160])
    end

    it 'keeps a deposit what was deposited, and what no line stated (the note spent) as its own row' do
      expect(notes['moves']).to eq([['deposit', 15_750], ['unstated', -99], ['deposit', 9]])
      expect(notes['one_stamp']).to eq(1)
    end

    it 'agrees with the next BANK ACCOUNT listing' do
      expect(notes['listing']).to eq([1_563_160, 0])
    end

    it 'does not count again what a listing between two lines at the same teller already took in' do
      expect(result('teller_listing')).to eq('after_note' => 1_425_750, 'next_listing' => 0, 'after_snapshot' => 1_336_750)
    end
  end

  describe 'progress readings close together' do
    subject(:pairs) { result('progress_pairs') }

    it 'records a sting that faded in the same second as the EXPERIENCE that showed it as gone' do
      expect(pairs['faded'].first).to eq('None')
    end

    it "keeps an EXPERIENCE's experience when its RESOURCE arrives after the minute's check" do
      expect(pairs['split']).to eq(['None', 900_500, 13_000])
    end
  end

  describe 'a crash, then the next start' do
    subject(:crash) { result('crash_restart') }

    it 'ends the cycle Lich went down in with the readings at the next start, when that was within the hour' do
      # fame is only from a fresh EXPERIENCE reading, so none
      expect(crash['recent']).to eq(['crashed', 1_000_000, 900_000, 100_000, 400, nil, 12.5])
    end

    it 'leaves its end unknown when the crash was longer ago, the game has shown nothing yet, or the reading is below its start' do
      expect(crash.values_at('past_the_hour', 'no_game_yet', 'below_start')).to all(eq(['crashed', nil, nil, nil, nil, nil, nil]))
    end

    it 'marks a rest with its reason kept, so it still counts as a crash, and leaves a hunt stopped by hand alone' do
      expect(crash['rest'].first).to eq('crashed (wounded.)')
      expect(crash['stopped'].first).to eq('hunt stopped')
    end
  end

  describe 'cycle edges' do
    subject(:edges) { result('cycle_edges') }

    it 'records the idle time from the moment the collector starts' do
      expect(edges['startup']).to eq(['idle', 'idle', true])
    end

    it 'closes the last login\'s open cycles when it last saw them, or at the next cycle' do
      expect(edges['reopened']).to eq([240, 100])
    end

    it "marks a cycle a crash left open as crashed, keeping a reason it had, with the next cycle's readings when it ends there" do
      # the hunt was its login's last, seen 8 minutes ago: it ends with the readings at this start
      expect(edges['crash_closed']).to eq([['crashed (bounty)', 1_000_000, 900_000, 100_000, 400, nil, 12.5],
                                           ['crashed', 5000, 4900, 100, 40, 70, 12.5]])
    end

    it 'marks the hunt that ended in a death, keeping why it stopped' do
      expect(edges['death']['hunt_reason']).to eq('died (wounded.)')
    end

    it 'keeps a cycle that ended in a death however short, the death starting where it ended' do
      expect(edges['death'].values_at('short_rest_kept', 'no_gap', 'dead')).to eq([true, true, 'dead'])
    end

    it 'gives the rest after a death, and a hunt cut at midnight, a reason' do
      expect(edges['death'].values_at('after_death', 'midnight', 'after_midnight')).to eq(['after death', 'midnight', nil])
    end
  end

  describe 'idle recovery' do
    it 'walks and then starts the rest script without holding up the cycle watcher' do
      expect(result('idle_recovery')).to eq('returned_at_once' => true, 'calls' => [%w[run go2 1234], %w[start myrest]],
                                            'reason' => 'idle recovery')
    end
  end

  describe 'the weapon check' do
    subject(:weapons) { result('weapon_check') }

    it 'stows only the hands it was given, and never drops what will not stow' do
      # right: the gem is stowed (no room: it stays); the left, not set, is left alone; nothing is dropped
      expect(weapons['sent']).to eq(['stow #11'])
      expect(weapons.values_at('armed', 'log')).to eq([false, 1])
    end
  end

  describe 'midnight' do
    it 'keeps a death going across it as one death' do
      expect(result('midnight_dead')).to eq('dead_cycles' => 1, 'report_deaths' => 1)
    end

    it 'carries a rest on into the new day for its reason, without sending its alert again' do
      # one row a day, both for the item limit; one alert
      expect(result('midnight_rest')).to eq('item_alerts' => 1, 'item_rests' => 2)
    end
  end

  describe 'max_hunt_minutes' do
    subject(:timeout) { result('timeout_flap') }

    it 'asks for a rest once, and not again when the hunt resumes after a rest too short to keep' do
      expect(timeout.values_at('first', 'repeat_without_flap', 'after_flap')).to eq([['release'], 1, ['release']])
      expect(timeout['hunt_start_age']).to be < 5
    end
  end

  describe 'fame at the end of a cycle' do
    it 'takes the first EXPERIENCE reading soon after a cycle ended without one, before the next hunt' do
      expect(result('late_fame')['fame']).to eq([123_456, nil, nil])
    end
  end

  describe 'a cycle too short to keep between two of the same kind' do
    subject(:flap) { result('flap') }

    it 'moves what was written under a dropped cycle to the one that took its time' do
      expect(flap['short_moved']).to be(true)
    end

    it 'carries on the rest before it, rather than starting a second one' do
      expect(flap['rest']).to eq('resumed' => true, 'open' => true, 'flap_dropped' => true, 'rows_moved' => true)
    end

    it 'keeps the rest steps from before the flap' do
      expect(flap['steps']).to eq([['eloot', 100.0], ['travel', 50.0]])
    end

    it 'carries on a hunt, from when it started and without the reason it stopped for' do
      expect(flap['hunt']).to eq('resumed' => true, 'open' => true, 'reason' => nil, 'started' => true)
    end

    it 'leaves one row for each' do
      expect(flap['cycles']).to eq([['hunt', 1, nil], ['rest', 1, 'wall of thorns poison.']])
    end
  end

  describe 'a withdrawal paid as a note' do
    subject(:notes) { result('note_withdraw') }

    it 'withdraws the amount the note is read at' do
      expect(notes['read']).to eq([['withdraw', -10_000]])
    end

    it "takes a note never read from the teller's next line, once" do
      expect(notes['unread']).to eq([['withdraw', -100], ['unstated', -510_000], ['withdraw', -100]])
    end

    it 'takes it from the balance a teller states with it, and not again at its next line' do
      expect(notes.values_at('stated', 'next_line')).to eq([[['unstated', -10_000]], [['withdraw', -100]]])
    end

    it 'withdraws nothing for a note read at another time' do
      expect(notes.values_at('later', 'total')).to eq([0, 469_700])
    end
  end

  describe 'bank deposits and withdrawals' do
    subject(:moves) { result('bank_moves') }

    it 'does not count silver in another town as earned when the first bank line is a withdrawal' do
      expect(moves['first_listing_earned']).to eq(0)
    end

    it 'moves the total by the amount deposited at a bank it did not know' do
      expect(moves['after_deposit']).to eq([5_098_500, 1000])
    end

    it 'leaves the known banks alone on a deposit, since it names no bank' do
      expect(moves['banks_after_deposit']).to eq('Bank of Icemule' => 97_500, 'Bank of Solhaven' => 5_000_000)
    end

    it 'adds up to the silver actually moved' do
      expect(moves.values_at('earned', 'last_total')).to eq([500, 5_098_000])
    end
  end

  describe 'Report' do
    subject(:reports) { result('reports') }

    it 'adds the game to a name only because two games are present' do
      expect(reports['labels']).to eq(
        'GS3:April' => 'April (GS3)', 'GS3:Splinter' => 'Splinter (GS3)', 'GSF:Splinter' => 'Splinter (GSF)'
      )
    end

    it 'renders all four reports' do
      expect(reports['lengths'].values).to all(be > 6)
    end

    it 'lists every character in the character summary' do
      expect(reports['names_in_character']).to eq(%w[April Splinter])
    end

    it 'keeps the text ASCII and narrow enough for the game window' do
      expect([reports['ascii'], reports['widest'] < 130]).to eq([true, true])
    end

    it 'handles every range' do
      expect(reports['range_lines'].except('daily').values).to all(be > 3)
    end

    it 'still answers for today shortly after midnight, when there may be nothing yet' do
      expect(reports['range_lines']['daily']).to be >= 1
    end

    it 'counts each rest reason once, from the hunt it ended' do
      expect(reports['reason_rows']).to eq([['encumbered.', '1', '50.0%', '30.0 min'], ['unhandled exit', '1', '50.0%', '5.0 min']])
    end

    it 'gives usage for an unknown range' do
      expect(reports['bad_range']).to start_with('Usage: ;analytics report exp')
    end
  end

  describe 'Dashboard API (for the hosted dashboard)' do
    subject(:api) { result('dashboard') }

    it 'says who is answering in /api/meta: app, API version, schema and script version, size' do
      expect(api['meta']).to eq(['analytics', 1, true, true, true])
    end

    it 'sends the database as one SQLite image with its token' do
      expect(api['db']).to eq(['200', 'application/vnd.sqlite3', true, true])
    end

    it 'keeps the token and the image while nothing changes, and moves both on a write still in the WAL' do
      expect(api['token']).to eq([true, true, true, true, true])
    end

    it 'gives the same rows through VACUUM INTO when the sqlite3 gem has no serialize' do
      expect(api['fallback']).to be(true)
    end

    it 'lets the hosted site and pages on this computer read it' do
      expect(api['cors']['site']).to eq(['200', 'https://analytics.elanthia.online', 'Origin', 'X-Analytics-Token'])
      expect(api['cors']['local_copy']).to eq('http://localhost:8000')
    end

    it 'refuses any other page, including the shared org Pages origin, and a second Origin header' do
      expect(api['cors'].values_at('evil', 'shared_pages', 'two_origins')).to eq([['403', nil], '403', '400'])
    end

    it 'answers a request with no Origin without CORS headers, and allows origins added in settings' do
      expect(api['cors'].values_at('no_origin', 'added')).to eq([['200', nil], 'https://someone.github.io'])
    end

    it 'answers the Private Network Access preflight with no data' do
      expect(api['preflight']).to eq(['204', 'https://analytics.elanthia.online', 'true', 'GET', ''])
    end

    it 'redirects / to the hosted page, connected to this port, or to site_url' do
      expect(api['redirect']).to eq(['302', api['expected_location'], api['custom_location']])
    end

    it 'sends no-store, nosniff, a CSP with no page allowances, and same-origin resource policy' do
      expect(api['headers']).to eq(['nosniff', 'no-store', "default-src 'none'; frame-ancestors 'none'", 'same-origin'])
    end

    it "refuses another site's no-cors load of the API, and nothing else" do
      expect(api['fetch_site']).to eq('no_cors_db' => '403', 'no_cors_meta' => '403', 'site_fetch' => '200', 'curl' => '200',
                                      'typed' => '200', 'linked_root' => '302', 'two' => '400')
    end

    it 'answers only GET for known paths' do
      expect(api.values_at('http_missing', 'http_post')).to eq(%w[404 405])
    end

    it "answers only this computer's names" do
      expect(api['local_hosts']).to eq(%w[403 403 200 200 200 200 403])
    end

    it 'refuses a header line cut off at the length limit, so its tail cannot pose as a Host header' do
      expect(api['split_headers'].values_at('padded_tail', 'padded_long', 'too_long_line', 'long_request_line'))
        .to eq(%w[403 400 400 400])
    end

    it 'refuses a second Host header, and more headers than any browser sends' do
      expect(api['split_headers'].values_at('two_hosts', 'two_local_hosts', 'too_many')).to eq(%w[400 400 400])
    end

    it 'still answers a request with a large cookie header' do
      expect(api['split_headers']['long_cookie']).to eq('200')
    end

    it "says when a port can't be listened on, and carries on" do
      # out of range, a fraction, and one the computer refuses
      expect(api.values_at('bad_port', 'fraction_port', 'refused_port')).to all(eq([false, true]))
    end

    it 'refuses lan with an explanation and serves this computer only, printing the hosted URL' do
      expect(api['lan']).to eq([true, '127.0.0.1', true])
    end

    it 'stops serving and closes its connection' do
      expect(api['stopped']).to eq([true, true])
    end
  end

  describe 'CLI' do
    subject(:cli) { result('cli') }

    it 'runs the report, status, maintenance and help commands' do
      expect(cli.values_at('report', 'status', 'stats', 'help')).to eq([true, true, true, true])
    end

    it 'shows where this character\'s settings and the database really are in help' do
      expect(cli['help_paths']).to eq([true, true, false])
    end

    it 'catches ;analytics commands typed while the collector runs, and queues them' do
      expect(cli.values_at('caught', 'queued')).to eq([[nil, nil], 2])
    end

    it 'starts the dashboard in the running collector when --dashboard is typed' do
      expect(cli['dashboard']).to eq([[nil, ['serve']], [nil, %w[serve 9000 lan]], [';analytics --lan', nil]])
    end

    it 'lets every other line through, including a bare ;analytics' do
      expect(cli['passed']).to eq(['look', ';other thing', ';analytics'])
    end
  end

  describe 'without a running collector' do
    subject(:standalone) { result('standalone') }

    it "reads the database through Lich's helper, so it gets its lock waits" do
      expect(standalone.values_at('connected', 'opened', 'hooked')).to eq([false, true, true])
    end

    it 'builds reports from it' do
      expect(standalone['report_lines']).to be > 10
    end

    it 'says so when there is no database yet' do
      expect(standalone['missing']).to be(true)
    end
  end
end
