local function makeInstance(instanceId)
local geluaPose=require('envTraffic/manual/geluaPose')
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error("GELua instance ID must be nonnegative") end
  local instanceSuffix=instanceId==0 and "" or "_"..tostring(instanceId)

local M = {}
local core = require("envTraffic/physics/geRuntime")
local staticWorldCOL=require("envTraffic/physics/staticWorldCOL")
local waterProbe=require("envTraffic/manual/waterProbe")
local waterBuoyancy=require("envTraffic/physics/waterBuoyancy")
local rolloverSettings=require("envTraffic/config/rolloverSettings")
local stableRest=require("envTraffic/physics/stableRest")
local waterEffects=require("envTraffic/presentation/waterVehicleEffects")
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local manualCarGround=require("envTraffic/manual/manualCarGround")
local hybridNative = require("envTraffic/presentation/hybridNative")
local dffDummyDebug=require("envTraffic/presentation/dffDummyDebug")
local collisionSfx=require("envTraffic/audio/collisionSfx")
local skidSfx=require("envTraffic/audio/skidSfx")
local terrainSfx=require("envTraffic/audio/terrainSfx")
local scrapeSfx=require("envTraffic/audio/scrapeSfx")
local customSfx=require("envTraffic/audio/customVehicleSfx")
local skidmarks=require("envTraffic/presentation/skidmarks")
local tireSmoke=require("envTraffic/presentation/tireSmoke")
local surfaceDust=require("envTraffic/presentation/surfaceDust")
local tankTurret=require("envTraffic/presentation/tankTurret")
local manualCarScene=require("envTraffic/manual/manualCarScene")
local manualCarPresentation=require("envTraffic/manual/manualCarPresentation")
local carMaterials=require("envTraffic/manual/carMaterials")
local manualCarLighting=require("envTraffic/manual/manualCarLighting")
local carCamera=require("envTraffic/manual/carCamera")
local collisionTransport=require("envTraffic/manual/carCollisionBridge")
local catalog = require("envTraffic/catalog/catalog")
local handlingId=require("envTraffic/manual/handlingId")
local V = core.V
local finalPresentationFilter = require("envTraffic/presentation/finalFilter")
local manualProfiler=require("envTraffic/diagnostics/profiler")
local poseTrace = require("envTraffic/diagnostics/poseTrace")
local manualPhysicsStages={'controls','gravity','air','suspension','tires','world','groundPre','groundPacket','stabilization','integrate'}
local manualCapture=require("envTraffic/diagnostics/manualCollisionCapture")
local worldCapture=require("envTraffic/diagnostics/worldCollisionCapture")
local terrainHoleProbe=require("envTraffic/diagnostics/terrainHoleProbe")
local function onManualWorldTrace(phase,data)
  worldCapture.record('GE',phase,data)
  if phase=='world_probe' and data and data.hit then
    local crosscheck=terrainHoleProbe.crosscheckWorldHit(data)
    if crosscheck then worldCapture.record('GE','terrain_world_hit_crosscheck',crosscheck) end
  end
end
local manualPresentationOwner = {}
local rawPhysicsPresentation=false -- opt-in A/B: no extrapolation or smoothing
local poseDebugActive=false
local poseCompareDebug=require("envTraffic/presentation/poseCompareDebug")
local atlasSweepBridge=require("envTraffic/bridge/workerBridge")
local manualCarCOLDebug=require("envTraffic/manual/manualCarCOLDebug")

local TAG = "EnvTrafficSACar"
local PHYSICS_HZ = 30
local PHYSICS_DT = 1 / PHYSICS_HZ
local GTA_DT = 50 / 30
local MAX_STEPS_PER_FRAME = 5

-- Before a descriptor resolves there is no simulated chassis, wheel or mass.
local dynamicBody={id=-100000-instanceId,manual=true,chassisShape=nil,state=nil}
local chassisData=nil
local chosenVehiclePath=nil -- catalog descriptor path; nil chooses first valid catalog vehicle
local chosenVehicleModel=nil
local chosenVehicleName=nil
local activeVehicle=nil -- fully resolved catalog definition for this spawn
local activeModel=nil
local activeDae=nil
local activeVariantId=nil
local activeVariantIndex=nil
local activeExtras=nil
local paintColors,paintFinish=nil,nil
local selectedPaintJob=nil
local activeVisualOffset=nil
local wheelRadii=nil
local dualRearMarkOffsets=nil
local dummyDebugCar={vehicleDef=nil}

local SPAWN_CLEARANCE = 0.83

local visual = nil
local manualHybridCar=nil
local totalTicks=0
local damageClosures=require('envTraffic/manual/manualCarDamageClosures').new(instanceId,
  function() return totalTicks end)
M._carSmoke=damageClosures.smoke
local presentation=manualCarPresentation.new(damageClosures.swing,damageClosures.renderer,damageClosures.held)
local scene=manualCarScene.new(instanceSuffix)
local plate=require('envTraffic/presentation/carLicensePlates').new(instanceId)
local upgradeVisuals=require('envTraffic/manual/carUpgrades').new(instanceId,scene,presentation.setObjectBasis,plate,
  function(rgb,darkness) return M.applyGlassTintSelection(rgb,darkness) end)
local wheelUpgrades=require('envTraffic/manual/carWheelUpgrades').new(instanceId,scene,presentation,plate)
damageClosures.bindUpgrades(upgradeVisuals)
M._trafficDebugCar={
  id=-3000000-instanceId,_debugManualCar=true,_debugEntityId=instanceId,
  manualControlled=true,ai={workerStatus='MANUAL GELUA CAR'}
}
local visualError = nil
local visualTriangles = 0
local visualSubmeshes = 0
local visualParts = 0
local materialsOwner=carMaterials.new(instanceId,plate)
local visualBuilder=require("envTraffic/manual/manualCarVisualBuilder").new(scene,materialsOwner,instanceSuffix,
  function(car) manualHybridCar=car;damageClosures.bindCar(car) end,plate)
damageClosures.bindPresentation(presentation,scene,visualBuilder)
local lighting=manualCarLighting.new(instanceId,materialsOwner)
M.prepareCarSmokeGeometry=damageClosures.prepareCarSmokeGeometry
M.setCarSmokeActive=damageClosures.setCarSmokeActive
M.getCarSmokePlacement=damageClosures.getCarSmokePlacement
M.onTankProjectileImpact=damageClosures.onTankProjectileImpact
M.onExplosionDamage=damageClosures.onExplosionDamage
M.setClosureAngle=damageClosures.setClosureAngle
M.detachClosure=damageClosures.detachClosure
M.getGrabFragmentOwner=damageClosures.getGrabFragmentOwner
M.releaseClosures=damageClosures.releaseClosures
M.setDamagePart=damageClosures.setDamagePart
M.damageAndShakeBumper=damageClosures.damageAndShakeBumper
M.clearDamage=damageClosures.clearDamage
M.closeAllClosuresForRepair=damageClosures.closeAllClosuresForRepair
M.setDamageSensorBounds=damageClosures.setDamageSensorBounds
M.setDamageSensorDebug=damageClosures.setDamageSensorDebug
M.setDoorAngle=M.setClosureAngle

local state = nil
M.disabled=false
M.ignitionEnabled=true
M.engineStartRemaining=0
M.engineStopRemaining=0
M.engineStopDuration=0
M.engineStopRPM=0
M.lastEngineAudioRPM=850
function M.isIgnitionEnabled() return M.ignitionEnabled end
function M.setIgnitionEnabled(value)
  if M.managedControl then return false end
  local on=value==true
  if M.ignitionEnabled==on then return true end
  M.ignitionEnabled=on
  if not on then
    M.engineStartRemaining=0
    M.engineStopRemaining=0
  elseif not M.disabled and state and not state.waterDisabled then
    M.engineStartRemaining=require('envTraffic/config/vehicleRuntimeSettings').getPower().carStartSeconds
  end
  return true
end
function M.setDisabled(value)
  local wasDisabled=M.disabled
  M.disabled=value==true
  if state then state.disabled=M.disabled end
  if M.disabled then
    customSfx.stopSiren(instanceId)
    if lighting.emergencyEnabled then M.setEmergencyLights(false) end
    M.engineStartRemaining=0
    if not wasDisabled then
      M.engineStopDuration=require('envTraffic/config/vehicleRuntimeSettings').getPower().carStopRPMSeconds
      M.engineStopRemaining=M.engineStopDuration
      M.engineStopRPM=M.lastEngineAudioRPM
    end
  elseif wasDisabled and M.ignitionEnabled then
    M.engineStopRemaining=0
    M.engineStartRemaining=require('envTraffic/config/vehicleRuntimeSettings').getPower().carStartSeconds
  end
  return true
end
-- Standalone GELua physics remains authoritative. The VLUA worker only gets
-- a snapshot of this body and returns its half of the COL pair response.
local collisionBridge=collisionTransport.new(instanceId,PHYSICS_HZ)
local handlingSource = nil
local handlingOriginal = nil
local handlingConverted = nil
local accumulator = 0
local enabled = false
local debugEnabled = false
local droppedTicks = 0
local lastStaticWorldPose=nil

-- Only called during the existing opt-in Manual World Collision Capture.
-- Crosscheck the exact numeric height that drove a wheel/body physics decision.
local function onManualWheelGroundTrace(phase,details)
  onManualWorldTrace(phase,details)
  if phase=='ground_query' then
    local row=terrainHoleProbe.crosscheckUsed('wheel',details,totalTicks)
    if row then worldCapture.record('GE','terrain_height_crosscheck',row) end
  end
end
local function onManualBodyGroundTrace(phase,details)
  onManualWorldTrace(phase,details)
  if phase=='ground_query' then
    local row=terrainHoleProbe.crosscheckUsed('body',details,totalTicks)
    if row then worldCapture.record('GE','terrain_height_crosscheck',row) end
  end
end
local ground=manualCarGround.new(onManualWheelGroundTrace,onManualBodyGroundTrace)
local lastError = nil

-- SAndreas Orbit is the only camera mode. The procedural car is its target.
local camera=carCamera.new()

local inputs = {
  throttle=0,
  reverse=0,
  brake=0,
  left=0,
  right=0,
  handbrake=0,
}

local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end

local wheelLocals




local tickControls={drive=0,brake=0,steer=0,handbrake=false}
local function controlsForTick()
  tickControls.steer=clamp((inputs.left or 0)-(inputs.right or 0),-1,1)
  tickControls.handbrake=(inputs.handbrake or 0)>0.5
  if M.disabled or not M.ignitionEnabled or state.waterDisabled or M.engineStartRemaining>0 then
    tickControls.drive=0
    tickControls.brake=0
  else
    tickControls.drive=clamp((inputs.throttle or 0)-(inputs.reverse or 0),-1,1)
    tickControls.brake=clamp(inputs.brake or 0,0,1)
  end
  return tickControls
end

local function applyWaterBuoyancy(st,dt)
  waterBuoyancy.apply(st,activeVehicle,dt)
end

