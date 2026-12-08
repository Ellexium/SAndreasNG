local M={}
local im=ui_imgui
local collisionAudioTab=require('envTraffic/ui/audioTab')
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

local emergencyConeAngle=im.IntPtr(120)
local emergencyOriginOffset=im.FloatPtr(0)
local manualClosurePointers={}
for _,id in ipairs({'door_lf','door_rf','door_lr','door_rr','bonnet','boot'}) do manualClosurePointers[id]=im.FloatPtr(0) end
local lastClosureError=nil
function M.renderControls(b)
  local carName=b.vehicleModel or 'none' 
  if b.vehiclePath then im.TextUnformatted("Selected: "..carName.." / "..tostring(b.vehicleName or 'default')) end
  im.Text(string.format("Car: %s    %.1f km/h    gear %d",
    b.active and "ACTIVE" or "not spawned", b.speedKmh or 0, b.gear or 0))
  local steerToFlip=envTraffic.getSteerToFlipOverVehicle()
  if im.Button((steerToFlip and '[X] ' or '[ ] ')..'Steer to Flip Over Vehicle') then
    local ok,why=envTraffic.setSteerToFlipOverVehicle(not steerToFlip)
    if not ok then log('E','EnvTrafficUI','Steer to Flip settings: '..tostring(why)) end
  end
  im.TextUnformatted('Optional GELua car steering rollover recovery; disabled by default and saved.')
  if im.Button("Spawn another GELua car") then envTraffic.saBrickSpawn() end
  im.SameLine()
  if im.Button("Reset manual car") then envTraffic.saBrickReset() end
  im.SameLine()
  if im.Button("Put on wheels") then envTraffic.saBrickPutOnWheels() end
  im.SameLine()
  if im.Button("Delete manual car") then envTraffic.saBrickDelete() end
  if im.Button(b.cameraEnabled and "Detach" or "Attach") then
    envTraffic.saBrickSetCameraEnabled(not b.cameraEnabled)
  end
  im.SameLine()
  if im.Button(b.debug and "Hide SA probes" or "Show SA probes") then envTraffic.saBrickToggleDebug() end
  collisionAudioTab.renderCarEngineTransition()
  local cap=b.collisionCapture or {}
  im.SameLine()
  if cap.saving then
    im.TextUnformatted('Finishing capture...')
  elseif cap.active then
    if im.Button('Stop & Save Capture##saCollisionCapture') then
      local ok,reason=envTraffic.saBrickCaptureStop()
      if not ok then log('E','EnvTrafficUI','Collision capture: '..tostring(reason)) end
    end
  elseif b.active then
    if im.Button('Start Collision Capture##saCollisionCapture') then
      local ok,reason=envTraffic.saBrickCaptureStart()
      if not ok then log('E','EnvTrafficUI','Collision capture: '..tostring(reason)) end
    end
  end
  if cap.active or cap.saving then
    im.Text(string.format('Collision trace: %d frames / %d worker contacts / %d events',
      cap.frames or 0,cap.contacts or 0,cap.events or 0))
  elseif cap.path then
    im.TextWrapped('Last collision capture: '..tostring(cap.path))
  end
  if cap.error then im.TextWrapped('Collision capture error: '..tostring(cap.error)) end
  if im.Button(b.headlightsOn and "Headlights: ON" or "Headlights: OFF") then
    envTraffic.saBrickSetHeadlights(not b.headlightsOn)
  end
  im.SameLine()
  local leftOn=b.indicator=='left' or b.indicator=='hazards'
  local rightOn=b.indicator=='right' or b.indicator=='hazards'
  if im.Button(leftOn and "[X] Left indicator" or "[ ] Left indicator") then
    envTraffic.saBrickSetIndicator('left')
  end
  im.SameLine()
  if im.Button(rightOn and "[X] Right indicator" or "[ ] Right indicator") then
    envTraffic.saBrickSetIndicator('right')
  end
  im.SameLine()
  if im.Button(b.foglightsOn and "[X] Fog lights" or "[ ] Fog lights") then
    envTraffic.saBrickSetFoglights(not b.foglightsOn)
  end
  im.SameLine()
  local hornStatus=envTraffic.saCustomSfxSnapshot and envTraffic.saCustomSfxSnapshot() or {}
  if im.Button(hornStatus.hornOn and '[X] Horn##manualSfx' or '[ ] Horn##manualSfx') then
    envTraffic.saBrickHonk()
  end
  im.SameLine()
  if im.Button(b.emergencyLightsOn and "[X] Emergency Lights" or "[ ] Emergency Lights") then
    if b.emergencyLightsAvailable then
      envTraffic.saBrickSetEmergencyLights(not b.emergencyLightsOn)
    end
  end
  local customStatus=envTraffic.saCustomSfxSnapshot and envTraffic.saCustomSfxSnapshot() or {}
  if im.Button(customStatus.sirenOn and '[X] Emergency Sound' or '[ ] Emergency Sound') then
    envTraffic.saBrickToggleEmergencySound()
  end
  im.SameLine()
  if im.Button('Switch Siren Tone##manualSfx') then envTraffic.saBrickChangeEmergencyTone() end
  im.SameLine()
  if im.Button((b.emergencyLightMode=='pointlight' and 'Light type: PointLight' or 'Light type: SpotLight')..'##emlType') then
    local nextMode=b.emergencyLightMode=='pointlight' and 'spotlight' or 'pointlight'
    local ok,err=envTraffic.saBrickSetEmergencyLightMode(nextMode)
    if not ok then log('W','EnvTrafficUI','EML type: '..tostring(err)) end
  end
  emergencyConeAngle[0]=b.emergencyLightConeAngle or 120
  if im.SliderInt('Emergency spotlight outer cone (degrees)##emlCone',emergencyConeAngle,30,360) then
    local ok,err=envTraffic.saBrickSetEmergencyLightConeAngle(emergencyConeAngle[0])
    if not ok then log('W','EnvTrafficUI','EML cone: '..tostring(err)) end
  end
  emergencyOriginOffset[0]=b.emergencyLightOriginOffset or 0
  if im.SliderFloat('Emergency light origin offset (m)##emlOffset',emergencyOriginOffset,-5,5,'%.2f') then
    local ok,err=envTraffic.saBrickSetEmergencyLightOriginOffset(emergencyOriginOffset[0])
    if not ok then log('W','EnvTrafficUI','EML origin: '..tostring(err)) end
  end
  im.TextUnformatted('Negative = inward, positive = outward along the lamp direction; 0 = original placement.')
  if emergencyConeAngle[0]>180 and b.emergencyLightMode~='pointlight' then
    im.TextUnformatted('Experimental cone >180 degrees: actual engine coverage is unverified.')
  end
  if b.indicator=='hazards' then im.TextUnformatted('Hazard lights: ON (both indicators)') end
  if b.active and not b.emergencyLightsAvailable then
    im.TextWrapped('Emergency lights unavailable: '..tostring(b.emergencyLightsError or 'This vehicle has no compatible siren.json'))
  elseif b.emergencyLightsAvailable then
    im.Text(string.format('Emergency light channels: %d usable / %d configured (ImVehFt EML visual channels)',b.emergencyLightsChannels or 0,b.emergencyLightsTotal or 0))
    im.Text(string.format('Spotlight directions: %d/%d authored; others use position-based fallback',
      b.emergencySpotlightAuthoredDirections or 0,b.emergencySpotlightPositionedEmitters or 0))
  end
  im.TextUnformatted("Drive: O accelerate   L brake/reverse   K left   ; right   . handbrake")
  if b.active then
    im.Text(string.format("Brake: %s   Reverse: %s   Native lamp materials: %d",
      b.lampBraking and "ON" or "off",b.lampReversing and "ON" or "off",b.glowMaterialCount or 0))
  end
  if b.cameraError then im.TextWrapped('Camera error: '..tostring(b.cameraError)) end
  if b.lastError then im.TextWrapped('Manual car error: '..tostring(b.lastError)) end
