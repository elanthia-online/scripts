require "yaml"
require "rexml/document"
require "fileutils"
require_relative "../util/color"

module Migration
  include REXML
  # creates a raw xml element that does not escape
  # html entities, so regexp can properly be serialized
  def self.raw_element(name, parent = nil)
    Element.new(name, parent, context = {raw: :all, attribute_quote: :quote})
  end
  ##
  ## lookup from cwd
  ##
  def self.cwd(*parts)
    File.join(Dir.pwd, *parts)
  end

  def self.log(msg, label: %i[], color: nil)
    label = [label] unless label.is_a?(Array)
    output = %{[#{label.unshift(self.name).map(&:to_s).join(".")}] >> #{msg}}
    output = Color.send(color, output) unless color.nil?
    puts output
  end

  def self.load_tables(tables)
    Hash[tables.map do |table| 
      table = Table.from_yaml(table)
      [table.name, table]
    end]
  end

  def self.load_migrations(migrations, tables)
    migrations.sort.map do |migration| 
      Migrator.new(migration, tables) 
    end
  end

  # Written at the top of gameobj-data.xml. The published copy lives in this
  # repository (scripts/gameobj-data.xml) so Lich's updater and ;jinx can
  # fetch it from GitHub (and ;repository will, once it moves there;
  # lich-5#1678); it must stay exactly what the migrations produce.
  HEADER = <<~XML.freeze
    <!--
      GENERATED FILE: do not edit by hand.

      This file is built by bin/migrate from the migrations in
      type_data/migrations/ (https://github.com/elanthia-online/scripts).
      Pull requests that edit it directly are not accepted: CI rebuilds it
      and fails if the committed copy differs.

      To change it, add a migration under type_data/migrations/, run
      bin/migrate, and commit both the migration and the regenerated
      scripts/gameobj-data.xml.

      For local overrides that should not be published, use
      data/gameobj-custom/gameobj-data.xml in your Lich folder.
    -->
  XML

  def self.to_xml(tables)
    root = raw_element(%{data})
    @tables.values.map(&:to_xml).each do |child|
      root.add_element(child)
    end
    root
  end

  def self.run(**opts)
    FileUtils.mkdir_p opts.fetch(:dist)
    @tables     = Migration.load_tables opts.fetch(:tables)
    @migrations = Migration.load_migrations(opts.fetch(:migrations), @tables)
    @migrations.each(&:build).each(&:validate).each(&:apply)
    asset = File.join(opts.fetch(:dist), "gameobj-data.xml")
    Migration.log(%{writing #{asset}}, 
      label: :write,
      color: :pink)
    File.open(asset, %{w+}) do |file|
      file.write HEADER
      file.write Migration.to_xml(@tables).to_s
    end
  end
end