local function physicsTick(grab)
  if not state then return end
  local controlActive=grab or (inputs.left or 0)>.08 or (inputs.right or 0)>.08
    or (inputs.handbrake or 0)>.5
    or (not (M.disabled or not M.ignitionEnabled or state.waterDisabled or M.engineStartRemaining>0) and ((inputs.throttle or 0)>.04
      or (inputs.reverse or 0)>.04 or (inputs.brake or 0)>.04))
  if stableRest.keep(state,controlActive,terraEnvironment.waterWaveSurfaceAt,PHYSICS_DT) then
    -- Sleeping chassis physics stays suspended. Independent hinges and bumper
    -- springs still finish their own motion, without a chassis wake-up.
    if damageClosures.needsSleepAdvance() then damageClosures.advance(PHYSICS_DT) end
    totalTicks=totalTicks+1
    return
  end
  local worldTracing=worldCapture.matches('manual')
  local profilePhysics=manualProfiler.isEnabled() and totalTicks%5==0
  if profilePhysics then
    state._envPhysicsMeasure=manualProfiler.timestamp
    state._envPhysicsStages=state._envPhysicsStages or {}
  else state._envPhysicsMeasure=nil end
  state._envWorldTrace=worldTracing and onManualWorldTrace
  if worldTracing then terrainHoleProbe.beginTick(totalTicks) end
  if worldTracing then worldCapture.record('GE','manual_pre_tick',{tick=totalTicks,
    pose=worldCapture.pose(state)}) end
  local capturing=manualCapture.active()
  local before=capturing and manualCapture.stateRow(state) or nil
  local pt=profilePhysics and manualProfiler.timestamp() or nil
  ground.buildContacts(totalTicks)
  -- Diagnostic ONLY: independent short static rays and high/low terrain
  -- height comparisons ahead of the moving manual car. No state mutations.
  if worldTracing and totalTicks%3==0 then
    terrainHoleProbe.scanAhead(state,ground.contacts,totalTicks,onManualWorldTrace)
  end
  if pt then manualProfiler.add('manual.physics.wheelQueries',manualProfiler.timestamp()-pt,nil,1) end
  -- A real wheel contact provides fresher ramp provenance than a body query.
  for i=1,4 do
    local c=ground.contacts[i]
    if c and c.hit and c.point and c.normal then
      local g=state._worldGroundSupport or {}
      g.x,g.y,g.z=c.point.x,c.point.y,c.point.z
      g.nx,g.ny,g.nz=c.normal.x,c.normal.y,c.normal.z
      g.tick=totalTicks
      state._worldGroundSupport=g
      break
    end
  end
  local drive=controlsForTick()
  core.beginWorldDamage(state,damageClosures.hasSensors(),true)
  -- Sample on the PRE-integration pose; the verified world planes feed the
  -- same pre-integration constraint used by pooled VLua traffic.
  local wt=profilePhysics and manualProfiler.timestamp() or nil
  local freshWorldHits=nil
  if activeVehicle and activeVehicle.collision and totalTicks%3==0 then
    local g=state._worldGroundSupport
    if g and totalTicks-g.tick>6 then g=nil end
    if not worldTracing and not state._worldContactBuffer then state._worldContactBuffer=staticWorldCOL.newContactBuffer() end
    freshWorldHits=staticWorldCOL.sample(state,activeVehicle.collision,lastStaticWorldPose,
      worldTracing and onManualWorldTrace,g,not worldTracing and state._worldContactBuffer or nil)
    if worldTracing then worldCapture.record('GE','manual_world_packet',{
      tick=totalTicks,contacts=freshWorldHits}) end
    lastStaticWorldPose=staticWorldCOL.snapshotPose(state,lastStaticWorldPose)
  end
  if wt then manualProfiler.add('manual.physics.worldSampling',manualProfiler.timestamp()-wt,nil,1) end
  -- Sample and constrain the chassis at the LAST point before integration:
  -- gravity/suspension/drivetrain must not undo an early pre-step floor guard.
  local rollRecovery=rolloverSettings.get() and 'steer' or nil
  if not rollRecovery and (state._groundRollDwell or 0)>0 then
    state._groundRollDwell=0
    state._groundRollActive=false
  end
  if grab then grab.apply(state,grab,PHYSICS_DT) end
  core.step(state,ground.contacts,drive,GTA_DT,nil,freshWorldHits,ground.support,rollRecovery,
    applyWaterBuoyancy)
  waterEffects.physics('car',instanceId,state,PHYSICS_DT)
  customSfx.suspension(ground.contacts,state.pos,PHYSICS_DT,'manualCar'..instanceSuffix)
  skidmarks.observe(state,ground.contacts,activeVehicle and activeVehicle.wheelWidths,dualRearMarkOffsets,instanceId)
  tireSmoke.observe(state,ground.contacts,dualRearMarkOffsets,instanceId)
  surfaceDust.observe(state,ground.contacts,dualRearMarkOffsets,instanceId)
  terrainSfx.observeWheels('manual'..instanceSuffix,state,ground.contacts)
  skidSfx.observe('manual'..instanceSuffix,state.pos.x,state.pos.y,state.pos.z-0.4,
    state._envTireSlipMps or 0,state._envTireSlipLockMps or 0,
    state._envTireSlipLateralMps or 0,state._envTireSlipSpinMps or 0)
  if profilePhysics then
    local stages=state._envPhysicsStages
    for i=1,#manualPhysicsStages do
      local name=manualPhysicsStages[i]
      local seconds=stages[name] or 0
      if seconds>0 then manualProfiler.add('manual.physics.'..name,seconds,nil,1) end
      stages[name]=0
    end
  end
  state._envPhysicsMeasure=nil
  state._envPhysicsStages=nil
  if capturing then
    local wheelCount,wheels=0,{}
    for i=1,4 do
      local c=ground.contacts[i]
      if c and c.hit then
        wheelCount=wheelCount+1
        wheels[i]={hit=true,compression=c.compression,
          point={c.point.x,c.point.y,c.point.z},
          normal={c.normal.x,c.normal.y,c.normal.z}}
      else wheels[i]={hit=false} end
    end
    manualCapture.step(totalTicks+1,'vehicle_physics',before,manualCapture.stateRow(state),
      {drive=drive.drive,brake=drive.brake,steer=drive.steer,handbrake=drive.handbrake,
        wheelContacts=wheelCount,wheels=wheels})
    before=manualCapture.stateRow(state)
  end
  local gt=profilePhysics and manualProfiler.timestamp() or nil
  ground.support(true)
  state._envPreviousBodySupport=ground.hits or 0
  local rolling=0
  for i=1,4 do if ground.contacts[i] and ground.contacts[i].hit then rolling=rolling+1 end end
  scrapeSfx.observeBody('manual-body'..instanceSuffix,state,ground.hits,rolling,false,false)
  local worldDamage=state._envWorldDamageContacts
  if worldDamage then
    local strongest,peak,belly,bellyPeak=nil,-1,nil,-1
    for i=1,#worldDamage do
      local hit=worldDamage[i]
      local ix,iy,iz=hit[4],hit[5],hit[6]
      local amount=math.sqrt(ix*ix+iy*iy+iz*iz)
      if hit[8]==1 then
        if amount>bellyPeak then bellyPeak=amount;belly=hit end
      elseif amount>peak then peak=amount;strongest=hit end
    end
    if strongest then
      require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,strongest[7],state.mass)
      collisionSfx.hit('manual-world'..instanceSuffix,strongest[1],strongest[2],strongest[3],peak,strongest[7],nil,state)
    end
    if belly then
      collisionSfx.hit('manual-world'..instanceSuffix,belly[1],belly[2],belly[3],bellyPeak,belly[7],1,state)
    end
  end
  damageClosures.processWorldImpacts(worldDamage,totalTicks*PHYSICS_DT)
  if damageClosures.hasSensors() then
    local shock,speed=core.wheelLandingShock(state)
    if shock then damageClosures.processWheelLanding(shock,speed,totalTicks*PHYSICS_DT) end
  end
  if gt then manualProfiler.add('manual.physics.groundPost',manualProfiler.timestamp()-gt,nil,1) end
  if worldTracing then worldCapture.record('GE','manual_post_tick',{
    tick=totalTicks,pose=worldCapture.pose(state),bodySupports=ground.hits,
    floorHeight=ground.floor,wheelContacts=ground.contacts and
      ((ground.contacts[1] and ground.contacts[1].hit and 1 or 0)+
       (ground.contacts[2] and ground.contacts[2].hit and 1 or 0)+
       (ground.contacts[3] and ground.contacts[3].hit and 1 or 0)+
       (ground.contacts[4] and ground.contacts[4].hit and 1 or 0)) or 0}) end
  if capturing then
    manualCapture.step(totalTicks+1,'col_ground_support',before,manualCapture.stateRow(state),
      {bodyGroundSupports=ground.hits,groundHeight=ground.floor})
  end
  damageClosures.advance(PHYSICS_DT)
  local immersion=state._envWaterImmersion or 0
  if immersion>.76 then state.waterDisabled=true
  elseif immersion<.55 then state.waterDisabled=false end
  local dry=immersion<.01
  local supports=ground.hits>0
  if not supports then
    for i=1,4 do if ground.contacts and ground.contacts[i] and ground.contacts[i].hit then supports=true;break end end
  end
  stableRest.step(state,PHYSICS_DT,supports,50,not dry or controlActive)
  totalTicks=totalTicks+1
end

local function getSpawnBasis(placement)
  if placement then
    local p,f=placement.pos,placement.forward
    local pose=M.resolveReplacementPose({pos=p,forward=f,up={x=0,y=0,z=1}})
    return V.copy(pose.pos),V.copy(pose.forward),V.copy(pose.up)
  end
  local p=V.new(0,0,3)
  local f=V.new(0,1,0)
  local u=V.new(0,0,1)
  local veh=be:getPlayerVehicle(0)
  if veh then
    local okPos,vp=pcall(function() return veh:getPosition() end)
    if okPos and vp then p=V.new(vp.x,vp.y,vp.z) end
    local okF,vf=pcall(function() return veh:getDirectionVector() end)
    if okF and vf then f=V.new(vf.x,vf.y,vf.z) end
    local okU,vu=pcall(function() return veh:getDirectionVectorUp() end)
    if okU and vu then u=V.new(vu.x,vu.y,vu.z) end
  elseif core_camera and core_camera.getPosition and core_camera.getForward then
    -- A real JBeam is no longer required when spawning from Free Camera.
    local cp,cf=core_camera.getPosition(),core_camera.getForward()
    if cp and cf then p=V.new(cp.x,cp.y,cp.z);f=V.new(cf.x,cf.y,cf.z) end
  end
  -- Spawn in front, but start upright so the first test is deterministic.
  f.z=0
  f=V.norm(f)
  if V.lenSq(f)<0.5 then f=V.new(0,1,0) end
  u=V.new(0,0,1)
  local spawn=V.add(p,V.mul(f,7.0))
  local gz=ground.surfaceHeight(spawn.x,spawn.y,spawn.z+5.0)
  spawn.z=(gz or spawn.z)+SPAWN_CLEARANCE
  return spawn,f,u
end

local function clearVisualObjects(preserveDetached)
  damageClosures.clearVisual(activeModel,activeDae,preserveDetached)
  visualBuilder.clear()
  if manualHybridCar then hybridNative.release(manualHybridCar) end
  upgradeVisuals:clear()
  wheelUpgrades:clear()
  scene.release()
  hybridNative.sweepCustomSkins()
  visual=nil
  manualHybridCar=nil
  damageClosures.bindCar(nil)
  presentation.clearVisual()
