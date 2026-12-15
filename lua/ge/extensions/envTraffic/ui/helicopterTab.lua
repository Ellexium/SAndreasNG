local M={}
local im=ui_imgui
local ffi=require('ffi')
local collisionAudioTab=require('envTraffic/ui/audioTab')
local helicopterControlForcesTab=require('envTraffic/ui/helicopterControlForcesTab')
local profilerTab=require('envTraffic/ui/profilerTab')
local searchlight=require('envTraffic/presentation/heliSearchlight')
local searchlightPtrs={}
for _,f in ipairs(searchlight.fields) do searchlightPtrs[f[1]]=im.FloatPtr(0) end
local searchlightCheck=im.BoolPtr(false)
local searchlightMessage
local policeGun=require('envTraffic/presentation/polmavGun')
local policeGunPtrs={}
for _,f in ipairs(policeGun.fields) do policeGunPtrs[f[1]]=im.FloatPtr(0) end
local policeGunMessage
local policeGunRatePtr=im.FloatPtr(0)
local heliSearch=im.ArrayChar(96)
local rotorEmitterCountPtr=im.IntPtr(20)
local groundEmitterCountPtr=im.IntPtr(16)
local groundEmitterCountInitialized=false
local selectedGroundMaterial="dirt"
local rotorEmitterCountInitialized=false
local rotorEmitterCountMessage=nil
local aircraftWaterExpanded=false
local helicopterWaterPtr=im.FloatPtr(1)
local seaplaneDragPtr=im.FloatPtr(3)
local seaplanePlaningSpeedPtr=im.FloatPtr(45)
local waveEnabledPtr=im.BoolPtr(true)
local waveAmplitudePtr=im.FloatPtr(1)
local waveSpeedPtr=im.FloatPtr(1)
local aircraftWaterMessage=nil
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

