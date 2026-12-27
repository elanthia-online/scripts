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
    it 'matches XML hand-populated tags in @get_regex' do
      expect(get_regex).to match('<left exist="522134" noun="targe">winter white spiked targe</left>')
      expect(get_regex).to match('<right exist="522135" noun="katana">sunny yellow katana</right>')
    end

    it 'matches XML hand-emptied tags in @put_regex' do
      expect(put_regex).to match('<left>Empty</left>')
      expect(put_regex).to match('<right>Empty</right>')
    end
  end

  describe 'Inventory.return_ready_list and Inventory.stow_ready_list' do
    let(:obj_class) { Struct.new(:id, :name) }
    let(:targe) { obj_class.new('522134', 'winter white spiked targe') }
    let(:calls) { [] }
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
        define_singleton_method(:get_command) do |cmd, regex, **kw|
          recorder << [cmd, regex, kw]
          step = reply_queue.shift || { lines: [], held: held_state[:value] }
          held_state[:value] = step[:held]
          step[:lines]
        end
      end)

      %w[return_ready_list stow_ready_list].each do |name|
        inventory.module_eval(extract_lic_method(source, name, source_path: eloot_path))
      end
    end

    it 'readies a scripted shield via ELoot.get_command with XML hand tags and timeout: 3' do
      responses << {
        lines: [
          '<left exist="522134" noun="targe">winter white spiked targe</left>',
          'With a slight roll of your shoulder, you slide a winter white spiked targe free and grip it firmly.',
          '<prompt time="1">&gt;</prompt>'
        ],
        held: true
      }

      expect(inventory.return_ready_list(:shield, targe)).to be true
      expect(calls.size).to eq(1)
      cmd, regex, kw = calls.first
      expect(cmd).to eq('ready shield')
      expect(regex).to match('<left exist="522134" noun="targe">winter white spiked targe</left>')
      expect(kw).to eq(timeout: 3)
      expect(sleeps[:count]).to eq(0)
    end

    it 'stows a scripted shield via ELoot.get_command with XML hand tags and timeout: 3' do
      held[:value] = true
      responses << {
        lines: [
          '<left>Empty</left>',
          'With careful precision, you slide a winter white spiked targe into place over one shoulder.',
          '<prompt time="2">&gt;</prompt>'
        ],
        held: false
      }

      expect(inventory.stow_ready_list(:shield, targe)).to be true
      expect(calls.size).to eq(1)
      cmd, regex, kw = calls.first
      expect(cmd).to eq('store shield')
      expect(regex).to match('<left>Empty</left>')
      expect(kw).to eq(timeout: 3)
      expect(sleeps[:count]).to eq(0)
    end

    it 'retries if the item has not yet left the hand' do
      held[:value] = true
      responses << { lines: [], held: true }
      responses << { lines: ['<left>Empty</left>', '<prompt time="3">&gt;</prompt>'], held: false }

      expect(inventory.stow_ready_list(:shield, targe)).to be true
      expect(calls.map(&:first)).to eq(['store shield', 'store shield'])
      expect(sleeps[:count]).to eq(1)
    end
  end
end
