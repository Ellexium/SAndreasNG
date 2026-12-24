-- EnvTraffic V029A autonomous GTA SA traffic fleet + pooled VLUA backend.
-- V029I: restored V029D conservative swept predictor. V029E route diagnostics and PM transform gating preserved.
-- V034: LuaJIT-safe segmented fleet snapshot. V037: single configurable PM filter. V041: worker pose prediction.
--
-- Every car in this module is a render-only BeamNG ProceduralMesh driven by the
-- lightweight GTA SA automobile solver. BeamNG's navigation graph supplies road
-- geometry only; BeamNG vehicle AI and hidden/ghost vehicles are not used.

local M={}
local ambientStartup=require("envTraffic/diagnostics/ambientStartup")
-- Native BeamNG getters stay inside pcall, including userdata lookup errors.
-- Reuse these functions instead of creating callbacks in population hot paths.
local function getPlayerPosition(veh) return veh:getPosition() end
local function getPlayerDirection(veh) return veh:getDirectionVector() end
local function getPlayerVelocity(veh) return veh:getVelocity() end
local vehicleResources=require("envTraffic/fleet/vehicleResources")
local terrainContacts=require("envTraffic/physics/fleetGroundContacts")
local fleetVisuals=require("envTraffic/presentation/fleetVisuals")
local trafficReplay=require('envTraffic/diagnostics/trafficReplay')
local hybridNative=require("envTraffic/presentation/hybridNative")
local ambientDamage=require("envTraffic/fleet/ambientDamage")
local registeredDebris=require("envTraffic/physics/generalFragmentManager")
local vehicleHealth=require('envTraffic/physics/vehicleHealth')
local collisionSfx=require("envTraffic/audio/collisionSfx")
local worldCapture=require("envTraffic/diagnostics/worldCollisionCapture")
local skidSfx=require("envTraffic/audio/skidSfx")
local scrapeSfx=require("envTraffic/audio/scrapeSfx")
local customSfx=require("envTraffic/audio/customVehicleSfx")
local glassImpact=require('envTraffic/audio/glassImpact')
local fleetTelemetry=require("envTraffic/diagnostics/fleetTelemetry")
local surfaceHeight=terrainContacts.surfaceHeight
local buildContacts=terrainContacts.buildContacts
local lightTireInput=terrainContacts.lightTireInput
local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end

local core=require("envTraffic/physics/geRuntime")
local manualVehicle=require("envTraffic/manual/manualVehicle")
local ai=require("envTraffic/ai/driver")

local intelligenceZone=require("envTraffic/traffic/intelligenceZone")
local presentationLod=require("envTraffic/presentation/lod")
local driverFocus=require("envTraffic/traffic/driverFocus")
local signalCompliance=require("envTraffic/traffic/signalCompliance")


local glow=require("envTraffic/presentation/vehicleLighting")
local sceneFolders=require("envTraffic/presentation/sceneFolders")
local spotlights=require("envTraffic/presentation/spotlights")
local vluaBridge=require("envTraffic/bridge/workerBridge")
local population=require("envTraffic/traffic/populationManager")
local parking=require("envTraffic/traffic/parkingSlots")

local emergencyRecycle=require("envTraffic/traffic/emergencyRecycle")
local profiler=require("envTraffic/diagnostics/profiler")
local spawnTrace=require("envTraffic/diagnostics/spawnTrace")
local poseTrace=require("envTraffic/diagnostics/poseTrace")
local catalog=require("envTraffic/catalog/catalog")
local roadPolicy=require("envTraffic/traffic/roadPolicy")
local routeRecovery=require("envTraffic/traffic/routeRecovery")
local externalProxies=require("envTraffic/bridge/externalTrafficProxies")
local handoffTimeline=require("envTraffic/presentation/handoffTimeline")
local V=core.V

local TAG="EnvTrafficSAFleet"
local PHYSICS_HZ=30
local PHYSICS_DT=1/PHYSICS_HZ
local GTA_DT=50/30
local MAX_STEPS_PER_FRAME=5
local DEFAULT_COUNT=4
local MAX_CARS=200

local SPAWN_CLEARANCE=0.83
local TWO_PI=math.pi*2
-- VLUA render latency is owned by the shared worker pose timeline.

local cars={}
local missionStash
local movingCars={}
local activeCars={}
local parkedCars={}
local parkedAccumulator=0

local populationMode=false
local populationAccumulator=0
local populationProtectedCarId=nil
local populationForceRecycle=false
local populationClock=0
-- Low-frequency admission scheduling, not per-vehicle or physics work.
local populationMovementBias=0
local populationWorkCycle=0
local reserveSelectionCursor=0 -- round-robin through dormant identities for vehicle variety
local reserveRetryAfter=0 -- failed model swap may retry, without repeated 2Hz search overhead
local intelligenceEligibleCars=0
local manualCarId=nil
local manualSignalFrame
local nextCarId=1 -- IDs never reused inside a live carrier
local manualInputs={throttle=0,reverse=0,brake=0,left=0,right=0,handbrake=0}
local function clearManualInputs()
  for k in pairs(manualInputs) do manualInputs[k]=0 end
end
-- Pauses are independent per logical traffic car; driver/camera ownership remains exclusive.
local function copyPoseVector(dst,src)
  dst.x,dst.y,dst.z=src.x,src.y,src.z
end
local function zeroVector(v)
  if v then v.x,v.y,v.z=0,0,0 end
end
local function parkPausedCar(car)
  local s=car and car.state
  local a=car and car._pauseAnchor
  if not s or not a then return end
  copyPoseVector(s.pos,a.pos)
  copyPoseVector(s.right,a.right)
  copyPoseVector(s.forward,a.forward)
  copyPoseVector(s.up,a.up)
  zeroVector(s.moveSpeed);zeroVector(s.turnSpeed)
  zeroVector(s.frictionMoveSpeed);zeroVector(s.frictionTurnSpeed)
  s.gasPedal=0;s.brakePedal=0;s.handbrake=false
  if car.controls then
    car.controls.drive=0;car.controls.brake=0;car.controls.steer=0;car.controls.handbrake=false
  end
end
local function pausePose(s)
  return {pos=V.new(s.pos.x,s.pos.y,s.pos.z),right=V.new(s.right.x,s.right.y,s.right.z),
    forward=V.new(s.forward.x,s.forward.y,s.forward.z),up=V.new(s.up.x,s.up.y,s.up.z)}
end
local function manualControls(out)
  out=out or {}
  out.drive=clamp(manualInputs.throttle-manualInputs.reverse,-1,1)
  out.brake=clamp(manualInputs.brake,0,1)
  out.steer=clamp(manualInputs.left-manualInputs.right,-1,1)
  out.handbrake=manualInputs.handbrake>0.5
  return out
end
fleetVisuals.bindCars(cars)
local enabled=false
local accumulator=0
local totalTicks=0
local droppedTicks=0
local debugEnabled=false -- opt-in; drawing debug geometry costs real frame time
local debugDummiesEnabled=false -- opt-in DFF dummy names and positions
local debugPreviewOnlyCarId=nil -- nil: every car; number: attached SAndreas Orbit car only
-- Authoritative stationary history (0.5s samples) gates expensive lane
-- offset searches; significant displacement resets eligibility.


-- Bounded diagnostic history resets with the GELua profiler, not with each preview.
local lastError=nil
local routeIsRoad=false
local routeError=nil
local initialRouteLengthMeters=0
local requestedSpawnDistanceMeters=0
local initialCloseSpawnPairs=0
local initialMinimumSpawnGapMeters=0
local backendMode="vlua"
local backendClock=0
local damageContactsReceived=0
local damageContactsRejected=0
local soundDelivery={received=0,direct=0,authorized=0,blocked=0,invalid=0,played=0,filtered=0}
local directDamageContacts=0
local ambientPairDamageContacts=0
local worldDamageContacts=0
local routeSchedule={cursor=0,budget={remaining=2},liveBudget={remaining=1}}
local onVluaCollisionSounds


