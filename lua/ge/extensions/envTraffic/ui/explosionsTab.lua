local M={}
local im=ui_imgui
local ffi=require('ffi')
local nativePatternInput=im.ArrayChar(256)
local nativePatternProfile=nil
local nativePatternValue=nil
local cfg=require('envTraffic/config/explosionSettings')
local waterCfg=require('envTraffic/config/waterExplosionSettings')
local waterFields={
  {'emitterCount','Spray emitters',0,24,'%.0f'},
  {'startRadius','Starting ring radius (m)',0,12,'%.2f'},
  {'endRadius','Final ring radius (m)',0.5,40,'%.2f'},
  {'travelDuration','Ring expansion duration (s)',0.1,4,'%.2f'},
  {'emissionDuration','Spray emission duration (s)',0.05,4,'%.2f'},
  {'particleSize','Overall spray particle size',0.1,8,'%.2fx'},
  {'innerParticleSize','Inner ring particle size',0.1,8,'%.2fx'},
  {'outerParticleSize','Outer ring particle size',0.1,8,'%.2fx'},
  {'particleVelocity','Spray launch velocity (m/s)',0,20,'%.2f'},
  {'particleDensity','Spray density multiplier',0.25,4,'%.2fx'},
}
local sections={
  {title='Shockwave propagation',fields={
    {'startRadius','Starting radius (m)',0,8,'%.2f'},
    {'maxRadius','Maximum radius (m)',0.5,80,'%.2f'},
    {'speed','Expansion speed (m/s)',1,500,'%.1f'},
    {'falloff','Distance falloff exponent',0,4,'%.2f'},
  }},
  {title='Vehicle response',fields={
    {'impulse','Peak impulse (N s)',0,50000,'%.0f'},
    {'upBias','Vertical impulse bias',0,2,'%.2f'},
    {'cogBias','COG tipping bias',0,3,'%.2f'},
    {'fragmentStrength','Detached fragment force multiplier',0,5,'%.2f'},
    {'sourceChassisStrength','Exploding vehicle own chassis force',0,1,'%.2f'},
  }},
  {title='Native vehicles (JBeam / Atlas)',fields={
    {'nativeStrength','Native vehicle force multiplier (Atlas)',0,100,'%.2f'},
    {'nativeSustainDuration','Sustained impulse duration (s)',0,2,'%.2f'},
    {'nativeSustainStrength','Sustained impulse strength (additional total)',0,10,'%.2fx'},
    {'nativeSustainDecay','Sustained impulse decay',0,1,'%.2f'},
  }},
  {title='Part damage thresholds',fields={
    {'fireRadius','Ignite / native detach radius (m)',0,80,'%.2f'},
    {'breakRadius','Detach parts radius (m)',0,80,'%.2f'},
    {'popRadius','Pop closures radius (m)',0,80,'%.2f'},
    {'damageRadius','Damage parts radius (m)',0,80,'%.2f'},
  }},
  {title='Explosion sound',fields={
    {'explosionSoundVolume','Explosion sound volume',0,2,'%.2fx'},
  }},
  {title='Explosion fire lighting',fields={
    {'explosionLightRadius','Blast light radius (m)',0,80,'%.1f'},
    {'explosionLightIntensity','Blast light intensity (lumens)',0,20000,'%.0f'},
    {'explosionLightDuration','Blast light duration (s)',0.05,5,'%.2f'},
    {'explosionLightFade','Blast light fade-out fraction',0,1,'%.2f'},
  }},
  {title='Particle effect scale and timing',fields={
    {'particleTimeScale','Particle playback speed',0.25,4,'%.2fx'},
    {'particleVisualScale','Overall particle effect scale',0.25,4,'%.2fx'},
  }},
  {title='Particle cluster distribution',fields={
    {'fireCount','Fire cluster emitters',0,64,'%.0f'},
    {'smokeCount','Smoke cluster emitters',0,64,'%.0f'},
    {'sparkCount','Spark cluster emitters',0,64,'%.0f'},
    {'particleSpread','Cluster spread (m)',0,30,'%.2f'},
    {'particleForwardBias','Forward directional bias',0,1,'%.2f'},
    {'particleDensity','Particles per emitter (density multiplier)',1,8,'%.0f'},
    {'emitterStartDensity','Starting cluster concentration',0,1,'%.2f'},
  }},
  {title='Particle emitter travel and size',fields={
    {'emitterTravelSpeed','Emitter outward speed (m/s)',0,60,'%.1f'},
    {'emitterTravelDuration','Emitter travel / emission time (s)',0.1,4,'%.2f'},
    {'emitterOuterSize','Size at outer edge (relative to start)',0.1,2,'%.2f'},
    {'fireSize','Fire particle size multiplier',0.5,6,'%.1f'},
    {'smokeSize','Smoke particle size multiplier',0.5,6,'%.1f'},
    {'sparkSize','Spark particle size multiplier',0.5,6,'%.1f'},
  }},
  {title='Fire movement',fields={
    {'fireEaseOut','Fire movement ease-out',0,1,'%.2f'},
    {'fireUpBias','Fire upward movement bias',0,1,'%.2f'},
  }},
  {title='Smoke plume',fields={
    {'smokeUpBias','Smoke upward bias',0,1,'%.2f'},
    {'smokeLifetime','Smoke lifetime multiplier',0.25,4,'%.2fx'},
    {'smokeRiseHeight','Smoke rise height (m)',0,40,'%.1f'},
    {'smokeRadius','Smoke radius multiplier',0.25,4,'%.2fx'},
    {'smokeCenterBias','Smoke center density / size bias',0,1,'%.2f'},
  }},
  {title='Debug visualization',fields={
    {'thickness','Shell visibility width (m)',0.05,5,'%.2f'},
  }},
}
local message=''
local waterOpen=false
function M.render(envTraffic)
  im.TextWrapped('Explosion profiles control particles and light. Muzzle Flash is visual-only and fires at aircraft machine-gun dummies; all other types include physical shockwaves.')
  local current=cfg.selected()
  if im.BeginCombo('Explosion type##explosion_type',current) then
    for _,name in ipairs(cfg.types()) do
      if im.Selectable1(name,name==current) then
        local ok,err=cfg.select(name)
        message=ok and '' or err
      end
    end
    im.EndCombo()
  end
  local data=cfg.get()
  if nativePatternProfile~=current or nativePatternValue~=data.nativeDebrisPatterns then
    ffi.copy(nativePatternInput,data.nativeDebrisPatterns)
    nativePatternProfile=current
    nativePatternValue=data.nativeDebrisPatterns
  end
  local flash=current=='Muzzle Flash'
  for _,section in ipairs(sections) do
    if not flash or (section.title~='Shockwave propagation' and section.title~='Vehicle response' and section.title~='Native vehicles (JBeam / Atlas)' and section.title~='Part damage thresholds' and section.title~='Explosion sound' and section.title~='Debug visualization') then
    im.Separator()
    im.TextUnformatted(section.title)
    for _,row in ipairs(section.fields) do
      local ptr=im.FloatPtr(data[row[1]])
      if im.SliderFloat(row[2]..'##explosion_'..row[1],ptr,row[3],row[4],row[5]) then
        local ok,err=cfg.set(row[1],ptr[0])
        message=ok and '' or err
      end
    end
    if section.title=='Native vehicles (JBeam / Atlas)' then
      if im.InputText('Debris fire part/node patterns##nativeDebrisPatterns',nativePatternInput,256) then
        local value=ffi.string(nativePatternInput)
        local ok,err=cfg.set('nativeDebrisPatterns',value)
        message=ok and '' or err
        nativePatternValue=cfg.get().nativeDebrisPatterns
      end
      im.TextWrapped('Comma-separated JBeam part or node name patterns. * matches any characters. Selected matched parts receive up to three node-attached EnvTraffic fires after detachment. The list is a candidate filter, not proof that each part broke free.')
      im.TextWrapped('Native JBeam reactions use Atlas contact nodes. Duration 0 keeps the original single impact. Sustained strength is additional total impulse relative to that impact; decay changes its delivery over time, not its total. These settings do not affect GELua or VLua vehicles.')
    elseif section.title=='Explosion fire lighting' then
      local enabled=im.BoolPtr(data.explosionLightEnabled>=0.5)
      if im.Checkbox('Enable blast point light',enabled) then
        local ok,err=cfg.set('explosionLightEnabled',enabled[0] and 1 or 0)
        message=ok and '' or err
      end
      im.TextWrapped('One pooled point light stays at the blast center. Fade is the fraction of the light duration used for fading to black. Particle playback speed does not alter the light duration.')
    elseif section.title=='Fire movement' then
      im.TextWrapped('Ease-out slows fire emitter movement toward the end without changing total travel distance or duration. Upward bias redirects fire emitter movement vertically; neither changes the shockwave.')
    elseif section.title=='Particle cluster distribution' then
      im.TextWrapped('Forward bias: 0 keeps the spherical outward burst; 1 aligns cluster positions, movement, and particle ejection with the firing direction. A muzzle flash follows its machine-gun dummy; preview uses camera forward. Other explosion types remain radial when no direction is supplied.')
    elseif section.title=='Smoke plume' then
      im.TextWrapped('Upward bias redirects smoke emitters from radial movement toward a rising plume. Rise height controls additional vertical travel at full upward bias. Lifetime changes smoke emission duration and particle lifespan. Smoke radius scales smoke cluster spread and outward horizontal travel without changing fire, sparks, or vertical rise. Center bias concentrates smoke emitters toward the origin, makes center particles larger, and redistributes emission rate toward the middle without changing the overall intended density.')
    elseif section.title=='Particle effect scale and timing' then
      im.TextWrapped('Playback speed and effect scale are independent for each explosion type. Effect scale changes spread, travel distances, particle sizes and ejection speeds. Physical shockwaves are unaffected.')
      local enabled=im.BoolPtr(data.particlesEnabled>=0.5)
      if im.Checkbox('Enable explosion particles',enabled) then
        local ok,err=cfg.set('particlesEnabled',enabled[0] and 1 or 0)
        message=ok and '' or err
      end
      if im.Button('Preview particle burst at preview / camera') then
        local ok,err=envTraffic.saExplosionParticlePreview()
        message=ok and 'Particle burst emitted without physics' or err
      end
    elseif section.title=='Part damage thresholds' then
      im.TextWrapped('The ignition radius starts EnvTraffic fire on GELua/VLua vehicles and fragments, but breaks native JBeam breakgroups once per vehicle, allowing Atlas blast forces to separate parts. This releases all breakgroups, not just those nearest the explosion. Zero disables both. Part-damage thresholds remain independent.')
    elseif section.title=='Debug visualization' then
      local detonationDebug=im.BoolPtr(data.showDetonationDebug>=0.5)
      if im.Checkbox('Show detonation debug spheres',detonationDebug) then
        local ok,err=cfg.set('showDetonationDebug',detonationDebug[0] and 1 or 0)
        message=ok and '' or err
      end
      local draw=im.BoolPtr(data.showDamageRadii>=0.5)
      if im.Checkbox('Show damage threshold spheres',draw) then
        local ok,err=cfg.set('showDamageRadii',draw[0] and 1 or 0)
        message=ok and '' or err
      end
    end
    end
  end
  im.Separator()
  if im.Button((waterOpen and '[-] ' or '[+] ')..'Water Explosion Spray (independent controls)') then
    waterOpen=not waterOpen
  end
  if waterOpen then
    local wc=waterCfg.get()
    local enabled=im.BoolPtr(wc.enabled)
    if im.Checkbox('Enable water explosion spray##water_explosion',enabled) then
      local ok,err=waterCfg.set('enabled',enabled[0]);message=ok and '' or err
    end
    for _,row in ipairs(waterFields) do
      local ptr=im.FloatPtr(wc[row[1]])
      if im.SliderFloat(row[2]..'##water_explosion_'..row[1],ptr,row[3],row[4],row[5]) then
        local ok,err=waterCfg.set(row[1],ptr[0]);message=ok and '' or err
      end
    end
    im.TextWrapped('Missiles striking water spawn an expanding ring using the helicopter rotor-wash sea spray appearance. The ring settings do not affect helicopter rotor wash or bullet splashes. Up to 12 water blast rings may emit concurrently.')
    if im.Button('Preview water spray at camera##water_explosion') then
      local pos=core_camera.getPosition()
      local spray=require('envTraffic/presentation/waterExplosionSpray')
      local ok=spray.spawn({x=pos.x,y=pos.y,z=pos.z})
      message=ok and 'Water spray preview started at camera height' or 'Water spray disabled or at capacity'
    end
    if im.Button('Reset water spray settings##water_explosion') then
      local ok,err=waterCfg.reset();message=ok and 'Water spray settings restored' or err
    end
  end
  im.Separator()
  im.TextUnformatted('Preview and detonation')
  if im.Button('Place / move preview at camera') then
    local ok,err=envTraffic.saExplosionAtCamera(true)
    message=ok and 'Stationary preview placed six metres in front of the camera' or err
  end
  if envTraffic.saExplosionPreviewPlaced() then
    local visible=envTraffic.saExplosionPreviewEnabled()
    if im.Button(visible and 'Hide preview' or 'Show preview') then
      envTraffic.saExplosionPreviewVisible(not visible)
    end
    if im.Button('Remove preview') then envTraffic.saExplosionClearPreview() end
  end
  im.TextWrapped('Preview stays at its placed world position until moved or removed. Its spheres update with the selected profile and sliders; no physics forces are applied.')
  im.TextWrapped(flash and 'Muzzle Flash preview emits particles and light without damage or explosion audio.' or 'Detonation uses the last placed preview position, even while hidden. Without a preview it spawns at the camera.')
  if im.Button(flash and 'Flash at preview / camera' or 'Detonate at preview / camera') then
    local ok,err=envTraffic.saExplosionAtCamera(false)
    message=ok and (flash and 'Visual muzzle flash emitted' or 'Physical shockwave spawned') or err
  end
  if im.Button('Clear all explosions') then envTraffic.saExplosionClear();message='' end
  if im.Button('Reset selected type') then
    local ok,err=cfg.reset()
    message=ok and 'Defaults restored and saved' or err
  end
  im.TextUnformatted('Active shockwaves: '..envTraffic.saExplosionCount())
  if message~='' then im.TextWrapped(message) end
end
return M