end

local function createVisual()
  scene.start(activeModel or chosenVehicleModel or 'Vehicle')
  visualError=nil
  visualTriangles,visualSubmeshes,visualParts=0,0,0

  local ok,result=pcall(visualBuilder.build,activeVehicle,activeModel,activeExtras,paintColors,paintFinish)
  if ok and result then
    visual=result.visual
    presentation.setVisual(result)
    dualRearMarkOffsets=result.dualRearMarkOffsets
    visualTriangles=result.visualTriangles
    visualSubmeshes=result.visualSubmeshes
    visualParts=result.visualParts
    paintColors=result.paintColors
    upgradeVisuals:bind(activeVehicle,paintColors,paintFinish,manualHybridCar,damageClosures.renderer,materialsOwner)
    wheelUpgrades:bind(activeVehicle,result.wheelSlots,paintColors,paintFinish)
    damageClosures.configureSensors(activeVehicle.hybrid)
    lighting.prepareEmergency(activeVehicle.siren,scene.folder,manualHybridCar)
    log('I',TAG,'STRICT HYBRID manual '..activeModel..' created '..#scene.objects..' objects (tandem middle PM only when present)')
    lighting.prepareSources(activeVehicle,scene.folder,manualHybridCar)
    return visual
  end

  visualError=tostring(result)
  error('Manual '..activeModel..' visual failed: '..visualError)
end

-- Descriptor lookup is independent of the physical runtime initialisation.
-- Keep these separate to respect LuaJIT's 60-upvalue limit per closure.
local function resolveSpawnDescriptor(base)
    if not chosenVehiclePath then
      local list=catalog.getEntryList()
      if #list==0 then error('No valid car vehicle.json descriptors under /EnvTraffic_Vehicles/') end
      chosenVehiclePath=list[1].path
    end
    if chosenVehiclePath then
      base=base or catalog.getDefinitionByPath(chosenVehiclePath)
      if not base then error("Manual vehicle configuration is no longer installed: "..chosenVehiclePath) end
      local def,reason=catalog.forSpawn(base)
      if not def then error("Invalid manual vehicle configuration: "..tostring(reason)) end
      activeVehicle=def
      dummyDebugCar.vehicleDef=def
      damageClosures.bindVehicle(def)
      lastStaticWorldPose=nil
      activeModel=def.model
      chosenVehicleModel=def.model
      chosenVehicleName=def.name
      if M.requestedPaintColors then
        paintColors=M.requestedPaintColors
      elseif M.requestedPaintIndex then
        paintColors=def.colorChoices[M.requestedPaintIndex]
        assert(paintColors,'Selected carcols pair is unavailable for '..def.model)
      else
        paintColors=carMaterials.pickColors(def)
      end
      paintFinish=M.requestedPaintFinish
      M.requestedPaintIndex=nil
      M.requestedPaintColors=nil
      M.requestedPaintFinish=nil
      materialsOwner.bind(def,def.model,paintColors,paintFinish)
      activeDae,activeVariantId,activeVariantIndex,activeExtras=catalog.pickDae(def,M.requestedVariantId,M.requestedExtrasKey)
      M.requestedVariantId=nil
      M.requestedExtrasKey=nil
      activeVisualOffset=def.originDrop
      wheelRadii=def.radii
      wheelLocals={}
      for i=1,(def.tankRoadwheels and def.tankRoadwheels.count or 4) do
        local w=def.wheels[i]
        wheelLocals[i]=V.new(w.x,w.y,w.z)
      end
      chassisData=def
      presentation.bindDescriptor(def,wheelLocals,wheelRadii)
    end
end

-- Apply the IDE-owned chassis contract after EVERY newState(), including reset.
-- State replacement must never silently revert tank suspension to four wheels.
local function configureRoadwheelState()
  if not state or not activeVehicle then return end
  -- Rhino's tracked steering is a chassis-specific mechanic, not a handling flag.
  state._envTankRearSteer=activeVehicle.tankRoadwheels~=nil
  local tank=activeVehicle.tankRoadwheels
  if tank then
    state._envWheelCount=tank.count
    for i=5,tank.count do
      state.wheelStates[i]=core.WHEEL_STATE_NORMAL
      state.wheelCounts[i]=0
      state.wheelBurnoutSpeed[i]=0
      state.wheelTreadSpeeds[i]=0
      state.springLimits[i]=0
      state.surfaceSinkDepths[i]=0
    end
  end
end

local function initializeSpawnRuntime(placement)
    local plateInfo,plateErr=plate.prepare(activeModel)
    if plateInfo then
      log('I','EnvTrafficLicensePlate','GELua '..instanceId..' plate '..plateInfo.text..' ('..plateInfo.design..')')
    else
      log('W','EnvTrafficLicensePlate','GELua '..instanceId..' plate render failed: '..tostring(plateErr))
    end
    local obj,e=createVisual()
    if not obj then error(e) end
    local h,err=core.parseHandlingLine(activeVehicle.handlingLine)
    if not h then error('Invalid catalog handling: '..tostring(err)) end
    local valid,idReason=handlingId.check(h,activeVehicle,activeModel,'Base handling')
    if not valid then error(idReason) end
    handlingSource=h
    handlingOriginal=h
    handlingConverted=core.convertHandlingToGameUnits(handlingSource)
    local pos,f,u=getSpawnBasis(placement)
    state=core.newState(handlingConverted,pos,f,u)
    damageClosures.bindState(state)
    configureRoadwheelState()
    ground.bind(state,activeVehicle,wheelLocals,wheelRadii)
    collisionBridge.restart(true)
    state.surfaceAdhesion=core.constants.DEFAULT_SURFACE_ADHESION
    enabled=true
    accumulator=0
    totalTicks=0
    droppedTicks=0
    ground.reset()

    presentation.resetMotion()
    manualPresentationOwner._finalPresentationFilter=nil
    damageClosures.prepareSpawn(activeModel,activeDae)
    presentation.updateVisual(state,visual,manualHybridCar,ground.contacts,accumulator,rawPhysicsPresentation)
end

function M.spawn(placement,base)
  M.destroy(true,true)
  lastError=nil
  local ok,err=pcall(function()
    resolveSpawnDescriptor(base)
    initializeSpawnRuntime(placement)
  end)
  if not ok then
    lastError=tostring(err)
    log('E',TAG,'spawn failed: '..lastError)
    -- Destroy through the normal ownership path, before scene folders discard
    -- their children. Preserve the initiating error for the UI/caller.
    M.destroy(true)
    return false,lastError
  end
  M.originalPaintColors=paintColors
  local smokeReady,smokeError=tireSmoke.prepareOwner(instanceId)
  if not smokeReady then
    -- A broken particle effect must not destroy a fully constructed car.
    -- Keep the exact engine error visible instead of hiding it in an assert.
    log('E',TAG,'GELua car '..instanceId..' smoke preparation failed: '..tostring(smokeError))
  end
  local dustOk,dustError=surfaceDust.prepareOwner(instanceId)
  terrainSfx.prepare()
  scrapeSfx.prepare()
  if not dustOk then log('W',TAG,'Terrain particles: '..tostring(dustError)) end
  local waterOk,waterError=waterEffects.prepare('car',instanceId,activeVehicle and activeVehicle.collision)
  if not waterOk then log('W',TAG,'Water particles: '..tostring(waterError)) end
  local attached,cameraError=true,nil
  if instanceId==0 then attached,cameraError=M.setCameraEnabled(true) end
  if not attached then log("W",TAG,"SAndreas Orbit attach failed: "..tostring(cameraError)) end
  log("I",TAG,"spawned manual "..activeModel.." ("..tostring(chosenVehiclePath or "default").."), DAE="..tostring(activeDae)..", renderer="..tostring(presentation.visualMode)
    .." objects="..tostring(#scene.objects))
  return true
end

function M.useVehicle(path,paintIndex,customColors,customFinish,variantId,extrasKey,placement)
  if type(path)~="string" or path=="" then return false,"invalid manual configuration" end
  local def=catalog.getDefinitionByPath(path)
  if not def then lastError="vehicle configuration not found: "..path;return false,lastError end
  if paintIndex and (paintIndex<1 or paintIndex>#def.colorChoices or paintIndex~=math.floor(paintIndex)) then
    return false,'Invalid carcols combination index'
  end
  if customColors then
    local palette=require('envTraffic/catalog/nativePaintPalette')
    if not palette.key(customColors) then return false,'Invalid custom paint RGB pair' end
  end
  if customFinish then
    local skins=require('envTraffic/presentation/customCarSkin')
    if not customColors or not skins.validateFinish(customFinish) then
      return false,'Invalid custom paint finish'
    end
  end
  local previous=chosenVehiclePath
  chosenVehiclePath=path
  M.requestedPaintIndex=paintIndex
  M.requestedPaintColors=customColors
  M.requestedPaintFinish=customFinish
  M.requestedVariantId=variantId
  M.requestedExtrasKey=extrasKey
  local ok,reason=M.spawn(placement,def)
  if not ok then
    chosenVehiclePath=previous
    M.requestedPaintIndex=nil
    M.requestedPaintColors=nil
    M.requestedPaintFinish=nil
    M.requestedVariantId=nil
    M.requestedExtrasKey=nil
    -- A failed choice must not permanently discard a working manual car.
    -- Restore its previous configuration, without masking the original error.
    if not placement then M.spawn() end
    lastError=reason
    return false,reason
  end
  return true
end

function M.getManagedHalfWidth() return activeVehicle.halfWidth,activeVehicle.frontExtent,activeVehicle.rearExtent end
function M.getManagedMotion()
  if not enabled or not state then return nil end
  local v=state.moveSpeed
  return state.pos,state.forward,v.x*50,v.y*50,v.z*50
end
function M.editorChassis() return visual,activeVisualOffset end
function M.editorTeleport(target) return M.teleport(target) end
function M.getResetPose()
  return geluaPose.capture(state)
end

-- Only lift: replacement and lineup poses must clear the new car's own wheels.
function M.resolveReplacementPose(targetPose)
  local result=geluaPose.copy(targetPose)
  local p,f,u=result.pos,result.forward,result.up
  local rx,ry,rz=f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x
  local rlen=math.sqrt(rx*rx+ry*ry+rz*rz)
  if rlen<1e-8 then return result end
  rx,ry,rz=rx/rlen,ry/rlen,rz/rlen
  local lift=0
  local count=activeVehicle and activeVehicle.tankRoadwheels and activeVehicle.tankRoadwheels.count or 4
  for i=1,count do
    local w=wheelLocals[i]
    if w then
      local x=p.x+rx*w.x+f.x*w.y+u.x*w.z
      local y=p.y+ry*w.x+f.y*w.y+u.y*w.z
      local centerZ=p.z+rz*w.x+f.z*w.y+u.z*w.z
      local radius=(wheelRadii and wheelRadii[i]) or activeVehicle.radius or 0
      local queryZ=math.max(p.z,centerZ)+3
      local terrain=terraEnvironment.getSurfaceHeightBelow(x,y,queryZ)
      local solid=terraEnvironment.getStaticGroundHeight(x,y,queryZ,30)
      local floor=terrain
      -- A raised bridge or road is valid when it lies near the old pose.
      -- Ignore overhead world geometry far above the wheel contact plane.
      if solid and solid<=centerZ+2.5 and (not floor or solid>floor) then floor=solid end
      if floor then
        local required=floor+radius+0.10-centerZ
        if required>lift then lift=required end
      end
    end
  end
  if lift>0 then p.z=p.z+lift end
  return result
end

function M.resetPhysics(pose)
  customSfx.resetSuspension('manualCar'..instanceSuffix)
  M.engineStartRemaining=0;M.engineStopRemaining=0
  if not visual or not activeVehicle or not handlingConverted then
    return false,'GELua car runtime is not initialized'
  end
  skidSfx.remove('manual'..instanceSuffix)
  terrainSfx.removeWheel('manual'..instanceSuffix)
  scrapeSfx.remove('manual-body'..instanceSuffix)
  skidmarks.resetAnchors(instanceId)
  tireSmoke.reset(instanceId,true)
  surfaceDust.reset(instanceId,true)
  local pos,f,u=V.copy(pose.pos),V.copy(pose.forward),V.copy(pose.up)

  state=core.newState(handlingConverted,pos,f,u)
  damageClosures.bindState(state)
  configureRoadwheelState()
  ground.bind(state,activeVehicle,wheelLocals,wheelRadii)
  collisionBridge.restart(false)
  state.surfaceAdhesion=core.constants.DEFAULT_SURFACE_ADHESION
  inputs.throttle,inputs.reverse,inputs.brake,inputs.left,inputs.right,inputs.handbrake=0,0,0,0,0,0
  accumulator=0
  totalTicks=0
  droppedTicks=0
  enabled=true
  ground.reset()

  presentation.resetMotion()
  manualPresentationOwner._finalPresentationFilter=nil
  M.clearDamage()
  damageClosures.resetPhysicsDamage()
  presentation.updateVisual(state,visual,manualHybridCar,ground.contacts,accumulator,rawPhysicsPresentation)
  if instanceId==0 then
    if camera.enabled then M.setCameraEnabled(false) end
    M.setCameraEnabled(true)
  end
  log("I",TAG,"GELua car respawned at its home position")
  return true
end

function M.putOnWheels()
  customSfx.resetSuspension('manualCar'..instanceSuffix)
  skidSfx.remove('manual'..instanceSuffix)
  terrainSfx.removeWheel('manual'..instanceSuffix)
  scrapeSfx.remove('manual-body'..instanceSuffix)
  skidmarks.resetAnchors(instanceId)
  tireSmoke.reset(instanceId,true)
  surfaceDust.reset(instanceId,true)
  if not state or not enabled then return false,"spawn a manual car first" end
  local f=V.new(state.forward.x,state.forward.y,0)
  f=select(1,V.norm(f))
  if V.lenSq(f)<0.5 then
    f=V.new(-state.right.y,state.right.x,0)
    f=select(1,V.norm(f))
  end
  if V.lenSq(f)<0.5 then f=V.new(0,1,0) end
  local up=V.new(0,0,1)
  local r=select(1,V.norm(V.cross(f,up)))
  state.forward=f
  state.right=r
  state.up=up
  local p=state.pos
  local floor=ground.surfaceHeight(p.x,p.y,p.z+8.0)
  p.z=(floor or p.z)+SPAWN_CLEARANCE
  state.moveSpeed=V.new()
  state.turnSpeed=V.new()
  state.frictionMoveSpeed=V.new()
  state.frictionTurnSpeed=V.new()
  for i=1,4 do state.wheelTreadSpeeds[i]=0 end
  ground.reset()
  collisionBridge.restart(false)

  manualPresentationOwner._finalPresentationFilter=nil
  presentation.resetMotion()
  presentation.updateVisual(state,visual,manualHybridCar,ground.contacts,accumulator,rawPhysicsPresentation)
  return true
end

-- Rebuild only owned PMs; retain physical state, native shell and detached fragments.
function M.rebuildProceduralVisuals()
  if not enabled or not visual or not scene.folder then
    return false,'no active GELua car visuals to rebuild'
  end
  local excluded=damageClosures.detachedMeshes()
  upgradeVisuals:excludeDetachedMeshes(excluded)
  local replacements,count=scene.rebuild(excluded)
  if not replacements then log('E',TAG,tostring(count));return false,count end
  if replacements[visual] then visual=replacements[visual] end
  upgradeVisuals:rebindMeshes(replacements)
  presentation.rebindMeshes(replacements)
  damageClosures.rebindMeshes(replacements)
  presentation.renderPose=nil
  manualPresentationOwner._finalPresentationFilter=nil
  presentation.visualRevealFrames=4
  log('I',TAG,string.format('PM-only rebuild instance=%d model=%s generation=%d meshes=%d',
    instanceId,tostring(activeModel),scene.serial,count))
  return true,count
end


function M.setLicensePlateText(text,design)
  if not activeModel or not manualHybridCar then return false,'No active GELua car' end
  local old=plate.info()
  if old and old.text==text and (not design or old.design==design) then return true end
  local ok,previous=plate.setText(activeModel,text,design)
  if not ok then return false,previous end
  manualHybridCar.licensePlate=plate.info()
  local applied,reason=hybridNative.applyPaint(manualHybridCar,paintColors,paintFinish,scene.replaceObject)
  if not applied then
    plate.rollback(previous)
    manualHybridCar.licensePlate=plate.info()
    return false,reason
  end
  materialsOwner.applyLicensePlate()
  upgradeVisuals:applyLicensePlate()
  wheelUpgrades:applyLicensePlate()
  plate.commit(previous)
  return true
end
function M.getExtraChoices()
  local choices=catalog.extraChoices(activeVehicle)
  local active=table.concat(activeExtras or {},'+')
  return {choices=choices,selected=active}
end
function M.setExtraChoice(key)
  if not activeVehicle or not manualHybridCar then return false,'No active GELua car' end
  local selected
  for _,choice in ipairs(catalog.extraChoices(activeVehicle)) do
    if choice.key==key then selected=choice.extras;break end
  end
  if not selected then return false,'Extra selection is not in the original GTA combination rules' end
  local ok,reason=hybridNative.setExtras(manualHybridCar,selected)
  if not ok then return false,reason end
  activeExtras={}
  for i,id in ipairs(selected) do activeExtras[i]=id end
  return true
end
function M.getLicensePlate()
  local current=plate.info()
  return current and {text=current.text,design=current.design,texture=current.diffuse,
    maxLength=current.maxLength} or nil
end

function M.setMissionDormant(value)
  if value then
    presentation.wheelBlurVisible=false
    M.releaseControls()
    M.onPlayerVehicleSwitched(true)
    customSfx.stopSiren(instanceId)
    customSfx.resetSuspension('manualCar'..instanceSuffix)
    skidSfx.remove('manual'..instanceSuffix)
    terrainSfx.removeWheel('manual'..instanceSuffix)
    scrapeSfx.remove('manual-body'..instanceSuffix)
    skidmarks.resetAnchors(instanceId)
    tireSmoke.reset(instanceId,true)
    surfaceDust.reset(instanceId,true)
    waterEffects.suspend('car',instanceId)
    collisionBridge.restart(false)
  end
  lighting.setMissionDormant(value)
  require('envTraffic/presentation/sceneFolders').setMissionDormant(scene.folder,value)
end

function M.destroy(preserveLamps,preserveDetached)
  customSfx.stopSiren(instanceId)
  M.engineStartRemaining=0;M.engineStopRemaining=0
  waterEffects.release('car',instanceId)
  skidSfx.remove('manual'..instanceSuffix)
  terrainSfx.removeWheel('manual'..instanceSuffix)
  scrapeSfx.remove('manual-body'..instanceSuffix)
  skidmarks.resetAnchors(instanceId)
  tireSmoke.reset(instanceId)
  surfaceDust.reset(instanceId)
  lighting.destroy(manualHybridCar,preserveLamps==true)
  if camera.enabled then carCamera.setEnabled(camera,false,false) end
  camera.error=nil
  clearVisualObjects(preserveDetached)
  materialsOwner.clear()
  plate.release()
  activeVehicle=nil
  dummyDebugCar.vehicleDef=nil
  presentation.clearDescriptor()
  if instanceId==0 then customSfx.resetManual()
  else customSfx.resetSuspension('manualCar'..instanceSuffix) end
  lastStaticWorldPose=nil
  dualRearMarkOffsets=nil
  activeModel=nil
  activeDae=nil
  activeVariantId=nil
  activeVariantIndex=nil
  activeExtras=nil
  paintColors=nil
  M.originalPaintColors=nil
  paintFinish=nil
  selectedPaintJob=nil
  activeVisualOffset=nil
  wheelRadii=nil
  chassisData=nil
  wheelLocals=nil
  handlingSource=nil
  handlingOriginal=nil
  handlingConverted=nil
  state=nil
  damageClosures.bindState(nil)
  damageClosures.bindVehicle(nil)
  ground.bind(nil,nil,nil,nil)

  presentation.resetMotion()
  manualPresentationOwner._finalPresentationFilter=nil
  enabled=false
  accumulator=0
  ground.reset()
  inputs.throttle,inputs.reverse,inputs.brake,inputs.left,inputs.right,inputs.handbrake=0,0,0,0,0,0
end

-- Optional STATIC visual-only suspension diagnostic. Zero leaves pure physics.
-- Values are meters relative to the independently simulated wheel centers.
function M.getHybridNativeStatus()
  return hybridNative.debugStatus(manualHybridCar)
end
function M.parkHybridNative(enabled)
  return hybridNative.parkForInspection(manualHybridCar,enabled==true)
end
function M.setHybridRearTravelTest(left,right)
  if not manualHybridCar then return false,'STRICT HYBRID: spawn a manual hybrid car first' end
  left=tonumber(left) or 0;right=tonumber(right) or 0
  if math.abs(left)>0.5 or math.abs(right)>0.5 then
    return false,'rear visual travel is limited to +/- 0.5 m'
  end
  if left==0 and right==0 then
    manualHybridCar._rearAxleTravelTest=nil
  else
    manualHybridCar._rearAxleTravelTest={left=left,right=right}
  end
  return true
end

function M.repair()
  if not state then return false,'GELua car is not spawned' end
  M.clearDamage()
  damageClosures.resetPhysicsDamage()
  presentation.updateVisual(state,visual,manualHybridCar,ground.contacts,accumulator,rawPhysicsPresentation)
  return true
end

function M.wakePhysics()
  if state then stableRest.wake(state) end
end
function M.teleport(pose)
  if not state then return false,'GELua car is not spawned' end
  stableRest.wake(state)
  local p,f,u=pose.pos,pose.forward,pose.up
  skidSfx.remove('manual'..instanceSuffix)
  terrainSfx.removeWheel('manual'..instanceSuffix)
  scrapeSfx.remove('manual-body'..instanceSuffix)
  skidmarks.resetAnchors(instanceId)
  tireSmoke.reset(instanceId,true)
  surfaceDust.reset(instanceId,true)
  state.pos.x,state.pos.y,state.pos.z=p.x,p.y,p.z
  if state.prevPos then state.prevPos=V.new(p.x,p.y,p.z) end
  state.forward.x,state.forward.y,state.forward.z=f.x,f.y,f.z
  state.right.x,state.right.y,state.right.z=f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x
  state.up.x,state.up.y,state.up.z=u.x,u.y,u.z
  state.moveSpeed=V.new()
  state.turnSpeed=V.new()
  state.frictionMoveSpeed=V.new()
  state.frictionTurnSpeed=V.new()
  for i=1,4 do state.wheelTreadSpeeds[i]=0;state.springLimits[i]=0 end
  collisionBridge.restart(false)
  ground.reset()

  accumulator=0
  presentation.resetMotion()
  lastStaticWorldPose=nil
  manualPresentationOwner._finalPresentationFilter=nil
  inputs.throttle,inputs.reverse,inputs.brake,inputs.left,inputs.right,inputs.handbrake=0,0,0,0,0,0
  presentation.updateVisual(state,visual,manualHybridCar,ground.contacts,accumulator,rawPhysicsPresentation)
  return true
end

function M.dropAtCamera(position,forward)
  if not state then return false,'GELua car is not spawned' end
  local p,f,err=carCamera.getPlacement(state.forward,position,forward)
  if not p then return false,err end
  return M.teleport({pos=p,forward=f,up={x=0,y=0,z=1}})
end

-- Manual switches do not mutate the environment-controlled fleet lighting.
M.setHeadlights=lighting.setHeadlights
M.setFoglights=lighting.setFoglights
M.setIndicator=lighting.setIndicator
M.getEmergencyLightConeAngle=lighting.getEmergencyLightConeAngle
M.setEmergencyLightConeAngle=lighting.setEmergencyLightConeAngle
M.getEmergencyLightOriginOffset=lighting.getEmergencyLightOriginOffset
function M.setEmergencyLightOriginOffset(offset)
  return lighting.setEmergencyLightOriginOffset(offset,presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation),activeVisualOffset)
end
M.getEmergencyLightMode=lighting.getEmergencyLightMode
function M.setEmergencyLightMode(mode)
  return lighting.setEmergencyLightMode(mode,presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation),activeVisualOffset)
end
function M.getEmergencyLightsEnabled() return lighting.emergencyEnabled end
function M.setEmergencyLights(value)
  local enabled,reason=lighting.setEmergencyLights(value,manualHybridCar)
  if not value and not lighting.emergencyEnabled then customSfx.stopSiren(instanceId) end
  return enabled,reason
end

function M.setManagedControl(value)
  if M.managedControl==value then return end
  M.managedControl=value
  if not value then M.releaseControls() end
end
function M.getManagedDriverAxes()
  return inputs.throttle,math.max(inputs.brake,inputs.reverse),inputs.right-inputs.left,inputs.handbrake
end
function M.applyManagedInputs(throttle,brake,steer,parking)
  inputs.throttle,inputs.brake,inputs.reverse=math.max(0,throttle),brake,math.max(0,-throttle)
  inputs.left,inputs.right=math.max(0,-steer),math.max(0,steer)
  inputs.handbrake=parking
end
function M.setInput(name,value)
  if M.managedControl then return true end
  if inputs[name]==nil then return false end
  inputs[name]=clamp(tonumber(value) or 0,0,1)
  return true
end

function M.aimTurretAtCamera(forward,dt)
  if M.managedControl then return false end
  if not presentation.articulatedTurret then return false end
  local pose=presentation.renderPose or presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation) or state
  if not pose or not pose.right or not pose.forward or not pose.up then return false end
  return tankTurret.aimAtCamera(presentation.articulatedTurret,forward,
    V.mul(pose.right,-1),V.mul(pose.forward,-1),pose.up,dt,pose.pos or (state and state.pos))
end
function M.stopTurretAim()
  tankTurret.stopAim(presentation.articulatedTurret)
end
function M.setTurretAngles(yaw,pitch)
  if M.managedControl then return false end
  if not presentation.articulatedTurret then return false end
  presentation.articulatedTurret.yaw=(tonumber(yaw) or 0)%360
  presentation.articulatedTurret.pitch=clamp(tonumber(pitch) or 0,presentation.articulatedTurret.pitchMin,presentation.articulatedTurret.pitchMax)
  return true
end
function M.drawTankAimLine()
  if not presentation.articulatedTurret or not state then return false end
  local pose=presentation.renderPose or presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation) or state
  if not (pose and pose.pos and pose.right and pose.forward and pose.up) then return false end
  local base=V.add(pose.pos,V.mul(pose.up,activeVisualOffset or 0))
  return tankTurret.drawAimLine(presentation.articulatedTurret,base,
    V.mul(pose.right,-1),V.mul(pose.forward,-1),pose.up)
