local M={}
local im=ui_imgui
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end
local function controlsHelp(short,detail)
  im.TextUnformatted(short..'  [?]')
  if type(im.IsItemHovered)=='function' and type(im.SetTooltip)=='function' and im.IsItemHovered() then
    im.SetTooltip(detail)
  end
end

local spotlightCameraRadiusPtr=im.IntPtr(15)
local spotlightFrustumMarginPtr=im.IntPtr(0)
local skidmarkProjectionPtr=im.FloatPtr(0.12)
local plateBrightness=im.FloatPtr(1)
local plateIntensity=im.IntPtr(90)
local plateRange=im.FloatPtr(0.45)
local plateCone=im.FloatPtr(75)
local plateSpacing=im.FloatPtr(100)
local plateYaw=im.FloatPtr(0)
local platePitch=im.FloatPtr(0)
local plateOffsets={x=im.FloatPtr(0),y=im.FloatPtr(0),z=im.FloatPtr(0)}
local plateOffsetControls={{'x','offsetX','Sideways X'}, {'y','offsetY','Fore/aft Y'}, {'z','offsetZ','Vertical Z'}}
local function renderLicensePlateLights()
  section('Rear license plate spotlights')
  local sp=envTraffic.getSpotlightSnapshot()
  local group=sp.groupControls and sp.groupControls.licensePlate
  local tune=sp.licensePlateTuning
  if not group or not tune then return end
  if sp.settingsError then im.TextWrapped('Settings save failed: '..tostring(sp.settingsError)) end
  im.TextWrapped('Live tuning for both traffic and manual GELua vehicles. '
    ..'Changes are saved in settings/envtraffic/spotlight_tuning.json. '
    ..'Lights still require nighttime and enabled headlights.')
  plateBrightness[0]=tune.brightness
  if im.SliderFloat('Brightness multiplier##plate_tune',plateBrightness,0,5,'%.2f') then
    envTraffic.setLicensePlateSpotlightTuning('brightness',plateBrightness[0])
  end
  plateIntensity[0]=group.intensityCd
  if im.SliderInt('Intensity (cd)##plate_tune',plateIntensity,0,group.intensityMax) then
    envTraffic.setSpotlightGroupIntensity('licensePlate',plateIntensity[0])
  end
  im.Text(string.format('Effective physical output: %.4f cd per light (intensity x brightness)',
    group.effectiveIntensityCd or group.intensityCd*tune.brightness))
  plateRange[0]=group.rangeMeters
  if im.SliderFloat('Beam reach (m)##plate_tune',plateRange,0.1,2,'%.2f') then
    envTraffic.setSpotlightGroupRangeMeters('licensePlate',plateRange[0])
  end
  plateCone[0]=tune.coneAngle
  if im.SliderFloat('Cone width (outer angle, deg)##plate_tune',plateCone,35,170,'%.1f') then
    envTraffic.setLicensePlateSpotlightTuning('coneAngle',plateCone[0])
  end
  plateSpacing[0]=tune.spacingPercent
  if im.SliderFloat('Light separation (% of original)##plate_tune',plateSpacing,0,300,'%.0f%%') then
    envTraffic.setLicensePlateSpotlightTuning('spacingPercent',plateSpacing[0])
  end
  im.TextWrapped('100% = converter spacing; 50% = half the original distance; '
    ..'200% = twice the distance. The two lights remain centered around the plate.')
  im.TextUnformatted('Direction relative to the converter-generated aim')
  plateYaw[0]=tune.yawDegrees
  if im.SliderFloat('Aim left/right (deg)##plate_tune',plateYaw,-90,90,'%.1f') then
    envTraffic.setLicensePlateSpotlightTuning('yawDegrees',plateYaw[0])
  end
  platePitch[0]=tune.pitchDegrees
  if im.SliderFloat('Aim down/up (deg)##plate_tune',platePitch,-90,90,'%.1f') then
    envTraffic.setLicensePlateSpotlightTuning('pitchDegrees',platePitch[0])
  end
  im.TextUnformatted('Light position offsets from the exported anchors (vehicle-local metres)')
  for _,row in ipairs(plateOffsetControls) do
    local ptr=plateOffsets[row[1]]
    ptr[0]=tune[row[2]]
    if im.SliderFloat(row[3]..' (m)##plate_tune',ptr,-0.25,0.25,'%.3f') then
      envTraffic.setLicensePlateSpotlightTuning(row[2],ptr[0])
    end
  end
  if im.Button('Reset rear plate lights to defaults##plate_tune') then
    envTraffic.resetLicensePlateSpotlightTuning()
  end
  im.TextUnformatted('100% spacing, 75 deg outer cone, 0 deg aim and 0 m offsets are the defaults.')
