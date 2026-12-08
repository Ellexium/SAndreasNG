local M={}
local im=ui_imgui
local ptrs={}
local message
local lightExpanded=false
local aircraftExpanded=false
local carExpanded=false
local function toggle(s,key,label)
  if im.Button((s[key] and '[X] ' or '[ ] ')..label..'##dvfx_'..key) then
    envTraffic.saDestructionVfxSetSetting(key,not s[key])
  end
end
local function slider(s,key,label,lo,hi,fmt)
  local ptr=ptrs[key]
  if not ptr then ptr=im.FloatPtr(s[key] or 0);ptrs[key]=ptr end
  ptr[0]=s[key]
  if im.SliderFloat(label..'##dvfx_'..key,ptr,lo,hi,fmt or '%.2f') then
    envTraffic.saDestructionVfxSetSetting(key,ptr[0])
  end
end
function M.render()
  local s=envTraffic.saDestructionVfxGetSettings()
  local status=envTraffic.saDestructionVfxSnapshot()
  im.TextWrapped('Prototype fire and black smoke. Test at the camera position or generate effects where a tank projectile impacts or expires. Visual only: no vehicle damage or heat.')
  im.Separator()
  im.TextUnformatted('Fire')
  toggle(s,'fireEnabled','Enable flames')
  toggle(s,'fireEmissive','Use additive (unlit-looking) flame blending')
  slider(s,'fireSize','Flame size',0.2,6,'%.2fx')
  slider(s,'fireDensity','Flame density',0,3,'%.2fx')
  slider(s,'fireRise','Flame rise speed',0.1,4,'%.2fx')
  im.Separator()
  im.TextUnformatted('Regular destruction smoke')
  toggle(s,'smokeEnabled','Enable smoke')
  slider(s,'smokeSize','Smoke size',0.2,8,'%.2fx')
  slider(s,'smokeDensity','Smoke density',0,3,'%.2fx')
  slider(s,'smokeRise','Smoke rise speed',0.1,4,'%.2fx')
  slider(s,'smokeDarkness','Blackness',0.1,1,'%.2f')
  slider(s,'smokeOpacity','Smoke opacity',0.05,1,'%.2f')
  im.Separator()
  if im.Button((aircraftExpanded and '[-] ' or '[+] ')..'Damaged aircraft smoke##dvfx_aircraft') then aircraftExpanded=not aircraftExpanded end
  if aircraftExpanded then
    im.TextWrapped('Independent visual settings for continuous damaged-aircraft smoke. The Health tab controls when an aircraft starts smoking.')
    toggle(s,'aircraftSmokeEnabled','Enable damaged-aircraft smoke particles')
    slider(s,'aircraftSmokeSize','Aircraft smoke size',0.2,8,'%.2fx')
    slider(s,'aircraftSmokeDensity','Aircraft smoke density',0,3,'%.2fx')
    slider(s,'aircraftSmokeRise','Aircraft smoke rise speed',0.1,4,'%.2fx')
    slider(s,'aircraftSmokeDarkness','Aircraft smoke blackness',0.1,1,'%.2f')
    slider(s,'aircraftSmokeOpacity','Aircraft smoke opacity',0.05,1,'%.2f')
    slider(s,'aircraftSmokeLifetime','Particle lifetime (ms)',500,8000,'%.0f ms')
    if im.Button('Test aircraft smoke in front of camera##dvfx_aircraft_preview') then
      local ok,err=envTraffic.saDestructionVfxPreview(true)
      message=ok and 'Placed a test aircraft smoke effect in front of the camera.' or ('Test error: '..tostring(err))
    end
  end
  im.Separator()
  if im.Button((carExpanded and '[-] ' or '[+] ')..'Car engine smoke##dvfx_car') then carExpanded=not carExpanded end
  if carExpanded then
    im.TextWrapped('Health controls when the car smokes. The bonnet releases using normal closure physics and cannot relatch while smoking. Smoke follows the bonnet front edge until it opens sufficiently or detaches, then uses the engine dummy.')
    toggle(s,'carSmokeEnabled','Enable car engine smoke')
    slider(s,'carSmokeEngineAngle','Switch to engine dummy above bonnet angle',5,90,'%.0f deg')
    im.TextUnformatted('Bonnet front edge')
    slider(s,'carBonnetEmitterCount','Emitters along edge',1,10,'%.0f')
    slider(s,'carBonnetDensity','Bonnet smoke density',0,3,'%.2fx')
    slider(s,'carBonnetSize','Bonnet smoke size',0.2,8,'%.2fx')
    slider(s,'carBonnetRise','Bonnet smoke rise',0.1,4,'%.2fx')
    slider(s,'carBonnetDarkness','Bonnet smoke blackness',0.1,1,'%.2f')
    slider(s,'carBonnetOpacity','Bonnet smoke opacity',0.05,1,'%.2f')
    slider(s,'carBonnetLifetime','Bonnet smoke lifetime',500,8000,'%.0f ms')
    slider(s,'carBonnetOffsetX','Bonnet offset X',-1,1,'%.2f m')
    slider(s,'carBonnetOffsetY','Bonnet offset Y',-1,1,'%.2f m')
    slider(s,'carBonnetOffsetZ','Bonnet offset Z',-1,1,'%.2f m')
    im.Separator()
    im.TextUnformatted('Exposed engine dummy')
    slider(s,'carEngineDensity','Engine smoke density',0,3,'%.2fx')
    slider(s,'carEngineSize','Engine smoke size',0.2,8,'%.2fx')
    slider(s,'carEngineRise','Engine smoke rise',0.1,4,'%.2fx')
    slider(s,'carEngineDarkness','Engine smoke blackness',0.1,1,'%.2f')
    slider(s,'carEngineOpacity','Engine smoke opacity',0.05,1,'%.2f')
    slider(s,'carEngineLifetime','Engine smoke lifetime',500,8000,'%.0f ms')
    slider(s,'carEngineOffsetX','Engine offset X',-1,1,'%.2f m')
    slider(s,'carEngineOffsetY','Engine offset Y',-1,1,'%.2f m')
    slider(s,'carEngineOffsetZ','Engine offset Z',-1,1,'%.2f m')
  end
  im.Separator()
  im.TextUnformatted('Effect placement and lifetime')
  slider(s,'duration','Emission duration (seconds)',0.5,30,'%.1f')
  slider(s,'drawDistance','Preview range (metres)',20,600,'%.0f')
  if im.Button('Test fire + smoke in front of camera##dvfx') then
    local ok,err=envTraffic.saDestructionVfxPreview()
    message=ok and 'Placed a test effect in front of the camera.' or ('Test error: '..tostring(err))
  end
  im.SameLine()
  if im.Button('Stop all active emitters##dvfx') then envTraffic.saDestructionVfxStopAll() end
  if im.Button('Reset VFX settings##dvfx') then envTraffic.saDestructionVfxReset() end
  im.Separator()
  if im.Button((lightExpanded and '[-] ' or '[+] ')..'Fire point-light illumination##dvfx_light') then lightExpanded=not lightExpanded end
  if lightExpanded then
    toggle(s,'fireLightEnabled','Enable orange-yellow fire light')
    slider(s,'fireLightRadius','Light radius (metres)',1,30,'%.1f m')
    slider(s,'fireLightIntensity','Light intensity (lumens)',100,16000,'%.0f lm')
    slider(s,'fireLightRed','Light red',0,1,'%.2f')
    slider(s,'fireLightGreen','Light green',0,1,'%.2f')
    slider(s,'fireLightBlue','Light blue',0,1,'%.2f')
    slider(s,'fireLightFlicker','Light flicker amount',0,0.8,'%.2f')
  end
  im.Separator()
  im.TextUnformatted('Tank projectile impact / death')
  toggle(s,'projectileImpactEnabled','Spawn at tank projectile impact')
  toggle(s,'projectileExpiryEnabled','Spawn where tank projectile expires')
  toggle(s,'impactFollowVehicle','Follow impacted vehicle / node (default on)')
  im.TextWrapped('Native BeamNG impacts follow the nearest JBeam node at the hit; GELua impacts follow the original local contact position. Terrain hits and expiry effects remain at their world position.')
  im.Text(string.format('Effect pools: %d active / %d allocated (max 12) | total spawned: %d',status.active or 0,status.allocated or 0,status.spawned or 0))
  im.TextWrapped('Particle texture: '..tostring(status.texture))
  if status.error then im.TextWrapped('Particle error: '..status.error) end
  if message then im.TextWrapped(message) end
  if s.saveError then im.TextWrapped('Settings save: '..s.saveError) end
  im.TextUnformatted(s.savePending and 'Settings save pending' or 'Settings saved')
end
return M