end
-- Returns actual animated muzzle pose, regardless of whether Ctrl is held.
function M.getTankFiringTransform()
  if not presentation.articulatedTurret or not enabled or not state then return nil end
  local pose=presentation.renderPose or presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation) or state
  if not (pose and pose.pos and pose.right and pose.forward and pose.up) then return nil end
  local base=V.add(pose.pos,V.mul(pose.up,activeVisualOffset or 0))
  return tankTurret.firingTransform(presentation.articulatedTurret,base,
    V.mul(pose.right,-1),V.mul(pose.forward,-1),pose.up)
end
-- The GELua lightweight vehicle solver stores velocity at 1/50 world units
-- per second. Apply an actual momentum change at the shell hit position.
function M.applyTankShellImpact(point,direction,impulse)
  if not enabled or not state or not point or not direction then return false end
  local j=math.min(tonumber(impulse) or 0,60000)/50
  if j<=0 then return false end
  local worldImpulse={x=direction.x*j,y=direction.y*j,z=direction.z*j}
  local offset=V.sub(point,state.pos)
  local arm={x=V.dot(offset,state.right),y=V.dot(offset,state.forward),z=V.dot(offset,state.up)}
  core.applyForce(state,worldImpulse,arm,true)
  return true
end
function M.getTurretState()
  if not presentation.articulatedTurret then return nil end
  return {yaw=presentation.articulatedTurret.yaw,pitch=presentation.articulatedTurret.pitch,
    yawVelocity=presentation.articulatedTurret.yawVelocity or 0,
    pitchVelocity=presentation.articulatedTurret.pitchVelocity or 0,
    muzzleWorld=presentation.articulatedTurret.muzzleWorld}
