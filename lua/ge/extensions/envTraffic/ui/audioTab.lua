-- Collision sound tuning UI; sound ownership stays in audio/collisionSfx.lua.
local M={}
local im=ui_imgui
local pointers={}
local extraOpen={custom=true,springDynamic=true,heli=true,plane=true,skidSamples=true,hornSamples=true,tank=true}
local function dropdown(id,title)
  local on=extraOpen[id]
  if im.Button((on and '[-] ' or '[+] ')..title..'##custom_sfx_'..id) then
    on=not on;extraOpen[id]=on
  end
  return on
end
local function customSlider(settings,key,label,minValue,maxValue,format)
  local id='custom_'..key
  local ptr=pointers[id]
  if not ptr then ptr=im.FloatPtr(0);pointers[id]=ptr end
  ptr[0]=tonumber(settings[key]) or 0
  if im.SliderFloat(label..'##'..id,ptr,minValue,maxValue,format or '%.2f') then
    envTraffic.saCustomSfxSetSetting(key,ptr[0])
  end
end
local function customToggle(settings,key,label)
  if im.Button((settings[key] and '[X] ' or '[ ] ')..label..'##custom_'..key) then
    envTraffic.saCustomSfxSetSetting(key,not settings[key])
  end
end
local function section(title)
  im.Separator()
  im.TextUnformatted(title)
end
local function slider(settings,key,label,minValue,maxValue,format,help)
  local ptr=pointers[key]
  if not ptr then ptr=im.FloatPtr(settings[key] or 0);pointers[key]=ptr end
  ptr[0]=tonumber(settings[key]) or 0
  if im.SliderFloat(label..'##audio_'..key,ptr,minValue,maxValue,format or '%.2f') then
    envTraffic.saCollisionAudioSetSetting(key,ptr[0])
  end
  if help then im.TextWrapped(help) end
end
local function toggle(settings,key,label)
  if im.Button((settings[key] and '[X] ' or '[ ] ')..label..'##audio_'..key) then
    envTraffic.saCollisionAudioSetSetting(key,not settings[key])
  end
