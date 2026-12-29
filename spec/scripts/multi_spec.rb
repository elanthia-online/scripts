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
    attr_accessor :sent, :said, :pauses, :replies, :buffer, :dead, :rt, :castrt, :clock, :xml_while_sending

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
    end

    def put(cmd)
      sent << cmd
      xml_while_sending << Harness::Script.current.want_downstream_xml
      buffer.concat(replies[cmd].shift || ['Ok.', PROMPT])
    end

    def get? = buffer.shift
    def dead? = dead
    def checkrt = rt
    def checkcastrt = castrt
    def waitrt? = (self.rt = 0)
    def waitcastrt? = (self.castrt = 0)
    def echo(msg) = said << msg
    def respond(msg = '') = said << msg

    def pause(seconds = 1)
      pauses << seconds
      self.clock += seconds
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

    it 'handles pause and sleep steps itself' do
      multi.run('1,pause 1.5,sleep 2,get jade')
      expect(multi.pauses).to include(1.5, 2.0)
      expect(multi.sent).to eq(['get jade'])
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
  end
end
