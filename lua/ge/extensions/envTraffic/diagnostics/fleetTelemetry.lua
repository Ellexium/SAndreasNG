-- Read-only fleet/Inspector snapshot and camera target projections.
-- No ownership of vehicle bodies, planner state, or simulation ticks.
local M={}
local core=require("envTraffic/physics/geRuntime")
local catalog=require("envTraffic/catalog/catalog")
local resources=require("envTraffic/fleet/vehicleResources")
local fleetVisuals=require("envTraffic/presentation/fleetVisuals")
local vluaBridge=require("envTraffic/bridge/workerBridge")
local trafficReplay=require('envTraffic/diagnostics/trafficReplay')
local nightLighting=require("envTraffic/presentation/timeOfDay")
local presentationLod=require('envTraffic/presentation/lod')
local driverFocus=require('envTraffic/traffic/driverFocus')
function M.fillVehicleMix(cars,mix)
  for model in pairs(mix) do mix[model]=nil end
  for _,car in ipairs(cars) do
    local model=car.vehicleModel or 'unknown'
    mix[model]=(mix[model] or 0)+1
  end
  return mix
end
local function appendCatalogSnapshot(s,ctx)
  local mix=M.fillVehicleMix(ctx.cars,{})
  local status=catalog.getStatus()
  local invalidCount=0
  for _ in pairs(resources.loadErrors()) do invalidCount=invalidCount+1 end
  s.vehicleMix=mix
  s.catalogFound=status.found
  s.catalogEnabled=status.enabled
  s.catalogModels=status.models
  s.catalogLoadFailures=invalidCount
  s.catalogErrors=resources.loadErrors()
  s.catalogError=status.error
  s.catalogRejected=status.failures
  s.lastError=ctx.lastError
end

-- Called only while the Ambient Traffic tab is displayed; no fleet-loop work.
function M.getAmbientRows(cars)
  local ref=presentationLod.distanceReference()
  local out={}
  for _,car in ipairs(cars) do
    local p=car.state and car.state.pos
    local d=ref and p and math.sqrt((p.x-ref.x)^2+(p.y-ref.y)^2+(p.z-ref.z)^2) or nil
    out[#out+1]={id=car.id,model=car.vehicleModel or 'unknown',
      status=car.disabled and 'DISABLED' or car.dormant and 'dormant' or car._ambientFalling and 'falling' or car.parkedStatus==31 and 'PARKED' or car.parkedStatus==32 and 'DISTURBED' or 'active',
      manualDisabled=car._manualDisabled==true,waterDisabled=car.waterDisabled==true,
      locked=car.healthDisabled or car.waterLocked or car.explosionLocked,
      health=car.health,distance=d}
  end
  table.sort(out,function(a,b) return (a.distance or math.huge)<(b.distance or math.huge) end)
  return out
end

local inspectorPlayers,inspectorViews,viewLabels={},{},{}
local function labelPlayerView(player)
  local ctx=core_camera.getContextIdForPlayer(player)
  if not ctx and player==0 and not inspectorViews.split then ctx='main' end
  if not ctx then return end
  local label='P'..(player+1)
  viewLabels[ctx]=viewLabels[ctx] and (viewLabels[ctx]..'/'..label) or label
end
local function sampleInspectorReferences()
  driverFocus.collect(inspectorPlayers)
  presentationLod.collectCameras(inspectorViews)
  for ctx in pairs(viewLabels) do viewLabels[ctx]=nil end
  if not core_camera or inspectorViews.count==0 then return end
  if settings.getValue('multiseat') and core_multiseat.isMultiseatActive() then
    local players=core_multiseat.getJoinedPlayers()
    for i=1,#players do labelPlayerView(players[i]) end
  else labelPlayerView(0) end
end
local function frustumLabel(car)
  local state=car.state
  if not (car.halfWidth and car.frontExtent and car.rearExtent and car.halfHeight
      and state.right and state.forward and state.up) then return 'Unknown bounds' end
  local label
  for i=1,inspectorViews.count do
    local cam=inspectorViews[i]
    if presentationLod.visible(cam,car) then
      local name=viewLabels[cam.context] or cam.context
      label=label and (label..', '..name) or name
    end
  end
  if not inspectorViews.complete then return label and (label..' + unknown') or 'Unknown' end
  return label or 'Offscreen'