end
function M.releaseControls()
  -- Release the ground axes before changing the selected GELua vehicle.
  if not M.managedControl then for name in pairs(inputs) do inputs[name]=0 end end
  -- Since the V588 directional turret controls were retired, turret.inputs
  -- no longer exists. Camera aiming is the only live turret input state.
  -- Stop it without resetting the turret's achieved yaw/elevation.
  if presentation.articulatedTurret then tankTurret.stopAim(presentation.articulatedTurret) end
end
function M.setCameraEnabled(value)
  return carCamera.setEnabled(camera,value,state~=nil)
end
function M.toggleCamera() return M.setCameraEnabled(not camera.enabled) end

function M.setHandlingLine(line)
  local h,err=core.parseHandlingLine(line)
  if not h then lastError=err; return false,err end
  if activeVehicle then
    local valid,idReason=handlingId.check(h,activeVehicle,activeModel,'Base handling')
    if not valid then lastError=idReason;return false,idReason end
  end
  handlingSource=h
  handlingOriginal=h
  handlingConverted=core.convertHandlingToGameUnits(h)
  if state then
    local old=state
    local new=core.newState(handlingConverted,old.pos,old.forward,old.up)
    new.moveSpeed=old.moveSpeed
    new.turnSpeed=old.turnSpeed
    new.rawSteer=old.rawSteer
    -- Preserve the rear-wheel steering filter when swapping handling at runtime.
    new.rearRawSteer=old.rearRawSteer or 0
    new.rearSteerAngle=old.rearSteerAngle or 0
    new.rearSteerEffectiveAngle=old.rearSteerEffectiveAngle or 0
    new.rearSteerVisualAngle=old.rearSteerVisualAngle or 0
    new.steerAngle=old.steerAngle
    new.effectiveSteerAngle=old.effectiveSteerAngle or old.steerAngle
    new.currentGear=math.min(old.currentGear,handlingConverted.transmission.numGears)
    new.surfaceAdhesion=old.surfaceAdhesion
    state=new
    damageClosures.bindState(state)
    configureRoadwheelState()
    ground.bind(state,activeVehicle,wheelLocals,wheelRadii)
    collisionBridge.restart(false)
  end
  log("I",TAG,"handling line loaded: "..tostring(h.name))
  return true
end

-- GELua-owned per-instance automobile handling edits. No VLua worker handoff.
local carHandlingFields=require('envTraffic/config/carHandlingFields')
local bit=require('bit')
local function editValue(h,id)
  if id=='centreOfMass.y' then return h.centreOfMass.y end
  if id=='centreOfMass.z' then return h.centreOfMass.z end
  return h[id]
end
function M.getHandlingEditSnapshot()
  if not state or not handlingSource or not handlingOriginal then return nil end
  local values,original,flags={}, {},{}
  for _,field in ipairs(carHandlingFields.fields) do
    values[field.id]=editValue(handlingSource,field.id)
    original[field.id]=editValue(handlingOriginal,field.id)
  end
  for _,flag in ipairs(carHandlingFields.flags) do
    flags[flag.id]=bit.band(handlingSource.handlingFlags,bit.lshift(1,flag.bit))~=0
  end
  return {handlingId=handlingSource.name,values=values,original=original,
    driveType=handlingSource.driveType,originalDriveType=handlingOriginal.driveType,handlingFlags=handlingSource.handlingFlags,flags=flags}
end
local function installHandlingEdit(source)
  local converted=core.convertHandlingToGameUnits(source)
  if state.handling.flags.handbrakeRearWheelSteer and not converted.flags.handbrakeRearWheelSteer
    and not state._envTankRearSteer then
    state.rearRawSteer=0
    state.rearSteerAngle=0
  end
  handlingSource=source
  handlingConverted=converted
  state.handling=converted
  state.mass=converted.mass
  state.turnMass=converted.turnMass
  state.airResistance=converted.airResistance
  local com=state.centreOfMass
  com.x,com.y,com.z=converted.centreOfMass.x,converted.centreOfMass.y,converted.centreOfMass.z
  state.currentGear=math.min(state.currentGear,converted.transmission.numGears)
  stableRest.wake(state)
end
function M.setHandlingEdit(id,value)
  if not state or not handlingSource then return false,'No active GELua car' end
  local source={}
  for key,v in pairs(handlingSource) do source[key]=v end
  if id=='driveType' then
    if value~='F' and value~='R' and value~='4' then return false,'Invalid drivetrain' end
    source.driveType=value
  elseif carHandlingFields.flagById[id] then
    if type(value)~='boolean' then return false,'Expected Yes/No value' end
    local mask=bit.lshift(1,carHandlingFields.flagById[id].bit)
    source.handlingFlags=value and bit.bor(source.handlingFlags,mask)
      or bit.band(source.handlingFlags,bit.bnot(mask))
  else
    local spec=carHandlingFields.fieldById[id]
    if not spec or type(value)~='number' or value~=value or value<spec.min or value>spec.max
      or (spec.integer and value~=math.floor(value)) then return false,'Out-of-range handling value' end
    if id=='centreOfMass.y' or id=='centreOfMass.z' then
      local com=handlingSource.centreOfMass
      source.centreOfMass={x=com.x,y=com.y,z=com.z}
      source.centreOfMass[id:sub(-1)]=value
    else
      source[id]=value
    end
  end
  if source.suspensionUpperLimit<=source.suspensionLowerLimit then
    return false,'Suspension upper travel must exceed lower travel'
  end
  installHandlingEdit(source)
  return true