-- Real contact events are produced only by player/BeamNG/GELua contacts or
-- ambient pairs with a live interaction window. No ambient-ambient sensor pass
-- is performed when both participants are untouched.
function M.onVluaDamageContacts(carrierId,rows,soundRows)
  if backendMode~='vlua' or type(rows)~='table' then return false end
  local grouped={}
  for i=1,math.min(#rows,64) do
    local row=rows[i]
    if type(row)=='table' then
      local id,epoch=tonumber(row[1]),tonumber(row[2])
      local car=nil
      for j=1,#cars do if cars[j].id==id then car=cars[j];break end end
      if car and not car.dormant and not car.paused and car._hybridEnabled and
          (car._populationEpoch or 0)==epoch and
          vluaBridge.ownsDamageJob(carrierId,id) then
        local source=tonumber(row[10]) or 0
        if source~=0 and source~=1 and source~=2 and source~=3 then
          damageContactsRejected=damageContactsRejected+1
        elseif source==2 and not (car._playerInteracted and
            (car._playerInteractedUntil or 0)>backendClock) then
          damageContactsRejected=damageContactsRejected+1
        else
        if source==1 or source==3 then
          if source==1 then directDamageContacts=directDamageContacts+1 end
          car._playerInteracted=true
          if not car._playerInteractedPermanent then
            car._playerInteractedUntil=backendClock+5
          end
          car._rollRecoveryLocked=true
        elseif source==2 then
          worldDamageContacts=worldDamageContacts+1
        elseif source==0 then
          ambientPairDamageContacts=ambientPairDamageContacts+1
        end
        if source~=3 then
          local batch=grouped[id]
          if not batch then batch={car=car,rows={}};grouped[id]=batch end
          batch.rows[#batch.rows+1]={row[3],row[4],row[5],row[6],row[7],row[8],row[9],nil,nil,
            source==1 and 1 or source==0 and 3 or 0}
          damageContactsReceived=damageContactsReceived+1
        end
        end
      else
        damageContactsRejected=damageContactsRejected+1
      end
    end
  end
  onVluaCollisionSounds(carrierId,soundRows)
  for _,batch in pairs(grouped) do
    ambientDamage.contacts(batch.car,batch.rows,backendClock)
  end
  return true
end
function M.getCollisionSoundDelivery()
  local copy={}
  for k,v in pairs(soundDelivery) do copy[k]=v end
  return copy
end
-- Direct physical impact audio is independent of part damage. Only the worker's
-- actual GELua/Atlas contact solver can mark an external sound packet.
onVluaCollisionSounds=function(carrierId,rows)
  if backendMode~='vlua' or type(rows)~='table' then return false end
  for i=1,math.min(#rows,48) do
    local row=rows[i]
    soundDelivery.received=soundDelivery.received+1
    local id,epoch=type(row)=='table' and tonumber(row[1]),type(row)=='table' and tonumber(row[2])
    local peerId,peerEpoch=type(row)=='table' and tonumber(row[9]),type(row)=='table' and tonumber(row[10])
    local origin=type(row)=='table' and tonumber(row[11])
    local traceAudio=worldCapture.matches('traffic',id)
    local function audioDelivery(reason)
      if traceAudio then worldCapture.record('AUDIO','collision_sfx_delivery',{reason=reason,source='vlua:'..tostring(id),carrierId=carrierId,origin=origin,impulseNs=type(row)=='table' and row[6],speedMps=type(row)=='table' and row[7]}) end
    end
    if not (id and epoch and peerId and peerEpoch) or
        (origin~=0 and origin~=1) or (origin==1 and (peerId~=0 or peerEpoch~=0)) then
      soundDelivery.invalid=soundDelivery.invalid+1
      audioDelivery("invalid_packet_fields")
    else
      local car=nil
      for j=1,#cars do if cars[j].id==id then car=cars[j];break end end
      if not car or car.dormant or car.paused or
          (car._populationEpoch or 0)~=epoch or not vluaBridge.ownsDamageJob(carrierId,id) then
        soundDelivery.invalid=soundDelivery.invalid+1
        audioDelivery("stale_or_unowned_vehicle")
      else
        local direct=origin==1
        local authorized=car._playerInteracted and
          (car._playerInteractedUntil or 0)>backendClock
        local peerState
        if peerId>0 then
          for k=1,#cars do
            local peer=cars[k]
            if peer.id==peerId then
              if (peer._populationEpoch or 0)==peerEpoch and not peer.dormant and not peer.paused
                  and vluaBridge.ownsDamageJob(carrierId,peerId) then
                peerState=peer.state
                authorized=authorized or (peer._playerInteracted and (peer._playerInteractedUntil or 0)>backendClock)
              end
              break
            end
          end
        end
        if direct or authorized then
          vehicleHealth.collision(car,tonumber(row[7]) or 0,car.state and car.state.mass,
            'collisionTraffic',backendClock,function() M.setDisabled(car.id,true) end)
          audioDelivery("authorized_for_mixer")
          if direct then soundDelivery.direct=soundDelivery.direct+1
          else soundDelivery.authorized=soundDelivery.authorized+1 end
          -- Authoritative worker world/pair contact: repeated contacts can
          -- maintain a single scrape loop without creating impact retriggers.
          if (tonumber(row[7]) or 0)>.65 and (tonumber(row[6]) or 0)>0 then
            scrapeSfx.observe('fleet-body:'..id,tonumber(row[3]) or car.state.pos.x,
              tonumber(row[4]) or car.state.pos.y,tonumber(row[5]) or car.state.pos.z,
              math.min(40,tonumber(row[7]) or 0),1,false)
          end
          if collisionSfx.hit('vlua:'..id,row[3],row[4],row[5],row[6],row[7],row[8],car.state,peerState) then
            soundDelivery.played=soundDelivery.played+1
          else
            soundDelivery.filtered=soundDelivery.filtered+1
          end
          if car.state and car._hybridEnabled then
            glassImpact.onBodyContacts(car,car.state,
              {{row[3],row[4],row[5],row[6],0,0,row[7]}},backendClock)
          end
        else
          soundDelivery.blocked=soundDelivery.blocked+1
          audioDelivery("not_player_authorized")
        end
      end
    end
  end
  return true
end
-- Worker pose-vector normalization belongs to packet ingestion, not rendering.
local function normalizedInto(dst,x,y,z)
  local len=math.sqrt(x*x+y*y+z*z)
  if len<1e-12 then dst.x,dst.y,dst.z=0,0,0
  else dst.x,dst.y,dst.z=x/len,y/len,z/len end
end




function M.getAmbientDamageSnapshot()
  local touched,armed,damaged,open=0,0,0,0
  local precreated,renderReady,closurePMs,preparationMs=0,0,0,0
  local sensorMatches,damageSwitches,popReleases=0,0,0
  for _,car in ipairs(cars) do
    if car._ambientImpactControl then
      touched=touched+1
      local c=car._ambientImpactControl
      if c.prepared then precreated=precreated+1 end
      if c.renderer.warmup and c.renderer.warmup.status=='ready' then renderReady=renderReady+1 end
      closurePMs=closurePMs+(c.renderer.created or 0)
      preparationMs=preparationMs+(c.renderer.warmup and c.renderer.warmup.preparationMs or 0)
      sensorMatches=sensorMatches+(c.impact.matched or 0)
      damageSwitches=damageSwitches+(c.impact.damageChanges or 0)
      popReleases=popReleases+(c.impact.popReleases or 0)
    end
    if car._playerInteracted then armed=armed+1 end
    if car._hybridDamage then
      for _,state in pairs(car._hybridDamage) do if state then damaged=damaged+1 end end
    end
    local c=car._ambientImpactControl
    if c then open=open+c.swing.count end
  end
  return {received=damageContactsReceived,rejected=damageContactsRejected,
    touched=touched,armed=armed,damagedParts=damaged,releasedClosures=open,windowSeconds=5,
    precreated=precreated,renderReady=renderReady,closurePMs=closurePMs,preparationMs=preparationMs,
    directContacts=directDamageContacts,ambientPairContacts=ambientPairDamageContacts,
    worldContacts=worldDamageContacts,
    sensorMatches=sensorMatches,damageSwitches=damageSwitches,popReleases=popReleases}
end
function M.setVisualExperimentMode(mode) return fleetVisuals.setVisualExperimentMode(mode) end
-- Opt-in manual probe: change the native damage state of one traffic car.
function M.setHybridDamage(carId,part,damaged)
  carId=tonumber(carId)
  if not carId then return false,'invalid vehicle id' end
  for i=1,#cars do
    local car=cars[i]
    if car.id==carId then
      if not car._hybridEnabled then return false,'car is not using hybrid renderer' end
      return fleetVisuals.setHybridDamage(car,tostring(part or ''),damaged)
    end
  end
  return false,'vehicle not found'
end
function M.getVisualExperimentMode() return fleetVisuals.getVisualExperimentMode() end
function M.setTransformGateEnabled(enabled) return fleetVisuals.setTransformGateEnabled(enabled) end
function M.setStationaryThrottleEnabled(v) return fleetVisuals.setStationaryThrottleEnabled(v) end
function M.setStationaryThrottleThreshold(cm) return fleetVisuals.setStationaryThrottleThreshold(cm) end
function M.setStationaryThrottleThresholdFtS(ft) return fleetVisuals.setStationaryThrottleThresholdFtS(ft) end
function M.setStationaryThrottleHz(hz) return fleetVisuals.setStationaryThrottleHz(hz) end
function M.resetStationaryThrottleCounters() return fleetVisuals.resetStationaryThrottleCounters() end

local function playerBasis()
  local p=V.new(0,0,3)
  local f=V.new(0,1,0)
  local procedural=driverFocus.active()
  if procedural then
    local s=procedural.state
    p=V.new(s.pos.x,s.pos.y,s.pos.z)
    local dir=s.forward
    f=V.new(dir.x,dir.y,0)
  else
    local veh=be and be:getPlayerVehicle(0)
    if veh then
      local okPos,vp=pcall(getPlayerPosition,veh)
      if okPos and vp then p=V.new(vp.x,vp.y,vp.z) end
      local okF,vf=pcall(getPlayerDirection,veh)
      if okF and vf then f=V.new(vf.x,vf.y,vf.z) end
    end
  end
  f.z=0;f=V.norm(f)
  if V.lenSq(f)<0.5 then f=V.new(0,1,0) end
  return p,f
end

-- The player-relative population follows the attached manual driver's pose,
-- heading and velocity (including helicopters and manual fleet cars).
-- Camera-relative presentation and audio still use actual camera position.
local function playerPopulationFocus()
  local pos,facing=playerBasis()
  local procedural,kind=driverFocus.active()
  local speed=0
  if procedural then
    local s=procedural.state
    local v=s.moveSpeed
    if v then
      local vx,vy=(v.x or 0)*50,(v.y or 0)*50
      speed=math.sqrt(vx*vx+vy*vy)
      if speed>3 then pos.forward=V.new(vx/speed,vy/speed,0) end
    end
  else
    local veh=be and be:getPlayerVehicle(0)
    if veh then
      local ok,v=pcall(getPlayerVelocity,veh)
      if ok and v then
        speed=math.sqrt(v.x*v.x+v.y*v.y)
        if speed>3 then pos.forward=V.new(v.x/speed,v.y/speed,0) end
      end
    end
  end
  pos.roadFacing=facing
  pos.speedMps=speed
  pos.directionBias=clamp((speed-2)/11,0,1)
  return pos
end

local function cruiseForCar(i)
  -- Intentionally varied. The lead car is slower so the first fleet run exercises
  -- the recovered GTA-style car-following predictor immediately.
  if i==1 then return 9.5 end
  local seq={13.5,12.0,14.5,11.5,15.0,13.0}
  return seq[((i-2)%#seq)+1]
end

local function makeCar(id,path,isRoad,spawnDistance,assets,opts)
  opts=opts or {}
  local selected=opts.selectedVehicle or vehicleResources.pickVehicle()
  if not selected then error("No usable enabled vehicle selected") end
  local def,why=catalog.forSpawn(selected.def)
  if not def then error(why) end
  assets=selected.assets
  -- Last-line admission guard: a shared convoy or dormant reserve route must
  -- be legal for THIS vehicle's own JSON classification before any PM is built.
  if isRoad then
    local data=map and map.getMap and map.getMap()
    local legal,reason=roadPolicy.validatePath(def.roadClass,path,data and data.nodes,nil)
    if not legal then error('Vehicle '..def.model..' refused prohibited spawn route: '..tostring(reason)) end
  end
  if not opts.spawnPos then path=ai.selectLanePath(path,id,def.halfWidth) end
  if isRoad then ai.markJunctions(path) end
  local pos,f,pathIndex
  if opts.spawnPos then
    pos=V.new(opts.spawnPos.x,opts.spawnPos.y,opts.spawnPos.z)
    f=V.new(opts.spawnForward.x,opts.spawnForward.y,0)
    pathIndex=2
  else
    pos,f,pathIndex=ai.samplePath(path,spawnDistance)
  end
  local gz=surfaceHeight(pos.x,pos.y,pos.z+5)
  pos.z=(gz or pos.z)+SPAWN_CLEARANCE
  local handling=def.handlingConverted
  if not handling then
    local parsed,err=core.parseHandlingLine(def.handlingLine)
    if not parsed then error('Invalid catalog handling for '..def.model..': '..tostring(err)) end
    handling=core.convertHandlingToGameUnits(parsed)
    def.handlingConverted=handling
  end
  local state=core.newState(handling,pos,f,V.new(0,0,1))
  state.surfaceAdhesion=core.constants.DEFAULT_SURFACE_ADHESION
  local car={
    _inspectorInitialPose=pausePose(state),_inspectorInitialPath=path,
    id=id,state=state,halfWidth=def.halfWidth,halfHeight=def.halfHeight,frontExtent=def.frontExtent,rearExtent=def.rearExtent,
    chassisBottomExtent=def.chassisBottomExtent,chassisTopExtent=def.chassisTopExtent,
    vehicleConfig=def.path,vehicleModel=def.model,vehicleDef=def,roadProfile=def.roadClass,handlingLine=def.handlingLine,
    geometryVariantDae=selected.dae,geometryVariantId=selected.variantId,geometryVariantIndex=selected.variantIndex,
    wheelLocals=def.wheels,wheelRadii=def.radii,wheelRadius=def.radius,
    bodyVisualZOffset=def.originDrop,assets=assets,selectedExtras=selected.extraSelection,
    contacts={},controls={drive=0,brake=0,steer=0,handbrake=false},wheelSpin={0,0,0,0},wheelTreadSpeeds={0,0,0,0},renderPose=nil,
    _ambientPlateCache=opts.ambientPlateCache,
    manualControlled=false,
  }
  car.isTank=def.tankRoadwheels or (def.ide and
    (def.ide.animations=='tank' or def.ide.vehicle_type=='tank')) or false
  car.kind='traffic'
  car.parkedStatus=opts.parked and 31 or nil
  if opts.parked then
    car._driverHeadlights=false
    car._indicatorLeft=false;car._indicatorRight=false;car._indicatorOn=false
    car._brakeLightSignal=false;car._brakeLightPredicted=false
  end
  vehicleHealth.init(car)
  local cruise=opts.cruiseMps or cruiseForCar(id)
  car.ai=ai.newAgent(path,math.max(2,pathIndex),{
    cruiseMps=cruise,
    routeIsRoad=isRoad,
    routeError=opts.routeError or routeError,
  })
  if car.parkedStatus then car.ai.workerStatus='PARKED';car.ai.workerStatusCode=31 end
  local initialSpeed=tonumber(opts.initialSpeedMps)
  if initialSpeed and initialSpeed>0 then
    state.moveSpeed=V.mul(f,initialSpeed/50)
  end
  fleetVisuals.createCarVisual(car,assets)
  return car
end

local function clearCars()
  -- Reusable index buffers must not retain destroyed car assets or stale fleet
  -- references across resets, especially when switching simulation backends.
  for i=#cars,1,-1 do
    skidSfx.remove('vlua:'..cars[i].id)
    scrapeSfx.remove('fleet-body:'..cars[i].id)
    fleetVisuals.deleteCarVisual(cars[i],true)
    sceneFolders.destroyVehicle(cars[i].sceneFolder)
    cars[i].sceneFolder=nil
    cars[i]=nil
  end
  hybridNative.sweepCustomSkins()
end


function M.destroy(preserveCollisionCarrier)
  local wasAmbient=populationMode
  missionStash=nil
  damageContactsReceived=0;damageContactsRejected=0
  directDamageContacts=0;ambientPairDamageContacts=0;worldDamageContacts=0
  populationMode=false
  populationAccumulator=0
  routeSchedule.cursor=0
  populationProtectedCarId=nil
  populationForceRecycle=false
  populationClock=0
  populationMovementBias=0;populationWorkCycle=0;reserveSelectionCursor=0;reserveRetryAfter=0
  population.reset()
  movingCars={};parkedCars={};parkedAccumulator=0
  for i=#activeCars,1,-1 do activeCars[i]=nil end
  manualCarId=nil
  nextCarId=1
  clearManualInputs()
  signalCompliance.reset()
  intelligenceEligibleCars=0
  spotlights.clearFleet()
  handoffTimeline.reset()
  if preserveCollisionCarrier then
    for _,car in ipairs(cars) do vluaBridge.removeCar(car.id) end
  else
    vluaBridge.destroy()
  end
  clearCars()
  vehicleResources.clearRuntimeMaterials()
  enabled=false
  accumulator=0
  totalTicks=0
  droppedTicks=0
  initialRouteLengthMeters=0
  requestedSpawnDistanceMeters=0
  initialCloseSpawnPairs=0
  initialMinimumSpawnGapMeters=0
  fleetVisuals.reset()
  backendMode="vlua"
  backendClock=0
  if wasAmbient then guihooks.trigger('EnvTrafficTrafficChanged') end
end

-- Evaluate convoy route geometry BEFORE creating any PMs or VLUA jobs.
-- A BeamNG graph path may terminate before the requested distance; samplePath
-- otherwise returns the same end position for every remaining traffic car.
-- Re-roll short/folded routes instead of silently spawning stacked cars.
local function sampleConvoyLayout(path,count,gap)
  local length=0
  for i=1,#path-1 do
    length=length+V.len(V.sub(path[i+1].pos,path[i].pos))
  end
  local samples={}
  local minGap=math.huge
  local closePairs=0
  local closeDistance=math.max(4.5,vehicleResources.poolMaxLength()+0.5)
  local closeSq=closeDistance*closeDistance
  for i=1,count do
    local d=16.0+(count-i)*gap
    local pos=select(1,ai.samplePath(path,d))
    for _,prev in ipairs(samples) do
      local dx=pos.x-prev.x
      local dy=pos.y-prev.y
      local dz=pos.z-prev.z
      local dsq=dx*dx+dy*dy+dz*dz
      if dsq<minGap*minGap then minGap=math.sqrt(dsq) end
      if dsq<closeSq then closePairs=closePairs+1 end
    end
    samples[#samples+1]=pos
  end
  if #samples<2 then minGap=0 end
  return length,closePairs,minGap
end

local function buildConvoyRoute(origin,forward,count,gap,routeDistance,roadProfile,halfWidth)
  local requiredDistance=16.0+(count-1)*gap
  local best,bestRoad,bestErr,bestLength,bestPairs,bestGap,bestScore
  -- Additional nav-graph rolls run only when a generated path is too short
  -- or overlaps itself at vehicle spawn positions.
  for attempt=1,4 do
    local randomization=({0.38,0.27,0.49,0.33})[attempt]
    local path,isRoad,err=ai.buildRoute(origin,forward,routeDistance,randomization,1,halfWidth,roadProfile,false)
    if not isRoad then path=ai.straightPath(origin,forward,routeDistance) end
    local length,pairs,minGap=sampleConvoyLayout(path,count,gap)
    local shortage=math.max(0,requiredDistance+1-length)
    local score=shortage*10000+pairs*1000
    if not best or score<bestScore then
      best,bestRoad,bestErr,bestLength,bestPairs,bestGap,bestScore=path,isRoad,err,length,pairs,minGap,score
    end
    if score==0 or not isRoad then break end
  end
  if bestLength+1<requiredDistance then
    error(string.format('Navigation route is too short for %d cars (%.0fm available vs %.0fm required). Try fewer cars or a different location.',count,bestLength,requiredDistance))
  end
  if bestPairs>0 then
    log('W',TAG,string.format('Initial convoy has %d close spawn-position pairs, shortest %.1fm; route was retried for safer placement.',bestPairs,bestGap))
  end
  initialRouteLengthMeters=bestLength
  requestedSpawnDistanceMeters=requiredDistance
  initialCloseSpawnPairs=bestPairs
  initialMinimumSpawnGapMeters=bestGap
  return best,bestRoad,bestErr
end

function M.spawnVlua(count)
  count=clamp(math.floor(tonumber(count) or DEFAULT_COUNT),1,MAX_CARS)
  M.destroy()
  backendMode="vlua"
  backendClock=0
  lastError=nil
  local ok,err=pcall(function()
    local usable,aerr=vehicleResources.buildSelectedPool(fleetVisuals.getVisualExperimentMode()=="hybrid")
    if not usable then error(aerr) end
    -- Production cars are initialized exclusively from their catalog descriptor.
    -- An optional explicit test handling override is not a fleet-wide seed.
    local p,f=playerBasis()
    local gap=math.max(15,vehicleResources.poolMaxLength()+5)
    local routeDistance=math.max(1200,16+(count-1)*gap+650)
    local selectedVehicles={}
    local roadProfile={big=false,metadataMissing=false,offroadSpecial=true}
    local width=0
    for i=1,count do
      local selected=vehicleResources.pickVehicle()
      if not selected then error('No eligible vehicle definition for traffic pool') end
      selectedVehicles[i]=selected
      local profile=selected.def.roadClass or {}
      roadProfile.big=roadProfile.big or profile.big==true
      roadProfile.metadataMissing=roadProfile.metadataMissing or profile.metadataMissing==true
      roadProfile.offroadSpecial=roadProfile.offroadSpecial and profile.offroadSpecial==true
      width=math.max(width,selected.def.halfWidth or 1)
    end
    local path,isRoad,rerr=buildConvoyRoute(p,f,count,gap,routeDistance,roadProfile,width)
    if not isRoad then error('No legal road for selected fleet: '..tostring(rerr)) end
    routeIsRoad=isRoad
    routeError=rerr
    local base=16.0
    for i=1,count do
      local d=base+(count-i)*gap
      local car=makeCar(i,path,isRoad,d,nil,{selectedVehicle=selectedVehicles[i]})
      car.externalLastSeen=0
      cars[#cars+1]=car
    end
    nextCarId=count+1
    enabled=true
    accumulator=0
    totalTicks=0
    droppedTicks=0
    fleetVisuals.prepareReveal()
    fleetVisuals.queueFleetWarmup(cars)
    -- The render loop publishes the first camera-validated pose. Do not reveal
    -- an initial out-of-frustum model at the origin or flash its wheel PMs.
    vluaBridge.start(cars,nil,false)
  end)
  if not ok then
    lastError=tostring(err)
    M.destroy()
    log("E",TAG,"VLUA traffic spawn failed: "..lastError)
    return false,lastError
  end
  local vs=vluaBridge.getSnapshot()
  log("I",TAG,string.format("spawned %d ProceduralMesh traffic cars across %d pooled VLUA carrier workers",#cars,vs.physicalTarget or 0))
  return true
end

-- V164 ambient population: fleet objects, PMs and worker assignments remain
-- persistent for this run. Every active car has an independent road route.
local function startFleetWorker()
  fleetVisuals.prepareReveal()
  local warming=fleetVisuals.queueFleetWarmup(cars)
  if ambientStartup.active then ambientStartup.expect(cars,fleetVisuals.getVisualExperimentMode(),warming) end
  vluaBridge.start(cars,nil,false)
end

function M.spawnAmbient(pool, onlyPath, startDisabled)
  pool=clamp(math.floor(tonumber(pool) or population.getSettings().pool),1,MAX_CARS)
  M.destroy()
  reserveSelectionCursor=0;reserveRetryAfter=0
  backendClock=0;lastError=nil
  local started,reason=population.begin(pool)
  if not started then lastError=reason;return false,reason end
  local ok,err=pcall(function()
    local usable,aerr=vehicleResources.buildSelectedPool(fleetVisuals.getVisualExperimentMode()=="hybrid",onlyPath)
    if not usable then error(aerr) end
    -- Production cars are initialized exclusively from their catalog descriptor.
    -- An optional explicit test handling override is not a fleet-wide seed.
    local primary=playerPopulationFocus()
    local p=primary
    if not population.refreshSafety() then error('Player or camera references unavailable for ambient placement') end
    population.setFocus(p)
    local reserves={}
    local graphData=map and map.getMap and map.getMap()
    local nodes=graphData and graphData.nodes
    local function compatibleRoute(slot,def)
      if not slot or not slot.path or not nodes then return false end
      return roadPolicy.validatePath(def.roadClass,slot.path,nodes,nil)
    end
    local desired=population.target()
    local initialPressure=population.forwardPressure()/100
    ambientStartup.call("fleet.initialRoadAllocation",function()
    for i=1,pool do
      p=population.distributionFocus(primary,i)
      local selected=vehicleResources.pickVehicle()
      if not selected then error('No eligible vehicle definition for traffic pool') end
      local def=selected.def
      -- Pick independent roads for active cars, not a single shared convoy.
      -- Unplaced reservations are retained as genuinely dormant pool members.
      local slot
      local reserveRoute=nil
      if i<=desired then
        spawnTrace.initialDemand()
        local forwardSeed=population.forwardSpawningActive(p) and i<=math.max(6,math.floor(desired*(.25+.43*initialPressure)))
        slot=population.findSlot(p,cars,i,def.halfWidth,true,nil,forwardSeed and 'forward' or nil,def.roadClass)
        if not slot and forwardSeed then slot=population.findSlot(p,cars,i,def.halfWidth,true,nil,nil,def.roadClass) end
      end
      if slot then
        reserves[#reserves+1]={slot=slot,selected=selected}
      else
        -- Reuse ONLY a reserve whose whole graph route passes the selected
        -- vehicle's JSON size/width/drivability policy. SR24 blindly reused
        -- the first vehicle's reserve, including small-car routes for trucks.
        local reserve
        for j=1,#reserves do
          if compatibleRoute(reserves[j].slot,def) then reserve=reserves[j];break end
        end
        if not reserve then
          -- Bounded independent search for a legal dormant slot for this model.
          for attempt=1,(#reserves==0 and math.max(5,population.regionCount()) or 1) do
            local reserveFocus=population.distributionFocus(primary,i+attempt-1)
            local candidate=population.findSlot(reserveFocus,cars,i,def.halfWidth,true,nil,nil,def.roadClass)
            if candidate and compatibleRoute(candidate,def) then
              reserve={slot=candidate,selected=selected}
              reserves[#reserves+1]=reserve
              break
            end
          end
        end
        if not reserve then
          -- No legal route exists for this size class near the player. Keep
          -- the fleet pool capacity, but replace the unplaceable assignment
          -- with an already admitted vehicle JSON/route pair. NEVER silently
          -- place the big vehicle on a small vehicle's restricted road.
          if #reserves==0 then error('No safe ambient road route near the player') end
          reserve=reserves[1]
          selected=reserve.selected
          def=selected.def
        end
        slot=nil
        reserveRoute=reserve.slot
      end
      local route=slot or reserveRoute
      if not compatibleRoute(route,def) then
        error('Rejected incompatible ambient reserve route for '..tostring(def.model))
      end
      local car=makeCar(i,route.path,true,route.spawnDistance,nil,{selectedVehicle=selected,ambientPlateCache=true})
      car._populationEpoch=0
      if startDisabled then car._manualDisabled=true;car.disabled=true end
      car.dormant=slot==nil
      if slot then population.note('initialPlaced',i) end
      spawnTrace.initialOutcome(slot~=nil,i>desired)
      if car.dormant then
        -- Slot failure and deliberate spare capacity are different states.
        spawnTrace.markDormant(car,i>desired and 'density_reserve' or 'initial_no_safe_slot',populationClock)
        car.paused=true;car._pauseAnchor=pausePose(car.state)
        fleetVisuals.hideDormant(car)
      end
      car.externalLastSeen=0
      cars[#cars+1]=car
      movingCars[#movingCars+1]=car
    end
    end)
    nextCarId=pool+1
    ambientStartup.call("fleet.initialParkingAllocation",function()
    if population.parkedBudget()>0 and parking.refresh() and parking.hasModels() then
      local occupied={}
      for i=1,population.parkedBudget() do
        p=population.distributionFocus(primary,i,true)
        local nearby=parking.nearby(p)
        local template=parking.pickTemplate()
        local def=template.def
        local slot
        for _,candidate in ipairs(nearby) do
          if not occupied[candidate] and parking.fits(candidate,def) then
            local dx,dy,dz=candidate.pos.x-p.x,candidate.pos.y-p.y,candidate.pos.z-p.z
            local dist=dx*dx+dy*dy+dz*dz
            if dist>25 and dist<=parking.placementRadiusSq
              and not population.destinationBlocked(candidate.pos,p,5,true,true)
              and parking.isClear(candidate,cars) then slot=candidate;break end
          end
        end
        local selected,why=vehicleResources.selectCatalogVehicle(def.path,fleetVisuals.getVisualExperimentMode()=='hybrid')
        if not selected then error(why) end
        local place=parking.placement(slot or template.slot,def)
        local car=makeCar(nextCarId,place.path,false,0,nil,{selectedVehicle=selected,parked=true,ambientPlateCache=true,
          spawnPos=place.pos,spawnForward=place.forward,cruiseMps=0})
        car._parkingSlot=slot;car._populationEpoch=0
        car.dormant=slot==nil
        if car.dormant then
          car.paused=true;car._pauseAnchor=pausePose(car.state)
          fleetVisuals.hideDormant(car)
        else occupied[slot]=true end
        car.externalLastSeen=0
        cars[#cars+1]=car;parkedCars[#parkedCars+1]=car
        nextCarId=nextCarId+1
      end
    end
    end)
    routeIsRoad=true;routeError=nil
    enabled=true;populationMode=true
    accumulator=0;totalTicks=0;droppedTicks=0
    local placed=0
    for _,c in ipairs(movingCars) do if not c.dormant then placed=placed+1 end end
    population.setCounts(placed,#movingCars)
    population.forwardStatus(movingCars,population.distributionFocus(primary,1))
    startFleetWorker()
  end)
  if not ok then
    local message=tostring(err)
    M.destroy();lastError=message
    log('E',TAG,'Ambient traffic start failed: '..message)
    return false,message
  end
  log('I',TAG,string.format('Ambient: %d road reserves, %d active target, %d parked pool',#movingCars,population.target(),#parkedCars))
  return true
end

-- A catalogue placement is a persistent world object, not a road-population reservation.
local function cataloguePlacement(def,ignore)
  local p,f=playerBasis()
  if commands.isFreeCamera() then
    local cam=presentationLod.camera()
    if cam then
      p=cam.pos
      local horizontal=V.norm(V.new(cam.forward.x,cam.forward.y,0))
      if V.lenSq(horizontal)>0.5 then f=horizontal end
    end
  end
  local radius=math.sqrt(math.max(def.frontExtent,def.rearExtent)^2+def.halfWidth^2)
  local gap=2*radius+2
  for i=0,11 do
    local distance=math.max(8,radius+5)+i*gap
    local pos=V.new(p.x+f.x*distance,p.y+f.y*distance,p.z)
    local clear=true
    for _,other in ipairs(cars) do
      if other~=ignore and not other.dormant then
        local q=other.state.pos
        local dx,dy=pos.x-q.x,pos.y-q.y
        local separation=radius+math.sqrt(math.max(other.frontExtent,other.rearExtent)^2+other.halfWidth^2)+1
        if dx*dx+dy*dy<separation*separation then clear=false;break end
      end
    end
    if clear then return pos,f end
  end
  return nil,'No clear traffic placement ahead'
end

function M.addCatalogueVehicle(path)
  if #cars-#parkedCars>=MAX_CARS then return false,'Fleet vehicle cap reached' end
  local car
  local ok,err=pcall(function()
    local selected,why=vehicleResources.selectCatalogVehicle(path,fleetVisuals.getVisualExperimentMode()=='hybrid')
    if not selected then error(why) end
    local pos,f=cataloguePlacement(selected.def)
    if not pos then error(f) end
    car=makeCar(nextCarId,{},false,0,nil,{selectedVehicle=selected,ambientPlateCache=true,
      spawnPos=pos,spawnForward=f})
  end)
  if not ok then return false,tostring(err) end
  car.catalogueOwned=true
  car._populationEpoch=0
  car._manualDisabled=true;car.disabled=true
  car.externalLastSeen=backendClock
  if #cars==0 then routeIsRoad=false;routeError=nil;lastError=nil end
  cars[#cars+1]=car
  nextCarId=nextCarId+1
  enabled=true;populationMode=true
  startFleetWorker()
  return true,car.id
end

function M.setAmbientSetting(field,value)
  if (field=='pool' or field=='parkedBudget') and population.controls() then
    return false,'Reserve capacity is set when starting ambient traffic; the active target changes live.'
  end
  local ok,why=population.setSettings(field,value)
  guihooks.trigger('EnvTrafficTrafficChanged')
  return ok,why
end
local function parkedCounts(skipRefresh)
  if not skipRefresh then parking.refresh() end
  local target,status=population.parkedBudget(),parking.status()
  local visible,disturbed=0,0
  for _,c in ipairs(parkedCars) do
    if not c.dormant then
      visible=visible+1
      if c.parkedStatus==32 then disturbed=disturbed+1 end
    end
  end
  if population.controls() and target>0 and #parkedCars==0 and not status then
    status='No parked pool allocated for this session; restart traffic to reserve vehicles.'
  end
  return target,visible,disturbed,status,#parkedCars
end
function M.resetParkingSites() parking.reset() end
function M.getAmbientSnapshot()
  local out=population.snapshot()
  out.parkedTarget,out.parkedActive,out.parkedDisturbed,out.parkedStatus,out.parkedPool=parkedCounts()
  return out
end
function M.getAmbientControls()
  local running,pool,target,range,allocated=population.controls()
  return running,pool,target,range,allocated,parkedCounts()
end
-- Menu-only projection. Live reads omit static settings and avoid parking work
-- when only the startup badge is visible.
function M.getAmbientMenuState(liveOnly,counts)
  local running,pool,target,range,allocated,active,reserved=population.controls()
  local out={running=running,allocated=allocated,pool=running and allocated or pool,stashed=missionStash~=nil}
  if not liveOnly or counts then
    local parkedTarget,parkedActive,parkedDisturbed,status,parkedPool=parkedCounts(true)
    if missionStash then active,reserved=0,allocated end
    out.active,out.reserved=active,reserved
    out.parkedActive,out.parkedDisturbed,out.parkedPool=parkedActive,parkedDisturbed,parkedPool
    out.parkedStatus=running and status or nil
    if not liveOnly then out.parkedBudget=parkedTarget end
  end
  if not liveOnly then
    out.activeTarget,out.range=target,range
    out.settingsError=population.getSettingsError()
  end
  return out
end
function M.getAmbientMenuAdmission()
  local running,pool,_,_,allocated=population.controls()
  return running,running and allocated or pool
end
-- Live global behavioral-clock scalar (100% restores exact SR15 thresholds).
function M.setSimulationSpeed(value) return vluaBridge.setSimulationSpeed(value) end
function M.syncHandlingTuning() return vluaBridge.syncHandlingTuning() end
function M.syncBodySlidingTuning() return vluaBridge.syncBodySlidingTuning() end
function M.getAchievedSimulationSpeed() return vluaBridge.getAchievedSimulationSpeed() end
function M.setDecisionTimingPercent(percent) return vluaBridge.setDecisionTimingPercent(percent) end
function M.getDecisionTimingPercent() return vluaBridge.getDecisionTimingPercent() end

function M.forceAmbientRecycle()
  if not populationMode then return false,'Start ambient traffic first' end
  populationForceRecycle=true
  populationAccumulator=0.5
  return true
end
function M.setPopulationProtectedCar(id) populationProtectedCarId=tonumber(id) end
function M.isAmbientDormant(id)
  for _,car in ipairs(cars) do if car.id==tonumber(id) then return car.dormant==true end end
  return false
end

-- Reset any state tied to the previous road or frame. Call only after the
-- worker accepts the reposition command, before its first epoch-tagged pose.
local function installAmbientSlot(car,slot,reason)
  local wasDormant=car.dormant
  local epoch=(car._populationEpoch or 0)+1
  local gz=surfaceHeight(slot.pos.x,slot.pos.y,slot.pos.z+5)
  local pos=V.new(slot.pos.x,slot.pos.y,(gz or slot.pos.z)+SPAWN_CLEARANCE)
  if not vluaBridge.reposition(car,slot.path,pos,slot.forward,slot.index,epoch) then
    spawnTrace.workerRejected()
    if not car.parkedStatus then population.note('workerFailure',car.id) end
    return false
  end
  -- Record the pre-reposition authoritative state, while it still exists.
  local old=car.state

  local new=core.newState(old.handling,pos,slot.forward,V.new(0,0,1))
  new.surfaceAdhesion=old.surfaceAdhesion
  car.state=new
  local cruise=car.ai and car.ai.cruiseMps or cruiseForCar(car.id)
  car.ai=ai.newAgent(slot.path,math.max(2,slot.index),{
    cruiseMps=cruise,routeIsRoad=#slot.path>=2 and not car.parkedStatus})
  car._roadPolicyRetryAt=nil;car._roadPolicyFailures=nil
  routeRecovery.reset(car)
  car.paused=false;car._pauseAnchor=nil;car.dormant=false
  spawnTrace.markActive(car,reason,wasDormant)
  car._ambientFalling=false;car._ambientFallRetryAt=nil
  car._ambientEmergencyPending=nil;car._ambientEmergencyReason=nil
  ambientDamage.resetForRecycle(car)
  car.kind='traffic'
  vehicleHealth.init(car)
  for id in pairs(car._hybridDamage or {}) do fleetVisuals.setHybridDamage(car,id,false) end
  car._manualDisabled=car.catalogueOwned==true;car.disabled=car._manualDisabled;car.waterDisabled=false
  car._playerInteracted=false;car._playerInteractedUntil=nil
  car._playerInteractedPermanent=false;car._waterPacketAt=nil
  car._rollRecoveryLocked=false
  skidSfx.remove('vlua:'..car.id)
      scrapeSfx.remove('fleet-body:'..car.id)
  customSfx.resetAmbient(car.id)
  car._populationEpoch=epoch;car._ambientAwaitingPose=true
  car._handoffPoseHistory=nil;car.externalPrevSnapshot=nil;car.externalCurrSnapshot=nil
  car._workerTraceA=nil;car._workerTraceB=nil;car._lastPresentationFar=nil
  car._lastBodySubmitted=nil;car._lastWheelsSubmitted={}
  car._vluaWheelCompressions={1,1,1,1}
  car._lastGroundPose=nil
  car.routeRequestPending=nil;car._routeCode=nil;car._detourStats=nil;car._rerouteRejectedMovements=nil
  car._detourAttemptId=nil;car._detourAckQueued=nil
  if car.parkedStatus then
    car.parkedStatus=31;car._driverHeadlights=false
    car._indicatorLeft=false;car._indicatorRight=false;car._indicatorOn=false
    car._brakeLightPredicted=false;car._brakeLampHoldSeconds=0
    car.ai.workerStatus='PARKED';car.ai.workerStatusCode=31
    car._inspectorInitialPose=pausePose(new);car._inspectorInitialPath=slot.path
    car._inspectorFirstControlPose=nil;car._inspectorFirstControlPath=nil
  end
  car.signal=nil;car.signalQueued=nil;car._signalQueueEligible=nil
  car._brakeLightSignal=false
  car.controls={drive=0,brake=0,steer=0,handbrake=false}
  for i=1,4 do car.wheelSpin[i]=0;car.wheelTreadSpeeds[i]=0 end
  fleetVisuals.hideDormant(car)
  return true
end

local function retireAmbient(car,reason)
  if not vluaBridge.setPaused(car,true) then return false end
  car.paused=true;car.dormant=true;car._ambientAwaitingPose=nil
  car._routeCode=nil
  skidSfx.remove('vlua:'..car.id)
      scrapeSfx.remove('fleet-body:'..car.id)
  customSfx.resetAmbient(car.id)
  spawnTrace.markDormant(car,reason,populationClock)
  local wasEmergency=car._ambientEmergencyPending
  car._ambientEmergencyPending=nil;car._ambientEmergencyReason=nil
  if wasEmergency and manualCarId==car.id then
    manualCarId=nil;clearManualInputs()
    car.manualControlled=false
  end
  car._pauseAnchor=pausePose(car.state)
  car._handoffPoseHistory=nil
  fleetVisuals.hideDormant(car)
  if not car.parkedStatus then population.note('retired',car.id) end
  return true
end

-- V226: reserves are actual parked vehicle identities, not additional traffic.
-- The cursor rotates through the entire list so a 200-car reserve does not
-- endlessly re-activate the same first 30 cars.
local function nextDormantReserve(avoidModel)
  local cars=movingCars
  local n=#cars
  -- The first pass avoids recycling the same model into the same local scene.
  -- The second pass preserves functionality if all eligible models match.
  for pass=1,(avoidModel and 2 or 1) do
    for step=1,n do
      local i=((reserveSelectionCursor+step-1)%n)+1
      local car=cars[i]
      if car.dormant and not car._ambientEmergencyPending
        and (pass==2 or not avoidModel or car.vehicleModel~=avoidModel) then
        reserveSelectionCursor=i
        return car
      end
    end
  end
  return nil
end

-- Swap in a different reserved model only when a normal off-camera recycle
-- would occur AND live traffic is already at its requested count. The outgoing
-- car remains untouched unless a legal slot AND the replacement's worker ACK
-- both succeed. No visible car is deleted just to add variety.
local function rotateAmbientReserve(donor,center,intent,reason,budget)
  local allCars=cars
  local cars=movingCars
  if budget.remaining<2 or #cars<=population.target()
    or populationClock<reserveRetryAfter then return false end
  local active=0
  for i=1,#cars do if not cars[i].dormant then active=active+1 end end
  if active<population.target() then return false end
  local replacement=nextDormantReserve(donor.vehicleModel)
  if not replacement then return false end
  local slot=population.findSlot(center,allCars,donor.id,replacement.halfWidth,false,
    nil,intent,replacement.roadProfile,budget,1)
  if not slot then
    reserveRetryAfter=populationClock+3
    population.note('reserveSwapFailed',replacement.id)
    return false
  end
  if not installAmbientSlot(replacement,slot,'reserve_rotation_'..reason) then
    reserveRetryAfter=populationClock+3
    population.note('reserveSwapFailed',replacement.id)
    return false
  end
  if not retireAmbient(donor,'reserve_rotation_'..reason) then
    -- Roll back if the worker could not pause the donor; don't exceed the cap.
    retireAmbient(replacement,'reserve_rotation_rollback')
    reserveRetryAfter=populationClock+3
    population.note('reserveSwapFailed',replacement.id)
    return false
  end
  replacement._ambientNextRecycleAt=populationClock+6
  population.note('activated',replacement.id)
  population.note('reserveSwap',replacement.id)
  population.setCounts(active,#cars)
  population.updateInsideStatus(cars,center)
  return true
end

local function updateAmbientPopulation(dt,budget)
  local allCars=cars
  local cars=movingCars
  if not populationMode or #cars==0 then return end
  populationClock=populationClock+dt
  populationAccumulator=populationAccumulator+dt
  local emergency=nil
  local pendingEmergency=0
  for _,c in ipairs(cars) do
    if not c.dormant then
      local reason=emergencyRecycle.reason(c.state)
      if reason and not c._ambientEmergencyPending then
        -- Latch permanently until dormancy. A later worker packet, ownership
        -- change, player impact or camera selection cannot cancel recovery.
        c._ambientEmergencyPending=true
        c._ambientEmergencyReason=reason
        population.note('overspeedDetected',c.id)
        fleetVisuals.hideEmergency(c)
      end
      if c._ambientEmergencyPending then
        emergency=emergency or c
        pendingEmergency=pendingEmergency+1
      end
    end
  end
  population.setEmergencyPending(pendingEmergency)
  if emergency then
    -- Quarantine is cheaper and more reliable than an emergency route search.
    -- The ordinary population refill loop will later activate this same job.
    -- Quarantine the broken ambient job before the ordinary refill pass.
    for _,c in ipairs(cars) do
      if c._ambientEmergencyPending and not c.dormant then
        local reason=c._ambientEmergencyReason
        if retireAmbient(c,'forced_emergency_'..tostring(reason)) then
            population.note('overspeedQuarantined',c.id)
        end
      end
    end
    -- Continue ordinary low-frequency management for OTHER vehicles if an
    -- ACK is delayed. The pending car is excluded from every donor scan.
  end
  local intensity=population.forwardPressure()/100
  -- Faster scheduling is reserved for forward demand.
  local pressure=math.min(1,intensity)
  local interval=0.5-0.25*pressure*populationMovementBias
  if populationAccumulator<interval then return end
  populationAccumulator=populationAccumulator%interval
  local center=playerPopulationFocus()
  if not population.refreshSafety() then return end
  center=population.distributionFocus(center)
  local schedule=population.schedule(center)
  populationMovementBias=0
  populationWorkCycle=(populationWorkCycle+1)%3
  population.setFocus(center)
  if spawnTrace.isEnabled() then
    -- Count paused reserves and pose ACKs consistently even on priority-return cycles.
    local activeCount=0
    for i=1,#cars do if not cars[i].dormant then activeCount=activeCount+1 end end
    population.setCounts(activeCount,#cars)
    population.updateInsideStatus(cars,center)
    local state=population.snapshot()
    state.nextInsideDelay=math.max(0,schedule.nextInside-populationClock)
    state.nextForwardDelay=math.max(0,schedule.nextForward-populationClock)
    spawnTrace.sample(cars,populationClock,state)
  end
  -- Priority compulsory rear sweep. One off-frustum donor per management
  -- cycle, regardless of current population target or forward deficit.
  -- If no safe road destination exists, release the donor to the dormant pool
  -- so it no longer occupies active capacity behind the player.
  local rear,rearDistSq,rearCount=nil,-1,0
  for _,c in ipairs(cars) do
    if population.mandatoryRearCandidate(c,center,populationProtectedCarId) then
      rearCount=rearCount+1
      local p=c.state.pos
      local dx,dy=p.x-center.x,p.y-center.y
      local distSq=dx*dx+dy*dy
      if distSq>rearDistSq then rear,rearDistSq=c,distSq end
    end
  end
  population.setRearRecycleCandidates(rearCount)
  if rear then
    spawnTrace.decision('mandatory_rear_recycle_priority')
    local forwardIntent=population.forwardSpawningActive(center) and 'forward' or nil
    if forwardIntent then populationMovementBias=center.directionBias end
    if rotateAmbientReserve(rear,center,forwardIntent or 'rear-recycle','rear',budget) then
      population.note('forcedRearRecycle',rear.id)
      return
    end
    local slot=population.findSlot(center,allCars,rear.id,rear.halfWidth,false,
      nil,forwardIntent,rear.roadProfile,budget,1)
    if not slot and budget.remaining>0 then
      -- Destination roads may be camera-visible or unavailable: a general
      -- off-camera candidate is still preferable to keeping a rear donor.
      slot=population.findSlot(center,allCars,rear.id,rear.halfWidth,false,
        nil,'rear-recycle',rear.roadProfile,budget)
    end
    if slot and installAmbientSlot(rear,slot,'mandatory_rear_recycle') then
      rear._ambientNextRecycleAt=populationClock+6
      population.note('recycled',rear.id)
      population.note('forcedRearRecycle',rear.id)
    elseif retireAmbient(rear,'mandatory_rear_dormant') then
      population.note('forcedRearDormant',rear.id)
    end
    return
  end
  -- SR28: if a graph continuation has failed repeatedly for 20+ seconds,
  -- recycle ONLY through the ordinary safe, off-camera population admission.
  -- A visible/nearby car waits for a legal path; never blindly accelerates.
  for _,stalled in ipairs(cars) do
    if routeRecovery.ready(stalled)
        and population.recyclable(stalled,center,populationProtectedCarId,false,true)
        and (not stalled._ambientNextRecycleAt or populationClock>=stalled._ambientNextRecycleAt) then
      spawnTrace.decision('route_recovery_priority')
      if rotateAmbientReserve(stalled,center,nil,'route',budget) then return end
      local slot=population.findSlot(center,allCars,stalled.id,stalled.halfWidth,false,
        nil,nil,stalled.roadProfile,budget)
      if slot and installAmbientSlot(stalled,slot,'unreachable_route_recovery') then
        stalled._ambientNextRecycleAt=populationClock+6
        population.note('recycled',stalled.id)
      else
        stalled._ambientNextRecycleAt=populationClock+8
      end
      return -- preserve the 2 Hz population road-search budget
    end
  end
  local count=0
  for _,car in ipairs(cars) do if not car.dormant then count=count+1 end end
  population.setCounts(count,#cars)
  local insideNow,insideTarget=population.updateInsideStatus(cars,center)
  -- Long-range donors must be outside every player radius and offscreen to every view.
  local remote,remoteDistSq,remoteCount=nil,-1,0
  for _,c in ipairs(cars) do
    if population.isLongRangeRecycleCandidate(c,center,populationProtectedCarId) then
      remoteCount=remoteCount+1
        local p=c.state.pos
        local dx,dy,dz=p.x-center.x,p.y-center.y,(p.z or 0)-(center.z or 0)
        local distSq=dx*dx+dy*dy+dz*dz
        if distSq>remoteDistSq then remote,remoteDistSq=c,distSq end
    end
  end
  population.setLongRangeCandidates(remoteCount)
  if remote then
    spawnTrace.decision('far_range_recycle_priority')
    -- Use one bounded destination search, selecting the forward corridor only
    -- if it currently lacks traffic. Keep the management loop's search budget.
    local activeAhead,targetAhead=population.forwardStatus(cars,center)
    local intent=targetAhead>activeAhead and population.forwardSpawningActive(center)
      and 'forward' or nil
    if intent then populationMovementBias=center.directionBias end
    if rotateAmbientReserve(remote,center,intent,'far',budget) then
      population.note('longRangeRecycle',remote.id)
      return
    end
    local slot=population.findSlot(center,allCars,remote.id,remote.halfWidth,false,
      nil,intent,remote.roadProfile,budget)
    if slot and installAmbientSlot(remote,slot,'forced_long_range_reposition') then
      remote._ambientNextRecycleAt=populationClock+6
      population.note('recycled',remote.id)
      population.note('longRangeRecycle',remote.id)
      population.forwardStatus(cars,center)
      population.updateInsideStatus(cars,center)
    else
      population.note('longRangeNoSlot',remote.id)
      if retireAmbient(remote,'forced_long_range_no_slot') then
        population.note('longRangeDormant',remote.id)
        population.setCounts(count-1,#cars)
        population.updateInsideStatus(cars,center)
      end
    end
    return
  end
  local target=math.min(#cars,population.target())
  local forwardCount,forwardTarget=population.forwardStatus(cars,center)
  local otherDeficit=population.regionCount()>1 and population.otherRegionDeficit(center)
  local forwardNeeded=forwardCount<forwardTarget and not (insideNow>=insideTarget and otherDeficit and count<target)
  if forwardNeeded then populationMovementBias=center.directionBias end
  if not forwardNeeded then population.forwardSourceStats(0,0) end
  -- Density reductions retire off-camera cars but never forcibly delete a
  -- visible or interacting car. The actual count can temporarily exceed target.
  if count>target then
    spawnTrace.decision('density_target_exceeded')
    for _,car in ipairs(cars) do
      if population.densitySourceCandidate(car,center,populationProtectedCarId,target) then
        if retireAmbient(car,'density_retirement') then population.setCounts(count-1,#cars) end
        return
      end
    end
    return
  end
  -- V174: a full fleet is not necessarily a nearby fleet. Actively restore
  -- the requested population *inside* the selected radius, rather than waiting
  -- for cars to wander all the way out to the forced recycle ring.
  -- Hard-ring sweep and phasing cleanup above still have higher priority.
  local insideDeficit=math.max(0,insideTarget-insideNow)
  -- Admit dormant reserves on ordinary legal roads before spending most
  -- cycles on a nearly empty forward corridor. V205's forward priority could
  -- leave tens of preallocated vehicles dormant when forward slots were
  -- camera-visible or physically saturated. Once the pool is reasonably
  -- populated, forward demand receives two of three cycles again.
  local severelyDepleted=count<math.max(12,math.floor(target*.55))
  local forwardTurn=forwardNeeded and population.forwardSpawningActive(center)
    and (severelyDepleted and populationWorkCycle==2 or
      not severelyDepleted and populationWorkCycle~=0)
    and populationClock>=schedule.nextForward
  if insideDeficit>0 and populationClock>=schedule.nextInside and not forwardTurn then
    spawnTrace.decision('inside_refill_pass')
    -- At most two bounded route searches on severely depleted maps. Stop
    -- immediately on a failed slot and back off so roadless regions don't hitch.
    local searches=insideDeficit>=math.max(12,math.floor(insideTarget*.25)) and 2 or 1
    local changed=0
    local attemptedSearch=false
    for _=1,searches do
      if budget.remaining==0 then break end
      local chosen=nil
      -- If there's spare active capacity, activate a reserve first. Otherwise
      -- move an off-camera donor from outside the desired distribution region.
      if count<target then chosen=nextDormantReserve() end
      if not chosen then
        local best=-math.huge
        local _,normalRing=population.recycleRadii()
        for _,c in ipairs(cars) do
          if (not c._ambientNextRecycleAt or populationClock>=c._ambientNextRecycleAt)
            and population.radiusSourceCandidate(c,center,populationProtectedCarId) then
            local p=c.state.pos
            local dx,dy=p.x-center.x,p.y-center.y
            local dist=math.sqrt(dx*dx+dy*dy)
            local score=dist+(dist>normalRing and 250 or 0)
            if score>best then chosen=c;best=score end
          end
        end
      end
      if not chosen then
        spawnTrace.decision('inside_refill_no_dormant_or_offscreen_donor')
        break
      end
      -- A depleted fleet first needs ACTUAL live cars. Do not force its
      -- ordinary radius-refill searches into a tiny visible forward band.
      -- The separate forward-demand pass continues independently.
      local useForward=not severelyDepleted and forwardNeeded and population.forwardSpawningActive(center)
        and schedule.insideFailures%3~=2
      attemptedSearch=true
      local wasDormant=chosen.dormant
      -- An off-camera donor may retire in favor of a different reserve model.
      -- This is the main stationary radius-refill path, not just rear recycling.
      local rotated=not wasDormant and rotateAmbientReserve(chosen,center,
        useForward and 'forward' or nil,'radius',budget)
      local slot
      if not rotated then
        slot=population.findSlot(center,allCars,chosen.id,chosen.halfWidth,false,
          nil,useForward and 'forward' or nil,chosen.roadProfile,budget)
      end
      if rotated or (slot and installAmbientSlot(chosen,slot,'population_radius_refill')) then
        if not rotated then chosen._ambientNextRecycleAt=populationClock+6 end
        if wasDormant then population.note('activated',chosen.id);count=count+1
        else
          if not rotated then population.note('recycled',chosen.id) end
          population.note('radiusRecycle',chosen.id)
        end
        population.note('radiusRefill',chosen.id)
        if useForward then population.note('forwardMove',chosen.id) end
        changed=changed+1
        schedule.insideFailures=0
        population.setCounts(count,#cars)
        insideNow,insideTarget=population.updateInsideStatus(cars,center)
        if insideNow>=insideTarget then break end
      else
        spawnTrace.decision('inside_refill_slot_or_worker_failed')
        spawnTrace.failedDormant(chosen,slot and 'inside_worker_reject' or 'inside_no_safe_slot')
        population.note('radiusSearchFailed',chosen.id)
        schedule.insideFailures=math.min(8,schedule.insideFailures+1)
        local delay=severelyDepleted and math.min(1.20,.25+.15*schedule.insideFailures)
          or math.min(2.0,.45+.25*schedule.insideFailures)
        schedule.nextInside=populationClock+delay
        break
      end
    end
    if changed>0 then
      if schedule.insideFailures==0 then schedule.nextInside=populationClock+.1 end
      population.forwardStatus(cars,center)
      return
    end
    -- An unsuccessful bounded search consumes this management cycle's road
    -- budget. Don't immediately repeat it through forward/general fallback.
    if attemptedSearch then return end
  end
  -- When travelling, proactively move off-camera reserve cars onto the
  -- current road ahead. Destinations may be camera-visible beyond the
  -- configured forward minimum; donor/source protection is unchanged.
  local forwardSearched=false
  if forwardNeeded and populationClock>=schedule.nextForward then
    spawnTrace.decision('forward_refill_pass')
    population.forwardAttempt()
    local eligible=nil
    if count<target then eligible=nextDormantReserve() end
    if not eligible then
      local bestScore=-math.huge
      local f=center.forward
      local protected=0;local available=0
      for _,c in ipairs(cars) do
        if not c.dormant and c.state and c.state.pos then
          local near,upstream=population.forwardRegion(c.state.pos,center)
          if near or upstream then protected=protected+1 end
        end
        if (not c._ambientNextRecycleAt or c._ambientNextRecycleAt<=populationClock)
          and population.recyclable(c,center,populationProtectedCarId,false,true) then
          available=available+1
          local p=c.state.pos
          local dx,dy=p.x-center.x,p.y-center.y
          local along=f and (dx*f.x+dy*f.y) or 0
          local dist=math.sqrt(dx*dx+dy*dy)
          local score=dist*.15-along -- vehicles behind are preferred sources
          if score>bestScore then bestScore=score;eligible=c end
        end
      end
      population.forwardSourceStats(available,protected)
    end
    if eligible then
      forwardSearched=true
      local wasDormant=eligible.dormant
      local yieldGeneral=schedule.forwardFailures%4==3 and count<target
      local rotated=not wasDormant and not yieldGeneral and rotateAmbientReserve(eligible,center,'forward','forward',budget)
      local slot
      if not rotated then
        slot=population.findSlot(center,allCars,eligible.id,eligible.halfWidth,false,
          nil,'forward',eligible.roadProfile,budget,yieldGeneral and 1 or nil)
      end
      if rotated or slot then
        if rotated or installAmbientSlot(eligible,slot,'population_forward_demand') then
          if wasDormant then population.note('activated',eligible.id)
          elseif not rotated then population.note('recycled',eligible.id) end
          population.note('forwardMove',eligible.id)
          if slot and slot.visibleFarAdmission then
            population.note('visibleFarArrival',eligible.id)
          end
          if not rotated then eligible._ambientNextRecycleAt=populationClock+6 end
          schedule.forwardFailures=0
          schedule.nextForward=populationClock+0.10
          population.setCounts(count+(wasDormant and 1 or 0),#cars)
          population.forwardStatus(cars,center)
          return
        end
      end
      spawnTrace.failedDormant(eligible,slot and 'forward_worker_reject' or 'forward_no_safe_slot')
      schedule.forwardFailures=schedule.forwardFailures+1
      population.forwardSearchFailed()
      -- Repeatedly searching the same unusable street is counterproductive.
      -- A short delay also gives existing traffic time to approach.
      schedule.nextForward=populationClock+math.min(1.4,.45+.20*schedule.forwardFailures)
    else
      spawnTrace.decision('forward_no_dormant_or_recyclable_donor')
      schedule.nextForward=populationClock+.5
    end
  end
  -- One placement search per 2 Hz cycle normally: preserve the expensive
  -- route-build budget. Every fourth unsuccessful forward attempt yields to
  -- general population filling so impossible corridors cannot starve roads.
  if budget.remaining==0 or (forwardSearched and schedule.forwardFailures%4~=0) then return end
  -- Desired extra traffic: wake one existing dormant logical job at a time.
  if count<target then
    if insideDeficit==0 and otherDeficit then return end
    if populationClock<schedule.nextInside then return end
    spawnTrace.decision('general_dormant_refill_pass')
    local car=nextDormantReserve()
    if car then
      local slot=population.findSlot(center,allCars,car.id,car.halfWidth,false,nil,nil,car.roadProfile,budget)
      if slot and installAmbientSlot(car,slot,'population_dormant_activation') then
        car._ambientNextRecycleAt=populationClock+6
        population.note('activated',car.id)
        population.setCounts(count+1,#cars)
        schedule.insideFailures=0
        schedule.nextInside=populationClock+.1
      else
        spawnTrace.failedDormant(car,slot and 'general_worker_reject' or 'general_no_safe_slot')
        schedule.insideFailures=math.min(8,schedule.insideFailures+1)
        schedule.nextInside=populationClock+math.min(2,.45+.25*schedule.insideFailures)
      end
      return
    end
  end
  -- Balanced population: move only truly remote, unseen, unprotected traffic.
  local force=populationForceRecycle
  if not force and insideDeficit==0 and otherDeficit then return end
  if not force and populationClock<schedule.nextInside then return end
  populationForceRecycle=false
  for _,car in ipairs(cars) do
    if population.recyclable(car,center,populationProtectedCarId,force) then
      spawnTrace.decision('balance_recycle_pass')
      if rotateAmbientReserve(car,center,nil,'balance',budget) then return end
      local slot=population.findSlot(center,allCars,car.id,car.halfWidth,false,nil,nil,car.roadProfile,budget)
      if slot and installAmbientSlot(car,slot,force and 'forced_manual_recycle' or 'population_balancing_recycle') then
        car._ambientNextRecycleAt=populationClock+6
        population.note('recycled',car.id)
        schedule.insideFailures=0
      else
        schedule.insideFailures=math.min(8,schedule.insideFailures+1)
        schedule.nextInside=populationClock+math.min(2,.45+.25*schedule.insideFailures)
      end
      return
    end
  end
end

function M.chooseWorldCaptureCar(id,origin) return vluaBridge.chooseWorldCaptureCar(id,origin) end
function M.setWorldCapture(id,session,enabled) return vluaBridge.setWorldCapture(id,session,enabled) end
function M.setManualCollisionCapture(enabled,session)
  return vluaBridge.setManualCapture(enabled,session)
end
function M.setVluaWorkerCount(count)
  return vluaBridge.setWorkerCount(count)
end

function M.reset()
  return M.spawnVlua(#cars>0 and #cars or DEFAULT_COUNT)
end

function M.setCount(count)
  return M.spawnVlua(count)
end

-- Only one procedural traffic car can be driver-owned at a time. Neither
-- camera focus nor the native BeamNG player vehicle changes this identity.
function M.hasManualControl() return manualCarId~=nil end
function M.getManualControlId() return manualCarId end
function M.isManualDisabled()
  for i=1,#cars do if cars[i].id==manualCarId then return cars[i].disabled==true end end
  return false
end
local function findCar(id)
  for _,c in ipairs(cars) do if c.id==id then return c end end
  return nil
end
-- Guidance uses live physics, not the delayed native carrier transform.
function M.getManualManagedMotion(id)
  if id~=manualCarId then return end
  local car=findCar(id)
  if not car or not car.state then return end
  local s=car.state
  local v=s.moveSpeed
  return s.pos,s.forward,v.x*50,v.y*50,v.z*50
end
-- Expose the authoritative physics pose, not the delayed presentation pose.
function M.getManualControlPose(id)
  local car=findCar(tonumber(id))
  if not car or car.id~=manualCarId then return nil end
  local state=car.state
  if not state or not state.pos or not state.forward or not state.up then return nil end
  local function copy(v) return {x=v.x,y=v.y,z=v.z} end
  return {pos=copy(state.pos),forward=copy(state.forward),up=copy(state.up)}
end

-- Per-row AI Inspector recovery. Reuse the worker and the normal recycling
-- cleanup, including damaged panels, detached bodies, sound and fire epoch.
-- Repositioning resets the worker's manual flag, so restore that explicitly.
local function inspectorReposition(car,slot,reason)
  if not slot or not slot.path or (#slot.path<3 and not car.catalogueOwned) or not slot.forward or not slot.pos then
    return false,'No valid destination route for inspector recovery'
  end
  local manuallyOwned=car.manualControlled==true
  if not installAmbientSlot(car,slot,reason) then
    return false,'VLua carrier rejected the reposition request'
  end
  if manuallyOwned then
    car.manualControlled=true
    car.controls={drive=0,brake=0,steer=0,handbrake=false}
    if manualCarId==car.id then clearManualInputs() end
    vluaBridge.setManualControls(car,true,car.controls)
    if car.catalogueOwned then M.setDisabled(car.id,false) end
  end
  if manualCarId==car.id then populationProtectedCarId=car.id end
  return true
end

function M.respawnInspectorCar(id)
  local car=findCar(tonumber(id))
  if not car then return false,'Traffic vehicle no longer exists' end
  local pose=car._inspectorFirstControlPose or car._inspectorInitialPose
  local path=car._inspectorFirstControlPath or car._inspectorInitialPath or (car.ai and car.ai.path)
  if not pose or not path then return false,'No remembered original position or route' end
  return inspectorReposition(car,{pos=pose.pos,forward=pose.forward,path=path,index=2},'inspector_respawn')
end

function M.recycleInspectorCar(id)
  local car=findCar(tonumber(id))
  if not car then return false,'Traffic vehicle no longer exists' end
  local slot,err
  if car.catalogueOwned then
    local pos,f=cataloguePlacement(car.vehicleDef,car)
    if pos then slot={pos=pos,forward=f,path={},index=2} else err=f end
  elseif car.parkedStatus then
    if not car._parkingSlot then return false,'Parked reserve has no active parking space' end
    slot=parking.placement(car._parkingSlot,car.vehicleDef)
  elseif populationMode then
    local focus=playerPopulationFocus()
    if not population.refreshSafety() then return false,'Player or camera references unavailable for recycling' end
    -- Exclude the car being moved from occupancy checks, not other traffic.
    local others={}
    for _,c in ipairs(cars) do if c~=car then others[#others+1]=c end end
    slot,err=population.findSlot(focus,others,car.id,car.halfWidth,false,nil,nil,car.roadProfile)
  else
    -- Convoy traffic must still be placed on a genuine drivable road;
    -- using a catalog-style dummy route would send the AI off-road.
    local p,f=playerBasis()
    local route,isRoad,why=ai.buildRoute(p,f,1200,0.38,car.id,car.halfWidth,car.roadProfile)
    if isRoad and route and #route>=3 then
      local pos,forward,index=ai.samplePath(route,16+car.id*2)
      slot={pos=pos,forward=forward,path=route,index=index}
    else
      err=why or 'No safe road route for convoy recycle'
    end
  end
  if not slot then return false,err or 'No safe recycling destination' end
  local ok,why=inspectorReposition(car,slot,'inspector_recycle')
  if ok then
    -- A later Respawn returns to the new first-control position, not to the
    -- previous recycled lifetime. Preserve current control as the new first.
    car._inspectorFirstControlPose=nil
    car._inspectorFirstControlPath=nil
    if manualCarId==car.id then
      car._inspectorFirstControlPose=pausePose(car.state)
      car._inspectorFirstControlPath=slot.path
    end
  end
  return ok,why
end

local function deleteTrafficJob(car)
  local id=car.id
  local removed,why=vluaBridge.removeCar(id)
  if not removed then return false,why end
  if manualCarId==id then manualCarId=nil;clearManualInputs() end
  if populationProtectedCarId==id then populationProtectedCarId=nil end
  for i=#cars,1,-1 do if cars[i]==car then table.remove(cars,i);break end end
  for i=#activeCars,1,-1 do if activeCars[i]==car then table.remove(activeCars,i);break end end
  for i=#movingCars,1,-1 do if movingCars[i]==car then table.remove(movingCars,i);break end end
  for i=#parkedCars,1,-1 do if parkedCars[i]==car then table.remove(parkedCars,i);break end end
  skidSfx.remove('vlua:'..id)
  scrapeSfx.remove('fleet-body:'..id)
  spotlights.releaseFleetCar(id)
  fleetVisuals.deleteCarVisual(car,true)
  sceneFolders.destroyVehicle(car.sceneFolder)
  hybridNative.sweepCustomSkins()
  if #cars==0 then M.destroy() end
  return true
end
function M.deleteCatalogueVehicle(id)
  local car=findCar(tonumber(id))
  if not car or not car.catalogueOwned then return false,'Not a catalogue traffic vehicle' end
  return deleteTrafficJob(car)
end
-- The parked pool is allocated with the road pool. Runtime placement only
-- uses the shared pause/reposition lifecycle; no admission or deletion of jobs.
local function updateParkedPopulation(dt)
  if not populationMode or #parkedCars==0 then return end
  parkedAccumulator=parkedAccumulator+dt
  if parkedAccumulator<.5 then return end
  parkedAccumulator=parkedAccumulator%.5
  if fleetVisuals.isFleetWarmupVisible() then return end
  if not parking.refresh() then return end
  local center=playerPopulationFocus()
  if not population.refreshSafety() then return end
  center=population.distributionFocus(center,nil,true)
  local function distance2(p)
    local x,y,z=p.x-center.x,p.y-center.y,p.z-center.z
    return x*x+y*y+z*z
  end
  local multi=population.regionCount()>1
  local target=#parkedCars
  local deficit=0
  local donors
  for _,car in ipairs(parkedCars) do
    if not car.dormant then
      local old=car._parkingSlot
      local slot=old and parking.current(old)
      local slotValid=slot and parking.isEligible(car.vehicleConfig) and parking.fits(slot,car.vehicleDef)
      local keep=slotValid and not population.outsidePlayerRadius(car.state.pos,center,550,true)
      local protected=car.manualControlled or car.paused or car._playerInteracted
        or car._ambientAwaitingPose or car.id==populationProtectedCarId
      if not keep and not protected
        and (slotValid or population.outsidePlayerRadius(car.state.pos,center,nil,true,550))
        and population.sourceOffscreen(car) and retireAmbient(car,'parking_reserve') then
        car._parkingSlot=nil
      elseif slot then
        car._parkingSlot=slot
      end
    end
    if car.dormant and parking.isEligible(car.vehicleConfig) then
      if not donors then donors={} end
      donors[#donors+1]=car
    end
  end
  if multi then
    population.measureCoverage(parkedCars,target,parking.placementRadius,true)
    deficit=population.regionDeficit(center)
    if deficit==0 and population.otherRegionDeficit(center) then return end
  end
  -- No spare job: a safely hidden surplus car may move directly to a legal
  -- destination. Do not retire it first if the destination search fails.
  if not donors and multi and deficit>0 then
    for _,car in ipairs(parkedCars) do
      if not car.dormant and not car.manualControlled and not car.paused and not car._playerInteracted
        and not car._ambientAwaitingPose and car.id~=populationProtectedCarId
        and parking.isEligible(car.vehicleConfig)
        and population.surplusSource(car.state.pos,center,math.max(100,population.forwardSpawnMinimum()))
        and population.sourceOffscreen(car) then
        donors={car};break
      end
    end
  end
  if not donors then return end
  local slots,query=parking.nearby(center)
  if #slots==0 then return end
  local occupied={}
  for _,car in ipairs(parkedCars) do
    if not car.dormant and car._parkingSlot then occupied[car._parkingSlot]=true end
  end
  local active
  local budget=multi and deficit>0 and math.min(4,deficit) or 4
  local n=#slots
  for step=1,n do
    if budget==0 or #donors==0 then break end
    query.cursor=query.cursor%n+1
    local slot=slots[query.cursor]
    local dist=distance2(slot.pos)
    if not occupied[slot] and dist>25 and dist<=parking.placementRadiusSq
      and not population.destinationBlocked(slot.pos,center,5,true) then
      local index
      for j,car in ipairs(donors) do
        if parking.fits(slot,car.vehicleDef) then index=j;break end
      end
      if index then
        budget=budget-1
        if not active then
          active={}
          for _,car in ipairs(cars) do if not car.dormant then active[#active+1]=car end end
        end
        local donor=donors[index]
        local wasDormant=donor.dormant
        if parking.isClear(slot,active) and installAmbientSlot(donor,parking.placement(slot,donor.vehicleDef),'parking_recycle') then
          donor._parkingSlot=slot
          occupied[slot]=true
          if wasDormant then active[#active+1]=donor end
          donors[index]=donors[#donors];donors[#donors]=nil
        end
      end
    end
  end
end
-- The selector can retire a formerly controlled traffic car after
-- the replacement GELua vehicle has successfully taken control.
function M.deleteSelectorReplacedTraffic(id)
  local car=findCar(tonumber(id))
  if not car then return false,'Traffic vehicle no longer exists' end
  if car.parkedStatus then
    if not retireAmbient(car,'parking_selector_replacement') then return false,'Unable to pause parked reserve' end
    if manualCarId==car.id then manualCarId=nil;clearManualInputs() end
    if populationProtectedCarId==car.id then populationProtectedCarId=nil end
    car.manualControlled=false;car._parkingSlot=nil
    return true
  end
  return deleteTrafficJob(car)
end

-- The camera-attached manual fleet car is already an indexed traffic body.
-- Reuse its identity as focus; never create a second obstacle of the same car.
function M.getControlledDriverFocus(id)
  if manualCarId==nil or tonumber(id)~=manualCarId then return nil end
  for _,car in ipairs(cars) do
    if car.id==manualCarId and car.manualControlled and not car.dormant then
      car._envTrafficFleetFocus=true
      return car
    end
  end
  return nil
end
-- Stop exactly this job. Do not use manualCarId or the camera selection as a pause gate.
function M.forcePlayerInteracted(id)
  local car=findCar(tonumber(id))
  if not car then return false,'Traffic vehicle no longer exists' end
  if car.dormant then return false,'Cannot arm a dormant reserve' end
  if backendMode~='vlua' then return false,'VLua traffic backend is not active' end
  if not vluaBridge.armPlayerInteracted(car) then return false,'Worker did not accept interaction command' end
  car._playerInteracted=true
  if not car._playerInteractedPermanent then
    car._playerInteractedUntil=backendClock+5
  end
  car._rollRecoveryLocked=true
  car._waterPacketAt=nil
  return true
end

function M.setPermanentPlayerInteracted(id,enabled)
  local car=findCar(tonumber(id))
  if not car then return false,'Traffic vehicle no longer exists' end
  if car.dormant then return false,'Cannot arm a dormant reserve' end
  if backendMode~='vlua' then return false,'VLua traffic backend is not active' end
  enabled=enabled==true
  if (car._playerInteractedPermanent==true)==enabled then return true end
  if not vluaBridge.setPermanentPlayerInteracted(car,enabled) then
    return false,'Worker did not accept permanent interaction command'
  end
  car._playerInteractedPermanent=enabled
  car._playerInteracted=enabled
  car._playerInteractedUntil=enabled and math.huge
  car._waterPacketAt=nil
  if enabled then
    car._rollRecoveryLocked=true
  else
    skidSfx.remove('vlua:'..car.id)
    scrapeSfx.remove('fleet-body:'..car.id)
  end
  return true
end

function M.setPaused(id,value)
  id=tonumber(id)
  local car=id and findCar(id)
  if not car then return false,'Traffic vehicle no longer exists' end
  if car.dormant then return false,'Car is managed by the ambient population pool' end
  value=value==true
  if (car.paused==true)==value then return true end
  if value then
    car._pauseAnchor=pausePose(car.state)
    car.paused=true
    car._routeCode=nil
    -- Drop active passing plans rather than resuming a time-expired swept path.
  
    if car.ai then
      car.ai.passDecisionCode=0
      car.ai.braking=false
      car.ai.reversing=false
    end
    if manualCarId==car.id then clearManualInputs() end
    parkPausedCar(car)
    if car.manualControlled then
      vluaBridge.setManualControls(car,true,car.controls)
    end
    -- The ordinary render timeline predates the freeze and must not blend
    -- from a seconds-old moving sample into the stationary paused pose.
    car._handoffPoseHistory=nil
    handoffTimeline.worker(car,backendClock,car.state,car.state.effectiveSteerAngle,car._vluaWheelCompressions)
    car._pausePresented=false
  else
    -- Both VLUA and GELua resume at the same position with zero initial speed.
    parkPausedCar(car)
    car.paused=false
    car._pauseAnchor=nil
    car._handoffPoseHistory=nil
    handoffTimeline.worker(car,backendClock,car.state,car.state.effectiveSteerAngle,car._vluaWheelCompressions)
    car._pausePresented=false
    car._previewNextAt=0
    car.routeRequestPending=nil
  end
  -- A worker being recreated later receives this flag in configureWorker.
  vluaBridge.setPaused(car,value)
  if not value and car.manualControlled then
    if car._tankTurret then
      require('envTraffic/presentation/tankTurret').stopAim(car._tankTurret)
    end
    -- A key held before pausing must never spring the car forward on resume.
    clearManualInputs()
    manualControls(car.controls)
    vluaBridge.setManualControls(car,true,car.controls)
  end
  return true
end
local function handBackToAI(car)
  if not car then return true end
  if car.catalogueOwned then
    local ok,why=M.setDisabled(car.id,true)
    if not ok then return false,why end
  end
  if car._tankTurret then
    require('envTraffic/presentation/tankTurret').stopAim(car._tankTurret)
  end
  car.manualControlled=false
  car._routeCode=nil
  car._driverSignal='off';car._indicatorLeft=false;car._indicatorRight=false;car._indicatorOn=false
  car._driverHeadlights=nil;car._driverIgnition=nil
  if car.parkedStatus then
    car._driverHeadlights=false;car._brakeLightSignal=false;car._brakeLightPredicted=false
    car._brakeLampHoldSeconds=0
  end
  car._envTrafficFleetFocus=nil
  car.controls={drive=0,brake=0,steer=0,handbrake=false}
  clearManualInputs()
  manualCarId=nil
  if car.parkedStatus or car.catalogueOwned then
    vluaBridge.setManualControls(car,false,car.controls)
    return true
  end
  -- Reproject onto the graph from the driver's ACTUAL position, instead of
  -- resuming a potentially stale route/waypoint from before manual steering.
  local s=car.state
  if s and car.ai then
    local ok,path,isRoad,err=pcall(ai.buildRoute,s.pos,s.forward,1200,0.48,car.id,car.halfWidth,car.roadProfile,
      ai.currentRoadEdge(car.ai and car.ai.path,car.ai and car.ai.pathIndex,s.pos))
    if ok and isRoad and path and #path>=2 then
      car.ai.path=path;car.ai.pathIndex=2
      car.ai.routeIsRoad=isRoad;car.ai.routeError=err
      vluaBridge.setRoute(car.id,path)
    end
  end
  car._previewNextAt=0
  car.routeRequestPending=nil
  vluaBridge.setManualControls(car,false,{drive=0,brake=0,steer=0,handbrake=false})
  return true
end
function M.setManualControl(id,value)
  id=tonumber(id)
  local car=id and findCar(id)
  if not car then return false,'Traffic vehicle no longer exists' end
  if car.dormant then return false,'Dormant ambient vehicle cannot be manually controlled' end
  value=value==true
  if not value then
    if manualCarId==id then return handBackToAI(car) end
    return true
  end
  if manualCarId==id then return true end
  if car.catalogueOwned and (car.healthDisabled or car.waterLocked or car.explosionLocked or car.waterDisabled) then
    return false,'Repair or respawn this vehicle before taking control'
  end
  if manualCarId then
    local ok,why=handBackToAI(findCar(manualCarId))
    if not ok then return false,why end
  end
  if not car._inspectorFirstControlPose then
    car._inspectorFirstControlPose=pausePose(car.state)
    car._inspectorFirstControlPath=car.ai and car.ai.path
  end
  clearManualInputs()
  -- Manual authority overrides *all* ambient recovery holds, including
  -- queued and post-separation stabilization. Do not strand a new manual
  -- driver with a VLUA-side zero-throttle recovery flag.
  -- Discard stale autonomous overtaking and recovery commands before the
  -- worker takes manual control, while retaining the same physics/vehicle.

  if car.ai then
    car.ai.passDecisionCode=0
  end
  car.manualControlled=true
  car._routeCode=nil
  car._driverHeadlights=require('envTraffic/presentation/timeOfDay').night
  car._driverIgnition=true
  car.controls=manualControls(car.controls)
  manualCarId=id
  -- Worker receives inputs only on ownership/input changes, not per frame.
  local accepted=vluaBridge.setManualControls(car,true,car.controls)
  if car.catalogueOwned then
    if not accepted then
      car.manualControlled=false;manualCarId=nil;clearManualInputs()
      return false,'Worker unavailable'
    end
    local ok,why=M.setDisabled(car.id,false)
    if not ok then handBackToAI(car);return false,why end
  end
  return true
end
manualSignalFrame=function()
  local car=manualCarId and findCar(manualCarId)
  if not car then return end
  local mode=car._driverSignal or 'off'
  car._indicatorLeft=(mode=='left' or mode=='hazards')
  car._indicatorRight=(mode=='right' or mode=='hazards')
  car._indicatorOn=(backendClock%0.85)<0.425
end
function M.setManualIndicator(side)
  local car=manualCarId and findCar(manualCarId)
  if not car then return false,'No AI Inspector-controlled VLua car' end
  if side~='off' and side~='left' and side~='right' and side~='hazards' then
    error('Invalid traffic indicator direction: '..tostring(side))
  end
  car._driverSignal=side
  manualSignalFrame()
  return true
end
function M.toggleManualHeadlights()
  local car=manualCarId and findCar(manualCarId)
  if not car then return false end
  car._driverHeadlights=not car._driverHeadlights
  return true
end
function M.getManualIgnition()
  local car=manualCarId and findCar(manualCarId)
  return car and car._driverIgnition~=false
end
function M.setManualIgnition(value)
  local car=manualCarId and findCar(manualCarId)
  if not car then return false end
  car._driverIgnition=value==true
  if not car._driverIgnition then
    manualInputs.throttle=0;manualInputs.reverse=0
  end
  manualControls(car.controls)
  if not car._driverIgnition then car.controls.drive=0 end
  vluaBridge.setManualControls(car,true,car.controls)
  return true
end
function M.getManualSoundSource(render)
  local car=manualCarId and findCar(manualCarId)
  local pose=car and (render and car.renderPose or car.state)
  return car and car.vehicleDef,pose and pose.pos
end
function M.setManualTankAngles(yaw,pitch)
  local car=manualCarId and findCar(manualCarId)
  local t=car and car._tankTurret
  if not t then return false end
  t.yaw=(tonumber(yaw) or 0)%360
  t.pitch=clamp(tonumber(pitch) or 0,t.pitchMin,t.pitchMax)
  return true
end
function M.aimManualTankAtCamera(forward,dt)
  local car=manualCarId and findCar(manualCarId)
  local t=car and car._tankTurret
  local pose=car and (car.renderPose or car.state)
  if not t or not pose or not pose.right or not pose.forward or not pose.up then return false end
  local aim=require('envTraffic/presentation/tankTurret')
  local x,y={x=-pose.right.x,y=-pose.right.y,z=-pose.right.z},
    {x=-pose.forward.x,y=-pose.forward.y,z=-pose.forward.z}
  return aim.aimAtCamera(t,forward,x,y,pose.up,dt,pose.pos or (car.state and car.state.pos))
end
function M.getManualTankMotorState()
 local car=manualCarId and findCar(manualCarId)
 return car and car._tankTurret
end
function M.applyManualTankRecoil(point,direction,impulse,leverHeight)
 local car=manualCarId and findCar(manualCarId)
 local st=car and car.state
 if not st or not car._tankTurret or not point or not direction then return false end
 local armPos={x=point.x,y=point.y,z=point.z+(tonumber(leverHeight) or 0)}
 local offset={x=armPos.x-st.pos.x,y=armPos.y-st.pos.y,z=armPos.z-st.pos.z}
 local arm={x=offset.x*st.right.x+offset.y*st.right.y+offset.z*st.right.z,
  y=offset.x*st.forward.x+offset.y*st.forward.y+offset.z*st.forward.z,
  z=offset.x*st.up.x+offset.y*st.up.y+offset.z*st.up.z}
 core.applyForce(st,{x=direction.x*impulse/50,y=direction.y*impulse/50,z=direction.z*impulse/50},arm,true)
 return true
end
function M.getManualTankFiringTransform()
  local car=manualCarId and findCar(manualCarId)
  local turret=car and car._tankTurret
  local pose=car and (car.renderPose or car.state)
  if not (turret and pose and pose.pos and pose.right and pose.forward and pose.up) then return nil end
  local base=car._bodyPosScratch or pose.pos
  local x,y=car._bodyAxesScratch and car._bodyAxesScratch[1],
    car._bodyAxesScratch and car._bodyAxesScratch[2]
  if not x or not y then
    x={x=-pose.right.x,y=-pose.right.y,z=-pose.right.z}
    y={x=-pose.forward.x,y=-pose.forward.y,z=-pose.forward.z}
  end
  return require('envTraffic/presentation/tankTurret').firingTransform(
    turret,base,x,y,pose.up)
end
function M.drawManualTankAimLine()
  local car=manualCarId and findCar(manualCarId)
  local turret=car and car._tankTurret
  local pose=car and (car.renderPose or car.state)
  if not (turret and pose and pose.pos and pose.right and pose.forward and pose.up) then return false end
  local bodyPos=car._bodyPosScratch or pose.pos
  local x,y=car._bodyAxesScratch and car._bodyAxesScratch[1],
    car._bodyAxesScratch and car._bodyAxesScratch[2]
  if not x or not y then
    x={x=-pose.right.x,y=-pose.right.y,z=-pose.right.z}
    y={x=-pose.forward.x,y=-pose.forward.y,z=-pose.forward.z}
  end
  return require('envTraffic/presentation/tankTurret').drawAimLine(
    turret,bodyPos,x,y,pose.up)
end
function M.stopManualTankAim()
  local car=manualCarId and findCar(manualCarId)
  if car and car._tankTurret then
    require('envTraffic/presentation/tankTurret').stopAim(car._tankTurret)
  end
end
function M.setManualInput(name,value)
  if not manualCarId or manualInputs[name]==nil then return false end
  local active=findCar(manualCarId)
  if active and active.paused then return true end
  local n=clamp(tonumber(value) or 0,0,1)
  if manualInputs[name]==n then return true end
  manualInputs[name]=n
  local car=findCar(manualCarId)
  if not car then manualCarId=nil;clearManualInputs();return false end
  manualControls(car.controls)
  if car._driverIgnition==false then car.controls.drive=0 end
  vluaBridge.setManualControls(car,true,car.controls)
  return true
end

function M.setDebugPreviewCarFilter(carId)
  -- Camera attach/detach drives this filter. A nil ID restores all paths.
  debugPreviewOnlyCarId=carId
  return debugPreviewOnlyCarId
end
function M.getDebugPreviewCarFilter() return debugPreviewOnlyCarId end
-- Physics/render pose comparison is opt-in; Traffic Debug alone must not enable it.
local poseComparisonOverlay=false
function M.setPoseComparisonOverlay(value)
  poseComparisonOverlay=value==true
  return poseComparisonOverlay
end
function M.isPoseComparisonOverlayEnabled() return poseComparisonOverlay end
function M.setRawWorkerPhysicsPresentation(value)
  return fleetVisuals.setRawWorkerPhysicsPresentation(value)
end
function M.isRawWorkerPhysicsPresentation()
  return fleetVisuals.isRawWorkerPhysicsPresentation()
end
function M.isDebugEnabled() return debugEnabled end
function M.setDebugDummiesEnabled(value) debugDummiesEnabled=(value==true);return debugDummiesEnabled end
function M.isDebugDummiesEnabled() return debugDummiesEnabled end
function M.toggleDebug()
  debugEnabled=not debugEnabled
  return debugEnabled
end


-- Preserve numeric pose ABI slots (22 route end, 31/32 parking).
local WORKER_STATUS_LABELS={'DRIVE','FOLLOW','OBSTACLE',false,
  'ADAPTIVE FORWARD','ADAPTIVE REVERSE','ADAPTIVE BLOCKED','JUNCTION YIELD',false,'PREDICTION','SIGNAL',false,'REROUTE PENDING',
  false,false,false,false,false,false,false,false,false,
  'ROUTE END',false,'GROUND WAIT','GROUND STALE','NO MOTION (THROTTLE)','NO ROUTE',false,
  'QUEUE FOLLOW',false,'PARKED','DISTURBED'}
function M.onVluaPose(carrierId,carId,seq,ticks,dropped,
                          px,py,pz,rx,ry,rz,fx,fy,fz,ux,uy,uz,
                          mvx,mvy,mvz,tvx,tvy,tvz,steer,speedKmh,allowedMps,proximity,
                          wheelCompFL,wheelCompRL,wheelCompFR,wheelCompRR,
                          threatId,braking,groundMode,needsRoute,pathIndex,simTimeReported,audioGear,audioPedal,ownerEpoch,passDecisionCode,indicatorDirection,populationEpoch,physicsSleeping,
                          workerStatus,workerWait,workerBlocker,workerClock,
                          treadFL,treadRL,treadFR,treadRR,skidSlipMps,skidLockMps,skidLateralMps,skidSpinMps,waterDisabled)
  if backendMode~="vlua" then return false end
  if not carId then return false end
  local car,rejected,reason=vluaBridge.reportPose(carrierId,carId,ticks,dropped,groundMode,physicsSleeping,populationEpoch)
  if not car then
    if rejected then poseTrace.rejected(rejected,reason,seq,ownerEpoch) end
    return false
  end
  -- Profiler-only provenance, after worker and epoch authority checks.
  -- No packet or state duplication when profiling is disabled.
  -- Buffered pre-pause packets must not move a parked car's authoritative pose.
  if car.paused or car.dormant then return true end
  car._ambientAwaitingPose=nil
  car.waterDisabled=waterDisabled==1
  if car.waterDisabled and not car.waterLocked then
    car.waterLocked=true
    car._manualDisabled=true
    vluaBridge.setDisabled(car,true)
  end
  car.disabled=car._manualDisabled==true or car.waterDisabled

  local s=car.state
  -- Worker-authored pose fields are numeric Lua literals at the cross-VM boundary.
  local simTime=simTimeReported or ((ticks or 0)/30)
  poseTrace.packet(car,seq,simTime,
    px or 0,py or 0,pz or 0,backendClock)
  s.pos.x,s.pos.y,s.pos.z=px or 0,py or 0,pz or 0
  normalizedInto(s.right,rx or 1,ry or 0,rz or 0)
  normalizedInto(s.forward,fx or 0,fy or 1,fz or 0)
  normalizedInto(s.up,ux or 0,uy or 0,uz or 1)
  s.moveSpeed.x,s.moveSpeed.y,s.moveSpeed.z=mvx or 0,mvy or 0,mvz or 0
  s.turnSpeed.x,s.turnSpeed.y,s.turnSpeed.z=tvx or 0,tvy or 0,tvz or 0
  s.effectiveSteerAngle=steer or 0
  s.steerAngle=s.effectiveSteerAngle
  s.currentGear=math.max(0,math.floor(audioGear or 1))
  s.gasPedal=clamp(audioPedal or 0,-1,1)
  local tread=car.wheelTreadSpeeds
  if not tread then tread={0,0,0,0};car.wheelTreadSpeeds=tread end
  tread[1]=clamp(treadFL or 0,-55,55)
  tread[2]=clamp(treadRL or 0,-55,55)
  tread[3]=clamp(treadFR or 0,-55,55)
  tread[4]=clamp(treadRR or 0,-55,55)
  s._envTireSlipMps=clamp(skidSlipMps or 0,0,35)
  s._envTireSlipLockMps=clamp(skidLockMps or 0,0,35)
  s._envTireSlipLateralMps=clamp(skidLateralMps or 0,0,35)
  s._envTireSlipSpinMps=clamp(skidSpinMps or 0,0,35)
  if car._playerInteracted and (car._playerInteractedUntil or 0)>backendClock then
    skidSfx.observe('vlua:'..car.id,s.pos.x,s.pos.y,s.pos.z-0.4,
      s._envTireSlipMps,s._envTireSlipLockMps,s._envTireSlipLateralMps,s._envTireSlipSpinMps)
  else
    skidSfx.remove('vlua:'..car.id)
      scrapeSfx.remove('fleet-body:'..car.id)
  end

  local wc=car._vluaWheelCompressions
  if not wc then wc={1,1,1,1};car._vluaWheelCompressions=wc end
  local c=wheelCompFL or -1;wc[1]=c>=0 and clamp(c,0,1) or 1
  c=wheelCompRL or -1;wc[2]=c>=0 and clamp(c,0,1) or 1
  c=wheelCompFR or -1;wc[3]=c>=0 and clamp(c,0,1) or 1
  c=wheelCompRR or -1;wc[4]=c>=0 and clamp(c,0,1) or 1
  -- Keep only two independent, compact worker samples for packet diagnostics;
  -- the larger time-indexed history above is the SOLE presentation source.
  handoffTimeline.worker(car,backendClock,s,s.effectiveSteerAngle,wc)
  if poseTrace.isEnabled() then
    local snap=car.externalCurrSnapshot==car._workerTraceA and car._workerTraceB or car._workerTraceA
    if not snap then
      snap={pos={x=0,y=0,z=0},forward={x=0,y=0,z=0}}
      if not car._workerTraceA then car._workerTraceA=snap else car._workerTraceB=snap end
    end
    snap.simTime=simTime
    snap.pos.x,snap.pos.y,snap.pos.z=s.pos.x,s.pos.y,s.pos.z
    snap.forward.x,snap.forward.y,snap.forward.z=s.forward.x,s.forward.y,s.forward.z
    car.externalPrevSnapshot=car.externalCurrSnapshot
    car.externalCurrSnapshot=snap
    if not car.externalClockOffset then
      car.externalClockOffset=backendClock-simTime
    else
      local observed=backendClock-simTime
      car.externalClockOffset=car.externalClockOffset*0.995+observed*0.005
    end
  end

  car.externalLastSeen=backendClock
  car.externalSeq=seq or 0
  car.externalSpeedKmh=speedKmh or 0
  car.externalGroundMode=groundMode or 0
  -- Worker cars transmit ground mode, not their complete chassis manifold.
  -- Only tilted/overturned grounded bodies qualify; upright rolling does not.
  -- Actual wall contacts will be reported from their collision-sound packet.
  local roofGround=0
  if s.up.z<0.55 then
    -- The worker's groundMode identifies its ground-query provider, NOT
    -- whether its roof is actually touching. Verify nearby physical floor.
    local bottom=s.pos.z-math.max(0.4,car.halfWidth or 0.8)
    local h=surfaceHeight(s.pos.x,s.pos.y,s.pos.z+1.5)
    if h and bottom-h>=-0.5 and bottom-h<=0.45 then roofGround=1 end
  end
  scrapeSfx.observeBody('fleet-body:'..car.id,s,roofGround,4,false,false)

  -- VLUA owns the suspension solver, so its four contact compressions must also
  -- own the wheel visuals. V028Q accidentally replaced them with a fixed 0.55,
  -- which held every wheel several tenths of a metre too high in the body even
  -- while the chassis pose itself was correct. Negative means airborne/full droop.
  local contacts=car._vluaContacts
  if not contacts then contacts={};car._vluaContacts=contacts end
  car.contacts=contacts
  for i=1,4 do
    local c=(i==1 and wheelCompFL) or (i==2 and wheelCompRL) or (i==3 and wheelCompFR) or wheelCompRR
    c=c or -1
    local contact=contacts[i]
    if not contact then contact={};contacts[i]=contact end
    contact.hit=c>=0
    contact.compression=wc[i]
  end
  -- Ambient VLua suspension SFX intentionally disabled: keep wheel contact
  -- telemetry for simulation and visuals, without sound-event checks.

  if car.ai then
    car.ai.lastAllowedSpeed=allowedMps or 0
    car.ai.lastProximity=proximity or 1
    local tid=threatId or -1
    car.ai.lastThreatId=tid
    -- Existing numeric wire field: bit 0=brake, bit 1=reverse, bit 2=follow-coast.
    -- No per-vehicle packet additions or second lighting state cache.
    local lampFlags=math.floor(braking or 0)
    car.ai.braking=lampFlags%2==1
    car.ai.reversing=math.floor(lampFlags/2)%2==1
    car.ai.coastingForLead=math.floor(lampFlags/4)%2==1
    car.ai.pathIndex=math.floor(pathIndex or car.ai.pathIndex or 2)
    car.ai.passDecisionCode=math.floor(passDecisionCode or 0)
    local status=math.floor(workerStatus or 0)
    if car.parkedStatus and (status==31 or status==32) then car.parkedStatus=status end
    if status==22 and car.ai.workerStatusCode~=22 then car._roadPolicyRetryAt=nil end
    car.ai.workerStatusCode=status
    car.ai.workerStatus=WORKER_STATUS_LABELS[status+1] or 'DRIVE'
    car.ai.workerWait=workerWait or 0
    car.ai.workerBlocker=workerBlocker or -1
    car._workerSignalClock=workerClock
    car._workerSignalStamp=backendClock
    car._ambientWeaveSignal=indicatorDirection==1 and 'right' or indicatorDirection==2 and 'left' or 'off'
  end

  totalTicks=math.max(totalTicks,ticks or 0)
  droppedTicks=dropped or droppedTicks

  local routeCode=needsRoute or 0
  if car.ai then car.ai.workerReroutePending=routeCode==2 or routeCode==3 end
  car._routeCode=routeCode~=0 and not car.parkedStatus and car.ai and not car.disabled and not car.manualControlled and routeCode or nil
  if routeCode==0 then car.routeRequestPending=nil end
  return true
end


-- Event-only worker acknowledgement: distinguish queued route commands from
-- actual route installations. Reject responses from old population epochs or
-- superseded attempts; normal pose IPC and route planning are unchanged.
function M.onVluaDetourAck(carrierId,carId,epoch,attemptId)
  local car=findCar(tonumber(carId))
  if not car or not car.ai or (car._populationEpoch or 0)~=(tonumber(epoch) or -1) then return false end
  local seq=tonumber(attemptId)
  if not seq or seq~=(car._detourAttemptId or 0) then return false end
  local info=car._detourStats
  if not info or (info.lastResult~='detour_command_queued'
      and info.lastResult~='continuation_command_queued' and info.lastResult~='lane_adoption_command_queued'
      and info.lastResult~='lane_change_command_queued') then return false end
  info.lastResult=info.lastResult:gsub('_command_queued$','_applied')
  info.confirmedAt=backendClock
  routeRecovery.reset(car)
  car.ai.routeError=nil
  return true
end

function M.onVluaPoseFlatBatch(carrierId,rows,tableStart,sourceBytes)
  if backendMode~="vlua" then return false end
  if type(rows)~="table" or #rows%56~=0 then return false end
  local count=#rows/56
  local ingressKB=profiler.beginPoseIngress()
  local pt,pg=profiler.begin(true)
  local entryAt=profiler.timestamp()
  local bridgeAt=entryAt
  vluaBridge.reportPoseBatch(carrierId,count)
  local dispatchedAt=entryAt and profiler.timestamp() or nil
  local accepted=0
  for i=1,#rows,56 do
    if M.onVluaPose(carrierId,unpack(rows,i,i+55)) then accepted=accepted+1 end
  end
  if entryAt then
    local endAt=profiler.timestamp()
    local tableMs=type(tableStart)=="number" and math.max(0,(entryAt-tableStart)*1000) or 0
    local bridgeMs=(dispatchedAt-bridgeAt)*1000
    local dispatchMs=(endAt-dispatchedAt)*1000
    profiler.recordPoseStages({at=backendClock,carrierId=tonumber(carrierId) or -1,
      rows=count,accepted=accepted,sourceBytes=tonumber(sourceBytes) or 0,
      tableMs=tableMs,bridgeMs=bridgeMs,dispatchMs=dispatchMs,
      routingMs=0,routeCommandMs=0,
      handlerMs=(endAt-entryAt)*1000,
      totalMs=tableMs+(endAt-entryAt)*1000})
  end
  profiler.finish("fleet.poseBatchIngest",pt,pg,count)
  profiler.endPoseIngress(ingressKB)
  return accepted>0
end

local function buildContinuation(car,distance,randomization,budget,forceAtEnd)
  local s=car.state
  local path=car.ai.path
  local ids=forceAtEnd and path._roadNodeIds
  local edge
  if ids and #ids>=2 then
    edge={a=ids[#ids-1],b=ids[#ids]}
  else
    edge=ai.currentRoadEdge(path,car.ai.pathIndex,s.pos,s.forward)
  end
  return ai.buildRoute(s.pos,s.forward,distance,randomization,ai.continuationOrdinal(car,forceAtEnd),car.halfWidth,car.roadProfile,
    edge,edge and edge.a,edge and edge.b,budget,forceAtEnd)
end
local function serviceWorkerRoute(car,routeCode,budget,playerCollision,allManualBodies,trafficBodyCount)
  local s=car.state
  car._routeCode=nil
  car.routeRequestPending=backendClock
  local laneOnly=routeCode==3
  local detourAttemptId
  if routeCode==2 or laneOnly then
    car._detourAttemptId=(car._detourAttemptId or 0)+1
    detourAttemptId=car._detourAttemptId
  end
  local failures=car._roadPolicyFailures or 0
  local routeDistance=failures==0 and 1200 or 600
  local randomization=0.48+0.07*(failures%4)
  local path,isRoad,rerr,detour,forced,forcedReason,laneAction,laneReason,threat
  local atEnd=routeRecovery.atEnd(car)
  local obstacle
  if laneOnly then
    threat=car.ai.workerBlocker
    if externalProxies.headOn(threat,s.forward,playerCollision,allManualBodies,trafficBodyCount) then
      path,isRoad,rerr,laneAction=ai.adaptLane(car,budget,true)
    else rerr='lane_external_not_head_on' end
    laneReason=rerr
  elseif routeCode==2 then
    threat=car.ai.workerBlocker
    if not threat or threat==-1 then threat=car.ai.lastThreatId end
    local p,width
    if threat and threat>=0 then
      local blockingCar=findCar(threat)
      if blockingCar and blockingCar.state and not blockingCar.dormant and blockingCar~=car then
        p,width=blockingCar.state.pos,blockingCar.halfWidth
      end
    elseif threat and threat<=-100000 then
      local external=externalProxies.build(playerCollision,allManualBodies,trafficBodyCount)
      for _,row in ipairs(external) do
        if row[1]==threat then p,width=V.new(row[2],row[3],row[4]),row[14];break end
      end
    end
    if p then
      local dx,dy=p.x-s.pos.x,p.y-s.pos.y
      if dx*dx+dy*dy<=35*35 and math.abs(p.z-s.pos.z)<=4.5
          and dx*s.forward.x+dy*s.forward.y>=-2.5 then
        obstacle={pos=p,halfWidth=width}
      end
    end
    local recoveryKind=routeRecovery.kind(routeCode,obstacle)
    if recoveryKind=='detour' and not atEnd then
      local allowLaneChange=externalProxies.headOn(threat,s.forward,playerCollision,allManualBodies,trafficBodyCount)
      path,isRoad,rerr,laneAction=ai.adaptLane(car,budget,allowLaneChange)
      if not isRoad then
        laneReason=rerr
        if car.ai.passDecisionCode==28 and failures==0 and threat>=0 then
          rerr='junction_local_recovery_opportunity'
        else
          local memory=car._rerouteRejectedMovements
          if memory then
            for edge,expires in pairs(memory) do
              if expires<=backendClock then memory[edge]=nil end
            end
          end
          path,isRoad,rerr,detour,laneAction=ai.buildDetourRoute(
            car.ai.path,car.ai.pathIndex,s.pos,s.forward,
            ai.continuationOrdinal(car,false),car.halfWidth,car.roadProfile,obstacle,memory,budget,car._roadPolicyFailures or 0,car,allowLaneChange)
        end
      end
    elseif not atEnd and threat and threat<=-100000 then
      rerr='obstruction_proxy_unavailable'
    else
      -- At an exhausted route, continuation takes precedence over detours.
      path,isRoad,rerr,forced,forcedReason=buildContinuation(car,routeDistance,randomization,budget,atEnd)
    end
  else
    path,isRoad,rerr,forced,forcedReason=buildContinuation(car,routeDistance,randomization,budget,atEnd)
  end
  if routeCode==2 and isRoad and not atEnd and not detour and not laneAction
      and ai.sameObstructedMovement(car.ai.path,car.ai.pathIndex,path,s.pos,s.forward) then
    isRoad=false;rerr='unchanged_obstructed_movement'
  end
  if isRoad and path and #path>=2 then
    car._roadPolicyFailures=nil;car._roadPolicyRetryAt=nil
    -- Send first. A failed carrier command cannot silently desynchronize
    -- the GELua route from the authoritative VLUA physics/AI route.
    local routeSent=vluaBridge.setRoute(car.id,path,detourAttemptId)
    if routeSent then
      if routeCode~=2 then routeRecovery.reset(car) end
      if forced then
        log('I',TAG,string.format('Forced route continuation: car %d model=%s rejected=%s nodes=%d',car.id,tostring(car.vehicleModel),forcedReason or car.ai.routeError or 'route endpoint',#path))
      end
      car.ai.path=path;car.ai.pathIndex=2
      car.ai.routeIsRoad=isRoad;car.ai.routeError=rerr
      routeIsRoad=isRoad;routeError=rerr
      if routeCode==2 or laneOnly then
        local info=car._detourStats or {attempts=0,successes=0,failures=0}
        info.successes=info.successes+1
        info.lastResult=laneAction and (laneAction..'_command_queued') or detour and 'detour_command_queued' or 'continuation_command_queued'
        info.lastAt=backendClock
        if detour then
          info.from=tostring(detour.from);info.to=tostring(detour.to)
          info.oldNext=tostring(detour.oldNext);info.branchDistance=detour.branchDistance
          local memory=car._rerouteRejectedMovements or {}
          memory[tostring(detour.from)..'>'..tostring(detour.to)]=backendClock+35
          car._rerouteRejectedMovements=memory
        else
          info.from=nil;info.to=nil;info.oldNext=nil;info.branchDistance=nil
        end
        car._detourStats=info
      end
    else
      rerr='worker_route_command_failed'
      isRoad=false
    end
  end
  if not isRoad and laneOnly then
    car._detourAckQueued=vluaBridge.detourFailed(car.id,detourAttemptId,rerr,0)
  elseif not isRoad then
    if routeCode==2 and not detour and (not obstacle or atEnd) then
      routeRecovery.failed(car,backendClock,s.pos,'continuation',rerr)
    elseif routeCode~=2 then
      routeRecovery.failed(car,backendClock,s.pos,'continuation',rerr)
    end
    car._roadPolicyFailures=math.min(6,(car._roadPolicyFailures or 0)+1)
    local backoff=math.min(18,0.75*2^(car._roadPolicyFailures-1))*(vluaBridge.getDecisionTimingPercent()*0.01)
    if routeCode==2 then backoff=math.max(4,backoff) end
    if atEnd then backoff=math.min(backoff,2) end
    car._roadPolicyRetryAt=backendClock+backoff
    car.ai.routeError=rerr or 'No legal graph continuation'
    if routeCode==2 then
      -- A search failure is NOT a successful route handoff.  Acknowledge
      -- it explicitly so the worker releases its pending latch and can
      -- request another attempt when the retry interval expires.
      car._detourAckQueued=vluaBridge.detourFailed(car.id,detourAttemptId,
        car.ai.routeError,backoff)
    end
  end
  if routeCode==2 or laneOnly then
    local info=car._detourStats or {attempts=0,successes=0,failures=0}
    info.attempts=info.attempts+1
    if not isRoad then info.failures=info.failures+1;info.lastResult=rerr end
    info.lastAt=backendClock
    car._detourStats=info
    if trafficReplay.recording then trafficReplay.routeRequest(car.id,car._populationEpoch or 0,detourAttemptId,threat,laneAction,laneReason,info.lastResult,routeCode) end
  end
end

local function serviceRoutes(budget,playerCollision,allManualBodies,trafficBodyCount)
  local count=#cars
  if count==0 or budget.remaining==0 then return end
  local index=routeSchedule.cursor
  for i=1,count do
    index=index+1
    if index>count then index=1 end
    local car=cars[index]
    if car._routeCode then
      if car.parkedStatus or not car.ai or car.disabled or car.manualControlled or car.paused or car.dormant or car._ambientAwaitingPose or car._ambientEmergencyPending then
        car._routeCode=nil
      else
        local ready=not car.routeRequestPending or backendClock-car.routeRequestPending>=0.75
        local worker=ready and car._routeCode and (car._routeCode==3 or backendClock>=(car._roadPolicyRetryAt or 0))
        if worker then
          routeSchedule.cursor=index
          local live=routeSchedule.liveBudget
          live.remaining=1
          local t,g=profiler.begin(true)
          serviceWorkerRoute(car,car._routeCode,live,playerCollision,allManualBodies,trafficBodyCount)
          profiler.finish('fleet.update.liveRouting',t,g,1-live.remaining)
          budget.remaining=budget.remaining-(1-live.remaining)
          return
        end
      end
    end
  end
end

function M.stashForMission()
  missionStash=missionStash or {}
  for _,car in ipairs(cars) do
    if not car.dormant then
      missionStash[car]=car.paused==true
      M.setPaused(car.id,true)
      car.dormant=true
      fleetVisuals.hideDormant(car)
      skidSfx.remove('vlua:'..car.id)
      scrapeSfx.remove('fleet-body:'..car.id)
      customSfx.resetAmbient(car.id)
    end
  end
  guihooks.trigger('EnvTrafficTrafficChanged')
end

function M.restoreMissionTraffic()
  if not missionStash then return end
  for _,car in ipairs(cars) do
    local wasPaused=missionStash[car]
    if wasPaused~=nil then
      car.dormant=false
      M.setPaused(car.id,wasPaused)
    end
  end
  missionStash=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
end

function M.onUpdate(dt,realDt,playerCollision,allManualBodies,trafficBodyCount,geLuaVehicleCount)
  if not dt or dt<=0 then return end
  local pt,pg=profiler.begin(true)
  backendClock=backendClock+dt
  -- V481: water queries are admitted exclusively during the player interaction window.
  if backendMode=="vlua" then vluaBridge.updateInteractedWater(cars,backendClock) end
  manualSignalFrame()
  for _,car in ipairs(cars) do
    if not car.parkedStatus and car.id~=manualCarId then
      -- Stop stale signals if a vehicle is parked, paused, recycled, or its
      -- worker stops reporting. Blink phase itself remains fleet-wide.
      local fresh=car._workerSignalStamp and backendClock-car._workerSignalStamp<0.75
      local side=(not car.disabled and not car.paused and not car.dormant and fresh)
        and (car._ambientWeaveSignal or 'off') or 'off'
      car._indicatorLeft=side=='left'
      car._indicatorRight=side=='right'
      car._indicatorOn=(backendClock%0.85)<0.425
    end
    if car._playerInteracted and backendClock>=(car._playerInteractedUntil or 0) then
      car._playerInteracted=false;car._playerInteractedUntil=nil
      car._playerInteractedPermanent=false;car._waterPacketAt=nil
      skidSfx.remove('vlua:'..car.id)
      scrapeSfx.remove('fleet-body:'..car.id)
    end
    local impact=car._ambientImpactControl
    if not car.dormant and impact and car.nativeComponents
        and (impact.swing.count>0 or next(impact.renderer.bouncing)) then
      ambientDamage.advance(car,impact,dt)
    end
  end

  local phaseT=profiler.begin(false)
  local routeBudget=routeSchedule.budget
  routeBudget.remaining=2
  if not missionStash then
    updateAmbientPopulation(dt,routeBudget)
    updateParkedPopulation(dt)
  end
  profiler.finish('fleet.update.population',phaseT,nil,#cars)
  serviceRoutes(routeBudget,playerCollision,allManualBodies,trafficBodyCount)
  phaseT=profiler.begin(false)
  for i=#activeCars,1,-1 do activeCars[i]=nil end
  for _,car in ipairs(cars) do
    if not car.dormant and not car._ambientAwaitingPose then activeCars[#activeCars+1]=car end
  end
  profiler.finish('fleet.update.activeList',phaseT,nil,#activeCars)
  phaseT=profiler.begin(false)
  local eligible=signalCompliance.update(activeCars,backendClock)
  if eligible~=nil then intelligenceEligibleCars=eligible end
  profiler.finish('fleet.update.signals',phaseT,nil,#activeCars)
  phaseT=profiler.begin(false)
  -- Recycling can restore detached fragments. Collect their live rows only after population mutations.
  registeredDebris.appendCollisionBodies(allManualBodies)
  vluaBridge.onUpdate(dt,cars,realDt or dt,playerCollision,allManualBodies,trafficBodyCount,geLuaVehicleCount,registeredDebris.getPreparedCollisionRows(),
    populationMode and retireAmbient or nil,populationProtectedCarId,manualCarId)
  profiler.finish('fleet.update.workerBridge',phaseT,nil,#cars)
  phaseT=profiler.begin(false)

  for _,car in ipairs(cars) do
    if not car.paused and not (car.parkedStatus and car._vluaPhysicsSleeping and not car.manualControlled) then
      local tread=car.wheelTreadSpeeds
      for i=1,4 do
        local radius=(car.wheelRadii and car.wheelRadii[i]) or car.wheelRadius
        local speed=tread and tread[i] or 0
        car.wheelSpin[i]=((car.wheelSpin[i] or 0)+(speed/math.max(radius or 0.33,0.1))*dt)%TWO_PI
      end
    end
  end
  profiler.finish('fleet.update.wheelSpin',phaseT,nil,#cars)
  profiler.finish("fleet.onUpdate",pt,pg,#cars)
end

function M.setAtlasVisualAlignmentEnabled(v) return vluaBridge.setAtlasVisualAlignmentEnabled(v) end
function M.isAtlasVisualAlignmentEnabled() return vluaBridge.isAtlasVisualAlignmentEnabled() end
function M.setAtlasDetailedSurfaceEnabled(v) return vluaBridge.setAtlasDetailedSurfaceEnabled(v) end
function M.isAtlasDetailedSurfaceEnabled() return vluaBridge.atlasDetailedSurfaceEnabled end
function M.setAtlasComponentSurfacesEnabled(v) return vluaBridge.setAtlasComponentSurfacesEnabled(v) end
function M.isAtlasComponentSurfacesEnabled() return vluaBridge.atlasComponentSurfacesEnabled end
function M.setAtlasSaSweepEnabled(v) return vluaBridge.setAtlasSaSweepEnabled(v) end
function M.isAtlasSaSweepEnabled() return vluaBridge.isAtlasSaSweepEnabled() end
function M.setAtlasSaSweepScale(v) return vluaBridge.setAtlasSaSweepScale(v) end
function M.getAtlasSaSweepScale() return vluaBridge.getAtlasSaSweepScale() end
function M.setAtlasSaSweepCurve(v) return vluaBridge.setAtlasSaSweepCurve(v) end
function M.getAtlasSaSweepCurve() return vluaBridge.getAtlasSaSweepCurve() end
function M.getAtlasSaSweepMs() return vluaBridge.getAtlasSaSweepMs() end
function M.setAtlasSaSweepSquish(v) return vluaBridge.setAtlasSaSweepSquish(v) end
function M.getAtlasSaSweepSquish() return vluaBridge.getAtlasSaSweepSquish() end
function M.setAtlasSaSweepMs(v) return vluaBridge.setAtlasSaSweepMs(v) end
function M.setPairPredictionEnabled(v) return vluaBridge.setPairPredictionEnabled(v) end
function M.isPairPredictionEnabled() return vluaBridge.isPairPredictionEnabled() end
local fleetDebug=require("envTraffic/presentation/fleetDebug")
local debugWithAircraft={}

local function buildDebugDrawList(manualAircraft)
  local debugList=cars
  if not manualAircraft then return debugList end
  local count=0
  if manualAircraft.state then
    count=1;debugWithAircraft[count]=manualAircraft
  else
    for i=1,#manualAircraft do
      local aircraft=manualAircraft[i]
      if aircraft and aircraft.state then
        count=count+1;debugWithAircraft[count]=aircraft
      end
    end
  end
  if count==0 then return debugList end
  for i=1,#cars do
    count=count+1;debugWithAircraft[count]=cars[i]
  end
  for i=count+1,#debugWithAircraft do debugWithAircraft[i]=nil end
  return debugWithAircraft
end

-- Existing detailed chassis PM is the sole ambient editor handle.
function M.eachEditorBody(visit)
  for _,car in ipairs(cars) do
    if not car.dormant and not car._ambientEmergencyPending and car.state and car.body then
      visit(car,car.body)
    end
  end
end
function M.placeEditorBody(car,id)
  if car.body and (not id or car.body:getID()==id) then
    fleetVisuals.placeEditorBody(car)
  end
end
function M.editorTeleportBody(car,pose)
  if car.dormant or not car.state then return false,'Ambient vehicle unavailable' end
  local s=car.state
  local old=pausePose(s)
  copyPoseVector(s.pos,pose.pos)
  copyPoseVector(s.forward,pose.forward)
  copyPoseVector(s.up,pose.up)
  local f,u=s.forward,s.up
  s.right.x,s.right.y,s.right.z=f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x
  if backendMode=='vlua' and not vluaBridge.setPaused(car,car.paused==true) then
    copyPoseVector(s.pos,old.pos);copyPoseVector(s.right,old.right)
    copyPoseVector(s.forward,old.forward);copyPoseVector(s.up,old.up)
    return false,'Ambient worker rejected editor pose'
  end
  zeroVector(s.moveSpeed);zeroVector(s.turnSpeed)
  zeroVector(s.frictionMoveSpeed);zeroVector(s.frictionTurnSpeed)
  if car.paused then car._pauseAnchor=pausePose(s) end
  car._handoffPoseHistory=nil;car.externalPrevSnapshot=nil;car.externalCurrSnapshot=nil
  handoffTimeline.worker(car,backendClock,s,s.effectiveSteerAngle,car._vluaWheelCompressions)
  car._lastGroundPose=nil;car._lastGroundResult=nil;car._lastGroundQueryAt=-1e9
  car._lastWorldContactPose=nil;car._worldHadHits=nil
  return true
end

function M.eachNavigationDebugCar(fn,context)
  for i=1,#cars do
    local car=cars[i]
    if not car.dormant then fn(car,context) end
  end
end

function M.onPreRender(dtReal,dtSim,manualAircraft)
  local pt,pg=profiler.begin(true)
  fleetVisuals.present(dtReal,dtSim,backendMode,backendClock,accumulator)
  if trafficReplay.active then trafficReplay.tick(cars,dtReal,dtSim) end
  local debugList
  if debugEnabled or debugDummiesEnabled then
    debugList=buildDebugDrawList(manualAircraft)
    if debugEnabled then
      local dtp,dgp=profiler.begin(false)
      fleetDebug.draw(debugList,debugPreviewOnlyCarId,poseComparisonOverlay,backendClock,vluaBridge.isAtlasVisualAlignmentEnabled(),
        vluaBridge.isAtlasSaSweepEnabled() and vluaBridge.getAtlasSaSweepMs()*.05*vluaBridge.getAtlasSaSweepScale() or 0,
        vluaBridge.getAtlasSaSweepCurve(),vluaBridge.getAtlasSaSweepSquish())
      profiler.finish("fleet.debugDraw",dtp,dgp,#cars)
    end
    if debugDummiesEnabled then
      fleetDebug.drawDummies(debugList,debugPreviewOnlyCarId,vluaBridge.isAtlasVisualAlignmentEnabled())
    end
  end
  profiler.finish("fleet.onPreRender",pt,pg,#cars)
  return debugEnabled and debugList or nil
end

function M.setHandlingLine(line)
  -- A fleet-wide vehicle handling override is not a valid ownership model.
  -- Each car must resolve its own handling from its vehicle.json descriptor.
  return false,"ambient handling is owned by each vehicle.json; use a per-vehicle manual override instead"
end

M.getStallWatchEnabled=vluaBridge.getStallWatchEnabled
M.setStallWatchEnabled=vluaBridge.setStallWatchEnabled

function M.setProfilerEnabled(value)
  vluaBridge.setProfilerEnabled(value)
  return true
end

function M.setProfilerStride(value)
  return vluaBridge.setProfilerStride(value)
end

function M.resetProfiler()
  handoffTimeline.reset()
  vluaBridge.resetProfiler()
  return true
end

-- V229 one-shot context corresponding to an autonomous VLUA stall report.
-- Diagnostic only; do not force route creation or wake dormant population.
function M.onVluaStallDump(carrierId,carId,epoch,episode)
  if not vluaBridge.getStallWatchEnabled() then return false end
  carId=tonumber(carId)
  if not carId then return false end
  local car
  for i=1,#cars do
    if cars[i].id==carId then car=cars[i];break end
  end
  if not car or car.dormant or car.paused or (car._populationEpoch or 0)~=(tonumber(epoch) or -1) then
    log('W','EnvTrafficStallWatch',string.format(
      '[car=%d episode=%s] GELua snapshot ignored (car unloaded, paused or recycled)',carId,tostring(episode)))
    return false
  end
  local p=car.state and car.state.pos
  local aiState=car.ai or {}
  local profile=car.roadProfile
  log('W','EnvTrafficStallWatch',string.format(
    '[car=%d episode=%s] GELUA catalogModel=%s config=%s roadClass=%s big=%s roadClassSource=%s dormant=%s paused=%s manual=%s epoch=%d gePosition=%.3f,%.3f,%.3f geRouteIndex=%s/%d geRouteError=%s awaitingPose=%s',
    carId,tostring(episode),tostring(car.vehicleModel),tostring(car.vehicleConfig),
    tostring(profile and profile.size),tostring(profile and profile.big),tostring(profile and profile.sizeSource),
    tostring(car.dormant),tostring(car.paused),
    tostring(car.manualControlled),car._populationEpoch or 0,
    p and p.x or 0,p and p.y or 0,p and p.z or 0,
    tostring(aiState.pathIndex),aiState.path and #aiState.path or 0,
    tostring(aiState.routeError),tostring(car._ambientAwaitingPose)))
  log('W','EnvTrafficStallWatch',string.format(
    '[car=%d episode=%s] GELUA state parked=%s parkedStatus=%s disabled=%s status=%s routeFailures=%s routeRetryIn=%.2fs',
    carId,tostring(episode),tostring(car.parkedStatus~=nil),tostring(car.parkedStatus),tostring(car.disabled==true),
    tostring(aiState.workerStatus),tostring(car._roadPolicyFailures or 0),math.max(0,(car._roadPolicyRetryAt or backendClock)-backendClock)))
  local blockerId=aiState.workerBlocker
  if not blockerId or blockerId<0 then blockerId=aiState.lastThreatId end
  local blocker=blockerId and blockerId>=0 and findCar(blockerId)
  if blocker then
    log('W','EnvTrafficStallWatch',string.format(
      '[car=%d episode=%s] GELUA blockerId=%d blockerModel=%s blockerParked=%s blockerParkedStatus=%s blockerDisabled=%s blockerDormant=%s blockerStatus=%s',
      carId,tostring(episode),blocker.id,tostring(blocker.vehicleModel),tostring(blocker.parkedStatus~=nil),
      tostring(blocker.parkedStatus),tostring(blocker.disabled==true),tostring(blocker.dormant==true),tostring(blocker.ai and blocker.ai.workerStatus)))
  else
    log('W','EnvTrafficStallWatch',string.format('[car=%d episode=%s] GELUA blockerId=%s blockerModel=unresolved',carId,tostring(episode),tostring(blockerId)))
  end
  return true
end

function M.onVluaCollisionStats(...) return vluaBridge.reportCollisionStats(...) end
function M.onVluaChassisProfile(...) return vluaBridge.reportChassisProfile(...) end
function M.onVluaPhysicsStages(...) return vluaBridge.reportPhysicsStages(...) end
function M.onVluaTrafficReplay(...) return vluaBridge.reportTrafficReplay(...) end
function M.onVluaTrafficReplayEnd(...) return vluaBridge.reportTrafficReplayEnd(...) end
function M.onVluaSpikeTrace(...) return vluaBridge.reportSpikeTrace(...) end
function M.onVluaPipelineTrace(...) return vluaBridge.reportPipelineTrace(...) end
function M.startTrafficReplay() return vluaBridge.startTrafficReplay() end
function M.stopTrafficReplay() return vluaBridge.stopTrafficReplay() end
function M.trafficReplayStatus() return vluaBridge.trafficReplayStatus() end
function M.finishTrafficReplay(reason) vluaBridge.finishTrafficReplay(reason) end
function M.getProfilerCapture() return vluaBridge.getProfilerCapture() end

function M.onVluaProfile(...)
  return vluaBridge.reportProfile(...)
end

function M.onVehicleSpawned(id)
  vluaBridge.lockCarrierSelection()
end

function M.onVehicleDestroyed(id)
  vluaBridge.onVehicleDestroyed(id)
end

-- Cheap profiler feed: only cumulative numbers, no traffic snapshots or arrays.
function M.getHitchCounters()
  local claims,releases=0,0
  local wakes,sleeps=vluaBridge.getHitchCounters()
  return fleetVisuals.bodyWrites(),fleetVisuals.wheelWrites(),claims,releases,wakes,sleeps,
    glow.getRuntimeReloadCount()
end

function M.getIntelligenceSettings() return intelligenceZone.getSettings() end
function M.setIntelligenceFocusMode(mode) return intelligenceZone.setMode(mode) end
function M.setIntelligenceRadius(meters) return intelligenceZone.setRadius(meters) end
-- V303 read-only crash recorder sampling. No fleet debug/AI/profiler side effects.
-- EnvTraffic local velocities are in world displacement per GTA tick: 50x is SI.
function M.getCrashSnapshotNearby(x,y,z,radius,limit)
  if type(x)~='number' or type(y)~='number' or type(z)~='number' then return {} end
  local rows={}
  local r=tonumber(radius) or 45
  local r2=r*r
  for i=1,#cars do
    local car=cars[i]
    local s=car.state
    local p=s and s.pos
    if p and not car.dormant then
      local dx,dy,dz=p.x-x,p.y-y,p.z-z
      local dist2=dx*dx+dy*dy+dz*dz
      if dist2<=r2 then
        local v,t=s.moveSpeed,s.turnSpeed
        rows[#rows+1]={id=car.id,model=car.vehicleModel,distanceM=math.sqrt(dist2),
          positionXYZM={p.x,p.y,p.z},
          velocityXYZMps=v and {v.x*50,v.y*50,v.z*50} or nil,
          angularVelocityXYZRadps=t and {t.x*50,t.y*50,t.z*50} or nil,
          forward=s.forward and {s.forward.x,s.forward.y,s.forward.z} or nil,
          right=s.right and {s.right.x,s.right.y,s.right.z} or nil,
          massKg=s.mass,manualControlled=car.manualControlled==true,
          paused=car.paused==true,workerStatus=car.ai and car.ai.workerStatus}
      end
    end
  end
  table.sort(rows,function(a,b) return a.distanceM<b.distanceM end)
  local n=math.max(1,math.min(tonumber(limit) or 12,24))
  for i=#rows,n+1,-1 do rows[i]=nil end
  return rows
end
function M.getInspectorRows() return fleetTelemetry.getInspectorRows(cars,backendClock) end
function M.setDisabled(id,value)
  for i=1,#cars do
    local car=cars[i]
    if car.id==id then
      if not value and car.catalogueOwned and not car.manualControlled then
        return false,'Catalogue traffic can only be enabled by taking manual control'
      end
      if not value and (car.healthDisabled or car.waterLocked or car.explosionLocked) then
        return false,'Vehicle must be reset or recycled after health damage, flooding, or self-explosion'
      end
      if not vluaBridge.setDisabled(car,value==true) then return false,'Worker unavailable' end
      car._manualDisabled=value==true
      car.disabled=car._manualDisabled or car.waterDisabled==true
      car.controls.drive=0;car.controls.brake=0;car.controls.steer=0
      car._indicatorLeft=false;car._indicatorRight=false
      car._driverSignal='off';car._brakeLightSignal=false
      car.routeRequestPending=nil
      car._routeCode=nil
      car._detourAttemptId=nil
      return true
    end
  end
  return false,'Unknown VLua traffic vehicle'
end
-- Read-only worker clock extrapolation, used only when the map debugger is on.
function M.getSignalClock()
  for i=1,#cars do
    local c=cars[i]
    if c._workerSignalClock and c._workerSignalStamp
        and backendClock-c._workerSignalStamp<2 then
      return c._workerSignalClock+math.max(0,backendClock-c._workerSignalStamp)
    end
  end
end
-- V183.4: read-only, 10 Hz sound candidate scan. Does not create rows,
-- enumerate scene objects, or change worker/physics state.
-- Collision profiling visualization is independent of ambient audio/population.
-- This iterator is called only while the skin debug checkbox is enabled.
-- Prewarm sound pairs against the actual allocated fleet, including dormant reserves.
function M.forEachEngineAudioCar(fn)
  if not populationMode then return end
  for i=1,#cars do fn(cars[i]) end
end
function M.forEachAudioCar(fn)
  if not enabled or not populationMode or type(fn)~='function' then return end
  for i=1,#cars do if not cars[i].parkedStatus or cars[i].manualControlled then fn(cars[i]) end end
end
function M.scrapePresentation(scrape)
  for i=1,#cars do
    local car=cars[i]
    if not car.paused and not car.dormant then
      local pose=car.renderPose or car.state
      scrape.presentation('fleet-body:'..car.id,pose)
      skidSfx.presentation('vlua:'..car.id,pose)
    end
  end
end
function M.lockExplosion(id)
  for i=1,#cars do
    local car=cars[i]
    if car.id==id then
      car.explosionLocked=true
      return M.setDisabled(id,true)
    end
  end
  return false,'Unknown VLua traffic vehicle'
end
function M.setHealth(id,value)
  for i=1,#cars do
    local car=cars[i]
    if car.id==id then
      vehicleHealth.set(car,value,function() M.setDisabled(id,true) end,function() M.setDisabled(id,false) end)
      return true
    end
  end
  return false,'Unknown VLua traffic vehicle'
end
function M.getAmbientRows() return fleetTelemetry.getAmbientRows(cars) end
local function grabGeometry(car)
  if not car.dormant and not car.paused and not car._ambientAwaitingPose then
    return car.renderPose or car.state,car.vehicleDef.collision
  end
end
function M.getGrabFragmentOwner(car)
  local c=car._ambientImpactControl
  return c and c.fragmentOwner,car.bodyVisualZOffset or 0
end
function M.eachGrabSupport(car,pose,visit)
  for i,w in ipairs(car.wheelLocals) do
    local c=car.contacts and car.contacts[i]
    local compression=pose.wheelCompression and pose.wheelCompression[i] or (c and c.hit and c.compression or nil)
    visit(-i,w,core.landWheelCoordinates(w,car.wheelRadii and car.wheelRadii[i] or car.wheelRadius,car.state.handling,compression))
  end
end
function M.eachGrabVehicle(fn,camera,radiusSq)
  if not camera or not enabled or backendMode~='vlua' then return end
  for i=1,#cars do
    local car=cars[i]
    if not presentationLod.isFar(car.state.pos,camera,radiusSq) then
      local pose,shape=grabGeometry(car)
      if pose and shape then fn(car,pose,shape,M) end
    end
  end
end
function M.grabPose(car,epoch)
  if enabled and backendMode=='vlua' and findCar(car.id)==car and (car._populationEpoch or 0)==epoch then
    return grabGeometry(car)
  end
end
function M.sendGrab(car,epoch,points,strength)
  if findCar(car.id)~=car or (car._populationEpoch or 0)~=epoch then return false end
  return vluaBridge.setGrabTargets(car,epoch,points,strength)
end
function M.getExplosionPosition(id)
  for i=1,#cars do
    local car=cars[i]
    if car.id==id and not car.dormant and not car._ambientAwaitingPose then
      return car.state.pos
    end
  end
end
-- Tank shells can target the VLua population directly by its worker entity ID.
-- The recipient is resolved before any panel-distance selection.
function M.explosionContact(blast)
  if not enabled or backendMode~='vlua' then return end
  for i=1,#cars do
    local car=cars[i]
    if not car.dormant and not car.paused and not car._ambientAwaitingPose and (not blast.vluaHit[car.id] or (blast.fireRadius>0 and not blast.vluaFireHit[car.id])) then
      local s=car.state
      local dx,dy,dz=s.pos.x-blast.x,s.pos.y-blast.y,s.pos.z-blast.z
      local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
      local geometry=car.vehicleDef.collision
      if geometry and geometry.spheres then
        local r,f,u=s.right,s.forward,s.up
        local nearest=math.huge
        for j=1,#geometry.spheres do
          local sp=geometry.spheres[j]
          local x=dx+r.x*sp[1]+f.x*sp[2]+u.x*sp[3]
          local y=dy+r.y*sp[1]+f.y*sp[2]+u.y*sp[3]
          local z=dz+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]
          local d=math.sqrt(x*x+y*y+z*z)-sp[4]
          if d<nearest then nearest=d end
        end
        dist=math.max(0,nearest)
      end
      if dist<=blast.radius and dist<=blast.maxRadius then
        if blast.fireRadius>0 and dist<=blast.fireRadius and not blast.vluaFireHit[car.id] then
          blast.vluaFireHit[car.id]=true
          blast.ignite(blast,{kind='ambient',id=car.id,shape=geometry})
        end
        if not blast.vluaHit[car.id] then
          local len=math.sqrt(dx*dx+dy*dy+dz*dz)
          if len<0.001 then dx,dy,dz=0,0,1;len=1 end
          local sourceScale=(blast.source and blast.source.kind=='vlua' and blast.source.id==car.id)
            and blast.sourceChassisStrength or 1
          local strength=blast.impulse*(1-dist/blast.maxRadius)^blast.falloff*sourceScale
          local mass=math.max(1,s.mass or 1000)
          local v=strength/(mass*50*len)
          local up=blast.upBias*strength/(mass*50)
          local axisX,axisY,axisZ=-dy,dx,0
          local axisLen=math.sqrt(axisX*axisX+axisY*axisY+axisZ*axisZ)
          local turn=axisLen>0.001 and blast.cogBias*strength/(mass*50)*0.6/axisLen or 0
          if sourceScale==0 or vluaBridge.applyExplosionImpulse(car,dx*v,dy*v,dz*v+up,
                axisX*turn,axisY*turn,axisZ*turn) then
            blast.vluaHit[car.id]=true
            ambientDamage.explosionDamage(car,blast)
            vehicleHealth.explosion(car,blast,dist,'explosionTraffic',function() M.setDisabled(car.id,true) end)
          end
        end
      end
    end
  end
end

function M.onGunProjectileImpact(id,position,velocity)
  for _,car in ipairs(cars) do
    if car.id==id and not car.dormant then
      vehicleHealth.gun(car,function() M.setDisabled(car.id,true) end)
      return ambientDamage.tankImpact(car,position,velocity,backendClock,true)
    end
  end
  return 0
end
function M.onTankProjectileImpact(id,position,velocity,isGun)
  id=tonumber(id)
  if not id then return 0 end
  for _,car in ipairs(cars) do
    if car.id==id and not car.dormant and car.nativeComponents then
      return ambientDamage.tankImpact(car,position,velocity,backendClock,isGun)
    end
  end
  return 0
end
function M.getCameraTarget(id,vfxOnly) return fleetTelemetry.getCameraTarget(cars,id,vfxOnly) end
function M.hasCarId(id) return fleetTelemetry.hasCarId(cars,id) end
function M.getLabTrafficControls()
  return enabled and #cars>0,#cars,backendMode,MAX_CARS
end
function M.getVehicleMix(out)
  fleetTelemetry.fillVehicleMix(cars,out)
  return lastError
end
function M.getSnapshot()
  return fleetTelemetry.getSnapshot({
    cars=cars,backendMode=backendMode,enabled=enabled,maxCars=MAX_CARS,physicsHz=PHYSICS_HZ,
    totalTicks=totalTicks,droppedTicks=droppedTicks,debugEnabled=debugEnabled,debugDummiesEnabled=debugDummiesEnabled,
    routeIsRoad=routeIsRoad,routeError=routeError,
    initialRouteLengthMeters=initialRouteLengthMeters,
    requestedSpawnDistanceMeters=requestedSpawnDistanceMeters,
    initialCloseSpawnPairs=initialCloseSpawnPairs,
    initialMinimumSpawnGapMeters=initialMinimumSpawnGapMeters,
    lastError=lastError,
    debugDrawMetrics=fleetDebug.snapshot(),
    rawWorkerPhysicsPresentation=fleetVisuals.isRawWorkerPhysicsPresentation(),
    poseComparisonOverlay=poseComparisonOverlay,
    trafficSignals=signalCompliance.getStatus(),
    intelligenceSettings=intelligenceZone.getSettings(),
    intelligenceEligibleCars=intelligenceEligibleCars,
    ambient=M.getAmbientSnapshot(),
  })
end

function M.refreshVehicleList()
  return vehicleResources.refreshCatalog()
end
function M.getVehicleList() return catalog.getEntryList() end
function M.getVehiclePacks() return catalog.getPackList() end
function M.setVehiclePackEnabled(id,enabled)
  local ok,reason=catalog.setPackEnabled(id,enabled)
  if ok then vehicleResources.invalidateSelection() end
  return ok,reason
end
function M.getVehicleExclusions() return catalog.getExcludedModels() end
function M.addVehicleExclusion(model)
  local ok,reason=catalog.excludeModel(model)
  if ok then vehicleResources.invalidateSelection() end
  return ok,reason
end
function M.removeVehicleExclusion(model)
  local ok,reason=catalog.removeExclusion(model)
  if ok then vehicleResources.invalidateSelection() end
  return ok,reason
end
function M.getVehicleExclusionError() return catalog.getExclusionSettingsError() end
function M.probeCatalogModel(model) return catalog.probeModel(model) end
function M.getAtlasCollisionStatus() return vluaBridge.getAtlasCollisionStatus() end
function M.onAtlasCollisionStatus(...) return vluaBridge.onAtlasCollisionStatus(...) end
function M.hasActiveTraffic()
  if not enabled then return false end
  if not populationMode then return #cars>0 end
  for _,car in ipairs(cars) do if not car.dormant then return true end end
  return false
end
function M.setVehicleEnabled(path,enabled)
  local ok,reason=catalog.setEnabled(path,enabled)
  if ok then vehicleResources.invalidateSelection() end
  return ok,reason
end
function M.selectAllVehicles(enabled)
  local ok,reason=catalog.selectAll(enabled)
  if ok then vehicleResources.invalidateSelection() end
  return ok,reason
end


function M._installStartupTiming(C)
  C.wrap(M,'spawnAmbient','fleet.core.spawnAmbient',false)
  C.wrap(M,'addCatalogueVehicle','fleet.core.addCatalogueVehicle',false)
  C.wrap(M,'onPreRender','GE.wait.fleetPreRender',ambientStartup.primaryPending)
  C.wrap(M,'onVluaPoseFlatBatch','GE.wait.poseBatch',ambientStartup.primaryPending)
  C.bind('fleet.core.startFleetWorker',startFleetWorker,function(f) startFleetWorker=f end)
  C.wrap(core,'newState','GE.physics.newState',false)
  C.wrap(core,'parseHandlingLine','GE.physics.parseHandlingLine',false)
  C.wrap(core,'convertHandlingToGameUnits','GE.physics.convertHandling',false)
  C.wrap(M,'onUpdate','GE.wait.fleetUpdate',ambientStartup.primaryPending)
  C.bind('fleet.core.updateAmbientPopulation',updateAmbientPopulation,function(f) updateAmbientPopulation=f end)
  C.bind('fleet.core.updateParkedPopulation',updateParkedPopulation,function(f) updateParkedPopulation=f end)
  C.bind('fleet.core.serviceRoutes',serviceRoutes,function(f) serviceRoutes=f end)
  C.wrap(M,'destroy','fleet.core.destroy',false)
  C.bind('fleet.core.makeCar',makeCar,function(f) makeCar=f end,false,function(_,_,_,_,_,opts) return (opts.parked and 'parked:' or 'road:')..opts.selectedVehicle.def.model end)
  C.bind('fleet.core.clearCars',clearCars,function(f) clearCars=f end,false)
  C.bind('fleet.core.playerPopulationFocus',playerPopulationFocus,function(f) playerPopulationFocus=f end,false)
  C.bind('fleet.core.surfaceHeight',surfaceHeight,function(f) surfaceHeight=f end,false)
end
return M