end
function M.render()
  local settings=envTraffic.saCollisionAudioGetSettings() or {}
  local stats=envTraffic.saCollisionSfxSnapshot() or {}
  im.TextWrapped('BeamNG file-backed OGG impacts. No knock sounds, FMOD event playback, audio-host vehicles or engine sound changes. Settings load even if this window is never opened.')
  if settings.saveError then im.TextWrapped('Audio settings save error: '..tostring(settings.saveError)) end
  im.TextUnformatted(settings.savePending and 'Settings: changes queued for disk save' or 'Settings: saved')
  section('Tank cannon and turret motors')
  if dropdown('tank','Tank fire, turret traverse and cannon elevation') then
    im.TextWrapped('Optional asset pack: tank/cannon_fire_edited.wav and tank/turret_rotate.wav. The same turret WAV is provisionally used by the separate elevation emitter until an elevation sample is supplied.')
    local audio=envTraffic.saTankAudioGetSettings() or {}
    local rows={
      {'yawGain','Turret rotation volume',0,3},
      {'yawPitch','Turret rotation pitch',.4,2},
      {'yawFadeIn','Turret rotation fade in (s)',.01,3},
      {'yawFadeOut','Turret rotation fade out (s)',.01,4},
      {'pitchGain','Cannon elevation volume',0,3},
      {'pitchPitch','Cannon elevation pitch',.4,2},
      {'pitchFadeIn','Cannon elevation fade in (s)',.01,3},
      {'pitchFadeOut','Cannon elevation fade out (s)',.01,4},
      {'fireGain','Cannon firing volume',0,3},
      {'firePitch','Cannon firing pitch',.4,2},
      {'fireDuration','Firing sample duration (s)',.2,5},
    }
    for _,entry in ipairs(rows) do
      local key,label,lo,hi=entry[1],entry[2],entry[3],entry[4]
      local id='tank_audio_'..key
      if not pointers[id] then pointers[id]=im.FloatPtr(0) end
      local ptr=pointers[id];ptr[0]=audio[key] or 0
      if im.SliderFloat(label..'##'..id,ptr,lo,hi,'%.2f') then
        envTraffic.saTankAudioSetSetting(key,ptr[0])
      end
    end
    im.TextWrapped('Motor sound follows achieved yaw/elevation speed, including the deceleration after releasing Left Ctrl.')
  end
  section('Aircraft machine guns')
  if dropdown('gun','Gunfire and projectile impacts') then
    im.TextWrapped('Optional WAVs in art/sounds/envtraffic/impactsfx/: gunfire.wav, bullet-hit_metal.wav, bullet-hit_static-objects.wav, bullet-hit_water.wav. Gunfire is emitted at each muzzle; impacts are emitted at the resolved contact point.')
    local audio=envTraffic.saGunAudioGetSettings()
    if im.Button((audio.enabled and '[X] ' or '[ ] ')..'Enable aircraft gun audio##gun_audio_enabled') then
      envTraffic.saGunAudioSetSetting('enabled',not audio.enabled)
    end
    local rows={
      {'gunfireVolume','Gunfire volume',0,3},{'gunfirePitch','Gunfire pitch',.4,2},
      {'polmavGunfirePitchMultiplier','POLMAV gunfire pitch multiplier',.4,2},
      {'metalVolume','Vehicle impact volume',0,3},{'metalPitch','Vehicle impact pitch',.4,2},
      {'staticVolume','Static impact volume (player)',0,3},{'aiStaticVolume','Static impact volume (AI controlled)',0,3},{'staticPitch','Static impact pitch',.4,2},
      {'waterVolume','Water impact volume',0,3},{'waterPitch','Water impact pitch',.4,2},
      {'referenceDistance','Full-volume distance (m)',.5,50},
      {'maximumDistance','Maximum audible distance (m)',10,500},
    }
    for _,entry in ipairs(rows) do
      local key,label,lo,hi=entry[1],entry[2],entry[3],entry[4]
      local id='gun_audio_'..key
      if not pointers[id] then pointers[id]=im.FloatPtr(0) end
      local ptr=pointers[id];ptr[0]=audio[key]
      if im.SliderFloat(label..'##'..id,ptr,lo,hi,'%.2f') then
        envTraffic.saGunAudioSetSetting(key,ptr[0])
      end
    end
  end
  section('Master and impact detection')
  toggle(settings,'enabled','Collision audio enabled')
  slider(settings,'masterGain','Master gain',0,3,'%.2f')
  slider(settings,'minImpulseNs','Minimum impulse (N*s)',8,600,'%.1f')
  slider(settings,'minClosingSpeed','Minimum closing speed (m/s)',.12,5,'%.2f')
  slider(settings,'fullImpulseNs','Impulse for full crash strength (N*s)',100,12000,'%.0f')
  slider(settings,'volumeFloor','Quiet impact level',0,1,'%.3f')
  slider(settings,'volumeCeiling','Maximum impact level',0.02,3,'%.2f')
  im.TextWrapped('A larger maximum or master value is useful for testing, but the BeamNG audio engine may limit gains above 1.0. The low end reaches near-silent impacts.')
  section('Continuous body-contact scraping')
  im.TextWrapped('Optional sound-pack WAV: art/sounds/envtraffic/impactsfx/scrape-metal.wav. Global body scraping: roofs, fuselages, skids, wings and world surfaces. Rolling tires are excluded. Positional emitters follow render presentation every frame.')
  toggle(settings,'scrapeEnabled','Continuous scrape enabled')
  toggle(settings,'scrapeMetalOnTerrain','Layer metal scrape on verified soil, sand, grass and other terrain')
  toggle(settings,'scrapeSmokeEnabled','Smoke at sustained scrape contacts')
  im.TextWrapped('Verified terrain scrapes can emit the same per-material dust/debris as sliding tires. Configure that in Traction Loss VFX. Asphalt and unverified mesh contacts retain grey scrape smoke.')
  slider(settings,'scrapeSmokeDensity','Scraping smoke density',0,2.5,'%.2f')
  slider(settings,'scrapeSmokeDistance','Scraping smoke distance (m)',10,350,'%.0f')
  slider(settings,'scrapeThresholdMps','Scrape start speed (m/s)',.1,12,'%.2f')
  slider(settings,'scrapeFullMps','Scrape full-volume speed (m/s)',2,45,'%.1f')
  slider(settings,'scrapeGain','Scrape master gain',0,3,'%.2f')
  slider(settings,'scrapeMinVolume','Scrape quiet level',0,1,'%.3f')
  slider(settings,'scrapeMaxVolume','Scrape maximum level',.02,3,'%.2f')
  slider(settings,'scrapeFadeIn','Scrape fade in (seconds)',.01,2,'%.2f')
  slider(settings,'scrapeFadeOut','Scrape fade out (seconds)',.02,3,'%.2f')
  slider(settings,'scrapePitchMin','Slow scrape pitch',.35,2,'%.2f')
  slider(settings,'scrapePitchMax','Fast scrape pitch',.35,2,'%.2f')
  slider(settings,'scrapeRefDistance','Scrape full-volume distance (m)',.5,30,'%.1f')
  slider(settings,'scrapeMaxDistance','Scrape maximum distance (m)',10,350,'%.0f')
  if im.Button('Test scrape WAV##audio_test') then envTraffic.saScrapeSfxPreview() end
  local scrape=(envTraffic.saScrapeSfxSnapshot and envTraffic.saScrapeSfxSnapshot()) or {}
  im.Text(string.format('Scrape emitters: %d/12 | active %d | started %d | observed %d | missing %d | errors %d',
    scrape.created or 0,scrape.active or 0,scrape.started or 0,scrape.observed or 0,
    scrape.missing or 0,scrape.errors or 0))
  im.Text(string.format('Body contacts %d | render position updates %d',scrape.bodyContacts or 0,scrape.renderMoves or 0))
  im.Text(string.format('Smoke contact points %d | active smoke nodes %d',scrape.smokeContacts or 0,scrape.smokeActive or 0))
  if scrape.surfaces then
    local names=require('envTraffic/physics/surfaceTypes').names
    for _,contact in ipairs(scrape.surfaces) do
      im.Text(string.format('Scrape voice %d | %s [%s] | %d contact points',
        contact.slot,names[contact.surfaceId] or 'Unknown',contact.paint or '?',contact.contacts))
    end
  end
  if scrape.lastError then im.TextWrapped('Scrape: '..tostring(scrape.lastError)) end
  section('Burning fire sound')
  im.TextWrapped('Looping positional fire audio: art/sounds/envtraffic/impactsfx/burning.wav')
  slider(settings,'burningFadeIn','Burning fade in (seconds)',0,5,'%.2f')
  slider(settings,'burningVolume','Burning volume',0,3,'%.2f')
  slider(settings,'burningFadeOut','Burning fade out (seconds)',0,8,'%.2f')
  section('Crash playback envelope')
  slider(settings,'attack','Fade in (seconds)',0,.30,'%.3f')
  slider(settings,'hold','Base full-level duration (seconds)',.01,1.2,'%.3f')
  slider(settings,'holdSeverity','Additional hold at heavy intensity (seconds)',0,1.5,'%.3f')
  slider(settings,'release','Fade out (seconds)',.01,1.8,'%.3f')
  slider(settings,'impactPitchLow','Minimum crash pitch',.35,2,'%.2f')
  slider(settings,'impactPitchHigh','Maximum crash pitch',.35,2,'%.2f')
  im.TextWrapped('Attack + hold + fade out control how long a crash is allowed to play. They can shorten a sample but cannot extend the recording beyond its natural end.')
  section('Underside impacts')
  im.TextWrapped('Physical belly/bottom-out contact uses the crash recording with its own quieter, shorter envelope. No new collision physics or wheel-landing damage.')
  slider(settings,'undersideVolumeFloor','Underside quiet level',0,1,'%.3f')
  slider(settings,'undersideVolumeCeiling','Underside maximum level',.02,3,'%.2f')
  slider(settings,'undersideAttack','Underside fade in (seconds)',0,.30,'%.3f')
  slider(settings,'undersideHold','Underside base duration (seconds)',.01,1.2,'%.3f')
  slider(settings,'undersideHoldSeverity','Underside extra heavy duration (seconds)',0,1.5,'%.3f')
  slider(settings,'undersideRelease','Underside fade out (seconds)',.01,1.8,'%.3f')
  toggle(settings,'undersideLayered','Layer underside impacts')
  section('Layered impacts')
  toggle(settings,'layered','Layer a second crash recording on stronger hits')
  slider(settings,'layerThresholdNs','Layer starts above impulse (N*s)',0,8000,'%.0f')
  slider(settings,'layerGain','Second layer volume multiplier',0,2,'%.2f')
  slider(settings,'layerPitch','Second layer pitch multiplier',.35,2,'%.2f')
  slider(settings,'layerDelay','Second layer delay (seconds)',0,.25,'%.3f')
  slider(settings,'layerHold','Second layer hold (seconds)',.01,.6,'%.3f')
  slider(settings,'layerRelease','Second layer fade out (seconds)',.01,1.5,'%.3f')
  section('Glass sound playback')
  slider(settings,'glassGain','Glass group gain',0,3,'%.2f')
  slider(settings,'glassVolumeFloor','Quiet glass level',0,1,'%.3f')
  slider(settings,'glassVolumeCeiling','Maximum glass level',.02,3,'%.2f')
  slider(settings,'glassPitchLow','Minimum glass pitch',.35,2,'%.2f')
  slider(settings,'glassPitchHigh','Maximum glass pitch',.35,2,'%.2f')
  slider(settings,'glassAttack','Glass fade in (seconds)',0,.3,'%.3f')
  slider(settings,'glassHold','Glass hold (seconds)',.01,1.2,'%.3f')
  slider(settings,'glassRelease','Glass fade out (seconds)',.01,1.8,'%.3f')
  im.TextWrapped('Glass playback and volume only. Windscreen break thresholds and visual damage are in the Damaged Parts tab.')
  section('3D sound distance')
  slider(settings,'refDistance','Crash full-volume distance (m)',.5,30,'%.1f')
  slider(settings,'maxDistance','Crash maximum distance (m)',15,350,'%.0f')
  slider(settings,'glassRefDistance','Glass full-volume distance (m)',.5,30,'%.1f')
  slider(settings,'glassMaxDistance','Glass maximum distance (m)',15,350,'%.0f')
  section('Duplicate and pileup control')
  slider(settings,'cooldown','Per-car sound cooldown (seconds)',.01,.5,'%.3f')
  slider(settings,'positionCooldown','Nearby impact cooldown (seconds)',0,.3,'%.3f')
  slider(settings,'maxEventsPerSecond','Sound voices started per second',4,100,'%.0f')
  section('Tire skidding (GELua and VLua)')
  im.TextWrapped('GELua manual tire slip is always eligible. Ambient VLua tire sounds require an active playerInteracted damage authorization window.')
  toggle(settings,'skidEnabled','Tire skid sounds enabled')
  im.TextWrapped('Enable any combination of skid causes. Uncheck all three to suppress automatic tire skid sounds.')
  toggle(settings,'skidTriggerLockup','Wheel lockup')
  toggle(settings,'skidTriggerLateral','Sideways sliding')
  toggle(settings,'skidTriggerWheelspin','Driven wheelspin')
  im.TextWrapped('The original pavement squeal is restricted to wheels with verified asphalt/concrete or unidentified support. Unpaved tires do not trigger this sample; the gravel sample remains available for manual preview.')
  slider(settings,'skidThresholdMps','Slip speed to start sound (m/s)',.2,10,'%.2f')
  slider(settings,'skidFullMps','Slip speed for maximum volume (m/s)',2,30,'%.1f')
  slider(settings,'skidGain','Skid master gain',0,3,'%.2f')
  slider(settings,'skidMinVolume','Quiet skid level',0,1,'%.3f')
  slider(settings,'skidMaxVolume','Maximum skid level',.02,3,'%.2f')
  slider(settings,'skidFadeIn','Skid fade in (seconds)',.01,1.5,'%.2f')
  slider(settings,'skidFadeOut','Skid fade out (seconds)',.02,2,'%.2f')
  slider(settings,'skidPitchMin','Skid minimum pitch',.35,2,'%.2f')
  slider(settings,'skidPitchMax','Skid maximum pitch',.35,2,'%.2f')
  slider(settings,'skidRefDistance','Skid full-volume distance (m)',.5,30,'%.1f')
  slider(settings,'skidMaxDistance','Skid maximum distance (m)',10,350,'%.0f')
  if dropdown('skidSamples','Tire squeal sample selection') then
    im.TextWrapped('Select GTA SA tire squeal samples or the native asphalt sample. Automatic squeal requires an eligible pavement wheel; gravel remains available in the test button only.')
    toggle(settings,'skidSampleNative','BeamNG asphalt (default)')
    toggle(settings,'skidSampleGta25','GTA SA tire squeal #025')
    toggle(settings,'skidSampleGta26','GTA SA tire squeal #026')
    if im.Button('Test GTA squeal #025##skid') then envTraffic.saSkidSfxPreview('gta25') end
    im.SameLine()
    if im.Button('Test GTA squeal #026##skid') then envTraffic.saSkidSfxPreview('gta26') end
  end
  if im.Button('Test asphalt skid##audio') then envTraffic.saSkidSfxPreview('asphalt') end
  im.SameLine()
  if im.Button('Test gravel skid##audio') then envTraffic.saSkidSfxPreview('gravel') end
  local skid=(envTraffic.saSkidSfxSnapshot and envTraffic.saSkidSfxSnapshot()) or {}
  im.Text(string.format('Skid emitters: %d/20 | active %d | asphalt %d | gravel %d | accepted %d',
    skid.created or 0,skid.active or 0,skid.asphalt or 0,skid.gravel or 0,skid.accepted or 0))
  im.Text(string.format('Slip reports %d | filtered %d | missing %d | errors %d',
    skid.observed or 0,skid.filtered or 0,skid.missing or 0,skid.errors or 0))
  if skid.lastError then im.TextWrapped('Last skid emitter error: '..tostring(skid.lastError)) end
  section('Terrain rolling, tire slippage and scrape audio')
  if dropdown('terrain_audio','Material-specific tire and body-contact sounds') then
    local cfg=envTraffic.saTerrainSfxGetSettings()
    im.TextWrapped('Optional GTA sound pack: terrainsfx/grassdirtdust, mud, sand. Grass, dirt and dusty dirt use the same dirt pair. Road squeal remains independent. No second terrain query or slip calculation.')
    local function check(id,key,label)
      local row=id==0 and cfg or cfg.profiles[id]
      if im.Button((row[key] and '[X] ' or '[ ] ')..label..'##terrainSfx_'..id..'_'..key) then
        envTraffic.saTerrainSfxSetSetting(id,key,not row[key])
      end
    end
    local function tweak(id,key,label,lo,hi,fmt)
      local row=id==0 and cfg or cfg.profiles[id]
      local tag='terrainSfx_'..id..'_'..key
      local ptr=pointers[tag]
      if not ptr then ptr=im.FloatPtr(0);pointers[tag]=ptr end
      ptr[0]=row[key]
      if im.SliderFloat(label..'##'..tag,ptr,lo,hi,fmt or '%.2f') then
        envTraffic.saTerrainSfxSetSetting(id,key,ptr[0])
      end
    end
    check(0,'enabled','Terrain sounds enabled')
    check(0,'rollingEnabled','Rolling layer enabled')
    check(0,'slipEnabled','Tire-slippage layer enabled')
    check(0,'scrapeEnabled','Body and landing-gear material scrape layer enabled')
    tweak(0,'masterGain','Terrain master volume',0,4)
    tweak(0,'scrapeGain','Material scrape relative volume',0,4)
    tweak(0,'referenceDistance','Terrain full-volume distance (m)',.25,100)
    tweak(0,'maxDistance','Terrain maximum distance (m)',1,1000)
    im.TextWrapped('Select a material to edit both its rolling and sliding sound independently. Sample assignment: Off, Dirt/grass/dust, Mud, Sand. Snow and ice default off, with configurable assignments.')
    local names=require('envTraffic/physics/surfaceTypes').names
    for id=1,9 do
      local row=cfg.profiles[id]
      local label=names[id]
      if dropdown('terrain_sfx_'..id,label) then
        local samples={'Off','Dirt / grass / dust','Mud','Sand'}
        if im.Button('Sample: '..samples[row.source+1]..'##tsource'..id) then
          envTraffic.saTerrainSfxSetSetting(id,'source',(row.source+1)%4)
        end
        check(id,'rollingEnabled','Rolling enabled')
        check(id,'slipEnabled','Slip / scrape enabled')
        tweak(id,'rollingGain','Rolling volume',0,4)
        tweak(id,'slipGain','Slip volume',0,4)
        tweak(id,'rollingStartMps','Rolling start (m/s)',0,70)
        tweak(id,'rollingFullMps','Rolling full volume (m/s)',.1,150)
        tweak(id,'slipStartMps','Slip start (m/s)',0,70)
        tweak(id,'slipFullMps','Slip full volume (m/s)',.1,150)
        tweak(id,'rollingPitchLow','Rolling low-speed pitch',.25,3)
        tweak(id,'rollingPitchHigh','Rolling high-speed pitch',.25,3)
        tweak(id,'slipPitchLow','Slip low-speed pitch',.25,3)
        tweak(id,'slipPitchHigh','Slip high-speed pitch',.25,3)
        tweak(id,'fadeIn','Fade in (s)',.01,5)
        tweak(id,'fadeOut','Fade out (s)',.01,5)
      end
    end
    if im.Button('Test dirt rolling##terrain') then envTraffic.saTerrainSfxPreview('rolling',1) end
    im.SameLine()
    if im.Button('Test dirt slip##terrain') then envTraffic.saTerrainSfxPreview('slip',1) end
    if im.Button('Test mud rolling##terrain') then envTraffic.saTerrainSfxPreview('rolling',2) end
    im.SameLine()
    if im.Button('Test mud slip##terrain') then envTraffic.saTerrainSfxPreview('slip',2) end
    if im.Button('Test sand rolling##terrain') then envTraffic.saTerrainSfxPreview('rolling',3) end
    im.SameLine()
    if im.Button('Test sand slip##terrain') then envTraffic.saTerrainSfxPreview('slip',3) end
    local snap=envTraffic.saTerrainSfxSnapshot()
    im.Text(string.format('Terrain voices: %d active (%d rolling, %d slip, %d scrape) | %d started | %d missing | %d errors',
      snap.active or 0,snap.rolling or 0,snap.slipping or 0,snap.scraping or 0,
      snap.started or 0,snap.missing or 0,snap.errors or 0))
    if snap.lastError then im.TextWrapped('Terrain SFX error: '..tostring(snap.lastError)) end
    if cfg.saveError then im.TextWrapped('Terrain SFX settings: '..tostring(cfg.saveError)) end
  end
  section('Optional GTA SA sound-pack SFX')
  local custom=envTraffic.saCustomSfxGetSettings and envTraffic.saCustomSfxGetSettings() or nil
  if custom and custom.saveError then im.TextWrapped('Custom SFX settings error: '..tostring(custom.saveError)) end
  if custom and dropdown('custom','Vehicle horns, door closings and suspension') then
    im.TextWrapped('Loads mapped WAV paths from vehicle.json.audioSFX; missing standalone pack files are skipped.')
    customToggle(custom,'enabled','Enable optional sound pack')
    customToggle(custom,'hornEnabled','Horns enabled')
    customToggle(custom,'trafficHornEnabled','Automatic horns for blocked traffic')
    customSlider(custom,'hornGain','Horn volume',0,3,'%.2f')
    customSlider(custom,'hornWaitSeconds','Traffic wait before honk (s)',1,30,'%.1f')
    customSlider(custom,'hornCooldownSeconds','Traffic honk cooldown (s)',2,60,'%.1f')
    customSlider(custom,'hornDurationSeconds','Default traffic honk duration (s)',0.2,8,'%.2f')
    im.TextWrapped('Sustained horns loop continuously in the sound engine. This is the duration of automatic honks unless overridden per WAV below. No Lua retrigger timing or silence detection.')
    if custom.legacyLoopPointsIgnored then im.TextWrapped('Older loop-point calibrations were not reused: they are incompatible with continuous playback. New duration settings are saved separately.') end
    if dropdown('hornSamples','Automatic honk duration (per WAV)') then
      im.TextWrapped('Each slider controls how long this horn sounds during an automatic traffic honk. Test/Stop plays the horn continuously so you can hear the native loop. There are no repeat gaps to calibrate.')
      if im.Button('Refresh horn WAV list##horn_refresh') then
        envTraffic.saCustomSfxHornFiles(true)
      end
      local paths=envTraffic.saCustomSfxHornFiles() or {}
      if #paths==0 then
        im.TextWrapped('No prepared loopable horn WAVs found in /art/sounds/envtraffic/horn_loops/. Verify that V413 was installed and Refresh.')
      end
      for i=1,math.min(#paths,256) do
        local path=paths[i]
        local label=path:match('([^/]+)%.wav$') or path
        local key='hornDuration_'..path
        local ptr=pointers[key]
        if not ptr then ptr=im.FloatPtr(0);pointers[key]=ptr end
        ptr[0]=envTraffic.saCustomSfxHornDuration(path)
        im.TextUnformatted(label)
        if im.SliderFloat('##horn_duration_'..path,ptr,.2,8,'%.3f s') then
          envTraffic.saCustomSfxSetHornDuration(path,ptr[0])
        end
        im.SameLine()
        if im.Button((envTraffic.saCustomSfxHornPreviewing(path) and 'Stop' or 'Test')..'##horn_preview_'..path) then
          envTraffic.saCustomSfxPreviewHorn(path)
        end
      end
    end
    customToggle(custom,'doorEnabled','Door-closing sounds')
    customSlider(custom,'doorGain','Door close volume',0,3,'%.2f')
    customToggle(custom,'springEnabled','Hard suspension-compression sounds')
    customSlider(custom,'springGain','Suspension spring volume',0,3,'%.2f')
    customSlider(custom,'springCompressionRate','Compression-rate threshold (1/s)',0.5,25,'%.1f')
    customSlider(custom,'springCooldown','Spring cooldown (s)',0.1,5,'%.2f')
    if dropdown('springDynamic','Suspension pitch and playback-rate modulation') then
      customToggle(custom,'springRecoveryAudio','Motion-tracked nonlooping spring sample')
      im.TextWrapped('A single nonlooping WAV plays for each compression event. Compression severity shapes pitch and playback speed, and the voice fades on rebound or when the spring stops moving. Slower playback also lowers pitch. This is not pitch-preserving time stretching; a processed WAV or a DSP effect is needed for that.')
      customSlider(custom,'springSoftPitch','Soft compression pitch',0.4,2,'%.2f')
      customSlider(custom,'springHardPitch','Hard compression pitch',0.4,2,'%.2f')
      customSlider(custom,'springFullRate','Rate for full pitch/volume (1/s)',0.5,80,'%.1f')
      customSlider(custom,'springFullTravel','Travel fraction for full pitch/volume',0.01,1,'%.3f')
      customSlider(custom,'springRecoveryFraction','Rebound fraction to finish',0.05,1,'%.2f')
      customSlider(custom,'springDurationScale','Playback length factor (via speed / pitch)',0.25,4,'%.2f')
      customSlider(custom,'springPlaybackResponse','Movement speed influence on playback',0,1,'%.2f')
      customSlider(custom,'springPlaybackSmoothing','Playback-rate smoothing (s)',0.01,1,'%.2f')
      customSlider(custom,'springMotionRate','Minimum spring motion rate (1/s)',0.01,8,'%.2f')
      customSlider(custom,'springIdleCutoff','No-motion timeout (s)',0.02,1.5,'%.2f')
      customSlider(custom,'springMinDuration','Minimum before rebound release (s)',0.02,5,'%.2f')
      customSlider(custom,'springMaxDuration','Maximum voice lifetime (s)',0.1,12,'%.2f')
      customSlider(custom,'springReleaseFade','Release fade out (s)',0.01,2,'%.2f')
      local springStats=envTraffic.saCustomSfxSnapshot()
      im.Text(string.format('Active suspension voices: %d',springStats.springVoices or 0))
    end
    customToggle(custom,'sirenEnabled','Emergency siren sound enabled')
    customSlider(custom,'sirenGain','Emergency siren volume',0,3,'%.2f')
    customSlider(custom,'referenceDistance','Custom SFX full-volume distance (m)',0.5,50,'%.1f')
    customSlider(custom,'maxDistance','Custom SFX maximum distance (m)',15,400,'%.0f')
  end
  if custom and dropdown('water','Water movement SFX') then
    im.TextWrapped('Continuous water movement sound for GELua cars, aircraft and boats. Gain follows movement and immersion; release always fades instead of cutting off at the waterline or when slowing down.')
    customToggle(custom,'waterMotionEnabled','Continuous water movement enabled')
    customSlider(custom,'waterMotionGain','Water movement volume',0,3,'%.2f')
    customSlider(custom,'waterMotionFadeOut','Water movement fade out (seconds)',0.1,4,'%.2f s')
  end
  if custom and dropdown('heli','Helicopter sound layers') then
    customToggle(custom,'heliEnabled','Helicopter sound enabled')
    customSlider(custom,'heliMainGain','Main engine volume',0,3,'%.2f')
    customSlider(custom,'heliLayerGain','Treble / secondary engine volume',0,3,'%.2f')
    customSlider(custom,'heliRearGain','Rear rotor volume',0,3,'%.2f')
    customSlider(custom,'heliExtraGain','Additional rotor / engine layer volume',0,3,'%.2f')
    customSlider(custom,'heliMinPitch','Helicopter low RPM pitch',0.4,2,'%.2f')
    customSlider(custom,'heliMaxPitch','Helicopter full RPM pitch',0.4,2,'%.2f')
  end
  if custom and dropdown('plane','Airplane sound layers') then
    im.TextWrapped('Aircraft sounds use converted audioSFX metadata and the existing positional emitters. Propeller/fan and jet mixers have independent controls.')
    customToggle(custom,'planeEnabled','Airplane sounds enabled')
    if dropdown('plane_prop','Propeller and fan sound layers') then
      im.TextWrapped('Every propeller (and the Vortex fan) keeps its own continuously playing sound loop. Airspeed sets the underlying volume; throttle adds a faded percentage boost to that same loop. These controls apply to all propeller-equipped airplanes.')
      customSlider(custom,'planePropGain','Propeller / fan base volume',0,3,'%.2f')
      customSlider(custom,'planePropSpeedFullKmh','Full speed-based volume at (km/h)',30,500,'%.0f')
      customSlider(custom,'planePropBoostPercent','Propeller throttle volume boost (%)',0,100,'%.0f%%')
      customSlider(custom,'planePropBoostFadeSeconds','Propeller throttle boost fade in/out (seconds)',0,5,'%.2f s')
      customSlider(custom,'planePropMinPitch','Propeller low-throttle pitch',0.4,2,'%.2f')
      customSlider(custom,'planePropMaxPitch','Propeller full-throttle pitch',0.4,2,'%.2f')
    end
    if dropdown('plane_jet','Jet sound layers') then
      im.TextWrapped('The sustained jet engine and overlays use smoothed throttle. The takeoff/acceleration WAV loops continuously and its volume follows speed, with a throttle boost to that same loop.')
      customSlider(custom,'planeJetMainGain','Jet cruise / sustained engine volume',0,3,'%.2f')
      customSlider(custom,'planeJetLayerGain','Jet takeoff / acceleration volume',0,3,'%.2f')
      customSlider(custom,'planeThrottleBoostPercent','Jet throttle volume boost (%)',0,100,'%.0f%%')
      customSlider(custom,'planeThrottleBoostFadeSeconds','Jet throttle fade in/out (seconds)',0,5,'%.2f s')
      customSlider(custom,'planeExhaustGain','Exhaust overlay volume',0,3,'%.2f')
      customSlider(custom,'planeRumbleGain','Rumble overlay volume',0,3,'%.2f')
      customSlider(custom,'planeWhooshGain','Small-jet whoosh overlay volume',0,3,'%.2f')
      customSlider(custom,'planeMinPitch','Jet low-throttle pitch',0.4,2,'%.2f')
      customSlider(custom,'planeMaxPitch','Jet full-throttle pitch',0.4,2,'%.2f')
    end
  end
  if custom and dropdown('wind','Vehicle wind / airflow sound') then
    im.TextWrapped('Optional file: art/sounds/envtraffic/impactsfx/wind_sound_001.wav. Each EnvTraffic vehicle owns a persistent emitter; speed controls volume and pitch, while position follows the rendered body every frame. These are class-wide settings.')
    local groups={{'Car','GELua cars'},{'Heli','Helicopters'},
      {'Plane','Airplanes'},{'Hovercraft','Hovercraft'},{'Boat','Boats'}}
    for _,group in ipairs(groups) do
      local class,title=group[1],group[2]
      if dropdown('wind_'..class,title) then
        local key='wind'..class
        customToggle(custom,key..'Enabled','Wind sound enabled')
        customSlider(custom,key..'Gain','Maximum wind volume',0,3,'%.2f')
        customSlider(custom,key..'StartKmh','Wind begins at (km/h)',0,200,'%.0f')
        customSlider(custom,key..'FullKmh','Full wind at (km/h)',1,700,'%.0f')
        customSlider(custom,key..'FadeIn','Wind fade-in duration (s)',0,8,'%.2f')
        customSlider(custom,key..'FadeOut','Wind fade-out duration (s)',0,8,'%.2f')
        customSlider(custom,key..'PitchMin','Wind initial pitch',.35,2,'%.2f')
        customSlider(custom,key..'PitchMax','Wind full-speed pitch',.35,2,'%.2f')
      end
    end
  end
  local customStats=envTraffic.saCustomSfxSnapshot and envTraffic.saCustomSfxSnapshot() or {}
  im.Text(string.format('Custom SFX: %d played | %d loops | %d missing files | %d errors',
    customStats.played or 0,customStats.activeLoops or 0,customStats.missing or 0,customStats.errors or 0))
  if customStats.lastError then im.TextWrapped('SFX error: '..tostring(customStats.lastError)) end
  if custom and im.Button('Reset custom SFX defaults') then envTraffic.saCustomSfxResetDefaults() end
  section('Playback tests')
  if im.Button('Test soft crash##audio_test') then envTraffic.saCollisionSfxPreview('soft') end
  im.SameLine()
  if im.Button('Test heavy crash##audio_test') then envTraffic.saCollisionSfxPreview('crash') end
  im.SameLine()
  if im.Button('Test underside##audio_test') then envTraffic.saCollisionSfxPreview('underside') end
  im.SameLine()
  if im.Button('Test glass##audio_test') then envTraffic.saCollisionSfxPreview('glass') end
  im.Text(string.format('Emitters: %d/22 | active %d | pending layers %d | replacements %d',
    stats.created or 0,stats.active or 0,stats.pending or 0,stats.voiceStolen or 0))
  im.Text(string.format('Body %d | underside %d | glass %d | variants %d | detachments %d | layers %d | requests %d',
    stats.crash or 0,stats.underside or 0,stats.glass or 0,stats.variant or 0,stats.detached or 0,
    stats.layers or 0,stats.requested or 0))
  im.Text(string.format('Filtered: weak %d | far %d | duplicate/limit %d | missing %d | errors %d',
    stats.below or 0,stats.far or 0,stats.debounced or 0,stats.missing or 0,stats.errors or 0))
  local delivery=envTraffic.saCollisionSoundDeliverySnapshot()
  im.Text(string.format('VLua sound packets: %d | direct physical %d | authorized %d | played %d',
    delivery.received,delivery.direct,delivery.authorized,delivery.played))
  im.Text(string.format('VLua audio rejected: unauthorized %d | stale/invalid %d | SFX filtered %d',
    delivery.blocked,delivery.invalid,delivery.filtered))
  if stats.lastError then im.TextWrapped('Last emitter error: '..tostring(stats.lastError)) end
  if im.Button('Reset audio tuning to defaults') then envTraffic.saCollisionAudioResetDefaults() end
  im.TextWrapped('Only active voices receive gain updates. Emitters are repositioned at impact, never followed continuously.')
end
function M.renderCarEngineTransition()
  local cfg=envTraffic.saCustomSfxGetSettings()
  if dropdown('carEngineTransition','GELua car engine startup / shutdown') then
    customSlider(cfg,'carStartSeconds','Engine start duration (seconds)',0,15,'%.2f')
    customSlider(cfg,'carStopRPMSeconds','Engine RPM wind-down (seconds)',0,15,'%.2f')
  end
end
function M.renderAircraftStartup(kind)
  local cfg=envTraffic.saCustomSfxGetSettings()
  local title=kind=='heli' and 'Helicopter' or kind=='plane' and 'Airplane' or kind=='boat' and 'Boat' or 'Hovercraft'
  local startup=kind..'_startup'
  local shutdown=kind..'_shutdown'
  if dropdown(startup,title..' engine startup sound') then
    im.TextWrapped('Volume and pitch rise independently when engine power returns.')
    customSlider(cfg,kind..'StartFadeSeconds','Startup volume fade (seconds)',0,12,'%.2f')
    customSlider(cfg,kind..'StartPitchSeconds','Startup pitch rise (seconds)',0,12,'%.2f')
    customSlider(cfg,kind..'StartPitchRatio','Initial pitch fraction',.35,1,'%.2f')
    if kind~='boat' then
      customSlider(cfg,kind..'SpinUpSeconds','Rotor / propeller spin-up (seconds)',0,20,'%.2f')
      customSlider(cfg,kind..'PowerRampSeconds','Full thrust / lift availability (seconds)',0,20,'%.2f')
    end
    if kind=='heli' then
      customSlider(cfg,'heliMinPitch','Engine pitch at low RPM',.4,2,'%.2f')
      customSlider(cfg,'heliMaxPitch','Engine pitch at full RPM',.4,2,'%.2f')
    elseif kind=='plane' then
      customSlider(cfg,'planeMinPitch','Jet idle pitch',.4,2,'%.2f')
      customSlider(cfg,'planeMaxPitch','Jet throttle pitch',.4,2,'%.2f')
      customSlider(cfg,'planePropMinPitch','Propeller idle pitch',.4,2,'%.2f')
      customSlider(cfg,'planePropMaxPitch','Propeller throttle pitch',.4,2,'%.2f')
    elseif kind=='hovercraft' then
      customSlider(cfg,'hovercraftMinPitch','Fan idle pitch',.4,2,'%.2f')
      customSlider(cfg,'hovercraftMaxPitch','Fan throttle pitch',.4,2,'%.2f')
    end
  end
  if dropdown(shutdown,title..' engine shutdown sound') then
    im.TextWrapped('Power is removed immediately; existing engine voices fade and pitch down, then stop completely. Windmilling does not restart engine audio.')
    customSlider(cfg,kind..'StopFadeSeconds','Shutdown volume fade (seconds)',0,12,'%.2f')
    customSlider(cfg,kind..'StopPitchSeconds','Shutdown pitch fall (seconds)',0,12,'%.2f')
    customSlider(cfg,kind..'StopPitchRatio','Final pitch fraction',.2,1,'%.2f')
    if kind~='boat' then customSlider(cfg,kind..'SpinDownSeconds','Rotor / propeller spin-down (seconds)',0,30,'%.2f') end
  end
end

local ffi=require('ffi')
local audioPresetSearch=im.ArrayChar(64)

function M.renderCarrier(a,ambient)
  a=a or {};ambient=ambient or {}
  if im.Button(a.enabled and '[X] GELua native engine audio' or '[ ] GELua native engine audio') then
    envTraffic.saAudioSetEnabled(not a.enabled)
  end
  im.SameLine()
  if im.Button(a.sweep and '[X] RPM sweep' or '[ ] RPM sweep') then
    envTraffic.saAudioSetSweep(not a.sweep)
  end
  im.TextWrapped('Each GELua car owns a native audio carrier chosen from its vehicle.json. Switching control never creates, deletes, or reassigns carriers. Manual sound audition changes only the selected car.')
  if a.requestedModel then
    im.Text('Manual vehicle: '..tostring(a.requestedModel))
    im.Text('From vehicle.json: '..tostring(a.requestedPreset or 'no combustion audio'))
  else
    im.TextUnformatted('Spawn a manual car to select its JSON engine sound.')
  end
  if a.previewPreset then
    im.Text('Manual preview: '..tostring(a.previewPreset))
    if im.Button('Stop preview / restore vehicle.json sound') then envTraffic.saAudioAuditionPreset('') end
  else
    im.Text('Current manual sound: '..tostring(a.presetLabel or 'none'))
  end
  if a.soundWarning then im.TextWrapped('Sound selection: '..tostring(a.soundWarning)) end
  im.InputText('Filter engine types##manualAudio',audioPresetSearch,64)
  local needle=ffi.string(audioPresetSearch):lower()
  local shown=0
  for _,voice in ipairs(a.choices or {}) do
    local key=voice.id
    local label=voice.label or key
    if needle=='' or key:lower():find(needle,1,true) or label:lower():find(needle,1,true) then
      if shown>0 and shown%3~=0 then im.SameLine() end
      local title=(a.preset==key and '[X] ' or '')..key..'##manualSound_'..key
      if im.SmallButton(title) then envTraffic.saAudioAuditionPreset(key) end
      shown=shown+1
    end
  end
  if shown==0 then im.TextUnformatted('No matching sound presets.') end
  im.Text('Selected GELua carrier ID: '..tostring(a.carrierId or 'not spawned'))
  im.Text(string.format('Persistent GELua audio carriers: %d / %d registered cars',a.carrierCount or 0,a.poolCapacity or 0))
  im.TextWrapped('Native GELua carriers are independent of ambient audio. Audio carriers are created with their cars and destroyed when their cars are deleted.')
  if a.lastError then im.TextWrapped('Manual audio: '..tostring(a.lastError)) end
end

return M