end
local radiusMeters = im.FloatPtr(100.0)
local finalSmoothingMs = im.IntPtr(90)
local stationaryThresholdFtS = im.FloatPtr(1.0)
local radiusInitialized = false
function M.renderPresentationModes(tf)
  local modes=tf.presentationAB or {}
  if im.Button(modes.manualRaw and 'Manual raw physics: ON' or 'Manual raw physics: OFF') then
    envTraffic.saTrafficSetManualRawPhysicsPresentation(not modes.manualRaw)
  end
  im.SameLine()
  if im.Button(modes.workerRaw and 'VLUA raw physics: ON' or 'VLUA raw physics: OFF') then
    envTraffic.saTrafficSetRawPhysicsPresentation(not modes.workerRaw)
  end
  if im.Button(modes.poseOverlay and 'Physics/render overlay: ON' or 'Physics/render overlay: OFF') then
    envTraffic.saTrafficSetPoseComparisonOverlay(not modes.poseOverlay)
  end
  controlsHelp('Presentation A/B switches do not alter collision physics.',
    'Raw manual rendering bypasses extrapolation and final smoothing. Raw VLUA uses the latest completed worker pose. The pose overlay compares cyan authoritative physics against magenta rendering, with a yellow separation line and worker packet age.')
end

function M.renderTrafficMetrics(tf)
  section("Final traffic pose smoothing")
  if im.SliderInt("PM final pose smoothing (ms)",finalSmoothingMs,0,1000) then
    envTraffic.saTrafficSetFinalSmoothingMs(finalSmoothingMs[0])
  end
  im.Text(string.format("Smoothing: %d ms (0 = OFF)   body + wheels + manual car",tf.finalSmoothingMs or 90))
  im.Text(string.format("Input discrepancy >15 cm: %d   >75 cm: %d   resets: %d   peak: %.2fm",
    tf.finalFilterCorrections or 0,tf.finalFilterLargeCorrections or 0,
    tf.finalFilterHardResets or 0,tf.finalFilterMaxErrorMeters or 0))
  if tf.active then
    im.Text(string.format("ACTIVE    cars: %d    solver target: %d Hz    backend: %s",tf.count or 0,tf.physicsHz or 0,(tf.backend=="vlua") and "VLUA" or "GELua"))
    im.Text(string.format("Route source: %s",tf.routeIsRoad and "BeamNG navigation graph" or "fallback straight path"))
    if tf.backend=="vlua" then
      local v=tf.vluaTraffic or {}
      im.Text(string.format("Logical jobs: %d/%d alive    configured: %d    pending: %d",v.reportingAlive or 0,v.target or 0,v.configured or 0,v.pending or 0))
      im.Text(string.format("Physical JBeam workers: %d/%d alive    configured: %d    avg jobs/worker: %.2f",v.physicalAlive or 0,v.physicalTarget or 0,v.physicalConfigured or 0,v.avgJobsPerWorker or 0))
      im.Text(string.format("Job tick: avg %.1f Hz    min %.1f    max %.1f    dropped: %d",v.avgTickHz or 0,v.minTickHz or 0,v.maxTickHz or 0,v.droppedTicks or 0))
      im.Text(string.format("Ground cars: %d GE-world    %d VLUA-ray    %d route fallback    feed: %.0f Hz",v.geGroundWorkers or 0,v.raycastGroundWorkers or 0,v.routePlaneWorkers or 0,v.groundHz or 0))
      im.Text(string.format("Ground batch packets: %d    car samples sent: %d    BeamNG surface-height queries: %d",v.groundPackets or 0,v.groundCarsSent or 0,v.groundQueries or 0))
      im.Text(string.format("Ground misses: center %d    wheel %d  (independent wheel samples @ %.0f Hz)",v.groundCenterMisses or 0,v.groundWheelMisses or 0,v.groundHz or 0))
      im.Text(string.format("Pose batch packets: %d    avg cars/packet: %.2f",v.posePackets or 0,v.avgCarsPerPosePacket or 0))
    end
    im.Text(string.format("Speed: avg %.1f km/h    min %.1f    max %.1f",tf.avgSpeedKmh or 0,tf.minSpeedKmh or 0,tf.maxSpeedKmh or 0))
    im.Text(string.format("Road followers: %d    lead route node: %d/%d",tf.routeFollowers or 0,tf.leadPathIndex or 0,tf.leadPathCount or 0))
    im.Text(string.format("Lead cruise: %.1f km/h    allowed: %.1f km/h",tf.leadCruiseKmh or 0,tf.leadAllowedKmh or 0))
    if tf.leadThreat then im.Text(string.format("Lead threat ID: %s",tostring(tf.leadThreat))) end
    if tf.routeError then im.TextWrapped("Road-graph fallback reason: "..tostring(tf.routeError)) end

  else
    im.TextUnformatted("Traffic fleet is not running.")
  end


