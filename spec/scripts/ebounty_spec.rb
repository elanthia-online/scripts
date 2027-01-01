# Spec for ebounty.lic's open_container: a container may only land on the
# close-at-exit list when LOOK IN said it was closed and OPEN didn't say it
# was already open. Replies are taken from a player's logs, including a stray
# game line arriving where the OPEN reply was expected.
#
# Also covers find_herb_stow_list: a forage bounty names a mushroom by its
# short name ("golden mushroom") while the foraged item carries the full name
# ("golden hook mushroom"), so the short name must map to the full one or the
# foraged count stays at 0.
#
# Also covers forage_not_found_regex: every "herb isn't here" forage reply must
# match it, or the forage never sees a result, waits out the roundtime and
# forages again in the same room forever.
#
# Also covers check_removal for escorts: "Get new bounty before quitting" only
# vets a new task through check_removal, so an escort to a city the player did
# not select must be turned in there, not only once Task.escort runs.

require_relative '../spec_helper'

module EBountySpec
  SOURCE_PATH = find_lic_source('ebounty.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  METHOD_SRC = extract_lic_method(SOURCE, 'open_container', source_path: SOURCE_PATH)
  HERB_METHOD_SRC = extract_lic_method(SOURCE, 'find_herb_stow_list', source_path: SOURCE_PATH)
  NOT_FOUND_METHOD_SRC = extract_lic_method(SOURCE, 'forage_not_found_regex', source_path: SOURCE_PATH)
  TASK_METHOD_SRCS = %w[check_removal escort_trip escort_allowed?].map do |name|
    extract_lic_method(SOURCE, name, source_path: SOURCE_PATH)
  end
end

Object.send(:remove_const, :EBounty) if defined?(EBounty)
module EBounty
  # Nested so the real top-level GameObj is never touched (see spec_helper).
  module GameObj
    def self.containers = @containers ||= {}
  end

  # Nested for the same reason: find_herb_stow_list resolves StowList here.
  module StowList
    def self.stow_list = @stow_list ||= {}
  end

  # Nested so the real top-level Bounty/Effects are never touched.
  module Bounty
    Escort = Struct.new(:start, :destination)

    class << self
      attr_accessor :type, :task
    end
  end

  module Effects
    module Cooldowns
      def self.active?(_name) = false
    end
  end

  Data = Struct.new(:close_containers, :settings, :reject_bounties, :crosswalk)
  Container = Struct.new(:id, :name, :noun, :contents)
  Item = Struct.new(:name)

  class << self
    attr_accessor :replies, :sent

    def data = @data ||= Data.new([])
    def msg(*) = nil

    def get_command(command, _regex, **)
      sent << command
      replies.fetch(command.split.first, [])
    end
  end

  module_eval(EBountySpec::METHOD_SRC)
  module_eval(EBountySpec::HERB_METHOD_SRC)
  module_eval(EBountySpec::NOT_FOUND_METHOD_SRC)

  module Task
    class << self
      attr_accessor :removed

      def echo(*) = nil

      # Turning a bounty in leaves no task, as in game.
      def bounty_remove
        self.removed = true
        EBounty::Bounty.type = :none
      end
    end

    EBountySpec::TASK_METHOD_SRCS.each { |src| module_eval(src) }
  end
end

RSpec.describe 'EBounty.open_container' do
  id = '948868120'
  let(:case_obj) { EBounty::Container.new(id, 'grey wood case', 'case', nil) }

  before do
    EBounty.data.close_containers = []
    EBounty.sent = []
    EBounty::GameObj.containers.clear
  end

  def run(look:, open: [])
    EBounty.replies = { 'look' => look, 'open' => open }
    allow(EBounty).to receive(:sleep)
    EBounty.open_container(case_obj)
  end

  it 'never opens or closes a container LOOK IN shows is open' do
    run(look: [%(In the <a exist="#{id}" noun="case">grey wood case</a> you see a <a exist="1" noun="die">die</a>.)])
    expect(EBounty.sent).to eq(["look in ##{id}"])
    expect(EBounty.data.close_containers).to be_empty
  end

  it 'treats an empty open container as open' do
    run(look: ['There is nothing in there.'])
    expect(EBounty.sent).to eq(["look in ##{id}"])
  end

  it 'closes it at exit when it was closed and a custom message opened it' do
    run(look: ['That is closed.'],
        open: ['You reach over your shoulder and open the grey wood case, being careful not to spill the contents.'])
    expect(EBounty.data.close_containers).to eq([id])
  end

  it 'does not close a stray line\'s container: OPEN said it was already open' do
    run(look: ['That is closed.'], open: ['A semblance of warmth returns to your limbs.', 'That is already open.'])
    expect(EBounty.data.close_containers).to be_empty
  end

  it 'does not close it on the XML "is open already" reply' do
    run(look: [], open: [%(The <a exist="#{id}" noun="shard">shard</a> is open already.)])
    expect(EBounty.data.close_containers).to be_empty
  end

  it 'does not close it when LOOK IN never said it was closed' do
    run(look: [], open: ['You wave a hand across the shard, and it shimmers briefly as a piece of itself disappears like mist, forming an opening.'])
    expect(EBounty.data.close_containers).to be_empty
  end

  it 'skips the game entirely when the container is already known open' do
    EBounty::GameObj.containers[id] = []
    case_obj.contents = []
    run(look: [])
    expect(EBounty.sent).to be_empty
  end
end

RSpec.describe 'EBounty.find_herb_stow_list' do
  def stow(*names)
    EBounty::StowList.stow_list[:default] = EBounty::Container.new('1', 'boarhide pack', 'pack', names.map { |n| EBounty::Item.new(n) })
  end

  after { EBounty::StowList.stow_list.clear }

  {
    'white mushroom'    => 'white hook mushroom',
    'trafel mushroom'   => 'black trafel mushroom',
    'withered mushroom' => 'withered black mushroom',
    'soft mushroom'     => 'soft white mushroom',
    'red mushroom'      => 'red trafel mushroom',
    'black mushroom'    => 'black hook mushroom',
    'golden mushroom'   => 'golden hook mushroom',
  }.each do |bounty_name, item_name|
    it "counts #{item_name} for a #{bounty_name} bounty" do
      stow(item_name, item_name, 'some acantha leaf')
      expect(EBounty.find_herb_stow_list(bounty_name).map(&:name)).to eq([item_name, item_name])
    end
  end

  it 'maps the bounty name regardless of case' do
    stow('golden hook mushroom')
    expect(EBounty.find_herb_stow_list('Golden Mushroom').length).to eq(1)
  end

  it 'does not count other hook mushrooms for a golden mushroom bounty' do
    stow('white hook mushroom', 'black hook mushroom')
    expect(EBounty.find_herb_stow_list('golden mushroom')).to be_empty
  end

  it 'still matches a full golden hook mushroom name directly' do
    stow('golden hook mushroom')
    expect(EBounty.find_herb_stow_list('golden hook mushroom').length).to eq(1)
  end
end

RSpec.describe 'EBounty.forage_not_found_regex' do
  [
    # Wrong climate for the herb, from a player's log.
    'As you carefully forage around you find no trace of what you are looking for.  ' \
    'You are not even sure it could be found in this type of climate.',
    'As you carefully forage around you can find no hint of what you are looking for right now, ' \
    'though you are fairly certain this is where it can be found.',
    'As you carefully forage around you can find no trace of what you are looking for.  ' \
    'You briefly wonder if it could even thrive in this place.',
    'As you carefully forage around you see no evidence of what you are looking for.',
  ].each do |line|
    it "matches: #{line[0, 70]}..." do
      expect(line).to match(EBounty.forage_not_found_regex)
    end
  end

  it 'does not match a successful forage' do
    expect('You forage briefly and manage to find a strand of seaweed!').not_to match(EBounty.forage_not_found_regex)
  end
end

RSpec.describe 'EBounty::Task.check_removal for escorts' do
  icemule = 'the area just north of the South Gate, past the barbican'
  let(:all_types) { %w[boss_culling culling heirloom_loot skinning heirloom_search foraging rescue escort kill_bandits gem_collecting] }

  before do
    EBounty::Task.removed = false
    EBounty.data.close_containers = []
  end

  def vet(start, destination, escort_types:, bounty_types: %w[culling escort])
    EBounty.data.settings = {
      bounty_types: bounty_types, escort_types: escort_types, once_and_done: false,
      creature_exclude: [], herb_exclude: [], gem_exclude: [], location_exclude: []
    }
    EBounty.data.reject_bounties = all_types - bounty_types
    EBounty.data.crosswalk = { escort: 'escort' }
    EBounty::Bounty.type = :escort
    EBounty::Bounty.task = EBounty::Bounty::Escort.new(start, destination)
    EBounty::Task.check_removal
    EBounty::Task.removed
  end

  it 'turns in an escort to a city that is not a selected route (player report)' do
    expect(vet(icemule, "Ta'Vaalor", escort_types: %w[icemule_to_landing icemule_to_solhaven icemule_to_zul])).to be(true)
  end

  it 'keeps an escort on a selected route' do
    expect(vet(icemule, 'Zul Logoth', escort_types: %w[icemule_to_zul])).to be(false)
  end

  it 'turns in an escort whose pickup ebounty does not recognize' do
    expect(vet('somewhere new', "Ta'Vaalor", escort_types: %w[icemule_to_vaalor])).to be(true)
  end

  it 'turns in any escort when escorts are not a selected bounty type' do
    expect(vet(icemule, 'Zul Logoth', escort_types: %w[icemule_to_zul], bounty_types: %w[culling])).to be(true)
  end
end

RSpec.describe 'EBounty::Task.escort_trip' do
  it 'names the route the way escort_types does' do
    expect(EBounty::Task.escort_trip('the area just inside the Amaranth Gate', "Ta'Illistim")).to eq('vaalor_to_illy')
  end

  it 'is nil when the destination is unknown' do
    expect(EBounty::Task.escort_trip('the area just inside the Amaranth Gate', 'Kharam-Dzu')).to be_nil
  end
end

RSpec.describe 'EBounty XML hand matching for forage turn-in and return' do
  let(:source) { EBountySpec::SOURCE }
  let(:get_regex) { eval(source[/^\s*@get_regex\s*=\s*(.+)$/, 1]) } # rubocop:disable Security/Eval
  let(:put_regex) { eval(source[/^\s*@put_regex\s*=\s*(.+)$/, 1]) } # rubocop:disable Security/Eval

  it 'matches XML hand tags in @get_regex and @put_regex' do
    expect(get_regex).to match('<right exist="525488225" noun="mushroom">white hook mushroom</right>')
    expect(get_regex).to match('<left exist="525488225" noun="mushroom">white hook mushroom</left>')
    expect(put_regex).to match('<right>Empty</right>')
    expect(put_regex).to match('<left>Empty</left>')
  end

  describe 'Task.forage_turnin and Task.forage_return' do
    let(:herb_obj) { Struct.new(:id, :name).new('525488225', 'white hook mushroom') }
    let(:herbalist) { Struct.new(:id, :name).new('-34850', 'Mirtag') }
    let(:get_commands) { [] }
    let(:get_res_calls) { [] }
    let(:task_mod) { Module.new }

    before do
      gcmds = get_commands
      gres = get_res_calls
      herb = herb_obj
      npc = herbalist
      get_rx = get_regex
      put_rx = put_regex

      room_obj = Struct.new(:id) do
        def find_nearest(_rooms) = 3370
        def dijkstra = [nil, { 3370 => 1 }]
      end.new(3365)

      data = Struct.new(:bounty_towns_uid, :herbalist_rooms, :herbalist_names, :get_regex, :put_regex)
                   .new({ 'Icemule Trace' => 'u4042150' }, [3370], /Mirtag/i, get_rx, put_rx)

      stub_const('Room', Module.new do
        define_singleton_method(:[]) { |_| room_obj }
        define_singleton_method(:current) { room_obj }
      end)
      stub_const('Bounty', Module.new do
        define_singleton_method(:task) { Struct.new(:town).new('Icemule Trace') }
      end)
      stub_const('StowList', Module.new do
        define_singleton_method(:stow_list) { { default: Struct.new(:id).new('522136426') } }
      end)
      stub_const('Hunting', Module.new do
        define_singleton_method(:post_hunt) { |_| nil }
      end)
      stub_const('EBounty', Module.new do
        define_singleton_method(:data) { data }
        define_singleton_method(:msg) { |*| nil }
        define_singleton_method(:open_container) { |_| nil }
        define_singleton_method(:go2) { |_| nil }
        define_singleton_method(:go2_rest) { nil }
        define_singleton_method(:fog) { nil }
        define_singleton_method(:wait_rt) { nil }
        define_singleton_method(:bounty_change) { |_| nil }
        define_singleton_method(:get_command) do |cmd, regex, **kw|
          gcmds << [cmd, regex, kw]
          ['<right exist="525488225" noun="mushroom">white hook mushroom</right>', '<prompt time="1">&gt;</prompt>']
        end
        define_singleton_method(:get_res) do |cmd, regex|
          gres << [cmd, regex]
          'This looks perfect, Nodyre.'
        end
      end)

      stub_const('Task', task_mod)
      task_mod.define_singleton_method(:find_herb_stow_list) { |_| [herb] }
      task_mod.define_singleton_method(:find_npc) { |_| npc }
      task_mod.define_singleton_method(:empty_hands) { nil }
      task_mod.define_singleton_method(:fill_hands) { nil }
      task_mod.define_singleton_method(:checkbounty) { 'The herbalist is working on a concoction that requires a white hook mushroom found in Moonsedge.' }
      task_mod.define_singleton_method(:checkleft) { nil }
      task_mod.define_singleton_method(:checkright) { nil }

      %w[forage_turnin forage_return].each do |name|
        task_mod.module_eval(extract_lic_method(source, name, source_path: EBountySpec::SOURCE_PATH))
      end
    end

    it 'uses EBounty.get_command with XML get_regex and herbalist ID in forage_turnin' do
      expect(task_mod.forage_turnin('some white hook mushroom')).to be(true)
      expect(get_commands.size).to eq(1)
      cmd, regex, kw = get_commands.first
      expect(cmd).to eq("_drag ##{herb_obj.id} right")
      expect(regex).to match('<right exist="525488225" noun="mushroom">white hook mushroom</right>')
      expect(kw).to eq(timeout: 3)
      expect(get_res_calls.map(&:first)).to eq(["give ##{herb_obj.id} to ##{herbalist.id}"])
    end

    it 'uses EBounty.get_command with XML get_regex in forage_return' do
      task_mod.forage_return(recover_room: false)
      expect(get_commands.size).to eq(1)
      cmd, regex, kw = get_commands.first
      expect(cmd).to eq("_drag ##{herb_obj.id} right")
      expect(regex).to match('<right exist="525488225" noun="mushroom">white hook mushroom</right>')
      expect(kw).to eq(timeout: 3)
      expect(get_res_calls.map(&:first)).to eq(["give ##{herb_obj.id} to ##{herbalist.id}"])
    end
  end
end
