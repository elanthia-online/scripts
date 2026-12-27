# frozen_string_literal: true

require_relative '../spec_helper'

# bsprofiles.lic can't be loaded outside Lich; this drives the editor's real
# fence_area and role_ids over a small stand-in area: rooms 10-12, entered from
# room 9. Room 12 is also u112.
RSpec.describe 'bsprofiles Fence' do
  path = find_lic_source('bsprofiles.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  methods = %w[fence_area role_ids].map do |name|
    extract_from_source(source, /^    def #{name}\b.*?^    end\n/m, label: name, source_path: path)
  end

  editor_class = Class.new do
    room = Struct.new(:id)
    const_set(:BSProfiles, Module.new do
      define_singleton_method(:pieces) { |ids| [ids] }
      define_singleton_method(:perimeter) { |_ids| [9] }
      define_singleton_method(:resolve_room) { |text| text == 'u112' ? room.new(12) : (room.new(text.to_i) if text.match?(/\A\d+\z/)) }
    end)
    class_eval(methods.join("\n"), path)
    attr_reader :settings, :message

    def initialize(start) = @settings = { 'hunting_room_id' => start, 'hunting_boundaries' => '4, 5' }
    def area_room_ids = [10, 11, 12]
    def creature_area = { name: 'the test area' }
    def set_from_tool(key, value) = @settings[key] = value
    def invalidate_hunt = nil
    def sheet_for(_ids) = nil
    def status(_tab, text) = @message = text
  end

  define_method(:fence) { |start| editor_class.new(start).tap(&:fence_area) }

  it 'moves a start room outside the area into it, and says so' do
    editor = fence('1')
    expect(editor.settings).to eq('hunting_room_id' => '10', 'hunting_boundaries' => '9')
    expect(editor.message).to include('start room moved from 1 to 10')
  end

  it 'keeps a start room already in the area as it was written' do
    %w[12 u112].each do |start|
      editor = fence(start)
      expect(editor.settings['hunting_room_id']).to eq(start)
      expect(editor.message).not_to include('start room moved')
    end
  end

  it 'sets a start room when there is none' do
    editor = fence('')
    expect(editor.settings['hunting_room_id']).to eq('10')
    expect(editor.message).not_to include('start room moved')
  end
end
