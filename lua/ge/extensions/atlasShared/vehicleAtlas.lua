-- Rigid compound vehicle runtime shared by EnvTraffic and EnvPhys.
--
-- Atlas is independent of EnvPhys prop ownership. proxyBuilder turns the
-- undeformed JBeam body into a compact rigid compound and actuator patches;
-- this module only owns vehicle pose/history, broadphase queries, and reaction
-- batching. Consumers such as EnvPhys and EnvTraffic operate on Atlas boxes,
-- never individual live JBeam collision nodes.

local M = {}
-- EnvTraffic V265+ uses independent native contact-history consumer names.
-- This advertises the V051 per-native impact-budget clock fix to callers.
M.supportsNativeConsumerBudgetClock=true
M.supportsDetachedExplosionNodes=true
local math3d = require("atlasShared/math3d")
local proxyBuilder = require("atlasShared/proxyBuilder")
local motionDecoupler = require("atlasShared/motionDecoupler")
local carryThrough = require("atlasShared/heavyCarryThrough")
-- No EnvPhys imports: Atlas is usable when EnvPhys is not installed.
local consumers = {}
local owners = {}
local profileReceivers = {}
local attributionHooks = {}
-- Optional, consumer-scoped force execution telemetry. Dormant unless a
-- consumer explicitly enables tracing; never broadcasts to EnvPhys by default.
local reactionTraceReceivers={}
local reactionTraceEnabled={}
local reactionTraceSerial=0
-- Opt-in 100-frame snapshot diagnostics. All event allocation is skipped when
-- the separate Node Snapshot Recorder checkbox is OFF.
local activeState = nil -- shared with recorder event hook below
local reactionTunings={} -- shared with recorder event hook below
local recorderOn=false
local recorderVehicleId=nil
local recorderSerial=0
local recorderEvents={}
local recorderDropped=0
local RECORDER_EVENT_MAX=128
local function recVector(x,y,z) return {x or 0,y or 0,z or 0} end
-- Number validation shared by collision hot paths (no per-contact closure).
local function saneContactNumber(v)
  return type(v)=='number' and v==v and math.abs(v)<1e7
end
local function recQuat(q)
  if not q then return nil end
  return {q.x or 0,q.y or 0,q.z or 0,q.w or 1}
end
local function recAabb(a)
  if not a then return nil end
  return {a.minx,a.miny,a.minz,a.maxx,a.maxy,a.maxz}
end
local function recBox(b)
  if not b then return nil end
  return {
    id=b.id, center=recVector(b.x,b.y,b.z),
    localCenter=recVector(b.cx,b.cy,b.cz),
    halfExtents=recVector(b.hx,b.hy,b.hz),
    orientation=recQuat(b.q), previousOrientation=recQuat(b.prevQ),
    previousCenter=b.px and recVector(b.px,b.py,b.pz) or nil,
    velocity=b.vx and recVector(b.vx,b.vy,b.vz) or nil,
    vehicleMass=b.vehicleMass,
    sweptAabb=recAabb(b.sweptAabb)
  }