end
-- Restore one authored numeric field, including originals outside editor extrema.
function M.resetHandlingEditField(id)
  if not state or not handlingOriginal or not carHandlingFields.fieldById[id] then return false,'Unknown handling field' end
  local source={}
  for key,value in pairs(handlingSource) do source[key]=value end
  if id=='centreOfMass.y' or id=='centreOfMass.z' then
    local com=handlingSource.centreOfMass
    source.centreOfMass={x=com.x,y=com.y,z=com.z}
    source.centreOfMass[id:sub(-1)]=editValue(handlingOriginal,id)
  else source[id]=handlingOriginal[id] end
  if source.suspensionUpperLimit<=source.suspensionLowerLimit then return false,'Suspension upper travel must exceed lower travel' end
  installHandlingEdit(source)
  return true
end
function M.restoreHandlingEditSnapshot(snapshot)
  if not state or not handlingSource then return false,'No active GELua car' end
  local source={}
  for k,v in pairs(handlingSource) do source[k]=v end
  for id,value in pairs(snapshot.values) do
    if id=='centreOfMass.y' or id=='centreOfMass.z' then
      if source.centreOfMass==handlingSource.centreOfMass then
        local c=source.centreOfMass
        source.centreOfMass={x=c.x,y=c.y,z=c.z}
      end
      source.centreOfMass[id:sub(-1)]=value
    else
      source[id]=value
    end
  end
  source.driveType=snapshot.driveType
  source.handlingFlags=snapshot.handlingFlags
  installHandlingEdit(source)
  return true
end
function M.resetHandlingEdits()
  if not state or not handlingOriginal then return false,'No active GELua car' end
  installHandlingEdit(handlingOriginal)
  return true
end

function M.isCameraAttached() return camera.enabled end
function M.isWaterDisabled() return state and state.waterDisabled==true end

function M.eachGrabSupport(visit)
  if not enabled or not state or not activeVehicle then return end
  for i,w in ipairs(wheelLocals) do
    local c=ground.contacts[i]
    visit(-i,w,core.landWheelCoordinates(w,wheelRadii and wheelRadii[i] or activeVehicle.radius,
      state.handling,c and c.hit and c.compression or nil))
  end
end
function M.getGrabPhysicsState() return state end
function M.getDestructionVfxTarget()
  if not enabled or not state or not activeVehicle then return nil end
  return presentation.renderPose or state,activeVehicle.collision
end
function M.getCollisionBridgeState()
  if not enabled or not state or not activeVehicle then return nil end
  local packet=collisionBridge.packet(state,presentation.renderPose,activeVehicle,ground.contacts,totalTicks,poseDebugActive)
  if not activeVehicle.tankRoadwheels then
    packet.atlasComponentOwner,packet.atlasComponentOffset=damageClosures.getGrabFragmentOwner()
  else
    packet.atlasComponentOwner,packet.atlasComponentOffset=nil,nil
  end
  return packet
end

function M.applyTrafficCollisionResponse(generation,serial,dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts)
  if not enabled or not state then return false end
  if not collisionBridge.apply(generation,serial,state,totalTicks,poseDebugActive,
      dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw) then return false end
  if math.abs(dvx)+math.abs(dvy)+math.abs(dvz)+math.abs(dtx)+math.abs(dty)
      +math.abs(dtz)+math.abs(dpx)+math.abs(dpy)+math.abs(dpz)+math.abs(dyaw or 0)>1e-5 then
    stableRest.wake(state)
  end
  if impacts and impacts[1] then
    local strongest,peak=nil,-1
    for i=1,#impacts do
      local hit=impacts[i]
      local ix,iy,iz=hit[4],hit[5],hit[6]
      local amount=math.sqrt(ix*ix+iy*iy+iz*iz)
      if amount>peak then peak=amount;strongest=hit end
    end
    if strongest then
      require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,strongest[7],state.mass)
      local up=state and state.up
      local nx,ny,nz=strongest[4],strongest[5],strongest[6]
      local normalLength=math.sqrt(nx*nx+ny*ny+nz*nz)
      local height=up and ((strongest[1]-state.pos.x)*up.x
        +(strongest[2]-state.pos.y)*up.y+(strongest[3]-state.pos.z)*up.z) or 0
      local underside=up and normalLength>0
        and (nx*up.x+ny*up.y+nz*up.z)>normalLength*0.42
        and height<(state.centreOfMass and state.centreOfMass.z or 0)+0.65
      collisionSfx.hit('manual-pair'..instanceSuffix,strongest[1],strongest[2],strongest[3],peak,strongest[7],underside and 1 or 0,state)
    end
    damageClosures.processPairImpacts(impacts,totalTicks*PHYSICS_DT)
  end
  return true
end

function M.capturePresentation()
  if manualCapture.active() and presentation.renderPose then manualCapture.presentation(presentation.renderPose) end
end
function M.getCaptureState()
  if not enabled or not state or not activeVehicle then return nil end
  return {state=state,model=activeModel,path=chosenVehiclePath,generation=collisionBridge.generation()}
end
function M.captureFrame(dt)
  if manualCapture.active() and state then
    manualCapture.frame(state,dt,inputs,ground.hits,collisionBridge.hits(),totalTicks)
  end
end
function M.getInstanceId() return instanceId end
function M.getDynamicCollisionCar()
  if not enabled or not state then return nil end
  dynamicBody.state=state
  return dynamicBody
end

function M.getTrafficDebugCar()
  M._trafficDebugCar.disabled=M.disabled or (state and state.waterDisabled)==true
  if not enabled or not state or not activeVehicle then return nil end
  local car=M._trafficDebugCar
  car.vehicleModel=activeModel
  car.vehicleDef=activeVehicle
  car.halfWidth=activeVehicle.halfWidth
  car.frontExtent=activeVehicle.frontExtent
  car.rearExtent=activeVehicle.rearExtent
  car.halfHeight=activeVehicle.halfHeight
  car.wheelLocals=wheelLocals
  car.state=state
  car.renderPose=presentation.renderPose
  return car
end

function M.toggleDebug()
  debugEnabled=not debugEnabled
  return debugEnabled
end

function M.onUpdate(dt,_,_,grab)
  if not enabled or not state or not dt or dt<=0 then return end
  M.engineStartRemaining=math.max(0,M.engineStartRemaining-dt)
  M.engineStopRemaining=math.max(0,M.engineStopRemaining-dt)
  accumulator=accumulator+dt
  local steps=0
  while accumulator>=PHYSICS_DT and steps<MAX_STEPS_PER_FRAME do
    physicsTick(grab)
    accumulator=accumulator-PHYSICS_DT
    steps=steps+1
  end
  if accumulator>=PHYSICS_DT then
    local dropped=math.floor(accumulator/PHYSICS_DT)
    droppedTicks=droppedTicks+dropped
    accumulator=accumulator-dropped*PHYSICS_DT
  end

  presentation.advance(dt,state,ground.contacts,inputs)
end

function M.setRawPhysicsPresentation(enabled)
  enabled=enabled==true
  if rawPhysicsPresentation==enabled then return rawPhysicsPresentation end
  rawPhysicsPresentation=enabled
  -- Never reuse prediction-era history across either A/B direction.
  manualPresentationOwner._finalPresentationFilter=nil
  return rawPhysicsPresentation
end
function M.isRawPhysicsPresentation() return rawPhysicsPresentation end

function M.eachSpinBlurWheel(actorId,emit)
  if enabled then presentation.eachSpinBlurWheel(actorId,emit) end
end

function M.onPreRender(dtReal,dtSim,showFleetCollision,showPoseComparison,showDummies,actorFrozen)
  if lighting.emergencyEnabled and (M.disabled or (state and state.waterDisabled)) then
    M.setEmergencyLights(false)
  end
  poseDebugActive=showFleetCollision and (not not showPoseComparison)
  local flashDt=lighting.advance(dtSim,state)
  lighting.updateVehicle(manualHybridCar,state,inputs,M.disabled)
  upgradeVisuals:updateLights(manualHybridCar,lighting.headlights and not M.disabled and
    not (state and state.waterDisabled))
  presentation.preRenderStart(visual,manualHybridCar)
  -- Global pause retains the last physics wheel rate; only actor-local freezes suppress it.
  presentation.wheelBlurFrozen=actorFrozen

  if state then
    local pose=presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation,presentation.renderScratch)
    if pose then
      poseTrace.manualBefore(manualPresentationOwner,state,pose,dtReal or dtSim or 0)
      if not rawPhysicsPresentation then
        finalPresentationFilter.apply(manualPresentationOwner,pose,dtReal or dtSim or 0)
      end
      presentation.updateVisual(state,visual,manualHybridCar,ground.contacts,accumulator,rawPhysicsPresentation,pose)
      skidSfx.presentation('manual'..instanceSuffix,pose)
      terrainSfx.presentation('manual'..instanceSuffix,pose)
      upgradeVisuals:update(presentation.upgradeBasis)
      waterEffects.present('car',instanceId,pose,flashDt)
      lighting.renderSources(state,inputs,manualHybridCar,activeVehicle,pose,activeVisualOffset,
        scene.folder,visual~=nil,M.disabled,flashDt,dtSim)
      poseTrace.manualAfter(manualPresentationOwner,pose,visual~=nil)
    end
  end

  if not state then lighting.noState();return end
  customSfx.sirenTick(instanceId,activeVehicle,(presentation.renderPose or state).pos,M.disabled or state.waterDisabled)
  if showDummies and activeVehicle then
    dffDummyDebug.draw(dummyDebugCar,presentation.renderPose or state)
  end
  damageClosures.drawSensors(presentation.renderPose or state)
  if debugEnabled or showFleetCollision then
    manualCarCOLDebug.draw(atlasSweepBridge.isAtlasVisualAlignmentEnabled() and presentation.renderPose or state,
      state,activeVehicle and activeVehicle.collision)
  end
  if showFleetCollision and showPoseComparison and presentation.renderPose then
    local front=chassisData and chassisData.frontExtent or 2
    local rear=chassisData and chassisData.rearExtent or 2
    local width=chassisData and chassisData.halfWidth or 0.9
    poseCompareDebug.draw(state,presentation.renderPose,
      width,front,rear,0.9,'MANUAL',accumulator*1000,collisionBridge.latencyMs(),rawPhysicsPresentation)
  end
  if not debugEnabled then return end
  local c=ground.contacts
  local lineCol=ColorF(0.9,0.75,0.1,1)
  local hitCol=ColorF(0.1,1.0,0.25,1)
  local missCol=ColorF(1.0,0.15,0.1,1)
  for i=1,4 do
    local w=c[i]
    if w and w.start and w.finish then
      debugDrawer:drawLine(vec3(w.start.x,w.start.y,w.start.z),vec3(w.finish.x,w.finish.y,w.finish.z),lineCol,2)
      if w.hit then
        debugDrawer:drawSphere(vec3(w.point.x,w.point.y,w.point.z),0.07,hitCol)
        debugDrawer:drawLine(vec3(w.point.x,w.point.y,w.point.z),vec3(w.point.x+w.normal.x*0.45,w.point.y+w.normal.y*0.45,w.point.z+w.normal.z*0.45),hitCol,2)
      else
        debugDrawer:drawSphere(vec3(w.finish.x,w.finish.y,w.finish.z),0.05,missCol)
      end
    end
  end
  local p=state.pos
  debugDrawer:drawLine(vec3(p.x,p.y,p.z),vec3(p.x+state.forward.x*1.6,p.y+state.forward.y*1.6,p.z+state.forward.z*1.6),ColorF(0.1,0.8,1,1),3)
