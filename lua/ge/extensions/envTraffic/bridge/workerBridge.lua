-- One invisible BeamNG carrier hosts shared Vehicle Lua physics and AI jobs.
-- Fleet owns logical cars; this bridge owns carrier lifecycle and GE/VE transport.

local M = {}
local rotorSettings=require("envTraffic/config/vehicleRuntimeSettings")
local startup=require("envTraffic/diagnostics/ambientStartup")
local liveTriangles=require("envTraffic/diagnostics/liveTriangleDebug")
local lod=require("envTraffic/presentation/lod")
local driverFocus=require("envTraffic/traffic/driverFocus")

local staticWorldCOL=require("envTraffic/physics/staticWorldCOL")
local worldCapture=require("envTraffic/diagnostics/worldCollisionCapture")
local function onTrafficWorldTrace(phase,data) worldCapture.record('GE',phase,data) end
local surfaceContinuity=require("envTraffic/physics/surfaceContinuity")
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local ambientWater=require("envTraffic/physics/waterBuoyancyCore")
local evidenceABI=require("envTraffic/physics/worldEvidenceABI")
local surfaceTrace=require("envTraffic/diagnostics/surfaceForensics")
local TAG = "EnvTraffic.VLUATrafficBridge"
local profiler = require("envTraffic/diagnostics/profiler")
local handlingTuning = require("envTraffic/config/handlingTuning")
local trafficReplay=require("envTraffic/diagnostics/trafficReplay")
local externalProxies=require("envTraffic/bridge/externalTrafficProxies")
local roadDriver=require("envTraffic/ai/driver")
local narrowRoadPass=require("envTraffic/ai/narrowRoadPass")
local MODEL = "envtrafficcarrier"
local NAME_PREFIX = "envTrafficTrafficWorker_"
-- Traffic collision authority currently lives in one physical carrier.
local WORKER_COUNT=1
local CONFIGURE_DELAY = 0.35
local REPORT_STALE_SECONDS = 1.0
local GROUND_PERIOD = evidenceABI.groundPeriod
local SLEEP_GROUND_HEARTBEAT = 0.19 -- Worker considers ground stale after 0.35 s.
local GROUND_EARLY_GAP2 = 0.85*0.85 -- moving cars must not outrun verified wheel samples
local GROUND_EARLY_MIN_PERIOD = 0.045 -- cap fast-car refresh to ~20 Hz

local WORLD_PERIOD = evidenceABI.worldPeriod
local RATE_LOD_PERIOD = 0.10 -- 10 Hz distance checks; queue only on near/far transitions.
local EXTERNAL_NEIGHBOR_PERIOD=0.10
local GROUND_FWD_EPS = 1.35
local GROUND_RIGHT_EPS = 1.00
-- Synchronous wheel-ground sampling API.
local surfaceCounters={heightQueries=0,staticQueries=0,accepted=0,rejected=0}

local workers = {}
local workerByCarrier = {}
local jobByCar = {}
local updateCarLookup = {}
local updateCarSequence = {}
local clock = 0
local lifecycleClock=0 -- actual elapsed time for native worker spawn/readiness
local simulationSpeed=1
local active = false
local lastError = nil
local totalSpawned = 0
local totalDeleted = 0
local groundPackets = 0
local groundCarsSent = 0
local groundQueries = 0
local groundCenterMisses = 0
local groundWheelMisses = 0
local groundPoseSkipped=0
local groundStillReuse=0
local sleepingGroundSkips=0
-- Ground omission diagnostics count *due ground-row opportunities* rather
-- than worker profiler ticks (these represent different time windows).
local groundSleepCandidates=0
local groundSleepStale=0
local groundSleepUnowned=0
local groundSleepPositionChanged=0
local groundSleepValidated=0
local groundPoseSampled=0
local worldCollisionProfileSamples=0
local lightGroundRowsEncoded=0
local lightGroundRowsReused=0
local groundEarlyRefreshes=0
local sleepGroundRowsSkipped=0
local sleepGroundRowsSent=0
local posePackets = 0
local poseCarsReceived = 0
local spawnBase = nil
local manualCaptureSession=0
local manualCaptureEnabled=false
local crashDepthEnabled=false
local crashDepthSession=0
local crashDepthPlayerId=0
local stallWatchEnabled = false
local profilerEnabled = false
local profilerStride = 5
local decisionTimingPercent = 40
local audioCarriers = require('envTraffic/audio/carrierRegistry')
local vluaProfiles = {}
-- Last 60 one-second measurements retained in GELua; bounded capture memory.
-- Existing VLUA timings and new chassis timings share the same sample stride.
local CAPTURE_HISTORY=60
local vluaProfileHistory={}
local chassisProfileHistory={}
local physicsStageHistory={}
local physicsStageRecent={}
local chassisRecent={}
-- SR19: bounded VLUA-carrier spike events, recorded only with profiler enabled.
local SPIKE_HISTORY_CAP=360
local vluaSpikeEvents={}
local vluaSpikeReports=0
local vluaSpikeOverThreshold=0
local vluaSpikePeakMs=0
local PIPELINE_CAP=600
local pipelineEvents={}
local pipelineReports=0
local pipelineStageNames={'poseSource'}
local chassisFields={'chCollect','chSort','chSweep','chSAT','chImpulse','chRecover',
  'chTicks','chCarsSum','chCarsPeak','chPairsX','chPairsYZ','chSATTests','chHits','chImpulses','chFriction',
  'chRecoveries','chWake','chTouchCarsSum','chTouchCarsPeak','chDepthSum','chDepthPeak','chSpeedSum',
  'chSpeedPeak','chShiftSum','chShiftPeak','chRejectedZ','chRejectedAxes','chRejectedVertical',
  'chSweepBreaks','chInsertionMoves','chHitsPeak','chPairsPeak','chColPairs','chColHits','chBodySupports','chColContactPoints','chColGroundedProjections'}
