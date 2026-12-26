# frozen_string_literal: true

require_relative '../../spec_helper'

# Scripted shields, weapons, and sheaths emit custom prose on `ready`, `store`, and
# `_drag` that does not start with standard "You remove/put..." wording. Waiting on
# stripped text regexes caused 3-5 second timeouts on every stow/draw even though
# GemStone IV always emits XML hand-state tags (<left exist="...">, <left>Empty</left>).
RSpec.describe 'ELoot XML hand matching for ready/store/store_item' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:get_regex) do
    block = source[/^\s*@get_regex\s*=\s*Regexp\.union\((?:.|\n)*?^\s*\)/]
    eval(block.sub(/\A\s*@get_regex\s*=\s*/, '')) # rubocop:disable Security/Eval
  end

  let(:put_regex) do
    block = source[/^\s*@put_regex\s*=\s*Regexp\.union\((?:.|\n)*?^\s*\)/]
    eval(block.sub(/\A\s*@put_regex\s*=\s*/, '')) # rubocop:disable Security/Eval
  end

  describe '@get_regex and @put_regex' do
    it 'matches XML hand-populated tags and whip verbs in @get_regex' do
      expect(get_regex).to match('<left exist="522134" noun="targe">winter white spiked targe</left>')
      expect(get_regex).to match('<right exist="522135" noun="katana">sunny yellow katana</right>')
      expect(get_regex).to match('You quickly whip the white ora aegis off your shoulder and onto your awaiting arm.')
    end

    it 'matches XML hand-emptied tags in @put_regex' do
      expect(put_regex).to match('<left>Empty</left><prompt time="1700000000">&gt;</prompt>')
      expect(put_regex).to match('<right>Empty</right>')
    end
  end

  describe 'Inventory.return_ready_list and Inventory.stow_ready_list' do
    let(:obj_class) { Struct.new(:id, :name) }
    let(:targe) { obj_class.new('522134', 'winter white spiked targe') }
    let(:calls) { [] }
    let(:waits) { { count: 0 } }
    let(:sleeps) { { count: 0 } }
    let(:held) { { value: false } }
    let(:responses) { [] }

    let(:inventory) do
      sleep_counter = sleeps
      Module.new do
        define_singleton_method(:open_single_container) { |_| nil }
        define_singleton_method(:sleep) { |_| sleep_counter[:count] += 1 }
      end
    end

    before do
      recorder = calls
      wait_counter = waits
      held_state = held
      reply_queue = responses
      get_rx = get_regex
      put_rx = put_regex
      shield_item = targe

      data = Struct.new(:get_regex, :put_regex).new(get_rx, put_rx)
      stub_const('Inventory', inventory)
      stub_const('ReadyList', Module.new do
        define_singleton_method(:ready_list) { { shield: shield_item } }
        define_singleton_method(:store_list) { { shield: 'wear' } }
      end)
      stub_const('ELoot', Module.new do
        define_singleton_method(:data) { data }
        define_singleton_method(:fix_item_key) { |k| k }
        define_singleton_method(:in_hand?) { |_| held_state[:value] }
        define_singleton_method(:wait_rt) { wait_counter[:count] += 1 }
      end)

      util = Module.new do
        define_singleton_method(:issue_command) do |cmd, start_pattern, end_pattern = nil, **kw|
          recorder << [cmd, start_pattern, end_pattern, kw]
          step = reply_queue.shift || { lines: [], held: held_state[:value] }
          held_state[:value] = step[:held]
          step[:lines]
        end
      end
      lich = Module.new
      lich.const_set(:Util, util)
      stub_const('Lich', lich)

      %w[ready_list_command return_ready_list stow_ready_list].each do |name|
        inventory.module_eval(extract_lic_method(source, name, source_path: eloot_path))
      end
    end

    it 'readies a scripted shield via XML hand tags without sleeping' do
      responses << {
        lines: ['<left exist="522134" noun="targe">winter white spiked targe</left><prompt time="1">&gt;</prompt>'],
        held: true
      }

      expect(inventory.return_ready_list(:shield, targe)).to be true
      expect(calls.size).to eq(1)
      cmd, start_rx, end_rx, kw = calls.first
      expect(cmd).to eq('ready shield')
      expect(start_rx).to match('<left exist="522134" noun="targe">winter white spiked targe</left>')
      expect(end_rx).to match('</left>')
      expect(kw).to include(usexml: true, timeout: 3)
      expect(sleeps[:count]).to eq(0)
      expect(waits[:count]).to eq(0)
    end

    it 'waits out RT and retries when store bounces on ...wait' do
      held[:value] = true
      responses << { lines: ['...wait 1 seconds.'], held: true }
      responses << { lines: ['<left>Empty</left><prompt time="2">&gt;</prompt>'], held: false }

      expect(inventory.stow_ready_list(:shield, targe)).to be true
      expect(calls.map(&:first)).to eq(['store shield', 'store shield'])
      expect(waits[:count]).to eq(1)
    end

    it 'does not re-issue ready when it succeeded with roundtime' do
      responses << {
        lines: ['<left exist="522134" noun="targe">winter white spiked targe</left>', 'Roundtime: 1 sec.'],
        held: true
      }

      expect(inventory.return_ready_list(:shield, targe)).to be true
      expect(calls.size).to eq(1)
      expect(waits[:count]).to eq(1)
    end
  end

  describe 'Inventory.store_item' do
    let(:obj_class) { Struct.new(:id, :name, :contents) }
    let(:dagger) { obj_class.new('522134901', 'perfect rhimar dagger', nil) }
    let(:scabbard) { obj_class.new('522134890', "ko'nag scabbard", []) }
    let(:captured) { [] }
    let(:in_hand) { { value: true } }

    let(:inventory) do
      Module.new do
        define_singleton_method(:open_single_container) { |_| nil }
        define_singleton_method(:sleep) { |_| nil }
        define_singleton_method(:waitrt?) { nil }
      end
    end

    before do
      recorder = captured
      held_state = in_hand
      put_rx = put_regex
      data = Struct.new(:put_regex, :look_regex, :sacks_full, :settings).new(put_rx, /In the/, {}, { auto_close: [], crumbly: [] })

      stub_const('Inventory', inventory)
      stub_const('ELoot', Module.new do
        define_singleton_method(:data) { data }
        define_singleton_method(:msg) { |**| nil }
        define_singleton_method(:record_room_tool_stow) { |_, _| { settled: false } }
        define_singleton_method(:in_hand?) { |_| held_state[:value] }
        define_singleton_method(:get_command) do |cmd, regex, **kw|
          recorder << [cmd, regex, kw]
          held_state[:value] = false
          ['<left>Empty</left><prompt time="1">&gt;</prompt>']
        end
      end)
      stub_const('GameObj', Module.new { define_singleton_method(:containers) { {} } })

      inventory.module_eval(extract_lic_method(source, 'store_item', source_path: eloot_path))
    end

    it 'passes an XML hand-empty end_pattern so scripted sheath stows complete without timing out' do
      expect(inventory.store_item(scabbard, dagger, true)).to be true
      expect(captured.size).to eq(1)
      cmd, regex, kw = captured.first
      expect(cmd).to eq("_drag ##{dagger.id} ##{scabbard.id}")
      expect(regex).to match('<left>Empty</left>')
      expect(kw[:end_pattern]).to match('</left>')
      expect(kw[:end_pattern]).to match('<prompt')
    end
  end
end