end

function M.getPauseHighlightGeometry()
  return presentation.renderPose or state,activeVehicle and activeVehicle.visualBounds
end

function M.getCameraTarget(viewOnly)
  if not state or (not viewOnly and not camera.enabled) then return nil end
  return carCamera.target(camera,presentation.renderPose or presentation.buildRenderPose(state,accumulator,rawPhysicsPresentation),chassisData,instanceId,viewOnly)
end
function M.onPlayerVehicleSwitched()
  return carCamera.onPlayerSwitched(camera)
end

-- Terrain diagnostics reuse contacts already sampled by physics.
local groundContactDiagnosticsCache={tick=-1,points={{},{},{},{}},count=0}
-- UI-only water detection point: bottom of physical COL/wheel envelope,
-- transformed by the CURRENT GE simulation pose. No terrain/water queries,
-- and no changes to suspension, buoyancy or collision response.
function M.getWaterProbe()
  if not state or not activeVehicle then return nil end
  return waterProbe.lowestPoint(state,activeVehicle,ground.contacts)
end

function M.getGroundContactDiagnostics()
  if not state then return nil end
  if groundContactDiagnosticsCache.tick==totalTicks and groundContactDiagnosticsCache.carState==state then return groundContactDiagnosticsCache end
  local count=0
  for i=1,4 do
    local contact=ground.contacts[i]
    local source=contact and contact.hit and contact.point
    local slot=groundContactDiagnosticsCache.points[i]
    if source then
      slot.x,slot.y,slot.z=source.x,source.y,source.z
      slot.hit=true
      slot.surfaceId=contact.surfaceId or 0
      slot.surfaceSinkM=contact.surfaceSinkM or 0
      slot.reason=contact.surfaceReason
      slot.material=contact.surfacePaint
      slot.layer=contact.surfaceLayer
      slot.terrainHeight=contact.surfaceTerrainHeight
      slot.heightDifference=contact.surfaceHeightDifference
      slot.paintStatus=contact.surfacePaintStatus
      slot.terrain=contact.surfaceTerrain
      slot.source=contact.surfaceSource
      slot.rayZ=contact.surfaceRayZ
      slot.rayDelta=contact.surfaceRayDelta
      slot.rayObjectClass=contact.surfaceRayObjectClass
      slot.rayObjectId=contact.surfaceRayObjectId
      count=count+1
    else
      slot.hit=false
      slot.surfaceId=0
      slot.surfaceSinkM=0
      slot.rayZ=nil;slot.rayDelta=nil
      slot.rayObjectClass=nil;slot.rayObjectId=nil
      slot.material=nil
      slot.layer=nil
      slot.terrain=nil
      slot.terrainHeight=nil
      slot.heightDifference=nil
      slot.paintStatus=nil
      slot.source=nil
      slot.reason='wheel_not_grounded'
    end
  end
  groundContactDiagnosticsCache.tick=totalTicks
  groundContactDiagnosticsCache.carState=state
  groundContactDiagnosticsCache.count=count
  return groundContactDiagnosticsCache
end

-- Export the descriptor already resolved for this spawned car.
function M.getCurrentVehiclePath() return chosenVehiclePath end
function M.getPaintSelection()
  return {colors=paintColors,finish=paintFinish or (activeVehicle and activeVehicle.hybrid and activeVehicle.hybrid.nativePaintFinish),
    paintJob=selectedPaintJob and selectedPaintJob.id,
    paintJobs=activeVehicle and activeVehicle.paintJobs and activeVehicle.paintJobs.options}
end
function M.applyPaintSelection(colors,finish,clearPaintJob)
  if not state or not activeVehicle or not manualHybridCar then return false,'No active car visuals' end
  -- A persona repaint replaces the livery in the same native skin transaction.
  local previousJob=clearPaintJob and selectedPaintJob
  if previousJob then manualHybridCar.paintJob=nil end
  local nativeOK,reason=hybridNative.applyPaint(manualHybridCar,colors,finish,scene.replaceObject)
  if not nativeOK then
    if previousJob then manualHybridCar.paintJob=previousJob end
    return false,reason
  end
  materialsOwner.applyPaint(colors,finish)
  upgradeVisuals:applyPaint(colors,finish)
  wheelUpgrades:applyPaint(colors,finish)
  if previousJob then
    selectedPaintJob=nil
    materialsOwner.applyPaintJob(nil)
    upgradeVisuals:applyPaintJob(nil)
  end
  paintColors,paintFinish=colors,finish
  M.requestedPaintColors=colors
  M.requestedPaintFinish=finish
  damageClosures.rearmPaintWarmup()
  presentation.visualRevealFrames=math.max(presentation.visualRevealFrames,1)
  return true
end
function M.applyPaintJobSelection(id)
  if not activeVehicle or not manualHybridCar or not state then return false,'No active car visuals' end
  local chosen=nil
  if id~=nil then
    for _,option in ipairs((activeVehicle.paintJobs and activeVehicle.paintJobs.options) or {}) do
      if option.id==id then chosen=option;break end
    end
    if not chosen then return false,'Selected paintjob is not available for this vehicle' end
  end
  local previous=selectedPaintJob
  if (previous and previous.id)==id then return true end
  local colors=paintColors
  if chosen then
    colors={}
    for slot,rgb in ipairs(paintColors) do colors[slot]={rgb[1],rgb[2],rgb[3]} end
    colors[1]={255,255,255}
    colors[2]={255,255,255}
  end
  manualHybridCar.paintJob=chosen
  local ok,reason=hybridNative.applyPaint(manualHybridCar,colors,paintFinish,scene.replaceObject)
  if not ok then manualHybridCar.paintJob=previous;return false,reason end
  selectedPaintJob=chosen
  materialsOwner.applyPaint(colors,paintFinish)
  materialsOwner.applyPaintJob(chosen)
  upgradeVisuals:applyPaint(colors,paintFinish)
  upgradeVisuals:applyPaintJob(chosen)
  wheelUpgrades:applyPaint(colors,paintFinish)
  paintColors=colors
  M.requestedPaintColors=colors
  damageClosures.rearmPaintWarmup()
  presentation.visualRevealFrames=math.max(presentation.visualRevealFrames,1)
  return true
end
function M.applyGlassTintSelection(rgb,darkness)
  if not manualHybridCar then return false,'No native car visuals' end
  if not activeVehicle.hybrid or #(activeVehicle.hybrid.nativeGlassMaterials or {})==0 then
    return false,'This conversion has no native glass skin channels. Reconvert with the updated converter.'
  end
  local tint={color=rgb,darkness=darkness}
  local original=manualHybridCar.glassTint
  local reset=darkness==0 and rgb[1]==255 and rgb[2]==255 and rgb[3]==255
  manualHybridCar.glassTint=not reset and tint or nil
  local ok,reason=hybridNative.applyPaint(manualHybridCar,paintColors,paintFinish,scene.replaceObject)
  if not ok then manualHybridCar.glassTint=original;return false,reason end
  materialsOwner.applyGlassTint(tint)
  upgradeVisuals:applyGlassTint(tint)
  return true
end
function M.getOtherCosmetics() return upgradeVisuals:listOtherCosmetics() end
function M.captureOtherCosmetic(id) return upgradeVisuals:captureOtherCosmetic(id) end
function M.addOtherCosmetic(model,part,id,state,variant)
  return upgradeVisuals:addOtherCosmetic(model,part,id,state,variant)
end
function M.addOtherUpgrade(category,part,id,state)
  return upgradeVisuals:addOtherUpgrade(category,part,id,state)
end
function M.cycleOtherCosmetic(id,direction)
  return upgradeVisuals:cycleOtherCosmetic(id,direction)
end
function M.removeOtherCosmetic(id) return upgradeVisuals:removeOtherCosmetic(id) end
function M.restoreOtherCosmetic(id,spec)
  return upgradeVisuals:restoreOtherCosmetic(id,spec)
end
function M.getCosmeticAdjustmentChoices() return upgradeVisuals:adjustmentChoices(),upgradeVisuals:bodyChoices() end
function M.getCosmeticAdjustmentState(id) return upgradeVisuals:adjustmentState(id) end
function M.getCosmeticGizmoPose(id) return upgradeVisuals:gizmoPose(id) end
function M.captureCosmeticAdjustment(id) return upgradeVisuals:captureAdjustment(id) end
function M.restoreCosmeticAdjustment(id,values)
  local ok,reason=upgradeVisuals:restoreAdjustment(id,values)
  if ok then upgradeVisuals:update(presentation.upgradeBasis) end
  return ok,reason
end
function M.captureAllCosmeticAdjustments() return upgradeVisuals:captureAllAdjustments() end
function M.restoreAllCosmeticAdjustments(values)
  local ok,reason=upgradeVisuals:restoreAllAdjustments(values)
  if ok then upgradeVisuals:update(presentation.upgradeBasis) end
  return ok,reason
end

function M.setCosmeticAdjustment(id,field,value,gesture)
  local ok,reason=upgradeVisuals:adjust(id,field,value,gesture)
  if ok then upgradeVisuals:update(presentation.upgradeBasis) end
  return ok,reason
end
function M.undoCosmeticAdjustment()
  local ok,reason=upgradeVisuals:undo()
  if ok then upgradeVisuals:update(presentation.upgradeBasis) end
  return ok,reason
end
function M.redoCosmeticAdjustment()
  local ok,reason=upgradeVisuals:redo()
  if ok then upgradeVisuals:update(presentation.upgradeBasis) end
  return ok,reason
end
function M.endCosmeticAdjustmentGesture() upgradeVisuals:endAdjustmentGesture() end
function M.getUpgradeChoices() return upgradeVisuals:choices() end
function M.setAllowAllUpgrades(value) upgradeVisuals:setAllowAll(value);return true end
function M.getAllowAllUpgrades() return upgradeVisuals:getAllowAll() end
function M.getInstalledUpgrades() return upgradeVisuals:installed() end
function M.getUpgradeInstallMode(category) return upgradeVisuals:installMode(category) end
function M.getWheelChoices() return wheelUpgrades:choices() end
function M.setWheelUpgrade(id,name) return wheelUpgrades:set(id,name) end
function M.setUpgrade(category,name,installMode)
  local ok,reason=upgradeVisuals:set(category,name,installMode)
  if ok then
    local replacement=(category=='FrontBumpers' and 'bump_front') or
      (category=='RearBumpers' and 'bump_rear')
    if replacement and manualHybridCar then
      hybridNative.setUpgradeReplacement(manualHybridCar,replacement,name~=nil)
    end
    if category=='Exhausts' and manualHybridCar then
      hybridNative.setStockExhaustReplacement(manualHybridCar,name~=nil)
    end
    upgradeVisuals:update(presentation.upgradeBasis)
  end
  return ok,reason