local function captureAppend(ring,entry)
  ring[#ring+1]=entry
  if #ring>CAPTURE_HISTORY then table.remove(ring,1) end
end
local collisionStats={tested=0,contacts=0,impulses=0,predicted=0}
local atlasCollisionStatus={}
function M.onAtlasCollisionStatus(carrierId,id,gen,serial,cars,withCOL,near,narrow,hits,manualNear,manualHits,lateralProjected,verticalSkipped,predicted,predictedManual,triReady,triCount,triTests,triHits,boxFallbacks)
  local w=workerByCarrier[tonumber(carrierId)]
  if not w then return false end
  atlasCollisionStatus[tonumber(carrierId)]={playerId=id,generation=gen,serial=serial,
    cars=cars,withCOL=withCOL,near=near,narrow=narrow,hits=hits,
    manualNear=manualNear or 0,manualHits=manualHits or 0,
    lateralProjected=lateralProjected or 0,verticalSkipped=verticalSkipped or 0,
    predicted=predicted or 0,predictedManual=predictedManual or 0,
    triangleReady=triReady==1,triangleCount=triCount or 0,
    triangleTests=triTests or 0,triangleHits=triHits or 0,
    boxFallbacks=boxFallbacks or 0,
    timestamp=lifecycleClock}
  return true
end
function M.getAtlasCollisionStatus() return atlasCollisionStatus end
-- The standalone procedural manual car participates as ONE external rigid body
-- per worker. Its collider is admitted cold; only a numeric pose is updated.
local MANUAL_POSE_PERIOD=1/30
local ATLAS_VISUAL_PERIOD=1/30
local ATLAS_VISUAL_RANGE2=32*32
local atlasVisualAlignmentEnabled=false
M.atlasDetailedSurfaceEnabled=true
M.atlasComponentSurfacesEnabled=false
local atlasSaSweepEnabled=true
local atlasSaSweepScale=1
local atlasSaSweepCurve=0
local atlasSaSweepSquish=0
local atlasSaSweepMs=33
local pairPredictionEnabled=true
local pairPredictionRevision=0
function M.setAtlasSaSweepEnabled(v) if atlasSaSweepEnabled~=(v==true) then atlasSaSweepEnabled=v==true end
  return atlasSaSweepEnabled end
function M.isAtlasSaSweepEnabled() return atlasSaSweepEnabled end
function M.setAtlasSaSweepScale(v)
  if type(v)=='number' and v>=0 and v<math.huge then atlasSaSweepScale=v;pairPredictionRevision=pairPredictionRevision+1 end
  return atlasSaSweepScale
end
function M.getAtlasSaSweepScale() return atlasSaSweepScale end
function M.setAtlasSaSweepCurve(v)
  if type(v)=='number' and v>=0 and v<math.huge then atlasSaSweepCurve=math.min(v,3);pairPredictionRevision=pairPredictionRevision+1 end
  return atlasSaSweepCurve
end
function M.getAtlasSaSweepCurve() return atlasSaSweepCurve end
function M.setAtlasSaSweepSquish(v)
  if type(v)=='number' and v>=0 and v<math.huge then atlasSaSweepSquish=math.min(v,1);pairPredictionRevision=pairPredictionRevision+1 end
  return atlasSaSweepSquish
end
function M.getAtlasSaSweepSquish() return atlasSaSweepSquish end
function M.setAtlasSaSweepMs(v)
  if type(v)=='number' and v>=0 and v<math.huge then atlasSaSweepMs=v;pairPredictionRevision=pairPredictionRevision+1 end
  return atlasSaSweepMs
end
function M.getAtlasSaSweepMs() return atlasSaSweepMs end
function M.setPairPredictionEnabled(v)
  pairPredictionEnabled=v==true
  pairPredictionRevision=pairPredictionRevision+1
  return pairPredictionEnabled
end
function M.isPairPredictionEnabled() return pairPredictionEnabled end
local function clamp(v, lo, hi)
  v = tonumber(v) or lo
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- Hoisted protected-call targets keep native userdata/method lookup inside
-- the pcall boundary (including invalidation errors), without per-send
-- anonymous closure allocations.
local function getBeamObjectByID(engine,id) return engine:getObjectByID(id) end
local function getNativePosition(veh) return veh:getPosition() end
local function queueNativeCommand(veh,cmd) return veh:queueLuaCommand(cmd) end

local function objectById(id)
  if not id then return nil end
  if not be then return nil end
  local ok, o = pcall(getBeamObjectByID,be,id)
  if ok then return o end
  return nil
end

local function playerPosition()
  local p = vec3(0,0,100)
  local veh = be and be:getPlayerVehicle(0) or nil
  if veh then
    local ok, pos = pcall(getNativePosition,veh)
    if ok and pos then p = vec3(pos.x, pos.y, pos.z) end
  end
  return p
end

local function carrierSpawnPosition(index)
  spawnBase = spawnBase or playerPosition()
  local col = (index - 1) % 8
  local row = math.floor((index - 1) / 8)
  return vec3(
    spawnBase.x + (col - 3.5) * 0.32,
    spawnBase.y + (row - 0.5) * 0.32,
    spawnBase.z + 48 + row * 0.02
  )
end

local function carrierCommand(body)
  return string.format(
    "local c=(controller.getControllerSafe and controller.getControllerSafe('envTrafficCarrier')) or (controller.getController and controller.getController('envTrafficCarrier')); if c then %s end",
    body
  )
end

local function finiteNumber(v)
  if not v or v ~= v or v == math.huge or v == -math.huge then return 0 end
  return v
end
local function fmt(v)
  return string.format("%.7g",finiteNumber(tonumber(v)))
end

local function pairPredictionCommand()
  return carrierCommand(string.format('c.setPairPrediction(%d,%s,%s,%s,%s)',
    pairPredictionEnabled and 1 or 0,fmt(atlasSaSweepMs),fmt(atlasSaSweepScale),
    fmt(atlasSaSweepCurve),fmt(atlasSaSweepSquish)))
end

local function surfaceHeight(x,y,startZ)
  local ctx=profilerEnabled and surfaceTrace.getActive() or nil
  local timer=ctx and surfaceTrace.now() or nil
  local h=terraEnvironment.getSurfaceHeightBelow(x,y,startZ)
  if timer then surfaceTrace.heightTime(surfaceTrace.now()-timer) end
  return h
end
local function staticSurfaceHeight(x,y,startZ,reach)
  local ctx=profilerEnabled and surfaceTrace.getActive() or nil
  local timer=ctx and surfaceTrace.now() or nil
  local h=terraEnvironment.getStaticGroundHeight(x,y,startZ,reach)
  if timer then surfaceTrace.staticTime(surfaceTrace.now()-timer) end
  return h
end
local function normalizedHorizontal(v, fallbackX, fallbackY)
  local x,y = tonumber(v and v.x) or fallbackX, tonumber(v and v.y) or fallbackY
  local l = math.sqrt(x*x+y*y)
  if l < 1e-6 then return fallbackX,fallbackY end
  return x/l,y/l
end

-- Conservative reuse criterion for fixed static-world measurements.
-- Includes the maximum movement caused by chassis rotation, not just center
-- translation. The caller independently owns query age and contact eligibility.
local function movedWithin(st,previous,radius,epsilon)
  local dx,dy,dz=st.pos.x-previous.x,st.pos.y-previous.y,st.pos.z-previous.z
  local linear=math.sqrt(dx*dx+dy*dy+dz*dz)
  if linear>=epsilon then return false end
  local fx,fy,fz=st.forward.x-previous.forward.x,st.forward.y-previous.forward.y,st.forward.z-previous.forward.z
  local rx,ry,rz=st.right.x-previous.right.x,st.right.y-previous.right.y,st.right.z-previous.right.z
  local orientation=math.max(math.sqrt(fx*fx+fy*fy+fz*fz),math.sqrt(rx*rx+ry*ry+rz*rz))
  return linear+orientation*radius<epsilon
end

-- Ground geometry is static. Like a sleeping rigid body, a truly stationary
-- lightweight car can retain the same verified footprint for longer; the
-- existing wheel packet cadence is unaffected and motion instantly invalidates.
local function groundReuseAge(car)
  local s=car.state
  local v=s and s.moveSpeed
  if not v or v.x*v.x+v.y*v.y+v.z*v.z>0.000001 then return 0.30 end
  local t=s.turnSpeed
  if t and t.x*t.x+t.y*t.y+t.z*t.z>0.000003 then return 0.30 end
  return 0.95
end
local function reusableGround(car)
  if not car._lastGroundResult or not car._lastGroundPose then return nil end
  local age=groundReuseAge(car)
  if clock-(car._lastGroundQueryAt or 0)<age and
      movedWithin(car.state,car._lastGroundPose,math.max(car.frontExtent,car.rearExtent,car.halfWidth),0.018) then return age end
end
local function sampleGroundPlane(car,reuseAge)
  local pt=profiler.begin(false)
  local st = car and car.state
  if not st or not st.pos then profiler.finish("bridge.groundOracle",pt,nil,0); return nil end
  local previous=car._lastGroundPose
  local cached=car._lastGroundResult
  if reuseAge then
    if reuseAge>0.30 and clock-(car._lastGroundQueryAt or 0)>=0.30 then
      groundStillReuse=groundStillReuse+1
    end
    groundPoseSkipped=groundPoseSkipped+1
    if profilerEnabled then
      local traceCtx=surfaceTrace.beginCar(car,'bridge')
      surfaceTrace.finishCar(traceCtx,car,true)
    end
    profiler.finish("bridge.groundOracle",pt,nil,0)
    return cached[1],cached[2],cached[3],cached[4],cached[5],cached[6],cached[7],true,cached[8]
  end
  groundPoseSampled=groundPoseSampled+1
  local groundStageSample=profilerEnabled and groundPoseSampled%8==0
  local groundStageAt=groundStageSample and profiler.timestamp() or nil
  car._lastGroundQueryAt=clock
  local pose=previous or {forward={},right={}}
  pose.x,pose.y,pose.z=st.pos.x,st.pos.y,st.pos.z
  pose.forward.x,pose.forward.y,pose.forward.z=st.forward.x,st.forward.y,st.forward.z
  pose.right.x,pose.right.y,pose.right.z=st.right.x,st.right.y,st.right.z
  car._lastGroundPose=pose
  local x,y,z = st.pos.x,st.pos.y,st.pos.z
  local fx,fy = normalizedHorizontal(st.forward,0,1)
  local rx,ry = normalizedHorizontal(st.right,1,0)

  local r,f,u=st.right,st.forward,st.up
  local wheels=car.wheelLocals
  local histories=car._surfaceHistories
  if not histories then histories={};car._surfaceHistories=histories end
  -- A ground packet is consumed synchronously when the bridge serializes it.
  -- The same car-owned sample arrays can be overwritten on the next query.
  local result=car._groundSampleScratch
  if not result then
    result={0,0,0,0,0,0,{{0,0,0},{0,0,0},{0,0,0},{0,0,0}}}
    car._groundSampleScratch=result
  end
  local samples=result[7]
  local traceCtx=profilerEnabled and surfaceTrace.beginCar(car,'bridge') or nil
  local debugWorld=worldCapture.matches('traffic',car.id)
  local worldDiag=debugWorld and onTrafficWorldTrace
  local anyHit=false
  local wZSum=0
  for i=1,4 do
    local w=wheels[i]
    local wx=x+r.x*w.x+f.x*w.y+u.x*w.z
    local wy=y+r.y*w.x+f.y*w.y+u.y*w.z
    local wz=z+r.z*w.x+f.z*w.y+u.z*w.z
    wZSum=wZSum+wz
    local h=surfaceContinuity.sample(histories,i,wx,wy,wz,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
    groundQueries=groundQueries+1
    if h then anyHit=true else groundWheelMisses=groundWheelMisses+1 end
    local sample=samples[i]
    sample[1],sample[2],sample[3]=wx,wy,h or -1e20
  end
  if groundStageAt then
    local ended=profiler.timestamp()
    profiler.add('bridge.physicsGround.wheelQueries',ended-groundStageAt,nil,4)
    groundStageAt=ended
  end
  -- The center and gradient probes must sample the SAME reachable height
  -- band as the wheels, not a second arbitrary layer four metres overhead.
  local referenceZ=wZSum*0.25
  local h0=surfaceContinuity.sample(histories,5,x,y,referenceZ,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
  if not h0 then groundCenterMisses=groundCenterMisses+1 end
  if h0 then anyHit=true end
  -- Remember only confirmed wheel/center surface height for the *same local
  -- ground area*, so a rollover can keep its collision plane after wheel
  -- probes move above it or briefly penetrate below it.
  local confirmedFloor=h0
  if not confirmedFloor then
    for i=1,4 do if samples[i][3]>-1e10 then confirmedFloor=samples[i][3];break end end
  end
  if confirmedFloor then
    car._bodyFloorX,car._bodyFloorY,car._bodyFloorZ=x,y,confirmedFloor
  end
  local hf=surfaceContinuity.sample(histories,6,x+fx*GROUND_FWD_EPS,y+fy*GROUND_FWD_EPS,referenceZ,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
  local hb=surfaceContinuity.sample(histories,7,x-fx*GROUND_FWD_EPS,y-fy*GROUND_FWD_EPS,referenceZ,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
  local hr=surfaceContinuity.sample(histories,8,x+rx*GROUND_RIGHT_EPS,y+ry*GROUND_RIGHT_EPS,referenceZ,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
  local hl=surfaceContinuity.sample(histories,9,x-rx*GROUND_RIGHT_EPS,y-ry*GROUND_RIGHT_EPS,referenceZ,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
  if h0 then
    if hf and math.abs(hf-h0)>0.65 then hf=nil end
    if hb and math.abs(hb-h0)>0.65 then hb=nil end
    if hr and math.abs(hr-h0)>0.65 then hr=nil end
    if hl and math.abs(hl-h0)>0.65 then hl=nil end
  end
  groundQueries=groundQueries+5
  local dF=(hf and hb) and ((hf-hb)/(2*GROUND_FWD_EPS)) or nil
  local dR=(hr and hl) and ((hr-hl)/(2*GROUND_RIGHT_EPS)) or nil
  -- Steep ramps can rise more than the fixed center-probe range. Infer the
  -- grade from the same four wheel footprints that have independently passed
  -- the ground-continuity checks, instead of quietly replacing it with flat Z.
  if not dF and samples[1][3]>-1e10 and samples[3][3]>-1e10
     and samples[2][3]>-1e10 and samples[4][3]>-1e10 then
    local fx1,fy1=samples[1][1],samples[1][2]
    local fx2,fy2=samples[3][1],samples[3][2]
    local bx1,by1=samples[2][1],samples[2][2]
    local bx2,by2=samples[4][1],samples[4][2]
    local longitudinal=((fx1+fx2-bx1-bx2)*0.5)*fx+((fy1+fy2-by1-by2)*0.5)*fy
    if math.abs(longitudinal)>0.4 then
      dF=((samples[1][3]+samples[3][3]-samples[2][3]-samples[4][3])*0.5)/longitudinal
    end
  end
  if not dR and samples[1][3]>-1e10 and samples[2][3]>-1e10
     and samples[3][3]>-1e10 and samples[4][3]>-1e10 then
    local lateral=((samples[1][1]+samples[2][1]-samples[3][1]-samples[4][1])*0.5)*rx
      +((samples[1][2]+samples[2][2]-samples[3][2]-samples[4][2])*0.5)*ry
    if math.abs(lateral)>0.4 then
      dR=((samples[1][3]+samples[2][3]-samples[3][3]-samples[4][3])*0.5)/lateral
    end
  end
  dF,dR=dF or 0,dR or 0
  local tx,ty,tz=fx,fy,dF
  local ux,uy,uz=rx,ry,dR
  local nx=uy*tz-uz*ty
  local ny=uz*tx-ux*tz
  local nz=ux*ty-uy*tx
  local nl=math.sqrt(nx*nx+ny*ny+nz*nz)
  if nl<1e-6 then nx,ny,nz,nl=0,0,1,1 end
  nx,ny,nz=nx/nl,ny/nl,nz/nl
  if nz<0 then nx,ny,nz=-nx,-ny,-nz end
  -- Do not turn a real steep ramp into a fictitious flat floor.
  -- A near-vertical face belongs to the world obstacle collision solver.
  if nz<0.18 then nx,ny,nz=0,0,0 end
  if groundStageAt then
    local ended=profiler.timestamp()
    profiler.add('bridge.physicsGround.gradientQueries',ended-groundStageAt,nil,5)
    groundStageAt=ended
  end
  -- A tipped COL body no longer has reliable wheel footprints. Probe the
  -- low points of the *actual Rockstar spheres*, one per local plan quadrant.
  -- Ordinary upright ambient cars do not pay for these four extra queries.
  local bodySamples=nil
  local shape=car.vehicleDef and car.vehicleDef.collision
  if shape and st.up.z<0.83 and #shape.spheres>0 then
    bodySamples=car._groundBodyScratch
    if not bodySamples then bodySamples={{},{},{},{}};car._groundBodyScratch=bodySamples end
    result[8]=bodySamples
    local lowest=car._bodyLowestScratch
    if not lowest then lowest={{},{},{},{}};car._bodyLowestScratch=lowest end
    for i=1,4 do lowest[i].depth=math.huge end
    local spheres=shape.spheres
    for i=1,#spheres do
      local sp=spheres[i]
      local lx,ly,lz,rad=sp[1],sp[2],sp[3],sp[4]
      local index=(lx>=0 and 1 or 2)+(ly>=0 and 0 or 2)
      local wz=z+r.z*lx+f.z*ly+u.z*lz
      local low=wz-rad
      if low<lowest[index].depth then
        local best=lowest[index]
        best.x=x+r.x*lx+f.x*ly+u.x*lz
        best.y=y+r.y*lx+f.y*ly+u.y*lz
        best.z=wz;best.depth=low
      end
    end
    local bestHeight=nil
    for i=1,4 do
      local low=lowest[i]
      local target=bodySamples[i]
      if low.depth<math.huge then
        local h=surfaceContinuity.sample(histories,9+i,low.x,low.y,
          low.depth,surfaceHeight,staticSurfaceHeight,surfaceCounters,traceCtx,worldDiag)
        groundQueries=groundQueries+1
        target[1],target[2],target[3]=low.x,low.y,h or -1e20
        if h then
          anyHit=true
          if not bestHeight then bestHeight=h end
        end
      else
        target[1],target[2],target[3]=0,0,-1e20
      end
    end
    if bestHeight then
      car._bodyFloorX,car._bodyFloorY,car._bodyFloorZ=x,y,bestHeight
    end
  else
    result[8]=nil
  end
  if groundStageAt then
    profiler.add('bridge.physicsGround.bodyQueries',profiler.timestamp()-groundStageAt,nil,bodySamples and 4 or 0)
  end
  if traceCtx then surfaceTrace.finishCar(traceCtx,car,false) end
  profiler.finish("bridge.groundOracle",pt,nil,bodySamples and 13 or 9)
  -- Send misses as explicit sentinels even when no terrain exists. Full
  -- chassis sweeps must not silently disappear when cars become airborne.
  result[1],result[2],result[3]=x,y,h0 or -1e20
  result[4],result[5],result[6]=nx,ny,nz
  car._lastGroundResult=(anyHit and nz>=0.18) and result
  if debugWorld then
    local wheelPoints={}
    for i=1,4 do wheelPoints[i]={samples[i][1],samples[i][2],samples[i][3]} end
    worldCapture.record('GE','ground_packet_decision',{
      positionM={x,y,z},wheelPoints=wheelPoints,centerHeightM=h0,
      referenceZM=referenceZ,gradients={dF,dR},normal={nx,ny,nz},
      accepted=nz>=0.18,confirmedFloorM=confirmedFloor,
      bodySurfaceSamples=bodySamples and {
        {bodySamples[1][1],bodySamples[1][2],bodySamples[1][3]},
        {bodySamples[2][1],bodySamples[2][2],bodySamples[2][3]},
        {bodySamples[3][1],bodySamples[3][2],bodySamples[3][3]},
        {bodySamples[4][1],bodySamples[4][2],bodySamples[4][3]}} or nil})
  end
  if nz<0.18 then return nil end
  return x,y,result[3],nx,ny,nz,samples,false,bodySamples
end

local function encodeVehicleGeometry(car)
  local wheels={}
  for i=1,4 do
    local p=assert(car.wheelLocals and car.wheelLocals[i],'Missing converter wheel metadata')
    wheels[#wheels+1]=string.format("{%s,%s,%s}",fmt(p.x),fmt(p.y),fmt(p.z))
  end
  local radii={}
  for i=1,4 do radii[#radii+1]=fmt(assert((car.wheelRadii and car.wheelRadii[i]) or car.wheelRadius,'Missing wheel radius metadata')) end
  return string.format("{halfWidth=%s,halfHeight=%s,frontExtent=%s,rearExtent=%s,chassisBottomExtent=%s,chassisTopExtent=%s,radius=%s,wheels={%s},radii={%s}}",
    fmt(car.halfWidth),fmt(car.halfHeight),fmt(car.frontExtent),fmt(car.rearExtent),
    fmt(car.chassisBottomExtent or car.halfHeight),fmt(car.chassisTopExtent or car.halfHeight),fmt(car.wheelRadius),
    table.concat(wheels,","),table.concat(radii,","))
end

-- Pair-only supports are deliberately separated from the original Rockstar COL.
-- The receiver appends them to WORLD pair spheres, never to raw ground spheres.
local function pairSupportRows(def)
  local supports=def.pairOnlySupports
  local wheels=def.wheels
  local rows,slots={},{}
  if supports then
    for i=1,#supports do
      local w=supports[i]
      rows[#rows+1]={w[1],w[2],w[3],w[4]}
      slots[#slots+1]={kind='rigid',index=i,source=w}
    end
  elseif wheels then
    local count=math.max(4,#wheels)
    for i=1,count do
      local w=wheels[i]
      if w then
        local radius=(def.radii and def.radii[i]) or w.radius or def.radius
        if radius and radius>0.01 then
          rows[#rows+1]={w.x,w.y,w.z,radius}
          slots[#slots+1]={kind='wheel',index=i,source=w,radius=radius}
        end
      end
    end
  end
  def._pairOnlySlots=slots
  return rows
end

local function manualPairPoseExpr(manual)
  local def=manual.definition
  local slots=def._pairOnlySlots
  if not slots or #slots==0 then return '{}' end
  local h=manual.state.handling
  local lower=h and h.suspensionLowerLimit or 0
  local upper=h and h.suspensionUpperLimit or 0
  local contacts=manual.pairOnlyContacts
  local broken=manual.pairOnlyBroken
  local activeSupports=manual.pairOnlyActiveSupports
  local contactEnabled=manual.pairOnlyGearEnabled~=false
  local result={}
  for j=1,#slots do
    local row=slots[j]
    local z,radius
    if row.kind=='rigid' then
      z,radius=row.source[3],row.source[4]
      local present=false
      if activeSupports then
        for k=1,#activeSupports do
          if activeSupports[k]==row.source then present=true;break end
        end
      else present=true end
      if not present then radius=0 end
    else
      local w=row.source
      local i=row.index
      radius=row.radius
      local c=contacts and contacts[i]
      if c and c.hit and c.suspensionOffset then
        z=w.z+c.suspensionOffset
      elseif c and c.hit and c.compression then
        local t=math.max(0,math.min(1,c.compression))
        z=w.z+upper+(lower-radius-upper)*t+radius
      else
        z=w.z+lower
      end
      if not contactEnabled or broken and broken[i] then radius=0 end
    end
    result[j]=string.format('{%s,%s}',fmt(z),fmt(radius))
  end
  return '{'..table.concat(result,',')..'}'
end

-- Serialized once per converted model, only at worker admission/reconfiguration.
-- Not sent in pose, ground or physics IPC hot loops.
local function encodeCollision(car,revision,entityId)
  local def=car and car.vehicleDef
  if not def or not def.collision then return nil end
  if def._collisionWorkerExpr and def._collisionWorkerSource==def.collision and def._collisionWorkerRevision==revision then
    return def._collisionWorkerExpr
  end
  local source=def.collision
  local function encodeItems(items)
    local out={}
    for i=1,#items do
      local row=items[i]
      local vals={}
      for k=1,#row do vals[k]=fmt(row[k]) end
      out[i]='{'..table.concat(vals,',')..'}'
    end
    return '{'..table.concat(out,',')..'}'
  end
  local pairRows=pairSupportRows(def)
  local expr='{spheres='..encodeItems(source.spheres)..',faces='..encodeItems(source.faces)
    ..',pairSpheres='..encodeItems(pairRows)
  local e=entityId and require('envTraffic/manual/geLuaRegistry').get(entityId)
  -- The same immutable chassis samples used by Ctrl-grab, sent at admission only.
  -- Registered fragments and aircraft are not road chassis.
  if def.hybrid and not def.tankRoadwheels and ((e and e.kind=='car') or (not entityId and car.assets and car.assets.compiled)) then
    local compiled=car.assets and car.assets.compiled or require('envTraffic/presentation/compiledPM').load(def.hybrid)
    local samples=require('envTraffic/physics/fragmentSphereSamples').chassis(compiled,def.originDrop)
    if #samples>0 then expr=expr..',atlasSpheres='..encodeItems(samples) end
  end
  if entityId then
    if e and (e.kind=='plane' or e.kind=='helicopter') then
      local spheres,faces=require('envTraffic/diagnostics/aircraftComponents').collisionOwners(e.instance,source)
      expr=expr..',sphereOwners={'..table.concat(spheres,',')..'},faceOwners={'..table.concat(faces,',')..'}'
    end
  end
  local rotor=def.rotorSpec
  if rotor then
    local p=rotor.pivot
    expr=expr..',rotorSpec={pivot={x='..fmt(p.x)..',y='..fmt(p.y)..',z='..fmt(p.z)
      ..'},radius='..fmt(rotor.radius)..',thickness='..fmt(rotor.thickness)..',blades='..encodeItems(rotor.blades)..'}'
  end
  expr=expr..'}'
  def._collisionWorkerSource=source
  def._collisionWorkerRevision=revision
  def._collisionWorkerExpr=expr
  return expr
end

local function sendCollision(veh,car)
  local encoded=encodeCollision(car)
  if not encoded then return end
  queueNativeCommand(veh,carrierCommand(string.format('c.setTrafficCollisionJob(%d,%s)',car.id,encoded)))
end

-- Route ABI: {x,y,z,speedLimit,roadX,roadY,radius,flowJunction,opposingSide,laneCount,laneTransition,lane,laneOptions,roadNode}.
-- Keep geometric junction hints; traffic-signal authority stays with GE.
local function encodePath(path)
  local t,g=profiler.begin(true)
  narrowRoadPass.prepare(path)
  local out={"{"}
  for _,n in ipairs(path) do
    local p=n.pos or n
    local speed=n.link and tonumber(n.link.speedLimit) or 0
    if n.roadPos and n.radius then
      out[#out+1]=string.format('{%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d,%d,%d,%d,%d,%d,%s},',
        finiteNumber(p.x),finiteNumber(p.y),finiteNumber(p.z),finiteNumber(speed),
        finiteNumber(n.roadPos.x),finiteNumber(n.roadPos.y),finiteNumber(tonumber(n.radius)),n.flowJunction and 1 or 0,n.opposingSide or 0,n.laneCount or 1,n.laneTransition and 1 or 0,n.lane or 1,n.laneOptions or 1,n.roadNode and string.format("%q",n.roadNode) or "nil")
    else
      out[#out+1]=string.format('{%.7g,%.7g,%.7g,%.7g,%s,%s,nil,%d,%d,%d,%d,%d,%d,%s},',
        finiteNumber(p.x),finiteNumber(p.y),finiteNumber(p.z),finiteNumber(speed),
        n.roadPos and fmt(n.roadPos.x) or 'nil',n.roadPos and fmt(n.roadPos.y) or 'nil',n.flowJunction and 1 or 0,n.opposingSide or 0,n.laneCount or 1,n.laneTransition and 1 or 0,n.lane or 1,n.laneOptions or 1,n.roadNode and string.format("%q",n.roadNode) or "nil")
    end
  end
  out[#out+1]="}"
  local encoded=table.concat(out)
  profiler.finish('routing.serialize',t,g,#path)
  return encoded
end

-- Input is an owned traffic/controlled-player state, already numeric. Encode
-- the 15 floats directly instead of formatting 15 intermediate strings per
-- neighbor, then formatting them all over again with %s.
-- Retain the old non-finite sentinel contract at this single VLUA boundary.
local function packetFloat(v)
  -- An unknown vehicle dimension is a zero sentinel, not a surrogate car.
  -- The carrier decoder discards neighbors without an authored footprint.
  v=tonumber(v)
  if not v or v~=v or v==math.huge or v==-math.huge then return 0 end
  return v
end
local function clearWorkers()
  for id in pairs(updateCarLookup) do updateCarLookup[id]=nil end
  for i=#updateCarSequence,1,-1 do updateCarSequence[i]=nil end
  for _, w in ipairs(workers) do
    local veh = objectById(w.carrierId)
    if veh then pcall(function() veh:delete() end) end
    if w.carrierId then trafficReplay.detach(w.carrierId);workerByCarrier[w.carrierId] = nil end
    totalDeleted = totalDeleted + (w.carrierId and 1 or 0)
  end
  workers = {}
  workerByCarrier = {}
  jobByCar = {}
end

local function spawnWorker(w)
  local name = NAME_PREFIX .. string.format("%03d", w.ordinal)
  local options = {
    config = "vehicles/envtrafficcarrier/base.pc",
    pos = carrierSpawnPosition(w.ordinal),
    rot = quat(0,0,0,1),
    vehicleName = name,
    autoEnterVehicle = false,
    canSpawnAnotherVehicleCheck = false,
    removeTraffic = false,
    safeSpawn = false,
    cling = false,
  }
  local ok, veh = pcall(function() return core_vehicles.spawnNewVehicle(MODEL, options) end)
  if not ok or not veh then
    lastError = ok and "core_vehicles.spawnNewVehicle returned nil" or tostring(veh)
    log("E", TAG, "traffic worker spawn failed: " .. tostring(lastError))
    return false
  end
  -- BeamNG player vehicle cycling must never select invisible VLUA carriers.
  veh.playerUsable=false
  w.carrierId = veh:getID()
  if startup.active then startup.mark("worker.nativeSpawn.return",{carrierId=w.carrierId,configureDelayMs=CONFIGURE_DELAY*1000}) end
  w.name = name
  w.spawnedAt = lifecycleClock
  w.configureAt = lifecycleClock + CONFIGURE_DELAY
  w.configured = false
  w.lastSeen = -1e9
  w.posePackets = 0
  w.nextGroundAt = clock + ((w.ordinal % 10) / 10) * GROUND_PERIOD
  w.nextRateAt = clock
  workerByCarrier[w.carrierId] = w
  totalSpawned = totalSpawned + 1
  return true
end

local function attachReplay(w)
  local carrier=w.carrierId
  trafficReplay.attach(carrier,function(enabled,session,stream)
    local veh=objectById(carrier)
    if veh then veh:queueLuaCommand(carrierCommand(string.format('c.setTrafficReplay(%s,%d,%d)',enabled and 'true' or 'false',session,stream))) end
  end)
end

function M.startTrafficReplay()
  local ok,reason=trafficReplay.start()
  if not ok then return false,reason end
  for _,w in ipairs(workers) do if w.configured then attachReplay(w) end end
  return true
end
function M.stopTrafficReplay() return trafficReplay.stop('manual') end
function M.trafficReplayStatus() return trafficReplay.status() end
function M.finishTrafficReplay(reason) trafficReplay.forceFinish(reason) end
function M.reportTrafficReplay(...) return trafficReplay.receive(...) end
function M.reportTrafficReplayEnd(...) return trafficReplay.ended(...) end

local function configureWorker(w)
  w.nextSignalAt=clock
  local veh = objectById(w.carrierId)
  if not veh or (#w.jobs == 0 and not w.collisionOnly) then return false end
  veh.playerUsable=false

  local token,attempt
  if startup.active and not w.collisionOnly then
    token,attempt=startup.workerBegin(function(t,a)
      local carrier=objectById(w.carrierId)
      if carrier then pcall(queueNativeCommand,carrier,carrierCommand(string.format('c.cancelAmbientStartupProfile(%d,%d)',t,a))) end
    end)
  end
  if token then
    local sent=pcall(queueNativeCommand,veh,carrierCommand(string.format('c.beginAmbientStartupProfile(%d,%d)',token,attempt)))
    if not sent then startup.workerReport(token,attempt,{error='Worker profile begin command failed'});token=nil end
  end
  local ok = pcall(function()
    queueNativeCommand(veh,carrierCommand('c.setTrafficHandlingTuning('..handlingTuning.workerLiteral()..')'))
    queueNativeCommand(veh,carrierCommand('c.setTrafficBodySlidingTuning('..require('envTraffic/physics/bodySlidingSettings').workerLiteral()..')'))
    queueNativeCommand(veh,pairPredictionCommand())
    queueNativeCommand(veh,carrierCommand("c.setAtlasDetailedSurfaceEnabled("..tostring(M.atlasDetailedSurfaceEnabled)..")"))
    queueNativeCommand(veh,carrierCommand("c.clearTrafficJobs()"))
    queueNativeCommand(veh,carrierCommand(string.format('c.setManualCollisionCapture(%d,%d)',
      manualCaptureEnabled and 1 or 0,manualCaptureSession)))
    queueNativeCommand(veh,carrierCommand(string.format('c.setCrashPenetrationCapture(%d,%d,%d)',
      crashDepthEnabled and 1 or 0,crashDepthSession,crashDepthPlayerId)))
    queueNativeCommand(veh,carrierCommand(string.format("c.setTrafficDecisionTimingPercent(%d)",decisionTimingPercent)))
    for _, job in ipairs(w.jobs) do
      job.signalSentSignature=nil
      job._signalSentInitialized=false
      job._lastGroundSendAt=nil
      job._externalNeighborsEmpty=nil
      job._lightGroundRow=nil
      job._atlasComponentCache=nil
      job._atlasComponentEpoch=nil
      local car = job.car
      if car and car.state then
        local s = car.state
        local cruise = car.ai and car.ai.cruiseMps or 13.5
        local initial = math.max(0, ((s.moveSpeed and s.forward) and (s.moveSpeed.x*s.forward.x + s.moveSpeed.y*s.forward.y + s.moveSpeed.z*s.forward.z) * 50 or 0))
        local path = encodePath(car.ai and car.ai.path or {})
        local cmd = carrierCommand(string.format(
          "c.addTrafficJob(%d,%s,%s,%s,%s,%s,%s,%s,%s,%s,%d,%s,%q,%d)",
          car.id,
          path,
          fmt(s.pos.x), fmt(s.pos.y), fmt(s.pos.z),
          fmt(s.forward.x), fmt(s.forward.y), fmt(s.forward.z),
          fmt(cruise), fmt(initial), car.ai and car.ai.pathIndex or 2,
          encodeVehicleGeometry(car),assert(car.handlingLine,'Missing original vehicle handling'),car.parkedStatus or 0
        ))
        -- One atomic job creation: no frame can simulate with someone else's data.
        queueNativeCommand(veh,cmd)
        sendCollision(veh,car)
        if (car._populationEpoch or 0)>0 then
          queueNativeCommand(veh,carrierCommand(string.format(
            'c.setTrafficPopulationEpochJob(%d,%d)',car.id,car._populationEpoch)))
        end
        if car._rollRecoveryLocked then
          queueNativeCommand(veh,carrierCommand(string.format(
            'c.setTrafficRollRecoveryLockedJob(%d)',car.id)))
        end
        if car.paused then
          local s=car.state
          queueNativeCommand(veh,carrierCommand(string.format(
            'c.setTrafficPausedJob(%d,1,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)', car.id,
            fmt(s.pos.x),fmt(s.pos.y),fmt(s.pos.z),
            fmt(s.right.x),fmt(s.right.y),fmt(s.right.z),
            fmt(s.forward.x),fmt(s.forward.y),fmt(s.forward.z),
            fmt(s.up.x),fmt(s.up.y),fmt(s.up.z))))
        end
        -- Native-worker reconfiguration is an ownership boundary: restore
        -- active coordinator commands before autonomous ticks resume.
        if car._playerInteractedPermanent then
          queueNativeCommand(veh,carrierCommand(string.format('c.setTrafficPermanentPlayerInteracted(%d,%d,1)',car.id,car._populationEpoch or 0)))
        elseif car._playerInteracted then
          queueNativeCommand(veh,carrierCommand(string.format('c.forceTrafficPlayerInteracted(%d,%d)',car.id,car._populationEpoch or 0)))
        end
        if car.manualControlled then
          local c=car.controls or {}
          queueNativeCommand(veh,carrierCommand(string.format(
            'c.setTrafficManualJob(%d,1,%s,%s,%s,%d)',car.id,
            fmt(c.drive or 0),fmt(c.brake or 0),fmt(c.steer or 0),c.handbrake and 1 or 0)))
        end
        if car._manualDisabled or (car.manualControlled and #car.ai.path==0) then
          queueNativeCommand(veh,carrierCommand(string.format(
            'c.setTrafficDisabledJob(%d,%d)',car.id,car._manualDisabled and 1 or 0)))
        end
      end
    end
    queueNativeCommand(veh,carrierCommand(string.format("c.setTrafficProfiler(%d,%d)", profilerEnabled and 1 or 0, profilerStride)))
    queueNativeCommand(veh,carrierCommand(string.format("c.setTrafficSimulationSpeed(%d)",simulationSpeed)))
    queueNativeCommand(veh,carrierCommand(stallWatchEnabled and "c.setTrafficStallWatch(true)" or "c.setTrafficStallWatch(false)"))
    queueNativeCommand(veh,carrierCommand("c.activateTrafficPool()"))
  end)
  if token then
    local finished=pcall(queueNativeCommand,veh,carrierCommand(string.format('c.endAmbientStartupProfile(%d,%d)',token,attempt)))
    startup.workerQueued(token,attempt)
    if not finished then startup.workerReport(token,attempt,{error='Worker profile end command failed'}) end
  end

  if ok then
    w.manualEpoch=0
    w.manualById={}
    w._manualPoseCommands={};w._manualPoseCaches={}
    w.atlasCollisionBodies={}
    w.atlasCollisionGeneration=nil
    w.atlasCollisionId=nil
    w.atlasCollisionNext=0
    w.configured = true
    if trafficReplay.recording then attachReplay(w) end
    w.pairPredictionRevision=pairPredictionRevision
    w.configuredAt = clock
    w.configuredRealAt=lifecycleClock
    w.nextRateAt=clock
    for _,job in ipairs(w.jobs) do job.configured=true;job.lastRateFar=nil end
    return true
  end
  return false
end

-- Sent only on capture transitions (and when a worker is newly configured).
-- Crash depth capture is scoped to the single native player selected at Start.
-- Replicated to configured carriers and configured automatically for new ones.
function M.setCrashPenetrationCapture(enabled,captureSession,playerId)
  crashDepthEnabled=enabled==true
  crashDepthSession=math.floor(tonumber(captureSession) or 0)
  crashDepthPlayerId=math.floor(tonumber(playerId) or 0)
  local sent=0
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh and pcall(queueNativeCommand,veh,carrierCommand(string.format(
        'c.setCrashPenetrationCapture(%d,%d,%d)',crashDepthEnabled and 1 or 0,
        crashDepthSession,crashDepthPlayerId))) then sent=sent+1 end
    end
  end
  return sent
end
function M.setManualCapture(enabled,captureSession)
  manualCaptureEnabled=enabled==true
  manualCaptureSession=math.floor(tonumber(captureSession) or 0)
  local sent=false
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh and pcall(queueNativeCommand,veh,carrierCommand(string.format(
         'c.setManualCollisionCapture(%d,%d)',manualCaptureEnabled and 1 or 0,manualCaptureSession))) then
        sent=true
      end
    end
  end
  return sent
end
function M.setWorkerCount(_count)
  return WORKER_COUNT
end

function M.onNativeReset(id)
  local w=workerByCarrier[id]
  if not w then return false end
  trafficReplay.detach(id)
  -- Native controller reset clears its jobs and contact bodies; GE must resend ownership.
  w.configured=false
  w.configureAt=lifecycleClock+CONFIGURE_DELAY
  w.posePackets=0
  w.lastSeen=-1e9
  w.nextGroundAt=clock
  for _,job in ipairs(w.jobs) do
    job.configured=false
    job.lastSeen=-1e9
    if job.car then job.car._vluaPhysicsSleeping=false end
  end
  return true
end

function M.isCarrierVehicle(id)
  return workerByCarrier[tonumber(id)]~=nil or audioCarriers.contains(id)
end

-- New normal BeamNG spawns can refresh the engine's switchable-vehicle list.
-- Reassert this restriction on those events, without modifying the spawned
-- player's own vehicle or the gameplay traffic-switching setting.
function M.lockCarrierSelection()
  for _,w in ipairs(workers) do
    if w.carrierId then
      local vehicle=objectById(w.carrierId)
      if vehicle then vehicle.playerUsable=false end
    end
  end
end

-- Forensic profiler: read-only metadata; called only when a phase/recycle event fires.
-- No worker command, ownership change, or extra pose packet is requested.
function M.phaseJobInfo(carId)
  local job=jobByCar[carId]
  if not job then return {jobFound=false} end
  local w=job.worker
  return {jobFound=true,carrierId=w and w.carrierId,
    workerOrdinal=w and w.ordinal,
    workerConfigured=w and w.configured or false,
    workerLastSeenAge=w and w.lastSeen and w.lastSeen>=0 and math.max(0,clock-w.lastSeen) or nil,
    jobConfigured=job.configured==true,
    jobLastSeenAge=job.lastSeen and job.lastSeen>=0 and math.max(0,clock-job.lastSeen) or nil,
    jobTickHz=job.tickHz,jobDroppedTicks=job.droppedTicks,
    jobGroundMode=job.groundMode,jobPoseReports=job.poseReports,
    jobLastTicks=job.lastTicks}
end

-- Last successfully queued admission, not an acknowledgement from VE.
function M.getAdmission(carId)
  local job=jobByCar[carId]
  if job and job.configured and job.worker.configured and job.lastRateFar~=nil then
    return job.lastRateFar and 20 or 30,job.lastPhysicalEligible,job.lastSimplePath
  end
end

function M.getWorkerCount()
  return WORKER_COUNT
end

function M.start(cars, _workerCount, collisionOnly)
  clearWorkers()
  active = true
  clock = 0
  lifecycleClock=0
  lastError = nil
  groundPackets = 0
  groundCarsSent = 0
  groundQueries = 0
  groundCenterMisses = 0
  groundWheelMisses = 0
  groundPoseSkipped,groundPoseSampled,groundEarlyRefreshes,groundStillReuse=0,0,0,0
  sleepingGroundSkips=0
  groundSleepCandidates,groundSleepStale,groundSleepUnowned=0,0,0
  groundSleepPositionChanged,groundSleepValidated=0,0
  sleepGroundRowsSkipped,sleepGroundRowsSent=0,0
  posePackets = 0
  poseCarsReceived = 0
  vluaProfiles = {}
  physicsStageHistory={}
  physicsStageRecent={}
  collisionStats.tested=0;collisionStats.contacts=0;collisionStats.impulses=0;collisionStats.predicted=0
  atlasCollisionStatus={}
  spawnBase = playerPosition()

  if #(cars or {})==0 and not collisionOnly then return true end

  workers[1] = {
      ordinal=1,
      jobs={},
      collisionOnly=collisionOnly==true,
      carrierId=nil,
      configured=false,
      spawnedAt=0,
      configureAt=0,
      lastSeen=-1e9,
      posePackets=0,
      nextGroundAt=0,
  }
  local w=workers[1]
  for _,car in ipairs(cars or {}) do
    car._lastGroundQueryAt=nil;car._lastGroundResult=nil;car._lastGroundPose=nil
    car._lastWorldContactPose=nil;car._worldHadHits=nil;car._vluaPhysicsSleeping=false
    car._waterPacketAt=nil;car.externalClockOffset=nil
    local job = {
      carId=car.id,
      car=car,
      worker=w,
      configured=false,
      lastSeen=-1e9,
      poseReports=0,
      tickHz=0,
      lastTicks=0,
      droppedTicks=0,
      groundMode=0,
    }
    w.jobs[#w.jobs+1] = job
    jobByCar[car.id] = job
  end
  return true
end

function M.removeCar(id)
  id=tonumber(id)
  local job=id and jobByCar[id]
  if not job then return false,'Traffic job not registered' end
  local w=job.worker
  if w.configured then
    local veh=objectById(w.carrierId)
    -- A carrier deleted externally has no VLUA job to remove. The bridge's
    -- next update can respawn the worker from its remaining registered jobs.
    if veh then
      local ok,err=pcall(queueNativeCommand,veh,
        carrierCommand(string.format('c.removeTrafficJob(%d)',id)))
      if not ok then return false,tostring(err) end
    end
  end
  for i=#w.jobs,1,-1 do
    if w.jobs[i]==job then table.remove(w.jobs,i);break end
  end
  jobByCar[id]=nil
  w.collisionOnly=#w.jobs==0
  for i=#updateCarSequence,1,-1 do
    if updateCarSequence[i]==job.car then table.remove(updateCarSequence,i);break end
  end
  updateCarLookup[id]=nil
  w.nextGroundAt=clock;w.nextRateAt=clock
  return true
end

function M.destroy()
  active = false
  clearWorkers()
  spawnBase = nil
end

-- Event-driven transfer of manual authority to exactly one pooled job.
-- Avoid per-frame string IPC: queued only when the UI or a key changes.
-- V481 water is never sampled for ordinary ambient traffic. The GE fleet's
-- player-interaction window is the only admission signal. One packet refreshes
-- five water-height observations; VLua applies the shared solver locally.
-- Traffic car objects have numeric IDs from fleet/core.lua; jobByCar is keyed
-- directly by those IDs at worker admission. Retain nil-car checks at this API.
function M.armPlayerInteracted(car)
  local job=car and jobByCar[car.id]
  local w=job and job.worker
  if not w or not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  return pcall(queueNativeCommand,veh,carrierCommand(string.format(
    'c.forceTrafficPlayerInteracted(%d,%d)',car.id,car._populationEpoch or 0)))
end

-- Flat, self-contained grab snapshot. The carrier decodes the same mode widths.
local grabRows={}
function M.setGrabTargets(car,epoch,points,strength)
  local job=jobByCar[car.id]
  local w=job and job.worker
  if not w or not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  local n,tow=0,nil
  local fnum=finiteNumber
  for index,g in pairs(points) do
    local p=g.target
    local x,y,z=fnum(p.x),fnum(p.y),fnum(p.z)
    local row
    if g.articulatedForce then
      local f,j,t,sp=g.articulatedForce,g.articulatedImpulse,g.articulatedTorque,g.sphere
      local mode=(g.pair or g.nativeReaction) and 1 or (g.nativeReaction==false and 2 or 0)
      if mode==1 then tow=g.group.tow end
      row=string.format('%d,%.7g,%.7g,%.7g,3,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d',
        index,x,y,z,fnum(f.x),fnum(f.y),fnum(f.z),
        fnum(j and j.x),fnum(j and j.y),fnum(j and j.z),fnum(sp[1]),fnum(sp[2]),fnum(sp[3]),
        fnum(t and t.x),fnum(t and t.y),fnum(t and t.z),mode)
    elseif g.sharedForce then
      tow=g.group.tow
      local f,j=g.sharedForce,g.sharedImpulse
      row=string.format('%d,%.7g,%.7g,%.7g,2,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g',
        index,x,y,z,fnum(f.x),fnum(f.y),fnum(f.z),fnum(j and j.x),fnum(j and j.y),fnum(j and j.z))
    elseif g.nativeReaction then
      tow=g.group.tow
      local v=g.nativeVelocity
      row=string.format('%d,%.7g,%.7g,%.7g,1,%.7g,%.7g,%.7g',index,x,y,z,fnum(v.x),fnum(v.y),fnum(v.z))
    else
      row=string.format('%d,%.7g,%.7g,%.7g,%d',index,x,y,z,g.nativeReaction==false and 4 or 0)
    end
    if index<-1000 and not g.articulatedForce then
      local sp=g.sphere
      row=row..string.format(',%.7g,%.7g,%.7g',fnum(sp[1]),fnum(sp[2]),fnum(sp[3]))
    end
    n=n+1;grabRows[n]=row
  end
  local tuning=tow and string.format(',%.7g,%.7g',fnum(tow.power),fnum(tow.traction)) or ''
  local body=string.format('c.setTrafficGrabSnapshot(%d,%d,%.7g,{%s}%s)',car.id,epoch,fnum(strength),table.concat(grabRows,',',1,n),tuning)
  for i=1,n do grabRows[i]=nil end
  return pcall(queueNativeCommand,veh,carrierCommand(body))
end

function M.applyExplosionImpulse(car,dvx,dvy,dvz,dtx,dty,dtz)
  local job=jobByCar[car.id]
  local w=job and job.worker
  if not w or not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  return pcall(queueNativeCommand,veh,carrierCommand(string.format(
    'c.applyTrafficExplosionImpulse(%d,%s,%s,%s,%s,%s,%s)',
    car.id,fmt(dvx),fmt(dvy),fmt(dvz),fmt(dtx),fmt(dty),fmt(dtz))))
end

-- Permanent inspection override is explicit worker state, never a stringified
-- infinite timestamp. GE and VLua must agree on collision and water authority.
function M.setPermanentPlayerInteracted(car,enabled)
  local job=car and jobByCar[car.id]
  local w=job and job.worker
  if not w or not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  return pcall(queueNativeCommand,veh,carrierCommand(string.format(
    'c.setTrafficPermanentPlayerInteracted(%d,%d,%d)',
    car.id,car._populationEpoch or 0,enabled and 1 or 0)))
end

function M.updateInteractedWater(cars,now)
  if not active then return end
  for i=1,#cars do
    local car=cars[i]
    if ((car._playerInteracted and (car._playerInteractedUntil or 0)>now) or car.waterDisabled)
        and not car.dormant and not car.paused and car.state then
      local job=jobByCar[car.id]
      local w=job and job.worker
      if w and w.configured and (car._waterPacketAt or -1e9)+0.15<=now then
        local veh=objectById(w.carrierId)
        if veh then
          local surfaces=ambientWater.sample(car.state,car,terraEnvironment.waterWaveSurfaceAt)
          if surfaces then
            local cols={}
            for k=1,5 do cols[k]=fmt(surfaces[k] or -1e7) end
            local cmd=carrierCommand(string.format('c.setTrafficWaterJob(%d,%d,{%s})',
              car.id,car._populationEpoch or 0,table.concat(cols,',')))
            if pcall(queueNativeCommand,veh,cmd) then car._waterPacketAt=now end
          end
        end
      end
    end
  end
end

function M.setDisabled(car,value)
  local job=car and jobByCar[car.id]
  local w=job and job.worker
  if not w then return false end
  if not w.configured then return true end -- Batch configuration reads the current GE authority.
  local veh=objectById(w.carrierId)
  if not veh then return true end
  return pcall(queueNativeCommand,veh,carrierCommand(string.format(
    'c.setTrafficDisabledJob(%d,%d)',car.id,value and 1 or 0)))
end

function M.setManualControls(car,enabled,controls)
  local job=car and jobByCar[car.id]
  local w=job and job.worker
  if not w then return false end
  if not w.configured then return true end -- Batch configuration reads the current GE authority.
  local veh=objectById(w.carrierId)
  if not veh then return true end
  local c=controls or {}
  local cmd=carrierCommand(string.format('c.setTrafficManualJob(%d,%d,%s,%s,%s,%d)',
    car.id,enabled and 1 or 0,fmt(c.drive or 0),fmt(c.brake or 0),
    fmt(c.steer or 0),c.handbrake and 1 or 0))
  return pcall(queueNativeCommand,veh,cmd)
end

-- Pause/unpause is a single event-driven IPC message to the assigned worker.
function M.setPaused(car,paused)
  local job=car and jobByCar[car.id]
  local w=job and job.worker
  if not w or not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh or not car.state then return false end
  local s=car.state
  local cmd=carrierCommand(string.format(
    'c.setTrafficPausedJob(%d,%d,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)',car.id,paused and 1 or 0,
    fmt(s.pos.x),fmt(s.pos.y),fmt(s.pos.z),
    fmt(s.right.x),fmt(s.right.y),fmt(s.right.z),
    fmt(s.forward.x),fmt(s.forward.y),fmt(s.forward.z),
    fmt(s.up.x),fmt(s.up.y),fmt(s.up.z)))
  local ok=pcall(queueNativeCommand,veh,cmd)
  if ok and not paused then
    -- A resumed job needs fresh wheel-ground support immediately.
    if car.parkedStatus then
      car._vluaPhysicsSleeping=false
      car._lastGroundResult=nil;car._lastGroundQueryAt=-1e9
      job._lightGroundRow=nil
    end
    job._lastGroundSendAt=nil;job._externalNeighborsEmpty=nil
    w.nextGroundAt=clock
  end
  return ok
end

-- Event-driven in-place recycle. Never uses addTrafficJob or spawns a carrier.
function M.reposition(car,path,pos,f,index,epoch)
  local job=car and jobByCar[car.id]
  local w=job and job.worker
  if not w or not w.configured or not car.state or not path or (#path<3 and #path~=0) then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  local cruise=car.ai and car.ai.cruiseMps or 13.5
  local cmd=carrierCommand(string.format(
    'c.repositionTrafficJob(%d,%d,%s,%s,%s,%s,%s,%s,%s,%s,%d,%d)',
    car.id,epoch,encodePath(path),fmt(pos.x),fmt(pos.y),fmt(pos.z),
    fmt(f.x),fmt(f.y),fmt(f.z),fmt(cruise),index or 2,car.parkedStatus and 31 or 0))
  local ok=pcall(queueNativeCommand,veh,cmd)
  if ok then
    if car.parkedStatus then car._vluaPhysicsSleeping=false end
    w.nextGroundAt=clock;w.nextRateAt=clock
    job._lightGroundRow=nil;job.lastRateFar=nil
    car._lastGroundPose=nil
    car._lastGroundResult=nil;car._lastGroundQueryAt=-1e9
    car._lastWorldContactPose=nil;car._worldHadHits=nil
    job._lastGroundSendAt=nil;job._lightGroundRow=nil;job._externalNeighborsEmpty=nil
    job._groundSendSerial=0;job._worldSendSerial=0
  end
  return ok
end

function M.setRoute(carId, path,detourAttemptId)
  local job = jobByCar[tonumber(carId)]
  local w = job and job.worker
  if not job or not w or not w.configured then return false end
  local veh = objectById(w.carrierId)
  if not veh then return false end
  local cmd
  if detourAttemptId then
    cmd=carrierCommand(string.format('c.setTrafficRouteJob(%d,%s,%d)',
      job.carId,encodePath(path),math.max(1,math.floor(detourAttemptId))))
  else
    cmd=carrierCommand(string.format('c.setTrafficRouteJob(%d,%s)',job.carId,encodePath(path)))
  end
  return pcall(queueNativeCommand,veh,cmd)
end

-- Only issued after GELua actually attempts and rejects a detour, never as
-- continuous IPC. The worker owns clearing its pending request and retrying.
function M.detourFailed(carId,attemptId,reason,backoffSeconds)
  local job=jobByCar[tonumber(carId)]
  local w=job and job.worker
  if not w or not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  local safe=tostring(reason or 'detour_rejected'):sub(1,80)
  local cmd=carrierCommand(string.format('c.setTrafficDetourResultJob(%d,%d,%q,%.3f)',
    job.carId,math.max(1,math.floor(tonumber(attemptId) or 1)),safe,
    math.max(4,math.min(20,tonumber(backoffSeconds) or 6))))
  return pcall(queueNativeCommand,veh,cmd)
end

-- Lightweight jobs have no chassis contact list: 18 numeric fields can be
-- formatted in one pass. This replaces 18 separate fmt() calls, a temporary
-- fragment table, and a concat per car. VLUA receives precisely the same row.
local LIGHT_GROUND_FORMAT='{%d,'..string.rep('%.7g,',17)..'%.7g,%s}'
local function encodeLightGroundRow(id,x,y,z,nx,ny,nz,samples,bodySamples)
  local a,b,c,d=samples[1],samples[2],samples[3],samples[4]
  local body='{}'
  if bodySamples then
    local p,q,r,s=bodySamples[1],bodySamples[2],bodySamples[3],bodySamples[4]
    body=string.format('{{%.7g,%.7g,%.7g},{%.7g,%.7g,%.7g},{%.7g,%.7g,%.7g},{%.7g,%.7g,%.7g}}',
      packetFloat(p[1]),packetFloat(p[2]),packetFloat(p[3]),packetFloat(q[1]),packetFloat(q[2]),packetFloat(q[3]),
      packetFloat(r[1]),packetFloat(r[2]),packetFloat(r[3]),packetFloat(s[1]),packetFloat(s[2]),packetFloat(s[3]))
  end
  -- The original fixed-width packet reserves row[20] as a nested table.
  -- Keep all wheel/normal offsets intact for older worker logic.
  return string.format(LIGHT_GROUND_FORMAT,id,
    packetFloat(x),packetFloat(y),packetFloat(z),
    packetFloat(nx),packetFloat(ny),packetFloat(nz),
    packetFloat(a[1]),packetFloat(a[2]),packetFloat(a[3]),
    packetFloat(b[1]),packetFloat(b[2]),packetFloat(b[3]),
    packetFloat(c[1]),packetFloat(c[2]),packetFloat(c[3]),
    packetFloat(d[1]),packetFloat(d[2]),packetFloat(d[3]),body)
end

-- Wheel-ground support only. No chassis/world/pair collision probes or manifolds.
local function earlyGroundDue(car,job)
  if car.dormant or car.paused or car._vluaPhysicsSleeping then return false end
  local last=car._lastGroundPose
  if not last or not car.state then return false end
  if job._lastGroundSendAt and clock-job._lastGroundSendAt<GROUND_EARLY_MIN_PERIOD then return false end
  local p=car.state.pos
  local dx,dy,dz=p.x-last.x,p.y-last.y,p.z-last.z
  return dx*dx+dy*dy+dz*dz>GROUND_EARLY_GAP2
end

local function sendGroundBatch(w,early)
  if not w.configured then return false end
  if profilerEnabled then surfaceTrace.beginBatch() end
  local pt,pg=profiler.begin(true)
  local veh=objectById(w.carrierId)
  if not veh then
    if profilerEnabled then surfaceTrace.endBatch(0,0,0,0) end
    return false end
  local rows=w._groundRows or {}
  w._groundRows=rows
  for i=#rows,1,-1 do rows[i]=nil end
  rows[1]='{'
  local count=0
  local sleepyRows=0
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if car and car.state and not car.paused and not car.dormant and (not early or earlyGroundDue(car,job)) then
      -- Parked sleepers wait for fresh ground on wake. Other sleeping jobs
      -- retain their existing ground heartbeat for driver-controlled wake.
      if car._vluaPhysicsSleeping and (car.parkedStatus or (job._lastGroundSendAt
          and clock-job._lastGroundSendAt<SLEEP_GROUND_HEARTBEAT)) then
        sleepGroundRowsSkipped=sleepGroundRowsSkipped+1
      elseif not job._lastGroundSendAt or not car._lastGroundResult
          or clock-job._lastGroundSendAt>=GROUND_EARLY_MIN_PERIOD then
        local reuseAge=reusableGround(car)
        if reuseAge and job._lightGroundRow and job._lastGroundSendAt and
          clock-job._lastGroundSendAt<SLEEP_GROUND_HEARTBEAT then
          groundPoseSkipped=groundPoseSkipped+1
          if reuseAge>.30 and clock-car._lastGroundQueryAt>=.30 then groundStillReuse=groundStillReuse+1 end
          if profilerEnabled then surfaceTrace.finishCar(surfaceTrace.beginCar(car,'bridge'),car,true) end
        else
        local x,y,z,nx,ny,nz,samples,cached,bodySamples=sampleGroundPlane(car,reuseAge)
        if x and (not cached or not job._lightGroundRow or not job._lastGroundSendAt
            or clock-job._lastGroundSendAt>=SLEEP_GROUND_HEARTBEAT) then
          local cachedRow=cached and job._lightGroundRow
          local row=cachedRow or encodeLightGroundRow(job.carId,x,y,z,nx,ny,nz,samples,bodySamples)
          if cachedRow then lightGroundRowsReused=lightGroundRowsReused+1
          else lightGroundRowsEncoded=lightGroundRowsEncoded+1 end
          job._lightGroundRow=row
          job._groundSendSerial=(job._groundSendSerial or 0)+1
          local stamped=evidenceABI.stampPayload(row,car._populationEpoch or 0,
            job._groundSendSerial,math.max(0,clock-(car._lastGroundQueryAt or clock)))
          rows[#rows+1]=stamped..','
          count=count+1
          -- Mark when the queue succeeds, not when the row is assembled.
          local queued=w._groundSendJobs
          if not queued then queued={};w._groundSendJobs=queued end
          queued[count]=job
          if car._vluaPhysicsSleeping then sleepyRows=sleepyRows+1 end
        end
        end
      end
    end
  end
  rows[#rows+1]='}'
  if count==0 then
    if profilerEnabled then surfaceTrace.endBatch(0,0,0,0) end
    profiler.finish('bridge.groundBatch',pt,pg,0)
    return false end
  local et=profilerEnabled and surfaceTrace.now() or nil
  local cmd=carrierCommand('c.setTrafficGroundBatch('..table.concat(rows)..')')
  local encodeMs=et and (surfaceTrace.now()-et) or 0
  local qt=profiler.begin(false)
  local queueStart=profilerEnabled and surfaceTrace.now() or nil
  local ok=pcall(queueNativeCommand,veh,cmd)
  if profilerEnabled then surfaceTrace.endBatch(count,#cmd,encodeMs,surfaceTrace.now()-queueStart) end
  profiler.finish('bridge.groundQueue',qt,nil,count)
  if ok then
    groundPackets=groundPackets+1;groundCarsSent=groundCarsSent+count
    sleepGroundRowsSent=sleepGroundRowsSent+sleepyRows
    local sent=w._groundSendJobs
    for i=1,count do sent[i]._lastGroundSendAt=clock;sent[i]=nil end
  else
    local sent=w._groundSendJobs
    if sent then for i=1,count do sent[i]._lastGroundSendAt=nil;sent[i]=nil end end
  end
  profiler.finish('bridge.groundBatch',pt,pg,count)
  return ok
end


-- Static world contacts are sampled in GE Lua, where BeamNG static rays live.
-- Only converter-authored COL spheres enter this path. No scene-tree queries,
-- collision flag changes, or visual/StaticShape lifecycle work.
local function sendStaticWorldBatch(w)
  if not w.configured then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  local rows=w._worldRows or {};w._worldRows=rows
  rows[1]='{'
  local count=0
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if car and car.state and not car.paused and not car.dormant and car.vehicleDef and car.vehicleDef.collision then
      if not car._vluaPhysicsSleeping then
        local s=car.state
        local prev=car._lastWorldContactPose
        local tracing=worldCapture.matches('traffic',car.id)
        if tracing then worldCapture.record('GE','world_sample_pose',{
          pose=worldCapture.pose(s),carId=car.id,previousPose=prev and {prev.x,prev.y,prev.z} or nil,
          carrierId=w.carrierId}) end
        local mv,tv=s.moveSpeed,s.turnSpeed
        local col=car.vehicleDef.collision
        if not tracing and not car._worldHadHits and not col.rotorActive and
            mv.x==0 and mv.y==0 and mv.z==0 and tv.x==0 and tv.y==0 and tv.z==0 then
          car._lastWorldContactPose=staticWorldCOL.snapshotPose(s,prev)
        else
        local gpacket=car._lastGroundResult
        local ground=nil
        if gpacket and clock-(car._lastGroundQueryAt or -100) < .25 and
           gpacket[6] and gpacket[6]>=.18 then
          local gz=gpacket[3]
          local gx,gy=gpacket[1],gpacket[2]
          if not gz or gz < -1e10 then
            local sample=gpacket[7]
            if sample then
              for i=1,4 do
                if sample[i][3]>-1e10 then
                  gx,gy,gz=sample[i][1],sample[i][2],sample[i][5] or sample[i][3]
                  break
                end
              end
            end
          end
          if gz and gz>-1e10 then
            ground=car._worldGroundReference
            if not ground then ground={};car._worldGroundReference=ground end
            ground.x,ground.y,ground.z=gx,gy,gz
            ground.nx,ground.ny,ground.nz=gpacket[4],gpacket[5],gpacket[6]
          end
        end
        worldCollisionProfileSamples=worldCollisionProfileSamples+1
        local worldStageAt=profilerEnabled and worldCollisionProfileSamples%8==0
          and profiler.timestamp() or nil
        if not tracing and not car._worldContactBuffer then car._worldContactBuffer=staticWorldCOL.newContactBuffer() end
        local hits=staticWorldCOL.sample(s,car.vehicleDef.collision,prev,
          tracing and onTrafficWorldTrace,ground,not tracing and car._worldContactBuffer or nil)
        if worldStageAt then
          profiler.add('bridge.physicsWorld.staticCOL',profiler.timestamp()-worldStageAt,nil,1)
        end
        if tracing then worldCapture.record('GE','world_packet',{
          carId=car.id,contacts=hits,source='engine_static_rays',
          transmitted=#hits>0 or car._worldHadHits}) end
        car._lastWorldContactPose=staticWorldCOL.snapshotPose(s,prev)
        if #hits>0 or car._worldHadHits then
          car._worldHadHits=#hits>0
          job._worldSendSerial=(job._worldSendSerial or 0)+1
          local fragments=w._worldFragments or {};w._worldFragments=fragments
          for k=#fragments,1,-1 do fragments[k]=nil end
          fragments[1],fragments[2],fragments[3]='{',tostring(job.carId),',{'
          for i=1,#hits do
            local h=hits[i]
            fragments[#fragments+1]='{'
            for k=1,11 do
              if k>1 then fragments[#fragments+1]=',' end
              fragments[#fragments+1]=fmt(h[k])
            end
            fragments[#fragments+1]='},'
          end
          fragments[#fragments+1]='},'..(car._populationEpoch or 0)..','..job._worldSendSerial..'}'
          count=count+1
          rows[count+1]=table.concat(fragments)..','
        end
        end
      else
        car._lastWorldContactPose=nil
        car._worldHadHits=nil
      end
    end
  end
  for i=count+2,#rows do rows[i]=nil end
  if count==0 then return false end
  rows[count+2]='}'
  return pcall(queueNativeCommand,veh,
    carrierCommand('c.setTrafficStaticWorldBatch('..table.concat(rows,'',1,count+2)..')'))
end


-- World capture is limited to ONE car to avoid expensive VLUA or GE forensic fan-out.
function M.chooseWorldCaptureCar(requestedId,origin)
  if requestedId and requestedId>0 then
    local item=jobByCar[requestedId]
    if item and item.car and item.car.state then return requestedId end
    return nil
  end
  local candidate,best=nil,math.huge
  for id,job in pairs(jobByCar) do
    local c=job.car
    if c and c.state and c.vehicleDef and c.vehicleDef.collision and not c.dormant then
      local p=c.state.pos
      local dx,dy,dz=0,0,0
      if origin then dx,dy,dz=p.x-origin.x,p.y-origin.y,p.z-origin.z end
      local dist=dx*dx+dy*dy+dz*dz
      if dist<best then best=dist;candidate=id end
    end
  end
  return candidate
end
function M.setWorldCapture(carId,session,enabled)
  for _,w in ipairs(workers) do
    w._worldTraceSession=enabled and session
    if w.configured and w.carrierId then
      local v=objectById(w.carrierId)
      if v then queueNativeCommand(v,carrierCommand(string.format(
        'c.setTrafficWorldTrace(%d,%d,%s)',carId or 0,session or 0,enabled and 'true' or 'false'))) end
    end
  end
end

-- V089: calculate opposing-lane safety at most once per second for a
-- stationary car with an actual nearby blocker, or for an active pass.
-- All other jobs receive 0; workers never infer long-range clearance from
-- the ordinary closest-eight, 75 m neighborhood.
-- Phase/association deltas only. This shares the already configured
-- workers and prevents one Lua string IPC per car per tick.
local function sendSignalChanges(w)
  if not w.configured then return false end
  local rows=w._signalRows
  if not rows then rows={};w._signalRows=rows end
  local n=0
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if not car or not car.parkedStatus then
      local sig=car and car.signalControl
      local current=car and car.signal
      local id=sig and current and current.id
      local action=sig and sig.action
      -- The original signature tracked only signal ID and action; compare
      -- those numeric values directly instead of building a string each tick.
      if not job._signalSentInitialized or job._signalSentId~=id or job._signalSentAction~=action then
        n=n+1
        if sig then
          rows[n]=string.format('{%d,%d,%s,%s,%s,%s}',job.carId,
            sig.action,fmt(sig.x),fmt(sig.y),fmt(sig.dx),fmt(sig.dy))
        else
          rows[n]=string.format('{%d,0}',job.carId)
        end
      end
    end
  end
  for i=n+1,#rows do rows[i]=nil end
  if n==0 then return false end
  local veh=objectById(w.carrierId)
  if not veh then return false end
  -- Queue protection remains at the native BeamNG lifecycle boundary.
  local ok=pcall(queueNativeCommand,veh,carrierCommand('c.setTrafficSignalsBatch({'..table.concat(rows,',')..'})'))
  if ok then
    for _,job in ipairs(w.jobs) do
      local car=job.car
      if not car or not car.parkedStatus then
        local sig=car and car.signalControl
        local current=car and car.signal
        job._signalSentId=sig and current and current.id
        job._signalSentAction=sig and sig.action
        job._signalSentInitialized=true
      end
    end
  end
  return ok
end

-- All local players share one simulation. Rejection requires a complete reference set.
local admission={players={},views={},positions={},encoded={}}
local offscreenOverlap=require('envTraffic/bridge/offscreenOverlap')
local function sampleAdmission()
  local players,views=admission.players,admission.views
  driverFocus.collect(players)
  lod.collectCameras(views)
  local positions,encoded=admission.positions,admission.encoded
  local n=0
  if players.complete then
    for i=1,players.count do
      local p=players[i].pos
      n=n+3
      positions[n-2],positions[n-1],positions[n]=p.x,p.y,p.z
      encoded[n-2],encoded[n-1],encoded[n]=fmt(p.x),fmt(p.y),fmt(p.z)
    end
  end
  for i=n+1,#positions do positions[i],encoded[i]=nil,nil end
  admission.packet='{'..table.concat(encoded,',')..'}'
end
local function trafficAdmission(car,players,views)
  if car.manualControlled or not players.complete or players.count==0 or not views.complete then return false,true end
  local distance2=driverFocus.nearest(players,car.state.pos)
  if distance2<=225 or lod.visibleAny(views,car) then return false,true end
  return distance2>2500,false
end
local function sendRateChanges(w, retireOverlap, protectedId, focusId)
  local players,views=admission.players,admission.views
  if not w.configured then return end
  -- Classify once, retire before queuing collision re-admission, then publish surviving jobs.
  -- Only manual VLua jobs need live road identity; AI jobs already own it.
  local manualRoadRows=w._manualRoadRows or {};w._manualRoadRows=manualRoadRows
  local n=0
  local needsRates,hasOffscreen=false,false
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if car and car.state and not car.dormant then
      local cameraDist=lod.nearestDistanceSquared(views,car.state.pos)
      local far=not car.manualControlled and players.complete and players.count>0 and cameraDist~=nil and cameraDist>100*100
      local simple,physical=trafficAdmission(car,players,views)
      car.physicsFar,car._simplePathOnly,car._trafficPhysicalEligible=far,simple,physical
      if not physical and not car.parkedStatus then hasOffscreen=true end
      if job.lastRateFar~=far or job.lastSimplePath~=simple or job.lastPhysicalEligible~=physical then
        needsRates=true
      end
      if car.manualControlled and not car.paused then
        local path=roadDriver.narrowManualRoad(car)
        car._narrowManualPath=path
        n=n+1
        if path then
          local a,b=path[1],path[2]
          local p,q=a.roadPos,b.roadPos
          manualRoadRows[n]=string.format('{%d,%d,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%q,%q},',
            job.carId,car._populationEpoch or 0,p.x,p.y,p.z,a.radius,q.x,q.y,q.z,b.radius,a.roadNode,b.roadNode)
        else
          manualRoadRows[n]=string.format('{%d,%d},',job.carId,car._populationEpoch or 0)
        end
      end
    end
  end
  for i=n+1,#manualRoadRows do manualRoadRows[i]=nil end
  if retireOverlap and hasOffscreen then
    offscreenOverlap.scan(w,views,clock,lifecycleClock,protectedId,retireOverlap,admission.positions)
  else offscreenOverlap.clear(w) end
  if not needsRates and #w.jobs==0 then return end
  local rows=w._rateRows
  if not rows then rows={};w._rateRows=rows end
  rows[1]="{"
  local count=0
  if needsRates then for _,job in ipairs(w.jobs) do
    local car=job.car
    if car and car.state and not car.dormant then
      local far,simple,physical=car.physicsFar,car._simplePathOnly,car._trafficPhysicalEligible
      if job.lastRateFar==nil or job.lastRateFar~=far
          or job.lastSimplePath~=simple or job.lastPhysicalEligible~=physical then
        rows[count+2]=string.format("{%d,%d,%d,%d},",job.carId,
          far and 20 or 30,simple and 1 or 0,physical and 1 or 0)
        count=count+1
      end
    end
  end
  end
  rows[count+2]="}"
  for i=count+3,#rows do rows[i]=nil end
  local veh=objectById(w.carrierId)
  if not veh then return end
  local cmd=carrierCommand("c.setTrafficRatesBatch("..table.concat(rows)..","..admission.packet..","..(focusId or "nil")..",{"..table.concat(manualRoadRows).."})")
  local ok=pcall(queueNativeCommand,veh,cmd)
  if ok and count>0 then
    for _,job in ipairs(w.jobs) do
      if job.car and job.car.state and not job.car.dormant then
        job.lastRateFar=job.car.physicsFar
        job.lastSimplePath=job.car._simplePathOnly
        job.lastPhysicalEligible=job.car._trafficPhysicalEligible
      end
    end
  end
end

-- Fast traffic can outrun 10 Hz wheel footprints. Resample the existing
-- worker batch only if a car has moved significantly since its last query.
local function needsEarlyGround(w)
  if clock-(w.lastGroundAt or 0)<GROUND_EARLY_MIN_PERIOD then return false end
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if car and earlyGroundDue(car,job) then return true end
  end
  return false
end

function M.setAtlasVisualAlignmentEnabled(value)
  atlasVisualAlignmentEnabled=value==true
  for _,w in ipairs(workers) do w.nextAtlasVisualAt=0 end
  return atlasVisualAlignmentEnabled
end
function M.isAtlasVisualAlignmentEnabled() return atlasVisualAlignmentEnabled end
function M.setAtlasDetailedSurfaceEnabled(value)
  if value==M.atlasDetailedSurfaceEnabled then return value end
  M.atlasDetailedSurfaceEnabled=value
  local cmd=carrierCommand('c.setAtlasDetailedSurfaceEnabled('..tostring(value)..')')
  for _,w in ipairs(workers) do
    local veh=w.configured and objectById(w.carrierId)
    if veh then queueNativeCommand(veh,cmd) end
  end
  return value
end

function M.setAtlasComponentSurfacesEnabled(value)
  M.atlasComponentSurfacesEnabled=value==true
  for _,w in ipairs(workers) do w.nextAtlasVisualAt=0 end
  return M.atlasComponentSurfacesEnabled
end

-- Atlas-only near-player presentation samples. Physics jobs keep their own
-- COL geometry unchanged for terrain and traffic-to-traffic.
local function sendAtlasVisualAlignment(w,players)
  if not w.configured or not players or #players==0 or lifecycleClock<(w.nextAtlasVisualAt or 0) then return end
  local veh=objectById(w.carrierId)
  if not veh then return end
  local rows={}
  local enabled=M.atlasComponentSurfacesEnabled and M.atlasDetailedSurfaceEnabled
  local publish=enabled or w.atlasComponentPublished
  local atlasComponents=publish and require("envTraffic/bridge/atlasComponentPacket")
  local components,commits
  if publish then components,commits={},{} end
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if car and car.state then
      local pose,physical=car.renderPose,car.state
      if atlasVisualAlignmentEnabled and pose and not car.paused and not car.dormant and not car._offscreenFrozen then
        local x,y,z=physical.pos.x,physical.pos.y,physical.pos.z
        local near=false
        for _,player in ipairs(players) do
          local dx,dy,dz=x-player.x,y-player.y,z-player.z
          if dx*dx+dy*dy+dz*dz<ATLAS_VISUAL_RANGE2 then near=true;break end
        end
        if near then
          local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
          rows[#rows+1]=string.format('{%d,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s}',
            car.id,fmt(p.x),fmt(p.y),fmt(p.z),fmt(r.x),fmt(r.y),fmt(r.z),
            fmt(f.x),fmt(f.y),fmt(f.z),fmt(u.x),fmt(u.y),fmt(u.z))
        end
      end
      if publish then
        local control=car._ambientImpactControl
        local epoch=car._populationEpoch or 0
        local previous=job._atlasComponentEpoch==epoch and job._atlasComponentCache or nil
        local owner=enabled and control and control.fragmentOwner and not car.vehicleDef.tankRoadwheels and control.fragmentOwner or nil
        if owner or previous then
          local packet,next=atlasComponents.encode(owner,car.bodyVisualZOffset or 0,previous)
          if packet~='false' then
            components[#components+1]='{'..car.id..','..epoch..','..packet..'}'
            commits[#commits+1]={job,next,epoch}
          end
        end
      end
    end
  end
  if publish then
    for i,component in ipairs(components) do
      queueNativeCommand(veh,carrierCommand('c.setAtlasComponentBatch({'..component..'})'))
      local row=commits[i]
      row[1]._atlasComponentCache,row[1]._atlasComponentEpoch=row[2],row[3]
    end
    w.atlasComponentPublished=enabled
  end
  queueNativeCommand(veh,carrierCommand('c.setAtlasVisualAlignmentBatch('..(atlasVisualAlignmentEnabled and 'true' or 'false')..',{'..table.concat(rows,',')..'},'..(atlasSaSweepEnabled and 'true' or 'false')..','..fmt(atlasSaSweepMs)..','..fmt(atlasSaSweepScale)..','..fmt(atlasSaSweepCurve)..','..fmt(atlasSaSweepSquish)..')'))
  w.nextAtlasVisualAt=lifecycleClock+ATLAS_VISUAL_PERIOD
end

-- Called after standalone GELua has stepped, before the worker receives
-- its next traffic tick. The generation prevents stale collisions on respawn.
local function sendManualCollision(w,veh,manual,entityId)
  local byId=w.manualById
  local cache=byId[entityId]
  if not cache then cache={};byId[entityId]=cache end
  if not manual then
    if cache.generation then
      if pcall(queueNativeCommand,veh,carrierCommand('c.clearManualCollisionBodyId('..entityId..')')) then
        cache.generation=nil
        cache.collisionRevision=nil
      else return false end
    end
    return true
  end
  local gen=manual.generation
  local revision=manual.collisionRevision or 0
  if cache.generation~=gen then
    local d=manual.definition
    local collision=d.collision
    if not collision then
      if cache.generation and pcall(queueNativeCommand,veh,
        carrierCommand('c.clearManualCollisionBodyId('..entityId..')')) then
        cache.generation=nil
      end
      return -- no invented geometry
    end
    local data={vehicleDef=d}
    local geometry=encodeCollision(data,revision,entityId)
    if not geometry then return end
    local s=manual.state
    local com=s.centreOfMass
    local cmd=carrierCommand(string.format(
      'c.setManualCollisionBodyId('..entityId..',%d,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)',
      gen,geometry,fmt(d.halfWidth),fmt(d.halfHeight),fmt(d.frontExtent),fmt(d.rearExtent),
      fmt(s.mass),fmt(s.turnMass),fmt(com.x),fmt(com.y),fmt(com.z),
      fmt(s.elasticity or 0.1),manual.isHelicopter and 1 or 0,manual.dormant and 'true' or 'false',
      manual.projectile or 0))
    if not pcall(queueNativeCommand,veh,cmd) then return end
    cache.generation=gen
    cache.atlasComponents=nil;cache.nextComponentCheck=nil
    cache.collisionRevision=revision
    cache.next=0
    cache.sleeping=nil;cache.fragmentSleepPose=nil
    cache.dormant=manual.dormant==true
    -- Preserve the separate firing-vehicle exclusion.
    if manual.ownerEntityId then
      pcall(queueNativeCommand,veh,carrierCommand(string.format(
        'c.setManualCollisionIgnoreId(%d,%d)',entityId,manual.ownerEntityId)))
    end
  elseif cache.collisionRevision~=revision then
    -- Part detachment changes the collision shape, not the chassis identity.
    -- Update geometry inside the existing VLua worker, preserving its state.
    local data={vehicleDef=manual.definition}
    local geometry=encodeCollision(data,revision,entityId)
    if not geometry then return end
    local cmd=carrierCommand('c.setManualCollisionGeometryId('..entityId..','..geometry..')')
    if not pcall(queueNativeCommand,veh,cmd) then return end
    cache.collisionRevision=revision
    cache.atlasComponents=nil;cache.nextComponentCheck=nil
    cache.next=0;cache.fragmentSleepPose=nil
  end
  if manual.dormant then
    if not cache.dormant then
      if pcall(queueNativeCommand,veh,carrierCommand('c.setManualCollisionDormantId('..entityId..')')) then
        cache.dormant=true;cache.next=0;cache.fragmentSleepPose=nil
      end
    end
    return
  end
  if cache.dormant then cache.next=0 end
  local sleeping=manual.sleeping==true
  local componentPacket,nextComponents='false',cache.atlasComponents
  local componentOwner=M.atlasComponentSurfacesEnabled and M.atlasDetailedSurfaceEnabled and manual.atlasComponentOwner or nil
  if (componentOwner or cache.atlasComponents) and lifecycleClock>=(cache.nextComponentCheck or 0) then
    componentPacket,nextComponents=require("envTraffic/bridge/atlasComponentPacket").encode(componentOwner,manual.atlasComponentOffset,cache.atlasComponents)
    cache.nextComponentCheck=lifecycleClock+MANUAL_POSE_PERIOD
  end
  if componentPacket=='false' and lifecycleClock < (cache.next or 0) and sleeping==cache.sleeping then return end
  local fragmentSleep=manual.fragment and sleeping or false
  local cmd
  if fragmentSleep and cache.fragmentSleepPose then
    cmd=string.format("c.setManualCollisionSleepHeartbeatId(%d,%d,%d)",entityId,gen,manual.serial)
  else
  local s=manual.state
  local p,r,f,u,v,t=s.pos,s.right,s.forward,s.up,s.moveSpeed,s.turnSpeed
  local gp=manual.groundPoint
  local gn=manual.groundNormal
  -- A missing wheel-ground plane intentionally prevents anti-climb projection;
  -- actual 3D contacts still resolve correctly.
  local visual=atlasVisualAlignmentEnabled and manual.visualPose or s
  local vp,vr,vf,vu=visual.pos,visual.right,visual.forward,visual.up
  cmd=string.format(
    'c.setManualCollisionPoseId('..entityId..',%d,%d,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g)',
    manual.generation,manual.serial,
    finiteNumber(p.x),finiteNumber(p.y),finiteNumber(p.z),finiteNumber(r.x),finiteNumber(r.y),finiteNumber(r.z),
    finiteNumber(f.x),finiteNumber(f.y),finiteNumber(f.z),finiteNumber(u.x),finiteNumber(u.y),finiteNumber(u.z),
    finiteNumber(v.x),finiteNumber(v.y),finiteNumber(v.z),finiteNumber(t.x),finiteNumber(t.y),finiteNumber(t.z),
    manual.wheelSupport or 0,
    finiteNumber(gp and gp.x or p.x),finiteNumber(gp and gp.y or p.y),finiteNumber(gp and gp.z or p.z),
    finiteNumber(gn and gn.x or 0),finiteNumber(gn and gn.y or 0),finiteNumber(gn and gn.z or 0),
    finiteNumber(vp.x),finiteNumber(vp.y),finiteNumber(vp.z),finiteNumber(vr.x),finiteNumber(vr.y),finiteNumber(vr.z),
    finiteNumber(vf.x),finiteNumber(vf.y),finiteNumber(vf.z),finiteNumber(vu.x),finiteNumber(vu.y),finiteNumber(vu.z))
  -- Transmit wheel suspension state in the existing collision-pose message.
  -- This is not a terrain query and does not modify the source COL.
  local rotor=manual.rotorSpec
  local rotorExpr='false'
  if rotor and manual.rotorRPM>=.15 then
    local cfg=rotorSettings.getPower()
    rotorExpr=string.format('{%.7g,%.7g,%.7g,%.7g}',
      manual.rotorRPM,manual.rotorAngle,cfg.heliRotorTipGrid,cfg.heliRotorTipCubeSize)
  end
  cmd=cmd:sub(1,-2)..','..manualPairPoseExpr(manual)..','..rotorExpr..','..componentPacket..','..(fragmentSleep and 'true' or 'false')..')'
  end
  local commands,caches=w._manualPoseCommands,w._manualPoseCaches
  local n=#commands+1
  commands[n],caches[n]=cmd,cache
  cache.pendingSleeping=sleeping
  cache.pendingFragmentSleep=fragmentSleep
  cache.pendingAtlasComponents=nextComponents
end

local function flushManualPoses(w,veh)
  local commands,caches=w._manualPoseCommands,w._manualPoseCaches
  if #commands==0 then return end
  local count=#commands
  for first=1,count,64 do
    local last=math.min(first+63,count)
    local ok=pcall(queueNativeCommand,veh,carrierCommand(table.concat(commands,';',first,last)))
    for i=first,last do
      local cache=caches[i]
      if ok then
        cache.dormant=false
        cache.sleeping=cache.pendingSleeping
        cache.fragmentSleepPose=cache.pendingFragmentSleep
        cache.atlasComponents=cache.pendingAtlasComponents
        cache.next=lifecycleClock+(cache.sleeping and .12 or MANUAL_POSE_PERIOD)
      end
      commands[i],caches[i]=nil,nil
    end
  end
end

local function sendAtlasCollisionOne(w,player)
  if not w.configured then return end
  local veh=objectById(w.carrierId)
  if not veh then return end
  if not player then return end
  local entries=w.atlasCollisionBodies
  local entry=entries[player.id]
  if not entry then entry={};entries[player.id]=entry end
  local gen=player.generation
  if entry.generation~=gen then
    local parts={}
    for i=1,#player.shape do
      local b=player.shape[i]
      parts[#parts+1]=string.format('{%s,%s,%s,%s,%s,%s}',
        fmt(b[1]),fmt(b[2]),fmt(b[3]),fmt(b[4]),fmt(b[5]),fmt(b[6]))
    end
    queueNativeCommand(veh,carrierCommand(string.format('c.setAtlasCollisionBody(%d,%d,{%s},%s,%s,%s,%s,%s)',
      player.id,gen,table.concat(parts,','),fmt(player.mass),fmt(player.turnMassFactor or 12),
      fmt(player.propSpeed or 0),fmt(player.propUpSpeed or 0),fmt(player.propRestitution or 0))))
    local p=player.pushConfig
    queueNativeCommand(veh,carrierCommand(string.format('c.setAtlasContactResponse(%d,%d,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g)',
      player.id,gen,p.stiffness,p.damping,p.budget,p.depenShare,p.depenGain,p.depenSlop,p.depenMax,player.actualMass,p.supportScale,p.angularScale,p.heavyAssist,p.impactScale)))
    entry.generation=gen;entry.next=0;entry.triangleGeneration=nil;entry.triangleActive=nil
  end
  if lifecycleClock<(entry.next or 0) then return end
  queueNativeCommand(veh,carrierCommand(string.format(
    'c.setAtlasCollisionPose(%d,%d,%d,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d,%.7g,%.7g,%.7g,%.7g,%.7g)',
    player.id,gen,player.serial,
    finiteNumber(player.x),finiteNumber(player.y),finiteNumber(player.z),
    finiteNumber(player.rx),finiteNumber(player.ry),finiteNumber(player.rz),
    finiteNumber(player.fx),finiteNumber(player.fy),finiteNumber(player.fz),
    finiteNumber(player.ux),finiteNumber(player.uy),finiteNumber(player.uz),
    finiteNumber(player.vx),finiteNumber(player.vy),finiteNumber(player.vz),
    finiteNumber(player.tx),finiteNumber(player.ty),finiteNumber(player.tz),
    finiteNumber(player.predictionX or 0),finiteNumber(player.predictionY or 0),finiteNumber(player.predictionZ or 0),player.ghostMode and 1 or 0,finiteNumber(player.ghostMarginM or 0),
    finiteNumber(player.ghostHeightChangeM or 0),finiteNumber(player.ghostVerticalOffsetM or 0),finiteNumber(player.ghostGrowthScale or 0),finiteNumber(player.ghostStretchCurve or 0))))
  -- V317: opt-in native deforming triangle collision. Existing cold Atlas
  -- boxes stay present as the force-patch map and automatic fallback.
  local packet=liveTriangles.getCollisionPacket()
  local wanted=packet and packet.vehicleId==player.id and
    packet.generation==gen and packet.serial==player.serial
  if wanted then
    if entry.triangleGeneration~=gen then
      local tri=packet.topology
      local chunks={}
      for i=1,#tri do chunks[i]=tostring(tri[i]) end
      queueNativeCommand(veh,carrierCommand(string.format(
        'c.setAtlasLiveTriangleTopology(%d,%d,%d,{%s})',
        player.id,gen,packet.nodeCount,table.concat(chunks,','))))
      entry.triangleGeneration=gen
    end
    local nodes={}
    for i=1,#packet.points do
      local v=packet.points[i]
      nodes[i]='{'..fmt(v[1])..','..fmt(v[2])..','..fmt(v[3])..'}'
    end
    queueNativeCommand(veh,carrierCommand(string.format(
      'c.setAtlasLiveTriangleFrame(%d,%d,%d,{%s})',
      player.id,gen,player.serial,table.concat(nodes,','))))
    entry.triangleActive=true
  elseif not liveTriangles.isCollisionEnabled() and (entry.triangleActive or entry.triangleGeneration) then
    queueNativeCommand(veh,carrierCommand(string.format('c.clearAtlasLiveTriangles(%d)',player.id)))
    entry.triangleGeneration=nil;entry.triangleActive=nil
  end
  entry.next=lifecycleClock+1/30
end

local function sendAtlasCollision(w,vehicles)
  if not w.configured then return end
  local entries=w.atlasCollisionBodies or {}
  w.atlasCollisionBodies=entries
  local seen=w.atlasCollisionSeen
  if not seen then seen={};w.atlasCollisionSeen=seen end
  local epoch=(w.atlasCollisionSeenEpoch or 0)+1
  w.atlasCollisionSeenEpoch=epoch
  if vehicles then
    for i=1,#vehicles do
      local player=vehicles[i]
      seen[player.id]=epoch
      sendAtlasCollisionOne(w,player)
    end
  end
  for id in pairs(entries) do
    if seen[id]~=epoch then
      local veh=objectById(w.carrierId)
      if veh then queueNativeCommand(veh,carrierCommand(string.format('c.clearAtlasCollisionBody(%d)',id))) end
      entries[id]=nil
      seen[id]=nil
    end
  end
end

local function sendExternalNeighborBatch(w,atlasSamples,manualBodies,trafficBodyCount)
  if not w.configured or #w.jobs==0 then return end
  local veh=objectById(w.carrierId)
  if not veh then return end
  local proxies
  local fragments=w._neighborRows or {};w._neighborRows=fragments
  local targets=w._neighborTargets or {};w._neighborTargets=targets
  local scores=w._neighborScores or {};w._neighborScores=scores
  local encoded=w._neighborEncoded or {};w._neighborEncoded=encoded
  local changes=w._neighborChanges or {};w._neighborChanges=changes
  local wake=w._neighborWake or {};w._neighborWake=wake
  for k in pairs(fragments) do fragments[k]=nil end
  for k in pairs(encoded) do encoded[k]=nil end
  for k in pairs(changes) do changes[k]=nil end
  for k in pairs(wake) do wake[k]=nil end
  local parked=false
  for _,job in ipairs(w.jobs) do
    local car=job.car
    if job.configured and car and not car.dormant and car.state and car.state.pos then
      if not proxies then proxies=externalProxies.build(atlasSamples,manualBodies,trafficBodyCount) end
      if car.parkedStatus then
        parked=true
      else
        local p=car.state.pos
        local n=0
        for k=1,#proxies do
          local proxy=proxies[k]
          local dx,dy=proxy[2]-p.x,proxy[3]-p.y
          local d2=dx*dx+dy*dy
          if d2<80*80 and math.abs(proxy[4]-p.z)<30 then
            local at=n+1
            while at>1 and d2<scores[at-1] do
              if at<=12 then targets[at]=targets[at-1];scores[at]=scores[at-1] end
              at=at-1
            end
            if at<=12 then targets[at]=k;scores[at]=d2;n=math.min(12,n+1) end
          end
        end
        if n>0 then
          fragments[#fragments+1]='{'..car.id..',{'
          for j=1,n do
            local k=targets[j]
            local row=encoded[k]
            if not row then
              local v=proxies[k]
              local values=w._neighborValues or {};w._neighborValues=values
              for field=1,#v do values[field]=fmt(v[field]) end
              row='{'..table.concat(values,',',1,#v)..'},'
              encoded[k]=row
            end
            fragments[#fragments+1]=row
          end
          fragments[#fragments+1]='}},'
          changes[job]=false
        elseif job._externalNeighborsEmpty~=true then
          fragments[#fragments+1]='{'..car.id..',{}},'
          changes[job]=true
        end
      end
    end
  end
  if parked then
    for i=1,#proxies do
      local p=proxies[i]
      if p[11]~=0 or p[12]~=0 then
        wake[#wake+1]=string.format('{%s,%s,%s,%s,%s,%s}',fmt(p[2]),fmt(p[3]),fmt(p[4]),
          fmt(p[11]),fmt(p[12]),fmt(math.max(p[14],p[15],p[16])))
      end
    end
  end
  if #fragments==0 and #wake==0 then return end
  if pcall(queueNativeCommand,veh,carrierCommand('c.setTrafficNeighborsBatch({'..table.concat(fragments)..'},{'..table.concat(wake,',')..'})')) then
    for job,empty in pairs(changes) do job._externalNeighborsEmpty=empty end
  end
  for job in pairs(changes) do changes[job]=nil end
end

function M.onUpdate(dt, cars, realDt,playerCollision,allManualBodies,trafficBodyCount,geLuaVehicleCount,preparedBodies,retireOverlap,protectedId,manualTestId)
  local count=#allManualBodies
  local geluaActive=geLuaVehicleCount>0
  local manualCollisionNeeded=count>0 and (playerCollision or count>1)
  -- Keep the collision carrier ready throughout GELua-only sessions, before
  -- the first projectile or detached fragment needs collision processing.
  if (geluaActive or (manualCollisionNeeded and simulationSpeed==1))
      and (not active or #workers==0) then
    M.start({},nil,true)
  end
  if active and #workers>0 and #cars==0 and not geluaActive and not manualCollisionNeeded then
    M.destroy()
  end
  if not active then return end
  local pt,pg=profiler.begin(true)
  dt = math.max(0, tonumber(dt) or 0)
  clock = clock + dt
  lifecycleClock=lifecycleClock+math.max(0,tonumber(realDt) or dt)
  local admissionSampled

  -- Keep job references current after list edits.
  -- The worker/job registry is stable for most frames. Reuse lookup storage;
  -- deletions are cleared so a stale car cannot be reattached after respawn.
  local changed=#updateCarSequence~=#cars
  if not changed then
    for i,car in ipairs(cars) do
      if updateCarSequence[i]~=car then changed=true;break end
    end
  end
  if changed then
    local byId=updateCarLookup
    for id in pairs(byId) do byId[id]=nil end
    for i,car in ipairs(cars) do updateCarSequence[i]=car;byId[car.id]=car end
    for i=#cars+1,#updateCarSequence do updateCarSequence[i]=nil end
    for carId,job in pairs(jobByCar) do job.car=byId[carId] end
  end

  -- Recover physical workers that were externally deleted.
  for _, w in ipairs(workers) do
    if w.carrierId and not objectById(w.carrierId) then
      trafficReplay.detach(w.carrierId)
      workerByCarrier[w.carrierId] = nil
      w.carrierId = nil
      w.configured = false
      w.configureAt = 0
      w.spawnedAt = 0
      w.lastSeen = -1e9
      w.posePackets = 0
          w.nextGroundAt = clock
      w.nextRateAt=clock
      for _, job in ipairs(w.jobs) do
        job.configured=false
        job.lastSeen=-1e9
        if job.car then job.car._vluaPhysicsSleeping=false end
      end
    end
  end

  for _,w in ipairs(workers) do
    if not w.carrierId and not spawnWorker(w) then break end
  end

  for _, w in ipairs(workers) do
    if w.carrierId and not w.configured and lifecycleClock >= (w.configureAt or 0) then
      configureWorker(w)
    end
    -- A queue can accept commands before the controller is ready. Re-submit the
    -- whole pool if this carrier produces no batched poses after handoff.
    if w.configured and not w.collisionOnly and (w.posePackets or 0)==0 and lifecycleClock-(w.configuredRealAt or lifecycleClock)>1.25 then
      w.configured=false
      w.configureAt=lifecycleClock+0.15
      for _, job in ipairs(w.jobs) do job.configured=false end
    end
    if w.configured and worldCapture.active() then
      local kind,id,token=worldCapture.target()
      if kind=='traffic' and id and not w._worldTraceSession and jobByCar[id] then
        local v=objectById(w.carrierId)
        if v then queueNativeCommand(v,carrierCommand(string.format(
          'c.setTrafficWorldTrace(%d,%d,true)',id,token)))
          w._worldTraceSession=token end
      end
    end
    if w.configured and clock >= (w.nextRateAt or 0) then
      if not admissionSampled then
        sampleAdmission()
        admissionSampled=true
      end
      sendRateChanges(w,retireOverlap,protectedId,manualTestId)
      w.nextRateAt=clock+RATE_LOD_PERIOD
    end
    if w.configured and clock>=(w.nextSignalAt or 0) then
      sendSignalChanges(w)
      w.nextSignalAt=clock+0.20
    end
    if w.configured and w.pairPredictionRevision~=pairPredictionRevision then
      local veh=objectById(w.carrierId)
      if veh and pcall(queueNativeCommand,veh,pairPredictionCommand()) then
        w.pairPredictionRevision=pairPredictionRevision
      end
    end
    if w.configured then
      local ct,cg=profiler.begin(true)
      local byId=w.manualById
      local collisionVehicle=objectById(w.carrierId)
      if collisionVehicle then
      local epoch=w.manualEpoch+1
      w.manualEpoch=epoch
      for _,manual in ipairs(preparedBodies) do
        if manual.dormant then
          local id=manual.entityId
          local cached=byId[id]
          if not cached or cached.generation~=manual.generation or not cached.dormant then
            sendManualCollision(w,collisionVehicle,manual,id)
            cached=byId[id]
          end
          cached.seenEpoch=epoch
        end
      end
      for _,manual in ipairs(allManualBodies) do
        local id=manual.entityId
        local cached=byId[id]
        if cached and cached.seenEpoch==epoch then error('duplicate GELua collision ID: '..id) end
        sendManualCollision(w,collisionVehicle,manual,id)
        byId[id].seenEpoch=epoch
      end
      for id,cached in pairs(byId) do
        if cached.seenEpoch~=epoch then
          if sendManualCollision(w,collisionVehicle,nil,id) then byId[id]=nil end
        end
      end
      flushManualPoses(w,collisionVehicle)
      end
      profiler.finish('bridge.manualCollision',ct,cg,count)
      local at,ag=profiler.begin(true)
      sendAtlasVisualAlignment(w,playerCollision)
      sendAtlasCollision(w,playerCollision)
      profiler.finish('bridge.atlasPublication',at,ag,#(playerCollision or {}))
      if clock >= (w.nextExternalNeighborsAt or 0) then
        local nt,ng=profiler.begin(true)
        sendExternalNeighborBatch(w,playerCollision,allManualBodies,trafficBodyCount)
        profiler.finish('bridge.externalNeighbors',nt,ng,#w.jobs)
        w.nextExternalNeighborsAt=clock+EXTERNAL_NEIGHBOR_PERIOD
      end
    end
    if w.configured then
      local regular=clock >= (w.nextGroundAt or 0)
      local early=not regular and needsEarlyGround(w)
      if regular or early then
        sendGroundBatch(w,early)
        w.lastGroundAt=clock
        if early then groundEarlyRefreshes=groundEarlyRefreshes+1
        else w.nextGroundAt=clock+GROUND_PERIOD end
      end
      if clock >= (w.nextWorldAt or 0) then
        local wt,wg=profiler.begin(true)
        sendStaticWorldBatch(w)
        profiler.finish('bridge.staticWorldBatch',wt,wg,#w.jobs)
        w.nextWorldAt=clock+WORLD_PERIOD
      end
    end
  end
  profiler.finish("bridge.onUpdate",pt,pg,#(cars or {}))
end

function M.ownsDamageJob(carrierId,carId)
  local job=jobByCar[tonumber(carId)]
  return job~=nil and job.worker~=nil and job.worker.carrierId==tonumber(carrierId)
    and job.configured==true
end
function M.reportPose(carrierId, carId, ticks, dropped, groundMode, physicsSleeping,populationEpoch)
  carrierId = tonumber(carrierId)
  carId = tonumber(carId)
  local job = carId and jobByCar[carId]
  local w = job and job.worker
  local car=job and job.car
  if not car then return nil end
  if (populationEpoch or 0)~=(car._populationEpoch or 0) then return nil,car,'population-epoch-mismatch' end
  if not w or not carrierId or w.carrierId~=carrierId then return nil,car,'bridge-not-owner' end
  ticks = tonumber(ticks) or 0
  local dt = clock - (job.lastSeen or -1e9)
  local wallDt=lifecycleClock-(job.lastSeenReal or -1e9)
  local wasSleeping=job.car and job.car._vluaPhysicsSleeping==true
  if not (wasSleeping and job.car.parkedStatus) and job.poseReports > 0 and dt > 0.02 and dt < 2 then
    job.tickHz = math.max(0, (ticks - (job.lastTicks or 0)) / dt)
  end
  if not (wasSleeping and job.car.parkedStatus) and job.poseReports > 0 and wallDt > 0.005 and wallDt < 2 then
    job.tickHzReal=math.max(0,(ticks-(job.lastTicks or 0))/wallDt)
    -- Smooth the *physical* work rate (steps per real second), not the
    -- GELua logical clock. Avoid calling manager pacing "observed" speed.
    local prior=job.tickHzRealSmoothed
    job.tickHzRealSmoothed=prior and (prior*0.60+job.tickHzReal*0.40) or job.tickHzReal
  end
  job.lastSeenReal=lifecycleClock
  job.lastTicks = ticks
  job.droppedTicks = tonumber(dropped) or 0
  local newGroundMode=tonumber(groundMode) or 0
  if profilerEnabled and job.poseReports>0 and job.groundMode~=newGroundMode then
    job._groundModeChanges=(job._groundModeChanges or 0)+1
  end
  job.groundMode=newGroundMode
  local sleeping=tonumber(physicsSleeping)==1
  if job.car then job.car._vluaPhysicsSleeping=sleeping end
  if sleeping then job.tickHz=0 end
  if wasSleeping and not sleeping then
    -- First resume must revalidate the actual wheel/road support.
    w.nextGroundAt=clock
    if job.car then
      job.car._lastGroundResult=nil
      job.car._lastGroundQueryAt=-1e9
    end
    job._lightGroundRow=nil
  end
  job.lastSeen = clock
  job.poseReports = (job.poseReports or 0) + 1
  w.lastSeen = clock
  if startup.active then startup.pose(carId) end
  return car
end

function M.reportCollisionStats(carrierId,tested,contacts,impulses,predicted)
  if not workerByCarrier[tonumber(carrierId)] then return false end
  collisionStats.tested=tonumber(tested) or 0
  collisionStats.contacts=tonumber(contacts) or 0
  collisionStats.impulses=tonumber(impulses) or 0
  collisionStats.predicted=tonumber(predicted) or 0
  return true
end

function M.reportPoseBatch(carrierId, count)
  local w = workerByCarrier[tonumber(carrierId)]
  if not w then return false end
  w.lastSeen = clock
  w.posePackets = (w.posePackets or 0) + 1
  posePackets = posePackets + 1
  poseCarsReceived = poseCarsReceived + math.max(0, tonumber(count) or 0)
  return true
end

-- Event-only per-worker rate change, including existing workers and future
-- carrier creation. Keep all profiler clocks on real elapsed time.
local cachedAchievedScale=1
-- Configuration is event-only. All existing workers receive the same override,
-- future workers receive it before admitting their first traffic jobs.
function M.syncBodySlidingTuning()
  local literal=require('envTraffic/physics/bodySlidingSettings').workerLiteral()
  for _,w in pairs(workerByCarrier) do
    local veh=objectById(w.carrierId)
    if veh and w.configured then
      veh:queueLuaCommand(carrierCommand('c.setTrafficBodySlidingTuning('..literal..')'))
    end
  end
end

function M.syncHandlingTuning()
  local cmd=carrierCommand('c.setTrafficHandlingTuning('..handlingTuning.workerLiteral()..')')
  local allOK=true
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh then
        local ok=pcall(queueNativeCommand,veh,cmd)
        if not ok then allOK=false end
      end
    end
  end
  return allOK
end
function M.setSimulationSpeed(value)
  simulationSpeed=math.max(1,math.min(20,math.floor((tonumber(value) or 1)+0.5)))
  cachedAchievedScale=math.min(simulationSpeed,cachedAchievedScale)
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh then pcall(queueNativeCommand,veh,carrierCommand(string.format(
        'c.setTrafficSimulationSpeed(%d)',simulationSpeed))) end
    end
  end
  return simulationSpeed
end
function M.getSimulationSpeed() return simulationSpeed end
-- GELua's management clock follows measured completed worker steps,
-- never the multiplier that was merely requested by the user.
function M.getAchievedSimulationSpeed()
  if simulationSpeed<=1 then return 1 end
  local sum,count=0,0
  for _,w in ipairs(workers) do
    for _,job in ipairs(w.jobs) do
      if job.configured and job.poseReports and job.poseReports>1 and
          lifecycleClock-(job.lastSeenReal or -1e9)<=1.0 and
          job.car and not job.car._vluaPhysicsSleeping and
          (job.tickHzRealSmoothed or 0)>0 then
        local base=job.car.physicsFar and 20 or 30
        sum=sum+job.tickHzRealSmoothed/base
        count=count+1
      end
    end
  end
  if count>0 then
    local measured=math.max(1,math.min(simulationSpeed,sum/count))
    cachedAchievedScale=cachedAchievedScale*0.5+measured*0.5
  else
    cachedAchievedScale=math.min(simulationSpeed,cachedAchievedScale)
  end
  return cachedAchievedScale
end

-- Event-only VLUA setting. Never changes solver/update cadence or pose IPC.
function M.setDecisionTimingPercent(value)
  local n=math.floor(tonumber(value) or 100)
  decisionTimingPercent=math.max(25,math.min(100,n))
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh then
        pcall(queueNativeCommand,veh,carrierCommand(string.format(
          "c.setTrafficDecisionTimingPercent(%d)",decisionTimingPercent)))
      end
    end
  end
  return decisionTimingPercent
end
function M.getDecisionTimingPercent() return decisionTimingPercent end

function M.getStallWatchEnabled() return stallWatchEnabled end
function M.setStallWatchEnabled(value)
  if stallWatchEnabled==value then return value end
  stallWatchEnabled=value
  local cmd=carrierCommand(value and 'c.setTrafficStallWatch(true)' or 'c.setTrafficStallWatch(false)')
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh then
        local ok,err=pcall(queueNativeCommand,veh,cmd)
        if not ok then log('W',TAG,'Traffic stall watch command failed: '..tostring(err)) end
      end
    end
  end
  return value
end

function M.setProfilerEnabled(value)
  profilerEnabled=(not not value)
  surfaceTrace.setEnabled(profilerEnabled)
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh then pcall(function() veh:queueLuaCommand(carrierCommand(string.format("c.setTrafficProfiler(%d,%d)",profilerEnabled and 1 or 0,profilerStride))) end) end
    end
  end
  return profilerEnabled
end

function M.setProfilerStride(value)
  profilerStride=clamp(math.floor(tonumber(value) or 5),1,30)
  M.setProfilerEnabled(profilerEnabled)
  return profilerStride
end

function M.resetProfiler()
  surfaceTrace.reset()
  for _,w in ipairs(workers) do
    for _,job in ipairs(w.jobs) do job._groundModeChanges=0 end
  end
  vluaProfiles={}
  vluaProfileHistory={}
  chassisProfileHistory={}
  physicsStageHistory={}
  physicsStageRecent={}
  vluaSpikeEvents={};vluaSpikeReports=0;vluaSpikeOverThreshold=0;vluaSpikePeakMs=0
  pipelineEvents={};pipelineReports=0
  chassisRecent={}
  for _,w in ipairs(workers) do
    if w.configured then
      local veh=objectById(w.carrierId)
      if veh then pcall(function() veh:queueLuaCommand(carrierCommand("c.resetTrafficProfiler()")) end) end
    end
  end
end

-- SR20: stage timings, one profiler-only numeric report per VLUA worker-second.
function M.reportPipelineTrace(carrierId,rows)
  local id=tonumber(carrierId)
  if not profilerEnabled or not (id and workerByCarrier[id]) or type(rows)~='table' then return false end
  pipelineReports=pipelineReports+1
  for i=1,math.min(10,#rows) do
    local r=rows[i]
    if type(r)=='table' and #r==11 then
      local stage=tonumber(r[1]) or 0
      local e={carrierId=id,kind=pipelineStageNames[stage] or 'unknown',
        workerTime=tonumber(r[2]) or 0,totalMs=tonumber(r[3]) or 0,
        selectionMs=tonumber(r[4]) or 0,snapshotMs=tonumber(r[5]) or 0,
        neighborMs=tonumber(r[6]) or 0,serializationMs=tonumber(r[7]) or 0,
        encodeMs=tonumber(r[8]) or 0,queueMs=tonumber(r[9]) or 0,
        sourceBytes=tonumber(r[10]) or 0,rows=tonumber(r[11]) or 0,
        receivedAt=clock}
      pipelineEvents[#pipelineEvents+1]=e
      if #pipelineEvents>PIPELINE_CAP then table.remove(pipelineEvents,1) end
    end
  end
  return true
end

-- SR19 spike payload: 6 slowest controller updates per worker-second.
-- Numeric rows only; no per-frame allocations/IPC on GELua.
local spikeNames={'updateGFX','groundInput','neighborInput'}
function M.reportSpikeTrace(carrierId,above,peak,rows)
  local id=tonumber(carrierId)
  local w=id and workerByCarrier[id]
  if not profilerEnabled or not w or type(rows)~='table' then return false end
  vluaSpikeReports=vluaSpikeReports+1
  vluaSpikeOverThreshold=vluaSpikeOverThreshold+(tonumber(above) or 0)
  vluaSpikePeakMs=math.max(vluaSpikePeakMs,tonumber(peak) or 0)
  for i=1,math.min(6,#rows) do
    local r=rows[i]
    if type(r)=='table' and #r==26 then
      local e={carrierId=id,receivedAt=clock,kind=spikeNames[tonumber(r[1])] or 'unknown',
        workerTime=tonumber(r[2]) or 0,totalMs=tonumber(r[3]) or 0,
        poolMs=tonumber(r[4]) or 0,poseMs=tonumber(r[5]) or 0,
        otherMs=tonumber(r[6]) or 0,neighborScanMs=tonumber(r[7]) or 0,
        worstCarId=tonumber(r[8]) or -1,worstCarMs=tonumber(r[9]) or 0,
        poolTicks=tonumber(r[10]) or 0,carsAdvanced=tonumber(r[11]) or 0,
        catchupTicks=tonumber(r[12]) or 0,droppedTicks=tonumber(r[13]) or 0,
        chassisCandidates=tonumber(r[14]) or 0,chassisContacts=tonumber(r[15]) or 0,
        sleepWakes=tonumber(r[16]) or 0,poseBytes=tonumber(r[17]) or 0,
        detailedPoolSample=(tonumber(r[18]) or 0)>0,
        sampledAiMs=tonumber(r[19]) or 0,sampledPhysicsMs=tonumber(r[20]) or 0,
        sampledWheelContactsMs=tonumber(r[21]) or 0,sampledFloorMs=tonumber(r[22]) or 0,
        sampledLoadSaveMs=tonumber(r[23]) or 0,chassisMs=tonumber(r[24]) or 0,
        neighborComparisons=tonumber(r[25]) or 0,neighborCalls=tonumber(r[26]) or 0}
      vluaSpikeEvents[#vluaSpikeEvents+1]=e
      if #vluaSpikeEvents>SPIKE_HISTORY_CAP then table.remove(vluaSpikeEvents,1) end
    end
  end
  return true
end

-- V291 batched physics hot-path timings. Values measured in VLua on 1/N
-- sampled vehicle ticks and sent once per worker-second. No per-car IPC.
local PHYSICS_STAGE_FIELDS={'controls','gravity','air','suspension','tires',
  'groundPacket','world','groundPre','integrate','postWheel','postCOL',
  'stabilization','preCOLContacts','postCOLContacts','groundMissing',
  'colPoints','colNoGround','colOverlaps','colProjected'}
function M.reportPhysicsStages(carrierId,windowSeconds,stride,sampledCars,...)
  carrierId=tonumber(carrierId)
  if not profilerEnabled or not carrierId or not workerByCarrier[carrierId] then return false end
  local values={...}
  if #values~=#PHYSICS_STAGE_FIELDS then return false end
  local row={at=clock,carrierId=carrierId,windowSeconds=tonumber(windowSeconds) or 0,
    stride=tonumber(stride) or 1,sampledCars=tonumber(sampledCars) or 0,
    jobs=#workerByCarrier[carrierId].jobs}
  for i=1,#PHYSICS_STAGE_FIELDS do row[PHYSICS_STAGE_FIELDS[i]]=tonumber(values[i]) or 0 end
  physicsStageRecent[carrierId]=row
  captureAppend(physicsStageHistory,row)
  return true
end

function M.reportProfile(carrierId,windowSeconds,stride,sampledPoolTicks,sampledCars,poolMs,poolMaxMs,loadSaveMs,aiMs,contactsMs,physicsMs,floorMs,reportMs,groundInputMs,neighborInputMs,heapKB,poseSourceBytes,aiSkipped,aiEvaluated,idlePhysicsSkipped,idleRejectedAuthority,idleRejectedContacts,
  idleRejectedGround,idleRejectedSupport,idleRejectedDriver,idleRejectedMotion,idleRejectedSupportChange,idleSettling,
  deepSleepTicks,deepSleepEntries,deepSleepWakes,deepSleepAiChecks,
  deepSleepSeconds,deepSleepReached1s,deepSleepReached5s,deepSleepReached10s,
  deepSleepReached30s,deepSleepWakeThrottle,deepSleepWakeApproach,deepSleepWakeImpulse,
  deepSleepWakeManual,deepSleepWakeContact,deepSleepWakeAuthority,deepSleepWakeOther,
  deepSleepOldGateBypassed,aiNeighborMs,aiDriverMs)
  carrierId=tonumber(carrierId)
  local w=carrierId and workerByCarrier[carrierId]
  if not w then return false end
  vluaProfiles[carrierId]={
    at=clock,windowSeconds=tonumber(windowSeconds) or 0,stride=tonumber(stride) or profilerStride,
    sampledPoolTicks=tonumber(sampledPoolTicks) or 0,sampledCars=tonumber(sampledCars) or 0,
    poolMs=tonumber(poolMs) or 0,poolMaxMs=tonumber(poolMaxMs) or 0,loadSaveMs=tonumber(loadSaveMs) or 0,
    aiMs=tonumber(aiMs) or 0,contactsMs=tonumber(contactsMs) or 0,physicsMs=tonumber(physicsMs) or 0,
    floorMs=tonumber(floorMs) or 0,reportMs=tonumber(reportMs) or 0,groundInputMs=tonumber(groundInputMs) or 0,
    neighborInputMs=tonumber(neighborInputMs) or 0,heapKB=tonumber(heapKB) or 0,
    poseSourceBytes=tonumber(poseSourceBytes) or 0,
    aiSkipped=tonumber(aiSkipped) or 0,aiEvaluated=tonumber(aiEvaluated) or 0,
    idlePhysicsSkipped=tonumber(idlePhysicsSkipped) or 0,
    idleRejectedAuthority=tonumber(idleRejectedAuthority) or 0,
    idleRejectedContacts=tonumber(idleRejectedContacts) or 0,
    idleRejectedGround=tonumber(idleRejectedGround) or 0,
    idleRejectedSupport=tonumber(idleRejectedSupport) or 0,
    idleRejectedDriver=tonumber(idleRejectedDriver) or 0,
    idleRejectedMotion=tonumber(idleRejectedMotion) or 0,
    idleRejectedSupportChange=tonumber(idleRejectedSupportChange) or 0,
    idleSettling=tonumber(idleSettling) or 0,
    deepSleepTicks=tonumber(deepSleepTicks) or 0,
    deepSleepEntries=tonumber(deepSleepEntries) or 0,
    deepSleepWakes=tonumber(deepSleepWakes) or 0,
    deepSleepAiChecks=tonumber(deepSleepAiChecks) or 0,
    deepSleepSeconds=tonumber(deepSleepSeconds) or 0,
    deepSleepReached1s=tonumber(deepSleepReached1s) or 0,
    deepSleepReached5s=tonumber(deepSleepReached5s) or 0,
    deepSleepReached10s=tonumber(deepSleepReached10s) or 0,
    deepSleepReached30s=tonumber(deepSleepReached30s) or 0,
    deepSleepWakeThrottle=tonumber(deepSleepWakeThrottle) or 0,
    deepSleepWakeApproach=tonumber(deepSleepWakeApproach) or 0,
    deepSleepWakeImpulse=tonumber(deepSleepWakeImpulse) or 0,
    deepSleepWakeManual=tonumber(deepSleepWakeManual) or 0,
    deepSleepWakeContact=tonumber(deepSleepWakeContact) or 0,
    deepSleepWakeAuthority=tonumber(deepSleepWakeAuthority) or 0,
    deepSleepWakeOther=tonumber(deepSleepWakeOther) or 0,
    deepSleepOldGateBypassed=tonumber(deepSleepOldGateBypassed) or 0,
    aiNeighborMs=tonumber(aiNeighborMs) or 0,
    aiDriverMs=tonumber(aiDriverMs) or 0,
    jobs=#w.jobs,ordinal=w.ordinal,
  }
  if profilerEnabled then
    local p=vluaProfiles[carrierId]
    captureAppend(vluaProfileHistory,{t=clock,carrierId=carrierId,windowSeconds=p.windowSeconds,
      stride=p.stride,jobs=p.jobs,sampledPoolTicks=p.sampledPoolTicks,sampledCars=p.sampledCars,
      poolMs=p.poolMs,poolMaxMs=p.poolMaxMs,loadSaveMs=p.loadSaveMs,aiMs=p.aiMs,
      wheelContactsMs=p.contactsMs,physicsMs=p.physicsMs,floorMs=p.floorMs,
      reportMs=p.reportMs,groundInputMs=p.groundInputMs,neighborInputMs=p.neighborInputMs,
      heapKB=p.heapKB,poseSourceBytes=p.poseSourceBytes,
      aiSkipped=p.aiSkipped,aiEvaluated=p.aiEvaluated,
      aiNeighborMs=p.aiNeighborMs,aiDriverMs=p.aiDriverMs,
      idlePhysicsSkipped=p.idlePhysicsSkipped,deepSleepTicks=p.deepSleepTicks})
  end
  return true
end

-- Received once per worker per second; no per-contact IPC.
function M.reportChassisProfile(carrierId,windowSeconds,stride,sampledPoolTicks,...)
  carrierId=tonumber(carrierId)
  if not carrierId or not workerByCarrier[carrierId] or not profilerEnabled then return false end
  local v={...}
  if #v~=#chassisFields then return false end
  local row={t=clock,carrierId=carrierId,windowSeconds=tonumber(windowSeconds) or 0,
    stride=tonumber(stride) or 1,sampledPoolTicks=tonumber(sampledPoolTicks) or 0,
    jobs=#workerByCarrier[carrierId].jobs}
  for i=1,#chassisFields do row[chassisFields[i]]=tonumber(v[i]) or 0 end
  chassisRecent[carrierId]=row
  captureAppend(chassisProfileHistory,row)
  return true
end

function M.getProfilerCapture()
  local totals={}
  local duration=0
  for i=1,#chassisProfileHistory do
    local r=chassisProfileHistory[i]
    duration=duration+(r.windowSeconds or 0)
    for k=1,#chassisFields do
      local name=chassisFields[k]
      local v=r[name] or 0
      if name=='chCarsPeak' or name=='chTouchCarsPeak' or name=='chDepthPeak' or
          name=='chSpeedPeak' or name=='chShiftPeak' or name=='chHitsPeak' or name=='chPairsPeak' then
        totals[name]=math.max(totals[name] or 0,v)
      else
        totals[name]=(totals[name] or 0)+v
      end
    end
  end
  local sampledMs=0
  local sumPhysicsMs=0
  local sumAiMs=0
  local sumWheelMs=0
  for i=1,#vluaProfileHistory do
    local r=vluaProfileHistory[i]
    sampledMs=sampledMs+(r.poolMs or 0)*(r.stride or 1)
    sumPhysicsMs=sumPhysicsMs+(r.physicsMs or 0)*(r.stride or 1)
    sumAiMs=sumAiMs+(r.aiMs or 0)*(r.stride or 1)
    sumWheelMs=sumWheelMs+(r.wheelContactsMs or 0)*(r.stride or 1)
  end
  local chMs=0
  for _,k in ipairs({'chCollect','chSort','chSweep'}) do
    for i=1,#chassisProfileHistory do
      local r=chassisProfileHistory[i]
      chMs=chMs+(r[k] or 0)*(r.stride or 1)
    end
  end
  local exportedSpikeEvents={}
  for i=1,#vluaSpikeEvents do exportedSpikeEvents[i]=vluaSpikeEvents[i] end
  local surfaceReport=surfaceTrace.export()
  for i=1,#surfaceReport.byCar do
    local row=surfaceReport.byCar[i]
    local job=jobByCar[row.id]
    if job then
      row.vluaGroundMode=job.groundMode
      row.vluaGroundModeTransitions=job._groundModeChanges or 0
      row.vluaPhysicsSleeping=job.car and job.car._vluaPhysicsSleeping==true or false
    end
  end
  return {surfaceSupportForensics=surfaceReport,
    physicsStageForensics={version=1,workerWindows=physicsStageHistory,
      fields=PHYSICS_STAGE_FIELDS,historyCapacity=CAPTURE_HISTORY,
      note='V291 sampled VLUA physics stages (milliseconds), one bounded packet per worker second. GroundPacket includes pre-integration wheel+authored-COL work; world times world-plane solving; groundPre times the final authored COL guard on both paths; GE manual stages are in the GE profiler. PostWheel/postCOL are post-step constraint stages. Times nested in existing physics/floor costs, DO NOT add to pool totals. Multiply sampled sums by stride for estimates. No profiler-off measurements.'},
    vluaPipelineTrace={version=1,workerReports=pipelineReports,eventCapacity=PIPELINE_CAP,
      events=pipelineEvents,
      note='SR20 profiler-only pose IPC timing. poseSource includes numeric row creation, Lua-source formatting and queueing. GELua runtime table construction and dispatch are in gelua.poseBatchStages; native source compilation is not directly timed. No profiler-off IPC added.'},
    vluaSpikeTrace={version=1,thresholdMs=2.5,workerReports=vluaSpikeReports,
      overThresholdUpdates=vluaSpikeOverThreshold,peakMs=vluaSpikePeakMs,
      eventCapacity=SPIKE_HISTORY_CAP,events=exportedSpikeEvents,
      note='Only six worst VLUA-controller calls per worker-second are retained; their substage time is part of total, not additive to total. Worker clock and GELua receivedAt are not precisely synchronized. BeamNG PhysicsAndVLUA also includes non-EnvTraffic physics. Counts are from worker updateGFX only; ground/neighbor inputs can be separate.'},
    build='V190 30s chassis workload capture',
    note='Timings sampled every N VLUA pool ticks and scaled by stride. Exact workload counts unscaled. chSweep INCLUDES SAT, impulse and recovery; do not add nested timers. Times are profiler-on measurements, not JIT-neutral. WindowSeconds uses VLUA GFX update dt, not necessarily wall clock. GELua and VLUA clocks are not precisely synchronized.',
    historyCapacity=CAPTURE_HISTORY,windowCount=#chassisProfileHistory,
    measuredWindowSeconds=duration,chassisTotals=totals,
    estimatedWorkerPoolMs=sampledMs,estimatedVehiclePhysicsMs=sumPhysicsMs,
    estimatedAiMs=sumAiMs,estimatedWheelContactMs=sumWheelMs,
    estimatedChassisMs=chMs,
    chassisWindows=chassisProfileHistory,workerWindows=vluaProfileHistory}
end

local profilerDeepSleepFields={
  'deepSleepTicks','deepSleepEntries','deepSleepWakes','deepSleepAiChecks',
  'deepSleepSeconds','deepSleepReached1s','deepSleepReached5s',
  'deepSleepReached10s','deepSleepReached30s','deepSleepWakeThrottle',
  'deepSleepWakeApproach','deepSleepWakeImpulse','deepSleepWakeManual',
  'deepSleepWakeContact','deepSleepWakeAuthority','deepSleepWakeOther',
  'deepSleepOldGateBypassed'}
local profilerIdleFields={
  'idleRejectedAuthority','idleRejectedContacts','idleRejectedGround',
  'idleRejectedSupport','idleRejectedDriver','idleRejectedMotion',
  'idleRejectedSupportChange','idleSettling'}
local function getVluaProfilerSnapshot()
  local out={spikeReports=vluaSpikeReports,spikeOverThreshold=vluaSpikeOverThreshold,
    spikePeakMs=vluaSpikePeakMs,spikeEventsStored=#vluaSpikeEvents,
    enabled=profilerEnabled,stride=profilerStride,workers=0,jobs=0,estimatedMsPerSec=0,poolMsPerSec=0,loadSaveMsPerSec=0,aiMsPerSec=0,contactsMsPerSec=0,physicsMsPerSec=0,floorMsPerSec=0,reportMsPerSec=0,groundInputMsPerSec=0,neighborInputMsPerSec=0,slowestWorkerPoolMaxMs=0,totalWorkerHeapKB=0,poseSourceBytesPerSec=0,
    minWorkerHeapKB=nil,maxWorkerHeapKB=0,
    aiDecisionsSkippedPerSec=0,aiDecisionsEvaluatedPerSec=0,idlePhysicsSkippedPerSec=0,
    idleRejectedAuthorityPerSec=0,idleRejectedContactsPerSec=0,idleRejectedGroundPerSec=0,
    idleRejectedSupportPerSec=0,idleRejectedDriverPerSec=0,idleRejectedMotionPerSec=0,
    idleRejectedSupportChangePerSec=0,idleSettlingPerSec=0,
    deepSleepTicksPerSec=0,deepSleepEntriesPerSec=0,deepSleepWakesPerSec=0,deepSleepAiChecksPerSec=0,
    deepSleepSecondsPerSec=0,deepSleepReached1sPerSec=0,deepSleepReached5sPerSec=0,
    deepSleepReached10sPerSec=0,deepSleepReached30sPerSec=0,
    deepSleepWakeThrottlePerSec=0,deepSleepWakeApproachPerSec=0,
    deepSleepWakeImpulsePerSec=0,deepSleepWakeManualPerSec=0,
    deepSleepWakeContactPerSec=0,deepSleepWakeAuthorityPerSec=0,
    deepSleepWakeOtherPerSec=0,deepSleepOldGateBypassedPerSec=0}
  for id,p in pairs(vluaProfiles) do
    if clock-(p.at or -1e9)<=2.5 and (p.windowSeconds or 0)>0 then
      local scale=(p.stride or 1)/(p.windowSeconds or 1)
      out.aiDecisionsSkippedPerSec=out.aiDecisionsSkippedPerSec+(p.aiSkipped or 0)/(p.windowSeconds or 1)
      out.aiDecisionsEvaluatedPerSec=out.aiDecisionsEvaluatedPerSec+(p.aiEvaluated or 0)/(p.windowSeconds or 1)
      out.idlePhysicsSkippedPerSec=out.idlePhysicsSkippedPerSec+(p.idlePhysicsSkipped or 0)/(p.windowSeconds or 1)
      for _,kind in ipairs(profilerDeepSleepFields) do
        local key=kind..'PerSec'
        out[key]=out[key]+(p[kind] or 0)/(p.windowSeconds or 1)
      end
      for _,kind in ipairs(profilerIdleFields) do
        local name=kind..'PerSec'
        out[name]=out[name]+(p[kind] or 0)/(p.windowSeconds or 1)
      end
      out.workers=out.workers+1
      out.jobs=out.jobs+(p.jobs or 0)
      out.totalWorkerHeapKB=out.totalWorkerHeapKB+(p.heapKB or 0)
      out.minWorkerHeapKB=math.min(out.minWorkerHeapKB or math.huge,p.heapKB or 0)
      out.maxWorkerHeapKB=math.max(out.maxWorkerHeapKB,p.heapKB or 0)
      out.poseSourceBytesPerSec=out.poseSourceBytesPerSec+(p.poseSourceBytes or 0)/(p.windowSeconds or 1)
      out.poolMsPerSec=out.poolMsPerSec+(p.poolMs or 0)*scale
      out.loadSaveMsPerSec=out.loadSaveMsPerSec+(p.loadSaveMs or 0)*scale
      out.aiMsPerSec=out.aiMsPerSec+(p.aiMs or 0)*scale
      out.contactsMsPerSec=out.contactsMsPerSec+(p.contactsMs or 0)*scale
      out.physicsMsPerSec=out.physicsMsPerSec+(p.physicsMs or 0)*scale
      out.floorMsPerSec=out.floorMsPerSec+(p.floorMs or 0)*scale
      out.reportMsPerSec=out.reportMsPerSec+(p.reportMs or 0)/(p.windowSeconds or 1)
      out.groundInputMsPerSec=out.groundInputMsPerSec+(p.groundInputMs or 0)/(p.windowSeconds or 1)
      out.neighborInputMsPerSec=out.neighborInputMsPerSec+(p.neighborInputMs or 0)/(p.windowSeconds or 1)
      out.slowestWorkerPoolMaxMs=math.max(out.slowestWorkerPoolMaxMs,p.poolMaxMs or 0)
    end
  end
  out.estimatedMsPerSec=out.poolMsPerSec+out.reportMsPerSec+out.groundInputMsPerSec+out.neighborInputMsPerSec
  local ch=nil
  for _,r in pairs(chassisRecent) do
    if clock-(r.t or -1e9)<=2.5 then ch=r;break end
  end
  if ch then
    local scale=math.max(1,ch.stride)/math.max(0.001,ch.windowSeconds)
    out.chassisMsPerSec=((ch.chCollect or 0)+(ch.chSort or 0)+(ch.chSweep or 0))*scale
    out.chassisSatMsPerSec=(ch.chSAT or 0)*scale
    out.chassisImpulseMsPerSec=(ch.chImpulse or 0)*scale
    out.chassisRecoverMsPerSec=(ch.chRecover or 0)*scale
    out.chassisHitsPerSec=(ch.chHits or 0)/ch.windowSeconds
    out.chassisCandidatesPerSec=(ch.chSATTests or 0)/ch.windowSeconds
    out.chassisCarsTouchedPerTick=(ch.chTouchCarsSum or 0)/math.max(1,ch.chTicks)
    out.chassisActiveCarsPerTick=(ch.chCarsSum or 0)/math.max(1,ch.chTicks)
  end
  return out
end

function M.onVehicleDestroyed(id)
  id = tonumber(id)
  trafficReplay.detach(id)
  local w = id and workerByCarrier[id]
  if not w then return end
  w.carrierId = nil
  w.configured = false
  w.configureAt = 0
  w.nextGroundAt = clock
  w.posePackets = 0
  for _, job in ipairs(w.jobs) do
    job.configured=false
    job.lastSeen=-1e9
    if job.car then job.car._vluaPhysicsSleeping=false end
  end
  workerByCarrier[id] = nil
end

function M.getHitchCounters() return 0,0 end

-- tickHz/droppedTicks are initialized numerically at job admission and
-- updated only by the reportPose ingress parser, which performs coercion.
function M.getSnapshot()
  local physicalCount, physicalConfigured, physicalAlive = #workers,0,0
  local jobCount, jobsConfigured, jobsAlive = 0,0,0
  local sumHz, minHz, maxHz = 0, math.huge, 0
  local sumRealHz=0
  local achievedScaleSum,achievedScaleJobs=0,0
  local dropped = 0
  local geGround, raycastGround, routeGround = 0,0,0
  local maxJobsPerWorker = 0
  local deepSleeping,deepSleepingFresh,deepSleepingStale=0,0,0
  local groundModeChanges=0

  for _, w in ipairs(workers) do
    if w.configured then physicalConfigured=physicalConfigured+1 end
    local workerAlive=clock - (w.lastSeen or -1e9) <= REPORT_STALE_SECONDS*simulationSpeed
    if workerAlive then physicalAlive=physicalAlive+1 end
    maxJobsPerWorker = math.max(maxJobsPerWorker,#w.jobs)
    for _, job in ipairs(w.jobs) do
      jobCount=jobCount+1
      groundModeChanges=groundModeChanges+(job._groundModeChanges or 0)
      if job.configured then jobsConfigured=jobsConfigured+1 end
      local silentParked=job.configured and job.car and job.car.parkedStatus and job.car._vluaPhysicsSleeping and not job.car.paused
      if job.car and job.car._vluaPhysicsSleeping
          then
        deepSleeping=deepSleeping+1
        if (silentParked and workerAlive) or (job.poseReports and job.poseReports>0 and job.lastSeen
            and clock-job.lastSeen>=0 and clock-job.lastSeen<=0.75*simulationSpeed) then
          deepSleepingFresh=deepSleepingFresh+1
        else
          deepSleepingStale=deepSleepingStale+1
        end
      end
      if (silentParked and workerAlive) or clock - (job.lastSeen or -1e9) <= REPORT_STALE_SECONDS*simulationSpeed then
        jobsAlive=jobsAlive+1
        local hz=job.car and job.car._vluaPhysicsSleeping and 0 or job.tickHz
        sumHz=sumHz+hz
        if hz>0 then
          local realHz=job.tickHzRealSmoothed or job.tickHzReal or 0
          sumRealHz=sumRealHz+realHz
          if realHz>0 then
            achievedScaleSum=achievedScaleSum+realHz/(job.car and job.car.physicsFar and 20 or 30)
            achievedScaleJobs=achievedScaleJobs+1
          end
        end
        if hz<minHz then minHz=hz end
        if hz>maxHz then maxHz=hz end
        dropped=dropped+job.droppedTicks
        if job.groundMode==2 then geGround=geGround+1
        elseif job.groundMode==1 then raycastGround=raycastGround+1
        else routeGround=routeGround+1 end
      end
    end
  end
  if jobsAlive==0 then minHz=0 end

  return {
    active=active,
    -- Backward-compatible logical-job fields.
    target=jobCount,
    configured=jobsConfigured,
    reportingAlive=jobsAlive,
    pending=math.max(0,jobCount-jobsConfigured),
    avgTickHz=jobsAlive>0 and sumHz/jobsAlive or 0,
    avgTickHzReal=jobsAlive>0 and sumRealHz/jobsAlive or 0,
    -- Actually completed car steps / nominal Hz. The old ratio
    -- (tickHzReal/tickHz) simply echoed GELua's requested clock scalar.
    observedMultiplier=achievedScaleJobs>0 and achievedScaleSum/achievedScaleJobs or 0,
    requestedMultiplier=simulationSpeed,
    minTickHz=minHz,
    maxTickHz=maxHz,
    droppedTicks=dropped,
    -- New pooled-worker fields.
    physicalTarget=physicalCount,
    physicalConfigured=physicalConfigured,
    physicalAlive=physicalAlive,
    requestedWorkers=WORKER_COUNT,
    chassisContacts={tested=collisionStats.tested,contacts=collisionStats.contacts,impulses=collisionStats.impulses,predicted=collisionStats.predicted},
    avgJobsPerWorker=physicalCount>0 and jobCount/physicalCount or 0,
    maxJobsPerWorker=maxJobsPerWorker,
    geGroundWorkers=geGround,
    raycastGroundWorkers=raycastGround,
    routePlaneWorkers=routeGround,
    groundHz=1/GROUND_PERIOD,
    sleepGroundRowsSkipped=sleepGroundRowsSkipped,
    sleepGroundRowsSent=sleepGroundRowsSent,
    sleepGroundHeartbeatSeconds=SLEEP_GROUND_HEARTBEAT,
    groundPackets=groundPackets,
    lightGroundRowsEncoded=lightGroundRowsEncoded,
    lightGroundRowsReused=lightGroundRowsReused,
    groundCarsSent=groundCarsSent,
    deepSleepingCars=deepSleeping,
    deepSleepingFreshCars=deepSleepingFresh,
    deepSleepingStaleCars=deepSleepingStale,
    deepSleepGroundRowsSkipped=sleepingGroundSkips,
    deepSleepGroundCandidates=groundSleepCandidates,
    deepSleepGroundStaleHeartbeat=groundSleepStale,
    deepSleepGroundUnowned=groundSleepUnowned,
    deepSleepGroundPoseMoved=groundSleepPositionChanged,
    deepSleepGroundValidated=groundSleepValidated,
    groundQueries=groundQueries,
    groundCenterMisses=groundCenterMisses,
    groundWheelMisses=groundWheelMisses,
    surfaceSupport={heightQueries=surfaceCounters.heightQueries,staticQueries=surfaceCounters.staticQueries,
      accepted=surfaceCounters.accepted,rejected=surfaceCounters.rejected},
    groundModeTransitions=groundModeChanges,
    groundPoseSkipped=groundPoseSkipped,groundStillReuse=groundStillReuse,
    groundPoseSampled=groundPoseSampled,groundEarlyRefreshes=groundEarlyRefreshes,
    posePackets=posePackets,
    avgCarsPerPosePacket=posePackets>0 and poseCarsReceived/posePackets or 0,
    totalSpawned=totalSpawned,
    totalDeleted=totalDeleted,
    lastError=lastError,
    profiler=getVluaProfilerSnapshot(),
  }
end


function M._installStartupTiming(C)
  C.wrap(M,'start','bridge.workerBridge.start',false)
  C.wrap(M,'reportPose','bridge.workerBridge.reportPose',startup.primaryPending)
  C.wrap(M,'reportPoseBatch','bridge.workerBridge.reportPoseBatch',startup.primaryPending)
  C.wrap(M,'onUpdate','GE.wait.workerBridgeUpdate',startup.primaryPending)
  C.bind('bridge.workerBridge.queueNativeCommand',queueNativeCommand,function(f) queueNativeCommand=f end,false,function(_,cmd) return cmd:match('c%.([%w_]+)%(') or 'other' end)
  C.bind('bridge.workerBridge.sendGroundBatch',sendGroundBatch,function(f) sendGroundBatch=f end)
  C.bind('bridge.workerBridge.sampleGroundPlane',sampleGroundPlane,function(f) sampleGroundPlane=f end)
  C.bind('bridge.workerBridge.sendStaticWorldBatch',sendStaticWorldBatch,function(f) sendStaticWorldBatch=f end)
  C.bind('bridge.workerBridge.sendExternalNeighborBatch',sendExternalNeighborBatch,function(f) sendExternalNeighborBatch=f end)
  C.bind('bridge.workerBridge.sendRateChanges',sendRateChanges,function(f) sendRateChanges=f end)
  C.bind('bridge.workerBridge.sendSignalChanges',sendSignalChanges,function(f) sendSignalChanges=f end)
  C.wrap(M,'destroy','bridge.workerBridge.destroy',false)
  C.bind('bridge.workerBridge.clearWorkers',clearWorkers,function(f) clearWorkers=f end,false)
  C.bind('bridge.workerBridge.spawnWorker',spawnWorker,function(f) spawnWorker=f end,true)
  C.bind('bridge.workerBridge.configureWorker',configureWorker,function(f) configureWorker=f end,true)
  C.bind('bridge.workerBridge.encodePath',encodePath,function(f) encodePath=f end,false)
  C.bind('bridge.workerBridge.encodeVehicleGeometry',encodeVehicleGeometry,function(f) encodeVehicleGeometry=f end,false)
  C.bind('bridge.workerBridge.encodeCollision',encodeCollision,function(f) encodeCollision=f end,false)
  C.bind('bridge.workerBridge.sendCollision',sendCollision,function(f) sendCollision=f end,false)
end
return M