end
local visualRateLabels={[0]='Near',[1]='25 Hz',[2]='10 Hz'}
local function admissionLabels(car)
  if car.dormant then return 'Reserve','Paused' end
  local hz,physical,simple=vluaBridge.getAdmission(car.id)
  local tier=visualRateLabels[car._lastPresentationTier] or 'Pending'
  local visual=car._offscreenFrozen and 'Hidden' or car._hybridVloOnly and ('VLO '..tier)
    or car._hybridDistanceShell and ('Shell '..tier) or tier
  local physics=car.paused and 'Paused' or car._vluaPhysicsSleeping and 'Sleeping' or hz and (hz..' Hz') or 'Pending'
  local collision=car.paused and 'Paused' or physical==nil and 'Pending'
    or physical and 'Full chassis' or simple and 'Path only' or 'Avoidance only'
  if car.disabled and not car.paused and physical~=nil then
    collision=physical and 'Contacts (AI off)' or 'No chassis contacts (AI off)'
  end
  return visual..' / '..physics,collision
end

-- On-demand table, sampled only while the inspector tab is visible.
function M.getInspectorRows(cars,backendClock)
  local rows={}
  if #cars==0 then return rows end
  sampleInspectorReferences()
  for _,car in ipairs(cars) do
    local a=car.ai or {}
    local p=car.state.pos
    local cameraDistance2=presentationLod.nearestDistanceSquared(inspectorViews,p)
    local playerDistance2,nearest=driverFocus.nearest(inspectorPlayers,p)
    local nearestLabel=nearest and string.format('P%d (%.0f m)%s',nearest.player+1,math.sqrt(playerDistance2),inspectorPlayers.complete and '' or ' ?') or 'Unknown'
    local lodStatus,collisionStatus=admissionLabels(car)
    rows[#rows+1]={
      id=car.id,model=car.vehicleModel or 'unknown',
      classificationSize=car.roadProfile and car.roadProfile.size or '',
      classificationBig=car.roadProfile and car.roadProfile.big==true or false,
      classificationSizeSource=car.roadProfile and car.roadProfile.sizeSource or 'not found',
      catalogueOwned=car.catalogueOwned==true,
      manualControlled=car.manualControlled==true,paused=car.paused==true,
      playerInteracted=car._playerInteracted==true and (car._playerInteractedUntil or 0)>backendClock,
      playerInteractedPermanent=car._playerInteractedPermanent==true,
      playerInteractedSeconds=car._playerInteractedPermanent and math.huge
        or math.max(0,(car._playerInteractedUntil or 0)-backendClock),
      folder=car.sceneFolder and car.sceneFolder.name,
      cameraDistance=cameraDistance2 and math.sqrt(cameraDistance2),
      lodStatus=lodStatus,collisionStatus=collisionStatus,
      nearestPlayer=nearestLabel,frustum=frustumLabel(car),
      dormant=car.dormant==true,
      speedKmh=car.externalSpeedKmh or core.speedKmh(car.state),
      workerStatus=car.disabled and 'DISABLED' or car.dormant and 'DORMANT' or car.paused and 'PAUSED' or car.manualControlled and 'MANUAL' or (a.workerStatus or 'DRIVE'),
      workerWait=a.workerWait or 0,workerBlocker=a.workerBlocker,
      decisionCode=a.passDecisionCode or 0,
      parked=car.parkedStatus~=nil,disabled=car.disabled==true,
      manualDisabled=car._manualDisabled==true,
      disableLocked=car.healthDisabled or car.waterLocked or car.explosionLocked or car.waterDisabled,
      allowedMps=a.lastAllowedSpeed or 0,
      detourStats=car._detourStats,
      routeRecoveryWatch=car._routeRecoveryWatch,
      replayDecision=trafficReplay.latestForCar(car.id,car._populationEpoch or 0),
      threatId=a.lastThreatId,
      signalState=car.signal and car.signal.state,
    }
  end
  table.sort(rows,function(a,b)
    return (a.cameraDistance or math.huge)<(b.cameraDistance or math.huge)
  end)
  local closest=0
  for i=1,#rows do
    if rows[i].cameraDistance and not rows[i].dormant and not rows[i].catalogueOwned then
      closest=closest+1
      if closest<=10 then rows[i].cameraTopTen=true;rows[i].cameraRank=closest end
    end
  end
  return rows
end

