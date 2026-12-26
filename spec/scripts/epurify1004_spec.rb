# frozen_string_literal: true

# Spec for epurify1004.lic's Parse module: the Purification Song, loresing,
# jar and put replies it acts on (gswiki Purification Song (1004), Loresinging,
# egemhoarder.lic jar replies, and lines from game logs), the stop rules for
# the safe and bold settings, and the command options.

require_relative '../spec_helper'

module Epurify1004Spec
  SOURCE_PATH = find_lic_source('epurify1004.lic', from: __dir__)
  SOURCE = File.read(SOURCE_PATH).gsub("\r\n", "\n")
  PARSE_SRC = extract_from_source(SOURCE, /^  module Parse\n.*?\n  end\n(?=\n  # ---- messages)/m,
                                  label: 'module Parse', source_path: SOURCE_PATH)

  module Harness; end
  Harness.module_eval(PARSE_SRC, SOURCE_PATH)
  Parse = Harness::Parse
end

RSpec.describe 'epurify1004.lic Parse' do
  parse = Epurify1004Spec::Parse
  verse = 'You weave another verse into your harmony, directing the sound of your voice at a blue sapphire.'
  better = 'In response to your voice, the gem glows luminously, its crystalline structure reforming as the gem becomes more perfect.'
  sing = ->(*lines) { parse.sing_result([verse, *lines, 'Sing Roundtime 3 Seconds.']) }

  describe '.sing_result' do
    it 'reads the gswiki progress lines' do
      expect(sing.call(better)).to eq(:better)
      expect(sing.call('As you focus your voice on the gem, the gem hums in response to the resonance of your voice, appearing smoother and more pure in color.')).to eq(:smoother)
      expect(sing.call('As you focus your voice on the gem, the crystalline structure of the gem improves somewhat.')).to eq(:somewhat)
      expect(sing.call('As you focus your voice on the gem, you hear it crack loudly and strain under the force of the song.')).to eq(:crack)
      expect(sing.call('As you focus your voice on the gem, you notice that the resonance of your voice is severely affecting the crystalline structure of the gem.')).to eq(:severe)
    end

    it 'reads an orb after a progress line, and the two finished lines' do
      orb = 'As the song continues, the gem begins to twist and turn as the very essence flows into it filling the imperfections.'
      expect(sing.call(better, orb)).to eq(:orb)
      expect(parse.improved?([better, orb], :orb)).to be true
      expect(parse.improved?([orb], :orb)).to be false
      expect(parse.improved?([], :already_orb)).to be false
      expect(sing.call('As the gem resonates in response to your voice, you sense that it cannot be purified any further.')).to eq(:already_orb)
      expect(sing.call('As the gem vibrates slightly in your hand, you sense that it cannot be purified any further.')).to eq(:at_max)
    end

    it 'captures both song openings and nothing else that starts with "You sing"' do
      melody = 'You sing a melody, directing the sound of your voice at a chunk of turbid aortic amber.'
      expect(verse).to match(parse::SING_START)
      expect(melody).to match(parse::SING_START)
      expect('You sing in Guildspeak:').not_to match(parse::SING_START)
      expect('You sing a melody.').not_to match(parse::SING_START)
      resonance = 'As the gem resonates in response to your voice, you sense that it cannot be purified any further.'
      expect(parse.sing_result([melody, resonance, 'Sing Roundtime 3 Seconds.'])).to eq(:already_orb)
    end

    it 'puts a shatter ahead of everything else' do
      expect(parse.sing_result(['Your focused voice causes the petrified maoral to shatter into thousands of fragments!',
                                '... 45 points of damage!', 'Impact removes the right hand in a spray of red mist!'])).to eq(:shattered)
    end

    it 'reads the other replies' do
      expect(parse.sing_result(['What were you referring to?'])).to eq(:no_gem)
      expect(parse.sing_result(['Your armor prevents the song from working correctly.'])).to eq(:hindered)
      expect(parse.sing_result(['...wait 2 seconds.'])).to eq(:wait)
      expect(sing.call('Something new happens.')).to eq(:unknown)
      expect(parse.sing_result(nil)).to eq(:no_reply)
    end

    it "ignores other people's crack and shatter lines" do
      expect(sing.call("Major bones in the triton radical's right arm crack loudly!")).to eq(:unknown)
      expect(sing.call('When the final word falls from his lips, the rings abruptly shatter into shimmering shards of mana.')).to eq(:unknown)
    end
  end

  describe '.next_step' do
    it 'stops the safe setting at "improves somewhat" or the second "smoother"' do
      expect(parse.next_step(:better, 0, 'safe')).to eq(:sing)
      expect(parse.next_step(:smoother, 1, 'safe')).to eq(:sing)
      expect(parse.next_step(:smoother, 2, 'safe')).to eq(:stop)
      expect(parse.next_step(:somewhat, 0, 'safe')).to eq(:stop)
      expect(parse.next_step(:crack, 0, 'safe')).to eq(:stop)
    end

    it 'stops the bold setting at "crack loudly", and both at "severely affecting" or an orb' do
      expect(parse.next_step(:smoother, 5, 'bold')).to eq(:sing)
      expect(parse.next_step(:somewhat, 0, 'bold')).to eq(:sing)
      expect(parse.next_step(:crack, 0, 'bold')).to eq(:stop)
      expect(parse.next_step(:severe, 0, 'bold')).to eq(:stop)
      expect(parse.next_step(:orb, 0, 'bold')).to eq(:stop)
      expect(parse.next_step(:hindered, 0, 'safe')).to eq(:again)
    end
  end

  describe '.resume_stop' do
    it 'does not sing again past a stop line an earlier run reached' do
      expect(parse.resume_stop('somewhat', 0, 'safe')).to eq(:somewhat)
      expect(parse.resume_stop('smoother', 2, 'safe')).to eq(:smoother)
      expect(parse.resume_stop('crack', 0, 'bold')).to eq(:crack)
      expect(parse.resume_stop('orb', 0, 'safe')).to eq(:orb)
      # A record from before 'last' was kept: the smoother count alone.
      expect(parse.resume_stop(nil, 2, 'safe')).to eq(:smoother)
    end

    it 'goes on where the rules allow, keyed on this run\'s risk' do
      expect(parse.resume_stop('better', 0, 'safe')).to be_nil
      expect(parse.resume_stop('smoother', 1, 'safe')).to be_nil
      expect(parse.resume_stop('smoother', 2, 'bold')).to be_nil
      expect(parse.resume_stop('somewhat', 0, 'bold')).to be_nil
      expect(parse.resume_stop('hindered', 0, 'safe')).to be_nil
      expect(parse.resume_stop('misfire', 0, 'safe')).to be_nil
    end
  end

  it 'records a state for each result' do
    expect(parse.state_for(:orb)).to eq('orb')
    expect(parse.state_for(:already_orb)).to eq('orb')
    expect(parse.state_for(:at_max)).to eq('max')
    expect(parse.state_for(:crack)).to eq('sung')
    expect(parse.state_for(:shattered)).to eq('shattered')
    expect(parse.state_for(:misfire)).to eq('no_progress')
  end

  it 'reads the loresing value' do
    lines = ['You sing in Guildspeak:', '    "Sapphire, please tell me and tell me true,', '     What might be your own value?"',
             'As you sing, you feel a faint resonating vibration from the blue sapphire in your hand, and you learn something about it...',
             "This is a small item, under a pound.  In your best estimation, it's worth about 12,500 silvers.", 'Roundtime: 7 sec.']
    expect(parse.value(lines)).to eq(12_500)
    expect(parse.value(['You learn nothing new about the sapphire.'])).to be_nil
    # Low values read differently (seen in logs).
    expect(parse.value(["This is a small item, under a pound.  It's not worth much...around 24 silvers."])).to eq(24)
  end

  it 'reads the loresing purpose of an orb (gswiki Loresinging, Purified Gems)' do
    orb = '...the glimaerstone seems to resonate with your voice, and you feel it trying to draw power from you.'
    mage = '...the emerald seems to resonate with your voice, and you feel it trying to draw power from you.'
    expect(parse.purpose(['You sing in Guildspeak:', orb, 'Roundtime: 7 sec.'])).to eq(:orb)
    expect(parse.purpose([mage, 'It pulses strongly with the rhythm of your words.'])).to eq(:mage)
    expect(parse.purpose(['Your music surrounds the emerald, but it simply resonates with what you previously learned.']))
      .to eq(:earlier_verse)
    expect(parse.purpose(['You learn nothing new about the emerald.'])).to be_nil
    expect('Your music surrounds the emerald, but it simply resonates.').to match(parse::PURPOSE_START)
    expect('As you sing, you feel a faint resonating vibration').to match(parse::PURPOSE_START)
  end

  it 'reads an appraisal (gswiki APPRAISE)' do
    expect(parse.appraisal('You estimate that the blue diamond is a very rare gemstone of fair quality and worth approximately ' \
                           '7,400 silvers. It would need to be supplied to be used in an alteration.')).to eq(7400)
    expect(parse.appraisal('As best you can tell, the clear tourmaline is a common gemstone of average quality.')).to be_nil
    expect(parse.appraisal(nil)).to be_nil
  end

  describe 'jar and put replies' do
    it 'reads shake replies and jar measurements' do
      expect(parse.shake_result('A blue sapphire falls into your left hand.')).to eq(:gem)
      expect(parse.shake_result('You shake the jar but nothing falls out.')).to eq(:empty)
      expect(parse.shake_result('You need a free hand for that.')).to eq(:hands_full)
      expect(parse.jar_measurement('Inside the round glass jar you see 6 portions of waxy grey caederine.  It is mostly empty.'))
        .to eq([6, 'waxy grey caederine'])
      expect(parse.jar_measurement('The round glass jar is empty.')).to eq([0, nil])
      expect(parse.jar_measurement('Inside the pouch you see nothing of interest.')).to be_nil
    end

    it 'classifies put replies' do
      expect(parse.put_result('You add a blue sapphire to your glass jar.')).to eq(:ok)
      expect(parse.put_result('You add a blue sapphire to the jar, filling it.')).to eq(:ok)
      expect(parse.put_result('You put a blue sapphire in your pouch.')).to eq(:ok)
      expect(parse.put_result('The jar is full.')).to eq(:full)
      expect(parse.put_result(['You study your surroundings.', 'There is no room in your pouch.'])).to eq(:full)
      expect(parse.put_result('That does not appear to be a suitable container for the blue sapphire.')).to eq(:unsuitable)
      expect(parse.put_result("You can't put that in the pouch.  It's closed!")).to eq(:closed)
      expect(parse.put_result('You carefully set the blue sapphire on the ground.')).to eq(:failed)
      expect(parse.put_result('Your sapphire crumbles into a pile of dust.')).to eq(:failed)
    end

    it 'leaves a custom stow reply for the container contents to confirm' do
      braid = 'You slowly braid the amber charm into your dusky rough leather cloak.'
      expect(braid).to match(parse::PUT_REPLY)
      expect(parse.put_result(braid)).to eq(:failed)
    end

    it 'starts the put capture on the custom container intros' do
      ['You hold the amber in your hand.', 'Spreading your wings', 'Draping the fabric', 'Heedful of your surroundings',
       'Reaching over your shoulder', 'An ethereal blue light swirls', 'As you move to put away your sapphire'].each do |line|
        expect(line).to match(parse::PUT_REPLY)
      end
    end
  end

  it 'matches jar contents to a gem by its plural' do
    expect(parse.jar_contents('a small glass jar containing blue sapphires')).to eq('blue sapphires')
    expect(parse.jar_contents('a small glass jar')).to be_nil
    expect(parse.jar_holds?('blue sapphires', 'a blue sapphire')).to be true
    expect(parse.jar_holds?('uncut rubies', 'uncut ruby')).to be true
    expect(parse.jar_holds?('pieces of dusky blue sapphire', 'piece of dusky blue sapphire')).to be true
    expect(parse.jar_holds?('blue sapphires', 'pink sapphire')).to be false
    expect(parse.jar_holds?('dark blue sapphires', 'blue sapphire')).to be false
  end

  it 'sings only the worthwhile gems by default' do
    expect(parse.worth?('a blue sapphire', 'sapphire')).to be true
    expect(parse.worth?('an uncut diamond', 'diamond')).to be true
    expect(parse.worth?('a moonglae opal', 'opal')).to be true
    expect(parse.worth?('a chunk of turbid aortic amber', 'amber')).to be true
    expect(parse.worth?('a piece of blood amber', 'amber')).to be false
    expect(parse.worth?('a white opal', 'opal')).to be false
    expect(parse.worth?('a piece of rose quartz', 'quartz')).to be false
    expect(parse.worth?('a smooth stone', 'stone')).to be false
  end

  it 'accepts the flags before or after the target' do
    expect(parse.options('green pouch all again')).to eq(['green pouch', { 'all' => true, 'again' => true }])
    expect(parse.options('all pack')).to eq(['pack', { 'all' => true }])
    expect(parse.options('ALL iron boar hide pack again')).to eq(['iron boar hide pack', { 'all' => true, 'again' => true }])
    expect(parse.options('all')).to eq(['', { 'all' => true }])
    expect(parse.options('jar Bold value')).to eq(['jar', { 'value' => true, 'bold' => true }])
    expect(parse.options('safe leather pouch')).to eq(['safe leather pouch', {}])
    expect(parse.options('')).to eq(['', {}])
  end

  it "reads a count of days for forget older and set expire" do
    expect(parse.days("90")).to eq(90)
    expect(parse.days("180 days")).to eq(180)
    expect(parse.days("1y")).to eq(365)
    expect(parse.days("year")).to eq(365)
    expect(parse.days("0")).to be_nil
    expect(parse.days("soon")).to be_nil
  end

  it 'takes an only list last, and matches names against it' do
    expect(parse.options('pack all only sapphire, uncut diamond'))
      .to eq(['pack', { 'only' => ['sapphire', 'uncut diamond'], 'all' => true }])
    expect(parse.options('only ruby')).to eq(['', { 'only' => ['ruby'] }])
    expect(parse.options('only pouch')).to eq(['', { 'only' => ['pouch'] }])
    expect(parse.wanted?('a blue sapphire', ['sapphire'])).to be true
    expect(parse.wanted?('blue sapphires', ['sapphire'])).to be true
    expect(parse.wanted?('an uncut ruby', ['sapphire', 'diamond'])).to be false
    expect(parse.wanted?('an uncut ruby', nil)).to be true
  end
end
