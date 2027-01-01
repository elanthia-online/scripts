# frozen_string_literal: true

require_relative '../spec_helper'

module NotifySpec
  SOURCE_PATH = find_lic_source('notify.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  PRELUDE_SRC = extract_from_source(
    SOURCE,
    /^class ::String\n.*?^class ::Hash\n.*?^end\n/m,
    label: 'core extensions',
    source_path: SOURCE_PATH
  )
  MODULE_SRC = extract_from_source(
    SOURCE,
    /^module Notify\n.*?^end\n(?=\nif Script\.current)/m,
    label: 'module Notify',
    source_path: SOURCE_PATH
  )
end

RSpec.describe 'notify.lic' do
  before(:all) do
    require 'os'
    require 'ostruct'
    require 'socket'
    require 'json'

    eval(NotifySpec::PRELUDE_SRC, TOPLEVEL_BINDING, NotifySpec::SOURCE_PATH)
    Object.send(:remove_const, :Notify) if defined?(Notify)
    eval(NotifySpec::MODULE_SRC, TOPLEVEL_BINDING, NotifySpec::SOURCE_PATH)
  end

  before(:each) do
    stub_const('Settings', {})
    allow(Settings).to receive(:save)
  end

  describe '.pango_escape' do
    it 'escapes ampersands and angle brackets for freedesktop markup daemons' do
      expect(Notify.pango_escape('A & B <3 > all')).to eq('A &amp; B &lt;3 &gt; all')
    end

    it 'handles nil safely' do
      expect(Notify.pango_escape(nil)).to eq('')
    end
  end

  describe 'Linux urgency, icon, and category mapping' do
    it 'maps danger and gm to critical urgency' do
      expect(Notify.linux_urgency('danger')).to eq('critical')
      expect(Notify.linux_urgency('gm')).to eq('critical')
    end

    it 'maps sale and announcement to low urgency and messages to normal' do
      expect(Notify.linux_urgency(:sale)).to eq('low')
      expect(Notify.linux_urgency('announcement')).to eq('low')
      expect(Notify.linux_urgency('whisper')).to eq('normal')
      expect(Notify.linux_urgency('lnet')).to eq('normal')
    end

    it 'selects contextual freedesktop icons and categories' do
      expect(Notify.linux_icon('danger')).to eq('dialog-warning')
      expect(Notify.linux_category('danger')).to eq('im.error')
      expect(Notify.linux_icon('gm')).to eq('dialog-information')
      expect(Notify.linux_category('gm')).to eq('im.received')
      expect(Notify.linux_icon('whisper')).to eq(Notify::ICON)
      expect(Notify.linux_category('whisper')).to eq('im.received')
      expect(Notify.linux_category('announcement')).to be_nil
    end
  end

  describe '.show_linux' do
    before(:each) do
      allow(Notify).to receive(:which).with(Notify::NOTIFY_SEND).and_return('/usr/bin/notify-send')
    end

    it 'passes -- option guard, Pango-escaped body, expire-time, and plays sound when unmuted' do
      allow(Notify).to receive(:muted?).and_return(false)
      allow(Notify).to receive(:play_linux_sound).with('normal').and_return(true)

      expect(Notify).to receive(:system).with(
        'notify-send',
        "--icon=#{Notify::ICON}",
        "--app-name=#{Notify::APP_NAME}",
        '--urgency=normal',
        '--category=im.received',
        '--expire-time=3000',
        '--hint=boolean:suppress-sound:true',
        '--',
        '-Title',
        '-Body &amp; &lt;tag&gt;'
      )

      Notify.show_linux('-Title', '-Body & <tag>', type: 'lnet')
    end

    it 'omits expire-time for critical notifications and uses dialog-warning sound hint on fallback' do
      allow(Notify).to receive(:muted?).and_return(false)
      allow(Notify).to receive(:play_linux_sound).with('critical').and_return(false)

      expect(Notify).to receive(:system).with(
        'notify-send',
        '--icon=dialog-warning',
        "--app-name=#{Notify::APP_NAME}",
        '--urgency=critical',
        '--category=im.error',
        '--hint=string:sound-name:dialog-warning',
        '--',
        'notify => Nodyre [danger]',
        'Nodyre has been stunned!'
      )

      Notify.show_linux('notify => Nodyre [danger]', 'Nodyre has been stunned!', type: 'danger')
    end

    it 'sends repeat danger alerts at normal urgency with expire-time when pin is false' do
      allow(Notify).to receive(:muted?).and_return(false)
      allow(Notify).to receive(:play_linux_sound).with('normal').and_return(true)

      expect(Notify).to receive(:system).with(
        'notify-send',
        '--icon=dialog-warning',
        "--app-name=#{Notify::APP_NAME}",
        '--urgency=normal',
        '--category=im.error',
        '--expire-time=3000',
        '--hint=boolean:suppress-sound:true',
        '--',
        'notify => Nodyre [danger]',
        'Nodyre has died!'
      )

      Notify.show_linux('notify => Nodyre [danger]', 'Nodyre has died!', type: 'danger', pin: false)
    end

    it 'does not write duration into a calling script Settings hash' do
      caller_settings = { mine: 1, duration: 15 }
      stub_const('Settings', caller_settings)
      stub_const('Script', double('Script', current: double('Cur', name: 'caller_script', vars: [])))

      expect(Notify.duration).to eq(3000)
      expect(caller_settings).to eq({ mine: 1, duration: 15 })
    end

    it 'suppresses sound and skips audio playback when muted' do
      allow(Notify).to receive(:muted?).and_return(true)
      expect(Notify).not_to receive(:play_linux_sound)

      expect(Notify).to receive(:system).with(
        'notify-send',
        "--icon=#{Notify::ICON}",
        "--app-name=#{Notify::APP_NAME}",
        '--urgency=normal',
        '--category=im.received',
        '--expire-time=3000',
        '--hint=boolean:suppress-sound:true',
        '--',
        'Someone => Dayzed [whisper]',
        'hello'
      )

      Notify.show_linux('Someone => Dayzed [whisper]', 'hello', type: 'whisper')
    end
  end

  describe '.fmt_message' do
    it 'parses stripped whisper, speech, GM, lnet, ESP, and announcement lines' do
      whisper = Notify.fmt_message('Dayzed', 'Nodyre whispers, "ready?"')
      expect(whisper.from).to eq('Nodyre')
      expect(whisper.type).to eq('whisper:ic')
      expect(whisper.body).to eq('ready?')

      esp = Notify.fmt_message('Dayzed', '[Focused] Nodyre thinks, "heading back"')
      expect(esp.from).to eq('Nodyre')
      expect(esp.type).to eq('esp')
      expect(esp.body).to eq('heading back')

      gm = Notify.fmt_message('Dayzed', 'SEND[Estild] Hello there')
      expect(gm.from).to eq('Estild')
      expect(gm.type).to eq('gm')
      expect(gm.body).to eq('Hello there')

      ann = Notify.fmt_message('Dayzed', '<pushStream id="announcements"/>Server reboot in 5 &amp; counting<popStream/>')
      expect(ann.from).to eq('Announcement')
      expect(ann.type).to eq('announcement')
      expect(ann.body).to eq('Server reboot in 5 & counting')
    end
  end

  describe '.should_inform_user?' do
    let(:char_mod) { double('Char', name: 'Nodyre', percent_health: 100) }
    let(:status_mod) { double('Status', stunned?: false) }
    let(:room_mod) { double('Room', current: double('CurrentRoom', id: 3365)) }

    before(:each) do
      Notify.reset_status_timers
      stub_const('Char', char_mod)
      stub_const('Status', status_mod)
      stub_const('Room', room_mod)
      allow(Notify).to receive(:dead?).and_return(false)
      allow(Notify).to receive(:percenthealth).and_return(55)
    end

    it 'reports death first' do
      allow(Notify).to receive(:dead?).and_return(true)
      expect(Notify.should_inform_user?).to eq('Nodyre has died!')
    end

    it 'reports stun outside training areas and handles nil Room.current' do
      allow(status_mod).to receive(:stunned?).and_return(true)
      allow(room_mod).to receive(:current).and_return(nil)
      expect(Notify.should_inform_user?).to eq('Nodyre has been stunned!')
    end

    it 'suppresses stun inside Dark Chamber training area' do
      allow(status_mod).to receive(:stunned?).and_return(true)
      allow(room_mod).to receive(:current).and_return(double('Room', id: 16_994))
      expect(Notify.should_inform_user?).to eq(false)
    end

    it 'reports low health below 70%' do
      allow(char_mod).to receive(:percent_health).and_return(55)
      expect(Notify.should_inform_user?).to eq("Nodyre's health is at 55%")
    end

    it 'waits STATUS_GRACE seconds before alerting on persistent disease and resets when cured' do
      t0 = Time.at(1_700_000_000)
      allow(Notify).to receive(:checkpoison).and_return(false)
      allow(Notify).to receive(:checkdisease).and_return(true)

      expect(Notify.should_inform_user?(t0)).to be(false)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE - 0.1)).to be(false)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE)).to eq('Nodyre is diseased!')

      allow(Notify).to receive(:checkdisease).and_return(false)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE + 1)).to be(false)

      allow(Notify).to receive(:checkdisease).and_return(true)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE + 2)).to be(false)
      expect(Notify.should_inform_user?(t0 + (Notify::STATUS_GRACE * 2) + 2)).to eq('Nodyre is diseased!')
    end

    it 'alerts on persistent poison and combines message when both poison and disease persist' do
      t0 = Time.at(1_700_000_000)
      allow(Notify).to receive(:checkpoison).and_return(true)
      allow(Notify).to receive(:checkdisease).and_return(false)

      expect(Notify.should_inform_user?(t0)).to be(false)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE)).to eq('Nodyre is poisoned!')

      allow(Notify).to receive(:checkdisease).and_return(true)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE + 1)).to eq('Nodyre is poisoned!')
      expect(Notify.should_inform_user?(t0 + (Notify::STATUS_GRACE * 2) + 1)).to eq('Nodyre is poisoned and diseased!')
    end

    it 'keeps tracking poison/disease elapsed time during a stun so it alerts immediately once unstunned' do
      t0 = Time.at(1_700_000_000)
      allow(Notify).to receive(:checkpoison).and_return(false)
      allow(Notify).to receive(:checkdisease).and_return(true)
      allow(status_mod).to receive(:stunned?).and_return(true)

      expect(Notify.should_inform_user?(t0)).to eq('Nodyre has been stunned!')

      allow(status_mod).to receive(:stunned?).and_return(false)
      expect(Notify.should_inform_user?(t0 + Notify::STATUS_GRACE)).to eq('Nodyre is diseased!')
    end
  end

  describe '.fork' do
    it 'pins only the first danger alert of a lasting incident and resets after recovery' do
      received = []
      stub_const('Notify::TIMEOUT', 0.1)
      allow(Notify).to receive(:should_inform_user?).and_return(
        'Nodyre has died!',
        'Nodyre has died!',
        false,
        'Nodyre has been stunned!',
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 0.9
      expect(thread).to be_alive
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ['Nodyre has died!', true],
                                                               ['Nodyre has died!', false],
                                                               ['Nodyre has been stunned!', true]
                                                             ])
    end

    it 'pins the first death alert after a prior low-health alert without re-pinning on HP drift' do
      received = []
      stub_const('Notify::TIMEOUT', 0.1)
      allow(Notify).to receive(:should_inform_user?).and_return(
        "Nodyre's health is at 55%",
        "Nodyre's health is at 40%",
        'Nodyre has died!',
        'Nodyre has died!',
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 1.0
      expect(thread).to be_alive
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ["Nodyre's health is at 55%", true],
                                                               ["Nodyre's health is at 40%", false],
                                                               ['Nodyre has died!', true],
                                                               ['Nodyre has died!', false]
                                                             ])
    end

    it 'sends the first death at once inside the cooldown and pins it again in a new incident' do
      received = []
      stub_const('Notify::TIMEOUT', 5)
      allow(Notify).to receive(:should_inform_user?).and_return(
        "Nodyre's health is at 55%", 'Nodyre has died!', 'Nodyre has died!', false,
        'Nodyre has died!', false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 1.4
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ["Nodyre's health is at 55%", true],
                                                               ['Nodyre has died!', true],
                                                               ['Nodyre has died!', true]
                                                             ])
    end

    it 'escalates and pins low health immediately after a poison alert inside cooldown' do
      received = []
      stub_const('Notify::TIMEOUT', 5)
      allow(Notify).to receive(:should_inform_user?).and_return(
        'Dayzed is poisoned!',
        "Dayzed's health is at 50%",
        "Dayzed's health is at 40%",
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 0.9
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ['Dayzed is poisoned!', true],
                                                               ["Dayzed's health is at 50%", true]
                                                             ])
    end

    it 'escalates and pins stun immediately after a disease alert inside cooldown' do
      received = []
      stub_const('Notify::TIMEOUT', 5)
      allow(Notify).to receive(:should_inform_user?).and_return(
        'Dayzed is diseased!',
        'Dayzed has been stunned!',
        'Dayzed has been stunned!',
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 0.9
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ['Dayzed is diseased!', true],
                                                               ['Dayzed has been stunned!', true]
                                                             ])
    end

    it 'still honors the cooldown for a new non-death incident after brief recovery' do
      received = []
      stub_const('Notify::TIMEOUT', 5)
      allow(Notify).to receive(:should_inform_user?).and_return(
        "Dayzed's health is at 65%",
        false,
        "Dayzed's health is at 64%",
        false,
        "Dayzed's health is at 63%",
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 1.2
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ["Dayzed's health is at 65%", true]
                                                             ])
    end

    it 'still alerts and pins low health after a cured poison alert inside cooldown' do
      received = []
      stub_const('Notify::TIMEOUT', 5)
      allow(Notify).to receive(:should_inform_user?).and_return(
        'Dayzed is poisoned!',
        false,
        "Dayzed's health is at 50%",
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 0.9
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ['Dayzed is poisoned!', true],
                                                               ["Dayzed's health is at 50%", true]
                                                             ])
    end

    it 'escalates and pins a second low-health alert while poison stays active across a cooldown' do
      received = []
      stub_const('Notify::TIMEOUT', 0.25)
      allow(Notify).to receive(:should_inform_user?).and_return(
        'Dayzed is poisoned!',
        "Dayzed's health is at 50%",
        'Dayzed is poisoned!',
        'Dayzed is poisoned!',
        "Dayzed's health is at 50%",
        false
      )
      allow(Notify).to receive(:notify) { |msg| received << msg }

      thread = Notify.fork
      sleep 1.2
      thread.kill
      thread.join(1)

      expect(received.map { |m| [m[:body], m[:pin]] }).to eq([
                                                               ['Dayzed is poisoned!', true],
                                                               ["Dayzed's health is at 50%", true],
                                                               ['Dayzed is poisoned!', false],
                                                               ["Dayzed's health is at 50%", true]
                                                             ])
    end
  end

  describe 'Sink.read disconnect handling' do
    it 'handles peer connection reset silently and only closes its own socket handle' do
      stub_const('Script', double('Script', current: double('Cur', name: 'notify', vars: [])))
      old_socket = double('OldSocket', closed?: false)
      new_socket = double('NewSocket', closed?: false)
      allow(old_socket).to receive(:gets) do
        # Simulate relink replacing @@socket before old reader exits
        Notify::Sink.class_variable_set(:@@socket, new_socket)
        raise Errno::ECONNRESET
      end
      expect(old_socket).to receive(:close)
      expect(new_socket).not_to receive(:close)
      expect(Notify::Log).not_to receive(:bold)

      Notify::Sink.class_variable_set(:@@socket, old_socket)
      Notify::Sink.class_variable_set(:@@keepalive, Time.now)
      reader = Notify::Sink.read(old_socket)
      reader.join(1)

      expect(Notify::Sink.class_variable_get(:@@socket)).to equal(new_socket)
      expect(Notify::Sink.closed?).to be(false)
    end
  end

  describe '.payload_for' do
    before(:each) do
      stripper = Module.new do
        def self.strip_xml(str)
          str.to_s.gsub(/<[^>]+>/, '')
        end
      end
      stub_const('Lich::Util::TextStripper', stripper)
    end

    it 'skips raw XML duplicates and returns plain stripped lines and announcements' do
      raw_whisper = '<preset id="whisper"><a exist="1" noun="Nodyre">Nodyre</a> whispers, "ready?"</preset>'
      plain_whisper = 'Nodyre whispers, "ready?"'
      raw_esp = '<pushStream id="thoughts"/>[Focused] Nodyre thinks, "hi &amp; <3"<popStream/>'
      plain_esp = '[Focused] Nodyre thinks, "hi & <3"'
      announcement = '<pushStream id="announcements"/>Server reboot in 5<popStream/>'
      empty_ann = '<pushStream id="announcements"/><popStream/>'

      expect(Notify.payload_for(raw_whisper)).to be_nil
      expect(Notify.payload_for(plain_whisper)).to eq(plain_whisper)
      expect(Notify.payload_for(raw_esp)).to be_nil
      expect(Notify.payload_for(plain_esp)).to eq(plain_esp)
      expect(Notify.payload_for(announcement)).to eq(announcement)
      expect(Notify.payload_for(empty_ann)).to be_nil
    end
  end

  describe 'Server#close' do
    it 'closes every connected client even as reader threads remove themselves from @clients' do
      stub_const('Script', double('Script', current: double('Cur', name: 'notify', vars: [])))
      server = Notify::Server.allocate
      bridge = TCPServer.open('127.0.0.1', 0)
      port = bridge.addr[1]
      server.instance_variable_set(:@bridge, bridge)
      server.instance_variable_set(:@clients, [])
      server.instance_variable_set(:@inbox, Queue.new)
      server.accept_clients

      peers = Array.new(4) { TCPSocket.open('127.0.0.1', port) }
      deadline = Time.now + 2
      sleep 0.02 while server.clients.size < 4 && Time.now < deadline
      expect(server.clients.size).to eq(4)

      server_conns = server.clients.dup
      server.close
      sleep 0.1

      expect(server_conns).to all(be_closed)
      peers.each { |p| p.close unless p.closed? }
    end
  end
end
