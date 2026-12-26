# frozen_string_literal: true

require 'rspec'
require 'rubygems/package'
require 'stringio'
require 'tmpdir'
require 'zlib'

RSpec.describe 'cartographer.lic' do
  before do
    @data_dir = Dir.mktmpdir
    stub_const('DATA_DIR', @data_dir)
    stub_const('XMLData', double('XMLData', game: 'GSIV'))
    source = File.read(File.expand_path('../../scripts/cartographer.lic', __dir__))
    # The class only: the Map extension and the main section need a running Lich.
    body = source[/^class CartographerManager\n.*?^end\n/m] or raise 'CartographerManager not found'
    stub_const('CartographerManager', Object.new.instance_eval("#{body}\nCartographerManager", 'cartographer.lic', 1))
    @output = []
    @manager = CartographerManager.new
    allow(@manager).to receive(:respond) { |line| @output << line }
    allow(@manager).to receive(:load_cartographer_data)
  end

  after { FileUtils.remove_entry(@data_dir) }

  def version_dir
    File.join(@data_dir, 'GSIV', '_cartographer', '1.0.0').tap { |dir| FileUtils.mkdir_p(dir) }
  end

  def archive_bytes(files)
    tar = StringIO.new(''.b)
    Gem::Package::TarWriter.new(tar) do |writer|
      files.each { |name, code| writer.add_file_simple(name, 0o644, code.bytesize) { |io| io.write(code) } }
    end
    Zlib.gzip(tar.string)
  end

  def serve_release(archive)
    assets = %w[mapdb-gs-userland.json stringprocs-gs.tar.gz].map do |name|
      { 'name' => name, 'size' => 1, 'browser_download_url' => name }
    end
    allow(@manager).to receive(:fetch_json).and_return('tag_name' => 'v1.0.0', 'assets' => assets)
    allow(@manager).to receive(:validate_mapdb).and_return(true)
    allow(@manager).to receive(:download_file) do |url, path|
      File.binwrite(path, url.end_with?('.gz') ? archive : '[]')
      true
    end
  end

  it 'reads the StringProc archive in binary mode, so Windows gets all of it' do
    modes = []
    allow_any_instance_of(Gem::Package).to receive(:extract_tar_gz) { |_package, io, _dir| modes << io.binmode? }
    path = File.join(version_dir, 'stringprocs.tar.gz')
    File.binwrite(path, 'x')
    @manager.send(:extract_stringprocs, path, version_dir)
    expect(modes).to eq([true])
  end

  it 'downloads a version again when its archive was never unpacked' do
    File.write(File.join(version_dir, 'mapdb.json'), '[]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')
    serve_release(archive_bytes('stringprocs/wayto/room-1-to-2.rb' => 'move "go gate"'))

    @manager.run(['cartographer'])

    expect(File.read(File.join(version_dir, 'stringprocs/wayto/room-1-to-2.rb'))).to eq('move "go gate"')
    expect(File.exist?(File.join(version_dir, 'stringprocs.tar.gz'))).to be(false)
    expect(@manager).to have_received(:load_cartographer_data).once
  end

  it 'loads a complete version without downloading it again' do
    File.write(File.join(version_dir, 'mapdb.json'), '[]')
    serve_release('')

    @manager.run(['cartographer'])

    expect(@manager).not_to have_received(:download_file)
    expect(@manager).to have_received(:load_cartographer_data).once
    expect(@output.grep(/incomplete/)).to be_empty
  end

  it 'keeps an incomplete version when its repair cannot download the map' do
    File.write(File.join(version_dir, 'mapdb.json'), '[1]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')
    serve_release('')
    allow(@manager).to receive(:download_file).and_return(false)

    @manager.run(['cartographer'])

    expect(File.read(File.join(version_dir, 'mapdb.json'))).to eq('[1]')
    expect(File.exist?(File.join(version_dir, 'mapdb.tmp'))).to be(false)
    @manager.run(['cartographer --load 1.0.0', '--load', '1.0.0'])
    expect(@output).to include(a_string_matching(/1\.0\.0 is incomplete/))
    expect(@manager).to have_received(:load_cartographer_data).once
  end

  it 'keeps an incomplete version when the downloaded map fails validation' do
    File.write(File.join(version_dir, 'mapdb.json'), '[1]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')
    serve_release('')
    allow(@manager).to receive(:validate_mapdb).and_return(false)

    @manager.run(['cartographer'])

    expect(File.read(File.join(version_dir, 'mapdb.json'))).to eq('[1]')
    expect(File.exist?(File.join(version_dir, 'mapdb.tmp'))).to be(false)
  end

  it 'leaves a version incomplete when its StringProc download fails after deleting the archive' do
    File.write(File.join(version_dir, 'mapdb.json'), '[1]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')
    serve_release('')
    # As download_file does when the host it was redirected to cannot be reached.
    allow(@manager).to receive(:download_file) do |url, path|
      if url.end_with?('.gz')
        FileUtils.rm_f(path)
        false
      else
        File.binwrite(path, '[]')
        true
      end
    end

    @manager.run(['cartographer'])

    expect(@manager.send(:downloaded?, '1.0.0')).to be(false)
    serve_release(archive_bytes('stringprocs/wayto/room-1-to-2.rb' => 'move "go gate"'))
    @manager.run(['cartographer'])
    expect(File.read(File.join(version_dir, 'stringprocs/wayto/room-1-to-2.rb'))).to eq('move "go gate"')
    expect(@manager.send(:downloaded?, '1.0.0')).to be(true)
  end

  it 'marks a first download incomplete when its StringProc download fails after deleting the archive' do
    serve_release('')
    allow(@manager).to receive(:download_file) do |url, path|
      if url.end_with?('.gz')
        FileUtils.rm_f(path)
        false
      else
        File.binwrite(path, '[]')
        true
      end
    end

    @manager.run(['cartographer'])

    expect(File.exist?(File.join(version_dir, 'mapdb.json'))).to be(true)
    expect(@manager.send(:downloaded?, '1.0.0')).to be(false)
  end

  it 'leaves no directory behind when a first download fails' do
    serve_release('')
    allow(@manager).to receive(:download_file).and_return(false)

    @manager.run(['cartographer'])

    expect(Dir.exist?(File.join(@data_dir, 'GSIV', '_cartographer', '1.0.0'))).to be(false)
  end

  it 'loads an incomplete version with a warning when --version cannot reach GitHub' do
    File.write(File.join(version_dir, 'mapdb.json'), '[1]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')
    allow(@manager).to receive(:fetch_json).and_return(nil)

    @manager.run(['cartographer --version 1.0.0', '--version', '1.0.0'])

    expect(@output).to include(a_string_matching(/1\.0\.0 is incomplete/))
    expect(@manager).to have_received(:load_cartographer_data).once
  end

  it 'marks an incomplete version in --list' do
    File.write(File.join(version_dir, 'mapdb.json'), '[1]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')

    @manager.run(['cartographer --list', '--list'])

    expect(@output).to include(a_string_matching(/1\.0\.0 .*\(incomplete\)/))
  end

  it 'warns when --load picks an incomplete version' do
    File.write(File.join(version_dir, 'mapdb.json'), '[]')
    File.write(File.join(version_dir, 'stringprocs.tar.gz'), 'left by a failed run')

    @manager.run(['cartographer --load 1.0.0', '--load', '1.0.0'])

    expect(@output).to include(a_string_matching(/1\.0\.0 is incomplete/))
    expect(@manager).to have_received(:load_cartographer_data).once
  end
end
