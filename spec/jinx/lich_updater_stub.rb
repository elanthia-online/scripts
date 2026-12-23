# Lich 5.28.0+ loads its updater (lib/update.rb) at boot, and jinx's installer asks its
# ScriptFloor whether a downloaded script's required: Lich floor is met. The jinx specs
# run jinx without Lich, so this stands in for it in each jinx example: no floor is
# unmet unless a spec says so (lich_floor_spec.rb).
#
# It is a stub_const, not a module defined here, because jinx.lic starts its CLI when
# it is loaded with Lich::Util defined, and every jinx spec file loads jinx.lic.
RSpec.configure do |config|
  config.before(:each, file_path: %r{/spec/jinx/}) do
    floor = Module.new
    floor.define_singleton_method(:unmet) { |_content| nil }
    stub_const("Lich::Util::Update::ScriptFloor", floor)
  end
end
