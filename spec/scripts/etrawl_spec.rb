# Spec for etrawl.lic: the game-text patterns against real Mana Trawl lines
# (taken from game logs, names replaced), and the play/unpack/trade flows
# driven by a scripted fake game.

require_relative '../spec_helper'

module EtrawlSpec
  SOURCE_PATH = find_lic_source('etrawl.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  MODULE_SRC = extract_from_source(SOURCE, /^module ManaTrawl\n.*?^end\n/m, label: 'module ManaTrawl', source_path: SOURCE_PATH)

  # Everything ManaTrawl reaches by constant lookup resolves here first, so no
  # top-level GameObj/CharSettings/Room is defined for other specs to trip on.
  module Harness
    Obj = Struct.new(:id, :noun, :name)

    module CharSettings
      def self.store = (@store ||= {})
      def self.reset! = (@store = {})
      def self.[](key) = store[key]

      def self.[]=(key, value)
        store[key] = value
      end
    end

    module GameObj
      class << self
        attr_accessor :right_hand, :left_hand, :loot, :room_desc, :npcs, :inv

        def contents = (@contents ||= {})

        def reset!
          @right_hand = @left_hand = nil
          @loot = @room_desc = @npcs = @inv = []
          @contents = {}
        end
      end
    end

    # Held items and containers are Obj structs; #contents reads GameObj's
    # registry by id, as the real GameObj#contents does.
    Obj.class_eval do
      def contents = GameObj.contents[id]
    end

    module Lich
      module Messaging
        class << self
          def output = (@output ||= [])

          def mono(text, encode: false)
            output << (encode ? text.gsub('<', '&lt;').gsub('>', '&gt;') : text)
          end
        end
      end
    end

    module Room
      class << self
        attr_accessor :current_id

        def current = Struct.new(:id).new(current_id)
      end
    end
  end
end

Object.send(:remove_const, :ManaTrawl) if defined?(ManaTrawl)
EtrawlSpec::Harness.module_eval(EtrawlSpec::MODULE_SRC, EtrawlSpec::SOURCE_PATH)

RSpec.describe EtrawlSpec::Harness::ManaTrawl do
  harness = EtrawlSpec::Harness
  obj = harness::Obj

  # Real lines from game logs (other players' names replaced).
  lines = {
    new_entry: %(A robe-draped trawl-caster says, "Good luck!  That's good for 10 tries!" as you hand over an aevarch from your redeemed supply.),
    new_entry_held: %(A robe-draped trawl-caster says, "Good luck!  That's good for 10 tries!" as you hand over your last aevarch.),
    attempts: %(A robe-draped trawl-caster says, "You're all set, you still have 9 remaining attempts.  Good luck!"),
    last_attempt: %(A robe-draped trawl-caster says, "You're all set, you still have 1 remaining attempt.  Good luck!"),
    no_aevarch: %(A robe-draped trawl-caster says, "You don't have a valid aevarch to play this game!"),
    consolation: %(A robe-draped trawl-caster chuckles. "It's harder than it looks, even for someone of your stature!" they murmur, while stuffing 26 consolation aevit into your pocket.),
    waggle_miss: 'You waggle with intent, but the fragments resist, trembling violently.  A lash of white fire runs up your arm, biting deep before fading to a dull ache.  The pool sparkles mockingly, untouched.',
    fair_catch: '** You won a Fair Catch! **',
    fair_handoff: %(A robe-draped trawl-caster captures the unstable creation beneath a lid of glass. "Not quite settled," they murmur, passing you a box in exchange.),
    heave_ho: 'A robe-draped trawl-caster gives a freshly-created disfigured creature a heave-ho towards an a deep iridescent pond with crystal-clear water shimmering from warm fireglow!  After several seconds in the air, it splashes belly-first into the center, dousing everything in the nearby vicinity with water.',
    confirm: %(A tall and lanky pale girl says, "Please confirm you want to trade your salt-swollen formation in for 30 aevit.  This is not reversible.  Repeat this command to proceed."),
    paid: %(A tall and lanky pale girl grumbles, "You didn't like this salt-swollen formation I guess.  That's okay, here's some aevit!" as she hands you 30 aevit.),
    paid_comma: %(A tall and lanky pale girl grumbles, "You didn't like this purple starfish I guess.  That's okay, here's some aevit!" as she hands you 1,500 aevit.),
    paid_whorl: %(A tall and lanky pale girl grumbles, "You didn't like this water gobblet?  But, it's so....cute.  That's okay, here's a whorl of aevit!" as she hands you 60 aevit.),
    refused: %(A tall and lanky pale girl mumbles, "I'm sorry, that isn't an item that I am willing to trade."),
    puzzled: %(A tall and lanky pale girl looks at you for a moment with puzzlement before she exclaims, "If you don't like some of the prizes that you win here, I guess I can exchange them for aevit.  But who wouldn't want to keep a fishie!?")
  }

  describe 'game text' do
    it 'reads new entries and the attempt countdown' do
      expect(lines[:new_entry][described_class::NEW_ENTRY, :tries]).to eq('10')
      expect(lines[:new_entry_held]).to match(described_class::NEW_ENTRY)
      expect(lines[:attempts][described_class::ATTEMPTS_LEFT, :left]).to eq('9')
      expect(lines[:last_attempt][described_class::ATTEMPTS_LEFT, :left]).to eq('1')
      [:new_entry, :attempts, :last_attempt, :no_aevarch].each { |key| expect(lines[key]).to match(described_class::WAGGLE_RESPONSE) }
    end

    it 'matches the out-of-entries line, which the older catch-all pattern missed' do
      expect(lines[:no_aevarch]).to match(described_class::NO_AEVARCH)
      expect(lines[:no_aevarch]).not_to match(/don't have enough|no.*entries|no.*aevarch/i)
    end

    it 'reads the consolation aevit' do
      expect(lines[:consolation][described_class::CONSOLATION, :aevit]).to eq('26')
    end

    it 'reads every catch tier' do
      described_class::CATCH_TIERS.each_key do |tier|
        expect("** You won a #{tier}! **"[described_class::CATCH, :tier]).to eq(tier)
      end
    end

    it 'matches your own prize handoffs' do
      [
        %(A robe-draped trawl-caster chuckles. "You did something!" they exclaim, while handing you a consolation prize.),
        'A robe-draped trawl-caster collects the misshapen piece, discarding it quickly.  They hand you a faintly humming container as acknowledgment.',
        lines[:fair_handoff],
        'A robe-draped trawl-caster seals the construct away and offers you a token package in its place.',
        'A robe-draped trawl-caster inspects the creation, nods, and hands you a box in quiet recognition.',
        'A robe-draped trawl-caster eases the flawless creation into a saltglass-lined box and presents it to you.',
        'A robe-draped trawl-caster polishes the finished piece, boxes it, and places it reverently in your hands.'
      ].each { |line| expect(line).to match(described_class::HANDOFF), line }
    end

    it "ignores other players' handoffs and the trawl-caster's other lines" do
      [
        'A robe-draped trawl-caster eases the flawless creation into a saltglass-lined box and presents it to Adventurer.',
        "A robe-draped trawl-caster polishes the finished piece, boxes it, and places it reverently in Adventurer's hands.",
        lines[:new_entry], lines[:attempts], lines[:heave_ho]
      ].each { |line| expect(line).not_to match(described_class::HANDOFF), line }
    end

    it 'reads box looks in plain and sorted view' do
      expect('In the saltglass-lined box you see a bloated salt-swollen formation.').to match(described_class::LOOK_RESPONSE)
      expect('In the heavy backpack:').to match(described_class::LOOK_RESPONSE)
      expect('There is nothing in there.').to match(described_class::LOOK_EMPTY)
    end

    it "reads the pale girl's replies" do
      expect(lines[:confirm]).to match(described_class::TRADE_CONFIRM)
      expect(lines[:paid][described_class::TRADE_PAID, :aevit]).to eq('30')
      expect(lines[:paid_comma][described_class::TRADE_PAID, :aevit]).to eq('1,500')
      expect(lines[:paid_whorl][described_class::TRADE_PAID, :aevit]).to eq('60')
      [:refused, :puzzled].each { |key| expect(lines[key]).to match(described_class::TRADE_REFUSED) }
    end
  end

  # A scripted game: each command gets the next reply queued for it (nil when
  # none is queued or the reply doesn't match the pattern, as a timeout), and
  # get? hands out the lines that follow a waggle. Hands follow the commands:
  # a successful GET (or a :silent one, which sends no text, as the game does
  # for some container GETs) puts the item in a hand, and PUT/DROP empty it.
  let(:sent) { [] }
  let(:replies) { Hash.new { |hash, key| hash[key] = [] } }
  let(:stream) { [] }
  let(:messages) { [] }
  let(:backpack) { obj.new('100', 'backpack', 'heavy backpack') }

  before do
    harness::CharSettings.reset!
    harness::GameObj.reset!
    harness::GameObj.inv = [backpack]
    harness::Room.current_id = nil
    described_class.instance_variable_set(:@stats, nil)
    described_class.instance_variable_set(:@session, { pulls: 0, entries: 0, aevit: 0 })
    described_class.instance_variable_set(:@container, backpack)
    described_class.instance_variable_set(:@attempts_left, nil)

    game = self
    described_class.define_singleton_method(:dothistimeout) do |command, _timeout, pattern, interrupt: nil|
      game.sent << command
      reply = game.replies.find { |prefix, _| command.start_with?(prefix) }&.last&.shift
      reply = reply.call if reply.respond_to?(:call)
      game.update_hands(command, reply)
      next nil if interrupt&.call
      reply.is_a?(String) && reply.match?(pattern) ? reply : nil
    end
    described_class.define_singleton_method(:get?) { game.stream.shift }
    described_class.define_singleton_method(:msg) { |type, text| game.messages << [type, text] }
    described_class.define_singleton_method(:pause_script) { raise 'paused' }
    described_class.define_singleton_method(:record_pull) do |tier, aevit, items|
      @session[:pulls] += 1
      @session[:aevit] += aevit
      game.messages << [:pull, [tier, aevit, items]]
    end
  end

  def pulls = messages.select { |type, _| type == :pull }.map(&:last)

  # @param command [String] what the script sent
  # @param reply [String, Symbol, nil] the scripted reply
  def update_hands(command, reply)
    id = command[/\A(?:get|put|drop) #(\d+)/, 1] or return
    hands = EtrawlSpec::Harness::GameObj
    if command.start_with?('get')
      return unless reply == :silent || reply.to_s.match?(described_class::GOT)

      item = hands.contents.values.flatten.find { |o| o.id == id }
      hands.right_hand ? hands.left_hand = item : hands.right_hand = item
    elsif reply.to_s.match?(/\AYou (?:put|toss|drop)/)
      hands.right_hand = nil if hands.right_hand&.id == id
      hands.left_hand = nil if hands.left_hand&.id == id
    end
  end

  describe '.play' do
    before do
      allow(described_class).to receive(:await_result).and_return([nil, 20])
    end

    it 'finishes a part-used entry, plays the requested new entries, then stops' do
      replies['waggle pool'].push(lines[:attempts].sub('9', '2'), lines[:last_attempt], lines[:new_entry],
                                  *9.times.map { |n| lines[:attempts].sub('9', (9 - n).to_s) })
      described_class.play(1)

      expect(sent.count('waggle pool')).to eq(12)
      expect(described_class.instance_variable_get(:@session)).to include(entries: 1, pulls: 12)
      expect(messages).to include(['info', 'Finished 1 entry.'])
      # Once when the part-used entry runs out, once when the new one does.
      expect(messages.count { |_, text| text.to_s.start_with?('Entry used up.') }).to eq(2)
    end

    it 'stops on the out-of-entries line and points at the magister on a first-pull failure' do
      replies['waggle pool'].push(lines[:no_aevarch])
      described_class.play(nil)

      expect(sent).to eq(['waggle pool'])
      expect(messages.map(&:last)).to include('Out of entries.', a_string_including('ASK MAGISTER ABOUT REDEEMED'))
    end

    it 'stops when the trawl-caster does not answer' do
      described_class.play(nil)
      expect(messages).to include(['error', 'The trawl-caster did not answer the waggle. Stopping.'])
    end
  end

  describe '.await_result' do
    it 'returns the consolation aevit' do
      stream.push(lines[:waggle_miss], 'Roundtime: 3 sec.', lines[:consolation])
      expect(described_class.await_result).to eq([nil, 26])
    end

    it 'returns the catch tier once the prize is handed over' do
      stream.push(lines[:fair_catch], lines[:fair_handoff])
      harness::GameObj.right_hand = obj.new('200', 'box', 'saltglass-lined box')
      expect(described_class.await_result).to eq(['Fair Catch', 0])
    end

    it 'reads the buffered catch line when the hand fills first' do
      harness::GameObj.right_hand = obj.new('200', 'box', 'saltglass-lined box')
      stream.push(nil, lines[:fair_catch], lines[:fair_handoff])
      expect(described_class.await_result.first).to eq('Fair Catch')
    end
  end

  describe '.unpack' do
    let(:box) { obj.new('200', 'box', 'saltglass-lined box') }
    let(:formation) { obj.new('201', 'formation', 'bloated salt-swollen formation') }
    let(:vissi) { obj.new('202', 'vissi', 'Higher Self vissi') }

    before do
      harness::GameObj.contents[box.id] = [formation, vissi]
      replies['open #200'] << 'You open a saltglass-lined box.'
      replies['look in #200'] << 'In the saltglass-lined box you see a bloated salt-swollen formation and a Higher Self vissi.'
      replies['get #201'] << 'You remove a bloated salt-swollen formation from in your saltglass-lined box.'
      replies['get #202'] << 'You remove a Higher Self vissi from in your saltglass-lined box.'
      replies['put #201'] << 'You put a bloated salt-swollen formation in your heavy backpack.'
      replies['put #202'] << 'You put a Higher Self vissi in your heavy backpack.'
      replies['drop #200'] << 'You toss aside your box, having emptied it.  Litterbug!'
    end

    it 'stows the contents by id, saves tradeable prizes for trading, and drops the box' do
      expect(described_class.unpack(box, 'Fair Catch')).to eq([formation.name, vissi.name])
      expect(sent).to eq(['open #200', 'look in #200', 'get #201 from #200', 'put #201 in #100',
                          'get #202 from #200', 'put #202 in #100', 'drop #200'])
      expect(described_class.pending_trades).to eq(['201'])
    end

    it 'saves nothing for trading from other tiers' do
      described_class.unpack(box, 'Favored Cast')
      expect(described_class.pending_trades).to be_empty
    end

    it 'keeps the box when set to' do
      harness::CharSettings['keep_boxes'] = true
      replies['put #200'] << 'You put a saltglass-lined box in your heavy backpack.'
      described_class.unpack(box, 'Fair Catch')
      expect(sent.last).to eq('put #200 in #100')
    end

    context 'when the box contents never show up' do
      let(:empty_reply) { 'You try to empty the contents of your saltglass-lined box into your heavy backpack' }

      before do
        harness::GameObj.contents.delete(box.id)
        # Don't sit out the real 3-second wait for contents that never come.
        allow(described_class).to receive(:wait_for).and_return(false)
      end

      it 'empties the box into the container, checks it is empty, then drops it' do
        replies['empty #200'] << "#{empty_reply}, and everything falls in quite nicely."
        replies['look in #200'] << 'There is nothing in there.'
        expect(described_class.unpack(box, 'Fair Catch')).to eq(['unknown (from saltglass-lined box)'])
        expect(sent).to eq(['open #200', 'look in #200', 'empty #200 in #100', 'look in #200', 'drop #200'])
      end

      [
        ['the container is full', ', but nothing will fit.'],
        ['only some of it fits', ', but you fill up the backpack with 1 item, leaving the rest in the box.'],
        ['the game does not answer', nil]
      ].each do |label, ending|
        it "pauses instead of dropping the box when #{label}" do
          replies['empty #200'] << "#{empty_reply}#{ending}" if ending
          expect { described_class.unpack(box, 'Fair Catch') }.to raise_error('paused')
          expect(sent).not_to include('drop #200')
        end
      end

      it 'pauses when the EMPTY looks fine but the box is not empty after all' do
        replies['empty #200'] << "#{empty_reply}, and everything falls in quite nicely."
        replies['look in #200'] << 'In the saltglass-lined box you see a vissi extractor.'
        expect { described_class.unpack(box, 'Fair Catch') }.to raise_error('paused')
        expect(sent).not_to include('drop #200')
      end
    end

    it 'pauses instead of dropping a box it could not empty' do
      replies['get #202'].clear
      expect { described_class.unpack(box, 'Fair Catch') }.to raise_error('paused')
      expect(messages.last.last).to include('still has Higher Self vissi in it')
      expect(sent).not_to include('drop #200')
    end
  end

  describe '.trade_pending' do
    let(:formation) { obj.new('201', 'formation', 'bloated salt-swollen formation') }
    let(:girl) { obj.new('300', 'girl', 'tall and lanky pale girl') }

    before do
      harness::CharSettings['pending_trade'] = ['201', '999']
      harness::GameObj.contents[backpack.id] = [formation]
      replies['look in #100'] << 'In the heavy backpack you see a bloated salt-swollen formation.'
      replies['get #201'] << 'You remove a bloated salt-swollen formation from in your heavy backpack.'
      # Walking to the Dark Cave puts the pale girl in the room.
      pale_girl = girl
      allow(described_class).to receive(:go_to) do |room_id|
        harness::GameObj.npcs = room_id == described_class::TRADE_ROOM_ID ? [pale_girl] : []
      end
      # The '999' prize is gone, so don't sit out the real 3-second wait for it.
      allow(described_class).to receive(:wait_for) { |_seconds, &block| block.call }
    end

    it 'trades each saved prize and keeps the aevit' do
      replies['ask #300'].push(lines[:confirm], lines[:paid])
      described_class.trade_pending

      expect(sent).to eq(['look in #100', 'get #201 from #100', 'ask #300 about trade', 'ask #300 about trade'])
      expect(described_class.stats['traded_aevit']).to eq(30)
      expect(described_class.pending_trades).to be_empty
      expect(messages).to include(['info', 'Traded for 30 aevit.'])
    end

    it 'trades a prize whose GET sends no text, only the hand update' do
      replies['get #201'].replace([:silent])
      replies['ask #300'].push(lines[:confirm], lines[:paid])
      described_class.trade_pending

      expect(sent).to eq(['look in #100', 'get #201 from #100', 'ask #300 about trade', 'ask #300 about trade'])
      expect(described_class.stats['traded_aevit']).to eq(30)
    end

    it 'puts back anything already in your hands before the next GET' do
      leftover = obj.new('202', 'flakes', 'ruby red fish flakes')
      harness::GameObj.right_hand = leftover
      replies['put #202'] << 'You put some ruby red fish flakes in your heavy backpack.'
      replies['ask #300'].push(lines[:confirm], lines[:paid])
      described_class.trade_pending

      expect(sent.first(3)).to eq(['look in #100', 'put #202 in #100', 'get #201 from #100'])
      expect(described_class.pending_trades).to be_empty
    end

    it 'keeps a prize it could not pick up on the list' do
      replies['get #201'].replace(['You need a free hand to pick that up.'])
      described_class.trade_pending

      expect(sent).not_to include('ask #300 about trade')
      expect(described_class.pending_trades).to eq(['201'])
    end

    it 'puts a refused prize back and drops it from the list' do
      replies['ask #300'] << lines[:refused]
      replies['put #201'] << 'You put a bloated salt-swollen formation in your heavy backpack.'
      described_class.trade_pending

      expect(sent.last).to eq('put #201 in #100')
      expect(described_class.pending_trades).to be_empty
    end

    it 'keeps the list when the girl does not answer' do
      replies['put #201'] << 'You put a bloated salt-swollen formation in your heavy backpack.'
      described_class.trade_pending

      expect(described_class.pending_trades).to eq(['201'])
      expect(messages.map(&:last)).to include(a_string_including("didn't answer"))
    end

    it 'keeps the list when the container look fails' do
      replies['look in #100'].clear
      described_class.trade_pending

      expect(described_class.pending_trades).to eq(['201', '999'])
      expect(sent).to eq(['look in #100'])
    end
  end

  describe 'helpers' do
    it 'finds the container by noun or by word prefixes of its name' do
      satchel = obj.new('101', 'satchel', 'black silk satchel')
      harness::GameObj.inv = [backpack, satchel]
      expect(described_class.find_container('backpack')).to eq(backpack)
      expect(described_class.find_container('bl sil')).to eq(satchel)
      expect(described_class.find_container('cloak')).to be_nil
    end

    it 'does not offer a held container, since unpacking needs both hands' do
      harness::GameObj.inv = [backpack]
      harness::GameObj.right_hand = obj.new('102', 'satchel', 'black silk satchel')
      expect(described_class.find_container('satchel')).to be_nil
    end

    it 'encodes the help so its <name> placeholders are shown, not eaten as XML' do
      harness::Lich::Messaging.output.clear
      described_class.show_help
      expect(harness::Lich::Messaging.output.last).to include(';etrawl set container &lt;name&gt;').and include('&lt;number&gt;')
    end

    it 'labels catches with their prize tier' do
      expect(described_class.catch_label('Shallow Cast')).to eq('Shallow Cast (T1)')
      expect(described_class.catch_label('Fair Catch')).to eq('Fair Catch (T2)')
      expect(described_class.catch_label('Favored Cast')).to eq('Favored Cast (T3)')
      expect(described_class.catch_label('Grand Reel')).to eq('Grand Reel (T4)')
      expect(described_class.catch_label('Deep Bounty')).to eq('Deep Bounty (T5)')
      expect(described_class.catch_label('Lustrous Haul')).to eq('Lustrous Haul (T6)')
      expect(described_class.catch_label('Radiant Pull')).to eq('Radiant Pull (T7)')
      expect(described_class.catch_label('Gilded Catch')).to eq('Gilded Catch (T7)')
      expect(described_class.catch_label('Mythic Haul')).to eq('Mythic Haul (T8)')
      expect(described_class.catch_label('Unknown')).to eq('Unknown')
    end

    it 'shows the catches highest tier first, each with its tier' do
      allow(described_class).to receive(:log_path).and_return('etrawl.csv')
      described_class.stats['catches'].merge!('Shallow Cast' => 4, 'Mystery Catch' => 2, 'Grand Reel' => 1, 'Fair Catch' => 3, 'Favored Cast' => 4)
      harness::Lich::Messaging.output.clear
      described_class.show_stats

      catches = harness::Lich::Messaging.output.last[/Catches:\n(.*?)\n\n/m, 1].lines.map(&:strip)
      # Highest tier first, unknown catches last.
      expect(catches).to eq(['1  Grand Reel (T4)', '4  Favored Cast (T3)', '3  Fair Catch (T2)', '4  Shallow Cast (T1)', '2  Mystery Catch'])
    end

    it 'quotes CSV fields only when needed' do
      expect(described_class.csv_field('Fair Catch')).to eq('Fair Catch')
      expect(described_class.csv_field('a, b')).to eq('"a, b"')
      expect(described_class.csv_field('say "hi"')).to eq('"say ""hi"""')
    end

    it 'starts lifetime stats fresh without sharing the defaults' do
      described_class.stats['catches']['Fair Catch'] = 1
      described_class.instance_variable_set(:@stats, nil)
      expect(described_class.stats['catches']).to be_empty
    end

    it 'reloads without already-initialized constant warnings' do
      expect { EtrawlSpec::Harness.module_eval(EtrawlSpec::MODULE_SRC) }.not_to output(/already initialized/).to_stderr
    end
  end
end
