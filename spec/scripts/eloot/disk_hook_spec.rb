# frozen_string_literal: true

require_relative '../../spec_helper'
require 'timeout'

# RSpec for the downstream hook ELoot.disk_usage installs to track the character's disk.
#
# Reported behavior (user report, 2026-12): after a death the window stopped showing game
# text for good while scripts kept running. The disk disintegrates on death, and the hook
# waited for the new one to be listed in the room. Hooks run on the thread that parses the
# room list, so when the message came before the listing, the wait never ended.
RSpec.describe 'ELoot disk hook' do
  let(:eloot_path) { find_lic_source('eloot.lic', from: File.expand_path('..', __dir__)) }
  let(:source) { File.read(eloot_path) }

  let(:disk_class) { Struct.new(:id, :name, :noun) }
  let(:old_disk) { disk_class.new('100', 'Testchar disk', 'disk') }
  let(:new_disk) { disk_class.new('200', 'Testchar disk', 'disk') }
  let(:data) { Struct.new(:settings, :disk).new({ use_disk: true }, nil) }
  let(:room) { [] } # what the parser has listed so far

  let(:new_disk_message) { "A small circular container suddenly appears and floats rather serenely over to you.\r\n" }
  let(:prompt) { "<prompt time=\"1797726662\">&gt;</prompt>\r\n" }

  let(:installed) { {} } # hooks already registered with Lich, by name

  let(:eloot) do
    listed = room
    state = data
    installed = self.installed
    eloot = Module.new
    eloot.const_set(:ELoot, eloot)
    eloot.const_set(:Disk, Module.new.tap { |m| m.define_singleton_method(:mine) { listed.first } })
    eloot.const_set(:GameObj, Module.new.tap { |m| m.define_singleton_method(:[]) { |id| listed.find { |o| o.id == id } } })
    eloot.const_set(:DownstreamHook, Module.new.tap do |m|
      m.define_singleton_method(:list) { installed.keys }
      m.define_singleton_method(:add) { |name, action, persist: false| installed[name] = [action, persist] }
    end)
    eloot.define_singleton_method(:data) { state }
    eloot.module_eval(extract_lic_method(source, 'disk_usage', source_path: eloot_path))
    eloot
  end

  # The hook registered now; each disk_usage call (one per eloot run) replaces it.
  def hook
    eloot.disk_usage unless installed.key?('eloot_diskintegration')
    installed.fetch('eloot_diskintegration').first
  end

  def feed(line)
    Timeout.timeout(2) { hook.call(line) }
  end

  it 'returns at once when the message comes before the disk is listed, then picks the disk up' do
    expect(feed(new_disk_message)).to eq(new_disk_message)
    expect(feed(prompt)).to eq(prompt)
    expect(data.disk).to be_nil

    room << new_disk
    feed("<component id='room objs'>  You also see the Testchar disk.</component>\r\n")
    expect(data.disk).to equal(new_disk)
  end

  it 'picks the disk up when a run starts between the message and the listing' do
    feed(new_disk_message)
    eloot.disk_usage # a looting run starts before the room lists the disk
    expect(data.disk).to be_nil

    room << new_disk
    feed("<component id='room objs'>  You also see the Testchar disk.</component>\r\n")
    expect(data.disk).to equal(new_disk)
  end

  it 'uses the disk at once when it is already listed' do
    hook
    room << new_disk
    feed(new_disk_message)
    expect(data.disk).to equal(new_disk)
  end

  it 'picks up the replacement after the old disk disintegrates' do
    room << old_disk
    hook
    expect(data.disk).to equal(old_disk)

    room.clear
    feed("The <a exist=\"100\" noun=\"disk\">Testchar disk</a> disintegrates, dropping a steel chest on the ground.\r\n")
    expect(data.disk).to be_nil

    feed(new_disk_message)
    room << new_disk
    feed(prompt)
    expect(data.disk).to equal(new_disk)
  end

  it 'replaces the hook an older version left registered' do
    old_hook = proc { |server| server }
    installed['eloot_diskintegration'] = [old_hook, true]

    eloot.disk_usage
    expect(hook).not_to equal(old_hook)
    expect(installed['eloot_diskintegration'].last).to be(true)
  end

  it 'leaves the disk alone on other lines' do
    hook
    room << new_disk
    feed(prompt)
    expect(data.disk).to be_nil
  end
end
