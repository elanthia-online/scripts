# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require 'yaml'
require_relative '../spec_helper'

# Lich drops a Save click made on a page whose fields have since been replaced,
# so an edit in the calibrator must leave the fields' keys alone and write
# corrected values into them. This drives the real field methods over a
# stand-in page; the .lic itself can't be loaded outside Lich.
RSpec.describe 'calibrate_creaturebar fields' do
  path = find_lic_source('calibrate_creaturebar.lic', from: __dir__)
  source = File.read(path, encoding: 'UTF-8').gsub("\r\n", "\n")
  extract = ->(pattern, label) { extract_from_source(source, pattern, label: label, source_path: path) }
  fields_src = extract.call(/^    FIELDS = \{\n.*?^    \}\.freeze\n/m, 'FIELDS')
  methods_src = %w[change_field show_corrections value_property apply_field apply_all render_field load_fields fill_config
                   save_config copy_settings_to_all_creatures render update_information].map do |name|
    extract.call(/^    def #{name}\b.*?^    end\n/m, name)
  end.join("\n")

  ref = Struct.new(:cid, :key, :callbacks)

  let(:calibrator_class) do
    Class.new do
      const_set(:BODY_PARTS, %w[head].freeze)
      const_set(:NativePanel, Module.new { define_singleton_method(:color) { |value| value } })
      class_eval("#{fields_src}\n#{methods_src}", path)
      attr_reader :config, :written, :refreshes

      def initialize
        @config = {}
        @fields = self.class::FIELDS.transform_values { |_label, type, default, _options| type == :text_input ? default.to_s : default }
        @revision = 0
        @written = {}
        @refreshes = 0
        @page = self
      end

      # The page: a write reaches the field on screen.
      def set(cid, property, value, refresh:) = @written[cid] = [property, value, refresh]
      def refresh = @refreshes += 1
      def update_size_feedback = nil
      def fields = self.class::FIELDS.keys

      # Another silhouette's settings, as change_family loads them.
      def open_silhouette(directory, config)
        @directory, @config, @coordinates = directory, config, config['body_parts'] || {}
        @current_family = 'default'
        load_fields(initial: false)
      end

      # What render needs besides the fields.
      def drawable(marker_size)
        @config, @main_config = { 'marker_size' => marker_size }, {}
        @coordinates, @current_part_index, @current_rank = { 'head' => [1, 2] }, 0, 1
        @size_feedback, @display_name, @choices = { content: '' }, 'default', ['default']
        self
      end

      def current_part_name = 'head'
      def preview = Struct.new(:panel_width, :config) { def render(*, **) = nil }.new(100, {})
      def get_silhouette_subfolder(_family) = 'default'
      def show_message(_text) = nil
    end
  end
  let(:calibrator) { calibrator_class.new }

  # Draws every field, as a render does.
  define_method(:draw) do
    tree = Class.new do
      define_method(:component) { |_type, key:, on:, **| ref.new(key.sub(/-\d+\z/, ''), key, on) }
      define_method(:submit) { |*| nil }
    end.new
    {}.tap { |refs| calibrator.fields.each { |field| calibrator.render_field(tree, field, refs) } }
  end

  def edit(field, value)
    draw[field].callbacks[:change].call(Struct.new(:payload).new({ value: value }))
  end

  it 'keeps every field in place after an edit' do
    before = draw.transform_values(&:key)
    edit('panel_width', '150')
    edit('status.show', true)
    edit('name_display.font_weight', 'normal')
    expect(draw.transform_values(&:key)).to eq(before)
    expect(calibrator.config).to include('panel_width' => 150)
  end

  it 'leaves an accepted value as typed and redraws once' do
    edit('panel_width', '150')
    expect(calibrator.written).to be_empty
    expect(calibrator.refreshes).to eq(1)
  end

  it 'shows the corrected value for one out of range' do
    edit('panel_width', '9999')
    expect(calibrator.written).to eq('panel_width' => [:value, '300', false])
  end

  it 'shows the marker size a new scale sets' do
    edit('scale', '2.0')
    expect(calibrator.written).to eq('marker_size' => [:value, '28', false])
  end

  it 'shows what Save corrected' do
    refs = draw
    submission = refs.to_h { |field, drawn| [drawn.cid, { 'scale' => '2.0', 'marker_size' => '21', 'panel_height' => '1' }.fetch(field, '100')] }
    calibrator.apply_all(submission, refs)
    expect(calibrator.written).to include('marker_size' => [:value, '28', false], 'panel_height' => [:value, '20', false])
    expect(calibrator.written).not_to include('panel_width')
  end

  describe 'the window' do
    # Records what render draws, running its nested blocks as Lich's builder does.
    recorder = Class.new do
      attr_reader :texts, :facilities

      def initialize = (@texts, @facilities = [], {})
      def text(content:, **) = @texts << content
      def facility(name, value) = @facilities[name] = value
      def submit(*) = nil
      def select(**) = nil # Kernel has one of its own

      def method_missing(_name, *, **, &block)
        instance_exec(&block) if block
        Struct.new(:cid).new('c')
      end

      def respond_to_missing?(*) = true
    end

    define_method(:drawn) { recorder.new.tap { |tree| calibrator.render(tree) } }

    it 'shows the marker size in use, though the rest of the line waits for a click or key' do
      calibrator.drawable(14).update_information
      expect(drawn.texts).to include('Coordinates: [1, 2] | Rank: 1 | Size: 14px')
      calibrator.config['marker_size'] = 28
      expect(drawn.texts).to include('Coordinates: [1, 2] | Rank: 1 | Size: 28px')
    end

    it 'takes S from a text field before it is typed there' do
      calibrator.drawable(14).update_information
      expect(drawn.facilities[:keymap]).to include({ code: 'KeyS', state: 0, in_text: true }, { code: 'KeyS', state: 1, in_text: true })
    end
  end

  describe 'a silhouette whose file leaves settings out' do
    let(:directory) { Dir.mktmpdir('calibrator') }
    let(:default_file) { File.join(directory, 'configs', 'default.yaml') }
    let(:wolf_file) { File.join(directory, 'configs', 'greyscale', 'test', 'wolf.yaml') }

    before do
      FileUtils.mkdir_p(File.dirname(wolf_file))
      File.write(default_file, { 'body_parts' => { 'head' => [1, 2] } }.to_yaml)
      File.write(wolf_file, { 'body_parts' => { 'head' => [3, 4] } }.to_yaml)
    end

    after { FileUtils.rm_rf(directory) }

    def load_settings(**config)
      calibrator.open_silhouette(directory, { 'name_display' => {}, 'hp_bar' => {}, 'status' => {} }.merge(config.transform_keys(&:to_s)))
    end

    it 'copies the defaults the form shows, and keeps each file\'s points' do
      load_settings
      calibrator.copy_settings_to_all_creatures
      { default_file => [1, 2], wolf_file => [3, 4] }.each do |file, head|
        expect(YAML.load_file(file)).to include(
          'name_display' => { 'show' => true, 'mode' => 'name', 'font_size' => 8, 'font_weight' => 'normal' },
          'status' => { 'show' => true, 'font_size' => 8 }, 'hp_bar' => include('show' => true, 'show_text' => true, 'width' => 120),
          'panel_width' => 100, 'body_parts' => { 'head' => head }
        )
      end
    end

    it 'copies settings turned off, and a marker size of its own' do
      load_settings(scale: 1.0, marker_size: 9, name_display: { 'show' => false, 'max_length' => 5 }, hp_bar: { 'show_text' => false })
      calibrator.copy_settings_to_all_creatures
      expect(YAML.load_file(wolf_file)).to include(
        'scale' => 1.0, 'marker_size' => 9, 'name_display' => include('show' => false, 'max_length' => 5), 'hp_bar' => include('show_text' => false)
      )
    end

    it 'saves them with S too' do
      load_settings
      calibrator.save_config
      expect(YAML.load_file(default_file)).to include('name_display' => include('show' => true), 'status' => include('show' => true))
    end
  end
end
