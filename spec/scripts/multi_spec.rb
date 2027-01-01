# frozen_string_literal: true

# Spec for multi.lic: argument parsing, and the send/wait/stop loop driven by
# a scripted fake game that answers each command with a prompt-terminated reply.

require_relative '../spec_helper'
require 'stringio'

module MultiSpec
  SOURCE_PATH = find_lic_source('multi.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(SOURCE, /^module CustomMulti\n.*?^end\n/m, label: 'module CustomMulti', source_path: SOURCE_PATH)

  PROMPT = '<prompt time="1792091317">&gt;</prompt>'

  # CustomMulti is evaluated in here, so its bare Script resolves to this one.
  module Harness
    module Script
      Current = Struct.new(:want_downstream_xml)

      class << self
        attr_accessor :current, :ran

        def run(name, args) = ran << [name, args]
      end
    end
  end

  # The bare Lich calls CustomMulti makes. Extended onto the module, so they
  # win over spec_helper's process-wide put/pause/waitrt? stand-ins.
  module Game
    attr_accessor :sent, :said, :pauses, :replies, :buffer, :dead, :rt, :castrt, :clock, :xml_while_sending, :server, :in_flight,
                  :stunned_until

    def reset!
      self.sent = []
      self.said = []
      self.pauses = []
      self.replies = Hash.new { |hash, cmd| hash[cmd] = [] }
      self.buffer = []
      self.dead = false
      self.rt = self.castrt = 0
      self.clock = 0.0
      self.xml_while_sending = []
      self.server = nil
      self.in_flight = []
      self.stunned_until = 0.0
    end

    # Queues lines to arrive after a delay on the fake clock. An Integer is a
    # roundtime: Lich learns of it only when it arrives, as from <roundTime>.
    def deliver(delay, *lines)
      lines.each { |line| in_flight << [clock + delay, line] }
    end

    def advance(seconds)
      self.clock += seconds
      due, self.in_flight = in_flight.partition { |at, _| at <= clock }
      due.sort_by.with_index { |(at, _), i| [at, i] }.each do |_, line|
        line.is_a?(Integer) ? self.rt = line : buffer << line
      end
    end

    def put(cmd)
      sent << cmd
      xml_while_sending << Harness::Script.current.want_downstream_xml
      return server.call(cmd) if server

      buffer.concat(replies[cmd].shift || ['Ok.', PROMPT])
    end

    def get? = buffer.shift
    def dead? = dead
    def checkrt = rt
    def checkcastrt = castrt
    def checkstunned = clock < stunned_until

    def waitrt?
      seconds = rt
      self.rt = 0
      advance(seconds)
    end

    def waitcastrt? = (self.castrt = 0)
    def echo(msg) = said << msg
    def respond(msg = '') = said << msg

    def pause(seconds = 1)
      pauses << seconds
      advance(seconds)
    end
  end

  Harness.module_eval(MODULE_SRC, SOURCE_PATH)
  Harness::CustomMulti.extend(Game)
end

RSpec.describe 'multi.lic' do
  let(:multi) { MultiSpec::Harness::CustomMulti }
  let(:script) { MultiSpec::Harness::Script }
  let(:prompt) { MultiSpec::PROMPT }

  before do
    multi.reset!
    script.current = script::Current.new(false)
    script.ran = []
  end

  it 'can be run twice in one session without constant warnings' do
    original = $stderr
    $stderr = StringIO.new
    Module.new.tap { |ns| 2.times { ns.module_eval(MultiSpec::MODULE_SRC, MultiSpec::SOURCE_PATH) } }
    expect($stderr.string).not_to include('already initialized')
  ensure
    $stderr = original
  end

  describe '.parse_args' do
    it 'takes the count from either end' do
      expect(multi.parse_args('5,get jade,sell jade')).to include(count: 5, commands: ['get jade', 'sell jade'])
      expect(multi.parse_args('get jade,sell jade,5')).to include(count: 5, commands: ['get jade', 'sell jade'])
    end

    it 'trims whitespace and drops empty steps' do
      expect(multi.parse_args(' 2 , get jade ,, sell jade ')).to include(count: 2, commands: ['get jade', 'sell jade'])
    end

    it 'keeps ;script steps in a comma list and accepts semicolons when there is no comma' do
      expect(multi.parse_args('3,get gem,;eloot sell,stow gem')).to include(commands: ['get gem', ';eloot sell', 'stow gem'])
      expect(multi.parse_args('3;get gem;stow gem')).to include(count: 3, commands: ['get gem', 'stow gem'])
    end

    it 'reads flags before the count or after a command' do
      expect(multi.parse_args('5,get jade')).to include(continue_on_missing: false, fast: false)
      expect(multi.parse_args('--continue --fast 5,get jade')).to include(count: 5, commands: ['get jade'], continue_on_missing: true, fast: true)
      expect(multi.parse_args('5,get jade --no-stop')).to include(commands: ['get jade'], continue_on_missing: true)
    end

    it 'reads a flag given as its own step, wherever it is' do
      ['5,--continue,get jade', '--continue,5,get jade', '5,get jade,--continue', '5;--continue;get jade'].each do |raw|
        expect(multi.parse_args(raw)).to include(count: 5, commands: ['get jade'], continue_on_missing: true)
      end
      expect(multi.parse_args('5,--fast,get jade')).to include(commands: ['get jade'], fast: true)
      expect(multi.parse_args('5,say pre--fast')).to include(commands: ['say pre--fast'], fast: false)
    end

    # dr-scripts' schedule.lic starts multi with
    # DRC.wait_for_script_to_complete('multi', [commands.join(',')]), which wraps
    # an argument containing whitespace in double quotes (lich-5
    # lib/dragonrealms/commons/common.rb:357); Script.start keeps them in vars[0].
    it 'reads the quoted argument a script passes through DRC.wait_for_script_to_complete' do
      quote = ->(arg) { arg =~ /\s/ ? "\"#{arg}\"" : arg }
      expect(multi.parse_args(quote.call('1,forage acantha,stow acantha'))).to include(count: 1, commands: ['forage acantha', 'stow acantha'])
      expect(multi.parse_args(quote.call('--continue 2,get jade'))).to include(count: 2, commands: ['get jade'], continue_on_missing: true)
      expect(multi.parse_args('"help"')).to eq(help: true)
    end

    # dr-scripts' t2.lic (training_list scripts) and burgle.lic (before/after)
    # split a profile line on spaces and pass the words through
    # DRC.wait_for_script_to_complete; no word has a space, so none is quoted.
    it 'reads the multi lines from the dr-scripts sample profiles' do
      words = ->(line) { line.split(' ').drop(1).join(' ') }
      expect(multi.parse_args(words.call('multi 1, release care'))).to include(count: 1, commands: ['release care'])
      expect(multi.parse_args(words.call('multi 2;get my yarn;drop my yarn'))).to include(count: 2, commands: ['get my yarn', 'drop my yarn'])
      expect(multi.parse_args(words.call('multi 1,khri stop plunder slight'))).to include(count: 1, commands: ['khri stop plunder slight'])
    end

    it 'leaves quotes inside a command alone' do
      expect(multi.parse_args('2,say "hi there"')).to include(count: 2, commands: ['say "hi there"'])
      expect(multi.parse_args('"2,say hi')).to include(count: nil)
    end

    it 'asks for help on empty input and the help words only' do
      [nil, '', 'help', '-h', '--help'].each { |raw| expect(multi.parse_args(raw)).to eq(help: true) }
      expect(multi.parse_args('2,help')).to include(help: false, commands: ['help'])
    end
  end

  describe '.run' do
    it 'repeats the whole sequence in order' do
      multi.run('2,get jade,sell jade')
      expect(multi.sent).to eq(['get jade', 'sell jade', 'get jade', 'sell jade'])
    end

    it 'shows usage and sends nothing without a positive count and a command' do
      ['get jade,sell jade', '0,get jade', '5'].each do |raw|
        multi.reset!
        multi.run(raw)
        expect(multi.sent).to be_empty
        expect(multi.said.first).to start_with('Invalid syntax.')
      end
    end

    [
      'Get what?',
      'Sell what?',
      'I could not find what you were referring to.',
      'What were you referring to?',
      'What were you trying to stow?  See STOW HELP for usage.'
    ].each do |line|
      it "stops when the game answers #{line.inspect}" do
        multi.replies['get jade'] = [nil, [line, prompt]]
        multi.run('5,get jade,sell jade')
        expect(multi.sent).to eq(['get jade', 'sell jade', 'get jade'])
        expect(multi.said).to include(a_string_including('iteration 2/5'))
      end
    end

    it 'keeps going past a missing item with --continue' do
      multi.replies['get jade'] = [['Get what?', prompt]]
      multi.run('--continue 2,get jade')
      expect(multi.sent).to eq(['get jade', 'get jade'])
    end

    it 'keeps reading past lines without a prompt, and ignores the phrase inside speech' do
      multi.replies['get jade'] = [['[LNet]-GSIV:Someone: "hi"', 'Get what?', prompt]]
      multi.run('3,get jade')
      expect(multi.sent).to eq(['get jade'])

      multi.reset!
      multi.replies['get jade'] = [['Someone asks, "Get what?"', prompt]]
      multi.run('2,get jade')
      expect(multi.sent).to eq(['get jade', 'get jade'])
    end

    it 'ignores output left over from before the command' do
      multi.buffer.push('Get what?', prompt)
      multi.run('1,get jade,sell jade')
      expect(multi.sent).to eq(['get jade', 'sell jade'])
    end

    ['...wait 3 seconds.', 'Wait 2 sec.'].each do |line|
      it "sends the command once more after #{line.inspect}" do
        multi.replies['get jade'] = [[line, prompt]]
        multi.run('1,get jade,sell jade')
        expect(multi.sent).to eq(['get jade', 'get jade', 'sell jade'])
      end
    end

    it 'moves on when no prompt arrives before the timeout' do
      allow(Time).to receive(:now) { Time.at(multi.clock) }
      multi.replies['get jade'] = [[]]
      multi.run('1,get jade,sell jade')
      expect(multi.sent).to eq(['get jade', 'sell jade'])
      expect(multi.clock).to be_within(0.1).of(multi::PROMPT_TIMEOUT)
    end

    it 'waits out roundtime and cast roundtime before sending' do
      multi.rt = 3
      multi.castrt = 2
      multi.run('1,get jade')
      expect([multi.rt, multi.castrt]).to eq([0, 0])
      expect(multi.pauses).to include(multi::RT_CUSHION)
    end

    it 'runs ;script steps with their arguments instead of sending them' do
      multi.run('2,get gem,;eloot sell all')
      expect(script.ran).to eq([['eloot', 'sell all']] * 2)
      expect(multi.sent).to eq(['get gem', 'get gem'])
    end

    it 'runs :script steps too, for front ends that strip the semicolon' do
      multi.run('2,get gem,:eloot sell all')
      expect(script.ran).to eq([['eloot', 'sell all']] * 2)
      expect(multi.sent).to eq(['get gem', 'get gem'])
    end

    it 'handles pause and sleep steps itself' do
      multi.run('1,pause 1.5,sleep 2,get jade')
      expect(multi.pauses).to include(1.5, 2.0)
      expect(multi.sent).to eq(['get jade'])
    end

    it 'takes seconds, minutes and hours in a pause step' do
      multi.run('1,pause 2s,pause 1.5m,sleep 1H')
      expect(multi.pauses).to eq([2.0, 90.0, 3600.0])
      expect(multi.sent).to be_empty
    end

    it 'sends nothing when the character is dead' do
      multi.dead = true
      multi.run('3,get jade')
      expect(multi.sent).to be_empty
      expect(multi.said).to eq(['Aborting multi: character is dead.'])
    end

    it 'reads the XML stream only while running, and restores it on an early stop' do
      multi.replies['get jade'] = [['Get what?', prompt]]
      multi.run('2,get jade')
      expect(multi.xml_while_sending).to eq([true])
      expect(script.current.want_downstream_xml).to be(false)
    end

    it 'does not wait for replies or stop on a missing item with --fast' do
      multi.replies['get jade'] = [['Get what?', prompt]]
      multi.run('--fast 2,get jade')
      expect(multi.sent).to eq(['get jade', 'get jade'])
      expect(multi.xml_while_sending).to eq([false, false])
    end

    it 'waits out roundtime from a --fast command once a pause has let the reply arrive' do
      multi.server = ->(_cmd) { multi.deliver(0.1, 3, 'Roundtime: 3 sec.', prompt) }
      multi.run('--fast 1,forage acantha,pause 1,stow acantha')
      expect(multi.sent).to eq(['forage acantha', 'stow acantha'])
      expect(multi.clock).to be_within(0.2).of(1 + 3)
    end
  end

  describe 'a command refused after its wait has already ended' do
    let(:refusal) { a_string_including("'stow acantha' may not have gone through") }

    # Every reply takes 0.3s, and forage gives 3s of roundtime. A room line's
    # prompt lands first and ends forage's wait, so stow is sent too early.
    before do
      allow(Time).to receive(:now) { Time.at(multi.clock) }
      multi.server = lambda do |cmd|
        case cmd
        when 'forage acantha'
          multi.deliver(0.05, 'Someone just arrived.', prompt)
          multi.deliver(0.3, 3, 'Roundtime: 3 sec.', prompt)
        when 'stow acantha'
          multi.deliver(0.3, '...wait 3 seconds.', prompt)
        else
          multi.deliver(0.3, 'Ok.', prompt)
        end
      end
    end

    it 'is reported once, and not resent, when another command follows' do
      multi.run('1,forage acantha,stow acantha,look')
      expect(multi.sent).to eq(['forage acantha', 'stow acantha', 'look'])
      expect(multi.said).to contain_exactly(refusal)
    end

    it 'is reported when it was the last command' do
      multi.run('1,forage acantha,stow acantha')
      expect(multi.said).to contain_exactly(refusal)
    end

    it 'is reported when a pause or a ;script follows' do
      ['pause 1', ';eloot'].each do |step|
        multi.said.clear
        multi.run("1,forage acantha,stow acantha,#{step},look")
        expect(multi.said).to contain_exactly(refusal)
      end
    end
  end

  describe 'refusal warnings' do
    it 'reports a command refused on every one of its sends' do
      multi.replies['get jade'] = Array.new(multi::MAX_SENDS) { ['...wait 1 seconds.', prompt] }
      multi.run('1,get jade,look')
      expect(multi.sent).to eq(['get jade'] * multi::MAX_SENDS + ['look'])
      expect(multi.said).to contain_exactly(a_string_including("'get jade' may not have gone through"))
    end

    it 'says nothing when the retry goes through, even with a second copy of the line buffered' do
      multi.replies['get jade'] = [['...wait 1 seconds.', prompt, '...wait 1 seconds.']]
      multi.run('1,get jade,look')
      expect(multi.said).to be_empty
    end

    it "ignores roundtime messages from a ;script step's own commands" do
      allow(script).to receive(:run) { multi.buffer.push('...wait 2 seconds.', prompt) }
      multi.run('1,get gem,;eloot,stow gem')
      expect(multi.sent).to eq(['get gem', 'stow gem'])
      expect(multi.said).to be_empty
    end

    it 'ignores roundtime messages from before it started' do
      multi.buffer.push('...wait 2 seconds.', prompt)
      multi.run('1,get jade')
      expect(multi.said).to be_empty
    end
  end

  # Verbatim DragonRealms replies (ClickHouse log index, 2026-12): "You are still
  # stunned." and "Sorry, you may only type ahead 1 command." / "... 2 commands."
  describe 'stuns and type-ahead refusals' do
    let(:stunned) { 'You are still stunned.' }

    it 'waits out a stun, then sends the command again' do
      multi.stunned_until = 2.0
      multi.replies['get jade'] = [[stunned, prompt]]
      multi.run('1,get jade,sell jade')
      expect(multi.sent).to eq(['get jade', 'get jade', 'sell jade'])
      expect(multi.clock).to be >= 2.0
      expect(multi.said).to be_empty
    end

    it 'gives up and warns when every send is refused' do
      multi.stunned_until = 1.0
      multi.replies['get jade'] = Array.new(multi::MAX_SENDS) { [stunned, prompt] }
      multi.run('1,get jade,sell jade')
      expect(multi.sent).to eq(['get jade'] * multi::MAX_SENDS + ['sell jade'])
      expect(multi.said).to contain_exactly(a_string_including("'get jade' may not have gone through"))
    end

    it 'waits about a minute for a stun that never clears, then resends anyway' do
      multi.stunned_until = Float::INFINITY
      multi.replies['get jade'] = Array.new(multi::MAX_SENDS) { [stunned, prompt] }
      multi.run('1,get jade')
      expect(multi.sent).to eq(['get jade'] * multi::MAX_SENDS)
      expect(multi.clock).to be_between(2 * 60, 2 * 61)
    end

    it 'does not resend after a stun when the character died' do
      multi.stunned_until = 1.0
      multi.server = lambda do |_cmd|
        multi.buffer.push(stunned, prompt)
        multi.dead = true
      end
      multi.run('2,get jade')
      expect(multi.sent).to eq(['get jade'])
      expect(multi.said).to eq(['Aborting multi: character is dead.'])
    end

    ['Sorry, you may only type ahead 1 command.', 'Sorry, you may only type ahead 2 commands.'].each do |line|
      it "warns, waits a second and moves on after #{line.inspect}" do
        multi.replies['get jade'] = [[line, prompt]]
        multi.run('1,get jade,sell jade')
        expect(multi.sent).to eq(['get jade', 'sell jade'])
        expect(multi.pauses).to include(1)
        expect(multi.said).to contain_exactly(a_string_including("'get jade' may not have gone through"))
      end
    end

    # The game refuses an extra command at once, ahead of the output of the
    # ones already queued, so the refusal here is another script's.
    it "does not send a queued command twice when another script's command is refused" do
      allow(Time).to receive(:now) { Time.at(multi.clock) }
      multi.server = lambda do |cmd|
        multi.deliver(0.1, 'Sorry, you may only type ahead 1 command.', prompt) if cmd == 'give art'
        multi.deliver(0.6, 'Ok.', prompt)
      end
      multi.run('1,give art,look')
      expect(multi.sent).to eq(['give art', 'look'])
      expect(multi.said).to contain_exactly(a_string_including("'give art' may not have gone through"))
    end

    it 'reports a type-ahead refusal that arrives after the wait ended' do
      allow(Time).to receive(:now) { Time.at(multi.clock) }
      multi.server = lambda do |cmd|
        if cmd == 'forage acantha'
          multi.deliver(0.05, 'Someone just arrived.', prompt)
          multi.deliver(0.3, 'Ok.', prompt)
        else
          multi.deliver(0.3, 'Sorry, you may only type ahead 1 command.', prompt)
        end
      end
      multi.run('1,forage acantha,stow acantha,pause 1')
      expect(multi.said).to contain_exactly(a_string_including("'stow acantha' may not have gone through"))
    end
  end
end