function M.render(h,snapshot,helicopterLayout,catalogSection)
  h=h or {}
  section('GTA San Andreas helicopter catalogue')
  local list={}
  for _,id in ipairs(h.catalog or {}) do list[#list+1]=id end
  table.sort(list)
  local spawnedModel=h.spawnedModel or (h.active and h.model)
  im.Text(string.format('Available: %d  |  Spawned: %s',
    #list,h.active and tostring(spawnedModel or 'unknown') or 'none'))
  -- Camera attachment belongs above the catalogue, not buried in flight tools.
  if im.Button(h.cameraEnabled and 'Detach helicopter camera##heliAttach' or 'Attach helicopter camera##heliAttach') then
    local ok,err=envTraffic.saHeliSetCameraEnabled(not h.cameraEnabled)
    if ok==false then log('W','EnvTrafficUI','Helicopter camera: '..tostring(err)) end
  end
  im.TextWrapped('Spawning adds a helicopter without replacing existing GELua vehicles. Select, control, reset, or delete any individual vehicle in the GELua tab.')

  if catalogSection(helicopterLayout,'catalog','Discovered Helicopters ('..#list..')','Search and spawn or delete installed helicopter models',true) then
    im.InputText('Search helicopter model##heliSearch',heliSearch,96)
    local needle=ffi.string(heliSearch):lower()
    if im.Button('Refresh helicopter catalogue##heliRefresh') then
      local ok,err=pcall(envTraffic.refreshVehicleList)
      if not ok then log('W','EnvTrafficUI','Helicopter refresh: '..tostring(err)) end
    end
    local visibleList={}
    for _,id in ipairs(list) do
      if needle=='' or tostring(id):lower():find(needle,1,true) then
        visibleList[#visibleList+1]=id
      end
    end
    im.Text(string.format('Helicopters: %d shown / %d installed',#visibleList,#list))
    local tableOK=type(im.BeginTable)=='function' and type(im.EndTable)=='function'
      and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
    local opened=tableOK and im.BeginTable('envtc_heli_catalog',3) or false
    if opened and type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
      for _,name in ipairs({'Model ID','Status','Spawn / Delete'}) do
        im.TableSetupColumn(name)
      end
      im.TableHeadersRow()
    end
    for _,id in ipairs(visibleList) do
      if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
      im.TextUnformatted(id)
      if opened then im.TableSetColumnIndex(1) else im.SameLine() end
      local matchingId=nil
      local matches=0
      for _,row in ipairs(snapshot and snapshot.geLuaVehicles or {}) do
        if row.kind=='helicopter' and row.model==id then
          matches=matches+1;matchingId=row.id
        end
      end
      local isSpawned=matches>0
      im.TextUnformatted(isSpawned and ('SPAWNED ('..matches..')') or '-')
      if opened then im.TableSetColumnIndex(2) else im.SameLine() end
      if im.SmallButton('Spawn##heliSpawn_'..id) then
        local ok,err=envTraffic.saHeliSetModel(id)
        if ok==false then
          log('W','EnvTrafficUI','Helicopter selection: '..tostring(err))
        else
          local spawned,reason=envTraffic.saHeliSpawn()
          if spawned==false then
            log('W','EnvTrafficUI','Helicopter spawn: '..tostring(reason))
          end
        end
      end
      if isSpawned then
        im.SameLine()
        if im.SmallButton('Delete one##heliDelete_'..id) then envTraffic.geLuaDelete(matchingId) end
      end
    end
    if opened then im.EndTable() end
    if #visibleList==0 then im.TextUnformatted('No matching helicopter models.') end
  end
  if catalogSection(helicopterLayout,'searchlight','POLMAV Searchlight','Mount position, housing, cone and flare',true) then
    local c=searchlight.get()
    im.TextWrapped('Nighttime managed hover/pursuit activates within 75 m of the assigned vehicle. Preview allows daylight testing and, without a target, aims down and forward. Disabled or rotor/tail-damaged helicopters cannot activate the light.')
    searchlightCheck[0]=c.enabled
    if im.Checkbox('Enable searchlight##polmavEnable',searchlightCheck) then searchlight.set('enabled',searchlightCheck[0]) end
    searchlightCheck[0]=searchlight.preview
    if im.Checkbox('Preview / force on##polmavPreview',searchlightCheck) then searchlight.preview=searchlightCheck[0] end
    searchlightCheck[0]=c.castShadows
    if im.Checkbox('Cast shadows##polmavShadow',searchlightCheck) then searchlight.set('castShadows',searchlightCheck[0]) end
    searchlightCheck[0]=c.flareEnabled
    if im.Checkbox('Enable spoke flare##polmavFlare',searchlightCheck) then searchlight.set('flareEnabled',searchlightCheck[0]) end
    for _,f in ipairs(searchlight.fields) do
      local key=f[1]
      local ptr=searchlightPtrs[key]
      ptr[0]=c[key]
      if im.SliderFloat(f[5]..'##polmav_'..key,ptr,f[3],f[4],f[6]) then searchlight.set(key,ptr[0]) end
    end
    im.Text(string.format('Effective intensity: %.0f cd',c.intensity*c.brightness))
    if im.Button('Save searchlight settings##polmavSave') then
      local ok,err=searchlight.save()
      searchlightMessage=ok and 'Saved to settings/envtraffic/polmav_searchlight.json' or tostring(err)
    end
    im.SameLine()
    if im.Button('Reset defaults##polmavReset') then
      searchlight.reset();searchlightMessage='Defaults restored in memory. Save to persist.'
    end
    im.SameLine()
    if im.Button('Reload saved##polmavReload') then
      searchlight.reload();searchlightMessage='Restored saved values (or defaults).'
    end
    if searchlightMessage then im.TextWrapped(searchlightMessage) end
  end
  if catalogSection(helicopterLayout,'policeGun','POLMAV Pursuit Weapon','Mount, support and existing aircraft machine gun',false) then
    local c=policeGun.get()
    im.TextWrapped('Armed AI pursuit tracks within 75 m and fires within 30 m, with intermittent shot spread. The gun swivels toward the assigned target. Preview shows the attachment for positioning without enabling firing. XYZ sets the forward-facing muzzle position. Uses the shared aircraft machine gun settings and effects.')
    searchlightCheck[0]=c.enabled
    if im.Checkbox('Enable armed pursuit##polmavGunEnable',searchlightCheck) then policeGun.set('enabled',searchlightCheck[0]) end
    searchlightCheck[0]=policeGun.preview
    if im.Checkbox('Preview attachment##polmavGunPreview',searchlightCheck) then policeGun.preview=searchlightCheck[0] end
    for _,f in ipairs(policeGun.fields) do
      local key=f[1]
      local ptr=policeGunPtrs[key]
      ptr[0]=c[key]
      if im.SliderFloat(f[5]..'##polmavGun_'..key,ptr,f[3],f[4],f[6]) then policeGun.set(key,ptr[0]) end
    end
    local gunSettings=envTraffic.saAircraftMachineGunGetSettings()
    policeGunRatePtr[0]=gunSettings.polmavFireRateMultiplier
    if im.SliderFloat('Rate of fire multiplier##polmavGunRate',policeGunRatePtr,.1,2,'%.2fx') then
      envTraffic.saAircraftMachineGunSetSetting('polmavFireRateMultiplier',policeGunRatePtr[0])
    end
    im.Text(string.format('Configured firing interval: %.3f s (rate saved automatically)',gunSettings.shellReload/gunSettings.polmavFireRateMultiplier))
    if im.Button('Save gun settings##polmavGunSave') then
      local ok,err=policeGun.save()
      policeGunMessage=ok and 'Saved to settings/envtraffic/polmav_gun.json' or tostring(err)
    end
    im.SameLine()
    if im.Button('Reset defaults##polmavGunReset') then policeGun.reset();policeGunMessage='Defaults restored in memory. Save to persist.' end
    im.SameLine()
    if im.Button('Reload saved##polmavGunReload') then policeGun.reload();policeGunMessage='Restored saved values (or defaults).' end
    if policeGunMessage then im.TextWrapped(policeGunMessage) end
  end
  collisionAudioTab.renderAircraftStartup('heli')
  if catalogSection(helicopterLayout,'tailFailure','Broken rear rotor behavior',
      'Reaction torque and restart delay after tail rotor loss',false) then
    local tune=envTraffic.vehiclePowerGetSettings()
    local function tailSlider(key,label,lo,hi)
      local ptr=im.FloatPtr(tune[key])
      if im.SliderFloat(label..'##heliTail_'..key,ptr,lo,hi,'%.2f') then
        envTraffic.vehiclePowerSetSetting(key,ptr[0])
      end
    end
    if im.Button((tune.heliTailSpinEnabled and '[X] ' or '[ ] ')..'Broken-tail spin force enabled##heliTailEnabled') then
      envTraffic.vehiclePowerSetSetting('heliTailSpinEnabled',not tune.heliTailSpinEnabled)
    end
    tailSlider('heliTailSpinDelay','Delay after full thrust (seconds)',0,15)
    tailSlider('heliTailSpinRotorGain','Main-rotor reaction multiplier',0,5)
    tailSlider('heliTailSpinCollectiveGain','Collective reaction torque',0,8)
    tailSlider('heliTailSpinBaseTorque','Base missing-tail yaw torque',0,8)
    im.TextWrapped('Disabled helicopters have zero broken-tail reaction torque. The restart delay begins only after full thrust becomes available.')
  end
  if catalogSection(helicopterLayout,'rotorCollision','Rotor blade collision',
      'Blade-tip sphere cube, rebound and repeated contact timing',false) then
    local cfg=envTraffic.vehiclePowerGetSettings()
    local function rotorTipSetting(key,label,lo,hi,fmt)
      local ptr=im.FloatPtr(cfg[key])
      if im.SliderFloat(label..'##heliRotorCollision_'..key,ptr,lo,hi,fmt) then
        envTraffic.vehiclePowerSetSetting(key,ptr[0])
      end
    end
    rotorTipSetting('heliRotorTipGrid','Spheres per cube axis',1,4,'%.0f')
    rotorTipSetting('heliRotorTipCubeSize','Blade-tip cube size (m)',.15,1.5,'%.2f')
    rotorTipSetting('heliRotorRebound','Wall strike rebound (m/s)',0,12,'%.2f')
    rotorTipSetting('heliRotorHitInterval','Minimum interval between strikes (seconds)',.08,1,'%.2f')
    im.TextWrapped('Blade-tip spheres are included in Preview Generated Part Spheres below full rotor-disc speed. Rotor obstruction prevents thrust and full rotor spin-up until the blade path clears.')
  end
  if catalogSection(helicopterLayout,'authority','Helicopter Control Force','Pitch, roll and yaw force percentages',true) then
    helicopterControlForcesTab.render(im)
  end
  if catalogSection(helicopterLayout,'rotorWash','Rotor Wash & Water Displacement',
      'Native vegetation wind, radius visualization and water spray ring',true) then
    local c=envTraffic.getHelicopterRotorWashSettings()
    local function rotorCheck(key,label)
      local v=im.BoolPtr(c[key])
      if im.Checkbox(label..'##rotor_'..key,v) then envTraffic.setHelicopterRotorWashSetting(key,v[0]) end
    end
    local function rotorSlide(key,label,low,high,fmt)
      local v=im.FloatPtr(c[key])
      if im.SliderFloat(label..'##rotor_'..key,v,low,high,fmt) then
        envTraffic.setHelicopterRotorWashSetting(key,v[0])
      end
    end
    im.TextUnformatted('Helicopter rotor mesh display')
    local visualMode=envTraffic.getHelicopterRotorVisualSettings().mode
    local modeNames={original='Original (including blurred rotors)',static='Static solid blades (animated)'}
    if im.BeginCombo('Rotor appearance##heli_rotor_mesh',modeNames[visualMode] or modeNames.original) then
      for _,mode in ipairs({'original','static'}) do
        if im.Selectable1(modeNames[mode],visualMode==mode) then
          envTraffic.setHelicopterRotorVisualMode(mode)
        end
      end
      im.EndCombo()
    end
    im.TextWrapped('Static mode hides blurred rotor geometry and spins the authored solid blades. Existing helicopters switch immediately. Rotor physics are unchanged.')
    im.Separator()
    im.TextUnformatted('Shared rotor wash response')
    rotorSlide('minRotorPct','Minimum rotor speed for wash',0,c.fullRotorPct-1,'%.0f%%')
    rotorSlide('fullRotorPct','Rotor speed for full wash',c.minRotorPct+1,100,'%.0f%%')
    rotorSlide('responseExponent','Wash response exponent',1,4,'%.2f')
    rotorSlide('buildupS','Wash buildup duration (s)',0,5,'%.2f')
    rotorSlide('decayS','Wash decay duration (s)',0,5,'%.2f')
    im.TextWrapped('All three effects use this rotor-speed curve. Buildup and decay are full-range slew times in simulation seconds; zero means immediate. Strength settings adjust peak output without moving the RPM thresholds.')
    rotorCheck('enabled','Enable vegetation wind')
    rotorCheck('showSphere','Visualize wind radius sphere')
    rotorSlide('radiusScale','Radius relative to helicopter size',.3,3,'%.2fx')
    rotorSlide('strength','Wind strength',0,8,'%.2fx')
    rotorCheck('waterSplashes','Enable rotor-wash water spray ring')
    rotorCheck('terrainMask','Mask rotor-wash spray beneath terrain (test toggle)')
    im.TextWrapped('Disable the terrain mask to test rivers and WaterBlocks. This only skips the per-emitter ground-height test; the rotor-wash water-surface lookup and power cutoff still apply.')
    rotorSlide('splashStrength','Water displacement intensity',0,3,'%.2fx')
    rotorSlide('particleSize','Water spray particle size (overall multiplier)',.2,5,'%.2fx')
    rotorSlide('innerParticleSize','Inner ring particle size',.05,10,'%.2fx')
    rotorSlide('outerParticleSize','Outer ring particle size',.05,10,'%.2fx')
    rotorSlide('outerRadiusScale','Outer ring radius relative to wind sphere',1.05,4,'%.2fx')
    rotorSlide('travelSpeed','Spray emitter outward speed (m/s)',0,40,'%.1f')
    if not rotorEmitterCountInitialized then
      rotorEmitterCountPtr[0]=c.emitterCount or 20
      rotorEmitterCountInitialized=true
    end
    im.TextUnformatted('Rotor-wash water spray emitters (rebuild on slider release)')
    if im.SliderInt('Ring density##rotor_emitter_slider',rotorEmitterCountPtr,0,200) then
      rotorEmitterCountMessage=nil
    end
    if im.IsItemDeactivatedAfterEdit() then
      local ok,err=envTraffic.rebuildHelicopterRotorWashEmitters(rotorEmitterCountPtr[0])
      rotorEmitterCountMessage=ok and ('Rebuilt helicopter spray rings with '..tostring(rotorEmitterCountPtr[0])..' emitters each.') or ('Rebuild failed: '..tostring(err))
    end
    im.TextWrapped('Configured per helicopter: '..tostring(c.emitterCount or 20)..' pooled water emitters. Drag the slider and release to rebuild; the separate numeric entry and Apply button are removed. Water spray activates near the surface.')
    local heliCount,pooledCount,activeCount=envTraffic.getHelicopterRotorWashEmitterCounts()
    im.TextUnformatted(string.format('Runtime: %d helicopters | %d pooled emitters | %d active emitters',heliCount,pooledCount,activeCount))
    if rotorEmitterCountMessage then im.TextWrapped(rotorEmitterCountMessage) end
    im.Separator()
    im.TextUnformatted('Rotor ground dust: dirt, dusty dirt, sand')
    im.TextWrapped('TerrainBlock-verified rotor wash at ground level. Dirt, painted dusty dirt and sand use separate color, lifetime, density and launch settings. Mesh bridges/roads and submerged surfaces do not emit ground dust. Uses the shared rotor-speed response, with independent enable and appearance settings.')
    local ground=envTraffic.getHelicopterGroundWashSettings()
    local g=ground.profiles
    if im.Button((ground.enabled and '[X] ' or '[ ] ')..'Enable rotor ground particles##heliGroundEnabled') then
      envTraffic.setHelicopterGroundWashSetting('global','enabled',not ground.enabled)
    end
    local function groundSlider(kind,key,label,lo,hi,fmt)
      local target=kind=='global' and ground or g[kind]
      local ptr=im.FloatPtr(target[key])
      if im.SliderFloat(label..'##heliGround_'..kind..'_'..key,ptr,lo,hi,fmt or '%.2f') then
        envTraffic.setHelicopterGroundWashSetting(kind,key,ptr[0])
      end
    end
    groundSlider('global','distanceM','Ground wash visibility distance (m)',20,350,'%.0f')
    groundSlider('global','radiusScale','Ground wash radius scale',.2,4,'%.2fx')
    groundSlider('global','heightScale','Maximum altitude / radius',.1,5,'%.2fx')
    groundSlider('global','strength','Ground wash strength',0,10,'%.2fx')
    if not groundEmitterCountInitialized then
      groundEmitterCountPtr[0]=ground.count or 16
      groundEmitterCountInitialized=true
    end
    im.TextUnformatted('Ground wash emitter density (rebuild on release)')
    if im.SliderInt('Ground ring emitters##heliGroundCount',groundEmitterCountPtr,0,200) then end
    if im.IsItemDeactivatedAfterEdit() then
      local ok,err=envTraffic.rebuildHelicopterGroundWashEmitters(groundEmitterCountPtr[0])
      if not ok then log('W','EnvTrafficUI','Ground wash rebuild: '..tostring(err)) end
    end
    im.TextUnformatted('Independent ground material profiles')
    for _,kind in ipairs({'dirt','dust','sand'}) do
      if kind~='dirt' then im.SameLine() end
      if im.Button((selectedGroundMaterial==kind and '[*] ' or '')..(kind=='dust' and 'Dusty dirt' or kind)..'##heliGroundMat_'..kind) then
        selectedGroundMaterial=kind
      end
    end
    local kind=selectedGroundMaterial
    local profile=g[kind]
    if im.Button((profile.enabled and '[X] ' or '[ ] ')..'Enable '..kind..'##heliGroundMatEnabled') then
      envTraffic.setHelicopterGroundWashSetting(kind,'enabled',not profile.enabled)
    end
    groundSlider(kind,'r','Ground dust red',0,1,'%.2f')
    groundSlider(kind,'g','Ground dust green',0,1,'%.2f')
    groundSlider(kind,'b','Ground dust blue',0,1,'%.2f')
    groundSlider(kind,'size','Ground dust particle size',0,50,'%.2fx')
    groundSlider(kind,'density','Ground dust emission density',0,10,'%.2fx')
    groundSlider(kind,'lifetimeS','Ground dust lifetime (s)',.05,20,'%.2f')
    groundSlider(kind,'launchSpeed','Ground dust launch velocity (m/s)',0,30,'%.2f')
    groundSlider(kind,'gravity','Ground dust gravity',0,10,'%.2f')
    groundSlider(kind,'drag','Ground dust drag',0,15,'%.2f')
    local groundStatus=envTraffic.getHelicopterGroundWashSnapshot()
    for _,h in ipairs(groundStatus.live or {}) do
      im.Text(string.format('Helicopter %s: %d active, dirt %d / dusty dirt %d / sand %d',
        tostring(h.id),h.active or 0,h.kinds.dirt or 0,h.kinds.dust or 0,h.kinds.sand or 0))
    end
    if groundStatus.lastError then im.TextWrapped('Rotor ground FX error: '..tostring(groundStatus.lastError)) end
    im.Separator()
    im.TextUnformatted('Rotor-wash water forensic profile')
    im.TextWrapped('Records water query statuses, river and WaterBlock inventory, helicopter coordinates, altitude gates, rotor power, ring/sphere positions and terrain-mask outcomes. Samples at 5 Hz. Saves alongside the existing JSON profiles.')
    local cap=envTraffic.getHelicopterRotorWashCaptureStatus()
    if im.Button(cap.recording and 'Stop and save rotor-wash profile' or 'Start rotor-wash profile') then
      profilerTab.toggleRotorWashCapture()
    end
    if cap.recording then
      im.Text(string.format('Recording: %.1f s | %d / %d samples',cap.elapsed,cap.samples,cap.maxSamples))
    end
    local captureMessage=profilerTab.getRotorWashCaptureMessage()
    if captureMessage then im.TextWrapped(captureMessage) end
    if cap.lastPath then im.TextWrapped('Last saved: '..cap.lastPath) end
    if cap.lastError then im.TextWrapped('Last error: '..cap.lastError) end
  end
  if catalogSection(helicopterLayout,'flight','Flight Tools & Debug','Contact debug and AI flight test',false) then
    if im.Button(h.debug and 'Hide contact debug' or 'Show contact debug') then
      envTraffic.saHeliSetDebug(not h.debug)
    end
    local p=h.pilot or {}
    if im.Button(p.active and 'Update target: 120m ahead' or 'AI flight test: 120m ahead') then
      envTraffic.saHeliFlyAhead()
    end
    im.SameLine()
    if im.Button('Cancel AI flight##heli') then envTraffic.saHeliCancelAutopilot() end
    im.TextWrapped('With the helicopter camera attached: Space/Left Shift collective up/down; A/D yaw; Left/Right arrows roll; W/S pitch forward/backward. Manual input cancels the flight test; managed AI remains active until Stop AI.')
  end
  if catalogSection(helicopterLayout,'telemetry','Helicopter Physics & Telemetry','Read-only velocity, lift, forces and contacts',false) then
    local p=h.pilot or {}
    im.Text(string.format('Lift pedal %.2f | collective %.3f | control source: %s',
      (h.nativeControls or {}).accelerateBrake or 0,h.collective or 0,p.active and 'AI' or 'keyboard'))
    if p.active then
      im.Text(string.format('AI %s | navigation: %s | commanded %.1f km/h',
        p.arrived and 'HOLDING TARGET' or 'ACTIVE',p.navigation or 'starting',(p.navSpeed or 0)*3.6))
      if p.obstacleDist then im.Text(string.format('Obstacle clearance: %.1f m',p.obstacleDist)) end
    elseif p.arrived then im.TextUnformatted('Last physical AI flight target reached') end
    im.Text(string.format('Status: %s | visual: %s | %.1f km/h | vertical %.2f m/s',
      h.active and 'FLYING/SIMULATING' or 'OFF',tostring(h.visualMode or 'none'),h.speedKmh or 0,h.verticalMps or 0))
    im.Text(string.format('Base mass %.0f kg | turn mass %.1f | drag %.3f (%s)',
      h.mass or 0,h.turnMass or 0,h.baseDrag or 0,tostring(h.baseSource or 'none')))
    im.Text(string.format('Pitch %.1f deg | roll %.1f deg | rotor %.2f | lift %.2f m/s2',
      h.pitchDeg or 0,h.rollDeg or 0,h.rotorRPM or 0,h.liftMps2 or 0))
    im.Text(string.format('Grounded %s | contacts this tick %d | total contacts %d | physics ticks %d | dropped %d',
      h.grounded and 'YES' or 'no',h.contacts or 0,h.collisions or 0,h.ticks or 0,h.droppedTicks or 0))
    if h.visualWarning then im.TextWrapped('Visual: '..tostring(h.visualWarning)) end
    if h.cameraError then im.TextWrapped('Camera: '..tostring(h.cameraError)) end
    if h.error then im.TextWrapped('Helicopter error: '..tostring(h.error)) end
  end
end
function M.renderWaterTuner()
  im.Separator()
  if im.Button((aircraftWaterExpanded and '[-] ' or '[+] ')..'Aircraft Water Handling (GLOBAL)##aircraftWaterToggle') then
    aircraftWaterExpanded=not aircraftWaterExpanded
  end
  if not aircraftWaterExpanded then return end
  im.TextWrapped('Live buoyancy scale for GELua helicopters. 1.00x uses GTA percentSubmerged unchanged; higher values make helicopters float higher. Does not alter their original handling data or affect planes.')
  local cfg=envTraffic.getAircraftWaterTuning()
  helicopterWaterPtr[0]=cfg.helicopterBuoyancyScale
  if im.SliderFloat('Helicopter buoyancy scale##heliWaterScale',helicopterWaterPtr,0.5,3,'%.2fx') then
    local ok,err=envTraffic.setHelicopterBuoyancyScale(helicopterWaterPtr[0])
    aircraftWaterMessage=ok and 'Helicopter buoyancy saved' or tostring(err)
  end
  im.Separator()
  im.TextUnformatted('Seaplane low-speed water resistance')
  im.TextWrapped('Extra horizontal damping while floating, smoothly removed as planing speed is reached. Zero extra damping restores the previous response. High-speed and airborne behaviour is unchanged.')
  seaplaneDragPtr[0]=cfg.seaplaneLowSpeedDrag
  if im.SliderFloat('Extra low-speed damping##seaplaneDrag',seaplaneDragPtr,0,8,'%.2f /s') then
    local ok,err=envTraffic.setAircraftWaterTuning('seaplaneLowSpeedDrag',seaplaneDragPtr[0])
    aircraftWaterMessage=ok and 'Seaplane resistance saved' or tostring(err)
  end
  seaplanePlaningSpeedPtr[0]=cfg.seaplanePlaningSpeedMps*3.6
  if im.SliderFloat('Planing transition speed##seaplanePlaningSpeed',seaplanePlaningSpeedPtr,18,108,'%.1f km/h') then
    local ok,err=envTraffic.setAircraftWaterTuning('seaplanePlaningSpeedMps',seaplanePlaningSpeedPtr[0]/3.6)
    aircraftWaterMessage=ok and 'Seaplane planing speed saved' or tostring(err)
  end
  im.Separator()
  im.TextUnformatted('Surface wave physics (ALL floating bodies)')
  local wave=envTraffic.getWaterWaveSettings()
  if not wave.available then im.TextWrapped('Terra V022 required for wave physics. Flat-water physics remains available.') end
  waveEnabledPtr[0]=wave.enabled
  waveAmplitudePtr[0]=wave.amplitude
  waveSpeedPtr[0]=wave.speed
  local function saveWave(key,value)
    local ok,err=envTraffic.setWaterWaveSetting(key,value)
    aircraftWaterMessage=ok and 'Surface wave settings saved' or tostring(err)
  end
  if im.Checkbox('Surface wave physics##waterWaves',waveEnabledPtr) then saveWave('enabled',waveEnabledPtr[0]) end
  if im.SliderFloat('Wave amplitude##waterWaveAmplitude',waveAmplitudePtr,0,3,'%.2fx') then saveWave('amplitude',waveAmplitudePtr[0]) end
  if im.SliderFloat('Wave speed##waterWaveSpeed',waveSpeedPtr,.25,2,'%.2fx') then saveWave('speed',waveSpeedPtr[0]) end
  im.TextWrapped('Uses authored water displacement waves, not visual ripples. Zero amplitude restores flat water. Unreadable or calm wave fields do not generate artificial waves.')
  if aircraftWaterMessage then im.TextUnformatted(aircraftWaterMessage) end
  local err=envTraffic.getAircraftWaterTuningError()
  if err then im.TextUnformatted('Save error: '..tostring(err)) end
  im.TextWrapped('Ordinary airplanes disable propulsion at 30% submerged volume, recovering below 18%. Ordinary helicopters stop at 75%, recovering below 60%. Amphibious classification uses GTA percentSubmerged < 50.')
end

return M