end
function M.renderVisualExperiment(tf)
  section('Tiremark projection depth (GELua)')
  local marks=envTraffic.saSkidmarksGetSettings()
  skidmarkProjectionPtr[0]=marks.projectionDepthM
  if im.SliderFloat('Projection depth (m)##skidmark_projection',skidmarkProjectionPtr,0.02,2,'%.2f') then
    local ok,err=envTraffic.saSkidmarksSetSetting('projectionDepthM',skidmarkProjectionPtr[0])
    if not ok then log('E','EnvTrafficUI','Cannot set tiremark projection depth: '..tostring(err)) end
  end
  im.TextWrapped('Changes existing and new projected tiremarks immediately; saved in settings/envtraffic/skidmarks.json. Lower values should reduce intersection with PM body panels, but may lose marks on uneven ground. Default: 0.12 m; previous: 1.50 m.')
  if marks.saveError then im.TextWrapped('Skidmark settings save failed: '..tostring(marks.saveError)) end
  section('VLua spotlight camera culling')
  spotlightCameraRadiusPtr[0]=envTraffic.getVLuaSpotlightCameraRadius()
  if im.SliderInt('Near-camera radius (m)##vlua_spotlight_culling',spotlightCameraRadiusPtr,15,100) then
    local ok,err=envTraffic.setVLuaSpotlightCameraRadius(spotlightCameraRadiusPtr[0])
    if not ok then log('E','EnvTrafficUI','Cannot save VLua spotlight camera radius: '..tostring(err)) end
  end
  local radiusError=envTraffic.getVLuaSpotlightCameraRadiusSaveError()
  if radiusError then im.TextWrapped('Camera radius save failed: '..tostring(radiusError)) end
  spotlightFrustumMarginPtr[0]=envTraffic.getVLuaSpotlightFrustumMargin()
  if im.SliderInt('Frustum edge margin (deg)##vlua_spotlight_culling',spotlightFrustumMarginPtr,0,180) then
    local ok,err=envTraffic.setVLuaSpotlightFrustumMargin(spotlightFrustumMarginPtr[0])
    if not ok then log('E','EnvTrafficUI','Cannot save VLua spotlight frustum margin: '..tostring(err)) end
  end
  local marginError=envTraffic.getVLuaSpotlightFrustumMarginSaveError()
  if marginError then im.TextWrapped('Frustum margin save failed: '..tostring(marginError)) end
  im.TextWrapped('0 deg = exact camera frustum. Higher values permit lights farther beyond its edges, including behind the camera at large angles. At 180 deg, directional frustum culling is disabled. The near-camera radius and separate 100 ft traffic plate-light limit remain unchanged.')
  renderLicensePlateLights()
  section("Presentation renderer experiment")
  local pm=envTraffic.saPMSubmissionStatus()
  im.TextWrapped('Manual diagnostic: envTraffic.rebuildSelectedPMVisuals() in the GE Lua console.')
  im.Text(string.format('Initial PM geometry commits queued: %d',pm.pendingMeshes or 0))

  local mode=tostring(tf.visualExperimentMode or "full")
  im.TextWrapped("STRICT HYBRID: 1 bare-chassis PM, front-wheel PMs, rear axle PM and native component StaticShape, plus pre-created intact/damaged closure PM and attached-light states. Unconverted models are rejected.")
  im.Text(string.format("Current mode: %s    traffic visual objects: %d    objects/car: %d",mode,tf.visualObjectCount or 0,tf.visualObjectsPerCar or 0))
  im.Text(string.format("Fleet full warmup (detail, native, intact/damaged closure PM + lamps): %s / %s  |  cars: %d  objects: %d  frames: %d",
    tostring(tf.fleetWarmupState or 'idle'),tostring(tf.fleetWarmupPhase or 'none'),tf.fleetWarmupCars or 0,
    tf.fleetWarmupObjects or 0,tf.fleetWarmupFrames or 0))
  im.Text(string.format('Ambient closure precreation: %d / %d ready  |  PM objects: %d  |  creation CPU: %.1f ms',
    tf.ambientClosureReady or 0,tf.ambientClosurePrepared or 0,
    tf.ambientClosureObjects or 0,tf.ambientClosurePreparationMs or 0))
  local impactStats=envTraffic.saTrafficGetAmbientDamageSnapshot()
  if impactStats then
    im.Text(string.format('Damage contacts: external %d | ambient pair %d | wall/floor %d | rejected %d',
      impactStats.directContacts or 0,impactStats.ambientPairContacts or 0,
      impactStats.worldContacts or 0,impactStats.rejected or 0))
    im.Text(string.format('Damage sensor matches %d | switches %d | pop releases %d (active fleet)',
      impactStats.sensorMatches or 0,impactStats.damageSwitches or 0,impactStats.popReleases or 0))
  end
  im.Text(string.format("Rendered geometry/car: %d triangles    hidden: %s    transforms active: %s",
    tf.visualRenderedTrianglesPerCar or 0,tostring((not not tf.visualObjectsHidden)),tostring((not not tf.visualTransformsActive))))
  im.Text(string.format("100 m wheel detail: %d cars active / %d hidden    wheel PMs transformed: %d / hidden: %d",
    tf.wheelDetailActiveCars or 0,tf.wheelDetailHiddenCars or 0,
    tf.wheelDetailActiveWheelObjects or 0,tf.wheelDetailHiddenWheelObjects or 0))

  im.Text(string.format("Distance LOD: near %d Hz / far %d Hz AI + physics",
    tf.nearPhysicsHz or 30,tf.farPhysicsHz or 20))
  im.Text(string.format("Visible PM body: 100-500m <=%d Hz, >=500m <=%d Hz; <=100m uncapped unless stationary",
    tf.farPresentationHz or 25,tf.midPresentationHz or 10))
  im.Text(string.format("PM rate tiers: 25Hz %d cars / 10Hz %d (includes off-frustum cars)",
    tf.presentation25HzCars or 0,tf.presentation10HzCars or 0))
  im.Text(string.format("Cars >100m: physics %d, presentation %d (visible %d / off-frustum frozen %d)",
    tf.farSimulationCars or 0,tf.farPresentationCars or 0,tf.farVisibleCars or 0,tf.frozenPresentationCars or 0))
  im.Text(string.format("PM setPosRot calls (cumulative): body %d / wheels %d; avoided body %d / wheels %d",
    tf.bodySetPosRotCalls or 0,tf.wheelSetPosRotCalls or 0,tf.skippedBodySetPosRot or 0,tf.skippedWheelSetPosRot or 0))
  im.Text(string.format("Skipped unchanged pose: body %d / wheels %d (additional to distance/frustum skips)",
    tf.skippedBodySetPosRotUnchanged or 0,tf.skippedWheelSetPosRotUnchanged or 0))
  im.Text(string.format("Pose tolerance: %.1f mm, %.3f degrees  |  Gate: %s",
    (tf.transformPositionEpsilonMeters or 0)*1000,tf.transformRotationEpsilonDegrees or 0,
    tf.transformGateEnabled==false and "OFF" or "ON"))
  if im.Button(tf.transformGateEnabled==false and "Enable unchanged-pose gate" or "Disable unchanged-pose gate (A/B test)") then
    envTraffic.saTrafficSetTransformGateEnabled(tf.transformGateEnabled==false)
  end
  im.TextWrapped("Final PM pose smoothing is shared by traffic bodies, wheels and the manual car. Zero is OFF. It operates only on the pose sent to the renderer, never the physics solver.")
  if im.SliderInt("Final pose smoothing (ms)",finalSmoothingMs,0,1000) then
    envTraffic.saTrafficSetFinalSmoothingMs(finalSmoothingMs[0])
  end
  im.Text(string.format("Final-pose filter: %d ms  |  corrections %d (>0.15m)  large %d (>0.75m)  resets %d  max input error %.2fm",
    tf.finalSmoothingMs or 90,tf.finalFilterCorrections or 0,tf.finalFilterLargeCorrections or 0,
    tf.finalFilterHardResets or 0,tf.finalFilterMaxErrorMeters or 0))
  im.TextWrapped("Distant off-frustum traffic stays frozen while hidden and catches up on re-entry. The manual car follows the same final smoothing setting.")
  im.Text(string.format("Hybrid native-component cars: %d  (five scene objects each)", tf.hybridActiveCars or 0))
  if im.Button(mode=="hybrid" and "HYBRID: ACTIVE" or "Hybrid: 1 PM chassis + 2 PM front + 1 PM rear pair + 1 StaticShape") then
    envTraffic.saTrafficSetVisualExperimentMode('hybrid')
  end
  im.SameLine()
  if im.Button(mode=="simulation" and "SIM ONLY: ACTIVE" or "Simulation only: remove visual objects") then
    envTraffic.saTrafficSetVisualExperimentMode('simulation')
  end
  im.TextWrapped("Only HYBRID or SIM ONLY are enabled. This test deliberately does not fall back to the old ProceduralMesh hierarchy.")

  section("Stationary presentation throttle")
  im.TextWrapped("Vehicles within 25 m of the camera bypass the ordinary presentation-rate limits and can present each render frame. The 2-second displayed-zero-speed freeze (0 Hz) still applies everywhere, and pausing the simulation always forces 0 Hz at any speed. Outside 25 m, the existing stationary 5/10/15 Hz and distance-based caps are unchanged.")
  local stationaryOn=tf.stationaryPresentationEnabled~=false
  if im.Button(stationaryOn and "[X] Enable stationary presentation throttle" or "[ ] Enable stationary presentation throttle") then
    envTraffic.saTrafficSetStationaryPresentationEnabled(not stationaryOn)
  end
  local currentFt=tonumber(tf.stationaryPresentationThresholdFtS)
    or (tonumber(tf.stationaryPresentationThresholdCmS) or 30.48)/30.48
  stationaryThresholdFtS[0]=currentFt
  if im.SliderFloat("Stationary speed threshold (ft/s)",stationaryThresholdFtS,1.0,8.0,"%.1f") then
    local ft=math.max(1.0,math.min(8.0,math.floor(stationaryThresholdFtS[0]*2+0.5)*0.5))
    if math.abs(ft-currentFt)>0.001 then
      envTraffic.saTrafficSetStationaryPresentationThresholdFtS(ft)
    end
  end
  im.Text(string.format("Threshold: %.1f ft/s = %.2f cm/s (0.5 ft/s increments)",
    currentFt,currentFt*30.48))
  local hz=tonumber(tf.stationaryPresentationHz) or 10
  im.TextUnformatted("Presentation rate for nonzero speeds below threshold:")
  if im.Button(hz==5 and "[X] 5 Hz" or "[ ] 5 Hz") then envTraffic.saTrafficSetStationaryPresentationHz(5) end
  im.SameLine()
  if im.Button(hz==10 and "[X] 10 Hz" or "[ ] 10 Hz") then envTraffic.saTrafficSetStationaryPresentationHz(10) end
  im.SameLine()
  if im.Button(hz==15 and "[X] 15 Hz" or "[ ] 15 Hz") then envTraffic.saTrafficSetStationaryPresentationHz(15) end
  im.Text(string.format("Within camera presentation exemption (25 m): %d vehicles",
    tf.cameraPresentationUncappedCars or 0))
  im.Text(string.format("Stationary eligible: %d  active this frame: %d  entered: %d  limited updates: %d",
    tf.stationaryPresentationEligibleCars or 0,tf.stationaryPresentationActiveCars or 0,
    tf.stationaryPresentationEntries or 0,tf.stationaryPresentationLimitedUpdates or 0))
  im.Text(string.format("Skipped complete pose updates: %d  exited on speed: %d  responsive lamp changes: %d",
    tf.stationaryPresentationSkips or 0,tf.stationaryPresentationSpeedWakes or 0,
    tf.stationaryPresentationLampRefreshes or 0))
  im.Text(string.format("0 Hz frozen now: %d  entries: %d  skipped poses: %d  resumed on speed: %d",
    tf.zeroPresentationCars or 0,tf.zeroPresentationEntries or 0,
    tf.zeroPresentationSkips or 0,tf.zeroPresentationSpeedExits or 0))
  im.TextWrapped("Displayed 0.0 ft/s means less than 0.05 ft/s. After 2 continuous unpaused seconds, the last pose is held at 0 Hz until movement resumes. Zero-speed freeze does not require the optional stationary throttle. Global simulation pause holds normal geometry at 0 Hz. Camera-frustum entry publishes one frozen pose and far-frustum exit hides the mesh once, without advancing simulation or normal timers.")
  im.TextWrapped("Profiler export: traffic.saFleet.stationaryPresentation* counters, including stationaryPresentationThresholdFtS, and sampled GELua gate timings. The profiler resets after actual setting changes for clean A/B captures.")
