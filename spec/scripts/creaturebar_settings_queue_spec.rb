# frozen_string_literal: true

require 'monitor'
require_relative '../spec_helper'

# Settings OK/Apply runs on another thread and queues its change; the bar's run
# loop applies the queue and close saves whatever is left. These drive the real
# apply_next_change and close from NativeDashboard over a minimal stand-in.
RSpec.describe 'creaturebar settings queue' do
  path = find_lic_source('creaturebar.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  apply_src = source[/^      def apply_next_change\n.*?^      end\n/m] || raise('apply_next_change not found')
  close_src = source[/^      def close\n        return if @closed\n        @lock\.synchronize.*?^      end\n/m] || raise('close not found')

  let(:dashboard_class) do
    Class.new do
      const_set(:TINT_KEYS, [].freeze)
      const_set(:Lich, Module.new).const_set(:WebUI, Module.new { define_singleton_method(:close) { |*| nil } })
      class_eval(apply_src, path)
      class_eval(close_src, path)
      attr_reader :saved, :ticks

      def initialize(assets:, done:, &on_tick)
        @assets, @done, @on_tick = assets, done, on_tick
        @lock = Monitor.new
        @wake = @lock.new_cond
        @config, @saved, @panel_pool, @pending_changes = {}, {}, {}, []
        @closed, @ticks = false, 0
        @save = proc { |config| @saved = config.dup }
      end

      def queue(key, value) = @pending_changes << proc { |config| config[key] = value }

      def save_geometry(*) = nil

      def tick
        @ticks += 1
        @on_tick&.call(self)
      end
    end
  end

  def dashboard(&on_tick)
    dashboard_class.new(assets: double(close: nil, reload: nil), done: double(cancel: nil), &on_tick)
  end

  it 'applies queued changes in order, saving and redrawing for each' do
    bar = dashboard
    bar.queue('x', 1)
    bar.queue('x', 2)
    nil while bar.apply_next_change
    expect(bar.saved).to eq('x' => 2)
    expect(bar.ticks).to eq(2)
  end

  it 'saves the rest of the queue when the bar closes while a change is being applied' do
    bar = dashboard(&:close)
    bar.queue('x', 1)
    bar.queue('x', 2)
    bar.queue('y', 3)
    nil while bar.apply_next_change
    expect(bar.saved).to eq('x' => 2, 'y' => 3)
  end

  it 'saves changes still queued when the bar closes' do
    bar = dashboard
    bar.queue('x', 1)
    bar.queue('y', 2)
    bar.close
    expect(bar.saved).to eq('x' => 1, 'y' => 2)
  end

  it 'has nothing to do once the queue is empty' do
    expect(dashboard.apply_next_change).to be(false)
  end
end
