require 'tmpdir'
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

module ::Lich
  module Common
    module Jinx
      describe "required: Lich floor and text the window can show" do
        unless ENV['ENABLE_EXTERNAL_NETWORKING'] && !%w[false no n 0].include?(ENV['ENABLE_EXTERNAL_NETWORKING'].downcase)
          before(:all) do
            WebMock.enable!
            {
              'extras'          => 'extras.repo.elanthia.online',
              'archive'         => 'archive.lich.elanthia.online',
              'mirror'          => 'ffnglichrepoarchive.netlify.app',
              'mapdb-backup-gs' => 'elanthia-online.github.io/mapdb-backup-gs',
            }.each do |(dir, domain)|
              WebMock.stub_request(:any, %r{https://#{domain}})
                     .to_rack(Rack::Directory.new(File.join(__dir__, 'repos', dir)))
            end
          end

          after(:all) do
            WebMock.disable!
          end
        end

        before(:each) do
          $data_dir = Dir.mktmpdir("data")
          $script_dir = Dir.mktmpdir("scripts")
          $lich_dir = Dir.mktmpdir("lich")
          Setup.apply
          game_output
        end

        describe "installing a script with a floor" do
          let(:go2) { File.join($script_dir, "go2.lic") }

          # Lich's ScriptFloor (lib/common/update/script_floor.rb) answers with the floor
          # when this Lich is older than it, nil when it can run here.
          def floor_answer(floor)
            allow(::Lich::Util::Update::ScriptFloor).to receive(:unmet).and_return(floor)
          end

          before(:each) { stub_const("LICH_VERSION", "5.26.0") }

          it "refuses before writing anything, and says which Lich it needs" do
            floor_answer("5.28.0")
            expect { Service.run("script install go2") }
              .to raise_error(Jinx::LichTooOld, "go2.lic needs Lich 5.28.0 or later and this is Lich 5.26.0, so it was not installed. Update Lich, then try again.")
            expect(File.exist?(go2)).to be(false)
          end

          it "asks about the script as downloaded" do
            floor_answer(nil)
            Service.run("script install go2")
            expect(::Lich::Util::Update::ScriptFloor).to have_received(:unmet).with(a_string_including("required: Lich >= 4.6.14")).once
            expect(File.exist?(go2)).to be(true)
          end

          it "leaves the installed version alone when the update needs a newer Lich, even with --force" do
            floor_answer(nil)
            Service.run("script install go2")
            before = File.binread(go2)
            floor_answer("5.28.0")
            File.write(go2, "local change")

            expect { Service.run("script update go2 --force") }.to raise_error(Jinx::LichTooOld)
            expect(File.read(go2)).to eq("local change")
            File.binwrite(go2, before)
          end

          # Lich 5.16 to 5.22 sync jinx without reading its floor, and 0.9.x updates
          # jinx on any Lich, so 1.0.0 can run on a Lich older than ScriptFloor (5.25.1).
          it "installs unchecked, as 0.9.x did, on a Lich without ScriptFloor" do
            hide_const("Lich::Util::Update::ScriptFloor")
            Service.run("script install go2")
            expect(File.exist?(go2)).to be(true)
          end

          it "does not ask about data files" do
            floor_answer("99.0.0")
            stub_const("Spell", Class.new { def self.load; end }) # spell-list.xml reloads spells after install
            Service.run("data install spell-list.xml")
            expect(::Lich::Util::Update::ScriptFloor).not_to have_received(:unmet)
            expect(File.exist?(File.join($data_dir, "spell-list.xml"))).to be(true)
          end

          it "has auto-update say to update Lich, not to use --force" do
            floor_answer(nil)
            Service.run("script install go2")
            File.write(go2, "modified content")
            game_output
            floor_answer("5.28.0")

            AutoUpdater.update_all(force: true)
            output = game_output
            expect(output).to include("- <b>go2.lic</b>: needs Lich 5.28.0 or later - update Lich first")
            expect(output).not_to include("--force")
            expect(File.read(go2)).to eq("modified content")
          end
        end

        describe "gui text" do
          # a Latin-1 e-acute: not valid UTF-8 on its own
          let(:latin1_e) { [0xE9].pack("C") }

          before(:each) { GUI.reset_state! }

          it "shows a repo file name that is not valid UTF-8 and still installs it by its real name" do
            manifest = Repo.manifest(Repo.lookup("elanthia-online"))
            odd = manifest[:available].find { |a| a[:type] == "script" }.merge(file: "/assets/caf%E9.lic")
            GUI.instance_variable_set(:@manifests, { "elanthia-online" => manifest.merge(available: manifest[:available] + [odd]) })
            GUI.rebuild_assets

            row = GUI.instance_variable_get(:@assets)[:script].find { |r| r[:label].start_with?("caf") }
            expect(row[:label]).to eq("caf?.lic").and be_valid_encoding
            expect(row[:file].b).to eq("caf".b + latin1_e + ".lic".b)
            expect(GUI.asset_rows([row], :script).first[:cells]["name"]).to be_valid_encoding
            expect { GUI.perform(:filter, :script, "caf") }.not_to raise_error
            expect(GUI.visible_assets(:script)).to include(row)
          end

          it "shows a repo error and the status line as valid UTF-8" do
            GUI.busy("Installing caf".b + latin1_e + ".lic".b)
            expect(GUI.instance_variable_get(:@busy)).to eq("Installing caf?.lic").and be_valid_encoding

            allow(GUI).to receive(:manifest_with_retries).and_return({ available: [] })
            repo = Repo.lookup("elanthia-online")
            GUI.instance_variable_set(:@manifests, { "elanthia-online" => repo.merge(available: [], err: "bad host caf".b + latin1_e) })
            GUI.reload(fetch: false)
            status = GUI.instance_variable_get(:@repo_rows).find { |r| r[:name] == "elanthia-online" }[:status]
            expect(status).to eq("error: bad host caf?").and be_valid_encoding
          end
        end
      end
    end
  end
end