end

function M.renderDamage(b)
  b=b or {}
  -- Manual PM damage experiment, no collision hook in V189.
  local damage=b.damage or {}
  if damage.available then
    im.Text(string.format('Mode: %s    Damaged: %d    PMs: %d',
      damage.mode or 'full',damage.damagedCount or 0,damage.meshObjects or 0))
    im.Text(string.format('Mode swaps: %d    Visibility toggles: %d    Transform writes: %d',
      damage.swaps or 0,damage.visibilityChanges or 0,damage.transformWrites or 0))
    im.Text(string.format('First-frustum warm-up: %s    Passes: %d    PMs primed: %d',
      damage.warmup or 'disabled',damage.warmupFrames or 0,damage.warmupPMs or 0))
    im.TextUnformatted('Near detail <= 95 m; return to full body > 110 m')
    im.TextWrapped('Damage state survives distance LOD. Reset/respawn restores intact body. No mesh or material rebuild on toggle.')
    if (damage.skippedCount or 0)>0 then
      im.TextWrapped('Unavailable damage groups (intact geometry retained): '..table.concat(damage.skipped or {},'; '))
    end
    if im.Button('Restore all panels') then envTraffic.saBrickClearDamage() end
    for _,part in ipairs(damage.parts or {}) do
      if im.Button((part.damaged and '[DAM] ' or '[ OK ] ')..(part.label or part.id)..'##damage_'..part.id) then
        envTraffic.saBrickSetDamagePart(part.id,not part.damaged)
      end
    end
  else
    im.TextWrapped('Damage preview unavailable: '..tostring(damage.reason or 'No converted damage meshes'))
  end
  local impact=b.damageImpacts or {}
  im.TextUnformatted(string.format('Impact contacts %d | matched %d | damaged %d | popped %d',
    impact.events or 0,impact.matched or 0,impact.damageChanges or 0,impact.popReleases or 0))
  if impact.lastPart then
    im.TextUnformatted(string.format('Last hit: %s  %.0f N*s  %.1f m/s (%s)',
      tostring(impact.lastPart),impact.lastImpulseNs or 0,impact.lastSpeedMps or 0,
      tostring(impact.lastReason or '-')))
  end
  local sensors=b.damageSensors or {}
  if im.Button(sensors.enabled and '[X] Draw damage hulls' or '[ ] Draw damage hulls') then
    local ok,err=envTraffic.saBrickSetDamageSensorDebug(not sensors.enabled)
    if not ok then lastClosureError=tostring(err) else lastClosureError=nil end
  end
  im.SameLine()
  im.TextUnformatted(string.format('%d parts / %d convex pieces',sensors.count or 0,sensors.hullCount or 0))
  if im.Button(sensors.showBounds and '[X] Show broadphase boxes' or '[ ] Show broadphase boxes') then
    envTraffic.saBrickSetDamageSensorBounds(not sensors.showBounds)
  end
  if sensors.error then im.TextWrapped('Sensors: '..tostring(sensors.error)) end
