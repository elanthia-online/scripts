# frozen_string_literal: true

require 'rspec'
require 'digest'
require 'fileutils'
require 'json'
require 'tmpdir'
require 'net/http'
require 'time'
require 'uri'

# repository.lic v3: the module only, with Lich's globals stubbed and the
# registry, data manifest and mapdb release served from fixtures.
module RepositorySpecSupport
  MODULE_BODY = File.read(File.expand_path('../../scripts/repository.lic', __dir__))[/^module EORepository\n.*?^end\n/m] or
    raise 'EORepository not found'

  # Settings in Lich is a per-script hash that also answers #save. Like Lich's,
  # it stores a copy of what is assigned, so `Settings[k] ||= {}` returns a
  # hash it doesn't hold; reads return what it holds, which writes go through.
  class FakeSettings < Hash
    def []=(key, value)
      super(key, Marshal.load(Marshal.dump(value)))
    end

    def save = nil
  end
end

RSpec.describe 'repository.lic' do
  let(:root) { Dir.mktmpdir }
  let(:game) { 'GSIV' }
  let(:character) { 'Alice' }
  let(:settings) { RepositorySpecSupport::FakeSettings.new }
  let(:said) { [] }
  let(:downloads) { [] }
  let(:files) { {} } # url => bytes served
  let(:json) { {} }  # url => parsed JSON served
  let(:map_list) { [] }
  let(:latest_location) { 'https://github.com/elanthia-online/mapdb/releases/tag/v1.1.0' }

  def mod = Object.const_get(:EORepository)

  def entry(name, source:, body:, game: 'gs', trust: nil, last_commit: 1_790_000_000, **extra)
    url = "https://raw.githubusercontent.com/elanthia-online/#{source}/abc/#{name}.lic"
    files[url] = body
    { 'name' => name, 'source' => source, 'trust' => trust || (source == 'community' ? 'community' : 'curated'),
      'game' => game, 'path' => "#{name}.lic", 'url' => url, 'sha256' => Digest::SHA256.hexdigest(body),
      'size' => body.bytesize, 'last_commit' => last_commit, 'tags' => ['utility'] }.merge(extra.transform_keys(&:to_s))
  end

  def serve_index(*entries)
    json['https://script-registry.elanthia.online/index.json'] = { 'scripts' => entries }
  end

  def script_path(name) = File.join(root, 'scripts', name)
  def data_path(name) = File.join(root, 'data', name)

  def run(*args)
    parser = mod::CommandParser.new(args)
    mod::CommandExecutor.new(parser).execute
  end

  before do
    %w[scripts data temp maps].each { |d| FileUtils.mkdir_p(File.join(root, d)) }
    stub_const('SCRIPT_DIR', File.join(root, 'scripts'))
    stub_const('DATA_DIR', File.join(root, 'data'))
    stub_const('TEMP_DIR', File.join(root, 'temp'))
    stub_const('MAP_DIR', File.join(root, 'maps'))
    stub_const('LICH_VERSION', '5.20.0')
    stub_const('Settings', settings)
    stub_const('XMLData', Class.new { def self.game = nil; def self.name = nil })
    allow(XMLData).to receive(:game) { game }
    allow(XMLData).to receive(:name) { character }
    stub_const('UserVars', Class.new { def self.tracked_scripts = nil })
    stub_const('Map', Class.new)
    allow(Map).to receive(:reload)
    allow(Map).to receive(:list) { map_list }
    stub_const('Spell', Class.new { def self.load = nil })
    allow(Spell).to receive(:load)
    stub_const('GameObj', Class.new { def self.load_data = nil })
    allow(GameObj).to receive(:load_data)
    $clean_lich_char = ';'
    # Shaped like lich-5's lib/update.rb, which repository.lic reads
    stub_const('Lich::Util::Update::SCRIPT_REPOS', {
      'dr-scripts' => { tracking_mode: :all, game_filter: /^DR/, subdirs: {} },
      'scripts'    => { tracking_mode: :explicit, script_prefix: 'scripts', game_filter: nil, subdirs: {},
                     default_tracked: %w[alias.lic autostart.lic go2.lic jinx.lic log.lic map.lic repository.lic vars.lic version.lic] },
      'gs-scripts' => { tracking_mode: :explicit, script_prefix: 'scripts', game_filter: /^GS/, default_tracked: %w[ewaggle.lic],
                        subdirs: { 'data' => { pattern: %r{^scripts/(gameobj-data|effect-list)\.xml$} } } }
    })

    hide_const('EORepository') if Object.const_defined?(:EORepository)
    Object.class_eval(RepositorySpecSupport::MODULE_BODY, 'repository.lic', 1)
    mod.instance_variable_set(:@version, '3.00')
    allow(mod::Out).to receive(:echo) { |m| said << m.to_s }
    allow(mod::Out).to receive(:respond) { |m| said << m.to_s }
    allow_any_instance_of(mod::CommandExecutor).to receive(:sleep)
    allow(mod::Http).to receive(:get_json) { |url| json.fetch(url) { raise mod::Error, "#{url}: HTTP 404" } }
    allow(mod::Http).to receive(:get) { |url| files.fetch(url) }
    allow(mod::Http).to receive(:location) { latest_location }
    allow(mod::Http).to receive(:download) do |url, path|
      downloads << url
      raise mod::Error, "#{url}: HTTP 404" unless files.key?(url)

      File.binwrite(path, files[url])
      path
    end
    mod::SettingsManager.initialize_settings
  end

  after do
    FileUtils.remove_entry(root)
    Object.send(:remove_const, :EORepository) if Object.const_defined?(:EORepository)
  end

  it 'loads twice without redefinition warnings' do
    expect { Object.class_eval(RepositorySpecSupport::MODULE_BODY, 'repository.lic', 1) }.not_to output(/already initialized/).to_stderr
  end

  describe 'list' do
    it 'lists this game and any-game scripts, without the old ratings and downloads columns' do
      serve_index(entry('bigshot', source: 'scripts', body: 'a'), entry('go2', source: 'scripts', body: 'b', game: 'any'),
                  entry('combat-trainer', source: 'dr-scripts', body: 'c', game: 'dr', last_commit: nil))
      run('list')
      table = said.join
      expect(table).to include('bigshot.lic', 'go2.lic', 'source')
      expect(table).not_to include('combat-trainer', 'DLs', 'rating')
    end

    it 'shows no date, not 1970, for a script without a commit time' do
      serve_index(entry('combat-trainer', source: 'dr-scripts', body: 'c', game: 'dr', last_commit: nil))
      run('list', '--game=dr')
      expect(said.join).to include('combat-trainer.lic')
      expect(said.join).not_to include('1970')
    end
  end

  describe 'download' do
    it 'installs a community script after checking its sha256, and records it' do
      serve_index(entry('foo', source: 'community', body: "echo 'hi'\n"))
      run('download', 'foo')
      expect(File.read(script_path('foo.lic'))).to eq("echo 'hi'\n")
      expect(settings['installed']['foo.lic']).to include('source' => 'community', 'sha256' => Digest::SHA256.hexdigest("echo 'hi'\n"))
    end

    it 'refuses a file whose bytes do not match the registry' do
      e = entry('foo', source: 'community', body: 'good')
      files[e['url']] = 'tampered'
      serve_index(e)
      run('download', 'foo')
      expect(File.exist?(script_path('foo.lic'))).to be(false)
      expect(said.join).to include('does not match')
    end

    it 'prefers a curated script over a community one of the same name' do
      serve_index(entry('alchemy', source: 'community', body: 'community'), entry('alchemy', source: 'scripts', body: 'curated'))
      run('download', 'alchemy')
      expect(File.read(script_path('alchemy.lic'))).to eq('curated')
    end

    it 'takes SOURCE:NAME to pick the other one' do
      serve_index(entry('alchemy', source: 'community', body: 'community'), entry('alchemy', source: 'scripts', body: 'curated'))
      run('download', 'community:alchemy')
      expect(File.read(script_path('alchemy.lic'))).to eq('community')
    end

    context 'on DragonRealms' do
      let(:game) { 'DR' }

      it 'leaves dr-scripts to Lich' do
        serve_index(entry('combat-trainer', source: 'dr-scripts', body: 'c', game: 'dr'))
        run('download', 'combat-trainer')
        expect(downloads).to be_empty
        expect(said.join).to include('lich5-update')
      end
    end

    it 'still downloads a core script on request, saying Lich keeps it current' do
      serve_index(entry('go2', source: 'scripts', body: 'go', game: 'any'))
      run('download', 'go2')
      expect(File.read(script_path('go2.lic'))).to eq('go')
      expect(said.join).to include('Lich keeps go2.lic up to date')
    end

    it 'serves the data file Lich itself asks for: download effect-list.xml --game=gs' do
      xml = '<effects/>'
      json['https://extras.repo.elanthia.online/manifest.json'] =
        { 'available' => [{ 'file' => '/assets/effect-list.xml', 'type' => 'data', 'md5' => Digest::SHA1.base64digest(xml) }] }
      files['https://extras.repo.elanthia.online/assets/effect-list.xml'] = xml
      run('download', 'effect-list.xml', '--game=gs')
      expect(File.read(data_path('effect-list.xml'))).to eq(xml)
      expect(Spell).to have_received(:load)
    end

    it 'says --version is no longer available' do
      serve_index(entry('foo', source: 'community', body: 'x'))
      run('download', 'foo', '--version=1.0')
      expect(downloads).to be_empty
      expect(said.join).to include('--version is not available')
    end
  end

  describe 'download-updates' do
    before { settings['updatable'][:mapdb].clear }

    def updatable(*names)
      settings['updatable'][:scripts] = names.map { |n| { filename: n, game: 'gs', author: 'x' } }
    end

    it 'updates a script repository installed and nobody edited' do
      File.write(script_path('foo.lic'), 'v1')
      settings['installed'] = { 'foo.lic' => { 'sha256' => Digest::SHA256.hexdigest('v1') } }
      serve_index(entry('foo', source: 'community', body: 'v2'))
      updatable('foo.lic')
      run('download-updates')
      expect(File.read(script_path('foo.lic'))).to eq('v2')
    end

    it 'keeps a script the player edited, and says so only once' do
      File.write(script_path('foo.lic'), 'mine')
      settings['installed'] = { 'foo.lic' => { 'sha256' => Digest::SHA256.hexdigest('v1') } }
      serve_index(entry('foo', source: 'community', body: 'v2'))
      updatable('foo.lic')
      run('download-updates')
      run('download-updates')
      expect(File.read(script_path('foo.lic'))).to eq('mine')
      expect(said.grep(/changes of yours/).length).to eq(1)
    end

    it '--force replaces an edited script' do
      File.write(script_path('foo.lic'), 'mine')
      settings['installed'] = { 'foo.lic' => { 'sha256' => Digest::SHA256.hexdigest('v1') } }
      serve_index(entry('foo', source: 'community', body: 'v2'))
      updatable('foo.lic')
      run('download-updates', '--force')
      expect(File.read(script_path('foo.lic'))).to eq('v2')
    end

    it 'uses the file time for scripts installed before 3.00' do
      File.write(script_path('old.lic'), 'v1')
      File.utime(Time.at(1_700_000_000), Time.at(1_700_000_000), script_path('old.lic'))
      File.write(script_path('new.lic'), 'v1')
      serve_index(entry('old', source: 'community', body: 'v2', last_commit: 1_790_000_000),
                  entry('new', source: 'community', body: 'v2', last_commit: 1_600_000_000))
      updatable('old.lic', 'new.lic')
      run('download-updates')
      expect(File.read(script_path('old.lic'))).to eq('v2')
      expect(File.read(script_path('new.lic'))).to eq('v1')
    end

    it 'leaves the scripts Lich keeps current alone' do
      serve_index(entry('go2', source: 'scripts', body: 'go', game: 'any'),
                  entry('dependency', source: 'dr-scripts', body: 'd', game: 'dr'))
      json['https://extras.repo.elanthia.online/manifest.json'] = { 'available' => %w[effect-list.xml gameobj-data.xml].map do |f|
        { 'file' => "/assets/#{f}", 'type' => 'data', 'md5' => 'stale' }
      end }
      updatable('go2.lic', 'effect-list.xml', 'gameobj-data.xml', 'dependency.lic')
      run('download-updates')
      expect(downloads).to be_empty
      expect(mod::Http).not_to have_received(:get_json).with(/extras/)
      expect(said.last).to eq('scripts are up to date')
    end

    it "follows what this Lich's ;lich5-update tracks, including a player's own --track" do
      repos = { 'scripts' => { default_tracked: %w[go2.lic], script_prefix: 'scripts', subdirs: {} } }
      stub_const('Lich::Util::Update::SCRIPT_REPOS', repos)
      allow(UserVars).to receive(:tracked_scripts).and_return('scripts' => ['bigshot.lic'])
      serve_index(entry('bigshot', source: 'scripts', body: 'b'), entry('foo', source: 'community', body: 'f'))
      updatable('bigshot.lic', 'foo.lic')
      run('download-updates')
      expect(downloads).to eq([files.keys.find { |u| u.include?('foo') }])
    end

    it 'moves an existing entry to the curated script of the same name' do
      File.write(script_path('alchemy.lic'), 'old')
      File.utime(Time.at(1_700_000_000), Time.at(1_700_000_000), script_path('alchemy.lic'))
      serve_index(entry('alchemy', source: 'community', body: 'community'), entry('alchemy', source: 'scripts', body: 'curated'))
      updatable('alchemy.lic')
      run('download-updates')
      expect(File.read(script_path('alchemy.lic'))).to eq('curated')
    end
  end

  describe 'info' do
    it "shows the registry's details and the script's header as text" do
      serve_index(entry('foo', source: 'community', body: "=begin\n  Does a thing.\n  version: 1.2.0\n=end\necho 1\n",
                         owners: ['someone'], version: '1.2.0'))
      run('info', 'foo')
      text = said.join
      expect(text).to include('foo.lic (community, community)', 'owners:      someone', 'version:     1.2.0')
      expect(text).to match(/^  Does a thing\.$/)
      expect(text).not_to include('["')
    end
  end

  describe "handing EO's scripts to ;lich5-update" do
    # ;lich5-update's tracked list is per character (UserVars), keyed here by name
    let(:tracked) { Hash.new { |h, k| h[k] = [] } }
    let(:refuse) { Hash.new { |h, k| h[k] = [] } }
    let(:asked) { [] }

    before do
      lists = tracked
      refused = refuse
      calls = asked
      who = -> { XMLData.name }
      stub_const('Lich::Util::Update::SCRIPT_REPOS',
                 'scripts' => { default_tracked: %w[go2.lic], script_prefix: 'scripts', subdirs: {} })
      stub_const('Lich::Util::Update::TrackedScripts', Class.new do
        define_method(:track_script) do |_key, name|
          calls << [who.call, name]
          lists[who.call] << name unless refused[who.call].include?(name)
        end
        define_method(:untrack_script) { |_key, name| lists[who.call].delete(name) }
      end)
      allow(UserVars).to receive(:tracked_scripts) { { 'scripts' => lists[XMLData.name] } }
      serve_index(entry('bigshot', source: 'scripts', body: 'b'), entry('eloot', source: 'scripts', body: 'e'),
                  entry('foo', source: 'community', body: 'f'))
    end

    def as(name)
      allow(XMLData).to receive(:name).and_return(name)
    end

    def entries = settings['updatable'][:scripts].map { |s| s[:filename] }

    it 'set-updatable on an EO script tracks it in Lich, and keeps the entry for other characters' do
      run('set-updatable', 'bigshot')
      expect(tracked['Alice']).to eq(['bigshot.lic'])
      expect(settings['updatable'][:scripts]).to eq([{ filename: 'bigshot.lic', game: 'gs', author: '', source: 'scripts', lich: true }])
      expect(said.join).to include('lich5-update')
    end

    it 'each character asks Lich at its own login, so a second character keeps getting updates' do
      settings['updatable'][:mapdb].clear
      settings['updatable'][:scripts] = [{ filename: 'bigshot.lic', game: 'gs', author: 'x' }]
      run('download-updates')
      as('Bob')
      run('download-updates')
      expect(tracked['Alice']).to eq(['bigshot.lic'])
      expect(tracked['Bob']).to eq(['bigshot.lic'])
      expect(entries).to eq(['bigshot.lic'])
    end

    it 'a refusal on one character does not stop another, and repository updates the refused one' do
      refuse['Alice'] << 'eloot.lic'
      settings['updatable'][:mapdb].clear
      settings['updatable'][:scripts] = [{ filename: 'eloot.lic', game: 'gs', author: 'x' }]
      run('download-updates')
      run('download-updates')
      as('Bob')
      run('download-updates')
      expect(asked).to eq([%w[Alice eloot.lic], %w[Bob eloot.lic]])
      expect(tracked['Bob']).to eq(['eloot.lic'])
      expect(File.read(script_path('eloot.lic'))).to eq('e')
    end

    it 'unset-updatable after the hand-off finds it, untracks it here and says how on other characters' do
      run('set-updatable', 'bigshot')
      run('unset-updatable', 'bigshot')
      expect(entries).to be_empty
      expect(tracked['Alice']).to be_empty
      expect(said.join).to include('--untrack=scripts:bigshot.lic')
    end

    it 'keeps it here when Lich refuses it' do
      refuse['Alice'] << 'bigshot.lic'
      run('set-updatable', 'bigshot')
      expect(entries).to eq(['bigshot.lic'])
    end

    it 'community scripts stay with repository' do
      run('set-updatable', 'foo')
      expect(asked).to be_empty
      expect(entries).to eq(['foo.lic'])
    end

    it 'keeps an edited EO script with repository instead of letting Lich overwrite it' do
      File.write(script_path('bigshot.lic'), 'my edits')
      settings['installed'] = { 'bigshot.lic' => { 'sha256' => Digest::SHA256.hexdigest('old') } }
      settings['updatable'][:mapdb].clear
      settings['updatable'][:scripts] = [{ filename: 'bigshot.lic', game: 'gs', author: 'x' }]
      run('download-updates')
      run('download-updates')
      expect(asked).to be_empty
      expect(File.read(script_path('bigshot.lic'))).to eq('my edits')
      expect(entries).to eq(['bigshot.lic'])
      expect(said.grep(/changes of yours, so repository keeps/).length).to eq(1)
    end

    # A copy from before 3.00 has no install record: an old server copy or a
    # restored backup can't be told from an edit, so no hand-off decision is
    # made until repository installs it once
    it 'makes no hand-off decision for a differing copy repository never installed, and hands it off once it has' do
      File.write(script_path('bigshot.lic'), 'an old server copy')
      File.utime(Time.at(1_795_000_000), Time.at(1_795_000_000), script_path('bigshot.lic'))
      settings['updatable'][:mapdb].clear
      settings['updatable'][:scripts] = [{ filename: 'bigshot.lic', game: 'gs', author: 'x' }]
      run('download-updates')
      expect(asked).to be_empty
      expect(settings['updatable'][:scripts].first).not_to include(:lich_edited)
      expect(said.grep(/changes of yours, so repository keeps/)).to be_empty

      run('download', 'bigshot') # the player takes the current copy
      run('download-updates')
      expect(tracked['Alice']).to eq(['bigshot.lic'])
    end

    it 'set-updatable on an edited EO script keeps it here, and says why' do
      File.write(script_path('bigshot.lic'), 'my edits')
      File.utime(Time.at(1_795_000_000), Time.at(1_795_000_000), script_path('bigshot.lic'))
      run('set-updatable', 'bigshot')
      expect(asked).to be_empty
      expect(entries).to eq(['bigshot.lic'])
      expect(said.join).to include('changes of yours')
    end

    it 'a plain download stays with repository' do
      run('download', 'bigshot')
      expect(asked).to be_empty
      expect(File.read(script_path('bigshot.lic'))).to eq('b')
    end
  end

  describe 'the GTK Download button' do
    it 'installs scripts whose registry author is empty or has spaces' do
      serve_index(entry('foo', source: 'community', body: 'f', author: ''),
                  entry('bar', source: 'community', body: 'r', author: 'Some One (a@b.c)'))
      %w[foo.lic bar.lic].each do |file|
        # Script.start splits the string on spaces, as a typed command
        run(*mod.gui_download_args(file, 'gs', 'community').split(' '))
      end
      expect(File.read(script_path('foo.lic'))).to eq('f')
      expect(File.read(script_path('bar.lic'))).to eq('r')
    end

    it 'fetches the row that was clicked when two sources share a name' do
      serve_index(entry('alchemy', source: 'community', body: 'community'), entry('alchemy', source: 'scripts', body: 'curated'))
      run(*mod.gui_download_args('alchemy.lic', 'gs', 'community').split(' '))
      expect(File.read(script_path('alchemy.lic'))).to eq('community')
    end
  end

  describe 'set-updatable' do
    it "won't add a script Lich keeps current" do
      serve_index(entry('go2', source: 'scripts', body: 'go', game: 'any'))
      run('set-updatable', 'go2')
      expect(settings['updatable'][:scripts]).to be_empty
    end

    it 'records the source of a community script' do
      serve_index(entry('foo', source: 'community', body: 'f'))
      run('set-updatable', 'foo')
      expect(settings['updatable'][:scripts]).to eq([{ filename: 'foo.lic', game: 'gs', author: '', source: 'community' }])
    end
  end

  describe 'map database' do
    let(:published) { Time.utc(2026, 12, 18, 21, 10).to_i }
    let(:map_json) { JSON.generate([{ 'id' => 1, 'title' => ['[Town]'], 'image' => 'town.png' }]) }
    let(:asset_url) { 'https://github.com/elanthia-online/mapdb/releases/download/v1.1.0/mapdb-gs.json' }
    let(:map_dir) { File.join(root, 'data', game) }

    def serve_release(body = map_json, name: 'mapdb-gs.json', url: asset_url)
      files[url] = body
      json['https://api.github.com/repos/elanthia-online/mapdb/releases/latest'] = {
        'tag_name' => 'v1.1.0', 'published_at' => Time.at(published).utc.iso8601,
        'assets' => [{ 'name' => name, 'size' => body.bytesize, 'browser_download_url' => url,
                       'digest' => "sha256:#{Digest::SHA256.hexdigest(body)}" }]
      }
    end

    def local_map(epoch, body = '[]')
      FileUtils.mkdir_p(map_dir)
      File.join(map_dir, "map-#{epoch}.json").tap { |p| File.write(p, body) }
    end

    it 'installs the release as map-<published>.json, reloads it and fetches missing images' do
      serve_release
      files['https://raw.githubusercontent.com/elanthia-online/mapdb/v1.1.0/gs/images/town.png'] = 'PNG'
      map_list << Struct.new(:image).new('town.png') << Struct.new(:image).new('../evil.png')
      run('download-mapdb')
      expect(File.read(File.join(map_dir, "map-#{published}.json"))).to eq(map_json)
      expect(Map).to have_received(:reload)
      expect(File.read(File.join(root, 'maps', 'town.png'))).to eq('PNG')
      expect(downloads.grep(/evil/)).to be_empty
      expect(settings['mapdb'][game]).to include('tag' => 'v1.1.0', 'file' => "map-#{published}.json")
    end

    it 'makes no API call at login while the installed release is still the latest' do
      serve_release
      settings['updatable'][:mapdb][game] = true
      run('download-mapdb')
      run('download-updates')
      run('mapdb-check')
      expect(mod::Http).to have_received(:get_json).with(%r{api\.github\.com/.*releases/latest}).once
      expect(said.join).to include('up to date (v1.1.0)')
    end

    it 'asks the API again once the tag changes' do
      serve_release
      run('download-mapdb')
      allow(mod::Http).to receive(:location).and_return('https://github.com/elanthia-online/mapdb/releases/tag/v1.2.0')
      run('download-mapdb')
      expect(mod::Http).to have_received(:get_json).with(%r{api\.github\.com/.*releases/latest}).twice
    end

    it 'skips the map, and says why, when GitHub refuses the release check at login' do
      settings['updatable'][:mapdb][game] = true
      serve_index
      run('download-updates')
      expect(downloads).to be_empty
      expect(said.join).to include('map database:')
    end

    it 'download-mapdb fetches images a failed install missed, even when the map is current' do
      serve_release
      map_list << Struct.new(:image).new('town.png')
      run('download-mapdb')
      expect(said.join).to include('could not be downloaded; ;repository download-mapdb tries again')
      files['https://raw.githubusercontent.com/elanthia-online/mapdb/v1.1.0/gs/images/town.png'] = 'PNG'
      run('download-mapdb')
      expect(File.read(File.join(root, 'maps', 'town.png'))).to eq('PNG')
    end

    it 'does nothing when the newest map is the release' do
      serve_release
      local_map(published, map_json)
      run('download-mapdb')
      expect(downloads).to be_empty
      expect(said.join).to include('up to date')
    end

    it 'replaces an older map, such as one from the old server, and keeps three old ones' do
      serve_release
      (1..5).each { |i| local_map(1_700_000_000 + i) }
      run('download-mapdb')
      expect(Dir.children(map_dir).sort).to eq(["map-#{published}.json", *(3..5).map { |i| "map-#{1_700_000_000 + i}.json" }].sort)
    end

    it 'keeps a newer map the player saved at login' do
      serve_release
      local = local_map(published + 60, '[{"id":1}]')
      settings['updatable'][:mapdb][game] = true
      run('download-updates')
      expect(downloads).to be_empty
      expect(File.exist?(local)).to be(true)
      expect(said.grep(/is newer than mapdb/).length).to eq(1)
    end

    it 'says so once, with no further API call, while the kept map and the release stay the same' do
      serve_release
      local_map(published + 60, '[{"id":1}]')
      settings['updatable'][:mapdb][game] = true
      3.times { run('download-updates') }
      expect(said.grep(/is newer than mapdb/).length).to eq(1)
      expect(mod::Http).to have_received(:get_json).with(%r{api\.github\.com/.*releases/latest}).once
    end

    it 'a file error in the map step does not stop the script updates' do
      serve_release
      allow(Map).to receive(:reload).and_raise(Errno::EACCES, 'map-1.json')
      settings['updatable'][:mapdb][game] = true
      File.write(script_path('foo.lic'), 'v1')
      settings['installed'] = { 'foo.lic' => { 'sha256' => Digest::SHA256.hexdigest('v1') } }
      serve_index(entry('foo', source: 'community', body: 'v2'))
      settings['updatable'][:scripts] = [{ filename: 'foo.lic', game: 'gs', author: 'x' }]
      run('download-updates')
      expect(said.join).to include('map database: Permission denied')
      expect(File.read(script_path('foo.lic'))).to eq('v2')
    end

    it 'download-mapdb replaces it as v2 did, keeping it as .bak' do
      serve_release
      local = local_map(published + 60, '[{"id":1}]')
      run('download-mapdb')
      expect(File.exist?("#{local}.bak")).to be(true)
      expect(File.read(File.join(map_dir, "map-#{published}.json"))).to eq(map_json)
      expect(said.join).to include('.bak')
    end

    it 'refuses a download that does not match the release digest' do
      serve_release
      files[asset_url] = 'corrupted'
      run('download-mapdb')
      expect(Dir.exist?(map_dir) ? Dir.children(map_dir) : []).to be_empty
      expect(Map).not_to have_received(:reload)
    end

    context 'on a DragonRealms instance' do
      let(:game) { 'DRX' }

      it 'uses the DR asset and the DR images' do
        url = 'https://github.com/elanthia-online/mapdb/releases/download/v1.1.0/mapdb-dr.json'
        serve_release(map_json, name: 'mapdb-dr.json', url: url)
        files['https://raw.githubusercontent.com/elanthia-online/mapdb/v1.1.0/dr/images/town.png'] = 'PNG'
        map_list << Struct.new(:image).new('town.png')
        run('download-mapdb')
        expect(File.exist?(File.join(root, 'data', 'DRX', "map-#{published}.json"))).to be(true)
        expect(downloads).to include(url, 'https://raw.githubusercontent.com/elanthia-online/mapdb/v1.1.0/dr/images/town.png')
      end
    end

    it 'mapdb-check says when the map may be from the old server' do
      serve_release
      local_map(1_700_000_000)
      run('mapdb-check')
      expect(said.join).to include('v1.1.0', 'not the latest release', 'old repository server')
    end
  end

  describe 'commands that moved or went away' do
    it 'points upload at GitHub' do
      run('upload', 'foo.lic')
      expect(said.join).to include('github.com/elanthia-online/community-scripts')
    end

    it 'explains rate and checkout-mapdb' do
      run('rate', 'foo', '5')
      run('checkout-mapdb')
      expect(said.join).to include('Ratings went away', 'pull requests')
    end
  end

  it 'reports an unreachable registry as one line, not a script error' do
    run('list')
    expect(said.join).to match(/\Aerror: .*index\.json: HTTP 404\z/)
  end

  describe 'Http' do
    before { allow(mod::Http).to receive(:get).and_call_original }

    it 'refuses a non-https address' do
      expect { mod::Http.get('http://example.com/x') }.to raise_error(mod::Error, /non-https/)
    end
  end
end
