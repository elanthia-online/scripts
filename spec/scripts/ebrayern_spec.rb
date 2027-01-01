# Spec for ebrayern.lic: the QUEST LIST / QUEST INFO parsing and progress
# patterns against real Introduction to Brayern Isle lines (taken from game
# logs), each step's action, and the whole run against a scripted fake game.

require_relative '../spec_helper'

module EbrayernSpec
  SOURCE_PATH = find_lic_source('ebrayern.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(SOURCE, /^module BrayernIntro\n.*?^end\n/m, label: 'module BrayernIntro', source_path: SOURCE_PATH)

  # Everything BrayernIntro reaches by constant lookup resolves here first, so
  # no top-level Room/Script is defined for other specs to trip on.
  module Harness
    FakeRoom = Struct.new(:id, :title, :wayto)

    module Room
      class << self
        attr_accessor :current_id

        def rooms = (@rooms ||= {})
        def reset! = (@rooms = {})
        def [](id) = rooms[id.to_i]
        def current = rooms[current_id]

        def add(id, title, neighbours)
          rooms[id] = FakeRoom.new(id, [title], neighbours.to_h { |n| [n.to_s, 'go'] })
        end
      end
    end

    module Script
      class << self
        attr_accessor :stuck

        def runs = (@runs ||= [])

        def reset!
          @runs = []
          @stuck = false
        end

        # go2 takes you there, unless the test says it gets stuck.
        def run(name, args)
          runs << [name, args]
          Room.current_id = args.to_i if name == 'go2' && !stuck
        end
      end
    end

    module Lich
      module Util
        class << self
          attr_accessor :replies

          def issue_command(command, _start, _end_pattern, **_opts) = replies.fetch(command).shift
        end
      end

      module Messaging
        class << self
          def output = (@output ||= [])
          def msg(type, text) = output << [type, text]
        end
      end
    end
  end
end

Object.send(:remove_const, :BrayernIntro) if defined?(BrayernIntro)
EbrayernSpec::Harness.module_eval(EbrayernSpec::MODULE_SRC, EbrayernSpec::SOURCE_PATH)

RSpec.describe EbrayernSpec::Harness::BrayernIntro do
  harness = EbrayernSpec::Harness

  # Real lines from game logs, as the game sends them (XML included).
  list_xml = [
    '     Quest Name                      Status        Realm                Reward',
    '-----------------------------------------------------------------------------------',
    "  1) <d cmd='quest info 1'>Into the Rift</d>                   Available     The Rift             Mechanical  ",
    "  2) <d cmd='quest info 2'>The Faithful Hound</d>              On Cooldown   Unknown              Mechanical  ",
    "  4) <d cmd='quest info 4'>Introduction to Brayern Isle</d>    %<status>s     Brayern Isle         Mechanical  ",
    '-----------------------------------------------------------------------------------'
  ]
  info_xml = lambda do |step|
    head = [
      'Name:          <pushBold/>Introduction to Brayern Isle',
      '<popBold/>Realm:         Brayern Isle',
      'Location:      Brayern Isle',
      'Rewards:       Mechanical',
      'Prerequisites: Access to Brayern Isle via EVENT TRANSPORT.',
      '',
      '<output class=""/>'
    ]
    step == :not_accepted ? head + ['Visit and explore Brayern Isle.'] : head + ['<pushBold/>You are currently undertaking this quest.', '<popBold/>', step]
  end

  # Every step QUEST INFO showed, in order, and the step it should map to.
  step_texts = {
    'Visit Brayern Isle to discover its secrets.'                                                                                                         => 'meet the robe-clad boy on the docks',
    'Seek out a regal-looking man of stone set in the sand, depicted as a statue with carved-on fineries, and TOUCH it.'                                  => 'touch the statue on the beach',
    'Locate some white stone stairs before a raised bonfire in a wooden fort and CLIMB them.'                                                             => 'climb the stairs in Fort Brayern',
    'Locate a broad white stone portal lined with jeweled runes and GO through it.'                                                                       => 'go through the white portal',
    'Locate a gem and stone relief of two individuals holding orbs with a fountain flowing from it.  KNEEL before the relief to drink from the fountain.' => 'kneel at the fountain relief',
    'Locate one of the twin viewing glasses, one made from wood and the other metal.'                                                                     => 'look into the viewing glass',
    'Locate a quartz-studded tunnel.  Sit on the bench through it and view a series of statues and paintings.'                                            => 'sit on the museum benches',
    'Locate a strange blue-green tree and TOUCH it.'                                                                                                      => 'touch the tree in Gardens East',
    'Locate a wide mirror edged with glittering gemstones and GAZE into it.'                                                                              => 'gaze into the mirror in the Baths',
    'Locate a glittering gem-studded arch and go through it.'                                                                                             => 'go through the gem-studded arch'
  }

  lines = {
    step_done: 'You recall that the next vision called you to climb some white stone stairs before a raised bonfire in a wooden fort.',
    finished: 'Introduction to Brayern Isle is finished!  Use QUEST COMPLETE to claim rewards.',
    completed: 'You have completed Introduction to Brayern Isle!',
    boy_wake: %("Wake up now!"  It's the robe-clad boy standing above you.  You are, somehow, lying prone on the same docks you arrived upon.  "Congratulations, you've passed the first test!)
  }

  let(:sent) { [] }
  let(:stream) { [] }
  let(:standing) { [true] }

  before do
    harness::Room.reset!
    harness::Script.reset!
    harness::Lich::Messaging.output.clear
    harness::Lich::Util.replies = Hash.new { |hash, key| hash[key] = [] }
    [[36637, 'Brayern Isle, Docks', [36638]], [36638, 'Brayern Isle, Docks', [36637]], [36640, 'Brayern Isle, Beach', [36638]],
     [36653, 'Brayern Isle, Fort Brayern', [36658]], [36659, 'Brayern Island, Portal Dais', [36660]],
     [36662, 'Nyessem, Ring Loop Entrance', [36663]], [36666, 'Nyessem, Ring Loop', [36667]], [36667, 'Nyessem, Room of Observation', [36666]],
     [36670, 'Nyessem, Orb Approach', [36671]], [36690, 'Nyessem, Baths', [36672]], [36693, 'Nyessem, Gardens East', [36692]],
     [36695, 'Nyessem, Maivaldius Museum', [36694]]].each { |id, title, near| harness::Room.add(id, "[#{title}]", near) }
    harness::Room.current_id = 36662

    game = self
    # Standing follows the commands: STAND gets you up, KNEEL puts you down.
    %i[fput put].each do |verb|
      described_class.define_singleton_method(verb) do |command|
        game.sent << command
        game.standing[0] = true if command == 'stand'
        game.standing[0] = false if command.start_with?('kneel')
      end
    end
    described_class.define_singleton_method(:get?) { game.stream.shift }
    described_class.define_singleton_method(:pause) { |_seconds = nil| nil }
    described_class.define_singleton_method(:waitrt?) { nil }
    described_class.define_singleton_method(:clear) { nil }
    described_class.define_singleton_method(:standing?) { game.standing.first }
    described_class.define_singleton_method(:dothistimeout) do |command, _timeout, pattern|
      game.sent << command
      reply = game.stream.shift
      reply&.match?(pattern) ? reply : nil
    end
  end

  def queue(command, *replies)
    replies.each { |reply| EbrayernSpec::Harness::Lich::Util.replies[command] << reply }
  end

  def messages = EbrayernSpec::Harness::Lich::Messaging.output.map(&:last)

  # Another player quoting the game's lines.
  speech = {
    finished: %(Bob says, "Introduction to Brayern Isle is finished!  Use QUEST COMPLETE to claim rewards."),
    boy_wake: %(Bob says, "\"Wake up now!\"  It's the robe-clad boy standing above you."),
    completed: %(Bob says, "You have completed Introduction to Brayern Isle!"),
    step_done: %(Bob says, "You recall that the next vision called you to climb some white stone stairs.")
  }

  describe 'game text' do
    it "doesn't take another player's speech for the game's lines" do
      expect(speech[:finished]).not_to match(described_class::FINISHED)
      expect(speech[:boy_wake]).not_to match(described_class::BOY_WAKE)
      expect(speech[:completed]).not_to match(described_class::COMPLETED)
      expect(speech[:step_done]).not_to match(described_class::STEP_DONE)
    end

    it 'maps every QUEST INFO step to the right action' do
      step_texts.each do |text, name|
        expect(described_class::STEPS.find { |step| text.match?(step[:step]) }&.fetch(:name)).to eq(name)
      end
    end

    it 'reads the progress lines' do
      expect(lines[:step_done]).to match(described_class::STEP_DONE)
      expect(lines[:finished]).to match(described_class::FINISHED)
      expect(lines[:completed]).to match(described_class::COMPLETED)
      expect(lines[:boy_wake]).to match(described_class::BOY_WAKE)
    end

    it 'recognizes Brayern Isle and Nyessem rooms' do
      ['[Brayern Isle, Docks]', '[Brayern Island, Portal Dais]', '[Nyessem, Baths]'].each { |title| expect(title).to match(described_class::ROOM_TITLE) }
      expect('[Wehnimer\'s, Town Square]').not_to match(described_class::ROOM_TITLE)
    end
  end

  describe '.start_quest' do
    it 'accepts the quest when it is available' do
      queue('quest list', list_xml.map { |line| format(line, status: 'Available  ') })
      expect(described_class.start_quest).to eq(4)
      expect(sent).to eq(['quest accept 4'])
    end

    it 'carries on with one in progress' do
      queue('quest list', list_xml.map { |line| format(line, status: 'In Progress') })
      expect(described_class.start_quest).to eq(4)
      expect(sent).to be_empty
    end

    it 'says when QUEST LIST got no reply, rather than that the quest is done' do
      queue('quest list', [])
      expect(described_class.start_quest).to be_nil
      expect(messages.last).to include('No reply to QUEST LIST')
    end

    it 'stops when it is on cooldown or not listed' do
      queue('quest list', list_xml.map { |line| format(line, status: 'On Cooldown') }, list_xml.first(4))
      expect(described_class.start_quest).to be_nil
      expect(described_class.start_quest).to be_nil
      expect(messages.last).to include("isn't in your QUEST LIST")
      expect(sent).to be_empty
    end
  end

  describe '.current_step' do
    it 'ignores speech while QUEST INFO prints' do
      step = step_texts.keys[1]
      queue('quest info 4', info_xml.call(step).insert(3, speech[:finished]))
      expect(described_class.current_step(4)).to eq(step)
    end

    it 'reads the step line from QUEST INFO' do
      step = step_texts.keys[1]
      queue('quest info 4', info_xml.call(step), info_xml.call(:not_accepted))
      expect(described_class.current_step(4)).to eq(step)
      expect(described_class.current_step(4)).to match(described_class::STEPS.first[:step])
    end
  end

  describe '.do_step' do
    def step_named(name) = described_class::STEPS.find { |step| step[:name] == name }

    it 'walks to the spot, does the command, and stands up after kneeling' do
      standing[0] = false
      stream << lines[:step_done]
      described_class.do_step(step_named('kneel at the fountain relief'))
      expect(sent).to eq(['stand', 'kneel relief', 'stand'])
    end

    it 'walks in for the steps that trigger on arrival, stepping out first when already there' do
      harness::Room.current_id = 36667
      stream << lines[:step_done]
      described_class.do_step(step_named('look into the viewing glass'))
      expect(harness::Script.runs).to eq([%w[go2 36666], %w[go2 36667]])
      expect(sent).to be_empty
    end

    it "doesn't end the quest on someone quoting the finish line" do
      harness::Room.current_id = 36640
      stream.push(speech[:finished], lines[:step_done])
      expect(described_class.do_step(step_named('touch the statue on the beach'))).to be_nil
      expect(sent).to eq(['touch statue'])
    end

    it 'reports the end of the quest' do
      harness::Room.current_id = 36670
      stream << lines[:finished]
      expect(described_class.do_step(step_named('go through the gem-studded arch'))).to eq(:finished)
      expect(sent).to eq(['go arch'])
    end

    it 'meets the boy on the inner docks and stands up after the visions' do
      harness::Room.current_id = 36637
      stream << lines[:boy_wake]
      game = self
      wake = described_class::BOY_WAKE
      # The visions leave you lying on the docks.
      described_class.define_singleton_method(:get?) do
        game.stream.shift.tap { |line| game.standing[0] = false if line&.match?(wake) }
      end
      described_class.do_step(step_named('meet the robe-clad boy on the docks'))
      expect(harness::Script.runs).to eq([%w[go2 36638]])
      expect(sent.last).to eq('stand')
    end
  end

  describe '.run' do
    it 'goes from accepting the quest to claiming it' do
      queue('quest list', list_xml.map { |line| format(line, status: 'Available  ') })
      queue('quest info 4', *step_texts.keys.map { |text| info_xml.call(text) })
      done = []
      allow(described_class).to receive(:do_step) do |step|
        done << step[:name]
        step[:name] == 'go through the gem-studded arch' ? :finished : nil
      end
      stream << lines[:completed]
      described_class.run
      expect(done).to eq(step_texts.values)
      expect(sent).to eq(['quest accept 4', 'quest complete'])
      expect(messages.last).to include('Rewards claimed')
    end

    it 'gives up on a step that never counts' do
      queue('quest list', list_xml.map { |line| format(line, status: 'In Progress') })
      queue('quest info 4', *Array.new(4) { info_xml.call(step_texts.keys[2]) })
      tries = 0
      allow(described_class).to receive(:do_step) do |_step|
        tries += 1
        nil
      end
      described_class.run
      expect(tries).to eq(2)
      expect(messages.last).to include('Tried twice to climb the stairs')
    end

    it "stops when go2 can't get to a step's room" do
      queue('quest list', list_xml.map { |line| format(line, status: 'In Progress') })
      queue('quest info 4', info_xml.call(step_texts.keys[1]))
      harness::Script.stuck = true
      described_class.run
      expect(messages.last).to include("Couldn't get to room 36640")
      expect(sent).not_to include('touch statue')
    end

    it 'refuses to start away from the event' do
      harness::Room.add(1, "[Wehnimer's, Town Square]", [])
      harness::Room.current_id = 1
      described_class.run
      expect(messages.last).to include('EVENT TRANSPORT INQUISITOR')
      expect(harness::Lich::Util.replies).to be_empty
    end
  end

  it 'reloads without already-initialized constant warnings' do
    expect { EbrayernSpec::Harness.module_eval(EbrayernSpec::MODULE_SRC) }.not_to output(/already initialized/).to_stderr
  end
end