end

function M.renderClosures(b)
  b=b or {}
  im.Separator()
  im.TextUnformatted('Swinging closures (ProceduralMesh)')
  im.TextWrapped('Release a panel to swing continuously, or set an angle with its slider. The native body remains one StaticShape.')
  local closures=b.closureHinges or b.doorHinges or {}
  if #closures==0 then im.TextUnformatted('No exported closure hinges on this car.') end
  for _,door in ipairs(closures) do
    local value=manualClosurePointers[door.id]
    if value then
      value[0]=door.angle or 0
      if door.detached then
        im.TextUnformatted(door.id..' [detached, registered physics debris]')
      elseif door.error then
        im.TextWrapped(door.id..' hinge error: '..tostring(door.error))
      elseif im.SliderFloat(door.id..' ['..(door.motionType or 'standard')..'] (degrees)##manual_hinge_'..door.id,value,0,door.maxAngle or 75,'%.1f') then
        local ok,err=envTraffic.saBrickSetClosureAngle(door.id,value[0])
        if not ok then lastClosureError=tostring(err) else lastClosureError=nil end
      end
      if not door.detached and not door.error then
        im.SameLine()
        if im.Button('Detach##manual_closure_detach_'..door.id) then
          local ok,err=envTraffic.saBrickDetachClosure(door.id)
          if not ok then lastClosureError=tostring(err) else lastClosureError=nil end
        end
      end
    end
  end
  if #closures>0 then
    if im.Button('Open all closures') then
      for _,door in ipairs(closures) do
        local ok,err=envTraffic.saBrickSetClosureAngle(door.id,door.maxAngle or 75)
        if not ok then lastClosureError=tostring(err) end
      end
    end
    im.SameLine()
    if im.Button('Close all closures') then
      for _,door in ipairs(closures) do
        local ok,err=envTraffic.saBrickSetClosureAngle(door.id,0)
        if not ok then lastClosureError=tostring(err) end
      end
    end
    im.SameLine()
    if im.Button('Pop open / swing') then
      local ok,err=envTraffic.saBrickReleaseClosures()
      if not ok then lastClosureError=tostring(err) else lastClosureError=nil end
    end
    local renderInfo=b.closureRendering or {}
    im.TextUnformatted(string.format('Closure PM transform writes: %d (lamps: %d)',
      renderInfo.transformWrites or 0,renderInfo.lampTransformWrites or 0))
    if renderInfo.error then im.TextWrapped('Closure renderer: '..tostring(renderInfo.error)) end
    if (b.closureSwingingCount or 0)>0 then
      im.TextUnformatted(string.format('%d released hinges (%d sleeping). Motion, slopes and airflow move them; sliders relatch.',b.closureSwingingCount,b.closureSleepingCount or 0))
    end
  end
  local panels=b.closureBreakables or {}
  if #panels>0 then
    im.Separator()
    im.TextUnformatted('Detachable fixed panels (bumpers / fenders / body trim)')
    for _,part in ipairs(panels) do
      if part.detached then
        im.TextUnformatted(part.id..' [detached, registered physics debris]')
      elseif im.Button('Detach '..part.id..'##manual_panel_detach_'..part.id) then
        local ok,err=envTraffic.saBrickDetachClosure(part.id)
        if not ok then lastClosureError=tostring(err) else lastClosureError=nil end
      end
    end
  end
  -- Deterministic GTA bouncing-panel preview next to the closure buttons.
  local bumperCount=0
  for _,part in ipairs(panels) do
    if not part.detached and (part.id:lower():find('bump_front',1,true)==1
        or part.id:lower():find('bump_rear',1,true)==1
        or part.id:lower():find('bumper',1,true)) then
      if bumperCount==0 then im.TextUnformatted('Bouncing bumpers (GTA SA spring)') end
      if bumperCount>0 then im.SameLine() end
      if im.Button('Damage + shake '..part.id..'##manual_bumper_bounce_'..part.id) then
        local ok,err=envTraffic.saBrickDamageShakeBumper(part.id)
        if not ok then lastClosureError=tostring(err) else lastClosureError=nil end
      end
      bumperCount=bumperCount+1
    end
  end
  if lastClosureError then im.TextWrapped('Closure: '..lastClosureError) end