end
local function recordReaction(kind,consumer,box,patch,point,normal,raw,delivered,duration,face,safety)
  if not recorderOn then return nil end
  if #recorderEvents >= RECORDER_EVENT_MAX then
    recorderDropped=recorderDropped+1
    return nil
  end
  recorderSerial=recorderSerial+1
  local r={id=recorderSerial,kind=kind,consumer=consumer or 'envPhys',
    vehicleId=box and box.atlasOwner and box.atlasOwner.vehicleId or (activeState and activeState.vehicleId or nil),
    box=recBox(box),contactPoint=point,normal=normal,
    rawImpulse=raw,deliveredImpulse=delivered,
    duration=duration,face=face,patch={},receiverSafety=safety}
  local centerX,centerY,centerZ,weightSum=0,0,0,0
  local weightedDistance=0
  for i=1,#patch do
    local n=patch[i]
    local row={n.cid,n.weight}
    -- Actual Atlas-selected receiver node in WORLD coordinates. Essential for
    -- locating impulses that land on unexpected JBeam structures/panels.
    if box and box.q and box.contactCandidates then
      for j=1,#box.contactCandidates do
        local p=box.contactCandidates[j]
        if p.cid==n.cid then
          local rx,ry,rz=math3d.quatRotate(box.q,p.x-box.cx,p.y-box.cy,p.z-box.cz)
          local x,y,z=box.x+rx,box.y+ry,box.z+rz
          row[3],row[4],row[5]=x,y,z
          row[6]=point and nil or -1 -- keep recorder arrays contiguous
          row[7]=p.mass
          local w=n.weight or 0
          centerX=centerX+x*w;centerY=centerY+y*w;centerZ=centerZ+z*w
          weightSum=weightSum+w
          if point then
            local dx,dy,dz=x-point[1],y-point[2],z-point[3]
            local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
            row[6]=dist
            weightedDistance=weightedDistance+w*dist
          end
          break
        end
      end
    end
    r.patch[i]=row
  end
  if weightSum>0 then
    r.weightedNodeCentroid=recVector(centerX/weightSum,centerY/weightSum,centerZ/weightSum)
    if point then
      local dx,dy,dz=centerX/weightSum-point[1],centerY/weightSum-point[2],centerZ/weightSum-point[3]
      r.receiverLeverArm=math.sqrt(dx*dx+dy*dy+dz*dz)
      r.weightedNodeDistance=weightedDistance/weightSum
    end
  end
  if consumer=='envTraffic' then
    local tuning=reactionTunings.envTraffic
    if tuning then
      r.tuning={}
      for k,v in pairs(tuning) do r.tuning[k]=v end
    end
  end
  recorderEvents[#recorderEvents+1]=r
  return r.id
end
-- Runtime tuning is consumer-scoped: force magnitude defaults remain V251.
-- The generic exterior receiver safety gate is ON for every Atlas consumer.
local REACTION_DEFAULTS={
  impulseScale=1.0, pulseDuration=0.065, patchNodes=10,
  weightFloor=0.04, weightPower=1.0, maxImpulse=0,
  solverMassScale=1.0, turnMassFactor=3.0, nodeForceLimit=0,
  interiorShield=1, surfaceDepth=0.20, minReceiverMass=1.75, massBias=0.6,
  damageScale=1.0, pushScale=0.35, rotationScale=0.65,
  heavyCarryStrength=0.75, heavyCarryStartKg=2200, heavyCarryFullKg=8500,
  heavyCarrySpeedMS=1.0,
  heavyDirectionalStrength=1.0,heavyDirectionalYawScale=0.85,
  heavyDirectionalSpeedMS=1.0,
  impactBudget=30000, impactBudgetWindow=0.10,
  strictRotation=1,
  propRestitution=0.10, propSpeed=15, propUpSpeed=4,
}
local REACTION_BOUNDS={
  impulseScale={0,3}, pulseDuration={0.008,0.3}, patchNodes={1,24},
  weightFloor={0.002,0.5}, weightPower={0.2,4}, maxImpulse={0,50000},
  solverMassScale={0.2,5}, turnMassFactor={0.5,12}, nodeForceLimit={0,3000000},
  interiorShield={0,1}, surfaceDepth={0.06,0.65},
  minReceiverMass={0,12}, massBias={0,1.5},
  damageScale={0,2}, pushScale={0,2}, rotationScale={0,2},
  heavyCarryStrength={0,1},heavyCarryStartKg={500,20000},
  heavyCarryFullKg={1000,30000},heavyCarrySpeedMS={0.1,5},
  heavyDirectionalStrength={0,1},heavyDirectionalYawScale={0,2},
  heavyDirectionalSpeedMS={0.1,10},
  impactBudget={0,100000}, impactBudgetWindow={0.03,0.5},
  strictRotation={0,1},
  propRestitution={0,0.5}, propSpeed={1,40}, propUpSpeed={0,15},
}
local REACTION_SETTINGS_PATH='/settings/atlas_jbeam_impact_tuner.json'
local function readReactionSettings(t)
  -- External persisted user data is validated once at the owner boundary.
  if type(jsonReadFile)~='function' then return false end
  local ok,saved=pcall(jsonReadFile,REACTION_SETTINGS_PATH)
  if not ok or type(saved)~='table' then return false end
  for key,bounds in pairs(REACTION_BOUNDS) do
    local v=saved[key]
    if type(v)=='number' and v==v and v~=math.huge and v~=-math.huge then
      v=math.max(bounds[1],math.min(bounds[2],v))
      if key=='patchNodes' or key=='interiorShield' or key=='strictRotation' then
        v=math.floor(v+0.5)
      end
      t[key]=v
    end
  end
  return true
end
local reactionDelivery={}
local reactionMonitors={}
local function tuneFor(consumer)
  local t=reactionTunings[consumer]
  if not t then
    t={}
    for k,v in pairs(REACTION_DEFAULTS) do t[k]=v end
    reactionTunings[consumer]=t
    if consumer=='envTraffic' then readReactionSettings(t) end
  end
  return t
end
function M.loadSavedReactionTuning(consumer)
  consumer=consumer or 'envTraffic'
  if consumer~='envTraffic' then return false end
  return readReactionSettings(tuneFor(consumer))
end
function M.saveReactionTuning(consumer)
  consumer=consumer or 'envTraffic'
  if consumer~='envTraffic' or type(jsonWriteFile)~='function' then return false end
  local t=tuneFor(consumer)
  local snapshot={}
  for key in pairs(REACTION_DEFAULTS) do snapshot[key]=t[key] end
  local ok,res=pcall(jsonWriteFile,REACTION_SETTINGS_PATH,snapshot,true)
  return ok and res~=false
end
function M.getReactionTuning(consumer)
  return tuneFor(consumer or 'envTraffic')
end
function M.getReactionDefaults()
  local t={}
  for k,v in pairs(REACTION_DEFAULTS) do t[k]=v end
  return t
end
function M.setReactionTuning(consumer,key,value)
  if not REACTION_BOUNDS[key] then return false end
  local v=tonumber(value)
  if not v or v~=v then return false end
  local bound=REACTION_BOUNDS[key]
  v=math.max(bound[1],math.min(bound[2],v))
  if key=='patchNodes' or key=='interiorShield' or key=='strictRotation' then v=math.floor(v+0.5) end
  tuneFor(consumer or 'envTraffic')[key]=v
  return true
end
function M.resetReactionTuning(consumer)
  local t=tuneFor(consumer or 'envTraffic')
  for k,v in pairs(REACTION_DEFAULTS) do t[k]=v end
end
local function deliveryFor(consumer)
  local t=reactionDelivery[consumer]
  if not t then
    t={contacts=0,limited=0,rawTotal=0,deliveredTotal=0,
      lastRaw=0,lastDelivered=0,peakRaw=0,lastNodes=0,lastDuration=0,
      lastBox=0,lastX=0,lastY=0,lastZ=0,
      lastTargetMass=0,lastTargetAwayGain=0,lastCarryCredit=0,lastEffectivePush=0,
      lastContactCarryFactor=1,
      creditedContacts=0,lastDirectionalWeight=0,lastDirectionalImpulse=0,
      lastDirectionalYawScale=0,directionalContacts=0}
    reactionDelivery[consumer]=t
  end
  return t
end
function M.getReactionDelivery(consumer) return deliveryFor(consumer or 'envTraffic') end
function M.clearReactionDelivery(consumer)
  reactionDelivery[consumer or 'envTraffic']=nil
end
function M.reportReactionMonitor(vid,active,peakForce,forceClips,queued,maxConcurrent)
  reactionMonitors[tonumber(vid) or -1]={active=active,peakForce=peakForce,
    forceClips=forceClips,queued=queued,maxConcurrent=maxConcurrent}
end
function M.getReactionMonitor(vid)
  return reactionMonitors[tonumber(vid) or -1]
end
local lastVehicleProfile = nil

local AABB_PAD = 0.025
local FACE_INFO=proxyBuilder.faceInfo()

local states = {}
local knownVehicleMasses = {}
local pendingRebuildReasons = {}
local pendingByConsumer = {}
local function pendingFor(consumer)
  consumer=consumer or "envPhys"
  local q=pendingByConsumer[consumer]
  if not q then q={}; pendingByConsumer[consumer]=q end
  return q
end
local function session(consumer)
  if not consumer then return nil end
  local ctx=consumers[consumer]
  if not ctx then ctx={};consumers[consumer]=ctx end
  return ctx
end

local stats = {
  builds=0,
  buildFailures=0,
  proxyBoxes=0,
  initialNodes=0,
  poseUpdates=0,
  contactSamples=0,
  broadphaseQueries=0,
  broadphaseBoxTests=0,
  broadphaseCandidates=0,
  impulseRequests=0,
  impulseBatches=0,
  actuatorNodes=0,
  broadphaseRefQueries=0,
  reactionFaceHints=0,
  patchCacheHits=0,
  patchCacheBuilds=0,
  interiorCandidatesRejected=0,lightCandidatesRejected=0,unsafeReactionsSkipped=0,
  identityInvalidations=0,lifecycleInvalidations=0,
  motionProjections=0,motionFallbacks=0,
  rotationGuardRebuilds=0,receiverFaceFallbacks=0,
}

-- A dormant BeamNG vehicle has no physical collider. Retain its immutable
-- geometry, but discard every consumer sweep until an active pose is sampled.
local function suspendState(state)
  if state.suspended then return end
  state.suspended=true
  state.poseReady=false
  state.currentAabb=nil
  state.vehicleAabb=nil
  state.awake=false
  state.historyValid=false
  if activeState==state then activeState=nil end
  for _,ctx in pairs(consumers) do
    if ctx.atlasState==state then
      setmetatable(ctx,nil)
      ctx.atlasState=nil
      ctx.vehicleId=nil
      ctx.boxes=nil
      ctx.vehicleAabb=nil
      ctx.contactPos=nil
      ctx.contactQ=nil
      ctx.historyValid=false
      ctx.awake=false
    end
  end
end

local function isCollidable(state)
  if not state or state.suspended or not state.poseReady then return false end
  if not state.vehicleObject:getActive() then
    suspendState(state)
    return false
  end
  return true
end

local function contextIsCollidable(ctx)
  local state=ctx and (ctx.atlasState or (ctx.vehicleObject and ctx))
  return state and isCollidable(state)
end

local function boxIsCollidable(box)
  local owner=box.atlasOwner
  return not owner or not owner.vehicleObject or isCollidable(owner)
end

local function fallbackVehicleQuat(vehicle)
  local ok,q=pcall(function() return vehicle:getRotation() end)
  if not ok or not q then return {x=0,y=0,z=0,w=1} end
  return math3d.normalizeQuat(math3d.copyQuat(q))
end

local function directionVehicleQuat(vehicle,forwardSign)
  local ok,dir,up=pcall(function()
    return vehicle:getDirectionVector(),vehicle:getDirectionVectorUp()
  end)
  if ok and dir and up then
    return math3d.quatFromForwardUp(
      dir.x or 0,dir.y or 0,dir.z or 0,
      up.x or 0,up.y or 0,up.z or 0,forwardSign)
  end
  return nil
end

local function currentVehicleQuat(vehicle,mode)
  if mode=='fallbackRotation' or mode=='fallbackRotationConjugate' then
    local fq=fallbackVehicleQuat(vehicle)
    if mode=='fallbackRotationConjugate' then fq=math3d.conjugateQuat(fq) end
    return fq
  end
  local forwardSign=(mode=="dirPosY" or mode=="dirPosYConjugate") and 1 or -1
  local q=directionVehicleQuat(vehicle,forwardSign)
  if q then
    if mode=="dirNegYConjugate" or mode=="dirPosYConjugate" then
      q=math3d.conjugateQuat(q)
    end
    return math3d.normalizeQuat(q)
  end
  local fq=fallbackVehicleQuat(vehicle)
  if mode=="fallbackRotationConjugate" then fq=math3d.conjugateQuat(fq) end
  return math3d.normalizeQuat(fq)
end

local function setSweptAabb(b)
  local pex,pey,pez=math3d.worldExtents(b.prevQ,b.hx,b.hy,b.hz)
  local cex,cey,cez=math3d.worldExtents(b.q,b.hx,b.hy,b.hz)
  local a=b.sweptAabb or {}
  a.minx=math.min(b.px-pex,b.x-cex)-AABB_PAD
  a.maxx=math.max(b.px+pex,b.x+cex)+AABB_PAD
  a.miny=math.min(b.py-pey,b.y-cey)-AABB_PAD
  a.maxy=math.max(b.py+pey,b.y+cey)+AABB_PAD
  a.minz=math.min(b.pz-pez,b.z-cez)-AABB_PAD
  a.maxz=math.max(b.pz+pez,b.z+cez)+AABB_PAD
  b.sweptAabb=a
  return a
end

-- BeamNG can replace a vehicle while preserving its numeric object ID.
-- The initial JBeam geometry/calibration belongs to a concrete vehicle
-- instance, not the ID alone. Read identities from the same manager used by
-- proxyBuilder; this is a cheap table lookup, not a per-frame node scan.
local function readVehicleIdentity(vehicle,vehicleId)
  local data=core_vehicle_manager and core_vehicle_manager.getVehicleData and
    core_vehicle_manager.getVehicleData(vehicleId)
  local vdata=data and data.vdata or nil
  local model=vehicle.getJBeamFilename and vehicle:getJBeamFilename() or nil
  return vdata,model
end

local function geometryMismatch(state,vehicle,vdata,model)
  if not state then return nil end
  -- An engine object can be replaced even if model/config names are identical.
  if state.vehicleObject~=vehicle then return 'vehicleObjectChanged' end
  if vdata and state.vdataToken and vdata~=state.vdataToken then
    return 'jbeamDataChanged'
  end
  if model and state.modelName and model~=state.modelName then
    return 'vehicleModelChanged'
  end
  return nil
end

local function buildState(vehicle,vehicleId,vdata,model)
  local shape,err=proxyBuilder.build(vehicle,vehicleId)
  if not shape then
    stats.buildFailures=stats.buildFailures+1
    return nil,err
  end
  local metadata=core_vehicles and core_vehicles.getModel(model)
  local prop=metadata and metadata.model and metadata.model.Type=='Prop' or false
  local mass=knownVehicleMasses[vehicleId]
  if prop and not mass then
    mass=0
    for _,node in pairs(vdata.nodes) do
      mass=mass+(tonumber(node.nodeWeight or node.nodeMass or node.mass or node.weight) or 0)
    end
    if mass<=0 then return nil,'prop mass unavailable' end
  end
  local state={
    prop=prop,
    vehicleId=vehicleId,
    vehicleObject=vehicle,
    vdataToken=vdata,
    modelName=model,
    generation=stats.builds+1,
    buildReason=pendingRebuildReasons[vehicleId] or 'firstBuild',
    points=shape.points,
    boxes=shape.boxes,
    bounds=shape.bounds,
    longAxis=shape.longAxis,
    widthAxis=shape.widthAxis,
    sliceCount=shape.sliceCount,
    rotationMode=shape.rotationMode,
    calibration=shape.calibration,
    historyValid=false,
    awake=false,
    poseReady=false,
    suspended=false,
    vehicleAabb=nil,
    vehicleMass=prop and mass or math.max(100,math.min(mass or 1500,20000)),
    motionSupports={},reactionSimClock=0,
    impactTokens=nil,impactTokenClock=0,
  }
  -- V043: immutable local JBeam node candidates per collision slice.
  -- Runtime contact placement never enumerates the entire native JBeam.
  for i=1,#state.boxes do
    local b=state.boxes[i]
    local candidates={}
    for j=1,#state.points do
      local p=state.points[j]
      if math.abs(p.x-b.cx)<=b.hx+0.55 and
         math.abs(p.y-b.cy)<=b.hy+0.55 and
         math.abs(p.z-b.cz)<=b.hz+0.55 then
        candidates[#candidates+1]=p
      end
    end
    -- Sparse / oddly built JBeams: preserve only real nodes; the exterior
    -- shield separately decides whether any of them are safe force receivers.
    b.contactCandidates=(#candidates>=4) and candidates or state.points
    b.longAxis=state.longAxis
    b.fullBounds=state.bounds
    b.atlasOwner=state
  end
  states[vehicleId]=state
  pendingRebuildReasons[vehicleId]=nil
  stats.builds=stats.builds+1
  stats.proxyBoxes=stats.proxyBoxes+#state.boxes
  stats.initialNodes=stats.initialNodes+#state.points
  return state
end


function M.setVehicleMass(vehicleId,mass)
  vehicleId=tonumber(vehicleId)
  mass=tonumber(mass)
  if not vehicleId or not mass or mass<=0 then return false end
  if mass~=mass or mass==math.huge then return false end
  knownVehicleMasses[vehicleId]=mass
  local state=states[vehicleId]
  if state then
    mass=state.prop and mass or math.max(100,math.min(mass,20000))
    state.vehicleMass=mass
    if state.boxes then
      for i=1,#state.boxes do state.boxes[i].vehicleMass=mass end
    end
  end
  return true
end

function M.getVehicleMass(vehicleId)
  vehicleId=tonumber(vehicleId)
  if vehicleId and states[vehicleId] then return states[vehicleId].vehicleMass end
  return vehicleId and knownVehicleMasses[vehicleId] or nil
end

function M.updatePose(vehicle)
  if not vehicle then activeState=nil return nil,false,"no vehicle" end
  local vehicleId=vehicle:getID()
  if not vehicle:getActive() then
    local dormant=states[vehicleId]
    if dormant then suspendState(dormant) end
    activeState=nil
    return nil,false,"vehicle inactive"
  end
  local vdata,model=readVehicleIdentity(vehicle,vehicleId)
  local state=states[vehicleId]
  local mismatch=geometryMismatch(state,vehicle,vdata,model)
  if mismatch then
    -- Also drops stale consumer box wrappers and swept positions. Updating
    -- their world position alone would carry the old car's shape forward.
    M.invalidateVehicle(vehicleId,mismatch)
    stats.identityInvalidations=stats.identityInvalidations+1
    state=nil
  end
  if not state then
    local err
    state,err=buildState(vehicle,vehicleId,vdata,model)
    if not state then activeState=nil return nil,false,err end
  end
  -- Hot-reloaded V051 sessions can still own a proxy calibrated using an
  -- almost-tied conjugated candidate. Rebuild it exactly once if its local
  -- forward axis starts disagreeing with BeamNG's live forward direction.
  -- A fresh build uses the guarded convention selection in proxyBuilder.
  if state.rotationMode and state.rotationMode:find('Conjugate',1,true) then
    local qcheck=currentVehicleQuat(vehicle,state.rotationMode)
    local sign=(state.rotationMode=='dirPosYConjugate') and 1 or -1
    local fx,fy,fz=math3d.quatRotate(qcheck,0,sign,0)
    local live=vehicle:getDirectionVector()
    if live and fx*live.x+fy*live.y+fz*live.z<0.985 then
      M.invalidateVehicle(vehicleId,'inverseRotationGuard')
      local replacement,err=buildState(vehicle,vehicleId,vdata,model)
      if not replacement then activeState=nil return nil,false,err end
      state=replacement
      stats.rotationGuardRebuilds=stats.rotationGuardRebuilds+1
    end
  end
  if state.suspended then state.suspended=false end
  activeState=state
  local pos=vehicle:getPosition()
  if not pos then return state,false,"vehicle has no position" end
  local q=currentVehicleQuat(vehicle,state.rotationMode)

  -- IMPORTANT: this is the continuously-tracked rigid pose. It is independent
  -- of EnvPhys contact gating. Consumers may sleep their collision work while
  -- Atlas still remains welded to the live vehicle for visualization and for
  -- other systems such as EnvTraffic. Do not advance contact sweep history here.
  local aminx,aminy,aminz=math.huge,math.huge,math.huge
  local amaxx,amaxy,amaxz=-math.huge,-math.huge,-math.huge
  for i=1,#state.boxes do
    local b=state.boxes[i]
    local x,y,z=math3d.worldCenter(pos,q,b)
    b.x,b.y,b.z=x,y,z
    b.q=q
    local ex,ey,ez=math3d.worldExtents(q,b.hx,b.hy,b.hz)
    if x-ex<aminx then aminx=x-ex end; if x+ex>amaxx then amaxx=x+ex end
    if y-ey<aminy then aminy=y-ey end; if y+ey>amaxy then amaxy=y+ey end
    if z-ez<aminz then aminz=z-ez end; if z+ez>amaxz then amaxz=z+ez end
  end
  state.currentAabb=(aminx~=math.huge) and {minx=aminx,miny=aminy,minz=aminz,maxx=amaxx,maxy=amaxy,maxz=amaxz} or nil
  state.pos={x=pos.x,y=pos.y,z=pos.z}
  state.q=q
  state.poseReady=true
  stats.poseUpdates=stats.poseUpdates+1
  return state,true
end

function M.beginContactSample(vehicle,dt,consumer)
  -- Contact sweep history is deliberately separate from live pose tracking.
  -- EnvPhys currently samples contacts at its own cadence; advancing sweep
  -- history every render/update frame would create gaps between contact samples.
  local state=activeState
  if vehicle then
    local vehicleId=vehicle:getID()
    if not vehicle:getActive() then
      local dormant=states[vehicleId]
      if dormant then suspendState(dormant) end
      return nil,false,"vehicle inactive"
    end
    local vdata,model=readVehicleIdentity(vehicle,vehicleId)
    if not state or state.vehicleId~=vehicleId or not state.poseReady or
       geometryMismatch(state,vehicle,vdata,model) then
      local ok,err
      state,ok,err=M.updatePose(vehicle)
      if not state then return nil,false,err end
    end
  end
  if not isCollidable(state) or not state.pos or not state.q then
    return nil,false,"Atlas pose unavailable or vehicle inactive"
  end

  -- Each consumer maintains independent sweep history and writable box poses.
  -- The initial JBeam compound and immutable actuator patches remain shared.
  local ctx=session(consumer) or state
  if consumer and (ctx.vehicleId~=state.vehicleId or ctx.atlasState~=state) then
    -- The ID can be the SAME after a vehicle replacement. Tie this consumer
    -- to the actual proxy generation, not just the numeric vehicle ID.
    setmetatable(ctx,nil)
    ctx.vehicleId=state.vehicleId
    ctx.atlasState=state
    ctx.historyValid=false
    ctx.contactPos=nil
    ctx.contactQ=nil
    ctx.vehicleAabb=nil
    ctx.awake=false
    ctx.boxes={}
    setmetatable(ctx,{__index=state})
    for i=1,#state.boxes do
      ctx.boxes[i]=setmetatable({}, {__index=state.boxes[i]})
    end
  end
  -- V051: V265 samples each JBeam through an independent EnvTraffic sweep
  -- context (envTraffic:<vehicle ID>). Those contexts share EnvTraffic's
  -- force-tuning and delivery lane, but each JBeam's impact-token bucket is
  -- owned by its own Atlas state. Advance THAT native body's budget clock
  -- during its contact sample, exactly as the single-car V264 path did.
  -- Do not advance for EnvPhys or generic consumers.
  if consumer=='envTraffic' or (type(consumer)=='string' and
      consumer:sub(1,11)=='envTraffic:') then
    state.reactionSimClock=state.reactionSimClock+math.max(tonumber(dt) or 0,0)
  end
  local pos=state.pos
  local q=state.q
  local prevPos=ctx.contactPos
  local prevQ=ctx.contactQ
  local history=ctx.historyValid and prevPos and prevQ
  local safeDt=math.max(tonumber(dt) or 0,1e-4)

  local aminx,aminy,aminz=math.huge,math.huge,math.huge
  local amaxx,amaxy,amaxz=-math.huge,-math.huge,-math.huge
  for i=1,#ctx.boxes do
    local b=ctx.boxes[i]
    local base=state.boxes[i]
    local x,y,z=base.x,base.y,base.z
    b.x,b.y,b.z=x,y,z
    b.q=q
    b.prevQ=history and prevQ or q
    if history then
      b.px,b.py,b.pz=math3d.worldCenter(prevPos,prevQ,b)
    else
      b.px,b.py,b.pz=x,y,z
    end
    b.vx=(x-b.px)/safeDt; b.vy=(y-b.py)/safeDt; b.vz=(z-b.pz)/safeDt
    b.vehicleMass=state.vehicleMass or 1500.0
    local a=setSweptAabb(b)
    if a.minx<aminx then aminx=a.minx end; if a.maxx>amaxx then amaxx=a.maxx end
    if a.miny<aminy then aminy=a.miny end; if a.maxy>amaxy then amaxy=a.maxy end
    if a.minz<aminz then aminz=a.minz end; if a.maxz>amaxz then amaxz=a.maxz end
  end

  ctx.vehicleAabb=(aminx~=math.huge) and {minx=aminx,miny=aminy,minz=aminz,maxx=amaxx,maxy=amaxy,maxz=amaxz} or nil
  ctx.contactPos={x=pos.x,y=pos.y,z=pos.z}
  ctx.contactQ=math3d.copyQuat(q)
  ctx.historyValid=true
  ctx.awake=true
  stats.contactSamples=stats.contactSamples+1
  return ctx,history and true or false
end

-- Compatibility entry point for existing Atlas consumers. New consumers should
-- call updatePose continuously and beginContactSample only when they need a sweep.
function M.beginFrame(vehicle,dt,consumer)
  local state,ok,err=M.updatePose(vehicle)
  if not state then return nil,false,err end
  return M.beginContactSample(vehicle,dt,consumer)
end

function M.sleep(consumer)
  local ctx=session(consumer) or activeState
  if ctx then ctx.awake=false;ctx.historyValid=false end
  pendingByConsumer[consumer or "envPhys"]={}
end

function M.isAwake(consumer)
  local ctx=session(consumer) or activeState
  return contextIsCollidable(ctx) and ctx.awake or false
end

function M.getActiveState(consumer)
  local ctx=session(consumer) or activeState
  return contextIsCollidable(ctx) and ctx or nil
end

function M.getBoxes(consumer)
  local ctx=session(consumer) or activeState
  return contextIsCollidable(ctx) and ctx.boxes or nil
end

function M.getBox(index,consumer)
  local boxes=M.getBoxes(consumer)
  return boxes and boxes[index] or nil
end

function M.getVehicleAabb(consumer)
  local ctx=session(consumer) or activeState
  return contextIsCollidable(ctx) and ctx.vehicleAabb or nil
end

function M.getCurrentVehicleAabb()
  return isCollidable(activeState) and activeState.currentAabb or nil
end

function M.queryBoxes(aabb,pad,out,returnRefs,consumer)
  stats.broadphaseQueries=stats.broadphaseQueries+1
  if returnRefs then stats.broadphaseRefQueries=stats.broadphaseRefQueries+1 end
  out=out or {}
  for i=#out,1,-1 do out[i]=nil end
  local ctx=session(consumer) or activeState
  if not contextIsCollidable(ctx) or not ctx.boxes or not ctx.vehicleAabb or not aabb or not math3d.aabbOverlap(aabb,ctx.vehicleAabb,pad) then return out end
  for i=1,#ctx.boxes do
    stats.broadphaseBoxTests=stats.broadphaseBoxTests+1
    local box=ctx.boxes[i]
    if math3d.aabbOverlap(aabb,box.sweptAabb,pad) then out[#out+1]=returnRefs and box or i end
  end
  stats.broadphaseCandidates=stats.broadphaseCandidates+#out
  return out
end

local function faceFromContactNormal(box,nx,ny,nz)
  -- Contact normal points from the other body toward the vehicle. The Atlas
  -- surface that was struck therefore faces the opposite direction.
  local lx,ly,lz=math3d.quatInvRotate(box.q,-nx,-ny,-nz)
  local ax,ay,az=math.abs(lx),math.abs(ly),math.abs(lz)
  if ax>=ay and ax>=az then return lx>=0 and "xp" or "xn" end
  if ay>=az then return ly>=0 and "yp" or "yn" end
  return lz>=0 and "zp" or "zn"
end

local EMPTY_PATCH={}

-- Exterior receiver protection (V045). Interior classification is geometric,
-- not vehicle/part-name based: a candidate must be near the struck outside
-- face of this Atlas box, and not known to be an extremely light JBeam node.
-- No fallback to arbitrary cabin nodes if the protected face has no receivers.
local SAFE_OUTWARD_SLACK=0.12 -- permit body nodes just outside robust proxy
local function exteriorDepth(box,p,face)
  if face=='xp' then return box.cx+box.hx-p.x end
  if face=='xn' then return p.x-(box.cx-box.hx) end
  if face=='yp' then return box.cy+box.hy-p.y end
  if face=='yn' then return p.y-(box.cy-box.hy) end
  if face=='zp' then return box.cz+box.hz-p.z end
  return p.z-(box.cz-box.hz) -- zn
end
local function safeReceiver(box,p,face,depth,minMass)
  -- Longitudinal slice end planes can face directly into the passenger cabin.
  -- They are NOT exterior surfaces unless close to the vehicle's end bounds.
  if box.longAxis and box.fullBounds and face:sub(1,1)==box.longAxis then
    local axis=box.longAxis
    local sign=face:sub(2,2)=='p' and 1 or -1
    local plane=box[axis=='x' and 'cx' or 'cy']+
      sign*box[axis=='x' and 'hx' or 'hy']
    local boundary=box.fullBounds[sign>0 and ('max'..axis) or ('min'..axis)]
    if boundary and math.abs(plane-boundary)>math.max(0.30,depth) then
      return false,1
    end
  end
  local d=exteriorDepth(box,p,face)
  -- Missing mass metadata gets a narrower geometrical safety band, never an
  -- optimistic assumption that the node is part of the load-bearing shell.
  local allowedDepth=(p.mass and p.mass>0) and depth or math.min(depth,0.10)
  if d < -SAFE_OUTWARD_SLACK or d > allowedDepth then return false,1 end
  if p.mass and p.mass>0 and p.mass<minMass then return false,2 end
  return true,0
end
local function receiverMassBias(mass,bias)
  if not mass or mass<=0 or bias<=0 then return 1 end
  -- Prefer well-supported nodes without allowing a heavy node to receive
  -- an unbounded share. Above 6kg, mass no longer increases its weight.
  return (math.min(1,math.max(0.15,mass/6)))^bias
end

-- Face-centred EnvPhys and legacy Atlas reactions also use the shield. Their
-- default protection cannot be bypassed by absence of the EnvTraffic UI.
local function limitedPatchCached(box,face,maxNodes,shield,depth,minMass,bias)
  local source=box and box.patches and box.patches[face]
  if not box then return EMPTY_PATCH end
  local n=math.max(1,math.floor(maxNodes or 10))
  local cache=box._atlasLimitedPatchCache
  if not cache then cache={};box._atlasLimitedPatchCache=cache end
  local key=face..':'..n..':'..tostring(shield)..':'..tostring(depth)..':'..
    tostring(minMass)..':'..tostring(bias)
  local hit=cache[key]
  if hit then stats.patchCacheHits=stats.patchCacheHits+1;return hit end
  local out={}
  if not shield then
    if not source or #source==0 then return EMPTY_PATCH end
    local count=math.min(n,#source)
    local sum=0
    for i=1,count do sum=sum+(source[i].baseWeight or 0) end
    if sum<=0 then sum=count end
    for i=1,count do
      local sw=source[i].baseWeight or 1
      out[i]={cid=source[i].cid,weight=(source[i].baseWeight and sw/sum or 1/count)}
    end
  else
    local nodes=box.contactCandidates or EMPTY_PATCH
    local fx=box.cx+(face=='xp' and box.hx or face=='xn' and -box.hx or 0)
    local fy=box.cy+(face=='yp' and box.hy or face=='yn' and -box.hy or 0)
    local fz=box.cz+(face=='zp' and box.hz or face=='zn' and -box.hz or 0)
    local ranked={}
    for i=1,#nodes do
      local p=nodes[i]
      if safeReceiver(box,p,face,depth,minMass) then
        local dx,dy,dz=p.x-fx,p.y-fy,p.z-fz
        local d=dx*dx+dy*dy+dz*dz
        ranked[#ranked+1]={cid=p.cid,distance=d,mass=p.mass}
      end
    end
    table.sort(ranked,function(a,b) return a.distance<b.distance end)
    local count=math.min(n,#ranked)
    local sum=0
    for i=1,count do
      local r=ranked[i]
      r.weight=receiverMassBias(r.mass,bias)/(0.025+r.distance)
      sum=sum+r.weight
    end
    for i=1,count do
      local r=ranked[i]
      out[i]={cid=r.cid,weight=r.weight/sum}
    end
  end
  cache[key]=out
  stats.patchCacheBuilds=stats.patchCacheBuilds+1
  return out
end

function M.queueReaction(box,nx,ny,nz,jx,jy,jz,maxPatchNodes,duration,faceHint,consumer)
  if not box or not boxIsCollidable(box) then return 0 end
  local face=faceHint or faceFromContactNormal(box,nx,ny,nz)
  if box.atlasOwner and box.atlasOwner.prop then
    local n=M.queueReactionAtPoint(box,box.x,box.y,box.z,nx,ny,nz,jx,jy,jz,maxPatchNodes,duration,consumer)
    return n,face
  end
  if faceHint then stats.reactionFaceHints=stats.reactionFaceHints+1 end
  local tune=consumer=='envTraffic' and tuneFor(consumer) or REACTION_DEFAULTS
  local patch=limitedPatchCached(box,face,maxPatchNodes,tune.interiorShield>=0.5,
    tune.surfaceDepth,tune.minReceiverMass,tune.massBias)
  if #patch==0 then
    stats.unsafeReactionsSkipped=stats.unsafeReactionsSkipped+1
    if recorderOn then
      recordReaction('noSafePatch',consumer,box,patch,nil,recVector(nx,ny,nz),
        recVector(jx,jy,jz),nil,duration,face)
    end
    return 0
  end
  local queue=pendingFor(consumer)
  local traceId=nil
  if reactionTraceEnabled[consumer or 'envPhys'] then
    reactionTraceSerial=reactionTraceSerial+1
    traceId=reactionTraceSerial
  end
  local recorderId
  if recorderOn then
    recorderId=recordReaction('face',consumer,box,patch,nil,
      recVector(nx,ny,nz),recVector(jx,jy,jz),recVector(jx,jy,jz),duration,face)
  end
  queue[#queue+1]={
    traceConsumer=traceId and consumer or nil,
    traceId=traceId,recorderId=recorderId,strictContact=consumer=='envTraffic',
    patch=patch,impulse={x=jx,y=jy,z=jz},
    duration=duration,atlasBox=box.id,atlasFace=face,
  }
  stats.impulseRequests=stats.impulseRequests+1
  stats.actuatorNodes=stats.actuatorNodes+#patch
  return #patch,face,traceId
end

-- Point reactions are ranked by actual hit location, but only AFTER the
-- exterior-face protection. Contact proximity is not proof a node belongs
-- to the exterior chassis (seats and occupants can be physically closer).
local function contactPatch(box,wx,wy,wz,maxNodes,floor,power,face,shield,depth,minMass,bias)
  local q=box.q
  if not q then return EMPTY_PATCH,0,0 end
  local lx,ly,lz=math3d.quatInvRotate(q,wx-box.x,wy-box.y,wz-box.z)
  lx,ly,lz=lx+box.cx,ly+box.cy,lz+box.cz
  local nodes=box.contactCandidates or EMPTY_PATCH
  local n=math.min(math.max(1,math.floor(maxNodes or 10)),#nodes)
  if n==0 then return EMPTY_PATCH,0,0 end
  local ranked={}
  local rejectedInterior,rejectedMass=0,0
  for i=1,#nodes do
    local p=nodes[i]
    local allowed,reason=true,0
    if shield then allowed,reason=safeReceiver(box,p,face,depth,minMass) end
    if allowed then
      local dx,dy,dz=p.x-lx,p.y-ly,p.z-lz
      local d=dx*dx+dy*dy+dz*dz
      local k=#ranked+1
      if k>n and d>=ranked[n].distance then k=0 end
      if k>0 then
        if k>n then k=n end
        while k>1 and ranked[k-1].distance>d do
          ranked[k]=ranked[k-1];k=k-1
        end
        ranked[k]={cid=p.cid,distance=d,mass=p.mass}
      end
    elseif reason==1 then rejectedInterior=rejectedInterior+1
    elseif reason==2 then rejectedMass=rejectedMass+1 end
  end
  local minDistanceSq=ranked[1] and ranked[1].distance or math.huge
  local sum=0
  for i=1,#ranked do
    local r=ranked[i]
    r.weight=receiverMassBias(r.mass,shield and bias or 0)/
      ((floor or 0.04)+r.distance)^(power or 1.0)
    sum=sum+r.weight
  end
  if sum>0 then
    for i=1,#ranked do
      ranked[i].weight=ranked[i].weight/sum
      ranked[i].distance=nil -- executor packet only needs CID + weight
      ranked[i].mass=nil
    end
  end
  return ranked,rejectedInterior,rejectedMass,minDistanceSq
end

function M.queueReactionAtPoint(box,wx,wy,wz,nx,ny,nz,jx,jy,jz,maxPatchNodes,duration,consumer,targetMass,targetAwayGain,
  frictionX,frictionY,frictionZ,trafficTangentX,trafficTangentY,trafficTangentZ,diagnosticWorkerContext)
  if not box or not boxIsCollidable(box) then return 0 end
  local tuning=consumer=='envTraffic' and tuneFor(consumer) or nil
  local nodes=tuning and math.min(tuning.patchNodes,maxPatchNodes or tuning.patchNodes) or maxPatchNodes
  local safety=tuning or REACTION_DEFAULTS
  local prop=box.atlasOwner and box.atlasOwner.prop
  local minMass=prop and 0 or safety.minReceiverMass
  local face=faceFromContactNormal(box,nx,ny,nz)
  local initiallySelectedFace=face
  local patch,rejectedInterior,rejectedMass=contactPatch(box,wx,wy,wz,nodes,
    tuning and tuning.weightFloor or 0.04,tuning and tuning.weightPower or 1.0,
    face,safety.interiorShield>=0.5,safety.surfaceDepth,
    minMass,safety.massBias)
  stats.interiorCandidatesRejected=stats.interiorCandidatesRejected+rejectedInterior
  stats.lightCandidatesRejected=stats.lightCandidatesRejected+rejectedMass
  if #patch==0 and safety.interiorShield>=0.5 then
    -- A sliced proxy has artificial longitudinal end faces (often inside a
    -- cabin). A hit whose normal points into one of those slice boundaries
    -- may still have nearby *real exterior* nodes on a side/top surface.
    -- Only accept such a patch when at least two eligible nodes are close to
    -- the actual contact. Never revert to interior/cabin nodes.
    local alternatives={'xp','xn','yp','yn','zp','zn'}
    local fnx,fny,fnz=math3d.quatInvRotate(box.q,-nx,-ny,-nz)
    local bestPatch,bestFace,bestDistance=nil,nil,math.huge
    for i=1,#alternatives do
      local candidate=alternatives[i]
      local axis,side=candidate:sub(1,1),candidate:sub(2,2)
      local cdir=(axis=='x' and fnx or axis=='y' and fny or fnz)*
        (side=='p' and 1 or -1)
      if candidate~=face and cdir>=-0.1 then
        local trial,_,_,nearest=contactPatch(box,wx,wy,wz,nodes,
          tuning and tuning.weightFloor or 0.04,
          tuning and tuning.weightPower or 1.0,candidate,true,
          safety.surfaceDepth,minMass,safety.massBias)
        if #trial>=2 and nearest<=0.95*0.95 and nearest<bestDistance then
          bestPatch,bestFace,bestDistance=trial,candidate,nearest
        end
      end
    end
    if bestPatch then
      patch,face=bestPatch,bestFace
      stats.receiverFaceFallbacks=stats.receiverFaceFallbacks+1
    end
  end
  if #patch==0 then
    stats.unsafeReactionsSkipped=stats.unsafeReactionsSkipped+1
    if recorderOn then
      recordReaction('noSafePatch',consumer,box,patch,recVector(wx,wy,wz),
        recVector(nx,ny,nz),recVector(jx,jy,jz),nil,duration,face,
        {rejectedInterior=rejectedInterior,rejectedLowMass=rejectedMass,
          fallbackFrom=face~=initiallySelectedFace and initiallySelectedFace or nil})
    end
    return 0
  end
  if prop then
    local magnitude=math.sqrt(jx*jx+jy*jy+jz*jz)
    if magnitude<=1e-7 or magnitude~=magnitude or magnitude==math.huge then return 0 end
    local duration=safety.pulseDuration
    local recorderId
    if recorderOn then
      recorderId=recordReaction('prop',consumer,box,patch,recVector(wx,wy,wz),
        recVector(nx,ny,nz),recVector(jx,jy,jz),nil,duration,face,{projection='nativeProp'})
    end
    local queue=pendingFor(consumer)
    queue[#queue+1]={patch=patch,impulse={x=jx,y=jy,z=jz},duration=duration,
      prop={x=wx,y=wy,z=wz,speed=safety.propSpeed,up=safety.propUpSpeed},
      recorderId=recorderId,atlasBox=box.id,atlasFace=face}
    stats.impulseRequests=stats.impulseRequests+1
    return #patch,patch,recorderId
  end
  local rawX,rawY,rawZ=jx,jy,jz
  -- V049: carry-through must attenuate the *incoming contact force*, not
  -- just lower the desired net translation while the nose still absorbs
  -- the full impulse. V048 increased rear/roof bending by generating more
  -- counterforces on distant shell nodes as the slider was increased.
  local carryCredit,contactCarryFactor=0,1
  local effectivePush=tuning and tuning.pushScale or 1
  if tuning and consumer=='envTraffic' then
    effectivePush,carryCredit=carryThrough.compute(tuning,targetMass,targetAwayGain)
    contactCarryFactor=1-carryCredit
    local telemetry=deliveryFor(consumer)
    telemetry.lastTargetMass=tonumber(targetMass) or 0
    telemetry.lastTargetAwayGain=tonumber(targetAwayGain) or 0
    telemetry.lastCarryCredit=carryCredit
    telemetry.lastEffectivePush=effectivePush
    telemetry.lastContactCarryFactor=contactCarryFactor
    if carryCredit>0 then telemetry.creditedContacts=telemetry.creditedContacts+1 end
  end
  -- The worker sends the actual *friction* impulse separately from its
  -- normal impulse, plus the truck's contact-point tangential velocity. It
  -- already applied equal/opposite traction to the traffic chassis. Do not
  -- invent another impulse or redirect a normal impulse along the truck.
  local normalX,normalY,normalZ=jx,jy,jz
  local tangentX,tangentY,tangentZ=0,0,0
  local directionalWeight,directionalYawScale=0,tuning and tuning.rotationScale or 1
  local directionalActive=false
  if tuning and consumer=='envTraffic' then
    local fx,fy,fz=tonumber(frictionX),tonumber(frictionY),tonumber(frictionZ)
    local tx,ty,tz=tonumber(trafficTangentX),tonumber(trafficTangentY),tonumber(trafficTangentZ)
    if saneContactNumber(fx) and saneContactNumber(fy) and saneContactNumber(fz) and
       saneContactNumber(tx) and saneContactNumber(ty) and saneContactNumber(tz) then
      -- Reject inconsistent/malformed IPC; friction must be perpendicular to
      -- the physical collision normal. The worker solves these separately.
      local fm=math.sqrt(fx*fx+fy*fy+fz*fz)
      local raw=math.sqrt(jx*jx+jy*jy+jz*jz)
      local dot=fx*nx+fy*ny+fz*nz
      if fm>1e-6 and fm<=raw+1e-4 and math.abs(dot)<=fm*0.05+1e-4 then
        tangentX,tangentY,tangentZ=fx,fy,fz
        normalX,normalY,normalZ=jx-fx,jy-fy,jz-fz
        directionalWeight=carryThrough.directionalWeight(tuning,targetMass,fx,fy,fz,tx,ty,tz)
        directionalYawScale=tuning.rotationScale+(tuning.heavyDirectionalYawScale-tuning.rotationScale)*directionalWeight
        directionalActive=directionalWeight>1e-6
      end
    end
  end
  -- Keep V049's normal relief exactly intact. Only measured, directed
  -- tangential traction may reclaim the carry credit removed from friction.
  local tangentCarryFactor=contactCarryFactor+carryCredit*directionalWeight
  jx=normalX*contactCarryFactor+tangentX*tangentCarryFactor
  jy=normalY*contactCarryFactor+tangentY*tangentCarryFactor
  jz=normalZ*contactCarryFactor+tangentZ*tangentCarryFactor
  if tuning then
    local telemetry=deliveryFor(consumer)
    telemetry.lastDirectionalWeight=directionalWeight
    telemetry.lastDirectionalYawScale=directionalYawScale
    if directionalActive then telemetry.directionalContacts=telemetry.directionalContacts+1 end
    local mag=math.sqrt(jx*jx+jy*jy+jz*jz)
    -- Shared limits apply to the combined normal and tangent, once per contact.
    local factor=tuning.impulseScale
    if tuning.maxImpulse>0 and mag*factor>tuning.maxImpulse then
      factor=tuning.maxImpulse/math.max(mag,1e-12)
      telemetry.limited=telemetry.limited+1
    end
    -- Shared per-vehicle token bucket, not a fresh allowance for EACH
    -- adjacent Atlas slice. Refills from consumer simulation time, and never
    -- performs native calls, allocations or disk writes per physics step.
    local owner=box.atlasOwner
    if tuning.impactBudget>0 and owner then
      local budget=tuning.impactBudget
      local now=owner.reactionSimClock or 0
      local elapsed=math.max(0,now-(owner.impactTokenClock or now))
      local tokens=owner.impactTokens
      if tokens==nil then tokens=budget else
        tokens=math.min(budget,tokens+elapsed*budget/tuning.impactBudgetWindow)
      end
      owner.impactTokenClock=now
      local requested=mag*factor
      if requested>tokens then
        factor=tokens/math.max(mag,1e-12)
        telemetry.limited=telemetry.limited+1
        telemetry.budgetLimited=(telemetry.budgetLimited or 0)+1
      end
      owner.impactTokens=math.max(0,tokens-mag*factor)
    end
    telemetry.contacts=telemetry.contacts+1
    local rawMagnitude=math.sqrt(rawX*rawX+rawY*rawY+rawZ*rawZ)
    telemetry.rawTotal=telemetry.rawTotal+rawMagnitude
    telemetry.deliveredTotal=telemetry.deliveredTotal+mag*factor
    telemetry.lastRaw=rawMagnitude;telemetry.lastDelivered=mag*factor
    telemetry.peakRaw=math.max(telemetry.peakRaw,rawMagnitude)
    telemetry.lastNodes=#patch;telemetry.lastDuration=tuning.pulseDuration
    telemetry.lastBox=box.id or 0
    telemetry.lastX,telemetry.lastY,telemetry.lastZ=wx,wy,wz
    telemetry.lastDirectionalImpulse=math.sqrt(tangentX*tangentX+tangentY*tangentY+tangentZ*tangentZ)*tangentCarryFactor*factor
    -- Reuse the same patch and shared budget for both vector components.
    normalX,normalY,normalZ=normalX*contactCarryFactor*factor,normalY*contactCarryFactor*factor,normalZ*contactCarryFactor*factor
    tangentX,tangentY,tangentZ=tangentX*tangentCarryFactor*factor,tangentY*tangentCarryFactor*factor,tangentZ*tangentCarryFactor*factor
    jx,jy,jz=jx*factor,jy*factor,jz*factor
    duration=tuning.pulseDuration
    if mag*factor<1e-9 then
      if recorderOn then
        recordReaction('suppressed',consumer,box,patch,recVector(wx,wy,wz),
          recVector(nx,ny,nz),recVector(rawX,rawY,rawZ),
          recVector(jx,jy,jz),duration,nil)
      end
      return 0
    end
  end
  local damageScale,extra=1,nil
  local projectionStatus=nil
  if tuning then
    damageScale=tuning.damageScale
    -- Preserve the pre-existing damage / rigid-motion ratio for the
    -- REMAINING impact. Never add counterforce merely to claim more heavy
    -- carry-through; this is what caused the rear to lift in V048.
    -- Damage on credited heavy hits is necessarily reduced with this safer
    -- direct-contact method, and can still be tuned separately by the user.
    local push,rotation=tuning.pushScale,tuning.rotationScale
    if damageScale~=push or damageScale~=rotation or
       (directionalActive and directionalYawScale~=damageScale) then
      local state=box.atlasOwner
      local support
      if state and state.points then
        -- One structural support set per vehicle generation and mass threshold.
        local key=tostring(math.max(1.75,tuning.minReceiverMass))
        local saved=state.motionSupports[key]
        if not saved then
          local built,why=motionDecoupler.build(state.points,state.bounds,tuning.minReceiverMass)
          saved={support=built,reason=why};state.motionSupports[key]=saved
        end
        support=saved.support
        projectionStatus=saved.reason
      end
      if support then
        if directionalActive then
          -- A separate angular projection preserves the truck's travel-led
          -- torque at the same safe receiving nodes. Combining compensation
          -- rows is safe: the VLUA actuator sums repeated CIDs per tick.
          local normalExtra,normalReason=motionDecoupler.project(support,box,patch,
            normalX,normalY,normalZ,damageScale,push,rotation,
            math3d.quatRotate,math3d.quatInvRotate)
          local tangentExtra,tangentReason=motionDecoupler.project(support,box,patch,
            tangentX,tangentY,tangentZ,damageScale,push,directionalYawScale,
            math3d.quatRotate,math3d.quatInvRotate)
          if normalExtra and tangentExtra then
            -- Both use the same sorted supports. Sum by CID rather than
            -- doubling the native actuator rows for every directional hit.
            extra=normalExtra
            for k=1,#tangentExtra do
              local a,b=extra[k],tangentExtra[k]
              a.x,a.y,a.z=a.x+b.x,a.y+b.y,a.z+b.z
            end
          else
            projectionStatus=normalReason or tangentReason
          end
        else
          extra,projectionStatus=motionDecoupler.project(support,box,patch,jx,jy,jz,
            damageScale,push,rotation,math3d.quatRotate,math3d.quatInvRotate)
        end
      end
      if not extra then
        -- With no non-singular, exterior structural support, NEVER invent a
        -- localized opposing force. Conservative unified recoil reduction.
        damageScale=math.min(damageScale,push,rotation)
        if not projectionStatus then projectionStatus='no independent supports' end
        stats.motionFallbacks=(stats.motionFallbacks or 0)+1
      else
        stats.motionProjections=(stats.motionProjections or 0)+1
      end
    end
  end
  local queue=pendingFor(consumer)
  local traceId=nil
  if reactionTraceEnabled[consumer or 'envPhys'] then
    reactionTraceSerial=reactionTraceSerial+1;traceId=reactionTraceSerial
  end
  local recorderId
  if recorderOn then
    recorderId=recordReaction('point',consumer,box,patch,recVector(wx,wy,wz),
      recVector(nx,ny,nz),recVector(rawX,rawY,rawZ),
      recVector(jx,jy,jz),duration,face,
      {rejectedInterior=rejectedInterior,rejectedLowMass=rejectedMass,
        fallbackFrom=face~=initiallySelectedFace and initiallySelectedFace or nil,
        damageScale=damageScale,pushScale=effectivePush,
        rotationScale=tuning and tuning.rotationScale,
        targetMass=targetMass,targetAwayGain=targetAwayGain,carryCredit=carryCredit,
        contactCarryFactor=contactCarryFactor,carryMode='directContact',
        directionalWeight=directionalWeight,directionalYawScale=directionalYawScale,
        tangentImpulse=recVector(tangentX,tangentY,tangentZ),
        projection=extra and 'structural' or projectionStatus or 'unchanged',
        supportNodes=extra and #extra or 0})
  end
  if recorderId and diagnosticWorkerContext then
    local saved=recorderEvents[#recorderEvents]
    if saved and saved.id==recorderId then
      saved.workerContext=diagnosticWorkerContext
    end
  end
  if recorderId and extra then
    local saved=recorderEvents[#recorderEvents]
    if saved and saved.id==recorderId then
      saved.structuralBalancing={}
      for i=1,#extra do
        local r=extra[i]
        saved.structuralBalancing[i]={r.cid,r.x,r.y,r.z}
      end
    end
  end
  queue[#queue+1]={
    traceConsumer=traceId and consumer or nil,traceId=traceId,
    recorderId=recorderId,strictContact=consumer=='envTraffic',
    patch=patch,impulse={x=jx,y=jy,z=jz},duration=duration,
    damageScale=damageScale,balancing=extra,
    atlasBox=box.id,atlasFace=face,
  }
  stats.impulseRequests=stats.impulseRequests+1
  stats.actuatorNodes=stats.actuatorNodes+#patch
  return #patch,patch,recorderId
end

-- Debug-only node placement: the calibration coordinates are the same
-- coordinates used to construct the Atlas body slices.
function M.getContactNodeWorld(box,cid)
  if not box or not box.q or not boxIsCollidable(box) then return nil end
  local nodes=box.contactCandidates or EMPTY_PATCH
  for i=1,#nodes do
    local p=nodes[i]
    if p.cid==cid then
      local x,y,z=math3d.quatRotate(box.q,p.x-box.cx,p.y-box.cy,p.z-box.cz)
      return box.x+x,box.y+y,box.z+z
    end
  end
  return nil
end

function M.markLastReactionAsExplosion(consumer)
  local queue=pendingFor(consumer)
  if #queue>0 then queue[#queue].excludeDetached=true end
end

function M.flushImpulses(vehicle,consumer)
  local queue=pendingFor(consumer)
  if not vehicle or #queue==0 then return 0 end
  if not vehicle:getActive() then
    pendingByConsumer[consumer or "envPhys"]={}
    return 0
  end
  local payload=serialize(queue)
  local count=#queue
  local hooks=attributionHooks[consumer or "envPhys"]
  local stamp=hooks and hooks.begin and hooks.begin("engine.atlas.queueLuaCommand")
  -- The native per-node limiter is sent with every EnvTraffic batch so it
  -- remains correct after vehicle switches, reset, and UI close/reopen.
  local nativeLimit=consumer=='envTraffic' and string.format(
    'extensions.atlasSharedVehicle.setActuatorForceLimit(%.12g);extensions.atlasSharedVehicle.setStrictRotationEnabled(%s);',
    tuneFor(consumer).nodeForceLimit,
    not queue[1].prop and tuneFor(consumer).strictRotation>=0.5 and 'true' or 'false') or ''
  vehicle:queueLuaCommand("if extensions.atlasSharedVehicle then "..nativeLimit..
    "extensions.atlasSharedVehicle.queueImpulses("..payload..") end")
  if hooks and hooks.finish then hooks.finish("engine.atlas.queueLuaCommand",stamp,count) end
  pendingByConsumer[consumer or "envPhys"]={}
  stats.impulseBatches=stats.impulseBatches+1
  return count
end

function M.getBoxCorners(box,out)
  out=out or {}
  if not box or not boxIsCollidable(box) then
    for i=#out,1,-1 do out[i]=nil end
    return out
  end
  local k=0
  for iz=-1,1,2 do
    for iy=-1,1,2 do
      for ix=-1,1,2 do
        k=k+1
        local lx,ly,lz=ix*box.hx,iy*box.hy,iz*box.hz
        local rx,ry,rz=math3d.quatRotate(box.q,lx,ly,lz)
        local p=out[k] or {}
        p.x,p.y,p.z=box.x+rx,box.y+ry,box.z+rz
        out[k]=p
      end
    end
  end
  for i=#out,k+1,-1 do out[i]=nil end
  return out
end

function M.getStats()
  local out={}
  for k,v in pairs(stats) do out[k]=v end
  out.activeBoxes=isCollidable(activeState) and #activeState.boxes or 0
  out.proxyGeneration=activeState and activeState.generation or 0
  out.proxyBuildReason=activeState and activeState.buildReason or 'none'
  out.modelName=activeState and activeState.modelName or 'unknown' 
  out.activeNodes=activeState and #activeState.points or 0
  out.awake=M.isAwake()
  out.rotationMode=activeState and activeState.rotationMode or "none"
  out.longAxis=activeState and activeState.longAxis or "none"
  out.sliceCount=activeState and activeState.sliceCount or 0
  out.vehicleMass=activeState and activeState.vehicleMass or 0
  local cal=activeState and activeState.calibration
  out.calibrationRms=cal and cal.rms or -1
  out.calibrationSamples=cal and cal.samples or 0
  out.directionNegYRms=cal and cal.directionNegYRms or -1
  out.directionPosYRms=cal and cal.directionPosYRms or -1
  out.directionNegYConjugateRms=cal and cal.directionNegYConjugateRms or -1
  out.directionPosYConjugateRms=cal and cal.directionPosYConjugateRms or -1
  out.fallbackRotationRms=cal and cal.fallbackRotationRms or -1
  out.fallbackRotationConjugateRms=cal and cal.fallbackRotationConjugateRms or -1
  out.originOffset=cal and cal.localOffset or {x=0,y=0,z=0}
  return out
end

function M.resetStats()
  for k in pairs(stats) do stats[k]=0 end
end

function M.onVehicleActiveChanged(vehicleId,active)
  local state=states[vehicleId]
  if not state then return end
  suspendState(state)
  if active then state.suspended=false end
end

function M.invalidateVehicle(vehicleId,reason)
  vehicleId=tonumber(vehicleId) or vehicleId
  if vehicleId==nil then return end
  if type(reason)=='string' and reason:find('Hook',1,true) then
    stats.lifecycleInvalidations=stats.lifecycleInvalidations+1
  end
  local wasActive=activeState and activeState.vehicleId==vehicleId
  local hadState=states[vehicleId]~=nil
  if hadState then pendingRebuildReasons[vehicleId]=reason or 'explicitInvalidation' end
  states[vehicleId]=nil
  knownVehicleMasses[vehicleId]=nil
  reactionMonitors[vehicleId]=nil
  if wasActive then activeState=nil end
  for _,ctx in pairs(consumers) do
    if ctx.vehicleId==vehicleId then
      -- Critical: ctx used __index=oldState. Merely assigning nil to boxes
      -- or vehicleId exposed the OLD geometry again through that metatable.
      setmetatable(ctx,nil)
      ctx.atlasState=nil
      ctx.historyValid=false
      ctx.vehicleAabb=nil
      ctx.vehicleId=nil
      ctx.boxes=nil
      ctx.contactPos=nil
      ctx.contactQ=nil
      ctx.awake=false
    end
  end
  if hadState or wasActive then
    for k in pairs(pendingByConsumer) do pendingByConsumer[k]={} end
  end
end

function M.clear(consumer)
  if consumer then
    M.sleep(consumer=="envPhys" and nil or consumer)
    if consumers[consumer] then consumers[consumer]={} end
    return
  end
  states={}
  activeState=nil
  consumers={}
  knownVehicleMasses={}
  pendingRebuildReasons={}
  pendingByConsumer={}
end

-- Shared helper lifetime is reference counted. Neither consumer may unload
-- atlasSharedVehicle while the other one still needs to deliver native reactions.
function M.acquire(owner,allVehicles)
  assert(type(owner)=="string" and owner~="", "Atlas owner is required")
  if owners[owner] then return true end
  local empty=next(owners)==nil
  owners[owner]=true
  if empty then extensions.load('atlasSharedActive') end
  if (empty or allVehicles) and be then
    if allVehicles then
      be:queueAllObjectLua('extensions.load("atlasSharedVehicle")')
    else
      local vehicle=be:getPlayerVehicle(0)
      if vehicle then vehicle:queueLuaCommand('extensions.load("atlasSharedVehicle")') end
    end
  end
  return true
end
function M.ensureVehicle(vehicle)
  if vehicle and next(owners) then vehicle:queueLuaCommand('extensions.load("atlasSharedVehicle")') end
end
function M.release(owner)
  if not owners[owner] then return end
  owners[owner]=nil
  M.clear(owner)
  if not next(owners) then
    extensions.unload('atlasSharedActive')
    if be then be:queueAllObjectLua('extensions.unload("atlasSharedVehicle")') end
    M.clear()
  end
end
function M.isAcquired() return next(owners)~=nil end

function M.setAttribution(consumer,hooks)
  attributionHooks[consumer]=hooks
end
function M.setProfileReceiver(consumer,callback)
  profileReceivers[consumer]=callback
end
function M.reportVehicleProfile(...)
  lastVehicleProfile={...}
  for _,callback in pairs(profileReceivers) do pcall(callback,...) end
end
function M.getLastVehicleProfile() return lastVehicleProfile end

function M.setReactionTraceReceiver(consumer,callback)
  reactionTraceReceivers[consumer]=callback
end
function M.setReactionTrace(consumer,vehicle,want)
  if type(consumer)~='string' then return false end
  reactionTraceEnabled[consumer]=want==true or nil
  if vehicle and type(vehicle.queueLuaCommand)=='function' then
    vehicle:queueLuaCommand(string.format(
      'if extensions.atlasSharedVehicle and extensions.atlasSharedVehicle.setReactionTrace then extensions.atlasSharedVehicle.setReactionTrace(%s,%q) end',
      want and 'true' or 'false',consumer))
  end
  return true
end
function M.reportReactionExecution(consumer,vid,traceId,requestedX,requestedY,requestedZ,
  integratedX,integratedY,integratedZ,steps,nodes,elapsed,startSpeed,endSpeed)
  local fn=reactionTraceReceivers[consumer]
  if fn then pcall(fn,vid,traceId,requestedX,requestedY,requestedZ,
    integratedX,integratedY,integratedZ,steps,nodes,elapsed,startSpeed,endSpeed) end
end


-- GE-side stream sampled at GFX rate by Node Snapshot Recorder's controller.
-- A separate physics-substep stream is captured inside atlasSharedVehicle.
function M.isRecorderCaptureActive(vehicleId)
  return recorderOn and (not recorderVehicleId or recorderVehicleId==tonumber(vehicleId))
end
function M.setRecorderCapture(want,vehicleId)
  recorderOn=want==true
  recorderVehicleId=recorderOn and tonumber(vehicleId) or nil
  recorderEvents={}
  recorderDropped=0
  if recorderOn then recorderSerial=0 end
end

function M.sampleRecorderFrame(vehicleId)
  if not recorderOn then return {available=false,reason='Atlas recording disabled'} end
  local id=tonumber(vehicleId)
  local frame={available=true,vehicleId=id,boxes={},events=recorderEvents,
    droppedEvents=recorderDropped, consumers={},receiverSafety={
      rejectedInterior=stats.interiorCandidatesRejected,
      rejectedLowMass=stats.lightCandidatesRejected,
      skippedUnsafeReactions=stats.unsafeReactionsSkipped,
      shieldDefault=REACTION_DEFAULTS.interiorShield,
    }}
  recorderEvents={}
  recorderDropped=0
  local state=states[id]
  if isCollidable(state) then
    frame.vehicleMass=state.vehicleMass
    frame.proxyGeneration=state.generation
    frame.proxyBuildReason=state.buildReason
    frame.modelName=state.modelName
    frame.origin=state.pos and recVector(state.pos.x,state.pos.y,state.pos.z) or nil
    frame.orientation=recQuat(state.q)
    frame.rotationMode=state.rotationMode
    frame.calibration=state.calibration and {
      rms=state.calibration.rms,samples=state.calibration.samples,
      localOffset=state.calibration.localOffset
    } or nil
    frame.currentAabb=recAabb(state.currentAabb)
    for i=1,#state.boxes do frame.boxes[i]=recBox(state.boxes[i]) end
  else
    frame.reason=not state and 'Atlas has not built a proxy for the selected vehicle' or
      (state.suspended or not state.vehicleObject:getActive()) and 'BeamNG vehicle inactive' or 'Awaiting fresh Atlas pose'
  end
  for consumer,ctx in pairs(consumers) do
    if ctx.vehicleId==id then
      local cs={awake=ctx.awake,historyValid=ctx.historyValid,
        sweptAabb=recAabb(ctx.vehicleAabb),boxes={}}
      for i=1,#(ctx.boxes or {}) do cs.boxes[i]=recBox(ctx.boxes[i]) end
      frame.consumers[consumer]=cs
    end
  end
  local delivery=reactionDelivery.envTraffic
  if delivery then
    frame.envTrafficDelivery={}
    for k,v in pairs(delivery) do frame.envTrafficDelivery[k]=v end
  end
  return frame
end

function M.cachedCount()
  local n=0
  for _ in pairs(states) do n=n+1 end
  return n
end

return M
