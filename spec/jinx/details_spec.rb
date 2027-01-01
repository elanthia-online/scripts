require 'tmpdir'
require 'socket'
require 'timeout'
require "rack"
require 'webmock'

# Mock XMLData
module XMLData
  def self.game
    "GSIV"
  end
end

load "scripts/jinx.lic"
require_relative "lich_updater_stub"

$fake_game_output = ""

def _respond(*args)
  $fake_game_output = $fake_game_output + "\n" + args.join("\n")
end

def respond(*args)
  $fake_game_output = $fake_game_output + "\n" + args.join("\n")
end

def game_output
  buffered = $fake_game_output.dup
  $fake_game_output = ""
  return buffered
end

# Notes (;jinx info and the GUI panel) plus the version/author added to list
# and search output. The "minimal" fixture repo stands in for older or
# hand-built repos whose manifests leave out the optional fields.
module ::Lich
  module Common
    module Jinx
      describe Details do
        MINIMAL_URL = "https://minimal.jinx.test" unless defined?(MINIMAL_URL)

        before(:all) do
          WebMock.enable!
          {
            'extras'  => 'extras.repo.elanthia.online',
            'mirror'  => 'ffnglichrepoarchive.netlify.app',
            'minimal' => 'minimal.jinx.test',
            'mapdb-backup-gs' => 'elanthia-online.github.io/mapdb-backup-gs',
          }.each do |(dir, domain)|
            WebMock.stub_request(:any, %r{https://#{domain}})
                   .to_rack(Rack::Directory.new(File.join(__dir__, 'repos', dir)))
          end
        end

        after(:all) do
          WebMock.disable!
        end

        before(:each) do
          $data_dir = Dir.mktmpdir("data")
          $script_dir = Dir.mktmpdir("scripts")
          $lich_dir = Dir.mktmpdir("lich")
          Setup.apply
          Service.run("repo add minimal #{MINIMAL_URL}")
          Details.clear_cache!
          WebMock::RequestRegistry.instance.reset!
          game_output
        end

        # registers a one-off stub and removes it after the block
        def with_stub(stub)
          yield
        ensure
          WebMock::StubRegistry.instance.remove_request_stub(stub)
        end

        def minimal_repo
          Repo.manifest(Repo.lookup("minimal"))
        end

        def minimal_asset(file)
          minimal_repo[:available].find { |asset| asset[:file].eql?("/assets/#{file}") }
        end

        describe "optional manifest fields" do
          it "treats missing, non-string and blank author/version/tags as absent" do
            odd = minimal_asset("odd.lic")
            expect(Details.field(odd, :author)).to be_nil
            expect(Details.field(odd, :version)).to be_nil
            expect(Details.tags(odd)).to eq([])
            expect(Details.summary(odd)).to eq([])
            expect(Details.listing(odd)).to eq("")
          end

          it "shows a script with no type, author, version, tags or header" do
            text = Details.text(minimal_repo, minimal_asset("bare.lic"))
            expect(text).to start_with("bare.lic (repo: minimal, type: script, modified:")
            expect(text).not_to include("version:")
            expect(text).not_to include("author:")
            expect(text).not_to include("tags:")
            expect(text).to end_with("\n\nno notes")
          end

          it "shows data files without notes" do
            text = Details.text(minimal_repo, minimal_asset("thing.xml"))
            expect(text).to start_with("thing.xml (repo: minimal, type: data, modified:")
            expect(text).to end_with("no notes")
          end
        end

        describe ".text" do
          it "lists version, author and tags above the header, unescaped" do
            text = Details.text(minimal_repo, minimal_asset("brackets.lic"))
            expect(text).to include("version: 2.0\nauthor: Someone (credited with a very long list of helpers)\ntags: hunting\n\n")
            expect(text).to include(";brackets head lan <ip>")
            expect(text).to include("salt & pepper")
            expect(text).not_to include("&lt;")
          end

          it "says the notes couldn't be loaded instead of showing a 404 page" do
            text = Details.text(minimal_repo, minimal_asset("missing.lic"))
            expect(text).to end_with("couldn't load the notes (404 Not Found)")
            expect(text).not_to match(/<html|<body/i)
          end

          it "turns header bytes that aren't UTF-8 into valid text" do
            text = Details.text(minimal_repo, minimal_asset("latin1.lic"))
            expect(text).to be_valid_encoding
            expect(text).to include("caf? notes\n  second line")
            expect(text).not_to include("\r")
          end
        end

        describe ".header" do
          let(:repo) { { name: :stub, url: "https://stub.jinx.test" } }
          let(:asset) { { file: "/assets/a.lic", md5: "one", header: "/headers/a.header" } }

          it "fetches each header once and serves it from the cache after that" do
            stub = WebMock.stub_request(:get, "https://stub.jinx.test/headers/a.header").to_return(body: "notes")
            with_stub(stub) do
              2.times { expect(Details.header(repo, asset)).to eq("notes") }
              expect(WebMock::RequestRegistry.instance.times_executed(stub.request_pattern)).to eq(1)
              expect(Details.ready?(repo, asset)).to be true
            end
          end

          it "fetches again when the asset's md5 changes" do
            stub = WebMock.stub_request(:get, "https://stub.jinx.test/headers/a.header").to_return(body: "notes")
            with_stub(stub) do
              Details.header(repo, asset)
              changed = asset.merge(md5: "two")
              expect(Details.ready?(repo, changed)).to be false
              Details.header(repo, changed)
              expect(WebMock::RequestRegistry.instance.times_executed(stub.request_pattern)).to eq(2)
            end
          end

          it "follows a redirect" do
            moved = WebMock.stub_request(:get, "https://stub.jinx.test/headers/a.header")
                           .to_return(status: 301, headers: { "Location" => "/moved/a.header" })
            target = WebMock.stub_request(:get, "https://stub.jinx.test/moved/a.header").to_return(body: "moved notes")
            with_stub(moved) { with_stub(target) { expect(Details.header(repo, asset)).to eq("moved notes") } }
          end

          it "gives up on a redirect loop" do
            loop_stub = WebMock.stub_request(:get, "https://stub.jinx.test/headers/a.header")
                               .to_return(status: 302, headers: { "Location" => "/headers/a.header" })
            with_stub(loop_stub) do
              expect { Details.header(repo, asset) }.to raise_error(Jinx::Error, "too many redirects")
            end
          end

          it "reports a timeout" do
            stub = WebMock.stub_request(:get, "https://stub.jinx.test/headers/a.header").to_timeout
            with_stub(stub) do
              expect { Details.header(repo, asset) }.to raise_error(Jinx::Error, "timed out")
              expect(Details.notes(repo, asset)).to eq("couldn't load the notes (timed out)")
              expect(Details.ready?(repo, asset)).to be false
            end
          end

          it "reports a repo URL that can't be parsed" do
            bad = { name: :bad, url: "https://bad host" }
            expect { Details.header(bad, asset) }.to raise_error(Jinx::Error, "bad address")
          end

          it "keeps Repo.header returning a string when the fetch fails" do
            expect(Repo.header(minimal_repo, minimal_asset("missing.lic"))).to eq("404 Not Found")
          end
        end

        describe "the header deadline" do
          let(:asset) { { file: "/assets/slow.lic", md5: "slow", header: "/headers/slow.header" } }

          before(:each) { stub_const("Lich::Common::Jinx::Details::TIMEOUT", 1.0) }

          def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

          # Serves one raw HTTP response from a real local socket, since WebMock can't
          # send slowly: the bytes before drip_from go at once, the rest one at a
          # time with byte_delay between. With no response it accepts the connection
          # and says nothing. WebMock is switched off meanwhile (its stubs stay
          # registered): its Net::HTTP patch buffers real responses.
          def with_local_server(response: nil, drip_from: 0, byte_delay: 0)
            server = TCPServer.new("127.0.0.1", 0)
            thread = Thread.new do
              client = server.accept
              client.gets("\r\n\r\n")
              if response
                client.write(response[0...drip_from])
                client.flush
                response[drip_from..].each_char { |char| client.write(char); client.flush; sleep(byte_delay) }
              else
                sleep(5)
              end
            rescue IOError, SystemCallError
              nil
            ensure
              client&.close
            end
            WebMock.disable!
            yield({ name: :local, url: "http://127.0.0.1:#{server.addr[1]}" })
          ensure
            WebMock.enable!
            thread&.kill
            server&.close
          end

          def ok_head(length) = "HTTP/1.1 200 OK\r\nContent-Length: #{length}\r\n\r\n"
          CHUNKED_HEAD = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" unless defined?(CHUNKED_HEAD)

          # Timeout.timeout turns a regression into a failure instead of a hung suite
          def expect_timed_out(repo)
            started = now
            expect { Timeout.timeout(5) { Details.header(repo, asset) } }.to raise_error(Jinx::Error, "timed out")
            expect(now - started).to be < 2.0
          end

          it "covers the whole body, so a host that trickles bytes can't hold the fetch" do
            head = ok_head(50)
            with_local_server(response: head + ("x" * 50), drip_from: head.size, byte_delay: 0.2) { |repo| expect_timed_out(repo) }
          end

          it "covers the status line and headers, which Net::HTTP reads with no hook" do
            with_local_server(response: ok_head(5) + "notes", drip_from: 0, byte_delay: 0.2) { |repo| expect_timed_out(repo) }
          end

          it "covers the size lines of a chunked body" do
            body = "0000000000000000000005\r\nnotes\r\n0\r\n\r\n"
            with_local_server(response: CHUNKED_HEAD + body, drip_from: CHUNKED_HEAD.size, byte_delay: 0.2) { |repo| expect_timed_out(repo) }
          end

          it "gives up on a host that accepts the connection and never answers" do
            with_local_server { |repo| expect_timed_out(repo) }
          end

          it "still reads a slow body that finishes before the deadline" do
            head = ok_head(10)
            with_local_server(response: head + "slow notes", drip_from: head.size, byte_delay: 0.03) do |repo|
              expect(Timeout.timeout(5) { Details.header(repo, asset) }).to eq("slow notes")
            end
          end

          it "reads a chunked body" do
            response = CHUNKED_HEAD + "5\r\nnotes\r\n0\r\n\r\n"
            with_local_server(response: response, drip_from: response.size) do |repo|
              expect(Timeout.timeout(5) { Details.header(repo, asset) }).to eq("notes")
            end
          end
        end

        describe "commands" do
          it "info escapes the notes for the game window and shows version, author and tags" do
            Service.run("info brackets --repo=minimal")
            output = game_output
            expect(output).to include("<b>brackets (repo: minimal, type: script, modified:")
            expect(output).to include("version: 2.0")
            expect(output).to include("author: Someone (credited with a very long list of helpers)")
            expect(output).to include("tags: hunting")
            expect(output).to include(";brackets head lan &lt;ip&gt;")
            expect(output).to include("salt &amp; pepper")
            expect(output).not_to include("<ip>")
          end

          it "info sends the title and notes as one block" do
            allow(Log).to receive(:mono).and_call_original
            Service.run("script info brackets --repo=minimal")
            expect(Log).to have_received(:mono).once
            expect(game_output).to include("<b>brackets (repo: minimal, modified:")
          end

          it "info says when a script has no notes or they can't be loaded" do
            Service.run("info bare --repo=minimal")
            expect(game_output).to include("no notes")
            Service.run("info missing --repo=minimal")
            expect(game_output).to include("couldn't load the notes (404 Not Found)")
          end

          it "list shows version and author, cutting long authors, and nothing for missing ones" do
            Service.run("list --repo=minimal")
            output = game_output
            brackets = output.lines.find { |line| line.include?("brackets.lic") }
            expect(brackets).to include("v2.0  by Someone (credited with a ve...")
            bare = output.lines.find { |line| line.include?("bare.lic") }
            expect(bare).not_to include(" by ")
            missing = output.lines.find { |line| line.include?("missing.lic") }
            expect(missing).to include("v0.1")
            expect(missing).not_to include(" by ")
          end

          it "search and script search show version and author" do
            Service.run("search brackets --repo=minimal")
            expect(game_output).to include("v2.0  by Someone")
            Service.run("script search brackets --repo=minimal")
            expect(game_output).to include("v2.0  by Someone")
          end

          it "keeps the old title for script info on the real fixture repos" do
            Service.run("script info noop")
            output = game_output
            expect(output).to include("noop (repo: elanthia-online, modified:")
            expect(output).to include("version: 1.0")
            expect(output).to include("author: elanthia-online")
          end
        end
      end
    end
  end
end