end
function M.renderMetrics(b)
  if not b.active then
    im.TextUnformatted("Manual SA car is not spawned.")
    return
  end

  im.Text(string.format("Profile: %s%s",tostring(b.profile or "?"),b.synthetic and " (synthetic test sedan)" or ""))
  im.Text(string.format("Mass: %.0f kg    drive: %s",b.mass or 0,tostring(b.driveType or "-")))
  im.Text(string.format("Speed: %.1f km/h    gear: %d    solver: %d Hz",b.speedKmh or 0,b.gear or 0,b.physicsHz or 0))
  im.Text(string.format("Wheel contacts: %d/4    effective steer: %.1f deg",b.contacts or 0,b.steerDegrees or 0))
  im.Text(string.format("Ticks: %d    dropped catch-up ticks: %d",b.ticks or 0,b.droppedTicks or 0))

  section("Visual / prediction")
  im.Text(string.format("Visual: %s    triangles: %d    submeshes: %d    DAE parts: %d",tostring(b.visualMode or "?"),b.visualTriangles or 0,b.visualSubmeshes or 0,b.visualParts or 0))
  im.Text(string.format("Wheel PMs: %d    radius: %.3fm",b.wheelVisuals or 0,b.wheelRadius or 0))
  im.Text(string.format("Render prediction: %s    sub-tick look-ahead: %.1f ms",b.renderPrediction and "ON" or "OFF",b.renderAheadMs or 0))
  im.Text(string.format("Wheel visual suspension: %s",b.wheelVisualLocalSuspension and "chassis-relative" or "other"))
  if b.visualError then im.TextWrapped("Manual car visual error: "..tostring(b.visualError)) end
end



-- V188.16: read-only map graph inspector; never alters lane rules or AI.


-- V224 A/B alternative: all settings are isolated from standard traffic.
-- Starting this mode replaces the active fleet; it does not create a second manager.

return M
