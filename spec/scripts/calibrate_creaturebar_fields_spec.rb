# frozen_string_literal: true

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
  methods_src = %w[change_field show_corrections value_property apply_field apply_all render_field].map do |name|
    extract.call(/^    def #{name}\b.*?^    end\n/m, name)
  end.join("\n")

  ref = Struct.new(:cid, :key, :callbacks)

  let(:calibrator_class) do
    Class.new do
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
end