end

function M.renderRadiusVisual(rd)
  section("Radius visual")
  rd=rd or {}
  local mode=tostring(rd.mode or "off")
  local shape=tostring(rd.shape or "sphere")
  im.TextWrapped("3D debug radius volumes around the live camera and/or the current BeamNG player vehicle. They stay available even when normal traffic debug drawing is hidden.")

  if im.Button(mode=="off" and "OFF: ACTIVE" or "Off") then envTraffic.radiusDebugSetMode('off') end
  im.SameLine()
  if im.Button(mode=="camera" and "CAMERA: ACTIVE" or "Camera only") then envTraffic.radiusDebugSetMode('camera') end
  im.SameLine()
  if im.Button(mode=="player" and "PLAYER: ACTIVE" or "Player car only") then envTraffic.radiusDebugSetMode('player') end
  im.SameLine()
  if im.Button(mode=="both" and "BOTH: ACTIVE" or "Both") then envTraffic.radiusDebugSetMode('both') end

  section("Volume shape")
  if im.Button(shape=="sphere" and "SPHERE: ACTIVE" or "Sphere") then envTraffic.radiusDebugSetShape('sphere') end
  im.SameLine()
  if im.Button(shape=="cylinder" and "CYLINDER STACK: ACTIVE" or "Cylinder stack") then envTraffic.radiusDebugSetShape('cylinder') end

  if not radiusInitialized then
    radiusMeters[0]=tonumber(rd.radiusMeters) or radiusMeters[0]
    radiusInitialized=true
  end
  if im.InputFloat("Radius (meters)",radiusMeters,1.0,10.0,"%.3f") then
    envTraffic.radiusDebugSetRadius(radiusMeters[0])
  end
  im.TextUnformatted("No maximum clamp. The entered value is the actual world-space radius.")
  im.TextWrapped("Sphere draws a translucent 3D volume. Cylinder stack draws 11 horizontal hoops from -radius to +radius vertically, all using the entered horizontal radius.")
  im.TextUnformatted("Camera volume: cyan    Player-car volume: orange")
  if im.Button(rd.forwardArrow and 'Forward spawn arrow: ON' or 'Forward spawn arrow: OFF') then
    envTraffic.radiusDebugSetForwardArrow(not rd.forwardArrow)
  end
  im.Text(string.format('Yellow arrow: %.0f m minimum | Cyan outer marker: %.0f m population limit',
    rd.forwardArrowMinimum or 100,rd.forwardArrowMaximum or 500))
  im.TextWrapped('Yellow marks the fixed minimum forward spawn distance. The cyan marker shows the maximum permitted population radius. Both move with their respective controls. The minimum also excludes camera-visible new spawns at any player speed; forward placements additionally obey it above 40 km/h.')
  im.TextWrapped("Traffic wheel-detail activation is currently fixed at 100 m from the camera (player-car fallback). Wheel PMs outside it remain allocated but hidden and receive zero transforms.")
  im.Text(string.format("Camera position available: %s    player vehicle available: %s",rd.cameraAvailable and "yes" or "no",rd.playerAvailable and "yes" or "no"))
end

return M