end
function M.getActiveVehicleDefinition()
  return enabled and state and activeVehicle
end

function M.getSoundPosition(render)
  local pose=render and presentation.renderPose or state
  return pose and pose.pos
end
function M.getAudioRenderPosition()
  if not enabled or not state or not presentation.renderPose then return nil end
  return presentation.renderPose.pos
end
function M.getAudioRenderPose()
  if not enabled or not state then return nil end
  return presentation.renderPose or state
end

-- Calculate engine-state scalars once for both native audio and the HUD.
-- GTA transmission velocities are 1/50 of world metres/second.
local function engineScalars()
  local tr=state.handling and state.handling.transmission
  local gear=state.currentGear or 1
  local g=tr and tr.gears and tr.gears[gear]
  local speed=math.abs(V.dot(state.moveSpeed,state.forward))
  local ratio=clamp(speed/math.max(0.03,math.abs(g and g.maxVelocity or 0.3)),0,1)
  local gas=clamp(math.abs(state.gasPedal or 0),0,1)
  local rpm=clamp(math.max(750+gas*2250,750+ratio*4350+gas*200),750,5300)
  return rpm,gear,speed,gas
end
function M.getAudioState()
  if not enabled or not state or state.waterDisabled then return nil end
  if M.disabled or not M.ignitionEnabled then
    if M.engineStopRemaining<=0 then return nil end
    return {pos=state.pos,rpm=M.engineStopRPM*M.engineStopRemaining/M.engineStopDuration,
      load=0,throttle=0,stopping=true}
  end
  if M.engineStartRemaining>0 then
    return {pos=state.pos,rpm=0,load=0,throttle=0,starting=true}
  end
  local rpm,gear,speed,gas=engineScalars()
  M.lastEngineAudioRPM=rpm
  return {
    pos=state.pos,rpm=rpm,
    load=clamp(gas*0.87+0.09,0,1),throttle=gas,
    gear=gear,speedMps=speed*50
  }
end

-- HUD telemetry covers chassis/engine state. Driver axes arrive separately.
-- Return scalars without allocating a telemetry record every tick.
function M.getFuelLoad() return state and (math.max(math.abs(inputs.throttle or 0),math.abs(inputs.reverse or 0))) or 0 end
function M.getHudTelemetry()
  if not enabled or not state then return 0,0,0,0,0,0,0,0,0,0,0 end
  local velocity=state.moveSpeed
  local airspeed=math.sqrt(velocity.x*velocity.x+velocity.y*velocity.y+velocity.z*velocity.z)*50
  local tread=state.wheelTreadSpeeds
  local wheelspeed=0
  if tread then
    wheelspeed=(math.abs(tread[1] or 0)+math.abs(tread[2] or 0)+
      math.abs(tread[3] or 0)+math.abs(tread[4] or 0))*0.25
  end
  local left=lighting.indicator=='left' or lighting.indicator=='hazards'
  local right=lighting.indicator=='right' or lighting.indicator=='hazards'
  local rpm,gear=engineScalars()
  return airspeed,wheelspeed,lighting.headlights and 1 or 0,
    (inputs.handbrake>0.5 or state.handbrake) and 1 or 0,
    left and 1 or 0,right and 1 or 0,lighting.indicatorLit() and 1 or 0,
    rpm,gear==0 and -1 or gear,
    state.handling.transmission.numGears,lighting.foglights and 1 or 0
end

-- Read-only manual-car suspension telemetry for the Handling tab. No
-- extra physics sampling and no per-tick diagnostic allocations.
function M.getHandlingTelemetry()
  if not state then return nil end
  local h=handlingSource or state.handling or {}
  local rows={}
  local labels={'FL','RL','FR','RR'}
  for i=1,4 do
    local c=ground.contacts[i]
    rows[i]={wheel=labels[i],grounded=c and c.hit==true or false,
      compression=c and c.compression or 0,
      rawCompression=c and c.rawCompression or 0,
      surfaceSinkM=c and c.surfaceSinkM or 0,
      springLimit=state.springLimits and state.springLimits[i] or 0,
      surfaceId=c and c.surfaceId or 0,
      material=c and c.surfacePaint or nil,
      layer=c and c.surfaceLayer or nil,
      source=c and c.surfaceSource or nil,
      reason=c and c.surfaceReason or nil,
      contactZ=c and c.point and c.point.z or nil,
      terrainHeight=c and c.surfaceTerrainHeight or nil,
      heightDifference=c and c.surfaceHeightDifference or nil,
      rayZ=c and c.surfaceRayZ or nil,
      rayDelta=c and c.surfaceRayDelta or nil,
      rayObjectClass=c and c.surfaceRayObjectClass or nil,
      rayObjectId=c and c.surfaceRayObjectId or nil}
  end
  return {handlingId=tostring(h.name or ''),springForce=h.suspensionForce,
    suspensionDamping=h.suspensionDamping,suspensionBias=h.suspensionBias,
    suspensionAntiDive=h.suspensionAntiDive,
    upperLimit=h.suspensionUpperLimit,lowerLimit=h.suspensionLowerLimit,
    mass=state.mass,turnMass=state.turnMass,wheels=rows}
end

function M.estimateStraightLinePerformance()
  return core.estimateStraightLinePerformance(state)
end

function M.getModel() return activeModel or chosenVehicleModel or 'none' end

function M.getManagerStatus()
  return {model=M.getModel(),
    active=enabled and state~=nil,waterDisabled=state and state.waterDisabled==true,disabled=M.disabled,cameraEnabled=camera.enabled,
    visualMode=presentation.visualMode,visualObjects=#scene.objects,visualError=visualError}
end

function M.getSnapshot()
  local damageSnapshot=damageClosures.snapshot()
  local contacts=0
  for i=1,4 do if ground.contacts[i] and ground.contacts[i].hit then contacts=contacts+1 end end
  local speed=state and core.V.len(state.moveSpeed)*50*3.6 or 0
  local braking,reversing=lighting.signals(state,inputs)
  return {
    active=state~=nil,
    position=state and {state.pos.x,state.pos.y,state.pos.z} or nil,
    enabled=enabled,
    collisionCapture=manualCapture.status(),
    profile=handlingSource and handlingSource.name or "none",
    synthetic=handlingSource and handlingSource.name=="PROC_TEST" or false,
    speedKmh=speed,
    gear=state and state.currentGear or 0,
    contacts=contacts,
    ticks=totalTicks,
    droppedTicks=droppedTicks,
    physicsHz=PHYSICS_HZ,
    debug=debugEnabled,
    colBodyGroundSupports=ground.hits,
    trafficCollisionResponses=collisionBridge.hits(),
    driveType=handlingConverted and handlingConverted.driveType or "-",
    mass=handlingConverted and handlingConverted.mass or 0,
    visualMode=presentation.visualMode,
    closureHinges=damageSnapshot.closureHinges,
    closureBreakables=damageSnapshot.closureBreakables,
    closureSwingingCount=damageSnapshot.closureSwingingCount,
    closureSleepingCount=damageSnapshot.closureSleepingCount,
    closureRendering=damageSnapshot.closureRendering,
    damageSensors=damageSnapshot.damageSensors,
    damageImpacts=damageSnapshot.damageImpacts,
    damage=damageSnapshot.damage,
    visualObjectCount=#scene.objects,
    visualError=visualError,
    visualTriangles=visualTriangles,
    visualSubmeshes=visualSubmeshes,
    visualParts=visualParts,
    wheelVisuals=manualHybridCar and #presentation.wheelVisuals or (#scene.objects>1 and 4 or 0),
    wheelRadius=activeVehicle and activeVehicle.radius,
    steerDegrees=state and math.deg(state.effectiveSteerAngle or state.steerAngle or 0) or 0,
    renderPrediction=not rawPhysicsPresentation,
    rawPhysicsPresentation=rawPhysicsPresentation,
    collisionReplyLatencyMs=collisionBridge.latencyMs(),
    renderAheadMs=rawPhysicsPresentation and 0 or accumulator*1000,
    wheelVisualLocalSuspension=presentation.visualMode=="catalog" or presentation.visualMode=="hybrid",
    cameraEnabled=camera.enabled,
    cameraMode=camera.mode,
    cameraExternalModeName=camera.externalModeName,
    cameraExternalTargetActive=camera.enabled and camera.mode=="envTrafficOrbit",
    cameraOrbitSupport=carCamera.hasOrbitSupport(),
    cameraError=camera.error,
    lastError=lastError,
    vehicleModel=activeVehicle and activeModel or chosenVehicleModel or 'none' ,
    vehiclePath=chosenVehiclePath,
    vehicleName=activeVehicle and activeVehicle.name or chosenVehicleName or 'Catalog vehicle' ,
    geometryVariantDae=activeDae,
    geometryVariantId=activeVariantId,
    geometryVariantIndex=activeVariantIndex,
    geometryVariantCount=activeVehicle and #(activeVehicle.daeVariants or {}) or 0,
    selectedExtras=activeExtras,
    extraCombinationCount=activeVehicle and activeVehicle.extraCombinations and #activeVehicle.extraCombinations or 0,
    glowMaterialCount=materialsOwner.glowCount(),
    lampBraking=braking,
    lampReversing=reversing,
    headlightsOn=lighting.headlights,
    foglightsOn=lighting.foglights,
    indicator=lighting.indicator,
    indicatorLit=lighting.indicator~='off' and lighting.indicatorLit(),
    emergencyLightsOn=lighting.emergencyEnabled,
    emergencyLightConeAngle=lighting.getEmergencyLightConeAngle(),
    emergencyLightOriginOffset=lighting.getEmergencyLightOriginOffset(),
    emergencyLightMode=lighting.getEmergencyLightMode(),
    emergencyLightsAvailable=lighting.controller~=nil,
    emergencyLightsChannels=lighting.controller and lighting.controller.config.visibleCount or 0,
    emergencyLightsTotal=lighting.controller and lighting.controller.config.count or 0,
    emergencySpotlightAuthoredDirections=lighting.controller and lighting.controller.config.authoredDirections or 0,
    emergencySpotlightPositionedEmitters=lighting.controller and lighting.controller.config.positionedEmitters or 0,
    emergencyLightsError=activeVehicle and activeVehicle.sirenError,
    inputThrottle=inputs.throttle,inputReverse=inputs.reverse,inputBrake=inputs.brake,
    inputLeft=inputs.left,inputRight=inputs.right,inputHandbrake=inputs.handbrake,
  }
end

return M
end
local singleton=makeInstance(0)
function singleton.new(instanceId)
  if not instanceId or instanceId<1 then error("GELua.new requires unique positive ID") end
  return makeInstance(instanceId)
end
return singleton