function M.getCameraTarget(cars,id,vfxOnly)
  local car=nil
  for _,item in ipairs(cars) do if item.id==id then car=item;break end end
  if not car or car.dormant or not car.state then return nil end
  if not car.halfWidth or not car.frontExtent or not car.rearExtent or not car.halfHeight then return nil end
  -- Offscreen/far presentation may be frozen by LOD. Camera attachment must
  -- initially use live simulation data, never a stale PM render transform.
  local pose=(car._offscreenFrozen and car.state) or car.renderPose or car.state
  local pos=pose.pos or car.state.pos
  if not pos then return nil end
  local f=pose.forward or car.state.forward
  local r=pose.right or car.state.right
  local u=pose.up or car.state.up
  if not f or not r or not u then return nil end
  local target={
    generation=car._populationEpoch or 0,
    pos={x=pos.x,y=pos.y,z=pos.z},
    forward={x=f.x,y=f.y,z=f.z},right={x=r.x,y=r.y,z=r.z},up={x=u.x,y=u.y,z=u.z},
    width=car.halfWidth*2,
    length=car.frontExtent+car.rearExtent,
    height=car.halfHeight*2,centerHeight=car.chassisCenterHeight or 0,
  }
  -- Destruction anchors consume only the independent pose/bounds snapshot.
  if vfxOnly then return target end
  local mv=pose.moveSpeed or car.state.moveSpeed
  local vx,vy,vz=(mv.x or 0)*50,(mv.y or 0)*50,(mv.z or 0)*50
  target.active=true;target.instanceId=car.id;target.kind='envTrafficProceduralCar'
  target.vel={x=vx,y=vy,z=vz};target.speed=math.sqrt(vx*vx+vy*vy+vz*vz)
  target.jbeam='envTrafficProceduralTraffic_'..tostring(car.id)
  return target
end

function M.hasCarId(cars,id)
  for _,car in ipairs(cars) do if car.id==id then return true end end
  return false
end
function M.getSnapshot(ctx)
  local cars=ctx.cars
  local avgSpeed,minSpeed,maxSpeed=0,1e30,0
  local routeFollowers=0
  for _,car in ipairs(cars) do
    local speed=core.speedKmh(car.state)
    avgSpeed=avgSpeed+speed
    minSpeed=math.min(minSpeed,speed)
    maxSpeed=math.max(maxSpeed,speed)
    if car.ai and car.ai.path and #car.ai.path>=2 then routeFollowers=routeFollowers+1 end
  end
  if #cars>0 then avgSpeed=avgSpeed/#cars else minSpeed=0 end
  local lead=cars[1]
  local s={
    active=ctx.enabled and #cars>0,
    count=#cars,
    ambient=ctx.ambient,
    intelligenceFocusMode=ctx.intelligenceSettings and ctx.intelligenceSettings.mode or 'camera',
    intelligenceRadiusMeters=ctx.intelligenceSettings and ctx.intelligenceSettings.radiusMeters or 75,
    intelligenceEligibleCars=ctx.intelligenceEligibleCars or 0,
    backend=ctx.backendMode,
    vluaTraffic=vluaBridge.getSnapshot(),
    maxCars=ctx.maxCars,
    physicsHz=ctx.physicsHz,
    ticks=ctx.totalTicks,
    droppedTicks=ctx.droppedTicks,
    debug=ctx.debugEnabled,
    debugDummiesEnabled=ctx.debugDummiesEnabled==true,
    debugRouteLineCount=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugRouteLineCount or 0,
    debugLabels=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugLabels or 0,
    debugVluaTotal=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugVluaTotal or 0,
    debugVluaEligible=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugVluaEligible or 0,
    debugVluaNearby=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugVluaNearby or 0,
    debugVluaLabels=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugVluaLabels or 0,
    debugManualLabels=ctx.debugDrawMetrics and ctx.debugDrawMetrics.debugManualLabels or 0,
    routeIsRoad=ctx.routeIsRoad,
    routeError=ctx.routeError,
    initialRouteLengthMeters=ctx.initialRouteLengthMeters,
    requestedSpawnDistanceMeters=ctx.requestedSpawnDistanceMeters,
    initialCloseSpawnPairs=ctx.initialCloseSpawnPairs,
    initialMinimumSpawnGapMeters=ctx.initialMinimumSpawnGapMeters,
    routeFollowers=routeFollowers,
    avgSpeedKmh=avgSpeed,
    minSpeedKmh=minSpeed,
    maxSpeedKmh=maxSpeed,
    trafficSignals=ctx.trafficSignals or {active=false,signalCount=0},
    nightLighting=nightLighting.night,
    leadCruiseKmh=lead and lead.ai and lead.ai.cruiseMps*3.6 or 0,
    leadAllowedKmh=lead and lead.ai and lead.ai.lastAllowedSpeed*3.6 or 0,
    leadThreat=lead and lead.ai and lead.ai.lastThreatId,
    leadPathIndex=lead and lead.ai and lead.ai.pathIndex or 0,
    leadPathCount=lead and lead.ai and lead.ai.path and #lead.ai.path or 0,
    flow=ctx.flowStats or {},
  }
  fleetVisuals.appendSnapshot(s)
  appendCatalogSnapshot(s,ctx)
  return s
end

return M
