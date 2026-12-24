-- EnvTraffic V029G: pooled VLUA carrier and allocation-narrowed contact solver.
--
-- Pooled VLUA worker. One physical BeamNGVehicle/VLUA VM runs multiple
-- independent traffic jobs, with batched world input and pose reports.

local M = {}
M.type = "auxiliary"
M.defaultOrder = 900

local physics = require("controller/envTrafficCarrier/physics/vehiclePhysics")
local colPhysics = require("controller/envTrafficCarrier/physics/rockstarCOL")
local contactCore=require("envTraffic/physics/contactCore")
M._nativePush=require("envTraffic/physics/nativePushResponse")
M._narrowRoadPass=require("envTraffic/ai/narrowRoadPass")
local interactionEvents=require('controller/envTrafficCarrier/physics/interactionEvents')
M._buoyancyCore=require("envTraffic/physics/waterBuoyancyCore")
local evidenceABI=require("envTraffic/physics/worldEvidenceABI")
local envelope=require("envTraffic/physics/predictiveEnvelope")
M.liveTriangleCollision=require('controller/envTrafficCarrier/physics/atlasLiveTriangles')
local trafficAI = require("controller/envTrafficCarrier/ai/driver")
local decisionTempo = require("controller/envTrafficCarrier/ai/decisionTempo")
local localRecovery = require("controller/envTrafficCarrier/ai/localRecovery")
local rearFollowerGuard = require("controller/envTrafficCarrier/ai/rearFollowerGuard")
local drivingProfile = require("envTraffic/ai/drivingProfile")
local physicalSleep = require("controller/envTrafficCarrier/physics/stationarySleep")
local trafficRecorder = require("controller/envTrafficCarrier/diagnostics/trafficRecorder")
local stallWatch -- Active diagnostic module; loaded only when explicitly enabled.
local V = physics.V
M._grabSpring=require("envTraffic/physics/vehicleGrabSpring")(physics)

local STEP = 1 / 30
local FAR_STEP=1/20
local MAX_CATCHUP = 4
-- Even at 20x, catch-up uses bounded original-size 30 Hz substeps. A
-- carrier has finite throughput; unmet work is explicitly counted as drops.
local trafficSimulationSpeed=1
local TRAFFIC_REPORT_PERIOD = 0.10

local WHEEL_RADIUS = nil -- loaded only from each converter vehicle.json
local SPAWN_CLEARANCE = 0.83
local GROUND_EPS = 0.28
local GROUND_RAY_UP = 3.0
local GROUND_RAY_LEN = 14.0

local enabled = true
local accumulator = 0
local reportTimer = 0
local lifetime = 0
local ticks = 0
local solverPasses = 0
local droppedTicks = 0
local state
local agent
local car
local neighbors
local contacts
local vehicleId = -1
local mode = "idle"

-- Traffic-mode state.
local trafficJobId = -1
local trafficSeq = 0
local trafficNeedsRoute = false
local trafficSimTime=0
local trafficGroundMode = 0 -- 1=castRayStatic, 0=route plane fallback
local groundPoint = V.new(0,0,0)
local groundNormal = V.new(0,0,1)
local groundTick = -999
local raycastUsable = false
local raycastValidated = false
local downVec = nil
local lastAllowedSpeed = 0
local lastProximity = 1
-- Worker pose reports use -2 for no threat; -1 identifies the actual player.
local lastThreatId = -2
local lastBraking = false
local lastFollowCoasting = false

-- GELua owns the reliable world-surface query. Vehicle Lua keeps this most recent
-- plane and uses it for its 30 Hz suspension/contact solver. This avoids treating
-- sparse navigation-node Z values as a literal road surface on hills/crests.
local geGroundValid = false
local geGroundPoint = V.new(0,0,0)
local geGroundNormal = V.new(0,0,1)
local geGroundUpdatedAt = -1e9
local geBodyGround=nil -- optional tilted COL support samples
local geWheelGround = nil -- Per-job independent wheel samples, owned by GELua.
local GE_GROUND_STALE = evidenceABI.groundStale

-- V028U pooled traffic jobs. The existing single-job traffic solver below still
-- uses globals; pooled mode swaps one job into those globals, executes the exact
-- same solver, then saves it back. This keeps physics behavior identical while
-- allowing one VLUA VM to host many logical cars.
local trafficJobs = {}
local trafficJobById = {}
M.worldTrace=require('controller/envTrafficCarrier/diagnostics/worldTrace')

-- V028V sampled VLUA traffic profiler. Inner solver timing is sampled to keep
-- instrumentation overhead low; batch-input and pose-report timing is measured
-- continuously while profiling is enabled.
local trafficProfilerEnabled = false
local trafficProfilerStride = 5
local trafficProfilerTick = 0
local trafficProfilerWindow = 0
local trafficProfilerReportTimer = 0
local profileClock = (type(HighPerfTimer)=="function") and HighPerfTimer() or nil
local profileStats = nil
local resetSpikeRecorder = nil

local function profileNow()
  if profileClock and profileClock.elapsed then return profileClock:elapsed() end
  return os.clock()
end

-- Chassis timings are sampled on the *same pool ticks* as normal VLUA cost.
-- Counters are exact for every profiled pool tick, including unsampled ticks.
-- The broadphase sweep timer INCLUDES SAT/impulse/recovery; those substage
-- timers are nested and must not be added to sweep time.
local chassisTimingKeys={'chCollect','chSort','chSweep','chSAT','chImpulse','chRecover'}
local chassisCountKeys={'chTicks','chCarsSum','chCarsPeak','chPairsX','chPairsYZ','chSATTests','chHits','chImpulses','chFriction','chRecoveries','chWake','chTouchCarsSum','chTouchCarsPeak','chDepthSum','chDepthPeak','chSpeedSum','chSpeedPeak','chShiftSum','chShiftPeak','chRejectedZ','chRejectedAxes','chRejectedVertical','chSweepBreaks','chInsertionMoves','chHitsPeak','chPairsPeak','chColPairs','chColHits','chBodySupports','chColContactPoints','chColGroundedProjections'}
local function newProfileStats()
  local out={sampledPoolTicks=0,sampledCars=0,pool=0,poolMax=0,loadSave=0,ai=0,aiNeighbor=0,aiDriver=0,contacts=0,physics=0,floor=0,report=0,groundInput=0,neighborInput=0,poseSourceBytes=0,aiSkipped=0,aiEvaluated=0,idlePhysicsSkipped=0,idleRejectedAuthority=0,idleRejectedContacts=0,idleRejectedGround=0,idleRejectedSupport=0,idleRejectedDriver=0,idleRejectedMotion=0, idleRejectedSupportChange=0,idleSettling=0,deepSleepTicks=0,deepSleepEntries=0,deepSleepWakes=0,deepSleepAiChecks=0,deepSleepSeconds=0,deepSleepReached1s=0,deepSleepReached5s=0,deepSleepReached10s=0,deepSleepReached30s=0,deepSleepWakeThrottle=0,deepSleepWakeApproach=0,deepSleepWakeImpulse=0,deepSleepWakeManual=0,deepSleepWakeContact=0,deepSleepWakeAuthority=0,deepSleepWakeOther=0,deepSleepOldGateBypassed=0}
  for _,key in ipairs({'controls','gravity','air','suspension','tires','groundPacket','world','groundPre','integrate','postWheel','postCOL','stabilization'}) do out[key]=0 end
  out.preCOLContacts=0;out.postCOLContacts=0;out.groundMissing=0
  out.colPoints=0;out.colNoGround=0;out.colOverlaps=0;out.colProjected=0
  for i=1,#chassisTimingKeys do out[chassisTimingKeys[i]]=0 end
  for i=1,#chassisCountKeys do out[chassisCountKeys[i]]=0 end
  return out
end

local pipelineReset
local function resetTrafficProfiler()
  trafficProfilerTick=0
  trafficProfilerWindow=0
  trafficProfilerReportTimer=0
  profileStats=newProfileStats()
  if resetSpikeRecorder then resetSpikeRecorder() end
  if pipelineReset then pipelineReset() end
  return true
end

local function setTrafficProfiler(value,stride)
  trafficProfilerEnabled = value ~= false and tonumber(value) ~= 0
  trafficProfilerStride = math.max(1,math.min(30,math.floor(tonumber(stride) or 5)))
  resetTrafficProfiler()
  return trafficProfilerEnabled
end

profileStats=newProfileStats()

-- SR19: bounded, opt-in PhysicsAndVLUA forensic spikes. Enabled only with
-- the existing Traffic Profiler; nothing is allocated or timed on its hot path
-- while disabled. Timings are VLUA-carrier wall times, NOT engine physics.
-- Keep the six slowest updates in each one-second worker window, then send
-- one numeric batch to GELua. No per-car/physics-tick logging or IPC.
local spikeWindow={events={},count=0,above=0,peak=0}
local spikeContext=nil
resetSpikeRecorder=function()
  spikeWindow.count=0;spikeWindow.above=0;spikeWindow.peak=0;spikeContext=nil
end
local function spikeRecord(kind,elapsedMs,poolMs,poseMs,otherMs,ctx)
  if not trafficProfilerEnabled then return end
  if elapsedMs>=2.5 then spikeWindow.above=spikeWindow.above+1 end
  if elapsedMs>spikeWindow.peak then spikeWindow.peak=elapsedMs end
  local entries=spikeWindow.events
  local slot
  if spikeWindow.count<6 then
    spikeWindow.count=spikeWindow.count+1;slot=spikeWindow.count
  else
    local lowest=1
    for i=2,6 do if entries[i][3]<entries[lowest][3] then lowest=i end end
    if elapsedMs<=entries[lowest][3] then return end
    slot=lowest
  end
  local e=entries[slot]
  if not e then e={};entries[slot]=e end
  local c=ctx or {}
  -- Row schema (all numeric; time is worker simulation lifetime):
  -- kind(1=updateGFX,2=ground input,3=neighbor input), time, total ms,
  -- pool ms, pose ms, ancillary ms, live-neighbor scanning ms,
  -- worst logical car id, worst-car ms, pool ticks, cars advanced,
  -- catch-up ticks, dropped ticks, chassis candidate pairs, chassis hits,
  -- sleep wakes, pose bytes, profiler sampling 0/1, sampled AI/physics/wheels/
  -- floor/loads, chassis ms, neighbor comparisons, neighbor calls.
  e[1]=kind;e[2]=lifetime;e[3]=elapsedMs;e[4]=poolMs or 0
  e[5]=poseMs or 0;e[6]=otherMs or 0;e[7]=c.neighborMs or 0
  e[8]=c.worstCar or -1;e[9]=c.worstCarMs or 0
  e[10]=c.poolTicks or 0;e[11]=c.cars or 0
  e[12]=c.catchup or 0;e[13]=c.dropped or 0
  e[14]=c.pairs or 0;e[15]=c.hits or 0
  e[16]=c.wakes or 0;e[17]=c.poseBytes or 0;e[18]=c.sampled or 0
  e[19]=c.aiMs or 0;e[20]=c.physicsMs or 0
  e[21]=c.contactsMs or 0;e[22]=c.floorMs or 0
  e[23]=c.loadMs or 0;e[24]=c.chassisMs or 0
  e[25]=c.neighborChecks or 0;e[26]=c.neighborCalls or 0
end
local function reportSpikeWindow()
  if not trafficProfilerEnabled or not obj or not obj.queueGameEngineLua then return end
  if spikeWindow.count==0 and spikeWindow.above==0 then return end
  local rows={}
  for i=1,spikeWindow.count do
    local e=spikeWindow.events[i]
    rows[#rows+1]=string.format('{%d,%.6g,%.5g,%.5g,%.5g,%.5g,%.5g,%d,%.5g,%d,%d,%d,%d,%d,%d,%d,%d,%d,%.5g,%.5g,%.5g,%.5g,%.5g,%.5g,%d,%d}',unpack(e,1,26))
  end
  obj:queueGameEngineLua('if envTraffic and envTraffic._vluaTrafficSpikeTrace then envTraffic._vluaTrafficSpikeTrace('
    ..tostring(vehicleId)..','..tostring(spikeWindow.above)..','..string.format('%.5g',spikeWindow.peak)
    ..',{'..table.concat(rows,',')..'}) end')
  spikeWindow.count=0;spikeWindow.above=0;spikeWindow.peak=0
end

-- V24: one event per transition; the current profile window records residence
-- independently of the number of cars still asleep when it closes. No GE Lua
-- queries or new recurring IPC messages are introduced.
local sleepMilestones={1,5,10,30}
local sleepMilestoneKeys={'deepSleepReached1s','deepSleepReached5s',
  'deepSleepReached10s','deepSleepReached30s'}
local sleepWakeKeys={
  throttle='deepSleepWakeThrottle',approach='deepSleepWakeApproach',
  impulse='deepSleepWakeImpulse',manual='deepSleepWakeManual',
  contact='deepSleepWakeContact',authority='deepSleepWakeAuthority'
}
local function sleepReside(job,dt)
  local before=job.sleepResidence or 0
  local after=before+dt
  job.sleepResidence=after
  if trafficProfilerEnabled then
    profileStats.deepSleepSeconds=profileStats.deepSleepSeconds+dt
  end
  -- Advance thresholds regardless of profiler state; enabling recording
  -- mid-sleep must not misreport prior milestones as fresh transitions.
  local nextIndex=job.sleepMilestoneIndex or 1
  while nextIndex<=4 and after>=sleepMilestones[nextIndex] do
    if trafficProfilerEnabled then
      local key=sleepMilestoneKeys[nextIndex]
      profileStats[key]=profileStats[key]+1
    end
    nextIndex=nextIndex+1
  end
  job.sleepMilestoneIndex=nextIndex
end
local function sleepWake(job,reason)
  if not job or not job.physicsSleeping then return end
  if trafficProfilerEnabled then
    profileStats.deepSleepWakes=profileStats.deepSleepWakes+1
    local key=sleepWakeKeys[reason] or 'deepSleepWakeOther'
    profileStats[key]=profileStats[key]+1
  end
  job.physicsSleeping=false
  job._parkedSleepReported=nil;job._sleepPoseAt=nil
  if job.car.parkedStatus then job.wakeGroundPending=true end
  job._parkedCollisionFrozen=nil
  job.sleepResidence=0
  job.sleepMilestoneIndex=1
  job._idleJitterAnchor=nil
end

local wheelLocals = nil -- no model geometry before job creation

local function clamp(v, lo, hi)
  v = tonumber(v) or lo
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function finite(v, fallback)
  v = tonumber(v)
  if not v or v ~= v or v == math.huge or v == -math.huge then return fallback or 0 end
  return v
end

local function unpackPath(raw)
  local path = {}
  for i, p in ipairs(raw or {}) do
    local speed = finite(p[4], 0)
    path[i] = {
      id=i,roadNode=p[14],
      pos=V.new(finite(p[1],0), finite(p[2],0), finite(p[3],0)),
      link=speed>0 and {speedLimit=speed} or nil,
      roadPos=(type(p[5])=='number' and type(p[6])=='number')
        and V.new(p[5],p[6],finite(p[3],0)) or nil,
      radius=type(p[7])=='number' and p[7] or 5,
      opposingSide=p[9] or 0,
      laneCount=p[10] or 1, laneTransition=p[11]==1, lane=p[12] or 1, laneOptions=p[13] or 1,
      flowJunction=p[8]==1, -- geometric turning hint, not a stop authority
    }
  end
  M._narrowRoadPass.prepare(path)
  return path
end

local function routePlane()
  local path = agent and agent.path
  if not path or #path < 2 then
    return V.new(state.pos.x, state.pos.y, state.pos.z-SPAWN_CLEARANCE), V.new(0,0,1)
  end
  local idx = clamp(agent.pathIndex or 2, 2, #path)
  local a = path[idx-1].pos
  local b = path[idx].pos
  local seg = V.sub(b,a)
  local sx, sy = seg.x, seg.y
  local denom = sx*sx + sy*sy
  local t = 0
  if denom > 1e-8 then t = clamp(((state.pos.x-a.x)*sx + (state.pos.y-a.y)*sy) / denom, 0, 1) end
  local point = V.add(a, V.mul(seg,t))
  local tangent = V.norm(seg)
  if V.lenSq(tangent) < 0.5 then tangent = V.copy(state.forward) end
  local right = V.norm(V.cross(tangent, V.new(0,0,1)))
  if V.lenSq(right) < 0.5 then right = V.copy(state.right) end
  local normal = V.norm(V.cross(right, tangent))
  if normal.z < 0 then normal = V.mul(normal,-1) end
  if V.lenSq(normal) < 0.5 then normal = V.new(0,0,1) end
  return point, normal
end

local function rayHeight(x,y,z)
  if not raycastUsable or not downVec then return nil end
  local origin = vec3(x,y,z + GROUND_RAY_UP)
  local d
  if not raycastValidated then
    local ok, result = pcall(castRayStatic, origin, downVec, GROUND_RAY_LEN)
    if not ok then
      raycastUsable = false
      return nil
    end
    raycastValidated = true
    d = result
  else
    d = castRayStatic(origin, downVec, GROUND_RAY_LEN)
  end
  d = tonumber(d)
  if not d or d < 0 or d >= GROUND_RAY_LEN then return nil end
  return z + GROUND_RAY_UP - d
end

-- Rare recovery-only static query. Use the same validated native API as
-- ground fallback. If unavailable, the existing GE contact manifold is
-- still tested by localRecovery; no new cross-VM world query is introduced.
function M._recoveryWorldClear(c,x,y,fx,fy,trace)
  local st=c.state
  if not raycastUsable then return true,'contact_planes_only' end
  local p=st.pos
  local h=rayHeight(p.x,p.y,p.z)
  if trace then trace[#trace+1]={"height",p.x,p.y,p.z,false,false,false,false,h or false} end
  if not h then return true,'contact_planes_only' end
  local h2=rayHeight(x,y,p.z)
  if trace then trace[#trace+1]={"height",x,y,p.z,false,false,false,false,h2 or false} end
  local dx,dy=x-p.x,y-p.y
  local travel=math.sqrt(dx*dx+dy*dy)
  if not h2 or math.abs(h2-h)>math.max(0.65,travel*0.65) then return false,'ground_drop_or_step' end
  local o=M._recoveryRayOrigin
  local d=M._recoveryRayDirection
  if not o then o=vec3(0,0,0);d=vec3(0,0,0);M._recoveryRayOrigin=o;M._recoveryRayDirection=d end
  -- Test chords of the four chassis corners over only the immediate prefix.
  -- The moving solver/GE contacts remain authoritative beyond this query.
  for side=-1,1,2 do
    for axle=-1,1,2 do
      local lx=side*c.halfWidth
      local ly=axle>0 and c.frontExtent or -c.rearExtent
      local ax,ay=p.x+st.right.x*lx+st.forward.x*ly,p.y+st.right.y*lx+st.forward.y*ly
      local bx,by=x+fy*lx+fx*ly,y-fx*lx+fy*ly
      local vx,vy,vz=bx-ax,by-ay,h2-h
      local len=math.sqrt(vx*vx+vy*vy+vz*vz)
      if len>0.03 then
        o.x,o.y,o.z=ax,ay,p.z
        d.x,d.y,d.z=vx/len,vy/len,vz/len
        local hit=castRayStatic(o,d,len)
        if trace then trace[#trace+1]={"ray",o.x,o.y,o.z,d.x,d.y,d.z,len,hit or false} end
        if type(hit)=='number' and hit>0.025 and hit<len-0.025 then return false,'static_ray_blocked' end
      end
    end
  end
  return true,'static_ray_clear'
end

local function refreshGroundPlane()
  -- Preferred V028U path: GELua samples BeamNG's actual static world surface
  -- with be:getSurfaceHeightBelow() and feeds us a compact local ground plane.
  -- It is cheap enough to refresh at 10 Hz and remains usable between packets.
  if (geWheelGround or geGroundValid) and (lifetime - geGroundUpdatedAt) <= GE_GROUND_STALE then
    if geGroundValid then
      groundPoint = geGroundPoint
    else
      groundPoint = select(1, routePlane())
    end
    groundNormal = geGroundNormal
    trafficGroundMode = 2 -- authoritative GELua ground oracle
    return
  end

  -- Once the authoritative GELua wheel feed exists, never silently switch
  -- to an unanchored 4m native ray or a navigation-plane surrogate when that
  -- feed ages out. Either could acquire the tunnel roof or a distant layer.
  -- No verified support is safer until the existing GE sampler refreshes.
  if geWheelGround then
    groundPoint=geGroundPoint
    groundNormal=geGroundNormal
    trafficGroundMode=3 -- stale authoritative wheel support, no contacts
    return
  end

  -- Secondary path only for legacy/no-GE-ground modes.
  local h = rayHeight(state.pos.x, state.pos.y, state.pos.z)
  if not h then
    -- Last-resort emergency fallback only. Navigation edges are not a physical
    -- surface, so this can cut through terrain on strongly curved elevation.
    groundPoint, groundNormal = routePlane()
    trafficGroundMode = 0
    return
  end

  local hp = rayHeight(state.pos.x + GROUND_EPS, state.pos.y, state.pos.z)
  local hm = rayHeight(state.pos.x - GROUND_EPS, state.pos.y, state.pos.z)
  local vp = rayHeight(state.pos.x, state.pos.y + GROUND_EPS, state.pos.z)
  local vm = rayHeight(state.pos.x, state.pos.y - GROUND_EPS, state.pos.z)
  local normal = V.new(0,0,1)
  if hp and hm and vp and vm then
    normal = V.norm(V.new(-(hp-hm)/(2*GROUND_EPS), -(vp-vm)/(2*GROUND_EPS), 1))
    if normal.z < 0.25 then _, normal = routePlane() end
  end
  groundPoint = V.new(state.pos.x, state.pos.y, h)
  groundNormal = normal
  trafficGroundMode = 1
end

-- These contact records belong to each logical car and are updated in place.
-- A worker may host several jobs, so never use module-global shared contact scratch.
local function buildTrafficContacts()
  if ticks - groundTick >= 2 then
    refreshGroundPlane()
    groundTick = ticks
  end
  if not contacts then contacts = {} end
  local h, radii = state.handling, car.wheelRadii
  local p, r, f, u = state.pos, state.right, state.forward, state.up
  local gn = groundNormal
  local nx, ny, nz = gn.x, gn.y, gn.z
  local dx, dy, dz = groundPoint.x-p.x, groundPoint.y-p.y, groundPoint.z-p.z
  local independent=trafficGroundMode==2 and geWheelGround and (lifetime-geGroundUpdatedAt)<=GE_GROUND_STALE
  for i=1,4 do
    local c=contacts[i]
    if not c then
      c={hit=false,compression=1,pointRel=V.new(),normal=V.new(),contactSpeed=V.new()}
      contacts[i]=c
    end
    local wp = wheelLocals[i]
    local wx, wy = wp.x, wp.y
    local wz0 = wp.z+h.suspensionUpperLimit
    local wz1 = wp.z+h.suspensionLowerLimit-(radii and radii[i] or assert(WHEEL_RADIUS,'wheel radius missing'))
    -- Both endpoints share the same X/Y. Only the Z component of the local
    -- suspension stroke changes, so its world-space displacement is up * deltaZ.
    local ax=(r.x*wx+f.x*wy)+u.x*wz0
    local ay=(r.y*wx+f.y*wy)+u.y*wz0
    local az=(r.z*wx+f.z*wy)+u.z*wz0
    local stroke=wz1-wz0
    c.strokeLengthM=math.abs(stroke)
    local lx,ly,lz=u.x*stroke,u.y*stroke,u.z*stroke
    local denom=nx*lx+ny*ly+nz*lz
    local t=2
    local sx,sy,sz=dx,dy,dz
    local sample=independent and geWheelGround[i]
    if sample then
      if sample.hit then
        sx,sy,sz=sample.x-p.x,sample.y-p.y,sample.z-p.z
      else
        -- An uncovered wheel has no support; never extrapolate the center
        -- plane over an actual gap or ledge.
        sx=nil
      end
    end
    if trafficGroundMode==3 then sx=nil end
    if sx and denom < -math.abs(stroke)*0.20 then
      t=(nx*(sx-ax)+ny*(sy-ay)+nz*(sz-az))/denom
    end
    local cp=c.pointRel
    if t>=-0.04 and t<=1.04 then
      t=clamp(t,0,1)
      c.hit=true
      c.compression=t
      cp.x,cp.y,cp.z=ax+lx*t,ay+ly*t,az+lz*t
    else
      c.hit=false
      c.compression=1
      cp.x,cp.y,cp.z=ax+lx,ay+ly,az+lz
    end
    local n=c.normal
    n.x,n.y,n.z=nx,ny,nz
  end
end

local function trafficLightInput()
  -- GE owns the terrain validity window. A job holds one reusable descriptor
  -- so normal suspension can remain untouched in the core physics step.
  if trafficGroundMode~=2 or not geWheelGround
    or lifetime-geGroundUpdatedAt>GE_GROUND_STALE then return nil end
  local input=car.lightGroundInput
  if not input then input={wheels=wheelLocals,radii=car.wheelRadii};car.lightGroundInput=input end
  input.samples=geWheelGround
  input.bodySamples=geBodyGround
  input.normal=groundNormal
  input.center=geGroundValid and geGroundPoint
  return input
end

local function setTrafficGround(px,py,pz,nx,ny,nz)
  if mode ~= "traffic" then return end
  local n = V.norm(V.new(finite(nx,0), finite(ny,0), finite(nz,1)))
  if V.lenSq(n) < 0.5 then n = V.new(0,0,1) end
  if n.z < 0 then n = V.mul(n,-1) end
  geGroundPoint = V.new(finite(px,0), finite(py,0), finite(pz,0))
  geGroundNormal = n
  geGroundUpdatedAt = lifetime
  geGroundValid = true
  geWheelGround = nil -- Legacy single-plane input is mutually exclusive.
  geBodyGround=nil
end

-- One normalized GE-owned packet: center height/normal plus four independent
-- wheel-footprint heights. No material sampling or terrain enrichment.
local function setTrafficGroundSamples(row)
  if mode ~= "traffic" then return end
  local job=trafficJobById[trafficJobId]
  if not evidenceABI.admitGround(job,row) then return end
  local centerHeight=row[evidenceABI.ground.center]
  local nx,ny,nz=row[5],row[6],row[7]
  local n=V.norm(V.new(nx,ny,nz))
  geGroundNormal=n
  geGroundValid=centerHeight > -1e10
  if geGroundValid then
    geGroundPoint.x,geGroundPoint.y,geGroundPoint.z=row[2],row[3],centerHeight
  end
  local samples=geWheelGround
  if not samples then
    samples={}
    for i=1,4 do samples[i]={} end
    geWheelGround=samples
  end
  for i=1,4 do
    local s=samples[i]
    local at=8+(i-1)*3
    s.x,s.y,s.z=row[at],row[at+1],row[at+2]
    s.hit=s.z > -1e10
  end
  local body=geBodyGround
  if not body then body={{},{},{},{}};geBodyGround=body end
  for i=1,4 do
    local dst=body[i]
    local src=row[20] and row[20][i]
    if src then
      dst.x,dst.y,dst.z=src[1],src[2],src[3]
      dst.hit=dst.z and dst.z> -1e10
    else dst.hit=false end
  end
  geGroundUpdatedAt=lifetime
  job.wakeGroundPending=false
  groundTick=-999 -- Apply the new sample on the next physics step.
end

local function setTrafficNeighbors(raw)
  if mode ~= "traffic" then return end
  local out = {}
  for _, p in ipairs(raw or {}) do
    local pw,pf,pr=tonumber(p[14]),tonumber(p[15]),tonumber(p[16])
    if pw and pw>0 and pf and pf>0 and pr and pr>0 then
    local f = V.norm(V.new(finite(p[5],0), finite(p[6],1), finite(p[7],0)))
    local r = V.norm(V.new(finite(p[8],1), finite(p[9],0), finite(p[10],0)))
    out[#out+1] = {
      id=tonumber(p[1]) or 0,
      isPlayerProxy=(tonumber(p[1]) or 0)<0 and tonumber(p[1])~=-2,
      state={
        pos=V.new(finite(p[2],0),finite(p[3],0),finite(p[4],0)),
        forward=f,
        right=r,
        up=V.new(0,0,1),
        moveSpeed=V.new(finite(p[11],0),finite(p[12],0),finite(p[13],0)),
      },
      halfWidth=pw,
      halfHeight=math.max(0.2,tonumber(p[17]) or 1.25),
      frontExtent=pf,
      rearExtent=pr,
    }
    end -- Ignore neighbors whose own geometry was not supplied.
  end
  neighbors = out
  -- No sleeper-owned contact polling: the already scheduled 5 Hz neighbor
  -- packet is sufficient to predict an incoming moving body. Player/native
  -- exact contacts continue to be owned by GELua.
  local job=trafficJobById[trafficJobId]
  if job and job.physicsSleeping and physicalSleep.approaching(state,car,out) then
    job.sleepWakeRequested='approach'
  end
end

local function setTrafficRoute(raw,attemptId)
  if mode ~= "traffic" then return end
  local path = unpackPath(raw)
  if #path >= 2 then
    local previousPath,previousProgress=agent.path,agent._routeMeters
    agent.path = path
    agent.pathIndex = 2
    agent._routePathRef=nil;agent._routeEdge=nil;agent._routeMeters=nil
    agent.routeIsRoad = true
    agent.routeError = nil
    trafficAI.prepareRoute(agent,car,previousPath,previousProgress)
    trafficAI.resetDecision(agent,true)
    trafficNeedsRoute = false
    -- A successful route handoff acknowledges the worker's stuck-route
    -- request. Clear route-relative recovery; junction ownership is matched above.
    if agent then
      local laneOnly=agent._rerouteRequest==3
      agent._rerouteRequest=nil;agent._rerouteReason=nil
      agent._laneAttemptEdge=nil
      agent._reroutePendingSeconds=0
      agent._rerouteBlocker=nil;agent._rerouteStall=nil
      if attemptId and tonumber(attemptId) and tonumber(attemptId)>0 then
        local seq=math.floor(tonumber(attemptId))
        if seq> (agent._rerouteAckSeq or 0) then
          agent._rerouteAckSeq=seq
          agent._rerouteOutcome='applied';agent._rerouteOutcomeReason=laneOnly and 'lane_applied' or 'detour_applied'
          agent._rerouteBackoffUntil=nil
          -- Rare success ACK (one message per reroute), so GELua cannot
          -- confuse a queued command with a route actually installed.
          local job=trafficJobById[trafficJobId]
          if obj and obj.queueGameEngineLua and job then
            obj:queueGameEngineLua(string.format(
              'if envTraffic and envTraffic._vluaTrafficDetourAck then envTraffic._vluaTrafficDetourAck(%d,%d,%d,%d) end',
              vehicleId,trafficJobId,job.populationEpoch or 0,seq))
          end
        end
      end
      agent._junctionComplete=nil
      agent._predictionDesiredSpeed=nil
    end
  end
end

-- Start jobs atomically using the exact descriptor metadata GELua already has.
-- No temporary real-car or PROC_TEST physics is instantiated between commands.
local function startTraffic(jobId, rawPath, px,py,pz, fx,fy,fz, cruiseMps, initialSpeedMps, initialPathIndex, geometry, handlingLine)
  if type(geometry)~='table' or type(handlingLine)~='string' or handlingLine=='' then
    return false,'worker requires converter geometry and handling in the same command'
  end
  local wheels=geometry.wheels
  if type(wheels)~='table' or #wheels~=4 then return false,'missing four authored wheels' end
  local resolved={}
  for i=1,4 do
    local p=wheels[i]
    if type(p)~='table' then return false,'invalid wheel '..i end
    local x,y,z=tonumber(p[1]),tonumber(p[2]),tonumber(p[3])
    if not x or not y or not z or x~=x or y~=y or z~=z then return false,'invalid wheel coordinates' end
    resolved[i]=V.new(x,y,z)
  end
  local radius=tonumber(geometry.radius)
  local hw,hh=tonumber(geometry.halfWidth),tonumber(geometry.halfHeight)
  local front,rear=tonumber(geometry.frontExtent),tonumber(geometry.rearExtent)
  if not radius or radius<0.1 or radius>1.5 or not hw or hw<=0 or not hh or hh<=0
     or not front or front<=0 or not rear or rear<=0 then
    return false,'missing or invalid converter chassis/radius metadata'
  end
  local source,why=physics.parseHandlingLine(handlingLine)
  if not source then return false,'invalid authored GTA handling: '..tostring(why) end
  local handling=physics.convertHandlingToGameUnits(source)
  wheelLocals=resolved;WHEEL_RADIUS=radius
  mode='traffic'
  trafficJobId=math.floor(tonumber(jobId) or -1)
  local f=V.norm(V.new(finite(fx,0),finite(fy,1),finite(fz,0)))
  if V.lenSq(f)<0.5 then f=V.new(0,1,0) end
  state=physics.newState(handling,V.new(finite(px,0),finite(py,0),finite(pz,0)),f,V.new(0,0,1))
  state.surfaceAdhesion=physics.constants.DEFAULT_SURFACE_ADHESION
  state.moveSpeed=V.mul(f,math.max(0,finite(initialSpeedMps,0))/50)
  local path=unpackPath(rawPath)
  if #path==1 then return false,'Incomplete traffic route' end
  agent=trafficAI.newAgent(path,clamp(math.floor(tonumber(initialPathIndex) or 2),2,math.max(2,#path)),
    {cruiseMps=clamp(cruiseMps or 13.5,5.5,24),routeIsRoad=#path>=2})
  car={id=trafficJobId,state=state,halfWidth=hw,halfHeight=hh,frontExtent=front,rearExtent=rear,
    chassisBottomExtent=tonumber(geometry.chassisBottomExtent) or hh,
    chassisTopExtent=tonumber(geometry.chassisTopExtent) or hh,wheelRadii={}}
  for i=1,4 do
    local r=tonumber(geometry.radii and geometry.radii[i]) or radius
    if r<0.1 or r>1.5 then return false,'invalid authored wheel radius' end
    car.wheelRadii[i]=r
  end
  drivingProfile.configure(car,resolved)
  trafficAI.prepareRoute(agent,car)
  car.recoveryWorldClear=M._recoveryWorldClear
  neighbors={};contacts=nil;accumulator=0;ticks=0;solverPasses=0;droppedTicks=0
  trafficSeq=0;trafficSimTime=0;trafficNeedsRoute=false
  groundTick=-999
  groundPoint=V.new(state.pos.x,state.pos.y,state.pos.z-SPAWN_CLEARANCE)
  groundNormal=V.new(0,0,1);trafficGroundMode=0;geGroundValid=false
  geGroundPoint=V.new(0,0,0);geGroundNormal=V.new(0,0,1)
  geWheelGround=nil;geBodyGround=nil;geGroundUpdatedAt=-1e9
  lastAllowedSpeed=0;lastProximity=1;lastThreatId=-2
  lastBraking=false;lastFollowCoasting=false;enabled=true
  reportTimer=((vehicleId>=0 and vehicleId or 0)%10)*(TRAFFIC_REPORT_PERIOD/10)
  return true
end

local function saveTrafficJob(job)
  job.state=state; job.agent=agent; job.car=car; job.neighbors=neighbors; job.contacts=contacts
  if car then car._junctionAgent=agent end
  job.wheelLocals=wheelLocals; job.wheelRadius=WHEEL_RADIUS
  job.ticks=ticks; job.solverPasses=solverPasses; job.droppedTicks=droppedTicks; job.simTime=trafficSimTime
  job.trafficSeq=trafficSeq; job.trafficNeedsRoute=trafficNeedsRoute; job.trafficGroundMode=trafficGroundMode
  job.groundPoint=groundPoint; job.groundNormal=groundNormal; job.groundTick=groundTick
  job.geGroundValid=geGroundValid; job.geGroundPoint=geGroundPoint; job.geGroundNormal=geGroundNormal; job.geGroundUpdatedAt=geGroundUpdatedAt
  job.geWheelGround=geWheelGround;job.geBodyGround=geBodyGround
  job.lastAllowedSpeed=lastAllowedSpeed; job.lastProximity=lastProximity; job.lastThreatId=lastThreatId; job.lastBraking=lastBraking; job.lastFollowCoasting=lastFollowCoasting
end

local function loadTrafficJob(job)
  state=job.state; agent=job.agent; car=job.car; neighbors=job.neighbors; contacts=job.contacts
  if car then car._junctionAgent=agent;car._junctionManual=job.manualEnabled end
  wheelLocals=job.wheelLocals; WHEEL_RADIUS=job.wheelRadius
  ticks=job.ticks; solverPasses=job.solverPasses; droppedTicks=job.droppedTicks; trafficSimTime=job.simTime
  trafficJobId=job.id; trafficSeq=job.trafficSeq; trafficNeedsRoute=job.trafficNeedsRoute; trafficGroundMode=job.trafficGroundMode
  groundPoint=job.groundPoint; groundNormal=job.groundNormal; groundTick=job.groundTick
  geGroundValid=job.geGroundValid; geGroundPoint=job.geGroundPoint; geGroundNormal=job.geGroundNormal; geGroundUpdatedAt=job.geGroundUpdatedAt
  geWheelGround=job.geWheelGround;geBodyGround=job.geBodyGround
  lastAllowedSpeed=job.lastAllowedSpeed; lastProximity=job.lastProximity; lastThreatId=job.lastThreatId; lastBraking=job.lastBraking; lastFollowCoasting=job.lastFollowCoasting
end

local function clearTrafficJobs()
  trafficJobs={}
  trafficJobById={}
  accumulator=0
  mode="trafficPool"
end

local function addTrafficJob(jobId, rawPath, px,py,pz, fx,fy,fz, cruiseMps, initialSpeedMps, initialPathIndex, geometry, handlingLine, parkedStatus)
  jobId=math.floor(tonumber(jobId) or -1)
  if jobId < 0 then return false end
  local ok,why=startTraffic(jobId,rawPath,px,py,pz,fx,fy,fz,cruiseMps,initialSpeedMps,initialPathIndex,geometry,handlingLine)
  if not ok then return false,why end
  local job={id=jobId}
  saveTrafficJob(job)
  job.car.parkedStatus=parkedStatus~=0 and parkedStatus or nil
  if job.car.parkedStatus then job.agent.routeIsRoad=false end
  job.paused=false
  job.physicsSleeping=false;job.sleepAiAccumulator=0
  job.simplePathOnly=false;job.trafficPhysicalEligible=true
  job.wakeGroundPending=false;job.sleepWakeRequested=nil
  job.populationEpoch=0
  job.manualEnabled=false
  interactionEvents.reset(job)
  job._waterSurfaces=nil;job._waterReceivedAt=nil
  job.manualControls={drive=0,brake=0,steer=0,handbrake=false}
  job.disabledControls={drive=0,brake=0,steer=0,handbrake=false}
  job.manualDisabled=#job.agent.path==0;job.waterDisabled=false;job.disabled=job.manualDisabled;job.car.disabled=job.disabled
  job._finalDrive=0;job._finalBrake=0;job._finalSteer=0;job._finalHandbrake=false
  trafficJobById[jobId]=job
  local replaced=false
  for i,old in ipairs(trafficJobs) do
    if old.id==jobId then trafficJobs[i]=job; replaced=true; break end
  end
  if not replaced then trafficJobs[#trafficJobs+1]=job end
  mode="trafficPool"
  return true
end

-- Install immutable Rockstar geometry only at job admission (cold path).
local function setTrafficCollisionJob(id,data)
  local job=trafficJobById[math.floor(tonumber(id) or -1)]
  if not job then return false end
  local col=colPhysics.validate(data)
  if not col then return false end
  job.car.collision=col
  job.grabConstraint=nil
  physics.clearChassisContacts(job.state)
  job.staticWorldHits=nil
  job.worldEvidenceSerial=0
  job.car.collisionRadius=nil
  sleepWake(job,'other')
  return true
end

do
-- Positive: COL; -1..-1000: wheel; below -1000: explicit local anchor (chassis or attached part).
-- Snapshot widths (before non-articulated part coordinates): anchor 5,
-- native 8, shared 11, articulated 18, native-only 5.
local grabWidths={[0]=5,8,11,18,5}
local function grabVector(v,x,y,z)
  if not v then return V.new(x,y,z) end
  v.x,v.y,v.z=x,y,z
  return v
end
-- Pending references are consumed by the solver; storage belongs to this point.
local function grabImpulse(storage,pending,x,y,z)
  if pending then
    pending.x,pending.y,pending.z=pending.x+x,pending.y+y,pending.z+z
    return pending
  end
  return grabVector(storage,x,y,z)
end
function M.setTrafficGrabSnapshot(id,epoch,strength,data,power,traction)
  local job=trafficJobById[id]
  if not job or job.populationEpoch~=epoch then return false end
  local size=#data
  if size==0 then job.grabConstraint=nil;return true end
  local shape=job.car.collision
  if job.paused or not shape then return false end
  local group=job.grabConstraint
  local old=group and group.points
  local changed=not group
  local at,count=1,0
  -- Validate the complete snapshot before changing any active impulse or point.
  while at<=size do
    local index,mode=data[at],data[at+4]
    local width=grabWidths[mode]
    if not width then return false end
    if index < -1000 then
      if mode~=3 then width=width+3 end
    elseif mode==3 then return false
    elseif index<0 then
      if not job.wheelLocals[-index] then return false end
    elseif not shape.spheres[index] then return false end
    if at+width-1>size then return false end
    if old and not old[index] then changed=true end
    count=count+1;at=at+width
  end
  if not group then
    group={points={},controls={drive=0,brake=0,steer=0,handbrake=false}}
    job.grabConstraint=group
    sleepWake(job,'other')
  elseif count~=group.pointCount then changed=true end
  -- Rebuild only on topology changes, preserving baseline insertion order then.
  local points=changed and old and {} or group.points
  local holdControls=false
  at=1
  while at<=size do
    local index,mode=data[at],data[at+4]
    local width=grabWidths[mode]
    local g=old and old[index]
    if not g then g={sphere=index<0 and {} or shape.spheres[index],target=V.new(data[at+1],data[at+2],data[at+3])}
    else g.target.x,g.target.y,g.target.z=data[at+1],data[at+2],data[at+3] end
    g.strength=strength
    g.localAnchor=index < -1000
    if g.localAnchor then
      local p=mode==3 and at+11 or at+width
      g.sphere[1],g.sphere[2],g.sphere[3]=data[p],data[p+1],data[p+2]
      if mode~=3 then width=width+3 end
    end
    if mode==3 then
      local reaction=data[at+17]
      g.sharedForce,g.sharedImpulse,g.nativeVelocity=nil,nil,nil
      g.nativeReaction=reaction==1 and true or nil
      if reaction==2 then g.nativeReaction=false end
      if strength==0 or reaction==2 then
        g.articulatedImpulse,g.articulatedTorque=nil,nil
        g.articulatedForce=grabVector(g.articulatedForce,0,0,0)
      else
        g.articulatedForce=grabVector(g.articulatedForce,data[at+5],data[at+6],data[at+7])
        g.articulatedImpulse=grabImpulse(g.impulseStorage,g.articulatedImpulse,data[at+8],data[at+9],data[at+10])
        g.articulatedTorque=grabImpulse(g.torqueStorage,g.articulatedTorque,data[at+14],data[at+15],data[at+16])
        g.impulseStorage,g.torqueStorage=g.articulatedImpulse,g.articulatedTorque
      end
      if reaction==0 then holdControls=true end
    elseif mode==2 then
      g.articulatedForce,g.articulatedImpulse,g.articulatedTorque=nil,nil,nil
      g.nativeReaction,g.nativeVelocity=nil,nil
      if strength==0 then
        g.sharedForce=grabVector(g.sharedForce,0,0,0);g.sharedImpulse=nil
      else
        g.sharedForce=grabVector(g.sharedForce,data[at+5],data[at+6],data[at+7])
        g.sharedImpulse=grabImpulse(g.impulseStorage,g.sharedImpulse,data[at+8],data[at+9],data[at+10])
        g.impulseStorage=g.sharedImpulse
      end
    else
      g.articulatedForce,g.articulatedImpulse,g.articulatedTorque=nil,nil,nil
      g.sharedForce,g.sharedImpulse=nil,nil
      if mode==1 then
        g.nativeReaction=true
        g.nativeVelocity=grabVector(g.nativeVelocity,data[at+5],data[at+6],data[at+7])
      elseif mode==4 then g.nativeReaction=false;g.nativeVelocity=nil
      else g.nativeReaction=nil;g.nativeVelocity=nil;holdControls=true end
    end
    points[index]=g
    at=at+width
  end
  group.points,group.pointCount=points,count
  if power then
    local tow=group.tow
    if not tow then tow={};group.tow=tow end
    tow.power,tow.traction=power,traction
  else group.tow=nil end
  group.holdControls=holdControls
  group.untilTime=lifetime+0.5
  return true
end

end

-- One-shot external shockwave impulse. Traffic velocity uses metres/50 seconds.
function M.applyTrafficExplosionImpulse(id,dvx,dvy,dvz,dtx,dty,dtz)
  local job=trafficJobById[id]
  if not job or job.paused then return false end
  local v=job.state.moveSpeed
  v.x=v.x+dvx;v.y=v.y+dvy;v.z=v.z+dvz
  local t=job.state.turnSpeed
  t.x=t.x+dtx;t.y=t.y+dty;t.z=t.z+dtz
  sleepWake(job,'other')
  return true
end

-- Remove only one logical car. Keep the other jobs, their physics state,
-- and the carrier controller alive. Runs between trafficPoolTick calls.
local function removeTrafficJob(jobId)
  jobId=math.floor(tonumber(jobId) or -1)
  if not trafficJobById[jobId] then return false end
  trafficJobById[jobId]=nil
  for i=#trafficJobs,1,-1 do
    if trafficJobs[i].id==jobId then table.remove(trafficJobs,i);break end
  end
  if trafficJobId==jobId then
    state=nil;agent=nil;car=nil;neighbors=nil;contacts=nil;trafficJobId=-1
  end
  return true
end

-- Called immediately after addTrafficJob by the GELua bridge. Wheel centers,
-- extents and radii are native converter vehicle.json metadata.
local function setTrafficVehicleGeometry(jobId,geometry)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or type(geometry)~="table" then return false end
  local wheels=geometry.wheels
  if type(wheels)~="table" or #wheels~=4 then return false end
  local resolved={}
  for i=1,4 do
    local p=wheels[i]
    if type(p)~="table" or not tonumber(p[1]) or not tonumber(p[2]) or not tonumber(p[3]) then return false end
    resolved[i]=V.new(tonumber(p[1]),tonumber(p[2]),tonumber(p[3]))
  end
  sleepWake(job,'other') -- wheel geometry invalidates settled contacts
  job.wheelLocals=resolved
  local r=tonumber(geometry.radius)
  if not r or r<0.1 then return false end
  job.wheelRadius=r
  job.car.wheelRadii={}
  for i=1,4 do
    job.car.wheelRadii[i]=math.max(0.1,tonumber(geometry.radii and geometry.radii[i]) or job.wheelRadius)
  end
  if not tonumber(geometry.halfWidth) or tonumber(geometry.halfWidth)<=0 then return false end
  job.car.halfWidth=tonumber(geometry.halfWidth)
  if not tonumber(geometry.halfHeight) or tonumber(geometry.halfHeight)<=0 then return false end
  job.car.halfHeight=tonumber(geometry.halfHeight)
  job.car.chassisBottomExtent=tonumber(geometry.chassisBottomExtent) or job.car.halfHeight
  job.car.chassisTopExtent=tonumber(geometry.chassisTopExtent) or job.car.halfHeight
  if not tonumber(geometry.frontExtent) or tonumber(geometry.frontExtent)<=0 then return false end
  job.car.frontExtent=tonumber(geometry.frontExtent)
  if not tonumber(geometry.rearExtent) or tonumber(geometry.rearExtent)<=0 then return false end
  job.car.rearExtent=tonumber(geometry.rearExtent)
  drivingProfile.configure(job.car,resolved)
  trafficAI.prepareRoute(job.agent,job.car)
  trafficAI.resetDecision(job.agent)
  job.car.collisionRadius=nil -- recompute only when authored geometry changes
  return true
end

-- The carrier hosts multiple independent cars. Never reuse another car's handling
-- for catalog vehicles; each logical job owns its converted GTA SA handling.
local function setTrafficVehicleHandling(jobId,line)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or type(line)~='string' then return false end
  local source,err=physics.parseHandlingLine(line)
  if not source then return false end
  local converted=physics.convertHandlingToGameUnits(source)
  local old=job.state
  if not old then return false end
  local new=physics.newState(converted,old.pos,old.forward,old.up)
  new.moveSpeed=old.moveSpeed
  new.surfaceAdhesion=old.surfaceAdhesion
  job.state=new
  job.car.state=new
  drivingProfile.configure(job.car,job.wheelLocals)
  trafficAI.prepareRoute(job.agent,job.car)
  trafficAI.resetDecision(job.agent)
  sleepWake(job,'other') -- handling reconfiguration invalidates physical rest
  job.physicsSleeping=false
  if not job.car.parkedStatus then job.wakeGroundPending=false end
  job.sleepAiAccumulator=0;job.sleepWakeRequested=nil
  return true
end

local function activateTrafficPool()
  mode="trafficPool"
  accumulator=0
  enabled=true
  reportTimer=((vehicleId >= 0 and vehicleId or 0) % 10) * (TRAFFIC_REPORT_PERIOD / 10)
  return #trafficJobs
end

local function withTrafficJob(jobId, fn, ...)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job then return false end
  loadTrafficJob(job)
  mode="traffic"
  fn(...)
  saveTrafficJob(job)
  mode="trafficPool"
  return true
end

-- Only the selected job is manual. This is also safe while GELua holds
-- Vehicle jobs retain independent physics state.
-- Per-job simulation pause. Keep the job in the pool and its body in the
-- neighbor index; only its own integration/AI stops. No worker-wide clock gate.
local function setTrafficPausedJob(jobId,paused,px,py,pz,rx,ry,rz,fx,fy,fz,ux,uy,uz)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or not job.state then return false end
  local s=job.state
  if px~=nil then
    s.pos.x,s.pos.y,s.pos.z=px,py,pz
    s.right.x,s.right.y,s.right.z=rx,ry,rz
    s.forward.x,s.forward.y,s.forward.z=fx,fy,fz
    s.up.x,s.up.y,s.up.z=ux,uy,uz
  end
  job.grabConstraint=nil
  job.paused=paused==1 or paused==true
  job._stallWatch=nil
  sleepWake(job,'other') -- explicit pause/reposition, not an AI/contact wake
  job.physicsSleeping=false;job.sleepAiAccumulator=0
  job.wakeGroundPending=not job.paused and job.car.parkedStatus~=nil;job.sleepWakeRequested=nil
  job.lodAccum=0
  for _,v in ipairs({s.moveSpeed,s.turnSpeed,s.frictionMoveSpeed,s.frictionTurnSpeed}) do
    if v then v.x,v.y,v.z=0,0,0 end
  end
  s.gasPedal=0;s.brakePedal=0;s.handbrake=false
  if s.wheelTreadSpeeds then for i=1,4 do s.wheelTreadSpeeds[i]=0 end end
  s._envTireSlipMps=0
  s._envTireSlipLockMps=0
  s._envTireSlipLateralMps=0
  s._envTireSlipSpinMps=0
  job.controls={drive=0,brake=0,steer=0,handbrake=false}
  -- An old route request remains irrelevant while paused; a later AI update
  -- can request a fresh route from the stationary pose if needed.
  if job.paused then
    job.trafficNeedsRoute=false
    if job.agent then trafficAI.resetDecision(job.agent) end
    -- V190 contact pairs are transient; a paused job is omitted from the
    -- chassis sweep. There is no persistent chassis-contact list to clear.
  end
  return true
end

-- A restarted physical carrier must recover the logical recycle generation.
-- It is set after addTrafficJob and before pool activation; no simulation reset.
local function setTrafficPopulationEpochJob(jobId,epoch)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job then return false end
  job._sleepPoseAt=nil
  job.grabConstraint=nil
  job.populationEpoch=math.max(0,math.floor(tonumber(epoch) or 0))
  colPhysics.clearAtlasComponents(job.car.collision)
  interactionEvents.reset(job)
  job._waterSurfaces=nil;job._waterReceivedAt=nil
  job.groundEvidenceSerial=0;job.worldEvidenceSerial=0
  job.staticWorldHits=nil
  return true
end

-- V164: Reset one existing logical job in place. Geometry, converted handling,
-- VLUA carrier, material resources and other jobs are retained. One epoch is
-- sent in every pose to reject buffered pre-recycle batches in GELua.
local function repositionTrafficJob(jobId,epoch,rawPath,px,py,pz,fx,fy,fz,cruise,index,parkedStatus)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or not job.state then return false end
  epoch=math.floor(tonumber(epoch) or 0)
  if epoch<=(job.populationEpoch or 0) then return false end
  local path=unpackPath(rawPath)
  if #path<3 and #path~=0 then return false end
  local f=V.norm(V.new(finite(fx,0),finite(fy,1),0))
  if V.lenSq(f)<0.5 then return false end
  local old=job.state
  local new=physics.newState(old.handling,V.new(finite(px,0),finite(py,0),finite(pz,0)),f,V.new(0,0,1))
  new.surfaceAdhesion=old.surfaceAdhesion
  job.state=new
  job.car.state=new
  job.noMotionThrottleSeconds=0
  job._stallWatch=nil;job._finalDrive=0;job._finalBrake=0;job._finalSteer=0;job._finalHandbrake=false
  job.agent=trafficAI.newAgent(path,clamp(math.floor(tonumber(index) or 2),2,math.max(2,#path)),
    {cruiseMps=cruise or 13.5,routeIsRoad=#path>=2 and not (parkedStatus and parkedStatus~=0)})
  trafficAI.prepareRoute(job.agent,job.car)
  job.car._junctionAgent=job.agent
  job.neighbors={};job.contacts=nil
  job.geWheelGround=nil;job.geBodyGround=nil;job.geGroundValid=false;job.geGroundUpdatedAt=-1e9
  job.groundEvidenceSerial=0;job.worldEvidenceSerial=0
  job.staticWorldHits=nil
  job.geGroundPoint=V.new(0,0,0);job.geGroundNormal=V.new(0,0,1)
  job.groundPoint=V.new(new.pos.x,new.pos.y,new.pos.z-SPAWN_CLEARANCE)
  job.groundNormal=V.new(0,0,1);job.groundTick=-999
  job.trafficNeedsRoute=false;job.trafficGroundMode=0
  job.trafficSeq=0;job.simTime=0;job.lodAccum=0;job.lastAllowedSpeed=0
  job.lastProximity=1;job.lastThreatId=-2;job.lastBraking=false;job.lastFollowCoasting=false
  job.car.parkedStatus=parkedStatus~=0 and parkedStatus or nil
  job.manualEnabled=false;job.car._junctionManual=false;job.car._narrowManualPath=nil;job.manualControls={drive=0,brake=0,steer=0,handbrake=false}
  job.grabConstraint=nil
  job.paused=false;job.manualDisabled=#path==0;job.waterDisabled=false;job.disabled=job.manualDisabled;job.car.disabled=job.disabled;job.populationEpoch=epoch
  colPhysics.clearAtlasComponents(job.car.collision)
  -- TEMP until native player-to-traffic collision ownership is wired:
  -- suppress ambient righting on the worker without changing GE _playerInteracted,
  -- which additionally gates population/recycling and must stay independent.
  interactionEvents.reset(job)
  job._waterSurfaces=nil;job._waterReceivedAt=nil
  job.simplePathOnly=false;job.trafficPhysicalEligible=true
  sleepWake(job,'other') -- recycled world pose invalidates the old sleep
  job.physicsSleeping=false;job.sleepAiAccumulator=0
  job.wakeGroundPending=job.car.parkedStatus~=nil;job.sleepWakeRequested=nil
  return true
end

-- GE owns all water observation. Worker receives only five scalar surfaces.
function M.setTrafficWaterJob(jobId,epoch,surfaces)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or not (job.playerInteracted or job.waterDisabled) or job.populationEpoch~=tonumber(epoch) or type(surfaces)~='table' then return false end
  local values={}
  for i=1,5 do
    local z=tonumber(surfaces[i])
    values[i]=z and z>-1e6 and z<1e6 and z or false
  end
  job._waterSurfaces=values
  job._waterReceivedAt=lifetime
  return true
end
function M.forceTrafficPlayerInteracted(jobId,epoch)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or job.populationEpoch~=tonumber(epoch) then return false end
  -- The existing five-second interaction policy also gates collision damage.
  require('controller/envTrafficCarrier/physics/interactionPolicy').arm(job,lifetime)
  job._waterSurfaces=nil
  job._waterReceivedAt=nil
  job.sleepWakeRequested='authority'
  return true
end

function M.setTrafficPermanentPlayerInteracted(jobId,epoch,enabled)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job or job.populationEpoch~=tonumber(epoch) then return false end
  require('controller/envTrafficCarrier/physics/interactionPolicy').setPermanent(job,enabled==1 or enabled==true)
  job._waterSurfaces=nil
  job._waterReceivedAt=nil
  if enabled==1 or enabled==true then job.sleepWakeRequested='authority' end
  return true
end

function M.setTrafficRollRecoveryLockedJob(jobId)
  local job=assert(trafficJobById[math.floor(tonumber(jobId) or -1)],'Missing EnvTraffic rollover-lock job')
  return interactionEvents.lockRollRecovery(job)
end

function M.setTrafficDisabledJob(jobId,value)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job then return false end
  job.manualDisabled=value==1 or value==true or (#job.agent.path==0 and not job.manualEnabled)
  job.disabled=job.manualDisabled or job.waterDisabled
  job.car.disabled=job.disabled
  job._finalDrive=0;job._finalBrake=0;job._finalSteer=0;job._finalHandbrake=false
  job.noMotionThrottleSeconds=0
  job.sleepWakeRequested='authority'
  job._idleJitterAnchor=nil
  if job.disabled then
    trafficAI.resetDecision(job.agent)
    job.agent._rerouteRequest=nil
  end
  return true
end

local function setTrafficManualJob(jobId,enabled,drive,brake,steer,handbrake)
  local job=trafficJobById[math.floor(tonumber(jobId) or -1)]
  if not job then return false end
  job.manualEnabled=enabled==1 or enabled==true
  if job.car then
    job.car._junctionManual=job.manualEnabled
    if not job.manualEnabled then
      job.car._narrowManualPath=nil
      -- Route-free jobs cannot be autonomous, even at the queued authority boundary.
      if #job.agent.path==0 then M.setTrafficDisabledJob(job.id,true) end
    end
  end
  local c=job.manualControls or {}
  job.manualControls=c
  c.drive=clamp(tonumber(drive) or 0,-1,1)
  c.brake=clamp(tonumber(brake) or 0,0,1)
  c.steer=clamp(tonumber(steer) or 0,-1,1)
  c.handbrake=handbrake==1 or handbrake==true
  if job.manualEnabled then
    if job.car.parkedStatus then job.car.parkedStatus=32 end
    job.sleepWakeRequested='manual'
    trafficAI.resetDecision(job.agent)
    job.car._idleHold=0
  end
  return true
end

local function setTrafficRouteJob(jobId,raw,attemptId)
  local ok=withTrafficJob(jobId,setTrafficRoute,raw,attemptId)
  if ok then trafficJobById[math.floor(tonumber(jobId) or -1)]._sleepPoseAt=nil end
  return ok
end
-- One event-only response to a GELua detour search, not per-frame telemetry.
-- A rejected detour keeps the old route intact, drops the request latch and
-- schedules a bounded retry instead of leaving the worker pending forever.
-- Control message sent once when changed; NOT a per-job or per-tick packet.
-- On a recycled/new worker, GELua pushes the current value at configuration.
local function setTrafficDecisionTimingPercent(percent)
  return decisionTempo.setPercent(percent)
end

local function setTrafficDetourResultJob(jobId,attemptId,reason,backoff)
  return withTrafficJob(jobId,function()
    if not agent or not agent._rerouteRequest then return end
    local seq=math.floor(tonumber(attemptId) or 0)
    if seq<= (agent._rerouteAckSeq or 0) then return end
    agent._rerouteAckSeq=seq
    local laneOnly=agent._rerouteRequest==3
    agent._rerouteOutcome=laneOnly and 'lane_failed' or 'failed'
    agent._rerouteOutcomeReason=tostring(reason or 'detour_rejected'):sub(1,80)
    -- The road-graph says there is no branch BEFORE the same blocker.
    -- The identical search cannot succeed until we move, reroute or face
    -- another blocker. Record the terminal result only on its rare ACK.
    if agent._rerouteOutcomeReason=='no_reachable_alternate_junction_before_blockage'
        and agent._rerouteStall then
      local d=agent._rerouteStall
      d.failedBlocker=agent._rerouteBlocker
      d.failedPath=agent.path
    end
    agent._rerouteRequest=nil
    agent._reroutePendingSeconds=0
    if laneOnly then
      if agent._rerouteOutcomeReason~='lane_geometry_incompatible' then agent._laneAttemptEdge=nil end
    else
      agent._rerouteBackoffUntil=(agent._simClock or 0)+math.max(decisionTempo.seconds(4),math.min(decisionTempo.seconds(20),tonumber(backoff) or decisionTempo.seconds(6)))
      if agent._rerouteStall then agent._rerouteStall.time=0 end
    end
    trafficNeedsRoute=false
    trafficJobById[trafficJobId]._sleepPoseAt=nil
  end)
end
local function setTrafficNeighborsJob(jobId,raw) return withTrafficJob(jobId,setTrafficNeighbors,raw) end
local function setTrafficGroundJob(jobId,px,py,pz,nx,ny,nz) return withTrafficJob(jobId,setTrafficGround,px,py,pz,nx,ny,nz) end
local function setTrafficGroundSamplesJob(row) return withTrafficJob(row[1],setTrafficGroundSamples,row) end

-- Native signal state broadcast from GELua. 0 = no currently blocking
-- signal. This does NOT write controls or change the vehicle's physics mode.
local function setTrafficSignalsBatch(rows)
  for _,r in ipairs(rows or {}) do
    local job=trafficJobById[r[1]]
    if job and job.agent then
      if r[2]==1 or r[2]==2 then
        local sig=job.agent.signalControl or {}
        sig.action=r[2];sig.x=r[3];sig.y=r[4]
        sig.dx=r[5];sig.dy=r[6]
        job.agent.signalControl=sig
      else
        job.agent.signalControl=nil
      end
    end
  end
end

-- Each logical traffic job owns its own physical/AI cadence. No worker-wide
-- step-rate change is allowed: a worker can host near and far vehicles together.
local function setTrafficRatesBatch(raw,positions,focusId,manualRoads)
  M._narrowRoadPass.setPlayers(positions,lifetime,focusId)
  for _,r in ipairs(manualRoads) do
    local job=trafficJobById[r[1]]
    if job and job.populationEpoch==r[2] and job.manualEnabled then
      local c=job.car
      if r[3] then
        local path=c._narrowManualPath
        if not path or path[1].roadNode~=r[11] or path[2].roadNode~=r[12] then
          path={{roadNode=r[11],roadPos=V.new(r[3],r[4],r[5]),radius=r[6],laneCount=2,laneOptions=1},
            {roadNode=r[12],roadPos=V.new(r[7],r[8],r[9]),radius=r[10],laneCount=2,laneOptions=1}}
          M._narrowRoadPass.prepare(path)
          c._narrowManualPath=path
        end
      else c._narrowManualPath=nil end
    end
  end
  for _,r in ipairs(raw or {}) do
    local job=trafficJobById[math.floor(tonumber(r[1]) or -1)]
    if job then
      local hz=(tonumber(r[2]) or 30)<=20 and 20 or 30
      -- GE independently controls decision detail and chassis contact ownership.
      -- Offscreen 15-50 m jobs run avoidance-aware AI without physical contacts.
      -- Older 3-field packets preserve the previous combined admission behavior.
      local simple=r[3]==1
      job.trafficPhysicalEligible=(r[4]==nil) and not simple or r[4]==1
      if job.simplePathOnly~=simple then
        job._sleepPoseAt=nil
        job.simplePathOnly=simple
        if simple and job.agent then
          trafficAI.resetDecision(job.agent)
          job.agent.signalControl=nil
        end
      end
      if job.rateHz~=hz then
        job.rateHz=hz
        job.lodAccum=0  -- avoid double-integrating a partial step on transition
      end
    end
  end
end

local function setTrafficGroundBatch(raw)
  local pt=trafficProfilerEnabled and profileNow() or nil
  for _,p in ipairs(raw or {}) do
    setTrafficGroundSamplesJob(p)
  end
  if pt then
    local seconds=profileNow()-pt
    profileStats.groundInput=profileStats.groundInput+seconds
    if seconds>=0.0005 then spikeRecord(2,seconds*1000,0,0,0,nil) end
  end
end

-- V278 authored-COL static geometry contacts (GE-owned ray queries).
local function setTrafficStaticWorldBatch(rows)
  for i=1,#rows do
    local row=rows[i]
    local job=trafficJobById[row[1]]
    if job and evidenceABI.admitWorld(job,row) then
      job.staticWorldHits=row[evidenceABI.world.hits]
      job.worldEvidenceAt=lifetime
      if #job.staticWorldHits>0 and job.physicsSleeping then sleepWake(job,'other') end
    end
  end
end

local function setTrafficNeighborsBatch(raw,parkedProxies)
  local pt=trafficProfilerEnabled and profileNow() or nil
  for _,p in ipairs(raw or {}) do setTrafficNeighborsJob(p[1],p[2]) end
  if parkedProxies and #parkedProxies>0 then
    for _,job in ipairs(trafficJobs) do
      if not job.paused and job.car.parkedStatus and job.physicsSleeping and not job.sleepWakeRequested
          and physicalSleep.approachingParked(job.state,job.car,parkedProxies) then
        job.sleepWakeRequested='approach'
      end
    end
  end
  if pt then
    local seconds=profileNow()-pt
    profileStats.neighborInput=profileStats.neighborInput+seconds
    if seconds>=0.0005 then spikeRecord(3,seconds*1000,0,0,0,nil) end
  end
end

-- V191: car AI shares this worker with every authoritative traffic body.
-- Gather live nearby poses instead of relying on the 5Hz GELua report of
-- positions that may be stale during close following and bumper contact.
-- Reuse each job's result array; retain the original player proxy if present.
local spatialNeighbors=require('controller/envTrafficCarrier/ai/spatialNeighbors')
local function localTrafficNeighbors(job)
  if not job or not job.state then return neighbors or {} end
  local scanStart=spikeContext and profileNow() or nil
  if spikeContext then spikeContext.neighborCalls=spikeContext.neighborCalls+1 end
  local out,checks=spatialNeighbors.collect(job)
  if spikeContext then spikeContext.neighborChecks=spikeContext.neighborChecks+checks end
  if scanStart then
    spikeContext.neighborMs=spikeContext.neighborMs+(profileNow()-scanStart)*1000
  end
  return out
end
local function trafficTick(profileSample,stepDt)
  stepDt=stepDt or STEP
  if not state or not agent then return end
  local job=trafficJobById[trafficJobId]
  if job then
    agent._diagCapture=trafficRecorder.active
    if trafficRecorder.active then trafficRecorder.beginJob(job) end
  end
  if job and job.grabConstraint and lifetime>=job.grabConstraint.untilTime then job.grabConstraint=nil end
  if job and job.physicsSleeping then
    -- Stable pose is authoritative; zero world probes, tire/suspension work,
    -- gravity, roll recovery, and regular traffic AI on sleeping ticks.
    -- Driver intent is checked only twice/second. Neighbor packets and exact
    -- player contact can interrupt the sleep asynchronously between ticks.
    local forced=job.sleepWakeRequested or job.manualEnabled
    if not forced and job.disabled then
      sleepReside(job,stepDt)
      trafficSimTime=trafficSimTime+stepDt;ticks=ticks+1
      if trafficProfilerEnabled then profileStats.deepSleepTicks=profileStats.deepSleepTicks+1 end
      return
    end
    if not forced then
      job.sleepAiAccumulator=(job.sleepAiAccumulator or 0)+stepDt
      if job.sleepAiAccumulator+1e-8<physicalSleep.AI_WAKE_PERIOD then
        sleepReside(job,stepDt)
        trafficSimTime=trafficSimTime+stepDt;ticks=ticks+1
        if trafficProfilerEnabled then profileStats.deepSleepTicks=profileStats.deepSleepTicks+1 end
        return
      end
      local decisionDt=job.sleepAiAccumulator
      job.sleepAiAccumulator=0
      job._sleepPoseAt=nil
      local controls=(job.simplePathOnly and trafficAI.updateSimplePath or trafficAI.update)(agent,car,not job.simplePathOnly and localTrafficNeighbors(job) or nil,decisionDt)
      if trafficProfilerEnabled then
        profileStats.deepSleepAiChecks=profileStats.deepSleepAiChecks+1
      end
      if job then
        job._finalDrive=controls.drive or 0;job._finalBrake=controls.brake or 0
        job._finalSteer=controls.steer or 0;job._finalHandbrake=(not not controls.handbrake)
      end
      lastAllowedSpeed=agent.lastAllowedSpeed or 0
      lastProximity=agent.lastProximity or 1
      lastThreatId=agent.lastThreatId or -2
      lastBraking=(not not agent.braking)
      lastFollowCoasting=agent.coastingForLead==true
      -- SR28: route requests are IPC intent, not a reason to wake physics.
      -- Publish from the 2 Hz sleeping AI branch BEFORE its zero-throttle
      -- early return.  No additional queries or worker-to-GE messages.
      if agent._rerouteRequest then
        trafficNeedsRoute=agent._rerouteRequest==3 and 3 or 2
      elseif (trafficNeedsRoute==2 or trafficNeedsRoute==3) then
        trafficNeedsRoute=false
      end
      if trafficNeedsRoute~=2 and trafficNeedsRoute~=3 and agent.path
          and #agent.path>=2 and (agent.pathIndex or 2)>=#agent.path-2 then
        trafficNeedsRoute=true
      end
      -- No physically unsupported wake from a green signal alone; the AI's
      -- actual acceleration/reverse intent is the authoritative wake request.
      if physicalSleep.wantsToMove(controls) then forced='throttle' end
      if not forced then
        sleepReside(job,stepDt)
        trafficSimTime=trafficSimTime+stepDt;ticks=ticks+1
        if trafficProfilerEnabled then profileStats.deepSleepTicks=profileStats.deepSleepTicks+1 end
        return
      end
    end
    if forced==true then forced='manual' end
    if forced~='throttle' and forced~='manual' then forced='other' end
    sleepWake(job,forced)
    job.sleepWakeRequested=nil
    job.sleepAiAccumulator=0
    job.wakeGroundPending=true
    car._idleHold=0;car._idleSupportZ=nil;car._idleGroundWheels=nil
  end
  -- At a wake boundary, never simulate gravity or suspension against stale
  -- (<0.35s) or missing terrain; wait until GE sends an authoritative sample.
  if job and job.wakeGroundPending then
    job._finalDrive=0;job._finalBrake=0;job._finalSteer=0;job._finalHandbrake=false
    trafficSimTime=trafficSimTime+stepDt;ticks=ticks+1
    return
  end
  local lightInput
  lightInput=trafficLightInput()
  if lightInput then lightInput.collision=car and car.collision end
  if job and not lightInput then job.bodyGroundContacts=0 end
  local controls
  if job and job.grabConstraint and job.grabConstraint.holdControls then
    controls=job.grabConstraint.controls
    lastAllowedSpeed=0;lastProximity=1;lastThreatId=-2
    lastBraking=false;lastFollowCoasting=false;trafficNeedsRoute=false
  elseif job and job.disabled then
    controls=job.disabledControls
    controls.handbrake=job.manualEnabled and job.manualControls.handbrake or false
    lastAllowedSpeed=0;lastProximity=1;lastThreatId=-2
    lastBraking=controls.handbrake;lastFollowCoasting=false
    trafficNeedsRoute=false
  elseif job and job.car.parkedStatus and not job.manualEnabled then
    controls=job.disabledControls
    controls.handbrake=true
    lastAllowedSpeed=0;lastProximity=1;lastThreatId=-2
    lastBraking=false;lastFollowCoasting=false;trafficNeedsRoute=false
  elseif job and job.manualEnabled then
    controls=job.manualControls
    -- Manual inputs still use the normal handling/suspension/physics solver.
    -- The AI is not evaluated and cannot overwrite steering or throttle.
    lastAllowedSpeed=0
    lastProximity=1
    lastThreatId=-2
    lastBraking=controls.brake>0.10 or controls.handbrake
    lastFollowCoasting=false
    trafficNeedsRoute=false
    car._idleHold=0
  else
    if profileSample then
      local t=profileNow()
      local nearby=not job.simplePathOnly and localTrafficNeighbors(job) or nil
      local afterNeighbors=profileNow()
      controls=(job.simplePathOnly and trafficAI.updateSimplePath or trafficAI.update)(agent,car,nearby,stepDt)
      local done=profileNow()
      profileStats.ai=profileStats.ai+(done-t)
      profileStats.aiNeighbor=profileStats.aiNeighbor+(afterNeighbors-t)
      profileStats.aiDriver=profileStats.aiDriver+(done-afterNeighbors)
    else
      controls=(job.simplePathOnly and trafficAI.updateSimplePath or trafficAI.update)(agent,car,not job.simplePathOnly and localTrafficNeighbors(job) or nil,stepDt)
    end
    if agent._rerouteRequest then trafficNeedsRoute=agent._rerouteRequest==3 and 3 or 2
    elseif (trafficNeedsRoute==2 or trafficNeedsRoute==3) then trafficNeedsRoute=false end
    lastAllowedSpeed = agent.lastAllowedSpeed or 0
    lastProximity = agent.lastProximity or 1
    lastThreatId = agent.lastThreatId or -2
    lastBraking = (not not agent.braking)
    lastFollowCoasting = agent.coastingForLead==true
  end
  -- Applied controls are shared by traffic replay and optional stall diagnostics.
  if job then
    job._finalDrive=controls.drive or 0;job._finalBrake=controls.brake or 0
    job._finalSteer=controls.steer or 0;job._finalHandbrake=(not not controls.handbrake)
  end
  -- Observe the actual control intent. This diagnoses a car that
  -- is asking to accelerate but hasn't moved for three simulated seconds,
  -- WITHOUT assuming the solver is necessarily the fault. No IPC added.
  if job then
    local requestingMotion=not job.manualEnabled
      and not (agent and agent._routeEndHold)
      and (lastAllowedSpeed or 0)>1.25
      and (controls.drive or 0)>0.30 and (controls.brake or 0)<0.10
      and not controls.handbrake
    if requestingMotion then
      local v=state.moveSpeed
      -- Worker moveSpeed is stored in game-tick units (50 ticks/s).
      -- Compare squared velocity only when throttle intent qualifies.
      requestingMotion=v.x*v.x+v.y*v.y+v.z*v.z<0.000036
    end
    job.noMotionThrottleSeconds=requestingMotion
      and math.min(30,(job.noMotionThrottleSeconds or 0)+stepDt) or 0
  end
  if trafficProfilerEnabled then
    if agent.lastPredictionReused then profileStats.aiSkipped=profileStats.aiSkipped+1
    else profileStats.aiEvaluated=profileStats.aiEvaluated+1 end
  end
  -- A fully supported, genuinely settled, worker-owned car in a traffic jam
  -- needs traffic decisions, but no repeated gravity/tire/drivetrain solve.
  -- Immediate wake on traffic clearance, unstable movement or changed support.
  local v,w=state.moveSpeed,state.turnSpeed
  local supported=0
  if contacts then
    for i=1,4 do if contacts[i] and contacts[i].hit then supported=supported+1 end end
  end
  local hasBodyGround=false
  if geBodyGround then
    for i=1,4 do if geBodyGround[i] and geBodyGround[i].hit then hasBodyGround=true;break end end
  end
  local bodySupported=car and car.collision and job and (job.bodyGroundContacts or 0)>0
  local roofSupported=state.up.z<-.55 and bodySupported and hasBodyGround
  local grounded=(trafficGroundMode==2 and geWheelGround and (geGroundValid or hasBodyGround)
    and lifetime-geGroundUpdatedAt<=GE_GROUND_STALE) or roofSupported
  -- Braking and speed-cap state are not physical wake demands. Parked queues
  -- may legitimately have released their brake despite still being supported
  -- and exactly motionless. Only actual drive/reverse intent blocks sleeping.
  local driverWantsMove=physicalSleep.wantsToMove(controls)
  local canRest=not (job and (job.manualEnabled or job.playerInteracted or job.waterDisabled or job.grabConstraint))
    and grounded and (supported>=3 or bodySupported) and not driverWantsMove
  local motionQuiet=canRest and physicalSleep.motionQuiet(state,job) or false
  if roofSupported and not driverWantsMove then
    local linear=math.sqrt(v.x*v.x+v.y*v.y+v.z*v.z)*50
    local angular=math.sqrt(w.x*w.x+w.y*w.y+w.z*w.z)*50
    if linear<.65 and angular<.7 then
      car._roofRestAge=(car._roofRestAge or 0)+stepDt
      if car._roofRestAge>.4 then
        local damping=math.exp(-(2+10*math.min(1,(car._roofRestAge-.4)/.9))*stepDt)
        v.x,v.y,v.z=v.x*damping,v.y*damping,v.z*damping
        w.x,w.y,w.z=w.x*damping,w.y*damping,w.z*damping
      end
    else car._roofRestAge=0 end
  else
    car._roofRestAge=0
  end
  local stable=canRest and motionQuiet
  -- Count the FIRST failing eligibility check per worker tick, allowing the
  -- next real profile to distinguish terrain gaps from residual tire jitter.
  if trafficProfilerEnabled then
    local reason
    if job and job.manualEnabled then reason='idleRejectedDriver' end
    if not reason and not grounded then reason='idleRejectedGround' end
    if not reason and supported<3 and not bodySupported then reason='idleRejectedSupport' end
    if not reason and driverWantsMove then reason='idleRejectedDriver' end
    if not reason and not motionQuiet then reason='idleRejectedMotion' end
    if reason then profileStats[reason]=profileStats[reason]+1 end
  end
  if stable then
    local validWheels=0
    for i=1,4 do
      local g=geWheelGround and geWheelGround[i]
      if g and g.hit then validWheels=validWheels+1 end
      local oldZ=car._idleGroundWheels and car._idleGroundWheels[i]
      if oldZ~=nil then
        local missing=not g or not g.hit
        if missing~=(oldZ==false) then stable=false
        elseif not missing and math.abs(g.z-oldZ)>0.035 then stable=false end
      end
    end
    if (validWheels<3 and not bodySupported) or (car._idleSupportZ and geGroundPoint and math.abs(geGroundPoint.z-car._idleSupportZ)>0.035) then
      stable=false
    end
    if not stable and trafficProfilerEnabled then
      profileStats.idleRejectedSupportChange=profileStats.idleRejectedSupportChange+1
    end
  end
  if stable then
    car._idleHold=(car._idleHold or 0)+stepDt
    if car._idleHold>=physicalSleep.SETTLE_SECONDS then
      if not car._idleSupportZ then
        car._idleSupportZ=geGroundPoint and geGroundPoint.z or state.pos.z
        local heights=car._idleGroundWheels or {};car._idleGroundWheels=heights
        for i=1,4 do
          local g=geWheelGround and geWheelGround[i]
          heights[i]=(g and g.hit) and g.z or false
        end
      end
      -- Preserve settled supports and render pose. Sleep remains latched until
      -- a received contact/impulse or an actual AI throttle request wakes it.
      if job then
        job.physicsSleeping=true
        job._sleepPoseAt=nil
        job.sleepResidence=0
        job.sleepMilestoneIndex=1
        job.sleepAiAccumulator=0
        job.sleepWakeRequested=nil
        if trafficProfilerEnabled and ((controls.brake or 0)<0.25 or lastAllowedSpeed>=0.35) then
          profileStats.deepSleepOldGateBypassed=profileStats.deepSleepOldGateBypassed+1
        end
      end
      if trafficProfilerEnabled then profileStats.deepSleepEntries=profileStats.deepSleepEntries+1 end
      -- Do not extrapolate tiny residual velocities on GELua render frames.
      v.x,v.y,v.z=0,0,0
      w.x,w.y,w.z=0,0,0
      -- Friction integrators are also inert in a true rigid-body sleep;
      -- old subthreshold residuals must not kick the car on its next wake.
      local fv,fw=state.frictionMoveSpeed,state.frictionTurnSpeed
      if fv then fv.x,fv.y,fv.z=0,0,0 end
      if fw then fw.x,fw.y,fw.z=0,0,0 end
      ticks=ticks+1
      trafficSimTime=trafficSimTime+stepDt
      if trafficProfilerEnabled then profileStats.idlePhysicsSkipped=profileStats.idlePhysicsSkipped+1 end
      car._idlePhysicsSkipped=(car._idlePhysicsSkipped or 0)+1
      if not (job and job.car.parkedStatus) and agent.path and #agent.path>=2 and (agent.pathIndex or 2)>=#agent.path-2 then if trafficNeedsRoute~=2 and trafficNeedsRoute~=3 then trafficNeedsRoute=true end end
      return
    end
    if trafficProfilerEnabled then profileStats.idleSettling=profileStats.idleSettling+1 end
  else
    car._idleHold=0
    car._idleSupportZ=nil
    car._idleGroundWheels=nil
    if job then job._idleJitterAnchor=nil end
  end
  if job and job.id==M.worldTrace.activeId() and state then
    state._envWorldTrace=M.worldTrace.record
    M.worldTrace.record('physics_pre',{positionM={state.pos.x,state.pos.y,state.pos.z},
      velocityMps={state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50},
      angularRadS={state.turnSpeed.x*50,state.turnSpeed.y*50,state.turnSpeed.z*50},
      incomingWorldPacket=job.staticWorldHits and #job.staticWorldHits,
      groundFresh=lightInput~=nil})
  end
  if job then job.bodyGroundContacts=0 end
  local worldDamageAuthorized=job~=nil and job.playerInteracted==true
  local rollRecoveryMode=not (job and job.car.parkedStatus and not job.manualEnabled) and interactionEvents.rollRecoveryMode(job) or nil
  local buoyancyStep=nil
  if job and (job.playerInteracted or job.waterDisabled) and job._waterSurfaces
      and lifetime-(job._waterReceivedAt or -1e9)<0.45 then
    local waterSurfaces=job._waterSurfaces
    buoyancyStep=function(st,gtaDt)
      M._buoyancyCore.apply(st,car,gtaDt,function(_,_,_,i) return waterSurfaces[i] end,physics)
    end
  end

  if job and job.grabConstraint then
    for index,g in pairs(job.grabConstraint.points) do
      if index<0 and not g.localAnchor then
        local i=-index
        local c=contacts and contacts[i]
        local sp=g.sphere
        sp[1],sp[2],sp[3],sp[4]=physics.landWheelCoordinates(wheelLocals[i],car.wheelRadii[i],state.handling,c and c.hit and c.compression or nil)
      end
    end
    M._grabSpring.carGroup(state,job.grabConstraint,stepDt)
    rollRecoveryMode=nil
  end
  physics.beginWorldDamage(state,worldDamageAuthorized,worldDamageAuthorized)
  if profileSample then
    local t=profileNow(); buildTrafficContacts(); profileStats.contacts=profileStats.contacts+(profileNow()-t)
    state._envPhysicsMeasure=profileNow
    state._envPhysicsStages=profileStats
    t=profileNow(); physics.step(state,contacts,controls,stepDt*50,lightInput,job and job.staticWorldHits,nil,
      rollRecoveryMode,buoyancyStep); profileStats.physics=profileStats.physics+(profileNow()-t)
    state._envPhysicsMeasure=nil;state._envPhysicsStages=nil
    t=profileNow()
    if lightInput then
      physics.constrainLightTires(state,lightInput.wheels,lightInput.radii,
        lightInput.samples,lightInput.normal,stepDt*50,lightInput.center)
      local wheelDone=profileNow()
      profileStats.postWheel=profileStats.postWheel+(wheelDone-t)
      if car and car.collision then
        local count=physics.constrainCOLGround(state,car.collision,
          lightInput.samples,lightInput.normal,lightInput.center,stepDt*50,lightInput.bodySamples)
        profileStats.postCOLContacts=profileStats.postCOLContacts+count
        if job then job.bodyGroundContacts=count end
        if trafficProfilerEnabled then profileStats.chBodySupports=profileStats.chBodySupports+count end
      end
      profileStats.postCOL=profileStats.postCOL+(profileNow()-wheelDone)
    else profileStats.groundMissing=profileStats.groundMissing+1 end
    profileStats.floor=profileStats.floor+(profileNow()-t)
  else
    buildTrafficContacts()
    physics.step(state,contacts,controls,stepDt*50,lightInput,job and job.staticWorldHits,nil,
      rollRecoveryMode,buoyancyStep)
    if lightInput then
      physics.constrainLightTires(state,lightInput.wheels,lightInput.radii,
        lightInput.samples,lightInput.normal,stepDt*50,lightInput.center)
      if car and car.collision then
        local count=physics.constrainCOLGround(state,car.collision,
          lightInput.samples,lightInput.normal,lightInput.center,stepDt*50,lightInput.bodySamples)
        if job then job.bodyGroundContacts=count end
        if trafficProfilerEnabled then profileStats.chBodySupports=profileStats.chBodySupports+count end
      end
    end
  end
  if job and job.id==M.worldTrace.activeId() and state then
    M.worldTrace.record('physics_post',{positionM={state.pos.x,state.pos.y,state.pos.z},
      velocityMps={state.moveSpeed.x*50,state.moveSpeed.y*50,state.moveSpeed.z*50},
      angularRadS={state.turnSpeed.x*50,state.turnSpeed.y*50,state.turnSpeed.z*50},
      bodyGroundContacts=job.bodyGroundContacts,
      remainingManifoldPoints=state.chassisManifold and #state.chassisManifold.points or 0})
  end
  state._envPreviousBodySupport=job and job.bodyGroundContacts or 0
  if job then
    local worldContacts=state._envWorldDamageContacts
    if worldContacts then
      for i=1,#worldContacts do
        local hit=worldContacts[i]
        local ix,iy,iz=hit[4],hit[5],hit[6]
        interactionEvents.recordSound(job,hit[1],hit[2],hit[3],
          math.sqrt(ix*ix+iy*iy+iz*iz),hit[7],lifetime,hit[8])
        if job.playerInteracted then
          interactionEvents.recordWorld(job,hit[1],hit[2],hit[3],ix,iy,iz,hit[7])
        end
      end
    end
  end
  if job then
    if (job.playerInteracted or job.waterDisabled) and job._waterSurfaces and lifetime-(job._waterReceivedAt or -1e9)<.45 then
      local immersion=state._envWaterImmersion or 0
      local flooded=job.waterDisabled and immersion>.55 or immersion>.76
      if flooded~=job.waterDisabled then
        job.waterDisabled=flooded
        job.disabled=job.manualDisabled or flooded
        job.car.disabled=job.disabled
        job.sleepWakeRequested='authority'
        if job.disabled then
          trafficAI.resetDecision(job.agent)
          job.agent._rerouteRequest=nil
        end
      end
    end
    job.staticWorldHits=nil -- nil on subsequent ticks reuses bounded warm manifold
  end
  ticks = ticks + 1
  trafficSimTime=trafficSimTime+stepDt
  solverPasses = solverPasses + 1
  if not (job and (job.manualEnabled or job.car.parkedStatus)) and agent.path and #agent.path >= 2 and (agent.pathIndex or 2) >= #agent.path - 2 then
    if trafficNeedsRoute~=2 and trafficNeedsRoute~=3 then trafficNeedsRoute = true end
  end
end

-- V190 contact baseline. One simple authored chassis OBB per traffic job.
-- It lives in the SAME pooled VLUA physics loop as the SA handling solver:
-- no extra GELua tick, render object, player shell, or per-contact string IPC.
-- Vehicle positions, speeds and masses below are authoritative worker values.
local collisionOrder={}
M.pairPrediction={enabled=true,seconds=0.033,scale=1,curve=0,squish=0}
function M.setPairPrediction(enabled,ms,scale,curve,squish)
  local cfg=M.pairPrediction
  cfg.enabled=enabled==1 or enabled==true
  cfg.seconds=math.min(0.12,math.max(0,ms*0.001))
  cfg.scale=scale;cfg.curve=curve;cfg.squish=squish
end
local collisionCounters={tested=0,contacts=0,impulses=0,atlasLateralProjected=0,atlasVerticalSkipped=0,
  atlasPredictedHits=0,atlasPredictedManualHits=0,pairPredictedHits=0}
local chassisSample=false
local colManifold={} -- reused by the single VLUA pool solver
-- Snapshot of standalone GELua car. Shared pair solver owns contact math;
-- the reply contains only delta velocities/position, never a forced pose.
local manualCollision=nil
M._auxManualCollision=nil
-- Atlas remains authoritative for the native JBeam. A cold box table and
-- 30 Hz pose snapshots are mirrored only for COL contact detection.
local atlasCollision=nil
local atlasCollisions={} -- JBeam ID -> per-native rigid contact body
local atlasReply={}
local atlasReplyCount=0
local atlasBoxManifold={}
M.depthTrace=require('controller/envTrafficCarrier/diagnostics/crashPenetration')
local atlasNear,atlasNarrow,atlasHits=0,0,0
local atlasManualNear,atlasManualHits=0,0
local manualReply={dvx=0,dvy=0,dvz=0,dtx=0,dty=0,dtz=0,dpx=0,dpy=0,dpz=0,dyaw=0,contacts=0,serial=0,impactRows={}}
M._auxManualReply={dvx=0,dvy=0,dvz=0,dtx=0,dty=0,dtz=0,dpx=0,dpy=0,dpz=0,dyaw=0,contacts=0,serial=0,impactRows={}}
-- V254 opt-in manual collision trace. Zero work beyond one boolean branch when off.
local manualTraceEnabled=false
local manualTraceSession=0
local manualTraceRows={}
local manualTraceDrops=0
local MANUAL_TRACE_ROWS_MAX=256
local function flushManualTrace()
  local n=#manualTraceRows
  if (n==0 and manualTraceDrops==0) or not obj or not obj.queueGameEngineLua then return end
  local payload={}
  for i=1,n do
    local r=manualTraceRows[i]
    local numbers={}
    for k=1,#r do
      local v=tonumber(r[k]) or 0
      if v~=v or v==math.huge or v==-math.huge then v=0 end
      numbers[k]=string.format('%.10g',v)
    end
    payload[i]='{'..table.concat(numbers,',')..'}'
    manualTraceRows[i]=nil
  end
  obj:queueGameEngineLua(string.format(
    'if envTraffic and envTraffic._vluaManualCollisionCapture then envTraffic._vluaManualCollisionCapture(%d,%d,{%s},%d) end',
      vehicleId,manualTraceSession,table.concat(payload,','),manualTraceDrops))
  manualTraceDrops=0
end
local function setManualCollisionCapture(flag,captureSession)
  flag=flag==true or flag==1
  captureSession=math.floor(tonumber(captureSession) or 0)
  if manualTraceEnabled then flushManualTrace() end
  manualTraceEnabled=flag
  manualTraceSession=captureSession
  if not flag and obj and obj.queueGameEngineLua then
    obj:queueGameEngineLua(string.format(
      'if envTraffic and envTraffic._vluaManualCollisionCaptureAck then envTraffic._vluaManualCollisionCaptureAck(%d,%d) end',
      vehicleId,captureSession))
  end
  return true
end
local abs,sqrt,min,max=math.abs,math.sqrt,math.min,math.max
local CONTACT_RESTITUTION=0.10   -- original normal car state elasticity is 0.1
local CONTACT_FRICTION=0.35      -- first-pass tangent limit, not a full surface.dat port
local CONTACT_SLOP=0.025
local CONTACT_CORRECTION=0.65
local CONTACT_MAX_SHIFT=0.65


-- Returns contact point normal (A -> B) and depth or nil on separation.
-- The four axes are the two chassis' horizontal right/forward vectors;
-- vertical extents first reject vehicles on different levels of a road.

-- Collision mirror admission runs on a cold config event, never per tick.
local function clearManualCollisionBody()
  manualCollision=nil
  local r=manualReply
  r.dvx,r.dvy,r.dvz,r.dtx,r.dty,r.dtz,r.dpx,r.dpy,r.dpz=0,0,0,0,0,0,0,0,0
  r.dyaw=0
  r.contacts=0
  r.serial=0
  for i=#r.impactRows,1,-1 do r.impactRows[i]=nil end
end
local function setManualCollisionBody(gen,geometry,hw,hh,front,rear,mass,turnMass,comX,comY,comZ,elasticity,aircraft)
  local shape=colPhysics.validate(geometry)
  if not shape then return false end
  local s={pos=V.new(),right=V.new(1,0,0),forward=V.new(0,1,0),up=V.new(0,0,1),
    moveSpeed=V.new(),turnSpeed=V.new(),centreOfMass=V.new(comX,comY,comZ),
    mass=math.max(1,mass),turnMass=math.max(1,turnMass),elasticity=elasticity or 0.1}
  local c={id=-100000,halfWidth=hw,halfHeight=hh,frontExtent=front,rearExtent=rear,collision=shape}
  local extent=math.max(front,rear)
  c.collisionRadius=math.sqrt(extent*extent+hw*hw)
  for i=1,#shape.spheres do
    local a=shape.spheres[i]
    c.collisionRadius=math.max(c.collisionRadius,math.sqrt(a[1]^2+a[2]^2+a[3]^2)+a[4])
  end
  for i=1,#shape.pairSpheres do
    local a=shape.pairSpheres[i]
    c.collisionRadius=math.max(c.collisionRadius,math.sqrt(a[1]^2+a[2]^2+a[3]^2)+a[4])
  end
  for i=1,#shape.faces do
    local a=shape.faces[i]
    for k=1,9,3 do
      c.collisionRadius=math.max(c.collisionRadius,math.sqrt(a[k]^2+a[k+1]^2+a[k+2]^2))
    end
  end
  c.bodyCollisionRadius=c.collisionRadius
  manualCollision={id=-100000,gen=gen,serial=0,solved=0,stamp=-1e9,
    _full3D=aircraft==1 or aircraft==true,
    state=s,car=c,_colWheelSupport=0,groundPoint=V.new(),groundNormal=V.new(0,0,1),
    visualPose={pos=V.new(),right=V.new(),forward=V.new(),up=V.new()}}
  local reply=manualReply
  reply.dvx,reply.dvy,reply.dvz,reply.dtx,reply.dty,reply.dtz=0,0,0,0,0,0
  reply.dpx,reply.dpy,reply.dpz,reply.contacts,reply.serial=0,0,0,0,0
  reply.dyaw=0
  for i=#reply.impactRows,1,-1 do reply.impactRows[i]=nil end
  return true
end
-- Swap the authored COL shape without recreating the manual contact object.
-- All existing pose, generation, serial, reply, and camera state is retained.
function M._setRegisteredCollisionGeometry(geometry)
  local m=manualCollision
  if not m or not m.car then return false end
  local shape=colPhysics.validate(geometry)
  if not shape then return false end
  local c=m.car
  c.collision=shape
  local extent=math.max(c.frontExtent,c.rearExtent)
  local radius=math.sqrt(extent*extent+c.halfWidth*c.halfWidth)
  for i=1,#shape.spheres do
    local sp=shape.spheres[i]
    radius=math.max(radius,math.sqrt(sp[1]^2+sp[2]^2+sp[3]^2)+sp[4])
  end
  for i=1,#shape.pairSpheres do
    local sp=shape.pairSpheres[i]
    radius=math.max(radius,math.sqrt(sp[1]^2+sp[2]^2+sp[3]^2)+sp[4])
  end
  for i=1,#shape.faces do
    local f=shape.faces[i]
    for k=1,9,3 do
      radius=math.max(radius,math.sqrt(f[k]^2+f[k+1]^2+f[k+2]^2))
    end
  end
  c.collisionRadius=radius
  c.bodyCollisionRadius=radius
  return true
end
local function setManualCollisionPose(gen,seq,
  px,py,pz,rx,ry,rz,fx,fy,fz,ux,uy,uz,mvx,mvy,mvz,tvx,tvy,tvz,wheels,
  gx,gy,gz,nx,ny,nz, vpx,vpy,vpz,vrx,vry,vrz,vfx,vfy,vfz,vux,vuy,vuz,pairPose,rotorPose,componentPacket,fragmentSleeping)
  local m=manualCollision
  if not m or m.gen~=gen or seq<=m.serial then return false end
  m.serial=seq
  m.stamp=lifetime
  m.fragmentSleeping=fragmentSleeping
  local s=m.state
  local p,r,f,u,v,t=s.pos,s.right,s.forward,s.up,s.moveSpeed,s.turnSpeed
  p.x,p.y,p.z=px,py,pz
  r.x,r.y,r.z=rx,ry,rz
  f.x,f.y,f.z=fx,fy,fz
  u.x,u.y,u.z=ux,uy,uz
  v.x,v.y,v.z=mvx,mvy,mvz
  t.x,t.y,t.z=tvx,tvy,tvz
  m._colWheelSupport=wheels
  m.groundPoint.x,m.groundPoint.y,m.groundPoint.z=gx,gy,gz
  m.groundNormal.x,m.groundNormal.y,m.groundNormal.z=nx,ny,nz
  local pose=m.visualPose
  pose.pos.x,pose.pos.y,pose.pos.z=vpx,vpy,vpz
  pose.right.x,pose.right.y,pose.right.z=vrx,vry,vrz
  pose.forward.x,pose.forward.y,pose.forward.z=vfx,vfy,vfz
  pose.up.x,pose.up.y,pose.up.z=vux,vuy,vuz
  -- Only the pair-only support spheres move with spring compression. The
  -- original COL spheres and static/ground-contact geometry never change.
  local car=m.car
  colPhysics.setRotorPose(car.collision,rotorPose)
  colPhysics.setAtlasComponents(car.collision,componentPacket)
  car.collisionRadius=car.bodyCollisionRadius
  if rotorPose then
    local rotor=car.collision.rotorSpec
    local p=rotor.pivot
    car.collisionRadius=math.max(car.collisionRadius,math.sqrt(p.x*p.x+p.y*p.y+p.z*p.z)+rotor.radius+rotor.thickness+rotorPose[4])
  end
  local extra=m.car.collision.pairSpheres
  if pairPose then
    for i=1,#extra do
      local row=pairPose[i]
      if row then extra[i][3],extra[i][4]=row[1],row[2] end
    end
  end
  return true
end

-- Two GELua-authored vehicles may coexist. The worker uses the SAME
-- collision body constructor, pose parser, manifold and impulse solver for
-- both. Swapping slots is synchronous inside this worker's single Lua VM.
function M._withAuxManualSlot(fn,...)
  local primary,primaryReply=manualCollision,manualReply
  manualCollision,manualReply=M._auxManualCollision,M._auxManualReply
  local result=fn(...)
  M._auxManualCollision,M._auxManualReply=manualCollision,manualReply
  manualCollision,manualReply=primary,primaryReply
  return result
end
-- GELua collision bodies are uniquely owned by registered entity IDs.
M._registeredManual={}
M._registeredIdsCache={}
M._registeredIdsDirty=true
function M._registeredIds()
  if M._registeredIdsDirty then
    for i=#M._registeredIdsCache,1,-1 do M._registeredIdsCache[i]=nil end
    for id,slot in pairs(M._registeredManual) do
      if slot.body and not slot.dormant then M._registeredIdsCache[#M._registeredIdsCache+1]=id end
    end
    table.sort(M._registeredIdsCache)
    M._registeredIdsDirty=false
  end
  return M._registeredIdsCache
end
function M._withRegistered(id,fn,...)
  local slot=M._registeredManual[id]
  if not slot then return false end
  local savedBody,savedReply=manualCollision,manualReply
  manualCollision,manualReply=slot.body,slot.reply
  local ok,value=pcall(fn,...)
  slot.body,slot.reply=manualCollision,manualReply
  manualCollision,manualReply=savedBody,savedReply
  if not ok then error(value) end
  return value
end
function M._newRegisteredReply()
  return {dvx=0,dvy=0,dvz=0,dtx=0,dty=0,dtz=0,dpx=0,dpy=0,dpz=0,
    dyaw=0,contacts=0,serial=0,impactRows={}}
end
function M.setManualCollisionBodyId(id,...)
  id=tonumber(id)
  assert(id and id>=1 and id==math.floor(id),'invalid GELua collision ID')
  if not M._registeredManual[id] then
    M._registeredManual[id]={reply=M._newRegisteredReply()}
  end
  local ok=M._withRegistered(id,setManualCollisionBody,...)
  local m=M._registeredManual[id].body
  M._registeredIdsDirty=true
  if ok and m then
    M._registeredManual[id].sleepPose=nil
    M._registeredManual[id].dormant=select(14,...)==true
    local projectile=select(15,...)
    m.projectile=projectile~=0 and projectile or nil
    m.entityId=id
    m.id=-1000000-id
    m.car.id=m.id
  end
  return ok
end
function M.setManualCollisionGeometryId(id,geometry)
  return M._withRegistered(tonumber(id),M._setRegisteredCollisionGeometry,geometry)
end
function M.setManualCollisionPoseId(id,...)
  id=tonumber(id)
  local ok=M._withRegistered(id,setManualCollisionPose,...)
  if ok then
    local slot=M._registeredManual[id]
    if slot.dormant then slot.dormant=false;M._registeredIdsDirty=true end
    slot.sleepPose=select(-1,...) and {select(3,...)} or nil
  end
  return ok
end
function M.setManualCollisionSleepHeartbeatId(id,gen,seq)
  local slot=M._registeredManual[id]
  if not slot or slot.dormant or not slot.sleepPose then return false end
  return M._withRegistered(id,setManualCollisionPose,gen,seq,unpack(slot.sleepPose))
end
function M.setManualCollisionDormantId(id)
  local slot=M._registeredManual[id]
  if not slot or not slot.body then return false end
  slot.dormant=true;slot.sleepPose=nil;slot.body.stamp=-1e9
  local r=slot.reply
  r.dvx,r.dvy,r.dvz,r.dtx,r.dty,r.dtz,r.dpx,r.dpy,r.dpz,r.dyaw,r.contacts,r.serial=0,0,0,0,0,0,0,0,0,0,0,0
  for i=#r.impactRows,1,-1 do r.impactRows[i]=nil end
  M._registeredIdsDirty=true
  return true
end
function M.setManualCollisionIgnoreId(id,otherId)
  local slot=M._registeredManual[tonumber(id)]
  if not slot or not slot.body then return false end
  slot.body.ignoreEntityId=tonumber(otherId)
  return true
end
function M.clearManualCollisionBodyId(id)
  id=tonumber(id)
  if M._registeredManual[id] then
    M._withRegistered(id,clearManualCollisionBody)
    M._registeredManual[id]=nil
    M._registeredIdsDirty=true
    for _,slot in pairs(M._registeredManual) do
      if slot.body and slot.body.pairSolvedById then slot.body.pairSolvedById[id]=nil end
    end
  end
  return true
end

local function clearAtlasCollisionBody(id)
  if id then
    atlasCollisions[id]=nil
    if atlasCollision and atlasCollision.id==id then atlasCollision=nil end
  else
    for k in pairs(atlasCollisions) do atlasCollisions[k]=nil end
    atlasCollision=nil
  end
  atlasReplyCount=0
end

-- One reusable SI impulse accumulator for each admitted COL-to-Atlas contact.
-- Slots: box ID, impulse XYZ, world contact XYZ, A->player normal XYZ,
-- traffic mass and away velocity, actual *native-side* friction impulse XYZ,
-- and real traffic contact-point tangential velocity XYZ (SI m/s). Slots 1-12
-- are unchanged for older consumers; 13-18 carry optional directional data.
-- Project contact onto the original native Atlas box in the JBeam's pose.
-- This removes only extension-induced reach, never the genuine moment arm.
function M.atlasNativeContactOffset(atlas,c)
  local box=atlas.shape.boxes[c[10]]
  local s=atlas.state
  local bx=s.pos.x+s.right.x*box.cx+s.forward.x*box.cy+s.up.x*box.cz
  local by=s.pos.y+s.right.y*box.cx+s.forward.y*box.cy+s.up.y*box.cz
  local bz=s.pos.z+s.right.z*box.cx+s.forward.z*box.cy+s.up.z*box.cz
  local x,y,z=c[5]-bx,c[6]-by,c[7]-bz
  local lx=math.max(-box.hx,math.min(box.hx,x*s.right.x+y*s.right.y+z*s.right.z))
  local ly=math.max(-box.hy,math.min(box.hy,x*s.forward.x+y*s.forward.y+z*s.forward.z))
  local lz=math.max(-box.hz,math.min(box.hz,x*s.up.x+y*s.up.y+z*s.up.z))
  return c[5]-(bx+s.right.x*lx+s.forward.x*ly+s.up.x*lz),
    c[6]-(by+s.right.y*lx+s.forward.y*ly+s.up.y*lz),
    c[7]-(bz+s.right.z*lx+s.forward.z*ly+s.up.z*lz)
end
local function beginAtlasContact(s,c,leadX,leadY,leadZ,trafficId,isSpeculative)
  atlasReplyCount=atlasReplyCount+1
  local row=atlasReply[atlasReplyCount]
  if not row then row={};atlasReply[atlasReplyCount]=row end
  row[1],row[2],row[3],row[4]=c[10],0,0,0
  -- A swept contact is remapped to the actual native box before force delivery.
  row[5],row[6],row[7]=c[5]-(leadX or 0),
    c[6]-(leadY or 0),c[7]-(leadZ or 0)
  row[8],row[9],row[10]=c[1],c[2],c[3]
  row[11],row[12]=0,0
  row[13],row[14],row[15],row[16],row[17],row[18]=0,0,0,0,0,0
  -- V303 diagnostic-only append: original 1-18 impulse ABI and physics untouched.
  row[19],row[20],row[21]=isSpeculative and 1 or 0,tonumber(trafficId) or 0,c[4] or 0
  -- Diagnostic-only: worker's *actual* solver contact before translation.
  row[22],row[23],row[24]=c[5],c[6],c[7]
  -- V310: unsolved traffic point velocity in SI units for the fresher
  -- native/GE separating-contact check. Populated before worker impulse.
  row[25],row[26],row[27]=0,0,0
  row[28],row[29],row[30],row[31],row[32],row[33],row[34],row[35]=0,0,0,0,0,0,0,0
  s._atlasContactRow=row
end
local function setAtlasCollisionBody(id,gen,raw,mass,turnMassFactor,propSpeed,propUpSpeed,propRestitution)
  if type(raw)~='table' or #raw==0 or #raw>24 then return false end
  local boxes={}
  local reach=0
  for i=1,#raw do
    local b=raw[i]
    if type(b)~='table' or #b~=6 then return false end
    for k=1,6 do
      if type(b[k])~='number' or b[k]~=b[k] or math.abs(b[k])>30 then return false end
    end
    if b[4]<=0.025 or b[5]<=0.025 or b[6]<=0.025 then return false end
    boxes[i]={cx=b[1],cy=b[2],cz=b[3],hx=b[4],hy=b[5],hz=b[6]}
    reach=math.max(reach,math.sqrt(b[1]^2+b[2]^2+b[3]^2)+math.sqrt(b[4]^2+b[5]^2+b[6]^2))
  end
  local prop=propSpeed and propSpeed>0
  mass=prop and math.max(1,mass) or math.max(100,math.min(20000,tonumber(mass) or 1500))
  turnMassFactor=prop and turnMassFactor or math.max(0.5,math.min(12,tonumber(turnMassFactor) or 12))
  local s={pos=V.new(),right=V.new(1,0,0),forward=V.new(0,1,0),up=V.new(0,0,1),
    moveSpeed=V.new(),turnSpeed=V.new(),centreOfMass=V.new(),
    mass=mass,turnMass=mass*turnMassFactor,elasticity=prop and propRestitution or 0.1,_atlasReply=atlasReply}
  if prop then
    local x0,y0,z0,x1,y1,z1=math.huge,math.huge,math.huge,-math.huge,-math.huge,-math.huge
    for _,b in ipairs(boxes) do
      x0=min(x0,b.cx-b.hx);y0=min(y0,b.cy-b.hy);z0=min(z0,b.cz-b.hz)
      x1=max(x1,b.cx+b.hx);y1=max(y1,b.cy+b.hy);z1=max(z1,b.cz+b.hz)
    end
    s.centreOfMass.x,s.centreOfMass.y,s.centreOfMass.z=(x0+x1)*0.5,(y0+y1)*0.5,(z0+z1)*0.5
    s.propLimit=require('atlasShared/propResponse').limit
    s.propSpeed,s.propUpSpeed=propSpeed,propUpSpeed
    s.propSpinLimit=math.min(8,8/math.sqrt((x1-x0)^2+(y1-y0)^2+(z1-z0)^2))
  end
  local ghost=colPhysics.buildAtlasGhostShell(boxes)
  if ghost and ghost.bounds then
    local b=ghost.bounds
    local rx=math.max(math.abs(b[1]),math.abs(b[2]))
    local ry=math.max(math.abs(b[3]),math.abs(b[4]))
    local rz=math.max(math.abs(b[5]),math.abs(b[6]))
    reach=math.max(reach,math.sqrt(rx*rx+ry*ry+rz*rz))
  end
  local m={id=id,gen=gen,serial=0,solved=0,stamp=-1e9,
    ghostShell=ghost,ghostMode=false,ghostMargin=0,ghostHeightChange=0,ghostVerticalOffset=0,ghostGrowthScale=0,ghostStretchCurve=0,
    state=s,shape={boxes=boxes,worldBoxes={},originX=0,originY=0,originZ=0},
    leadX=0,leadY=0,leadZ=0,leadDistance=0,radius=reach,radiusBase=reach}
  atlasCollisions[id]=m
  atlasCollision=m
  for k in pairs(atlasReply) do atlasReply[k]=nil end
  return true
end
function M.setAtlasContactResponse(id,gen,stiffness,damping,budget,depenShare,depenGain,depenSlop,depenMax,actualMass,supportScale,angularScale,heavyAssist,impactScale)
  local m=atlasCollisions[id]
  if not m or m.gen~=gen then return end
  m.pushConfig={stiffness=stiffness,damping=damping,budget=budget,depenShare=depenShare,depenGain=depenGain,depenSlop=depenSlop,depenMax=depenMax,actualMass=actualMass,supportScale=supportScale,angularScale=angularScale,heavyAssist=heavyAssist,impactScale=impactScale}
end
local function setAtlasCollisionPose(id,gen,seq,
  px,py,pz,rx,ry,rz,fx,fy,fz,ux,uy,uz,vx,vy,vz,tx,ty,tz,leadX,leadY,leadZ,ghostMode,ghostMargin,ghostHeightChange,ghostVerticalOffset,ghostGrowthScale,ghostStretchCurve)
  local m=atlasCollisions[id]
  if not m or m.gen~=gen or seq<=m.serial then return false end
  m.serial=seq;m.stamp=lifetime
  ghostMargin=tonumber(ghostMargin) or 0
  if ghostMargin~=ghostMargin or ghostMargin<0 or ghostMargin==math.huge then ghostMargin=0 end
  ghostHeightChange=tonumber(ghostHeightChange) or 0
  if ghostHeightChange~=ghostHeightChange or ghostHeightChange==math.huge or ghostHeightChange==-math.huge then ghostHeightChange=0 end
  ghostVerticalOffset=tonumber(ghostVerticalOffset) or 0
  if ghostVerticalOffset~=ghostVerticalOffset or ghostVerticalOffset==math.huge or ghostVerticalOffset==-math.huge then ghostVerticalOffset=0 end
  if m.ghostMargin~=ghostMargin or m.ghostHeightChange~=ghostHeightChange or
     m.ghostVerticalOffset~=ghostVerticalOffset then
    -- User adjustment is cold. Never rebuild once per tick/contact.
    m.ghostShell=colPhysics.buildAtlasGhostShell(m.shape.boxes,ghostMargin,ghostHeightChange,ghostVerticalOffset)
    m.ghostMargin=ghostMargin;m.ghostHeightChange=ghostHeightChange;m.ghostVerticalOffset=ghostVerticalOffset
    if m.ghostShell and m.ghostShell.bounds then
      local bb=m.ghostShell.bounds
      local x=math.max(math.abs(bb[1]),math.abs(bb[2]))
      local y=math.max(math.abs(bb[3]),math.abs(bb[4]))
      local z=math.max(math.abs(bb[5]),math.abs(bb[6]))
      m.radius=math.max(m.radiusBase,math.sqrt(x*x+y*y+z*z))
    else
      m.radius=m.radiusBase
    end
  end
  m.ghostMode=(ghostMode==1) and m.ghostShell~=nil
  local s=m.state
  s.pos.x,s.pos.y,s.pos.z=px,py,pz
  s.right.x,s.right.y,s.right.z=rx,ry,rz
  s.forward.x,s.forward.y,s.forward.z=fx,fy,fz
  s.up.x,s.up.y,s.up.z=ux,uy,uz
  s.moveSpeed.x,s.moveSpeed.y,s.moveSpeed.z=vx,vy,vz
  s.turnSpeed.x,s.turnSpeed.y,s.turnSpeed.z=tx,ty,tz
  local shape=m.shape
  local world=shape.worldBoxes
  -- Rebuild the one authoritative rigid-box array from the native pose and extension.
  leadX=tonumber(leadX) or 0;leadY=tonumber(leadY) or 0;leadZ=tonumber(leadZ) or 0
  if leadX~=leadX or leadY~=leadY or leadZ~=leadZ or
     math.abs(leadX)==math.huge or math.abs(leadY)==math.huge or math.abs(leadZ)==math.huge then
    leadX,leadY,leadZ=0,0,0
  end
  -- Atlas world boxes remain at the native pose. Pair motion belongs to
  -- atlasPresentationNarrow, not shared solid box deformation.
  m.leadX,m.leadY,m.leadZ,m.leadDistance=0,0,0,0
  shape.originX,shape.originY,shape.originZ=px,py,pz
  for i=1,#shape.boxes do
    local b=shape.boxes[i]
    local w=world[i]
    if not w then w={};world[i]=w end
    w.x=px+rx*b.cx+fx*b.cy+ux*b.cz
    w.y=py+ry*b.cx+fy*b.cy+uy*b.cz
    w.z=pz+rz*b.cx+fz*b.cy+uz*b.cz
    w.hx,w.hy,w.hz=b.hx,b.hy,b.hz
    w.rx,w.ry,w.rz=rx,ry,rz
    w.fx,w.fy,w.fz=fx,fy,fz
    w.ux,w.uy,w.uz=ux,uy,uz
  end
  -- Legacy SA shell remains passive and UNEXTENDED for optional depth
  -- forensics. It never supplies impulse normals, contacts or debug authority.
  if m.ghostMode and m.ghostShell then colPhysics.transform(m.ghostShell,s) end
  return true
end

-- The same impulse/friction math applies to each representative contact,
-- but positional recovery is budgeted across the entire pair manifold.
-- Zero work on speculative contacts. One shared real impact is delivered
-- independently to each manual receiver; only the row is allocated on a hit.
function M._appendManualImpact(rows,side,cx,cy,cz,ix,iy,iz,speed,isAtlasContact,targetId,targetKind,rotorHit,explosiveOwner)
  if not rows or #rows>=12 then return end
  ix,iy,iz=side*ix,side*iy,side*iz
  if ix==ix and iy==iy and iz==iz and cx==cx and cy==cy and cz==cz and
      ix<1e7 and ix>-1e7 and iy<1e7 and iy>-1e7 and iz<1e7 and iz>-1e7 and
      cx<1e7 and cx>-1e7 and cy<1e7 and cy>-1e7 and cz<1e7 and cz>-1e7 and
      speed==speed and speed>=0 and speed<1e7 then
    rows[#rows+1]={cx,cy,cz,ix,iy,iz,speed,isAtlasContact and 1 or 0,targetId or 0,targetKind or 0,rotorHit and 1 or 0,explosiveOwner or 0}
  end
end

local function solveChassisContact(sa,sb,nx,ny,nz,depth,cx,cy,cz,contactCount,traceOtherId,traceKind,predictiveContact,damageA,damageB,externalA,externalB,soundJob,soundPeer,manualSecondReply,contactRow)
  local measured=chassisSample and profileNow() or nil
  local raX,raY,raZ=cx-sa.pos.x,cy-sa.pos.y,cz-sa.pos.z
  if predictiveContact then
    raX=predictiveContact[11]-sa.pos.x
    raY=predictiveContact[12]-sa.pos.y
    raZ=predictiveContact[13]-sa.pos.z
  end
  if sb._atlasReply and sa._atlasTrafficContactX then
    raX=raX-sa._atlasTrafficContactX
    raY=raY-sa._atlasTrafficContactY
    raZ=raZ-sa._atlasTrafficContactZ
  end
  local rbX,rbY,rbZ=cx-sb.pos.x,cy-sb.pos.y,cz-sb.pos.z
  if predictiveContact then
    rbX=predictiveContact[14]-sb.pos.x
    rbY=predictiveContact[15]-sb.pos.y
    rbZ=predictiveContact[16]-sb.pos.z
  end
  -- Remap the contact to the native box before computing the JBeam
  -- tangential velocity and torque, preserving actual physical moment arms.
  if sb._atlasReply and sb._atlasContactShiftX then
    rbX=rbX-sb._atlasContactShiftX
    rbY=rbY-sb._atlasContactShiftY
    rbZ=rbZ-sb._atlasContactShiftZ
  end
  local cmA,cmB=sa.centreOfMass,sb.centreOfMass
  local rar,raf,rau=sa.right,sa.forward,sa.up
  local rbr,rbf,rbu=sb.right,sb.forward,sb.up
  raX=raX-(rar.x*cmA.x+raf.x*cmA.y+rau.x*cmA.z)
  raY=raY-(rar.y*cmA.x+raf.y*cmA.y+rau.y*cmA.z)
  raZ=raZ-(rar.z*cmA.x+raf.z*cmA.y+rau.z*cmA.z)
  rbX=rbX-(rbr.x*cmB.x+rbf.x*cmB.y+rbu.x*cmB.z)
  rbY=rbY-(rbr.y*cmB.x+rbf.y*cmB.y+rbu.y*cmB.z)
  rbZ=rbZ-(rbr.z*cmB.x+rbf.z*cmB.y+rbu.z*cmB.z)
  -- Full 3D rigid-body impact at the authored contact point. GTA moveSpeed
  -- uses 1/50 s game-time units; the worker's existing mass/turnMass and
  -- angular velocities share that unit system.
  local av,at=sa.moveSpeed,sa.turnSpeed
  local bv,bt=sb.moveSpeed,sb.turnSpeed
  local traceManual=manualTraceEnabled and manualCollision and
    (sa==manualCollision.state or sb==manualCollision.state)
  local traceState=traceManual and manualCollision.state
  local traceOther=traceManual and (sa==traceState and sb or sa) or nil
  local tmv,tmt,tmp,tov,tot,traceBefore
  if traceManual then
    tmv,tmt,tmp=traceState.moveSpeed,traceState.turnSpeed,traceState.pos
    tov,tot=traceOther.moveSpeed,traceOther.turnSpeed
    traceBefore={tmv.x,tmv.y,tmv.z,tmt.x,tmt.y,tmt.z,
      tmp.x,tmp.y,tmp.z,tov.x,tov.y,tov.z,tot.x,tot.y,tot.z}
  end
  -- Only Atlas pairs need an away-motion measurement, not all traffic pairs.
  local atlasRow=sb._atlasContactRow
  local oldAX,oldAY,oldAZ
  if atlasRow then
    oldAX,oldAY,oldAZ=av.x,av.y,av.z
    -- Preserve the pre-impact tangential velocity in the recorder packet.
    local txv=av.x+at.y*raZ-at.z*raY
    local tyv=av.y+at.z*raX-at.x*raZ
    local tzv=av.z+at.x*raY-at.y*raX
    local along=txv*nx+tyv*ny+tzv*nz
    local vx,vy,vz=(txv-along*nx)*50,(tyv-along*ny)*50,(tzv-along*nz)*50
    if vx==vx and vy==vy and vz==vz and math.abs(vx)<1e7 and math.abs(vy)<1e7 and math.abs(vz)<1e7 then
      atlasRow[16],atlasRow[17],atlasRow[18]=vx,vy,vz
    end
  end
  local imA=1/max(1,sa.mass);local imB=1/max(1,sb.mass)
  local itA=1/max(1,sa.turnMass);local itB=1/max(1,sb.turnMass)
  local avx=av.x+at.y*raZ-at.z*raY
  local avy=av.y+at.z*raX-at.x*raZ
  local avz=av.z+at.x*raY-at.y*raX
  local bvx=bv.x+bt.y*rbZ-bt.z*rbY
  local bvy=bv.y+bt.z*rbX-bt.x*rbZ
  local bvz=bv.z+bt.x*rbY-bt.y*rbX
  local axc,ayc,azc=raY*nz-raZ*ny,raZ*nx-raX*nz,raX*ny-raY*nx
  local bxc,byc,bzc=rbY*nz-rbZ*ny,rbZ*nx-rbX*nz,rbX*ny-rbY*nx
  local normalMass=imA+imB+(axc*axc+ayc*ayc+azc*azc)*itA
    +(bxc*bxc+byc*byc+bzc*bzc)*itB
  local vn=(bvx-avx)*nx+(bvy-avy)*ny+(bvz-avz)*nz
  if atlasRow then
    local tvx,tvy,tvz=avx*50,avy*50,avz*50
    if tvx==tvx and tvy==tvy and tvz==tvz and
       math.abs(tvx)<1e7 and math.abs(tvy)<1e7 and math.abs(tvz)<1e7 then
      atlasRow[25],atlasRow[26],atlasRow[27]=tvx,tvy,tvz
    else
      -- Finite sentinel disables GE native validation on unstable/malformed
      -- worker velocities without injecting NaN/inf into queued Lua code.
      atlasRow[25],atlasRow[26],atlasRow[27]=1e8,1e8,1e8
    end
  end
  if atlasRow then
    atlasRow[28],atlasRow[29],atlasRow[30],atlasRow[31]=4,rbX,rbY,rbZ
  end
  local proxyNormalMass,heavyBlend=normalMass,0
  if atlasRow then
    local config=atlasCollision.pushConfig
    imB=1/config.actualMass
    itB=imB*(sb.mass/sb.turnMass)*config.angularScale
    normalMass=imA+imB+(axc*axc+ayc*ayc+azc*azc)*itA+(bxc*bxc+byc*byc+bzc*bzc)*itB
    heavyBlend=M._nativePush.heavyBlend(config,sa.mass,config.actualMass)
  end
  local j=0
  local jtRecorded=0
  if trafficProfilerEnabled and vn<0 then
    local speed=-vn;local p=profileStats
    p.chSpeedSum=p.chSpeedSum+speed
    if speed>p.chSpeedPeak then p.chSpeedPeak=speed end
  end
  if vn< -0.0002 and normalMass>1e-9 then
    local e=predictiveContact and 0 or (sb.propLimit and sb.elasticity or (sa.elasticity+sb.elasticity)*0.5)
    e=sb.propLimit and e or max(0,min(e,CONTACT_RESTITUTION))
    if atlasRow then
      j=M._nativePush.calibratedImpact(atlasCollision.pushConfig,proxyNormalMass,normalMass,-vn,e,contactCount,heavyBlend)
    else
      j=-(1+e)*vn/normalMass
    end
    if sb._atlasReply and sb._atlasPredictiveContact then
      -- Bounded manifold budget; only combined heavy-target assistance changes it.
      local pairScale=atlasRow and M._nativePush.heavyPairScale(atlasCollision.pushConfig,sa.mass,atlasCollision.pushConfig.actualMass) or 1
      j=min(j,60*(1+heavyBlend)*pairScale/max(1,contactCount))
    end
    if sb.propLimit then
      local dv=j*imB*50
      j=j*sb.propLimit(bv.x*50,bv.y*50,bv.z*50,nx*dv,ny*dv,nz*dv,sb.propSpeed,sb.propUpSpeed)
    end
    contactCore.applyImpulse(sa,-j*nx,-j*ny,-j*nz,raX,raY,raZ)
    contactCore.applyImpulse(sb,j*nx,j*ny,j*nz,rbX,rbY,rbZ,imB,itB)
    collisionCounters.impulses=collisionCounters.impulses+1
    if trafficProfilerEnabled then profileStats.chImpulses=profileStats.chImpulses+1 end
  end
  -- Capture physical impact energy before residual support/friction. Use true
  -- native mass, not the tunable movement mass. Presentation-only predictions
  -- are not deformation events; a real swept TOI is eligible.
  if atlasRow and j>0 and not sb._atlasPredictiveContact then
    local actual=atlasCollision.pushConfig.actualMass
    local inverse=imA+1/actual+(axc*axc+ayc*ayc+azc*azc)*itA
      +(bxc*bxc+byc*byc+bzc*bzc)*sb.mass/(actual*sb.turnMass)
    local speed=max(0,-vn*50)
    if speed<300 and inverse>1e-9 then
      atlasRow[34],atlasRow[35]=speed,.5*speed*speed/inverse
    end
  end
  local gunContact=(manualCollision and manualCollision.projectile==2 and
    (sa==manualCollision.state or sb==manualCollision.state)) or
    (manualSecondReply and M._auxManualCollision.projectile==2)
  if j>0 and soundJob and not gunContact then
    local function belly(state,forceSign)
      local up=state.up
      if not up then return false end
      local dot=(nx*up.x+ny*up.y+nz*up.z)*forceSign
      if dot<=0.42 then return false end
      local dx,dy,dz=cx-state.pos.x,cy-state.pos.y,cz-state.pos.z
      local height=dx*up.x+dy*up.y+dz*up.z
      return height<(state.centreOfMass and state.centreOfMass.z or 0)+0.65
    end
    local underside=belly(sa,-1) or (sb.up and belly(sb,1))
    interactionEvents.recordSound(soundJob,cx,cy,cz,j*50,math.max(0,-vn*50),lifetime,underside and 1 or 0,soundPeer,
      (manualCollision and (sa==manualCollision.state or sb==manualCollision.state)) or
      (atlasCollision and (sa==atlasCollision.state or sb==atlasCollision.state)))
  end
  -- An analytic swept COL time-of-impact can apply the ONLY stopping impulse
  -- for a fast pair. That impulse is an authoritative impact, even though the
  -- shapes have not yet penetrated at their current poses. Report it once to
  -- sound and damage, just like a normal contact. Mere swept intersections
  -- without an impulse, and Atlas presentation-only predictions, stay silent.
  -- Swept contact point slots 11-16 lie on the ORIGINAL physical surfaces:
  -- use each recipient's own surface rather than their midpoint for sensors.
  if not sb._atlasPredictiveContact and (j>0 or (depth>0 and contactRow and (contactRow[17] or contactRow[18]))) then
    -- Gun projectiles receive their hit witness; recipients receive physical
    -- deltas only. The gun impact handler owns their HP and part damage.
    local impactAX,impactAY,impactAZ=cx,cy,cz
    local impactBX,impactBY,impactBZ=cx,cy,cz
    if predictiveContact then
      impactAX,impactAY,impactAZ=predictiveContact[11],predictiveContact[12],predictiveContact[13]
      impactBX,impactBY,impactBZ=predictiveContact[14],predictiveContact[15],predictiveContact[16]
    end
    local magnitude=j>0 and j*50 or 1 -- Unit normal for a rotor-only overlap without chassis impulse.
    local impulseX,impulseY,impulseZ=nx*magnitude,ny*magnitude,nz*magnitude
    local impactSpeed=max(0,-vn*50)
    local first,second=manualCollision,manualSecondReply and M._auxManualCollision
    local firstOwner,secondOwner
    if first and second then
      local fp,sp=first.projectile,second.projectile
      if (sp==1 or sp==3) and first.car.collision.sphereOwners then
        firstOwner=contactRow and (sa==first.state and contactRow[19] or sb==first.state and contactRow[20]) or 0
        if firstOwner==0 then firstOwner=-2 end
        if sp==1 then secondOwner=firstOwner end
      elseif (fp==1 or fp==3) and second.car.collision.sphereOwners then
        secondOwner=contactRow and (sa==second.state and contactRow[19] or sb==second.state and contactRow[20]) or 0
        if secondOwner==0 then secondOwner=-2 end
        if fp==1 then firstOwner=secondOwner end
      end
    end
    if first then
      local sm=first.state
      local rotorHit=contactRow and ((sa==sm and contactRow[17]) or (sb==sm and contactRow[18]))
      if (sa==sm or sb==sm) and (j>0 or rotorHit or firstOwner==-1 or secondOwner==-1) and
          not (second and second.projectile==2) then
        M._appendManualImpact(manualReply.impactRows,sa==sm and -1 or 1,
          sa==sm and impactAX or impactBX,
          sa==sm and impactAY or impactBY,
          sa==sm and impactAZ or impactBZ,
          impulseX,impulseY,impulseZ,impactSpeed,sb._atlasReply ~= nil,traceOtherId,
          sb._atlasReply and 1 or (manualSecondReply and 2 or 3),
          rotorHit,firstOwner)
      end
    end
    if second then
      local other=second.state
      local rotorHit=contactRow and ((sa==other and contactRow[17]) or (sb==other and contactRow[18]))
      if (sa==other or sb==other) and (j>0 or rotorHit or firstOwner==-1 or secondOwner==-1) and first.projectile~=2 then
        M._appendManualImpact(manualSecondReply.impactRows,sa==other and -1 or 1,
          sa==other and impactAX or impactBX,
          sa==other and impactAY or impactBY,
          sa==other and impactAZ or impactBZ,
          impulseX,impulseY,impulseZ,impactSpeed,sb._atlasReply ~= nil,
          first.entityId or first.id,
          sb._atlasReply and 1 or 2,
          rotorHit,secondOwner)
      end
    end
  end
  -- Preserve ambient interaction authorization. A swept TOI's stopping
  -- impulse is impact-worthy, but pass physical surface points independently
  -- to each recipient's damage sensors. No predicted-only / zero-j events.
  if j>0 and not sb._atlasPredictiveContact and (damageA or damageB) then
    local speed=max(0,-vn*50)
    if damageA then
      interactionEvents.record(damageA,
        predictiveContact and predictiveContact[11] or cx,
        predictiveContact and predictiveContact[12] or cy,
        predictiveContact and predictiveContact[13] or cz,
        -nx*j*50,-ny*j*50,-nz*j*50,speed,externalA,lifetime,gunContact)
    end
    if damageB then
      interactionEvents.record(damageB,
        predictiveContact and predictiveContact[14] or cx,
        predictiveContact and predictiveContact[15] or cy,
        predictiveContact and predictiveContact[16] or cz,
        nx*j*50,ny*j*50,nz*j*50,speed,externalB,lifetime,gunContact)
    end
  end
  local slideSupport=j
  -- Add only missing normal compression after calibrated impact transfer.
  -- Speculative depth is not overlap.
  if atlasRow and not sb._atlasPredictiveContact and not sb._atlasSwept and depth>0 then
    local config=atlasCollision.pushConfig
    local extra=M._nativePush.residual(config,depth,vn*50,normalMass,STEP,contactCount,sa.mass,config.actualMass,j,heavyBlend)
    if sb.propLimit and extra>0 then
      local dv=extra*imB*50
      extra=extra*sb.propLimit(bv.x*50,bv.y*50,bv.z*50,nx*dv,ny*dv,nz*dv,sb.propSpeed,sb.propUpSpeed)
    end
    if extra>0 then
      contactCore.applyImpulse(sa,-extra*nx,-extra*ny,-extra*nz,raX,raY,raZ)
      contactCore.applyImpulse(sb,extra*nx,extra*ny,extra*nz,rbX,rbY,rbZ,imB,itB)
      atlasRow[33]=extra*50
      slideSupport=slideSupport+extra
    end
  end
  if atlasRow and not sb.propLimit and not sb._atlasPredictiveContact then
    local vehicleKey=atlasCollision and atlasCollision.id or 0
    local history=sa._atlasSlideSupports
    local now=lifetime
    if j>0 then
      if not history then history={};sa._atlasSlideSupports=history end
      history[vehicleKey]={j=min(j,80),untilT=now+0.12}
    elseif depth>CONTACT_SLOP and vn<=0.01 and history then
      local old=history[vehicleKey]
      if old and now<=old.untilT then
        -- 1200 N*s max for the ENTIRE manifold, never stored indefinitely.
        slideSupport=min(old.j,24/max(1,contactCount))
      end
    end
  end
  -- No friction on presentation-only speculative contacts: the actual surfaces have
  -- not met. A real, supported sliding contact may frictionally brake spin
  -- even without a fresh head-on impact this particular worker tick.
  if slideSupport>0 and not predictiveContact and not (sb._atlasReply and sb._atlasPredictiveContact) then
    avx=av.x+at.y*raZ-at.z*raY;avy=av.y+at.z*raX-at.x*raZ;avz=av.z+at.x*raY-at.y*raX
    bvx=bv.x+bt.y*rbZ-bt.z*rbY;bvy=bv.y+bt.z*rbX-bt.x*rbZ;bvz=bv.z+bt.x*rbY-bt.y*rbX
    local rvx,rvy,rvz=bvx-avx,bvy-avy,bvz-avz
    local vtan=rvx*nx+rvy*ny+rvz*nz
    local tx,ty,tz=rvx-vtan*nx,rvy-vtan*ny,rvz-vtan*nz
    local magnitude=sqrt(tx*tx+ty*ty+tz*tz)
    if magnitude>1e-8 then
      tx,ty,tz=tx/magnitude,ty/magnitude,tz/magnitude
      local axt,ayt,azt=raY*tz-raZ*ty,raZ*tx-raX*tz,raX*ty-raY*tx
      local bxt,byt,bzt=rbY*tz-rbZ*ty,rbZ*tx-rbX*tz,rbX*ty-rbY*tx
      local denom=imA+imB+(axt*axt+ayt*ayt+azt*azt)*itA+(bxt*bxt+byt*byt+bzt*bzt)*itB
      if denom>1e-9 then
        local jt=min(slideSupport*CONTACT_FRICTION,magnitude/denom)
        if sb.propLimit then
          local dv=-jt*imB*50
          jt=jt*sb.propLimit(bv.x*50,bv.y*50,bv.z*50,tx*dv,ty*dv,tz*dv,sb.propSpeed,sb.propUpSpeed)
        end
        jtRecorded=jt
        if trafficProfilerEnabled and jt>0 then profileStats.chFriction=profileStats.chFriction+1 end
        contactCore.applyImpulse(sa,jt*tx,jt*ty,jt*tz,raX,raY,raZ)
        contactCore.applyImpulse(sb,-jt*tx,-jt*ty,-jt*tz,rbX,rbY,rbZ,imB,itB)
        if atlasRow then
          -- Friction already entered the total native impulse. Export ONLY
          -- its vector split, not another force to add in the worker.
          atlasRow[13],atlasRow[14],atlasRow[15]=-jt*tx*50,-jt*ty*50,-jt*tz*50
        end
      end
    end
  end

  if atlasRow then
    local m=sa.mass
    atlasRow[11]=(m>0 and m<math.huge) and m or 0
    -- GTA moveSpeed is in 1/50-second units. A is traffic, normal points A->JBeam.
    -- Require BOTH positive collision-induced translation and positive outgoing
    -- velocity. Merely reducing an approaching truck's speed is not a credit.
    -- This samples the worker's solved response, not an external GE pose.
    local gained=-((av.x-oldAX)*nx+(av.y-oldAY)*ny+(av.z-oldAZ)*nz)
    local outgoing=-(av.x*nx+av.y*ny+av.z*nz)
    -- Invalid speeds must not produce unparseable float literals in the
    -- worker->GE Lua packet, especially during an actual JBeam instability.
    atlasRow[12]=(gained>0 and outgoing>0 and gained<math.huge and outgoing<math.huge)
      and min(100,50*min(gained,outgoing)) or 0
  end
  if measured then profileStats.chImpulse=profileStats.chImpulse+(profileNow()-measured) end
  measured=chassisSample and profileNow() or nil
  -- Split positional recovery (not velocity): no overlap watchdog forces.
  local splitRecovery=atlasRow and not sb._atlasPredictiveContact and not sb._atlasSwept
  local correction=min(CONTACT_MAX_SHIFT,max(0,depth-(splitRecovery and atlasCollision.pushConfig.depenSlop or CONTACT_SLOP))*CONTACT_CORRECTION)/contactCount
  local den=imA+imB
  local depenYawA,depenYawB=0,0
  if correction>0 and den>1e-9 then
    if trafficProfilerEnabled then
      local p=profileStats;p.chRecoveries=p.chRecoveries+1
      p.chShiftSum=p.chShiftSum+correction
      if correction>p.chShiftPeak then p.chShiftPeak=correction end
    end
    local shA=sb._atlasReply and correction or correction*imA/den
    local shB=sb._atlasReply and 0 or correction*imB/den
    local saCorrection=correction
    if splitRecovery then
      saCorrection,atlasRow[32]=M._nativePush.depenetration(atlasCollision.pushConfig,correction,vn*50,contactCount,depth)
      shA=saCorrection
    end
    -- Only native JBeam/Atlas pairs use mass/inertia-weighted yaw recovery.
    -- The shared worker physics module rotates the pose around COM and
    -- returns the linear share of the penetration separation.
    if sb._atlasReply and not sb.propLimit and saCorrection>0 then
      local serial=atlasCollision and atlasCollision.serial or 0
      local gen=atlasCollision and atlasCollision.gen or 0
      shA,depenYawA=physics.resolveAtlasOverlapYaw(sa,nz,azc,imA,itA,saCorrection,serial,gen)
    end
    sa.pos.x=sa.pos.x-nx*shA;sa.pos.y=sa.pos.y-ny*shA;sa.pos.z=sa.pos.z-nz*shA
    sb.pos.x=sb.pos.x+nx*shB;sb.pos.y=sb.pos.y+ny*shB;sb.pos.z=sb.pos.z+nz*shB
    if depenYawA~=0 and manualCollision and sa==manualCollision.state then
      manualReply.dyaw=manualReply.dyaw+depenYawA
    end
  end
  if traceManual then
    -- Worker units: moveSpeed/turnSpeed are scaled by 50; report SI values.
    local mmass=traceState.mass or 0
    local armX,armY,armZ
    if sa==traceState then armX,armY,armZ=raX,raY,raZ
    else armX,armY,armZ=rbX,rbY,rbZ end
    local row={lifetime,traceKind or 0,traceOtherId or 0,traceOther.mass or 0,
      manualCollision.gen,manualCollision.serial,
      cx,cy,cz,nx,ny,nz,depth,-vn*50,
      j*50,jtRecorded*50,correction,
      tmp.x-traceBefore[7],tmp.y-traceBefore[8],tmp.z-traceBefore[9],
      (tmv.x-traceBefore[1])*50,(tmv.y-traceBefore[2])*50,(tmv.z-traceBefore[3])*50,
      (tmt.x-traceBefore[4])*50,(tmt.y-traceBefore[5])*50,(tmt.z-traceBefore[6])*50,
      (tov.x-traceBefore[10])*50,(tov.y-traceBefore[11])*50,(tov.z-traceBefore[12])*50,
      (tot.x-traceBefore[13])*50,(tot.y-traceBefore[14])*50,(tot.z-traceBefore[15])*50,
      traceBefore[1]*50,traceBefore[2]*50,traceBefore[3]*50,
      tmv.x*50,tmv.y*50,tmv.z*50,
      traceBefore[4]*50,traceBefore[5]*50,traceBefore[6]*50,
      tmt.x*50,tmt.y*50,tmt.z*50,
      traceBefore[7],traceBefore[8],traceBefore[9],tmp.x,tmp.y,tmp.z,
      mmass,traceState.turnMass or 0,traceOther.turnMass or 0,
      normalMass,armX,armY,armZ,contactCount,j>0 and 1 or 0,correction>0 and 1 or 0,
      sa==traceState and depenYawA or depenYawB,sa==traceState and depenYawB or depenYawA}
    if #manualTraceRows<MANUAL_TRACE_ROWS_MAX then
      manualTraceRows[#manualTraceRows+1]=row
    else manualTraceDrops=manualTraceDrops+1 end
  end
  if measured then profileStats.chRecover=profileStats.chRecover+(profileNow()-measured) end
end

local function resolveChassisPair(a,b,manualPair)
  if M._narrowRoadPass.workerIgnore(a,b,lifetime) then return end
  local sa,sb=a.state,b.state
  local pt=chassisSample and profileNow() or nil
  local count,isCOL,rejected,projected,physicalCount=contactCore.manifold(a,b,colManifold,colPhysics)
  local predicted=false
  if count==0 and (physicalCount or 0)==0 and M.pairPrediction.enabled and a.car.collision and b.car.collision then
    local cfg=M.pairPrediction
    contactCore.updatePredictionBounds(a,true,cfg.seconds,cfg.scale,cfg.curve)
    contactCore.updatePredictionBounds(b,true,cfg.seconds,cfg.scale,cfg.curve)
    count=colPhysics.sweptPair(a,b,colManifold,cfg.squish)
    predicted=count>0
    if predicted then isCOL=true;projected=0 end
  end
  if trafficProfilerEnabled then
    local p=profileStats
    if isCOL then
      p.chColPairs=p.chColPairs+1
      p.chColGroundedProjections=p.chColGroundedProjections+projected
    elseif count==0 then
      if rejected==1 then p.chRejectedZ=p.chRejectedZ+1
      elseif rejected==2 then p.chRejectedAxes=p.chRejectedAxes+1
      else p.chRejectedVertical=p.chRejectedVertical+1 end
    end
  end
  if pt then profileStats.chSAT=profileStats.chSAT+(profileNow()-pt) end
  if count==0 then return 0 end
  if isCOL and not predicted then
    -- Reject only invalid grounded/vertical overlaps before waking cars.
    -- Swap pooled records rather than aliasing them; scratch stays allocation-free.
    local usable=0
    for i=1,count do
      local c=colManifold[i]
      local nx,ny,nz,projected=colPhysics.groundedLateralNormal(a,b,c[1],c[2],c[3])
      if nx then
        usable=usable+1
        if usable~=i then colManifold[i],colManifold[usable]=colManifold[usable],colManifold[i] end
        local slot=colManifold[usable]
        slot[1],slot[2],slot[3]=nx,ny,nz
        if projected and trafficProfilerEnabled then
          profileStats.chColGroundedProjections=profileStats.chColGroundedProjections+1
        end
      end
    end
    count=usable
    if count==0 then return 0 end
  end
  if predicted then
    local c=colManifold[1]
    local nx,ny,nz=colPhysics.groundedLateralNormal(a,b,c[1],c[2],c[3])
    if not nx then return 0 end
    c[1],c[2],c[3]=nx,ny,nz
    collisionCounters.pairPredictedHits=collisionCounters.pairPredictedHits+1
  end
  collisionCounters.contacts=collisionCounters.contacts+1
  if trafficProfilerEnabled then
    local p=profileStats
    if isCOL then
      p.chColHits=p.chColHits+1
      p.chColContactPoints=p.chColContactPoints+count
    end
    p.chHits=p.chHits+1
    a._chassisProfileTouchTick=trafficProfilerTick
    b._chassisProfileTouchTick=trafficProfilerTick
  end
  local replayContact=trafficRecorder.active and trafficRecorder.contact(a,b,colManifold,count,isCOL,predicted)
  if a.physicsSleeping then
    if trafficProfilerEnabled then profileStats.chWake=profileStats.chWake+1 end
    sleepWake(a,'contact')
  end
  if b.physicsSleeping then
    if trafficProfilerEnabled then profileStats.chWake=profileStats.chWake+1 end
    sleepWake(b,'contact')
  end
  a._idleHold=0;b._idleHold=0
  if a.car then a.car._idleHold=0 end
  if b.car then b.car._idleHold=0 end
  a._collisionContactUntil=lifetime+2;b._collisionContactUntil=lifetime+2
  -- Manual-manual pairs use the identical contact manifold and impulse
  -- solver, but neither manual body is an ambient traffic damage recipient.
  local eligible,externalA,externalB
  if not manualPair then
    eligible,externalA,externalB=interactionEvents.classifyPair(a,b,manualCollision,lifetime)
  end
  local soundJob=not manualPair and eligible and
    (a~=manualCollision and a or (b~=manualCollision and b)) or nil
  local soundPeer=soundJob==a and b~=manualCollision and b
    or (soundJob==b and a~=manualCollision and a)
  for i=1,count do
    local c=colManifold[i]
    if trafficProfilerEnabled then
      local p=profileStats
      local depth=c[4]
      p.chDepthSum=p.chDepthSum+depth
      if depth>p.chDepthPeak then p.chDepthPeak=depth end
    end
    solveChassisContact(sa,sb,c[1],c[2],c[3],c[4],c[5],c[6],c[7],count,
      b==manualCollision and (a.entityId or a.id) or (a==manualCollision and (b.entityId or b.id) or 0),1,
      predicted and c,eligible and a~=manualCollision and a,
      eligible and b~=manualCollision and b,externalA,externalB,
      soundJob,soundPeer,manualPair and M._auxManualReply,isCOL and c)
  end
  if replayContact then trafficRecorder.contactAfter(replayContact,a,b) end
  return count
end


-- Solve only ONCE per fresh GELua manual pose, even if an accelerated
-- carrier executes several VLUA substeps. The mirror never drives the manual
-- car by authority; only accumulated equal-and-opposite deltas return.
M._manualTrafficBoundsDirty=true
local function resolveManualTrafficContacts()
  local m=manualCollision
  if not m or m.serial<=m.solved or lifetime-m.stamp>0.18 or
    trafficSimulationSpeed~=1 then return end
  m.solved=m.serial
  local sm=m.state
  local v,t,p=sm.moveSpeed,sm.turnSpeed,sm.pos
  local vx,vy,vz=v.x,v.y,v.z
  local tx,ty,tz=t.x,t.y,t.z
  local px,py,pz=p.x,p.y,p.z
  local transformed=false
  local pred=M.pairPrediction
  if pred.enabled then
    contactCore.updatePredictionBounds(m,true,pred.seconds,pred.scale,pred.curve)
    if M._manualTrafficBoundsDirty then
      for i=1,#collisionOrder do
        contactCore.updatePredictionBounds(collisionOrder[i],true,pred.seconds,pred.scale,pred.curve)
      end
      M._manualTrafficBoundsDirty=false
    end
  end
  local radius=m.car.collisionRadius
  local hitBefore=collisionCounters.contacts
  for i=1,#collisionOrder do
    local j=collisionOrder[i]
    local q=j.state.pos
    local delta=radius+j.car.collisionRadius
    if not (m.fragmentSleeping and j._parkedCollisionFrozen and j.physicsSleeping and not j.sleepWakeRequested) and
      ((pred.enabled and contactCore.pairBoundsIntersect(j,m)) or
      (not pred.enabled and math.abs(q.x-px)<=delta and math.abs(q.y-py)<=delta and
       math.abs(q.z-pz)<=delta)) then
      if not transformed then colPhysics.transform(m.car.collision,sm);transformed=true end
      collisionCounters.tested=collisionCounters.tested+1
      resolveChassisPair(j,m)
    end
  end
  if collisionCounters.contacts>hitBefore then
    M._manualTrafficBoundsDirty=true
    local reply=manualReply
    reply.dvx=reply.dvx+v.x-vx;reply.dvy=reply.dvy+v.y-vy;reply.dvz=reply.dvz+v.z-vz
    reply.dtx=reply.dtx+t.x-tx;reply.dty=reply.dty+t.y-ty;reply.dtz=reply.dtz+t.z-tz
    reply.dpx=reply.dpx+p.x-px;reply.dpy=reply.dpy+p.y-py;reply.dpz=reply.dpz+p.z-pz
    reply.serial=m.serial
    reply.contacts=reply.contacts+1
  end
end

-- Each manual mirror can contact the other even with no ambient cars.
-- No synthetic body, no guessed shape, and no extra singleton worker.
function M._resolveManualManualContacts()
  local a,b=manualCollision,M._auxManualCollision
  if not a or not b or a.serial==0 or b.serial==0 or
      lifetime-a.stamp>.18 or lifetime-b.stamp>.18 then return end
  -- Track each unique pair, not one last-solved serial per vehicle.
  local aid,bid=a.entityId or a.id,b.entityId or b.id
  if a.ignoreEntityId==bid or b.ignoreEntityId==aid then return end
  a.pairSolvedById=a.pairSolvedById or {}
  b.pairSolvedById=b.pairSolvedById or {}
  if a.serial<=(a.pairSolvedById[bid] or 0) and
      b.serial<=(b.pairSolvedById[aid] or 0) then return end
  a.pairSolvedById[bid],b.pairSolvedById[aid]=a.serial,b.serial
  local sa,sb=a.state,b.state
  local pa,pb=sa.pos,sb.pos
  local pred=M.pairPrediction
  if pred.enabled then
    contactCore.updatePredictionBounds(a,true,pred.seconds,pred.scale,pred.curve)
    contactCore.updatePredictionBounds(b,true,pred.seconds,pred.scale,pred.curve)
    if not contactCore.pairBoundsIntersect(a,b) then return end
  else
    local radius=a.car.collisionRadius+b.car.collisionRadius
    if math.abs(pa.x-pb.x)>radius or math.abs(pa.y-pb.y)>radius or
        math.abs(pa.z-pb.z)>radius then return end
  end
  colPhysics.transform(a.car.collision,sa)
  colPhysics.transform(b.car.collision,sb)
  local av,at,bv,bt=sa.moveSpeed,sa.turnSpeed,sb.moveSpeed,sb.turnSpeed
  local avx,avy,avz,atx,aty,atz,apx,apy,apz=av.x,av.y,av.z,at.x,at.y,at.z,pa.x,pa.y,pa.z
  local bvx,bvy,bvz,btx,bty,btz,bpx,bpy,bpz=bv.x,bv.y,bv.z,bt.x,bt.y,bt.z,pb.x,pb.y,pb.z
  -- Use the same manifold, grounded-normal handling and swept COL fallback
  -- as traffic-traffic and manual-traffic. Only actual contacts can damage.
  collisionCounters.tested=collisionCounters.tested+1
  local solved=resolveChassisPair(a,b,true)
  if not solved or solved==0 then return end
  av,at,pa=sa.moveSpeed,sa.turnSpeed,sa.pos
  bv,bt,pb=sb.moveSpeed,sb.turnSpeed,sb.pos
  local r=manualReply
  r.dvx,r.dvy,r.dvz=r.dvx+av.x-avx,r.dvy+av.y-avy,r.dvz+av.z-avz
  r.dtx,r.dty,r.dtz=r.dtx+at.x-atx,r.dty+at.y-aty,r.dtz+at.z-atz
  r.dpx,r.dpy,r.dpz=r.dpx+pa.x-apx,r.dpy+pa.y-apy,r.dpz+pa.z-apz
  r.serial=a.serial;r.contacts=r.contacts+solved
  r=M._auxManualReply
  r.dvx,r.dvy,r.dvz=r.dvx+bv.x-bvx,r.dvy+bv.y-bvy,r.dvz+bv.z-bvz
  r.dtx,r.dty,r.dtz=r.dtx+bt.x-btx,r.dty+bt.y-bty,r.dtz+bt.z-btz
  r.dpx,r.dpy,r.dpz=r.dpx+pb.x-bpx,r.dpy+pb.y-bpy,r.dpz+pb.z-bpz
  r.serial=b.serial;r.contacts=r.contacts+solved
end

M._registeredSleepingScratch={}
function M._solveRegisteredPair(a,b)
  -- Projectiles pass through each other without generating impact replies.
  if a.body.projectile and b.body.projectile then return end
  local oldBody,oldReply,oldAux,oldAuxReply=manualCollision,manualReply,
    M._auxManualCollision,M._auxManualReply
  manualCollision,manualReply=a.body,a.reply
  M._auxManualCollision,M._auxManualReply=b.body,b.reply
  M._resolveManualManualContacts()
  a.body,a.reply=manualCollision,manualReply
  b.body,b.reply=M._auxManualCollision,M._auxManualReply
  manualCollision,manualReply=oldBody,oldReply
  M._auxManualCollision,M._auxManualReply=oldAux,oldAuxReply
end

local function reportManualTrafficContacts()
  local r=manualReply
  if r.contacts==0 then return end
  local m=manualCollision
  if m and obj and obj.queueGameEngineLua then
    local packed={}
    for i=1,#r.impactRows do
      local p=r.impactRows[i]
      packed[i]=string.format('{%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d,%d,%d,%d}',
        p[1],p[2],p[3],p[4],p[5],p[6],p[7],p[8] or 0,p[9] or 0,p[10] or 0,p[11] or 0,p[12] or 0)
    end
    assert(m.entityId,'collision reply missing registered GELua entity ID')
    obj:queueGameEngineLua(string.format(
      'if envTraffic and envTraffic._vluaManualTrafficResponseId then envTraffic._vluaManualTrafficResponseId(%d,%d,%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,{%s}) end',
      vehicleId,m.entityId,m.gen,r.serial,r.dvx,r.dvy,r.dvz,r.dtx,r.dty,r.dtz,r.dpx,r.dpy,r.dpz,r.dyaw,table.concat(packed,',')))
  end
  r.dvx,r.dvy,r.dvz,r.dtx,r.dty,r.dtz,r.dpx,r.dpy,r.dpz=0,0,0,0,0,0,0,0,0
  r.contacts=0
  r.dyaw=0
  for i=#r.impactRows,1,-1 do r.impactRows[i]=nil end
end

M.liveTriangleStats={surfaceTests=0,surfaceHits=0,boxFallbacks=0}
M.atlasDetailedSurfaceEnabled=true
function M.setAtlasDetailedSurfaceEnabled(value) M.atlasDetailedSurfaceEnabled=value end
-- Enabled rigid extension selects the actual directionally stretched boxes.
-- Live deforming triangles remain independently selectable with stretch OFF.
function M.atlasExperimentalNarrow(shape,pose,m,out,sweepX,sweepY,sweepZ,squish)
  if not m.ghostMode and M.liveTriangleCollision.ready(m,m.serial) then
    local n=M.liveTriangleCollision.contacts(shape,m,out,colPhysics)
    M.liveTriangleStats.surfaceTests=M.liveTriangleStats.surfaceTests+1
    if n>0 then M.liveTriangleStats.surfaceHits=M.liveTriangleStats.surfaceHits+1 end
    return n,false,false,true
  end
  local n=colPhysics.atlasRigidContacts(shape,m,out,sweepX,sweepY,sweepZ,squish,M.atlasDetailedSurfaceEnabled and pose or nil)
  M.liveTriangleStats.boxFallbacks=M.liveTriangleStats.boxFallbacks+1
  return n,false,false,false
end
local atlasVisualAlignmentEnabled=false
M.atlasSaSweepEnabled=true
M.atlasSaSweepSeconds=0.033
M.atlasSaSweepScale=1
M.atlasSaSweepCurve=0
M.atlasSaSweepSquish=0
function M.setAtlasComponentBatch(rows)
  for i=1,#rows do
    local row=rows[i]
    local job=trafficJobById[row[1]]
    if job and job.populationEpoch==row[2] then colPhysics.setAtlasComponents(job.car.collision,row[3]) end
  end
end
function M.setAtlasVisualAlignmentBatch(enabled,rows,sweepEnabled,sweepMs,sweepScale,sweepCurve,sweepSquish)
  atlasVisualAlignmentEnabled=enabled==true
  M.atlasSaSweepEnabled=sweepEnabled==true
  M.atlasSaSweepSeconds=sweepMs*.001
  M.atlasSaSweepScale=sweepScale
  M.atlasSaSweepCurve=sweepCurve
  M.atlasSaSweepSquish=sweepSquish
  for i=1,#rows do
    local row=rows[i]
    local job=trafficJobById[row[1]]
    if job then
      local pose=job._atlasVisualPose
      if not pose then
        pose={pos=V.new(),right=V.new(),forward=V.new(),up=V.new()}
        job._atlasVisualPose=pose
      end
      pose.pos.x,pose.pos.y,pose.pos.z=row[2],row[3],row[4]
      pose.right.x,pose.right.y,pose.right.z=row[5],row[6],row[7]
      pose.forward.x,pose.forward.y,pose.forward.z=row[8],row[9],row[10]
      pose.up.x,pose.up.y,pose.up.z=row[11],row[12],row[13]
      job._atlasVisualAt=lifetime
    end
  end
end

-- Presentation-only geometry is a prospective contact, not a penetration.
-- Reuse each car's existing COL arrays: restore the physical transform
-- immediately so traffic/terrain and the next JBeam see the correct state.
-- Broadphase includes the exact SA capsule length; otherwise fast cars can
-- be rejected before reaching the swept narrowphase.
-- The worker's normalized moveSpeed is 1/50 m/s. At 100 km/h,
-- magnitude * 1.8 equals one. Curve 0 retains the exact V329 sweep.
function M.atlasSaSweepReach(s,native)
  local v,n=s.moveSpeed,native.state.moveSpeed
  local x,y,z=v.x-n.x,v.y-n.y,v.z-n.z
  if not M.atlasSaSweepEnabled then return 0 end
  return math.sqrt(x*x+y*y+z*z)*envelope.saSweepFactor(x,y,z,
    M.atlasSaSweepSeconds,M.atlasSaSweepScale,M.atlasSaSweepCurve)
end
M._pushActualManifold={}
function M.atlasPresentationNarrow(shape,traffic,atlas,out,now)
  local speed,native=traffic.state.moveSpeed,atlas.state.moveSpeed
  local vx,vy,vz=speed.x-native.x,speed.y-native.y,speed.z-native.z
  local sweep=M.atlasSaSweepEnabled and envelope.saSweepFactor(vx,vy,vz,
    M.atlasSaSweepSeconds,M.atlasSaSweepScale,M.atlasSaSweepCurve) or 0
  local sweepX,sweepY,sweepZ=vx*sweep,vy*sweep,vz*sweep
  local n,predicted,probeOnly,triangular=M.atlasExperimentalNarrow(shape,traffic.state,atlas,out,sweepX,sweepY,sweepZ,M.atlasSaSweepSquish)
  if n>0 and not triangular then
    local needsActual=false
    for i=1,n do
      if out[i][11] and out[i][11]>0 then needsActual=true;break end
    end
    if needsActual then
      local actual=M._pushActualManifold
      local count=M.atlasExperimentalNarrow(shape,traffic.state,atlas,actual,0,0,0,0)
      if count>0 then
        for i=1,count do out[i],actual[i]=actual[i],out[i] end
        n=count
      end
    end
  end
  local atlasShifted=not triangular and atlas.ghostMode and atlas.leadDistance>0.0001
  if n>0 or not atlasVisualAlignmentEnabled then return n,predicted,probeOnly,triangular,false,atlasShifted end
  local pose=traffic._atlasVisualPose or traffic.visualPose
  if not pose or now-(traffic._atlasVisualAt or traffic.stamp or -1e9)>0.16 then return n,predicted,probeOnly,triangular,false,predicted end
  local physical=traffic.state
  local dx,dy,dz=pose.pos.x-physical.pos.x,pose.pos.y-physical.pos.y,pose.pos.z-physical.pos.z
  if dx*dx+dy*dy+dz*dz<1e-6 then
    local dot=pose.forward.x*physical.forward.x+pose.forward.y*physical.forward.y+pose.forward.z*physical.forward.z
    if dot>0.99999 then return n,predicted,probeOnly,triangular,false,predicted end
  end
  colPhysics.transform(shape,pose)
  local pn,atlasPredicted,pProbe,pTri=M.atlasExperimentalNarrow(shape,pose,atlas,out,sweepX,sweepY,sweepZ,M.atlasSaSweepSquish)
  colPhysics.transform(shape,physical)
  return pn,pn>0,pProbe,pTri,pn>0,not pTri and atlasShifted
end

function M.atlasSetTrafficLever(s,pose,c,atlas)
  local speed,native=s.moveSpeed,atlas.state.moveSpeed
  local vx,vy,vz=speed.x-native.x,speed.y-native.y,speed.z-native.z
  local fraction=c[11] or 0
  local sweep=(M.atlasSaSweepEnabled and envelope.saSweepFactor(vx,vy,vz,
    M.atlasSaSweepSeconds,M.atlasSaSweepScale,M.atlasSaSweepCurve) or 0)*fraction
  local px,py,pz=c[5]-vx*sweep-pose.pos.x,
    c[6]-vy*sweep-pose.pos.y,c[7]-vz*sweep-pose.pos.z
  local lx=px*pose.right.x+py*pose.right.y+pz*pose.right.z
  local ly=px*pose.forward.x+py*pose.forward.y+pz*pose.forward.z
  local lz=px*pose.up.x+py*pose.up.y+pz*pose.up.z
  local st=s
  local realX=st.pos.x+st.right.x*lx+st.forward.x*ly+st.up.x*lz
  local realY=st.pos.y+st.right.y*lx+st.forward.y*ly+st.up.y*lz
  local realZ=st.pos.z+st.right.z*lx+st.forward.z*ly+st.up.z*lz
  st._atlasTrafficContactX=c[5]-realX
  st._atlasTrafficContactY=c[6]-realY
  st._atlasTrafficContactZ=c[7]-realZ
end

-- Shared native manifold handoff for ambient and every registered/manual body.
-- Body type affects geometry and source-side events, never actuator selection.
function M._solveAtlasManifold(m,body,n,predicted,triangular,presentationHit,atlasShifted,ambient)
  local a,s=body.state,m.state
  local id=ambient and body.car.id or (body.entityId or body.id)
  for k=1,n do
    local c=atlasBoxManifold[k]
    if c[10] then
      local offsetX,offsetY,offsetZ=0,0,0
      if atlasShifted then offsetX,offsetY,offsetZ=M.atlasNativeContactOffset(m,c) end
      beginAtlasContact(s,c,offsetX,offsetY,offsetZ,id,predicted)
      s._atlasSwept=not triangular and c[11] and c[11]>0
      if presentationHit then M.atlasSetTrafficLever(a,ambient and body._atlasVisualPose or body.visualPose,c,m)
      elseif c[11] and c[11]>0 then M.atlasSetTrafficLever(a,a,c,m) end
      s._atlasContactShiftX=atlasShifted and offsetX
      s._atlasContactShiftY=atlasShifted and offsetY
      s._atlasContactShiftZ=atlasShifted and offsetZ
      s._atlasPredictiveContact=predicted
      if ambient then
        solveChassisContact(a,s,c[1],c[2],c[3],predicted and 0 or c[4],c[5],c[6],c[7],n,nil,nil,nil,body,nil,true,false,body)
      else
        solveChassisContact(a,s,c[1],c[2],c[3],predicted and 0 or c[4],c[5],c[6],c[7],n,m.id,2,nil,nil,nil,nil,nil,nil,nil,nil,c)
      end
      s._atlasContactRow=nil
      s._atlasPredictiveContact=nil;s._atlasSwept=nil
      a._atlasTrafficContactX=nil;a._atlasTrafficContactY=nil;a._atlasTrafficContactZ=nil
      s._atlasContactShiftX=nil;s._atlasContactShiftY=nil;s._atlasContactShiftZ=nil
    end
  end
end

function M._resolveSingleAtlasManualContacts(m,s)
  -- Each GELua mirror uses the identical Atlas contact solver and reply slot.
  -- Slot ownership is switched by _withAuxManualSlot for the second body.
  local manual=manualCollision
  if manual and manual.serial>0 and lifetime-manual.stamp<=0.18 and
      manual.car and manual.car.collision then
    local sm=manual.state
    local ps=sm.pos
    local visual=manual.visualPose
    local radius=max(manual.car.collisionRadius,M.atlasDetailedSurfaceEnabled and manual.car.collision.atlasRadius or 0)+m.radius+m.leadDistance+M.atlasSaSweepReach(sm,m)+
      (m.liveTriangles and m.liveTriangles.extraRadius or 0)
    if (math.abs(ps.x-s.pos.x)<=radius and math.abs(ps.y-s.pos.y)<=radius and math.abs(ps.z-s.pos.z)<=radius)
        or (atlasVisualAlignmentEnabled and visual and
            math.abs(visual.pos.x-s.pos.x)<=radius and math.abs(visual.pos.y-s.pos.y)<=radius and math.abs(visual.pos.z-s.pos.z)<=radius) then
      atlasManualNear=atlasManualNear+1
      colPhysics.transform(manual.car.collision,sm)
      local n,predicted,probeOnly,triangular,presentationHit,atlasShifted=
        M.atlasPresentationNarrow(manual.car.collision,manual,m,atlasBoxManifold,lifetime)
      if n>0 and not probeOnly then
        local gx,gy,gz=colPhysics.atlasGroundedBasis(manual,m)
        if gx then
          local usable=0
          for k=1,n do
            local c=atlasBoxManifold[k]
            local nx,ny,nz,projected=colPhysics.projectAtlasLateralNormal(
              c[1],c[2],c[3],gx,gy,gz)
            if nx then
              usable=usable+1
              if usable~=k then
                atlasBoxManifold[usable],atlasBoxManifold[k]=atlasBoxManifold[k],atlasBoxManifold[usable]
              end
              local row=atlasBoxManifold[usable]
              row[1],row[2],row[3]=nx,ny,nz
              if projected then collisionCounters.atlasLateralProjected=collisionCounters.atlasLateralProjected+1 end
            else
              collisionCounters.atlasVerticalSkipped=collisionCounters.atlasVerticalSkipped+1
            end
          end
          n=usable
        end
      end
      -- The active manual slot owns this contact and its GELua reply.
      if M.depthTrace.activeFor(m.id) then
        M.depthTrace.sample(m,manual,n,predicted,atlasBoxManifold,colPhysics,probeOnly,M.atlasDetailedSurfaceEnabled)
      end
      if n>0 and not probeOnly then
        atlasManualHits=atlasManualHits+1
        local v,t,p=sm.moveSpeed,sm.turnSpeed,sm.pos
        local vx,vy,vz=v.x,v.y,v.z
        local tx,ty,tz=t.x,t.y,t.z
        local px,py,pz=p.x,p.y,p.z
        collisionCounters.tested=collisionCounters.tested+1
        collisionCounters.contacts=collisionCounters.contacts+1
        local oldReplies=atlasReplyCount
        M._solveAtlasManifold(m,manual,n,predicted,triangular,presentationHit,atlasShifted,false)
        if predicted then
          for k=oldReplies+1,atlasReplyCount do
            local r=atlasReply[k]
            if r and (r[2]~=0 or r[3]~=0 or r[4]~=0) then
              collisionCounters.atlasPredictedManualHits=collisionCounters.atlasPredictedManualHits+1
              break
            end
          end
        end
        local reply=manualReply
        reply.dvx=reply.dvx+v.x-vx;reply.dvy=reply.dvy+v.y-vy;reply.dvz=reply.dvz+v.z-vz
        reply.dtx=reply.dtx+t.x-tx;reply.dty=reply.dty+t.y-ty;reply.dtz=reply.dtz+t.z-tz
        reply.dpx=reply.dpx+p.x-px;reply.dpy=reply.dpy+p.y-py;reply.dpz=reply.dpz+p.z-pz
        reply.serial=manual.serial
        reply.contacts=reply.contacts+1
      end
    end
  end
end

local function resolveSingleAtlasTrafficContacts()
  local m=atlasCollision
  if not m or not m.pushConfig or m.serial<=m.solved or lifetime-m.stamp>0.18 or
     trafficSimulationSpeed~=1 then return end
  m.solved=m.serial
  local s=m.state
  atlasReplyCount=0
  M.depthTrace.begin(m.id)
  for i=1,#collisionOrder do
    local j=collisionOrder[i]
    local shape=j.car.collision
    if shape then
      local p=j.state.pos
      local visual=j._atlasVisualPose
      local visualFresh=atlasVisualAlignmentEnabled and visual and lifetime-(j._atlasVisualAt or -1e9)<=0.16
      local rad=max(j.car.collisionRadius,M.atlasDetailedSurfaceEnabled and shape.atlasRadius or 0)+m.radius+m.leadDistance+M.atlasSaSweepReach(j.state,m)+
        (m.liveTriangles and m.liveTriangles.extraRadius or 0)
      if (math.abs(p.x-s.pos.x)<=rad and math.abs(p.y-s.pos.y)<=rad and math.abs(p.z-s.pos.z)<=rad)
          or (visualFresh and math.abs(visual.pos.x-s.pos.x)<=rad and
            math.abs(visual.pos.y-s.pos.y)<=rad and math.abs(visual.pos.z-s.pos.z)<=rad) then
        atlasNear=atlasNear+1
        local n,predicted,probeOnly,triangular,presentationHit,atlasShifted=
          M.atlasPresentationNarrow(shape,j,m,atlasBoxManifold,lifetime)
        atlasNarrow=atlasNarrow+1
        if n>0 and not probeOnly then
          -- Parity with traffic-to-traffic COL side contacts. For upright,
          -- road-supported cars, offset sphere heights must not create an
          -- upward normal impulse or upward positional depenetration.
          local gx,gy,gz=colPhysics.atlasGroundedBasis(j,m)
          if gx then
            local usable=0
            for k=1,n do
              local c=atlasBoxManifold[k]
              local nx,ny,nz,projected=colPhysics.projectAtlasLateralNormal(
                c[1],c[2],c[3],gx,gy,gz)
              if nx then
                usable=usable+1
                if usable~=k then
                  atlasBoxManifold[usable],atlasBoxManifold[k]=atlasBoxManifold[k],atlasBoxManifold[usable]
                end
                local row=atlasBoxManifold[usable]
                row[1],row[2],row[3]=nx,ny,nz
                if projected then collisionCounters.atlasLateralProjected=collisionCounters.atlasLateralProjected+1 end
              else
                collisionCounters.atlasVerticalSkipped=collisionCounters.atlasVerticalSkipped+1
              end
            end
            n=usable
          end
        end
        -- Sample final solver manifold and the independent real Atlas body
        -- BEFORE any response/depenetration edits either body state.
        if M.depthTrace.activeFor(m.id) then
          M.depthTrace.sample(m,j,n,predicted,atlasBoxManifold,colPhysics,probeOnly,M.atlasDetailedSurfaceEnabled)
        end
        if n>0 and not probeOnly then
          atlasHits=atlasHits+1
          collisionCounters.tested=collisionCounters.tested+1
          collisionCounters.contacts=collisionCounters.contacts+1
          if j.physicsSleeping then sleepWake(j,'contact') end
          j._idleHold=0
          j._collisionContactUntil=lifetime+2
          local oldReplies=atlasReplyCount
          M._solveAtlasManifold(m,j,n,predicted,triangular,presentationHit,atlasShifted,true)
          if predicted then
            for k=oldReplies+1,atlasReplyCount do
              local r=atlasReply[k]
              if r and (r[2]~=0 or r[3]~=0 or r[4]~=0) then
                collisionCounters.atlasPredictedHits=collisionCounters.atlasPredictedHits+1
                break
              end
            end
          end
        end
      end
    end
  end
  M._resolveSingleAtlasManualContacts(m,s)
  if M._auxManualCollision then
    M._withAuxManualSlot(M._resolveSingleAtlasManualContacts,m,s)
  end
  for _,id in ipairs(M._registeredIds()) do
    M._withRegistered(id,M._resolveSingleAtlasManualContacts,m,s)
  end
  if obj and obj.queueGameEngineLua then
    local encoded={}
    local activePush=false
    for i=1,atlasReplyCount do
      local a=atlasReply[i]
      if a[2]~=0 or a[3]~=0 or a[4]~=0 or a[32]>0 then
        if a[32]>0 or a[33]>0 then activePush=true end
        encoded[#encoded+1]=string.format(
          '{%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g}',
          a[1],a[2],a[3],a[4],a[5],a[6],a[7],a[8],a[9],a[10],a[11],a[12],
          a[13],a[14],a[15],a[16],a[17],a[18],a[19] or 0,a[20] or 0,a[21] or 0,
          a[22] or a[5],a[23] or a[6],a[24] or a[7],a[25] or 0,a[26] or 0,a[27] or 0,a[28],a[29],a[30],a[31],a[32],a[33],a[34],a[35])
      end
    end
    if #encoded>0 or m.pushActive then
      obj:queueGameEngineLua(string.format(
        'if envTraffic and envTraffic._vluaAtlasPlayerImpulse then envTraffic._vluaAtlasPlayerImpulse(%d,%d,%d,%d,{%s}) end',
        vehicleId,m.id,m.gen,m.serial,table.concat(encoded,',')))
    end
    m.pushActive=activePush
  end
  -- The batch represents ONE native-player/traffic narrowphase tick, even
  -- when zero active overlaps remain.
  if M.depthTrace.activeFor(m.id) then M.depthTrace.flush(m,vehicleId,lifetime,obj) end
end

local function resolveAtlasTrafficContacts()
  -- Each JBeam is solved independently. Its own generation and serial prevent
  -- impulses from following the camera or crossing between vehicle IDs.
  for _,m in pairs(atlasCollisions) do
    atlasCollision=m
    resolveSingleAtlasTrafficContacts()
  end
end

-- Stable insertion ordering typically moves only a few slots between frames.
-- This x-axis sweep avoids O(N^2) fleet-wide pair tests and creates no
-- per-contact tables or cross-VM messages.
local function resolveTrafficContacts()
  local spikeStart=spikeContext and profileNow() or nil
  local p=trafficProfilerEnabled and profileStats
  local t=chassisSample and profileNow() or nil
  local count=0
  for i=1,#trafficJobs do
    local j=trafficJobs[i]
    if not j.paused and j.trafficPhysicalEligible~=false and j.state and j.car and j.state.pos and
       j.car.halfWidth and j.car.frontExtent and j.car.rearExtent and j.car.halfHeight and
       j.car.halfHeight>0 then
      count=count+1;collisionOrder[count]=j
      if not j._parkedCollisionFrozen then
        local supports=0
        local wheelContacts=j.contacts
        if wheelContacts then
          for wi=1,4 do
            if wheelContacts[wi] and wheelContacts[wi].hit then supports=supports+1 end
          end
        end
        j._colWheelSupport=supports
        if j.car.collision then
          local extra=j.car.collision.pairSpheres
          if #extra>0 then
            local h=j.state.handling
            local upper,lower=h.suspensionUpperLimit,h.suspensionLowerLimit
            for wi=1,#extra do
              local w=j.wheelLocals[wi]
              local c=wheelContacts and wheelContacts[wi]
              local radius=j.car.wheelRadii[wi]
              if w and radius then
                local z=w.z+lower
                if c and c.hit and c.compression then
                  local t=math.max(0,math.min(1,c.compression))
                  z=w.z+upper+(lower-radius-upper)*t+radius
                end
                extra[wi][3],extra[wi][4]=z,radius
              end
            end
          end
          colPhysics.transform(j.car.collision,j.state)
        end
        if not j.car.collisionRadius then
          local ex=max(j.car.frontExtent,j.car.rearExtent)
          j.car.collisionRadius=sqrt(ex*ex+j.car.halfWidth*j.car.halfWidth)
          if j.car.collision then
            local spheres=j.car.collision.spheres
            for k=1,#spheres do
              local ball=spheres[k]
              local reach=sqrt(ball[1]^2+ball[2]^2+ball[3]^2)+ball[4]
              if reach>j.car.collisionRadius then j.car.collisionRadius=reach end
            end
            spheres=j.car.collision.pairSpheres
            for k=1,#spheres do
              local ball=spheres[k]
              local reach=sqrt(ball[1]^2+ball[2]^2+ball[3]^2)+ball[4]
              if reach>j.car.collisionRadius then j.car.collisionRadius=reach end
            end
            local faces=j.car.collision.faces
            for k=1,#faces do
              local face=faces[k]
              for n=1,9,3 do
                local reach=sqrt(face[n]^2+face[n+1]^2+face[n+2]^2)
                if reach>j.car.collisionRadius then j.car.collisionRadius=reach end
              end
            end
          end
        end
        if j.physicsSleeping and j.car.parkedStatus then
          -- Zero velocity and fixed pose until sleepWake invalidates these arrays.
          contactCore.updatePredictionBounds(j,false)
          j._parkedCollisionFrozen=true
        end
      end
    end
  end
  for i=count+1,#collisionOrder do collisionOrder[i]=nil end
  local pred=M.pairPrediction
  if pred.enabled then
    for i=1,count do
      contactCore.updatePredictionBounds(collisionOrder[i],true,pred.seconds,pred.scale,pred.curve)
    end
  end
  if p then
    p.chTicks=p.chTicks+1;p.chCarsSum=p.chCarsSum+count
    if count>p.chCarsPeak then p.chCarsPeak=count end
  end
  if t then p.chCollect=p.chCollect+(profileNow()-t);t=profileNow() end
  contactCore.sortX(collisionOrder,count,p,pred.enabled)
  if t then p.chSort=p.chSort+(profileNow()-t);t=profileNow() end
  local beforeHits=p and p.chHits or 0
  local tickPairs=contactCore.sweepX(collisionOrder,count,p,collisionCounters,resolveChassisPair,pred.enabled)
  if t then p.chSweep=p.chSweep+(profileNow()-t) end
  if p then
    local tickHits=p.chHits-beforeHits
    if tickHits>p.chHitsPeak then p.chHitsPeak=tickHits end
    if tickPairs>p.chPairsPeak then p.chPairsPeak=tickPairs end
    local touched=0
    for i=1,count do
      if collisionOrder[i]._chassisProfileTouchTick==trafficProfilerTick then touched=touched+1 end
    end
    p.chTouchCarsSum=p.chTouchCarsSum+touched
    if touched>p.chTouchCarsPeak then p.chTouchCarsPeak=touched end
  end
  if spikeStart then spikeContext.chassisMs=spikeContext.chassisMs+(profileNow()-spikeStart)*1000 end
end

-- Traffic pool stepping has no synthetic signal/phase/occupancy scheduler.
local function trafficPoolTick()
  -- No nearby AI queries are required when every active job is path-only.
  local needsSpatial=false
  for i=1,#trafficJobs do
    local j=trafficJobs[i]
    if not j.paused and not j.simplePathOnly and not j.manualEnabled and not j.disabled and not j.car.parkedStatus then
      needsSpatial=true;break
    end
  end
  if needsSpatial then spatialNeighbors.rebuild(trafficJobs,lifetime) end
  trafficProfilerTick=trafficProfilerTick+1
  local sample=trafficProfilerEnabled and (trafficProfilerTick % trafficProfilerStride)==0
  chassisSample=sample
  local poolStart=sample and profileNow() or nil
  if sample then profileStats.sampledPoolTicks=profileStats.sampledPoolTicks+1 end
  for _,job in ipairs(trafficJobs) do
    if not job.paused then
    local far=(job.rateHz==20)
    local stepDt=far and FAR_STEP or STEP
    local due=true
    if far then
      job.lodAccum=job.lodAccum+STEP
      due=job.lodAccum>=FAR_STEP-1e-8
      if due then job.lodAccum=math.max(0,job.lodAccum-FAR_STEP) end
    else
      job.lodAccum=0
    end
    if due and job.physicsSleeping and job.car.parkedStatus and not job.sleepWakeRequested and not job.manualEnabled then
      sleepReside(job,stepDt)
      job.simTime=job.simTime+stepDt;job.ticks=job.ticks+1
      if trafficProfilerEnabled then profileStats.deepSleepTicks=profileStats.deepSleepTicks+1 end
    elseif due then
      local jobStart=spikeContext and profileNow() or nil
      if spikeContext then spikeContext.cars=spikeContext.cars+1 end
      if sample then
        local t=profileNow(); loadTrafficJob(job); profileStats.loadSave=profileStats.loadSave+(profileNow()-t)
        mode="traffic"
        trafficTick(true,stepDt)
        t=profileNow(); saveTrafficJob(job); profileStats.loadSave=profileStats.loadSave+(profileNow()-t)
        profileStats.sampledCars=profileStats.sampledCars+1
      else
        loadTrafficJob(job)
        mode="traffic"
        trafficTick(false,stepDt)
        saveTrafficJob(job)
      end
      if jobStart then
        local elapsed=(profileNow()-jobStart)*1000
        if elapsed>spikeContext.worstCarMs then
          spikeContext.worstCarMs=elapsed
          spikeContext.worstCar=job.id or job.trafficJobId or -1
        end
      end
    end
  end
  end -- worker advances only cars it still owns
  mode="trafficPool"
  for _,job in ipairs(trafficJobs) do interactionEvents.expire(job,lifetime) end
  -- The ordinary traffic sweep also prepares transformed COL and correct
  -- collision radii for a SINGLE traffic car when a manual car is active.
  if #trafficJobs>1 or ((manualCollision or M._auxManualCollision or #M._registeredIds()>0 or next(atlasCollisions)) and #trafficJobs>0) then
    resolveTrafficContacts()
  elseif #trafficJobs==0 then
    for k=1,#collisionOrder do collisionOrder[k]=nil end
  end
  M._manualTrafficBoundsDirty=true
  if manualCollision and #trafficJobs>0 then resolveManualTrafficContacts() end
  if M._auxManualCollision and #trafficJobs>0 then M._withAuxManualSlot(resolveManualTrafficContacts) end
  local ids=M._registeredIds()
  if #trafficJobs>0 then
    for _,id in ipairs(ids) do M._withRegistered(id,resolveManualTrafficContacts) end
  end
  M._resolveManualManualContacts()
  -- Sleeping fragments retain collision ownership without initiating pairs.
  -- Earlier sleepers are the only earlier IDs an awake body must visit.
  local sleepers=M._registeredSleepingScratch
  local sleepingCount=0
  for i=1,#ids do
    local a=M._registeredManual[ids[i]]
    if a.body.fragmentSleeping then
      sleepingCount=sleepingCount+1;sleepers[sleepingCount]=a
    else
      for j=1,sleepingCount do M._solveRegisteredPair(sleepers[j],a) end
      for j=i+1,#ids do M._solveRegisteredPair(a,M._registeredManual[ids[j]]) end
    end
  end
  for i=#sleepers,1,-1 do sleepers[i]=nil end
  -- Include standalone GELua Spawn even when the pool contains no traffic.
  if next(atlasCollisions) then resolveAtlasTrafficContacts() end
  if trafficRecorder.active then trafficRecorder.frame(trafficJobs,STEP,lifetime) end
  chassisSample=false
  if spikeContext then
    spikeContext.poolTicks=spikeContext.poolTicks+1
    if sample then spikeContext.sampled=1 end
  end
  if poolStart then
    local dt=profileNow()-poolStart
    profileStats.pool=profileStats.pool+dt
    if dt>profileStats.poolMax then profileStats.poolMax=dt end
  end
end

local function contactCompressionForReport(i)
  local c = contacts and contacts[i]
  if c and c.hit and c.compression ~= nil then return clamp(c.compression,0,1) end
  return -1 -- no contact: GELua renders this wheel at full droop
end

-- Ambient wheel animation is GE-facing presentation telemetry. Update one
-- approximate scalar only when a pose is actually reported, not at every
-- physics step and not independently for each wheel.
function M.refreshTrafficWheelVisualSpeeds()
  local v,f=state.moveSpeed,state.forward
  local speed=clamp((v.x*f.x+v.y*f.y+v.z*f.z)*50,-55,55)
  local rates=state.wheelTreadSpeeds
  rates[1],rates[2],rates[3],rates[4]=speed,speed,speed,speed
end

local function reportTrafficPose()
  if mode ~= "traffic" or not obj or not obj.queueGameEngineLua or not state then return end
  M.refreshTrafficWheelVisualSpeeds()
  trafficSeq = trafficSeq + 1
  local speed = physics.speedKmh(state)
  local c1 = contactCompressionForReport(1)
  local c2 = contactCompressionForReport(2)
  local c3 = contactCompressionForReport(3)
  local c4 = contactCompressionForReport(4)
  local cmd = string.format(
    "if envTraffic and envTraffic._vluaTrafficPose then envTraffic._vluaTrafficPose(%d,%d,%d,%d,%d," ..
    "%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g," ..
    "%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g," ..
    "%.7g,%.7g,%.7g,%.7g,%d,%d,%d,%d,%d,%.7g,%d,%.5g,%d,%.7g,%.7g,%.7g,%.7g,%.5g,%.5g,%.5g,%.5g) end",
    vehicleId, trafficJobId, trafficSeq, ticks, droppedTicks,
    state.pos.x,state.pos.y,state.pos.z,
    state.right.x,state.right.y,state.right.z,
    state.forward.x,state.forward.y,state.forward.z,
    state.up.x,state.up.y,state.up.z,
    state.moveSpeed.x,state.moveSpeed.y,state.moveSpeed.z,
    state.turnSpeed.x,state.turnSpeed.y,state.turnSpeed.z,
    state.effectiveSteerAngle or state.steerAngle or 0,
    speed,lastAllowedSpeed,lastProximity,
    c1,c2,c3,c4,
    lastThreatId,
    (lastBraking and 1 or 0) + (state.currentGear==0 and 2 or 0) + (lastFollowCoasting and 4 or 0),
    trafficGroundMode,
    (trafficNeedsRoute==3 and 3 or trafficNeedsRoute==2 and 2 or trafficNeedsRoute and 1 or 0),
    agent and agent.pathIndex or 0,trafficSimTime,
    math.floor(tonumber(state.currentGear) or 1),tonumber(state.gasPedal) or 0,
    trafficJobById[trafficJobId] and trafficJobById[trafficJobId].ownerEpoch or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[1] or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[2] or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[3] or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[4] or 0,
    state._envTireSlipMps or 0,
    state._envTireSlipLockMps or 0,
    state._envTireSlipLateralMps or 0,
    state._envTireSlipSpinMps or 0
  )
  obj:queueGameEngineLua(cmd)
end

local function trafficPoseRow()
  M.refreshTrafficWheelVisualSpeeds()
  trafficSeq=trafficSeq+1
  local r=agent and agent._recovery
  local reason=agent and agent.lastLimiterKind or 'clear'
  local status=reason=='adaptive_forward' and 4
    or reason=='adaptive_reverse' and 5
    or reason=='adaptive_blocked' and 6
    or agent and agent._rerouteRequest and 12
    or reason=='junction_conflict' and 7
    or reason=='following' and 1
    or reason=='stationary_obstacle' and 2
    or reason=='collision_prediction' and 9
    or reason=='traffic_signal' and 10
    or 0
  local recoveryWait=localRecovery.waitRemaining(r)
  local workerBlocker=agent and agent._primaryBlockerId or -1
  if agent and agent._rerouteRequest==3 then
    workerBlocker=agent._rerouteBlocker
  end
  workerBlocker=finite(workerBlocker,-1)
  if workerBlocker>=0 and not (r and r.active) then
    -- Recovery may remember an old blocker even after it has moved wholly
    -- behind the chassis. Never show such a car as an ACTIVE forward blocker.
    for i=1,#(neighbors or {}) do
      local o=neighbors[i]
      if o.id==workerBlocker and rearFollowerGuard.isTrailing(car,o) then
        workerBlocker=-1
        break
      end
    end
  end
  local speed=physics.speedKmh(state)
  -- Only replace a generic DRIVE classification, and only when stationary.
  -- Every cause comes from the worker (not camera distance/presentation Hz).
  -- 22=ROUTE END, 24=GROUND WAIT,
  -- 25=GROUND STALE, 26=NO MOTION (THROTTLE), 27=NO ROUTE.
  local statusJob=trafficJobById[trafficJobId]
  -- A stationary normal follower/queue is not a recovery wait. Keep the
  -- pre-existing FOLLOW status for genuinely moving traffic.
  if status==1 and speed<2.5 and lastAllowedSpeed<1.25 then status=29 end
  if status==0 and speed<2.5 then
    local job=statusJob
    if job and job.wakeGroundPending then status=24
    elseif agent and agent._routeEndHold and lastAllowedSpeed<0.40 then status=22
    elseif agent and (not agent.path or #agent.path<2) then status=27
    elseif trafficGroundMode==3 then status=25
    elseif job and (job.noMotionThrottleSeconds or 0)>=3 then status=26 end
  end
  if statusJob and statusJob.car.parkedStatus then status=statusJob.car.parkedStatus end
  local c1=contactCompressionForReport(1)
  local c2=contactCompressionForReport(2)
  local c3=contactCompressionForReport(3)
  local c4=contactCompressionForReport(4)
  return string.format(
    "%d,%d,%d,%d,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d,%d,%d,%d,%d,%.7g,%d,%.5g,%d,%d,%d,%d,%d,%d,%.4g,%d,%.5g,%.7g,%.7g,%.7g,%.7g,%.5g,%.5g,%.5g,%.5g,%d,",
    trafficJobId,trafficSeq,ticks,droppedTicks,
    state.pos.x,state.pos.y,state.pos.z,
    state.right.x,state.right.y,state.right.z,
    state.forward.x,state.forward.y,state.forward.z,
    state.up.x,state.up.y,state.up.z,
    state.moveSpeed.x,state.moveSpeed.y,state.moveSpeed.z,
    state.turnSpeed.x,state.turnSpeed.y,state.turnSpeed.z,
    state.effectiveSteerAngle or state.steerAngle or 0,
    speed,lastAllowedSpeed,lastProximity,
    c1,c2,c3,c4,
    lastThreatId,(lastBraking and 1 or 0) + (state.currentGear==0 and 2 or 0) + (lastFollowCoasting and 4 or 0),trafficGroundMode,(trafficNeedsRoute==3 and 3 or trafficNeedsRoute==2 and 2 or trafficNeedsRoute and 1 or 0),
    agent and agent.pathIndex or 0,trafficSimTime,
    math.floor(tonumber(state.currentGear) or 1),tonumber(state.gasPedal) or 0,
    trafficJobById[trafficJobId] and trafficJobById[trafficJobId].ownerEpoch or 0,
    agent and agent.passDecisionCode or 0,
    agent and trafficAI.indicatorDirection(agent,car) or 0,
    trafficJobById[trafficJobId] and trafficJobById[trafficJobId].populationEpoch or 0,
    trafficJobById[trafficJobId] and trafficJobById[trafficJobId].physicsSleeping and 1 or 0,
    status,recoveryWait,workerBlocker,
    lifetime,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[1] or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[2] or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[3] or 0,
    state.wheelTreadSpeeds and state.wheelTreadSpeeds[4] or 0,
    state._envTireSlipMps or 0,
    state._envTireSlipLockMps or 0,
    state._envTireSlipLateralMps or 0,
    state._envTireSlipSpinMps or 0,
    statusJob and statusJob.waterDisabled and 1 or 0
  )
end

-- Retain the six slowest performance-only pose IPC batches each second.
local pipelineWindow={}
pipelineReset=function() pipelineWindow={} end
local function pipelineKeep(total,phase)
  local list=pipelineWindow
  local row={1,lifetime,total,phase.selectionMs or 0,phase.snapshotMs or 0,
    phase.neighborMs or 0,phase.serializeMs or 0,phase.encodeMs or 0,
    phase.queueMs or 0,phase.bytes or 0,phase.records or 0}
  if #list<6 then list[#list+1]=row;return end
  local slot=1
  for i=2,#list do if list[i][3]<list[slot][3] then slot=i end end
  if total>list[slot][3] then list[slot]=row end
end
local function reportPipelineWindow()
  if not trafficProfilerEnabled or not obj or not obj.queueGameEngineLua then return end
  local pose=pipelineWindow
  if #pose==0 then return end
  local rows={}
  local function addRow(e)
    rows[#rows+1]=string.format('{%d,%.7g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%.6g,%d,%d}',unpack(e,1,11))
  end
  for i=1,#pose do addRow(pose[i]) end
  obj:queueGameEngineLua('if envTraffic and envTraffic._vluaTrafficPipelineTrace then envTraffic._vluaTrafficPipelineTrace('
    ..tostring(vehicleId)..',{'..table.concat(rows,',')..'}) end')
  pipelineReset()
end

local reportTrafficPool
do
local trafficPoseRows={}
reportTrafficPool=function()
  if mode ~= "trafficPool" or not obj or not obj.queueGameEngineLua or #trafficJobs==0 then return end
  local pt=trafficProfilerEnabled and profileNow() or nil
  local reportStarted=pt and profileNow() or nil
  local rows=trafficPoseRows
  rows[1]="{"
  local n=1
  for _,job in ipairs(trafficJobs) do
    local sleepingStatus=job.physicsSleeping and job.car.parkedStatus
    local quiet=job.physicsSleeping and not sleepingStatus and not job.manualEnabled
    local due=not quiet or not job._sleepPoseAt or lifetime-job._sleepPoseAt>=.20-1e-8
      or job.trafficNeedsRoute or job._sleepPoseOwner~=job.ownerEpoch
    if not job.paused and due and (not sleepingStatus or job._parkedSleepReported~=sleepingStatus) then
      loadTrafficJob(job)
      mode="traffic"
      n=n+1;rows[n]=trafficPoseRow()
      saveTrafficJob(job)
      job._parkedSleepReported=sleepingStatus or nil
      job._sleepPoseAt=quiet and lifetime or nil
      job._sleepPoseOwner=quiet and job.ownerEpoch or nil
    end
  end
  mode="trafficPool"
  rows[n+1]="}"
  for i=n+2,#rows do rows[i]=nil end
  local encoded=table.concat(rows)
  local assembled=pt and profileNow() or nil
  local cmd
  if pt then
    -- Measure runtime construction of the Lua pose table on GELua. Chunk
    -- compilation still precedes this timestamp and cannot be measured here.
    cmd="if envTraffic and envTraffic._vluaTrafficPoseFlatBatch then local _poseAt=envTraffic._vluaTrafficPoseBuildStart(); envTraffic._vluaTrafficPoseFlatBatch("
      ..tostring(vehicleId)..","..encoded..",_poseAt,"..tostring(#encoded)..") end"
  else
    cmd=string.format(
      "if envTraffic and envTraffic._vluaTrafficPoseFlatBatch then envTraffic._vluaTrafficPoseFlatBatch(%d,%s) end",
      vehicleId,encoded)
  end
  local queueAt=pt and profileNow() or nil
  if pt then profileStats.poseSourceBytes=profileStats.poseSourceBytes+#cmd end
  obj:queueGameEngineLua(cmd)
  if pt then
    local ended=profileNow()
    pipelineKeep((ended-reportStarted)*1000,
      {snapshotMs=(assembled-reportStarted)*1000,serializeMs=(queueAt-assembled)*1000,
       queueMs=(ended-queueAt)*1000,bytes=#cmd,records=#rows-2})
    profileStats.report=profileStats.report+(ended-pt)
  end
end

end

local collisionReportedAt=0
local function reportAtlasCollisionStatus()
  if mode~='trafficPool' or not obj or not obj.queueGameEngineLua then return end
  local m=atlasCollision
  if not m or not atlasCollisions[m.id] then m=next(atlasCollisions) and select(2,next(atlasCollisions)) end
  local withCOL=0
  for i=1,#collisionOrder do
    if collisionOrder[i].car.collision then
      withCOL=withCOL+1
    end
  end
  -- The status receiver expects exactly 20 numeric fields. Build the
  -- argument list once, then serialize it without a fixed-length format
  -- string: adding counters must never crash the entire VLUA carrier.
  local fields={
    vehicleId,m and m.id or -1,m and m.gen or 0,m and m.serial or 0,
    #collisionOrder,withCOL,atlasNear,atlasNarrow,atlasHits,atlasManualNear,atlasManualHits,
    collisionCounters.atlasLateralProjected,collisionCounters.atlasVerticalSkipped,
    collisionCounters.atlasPredictedHits,collisionCounters.atlasPredictedManualHits,
    m and M.liveTriangleCollision.ready(m,m.serial) and 1 or 0,
    m and m.liveTriangles and #m.liveTriangles.faces or 0,
    M.liveTriangleStats.surfaceTests,M.liveTriangleStats.surfaceHits,
    M.liveTriangleStats.boxFallbacks,
  }
  for i=1,#fields do fields[i]=tostring(fields[i]) end
  obj:queueGameEngineLua(
    'if envTraffic and envTraffic._vluaAtlasCollisionStatus then envTraffic._vluaAtlasCollisionStatus('
      ..table.concat(fields,',')..') end')
  M.liveTriangleStats.surfaceTests=0
  M.liveTriangleStats.surfaceHits=0
  M.liveTriangleStats.boxFallbacks=0
  collisionCounters.atlasLateralProjected,collisionCounters.atlasVerticalSkipped=0,0
  atlasNear,atlasNarrow,atlasHits=0,0,0
  atlasManualNear,atlasManualHits=0,0
  collisionCounters.atlasPredictedHits,collisionCounters.atlasPredictedManualHits=0,0
end
local function reportTrafficCollisions()
  if mode~="trafficPool" or not obj or not obj.queueGameEngineLua then return end
  local v=collisionCounters
  if v.tested==0 and v.contacts==0 then return end
  obj:queueGameEngineLua(string.format(
    "if envTraffic and envTraffic._vluaTrafficCollisionStats then envTraffic._vluaTrafficCollisionStats(%d,%d,%d,%d,%d) end",
    vehicleId,v.tested,v.contacts,v.impulses,v.pairPredictedHits))
end

-- The profile window is the existing 1s VLUA window. The report uses
-- numeric scalar IPC once per second, never per pair or per car.
local function reportChassisProfiler()
  if not trafficProfilerEnabled or mode~="trafficPool" or not obj or not obj.queueGameEngineLua then return end
  local p=profileStats
  local fmt="%d,%.7g,%d,%d"
  for i=1,#chassisTimingKeys do fmt=fmt..",%.7g" end
  for i=1,#chassisCountKeys do fmt=fmt..",%.7g" end
  local values={vehicleId,math.max(0.001,trafficProfilerWindow),trafficProfilerStride,p.sampledPoolTicks}
  for i=1,#chassisTimingKeys do values[#values+1]=p[chassisTimingKeys[i]]*1000 end
  for i=1,#chassisCountKeys do values[#values+1]=p[chassisCountKeys[i]] end
  local cmd="if envTraffic and envTraffic._vluaTrafficChassisProfile then envTraffic._vluaTrafficChassisProfile("..string.format(fmt,unpack(values))..") end"
  obj:queueGameEngineLua(cmd)
end

-- V291: fixed-size per-worker stage report, sampled at the existing stride.
-- No per-car events or profiler-off IPC. Inclusive outer stage times in the
-- existing profile cannot be added to these nested component times.
function M._reportPhysicsStages()
  if not trafficProfilerEnabled or mode~='trafficPool' or not obj or not obj.queueGameEngineLua then return end
  local p=profileStats
  local values={vehicleId,trafficProfilerWindow,trafficProfilerStride,p.sampledCars,
    p.controls*1000,p.gravity*1000,p.air*1000,p.suspension*1000,
    p.tires*1000,p.groundPacket*1000,p.world*1000,p.groundPre*1000,
    p.integrate*1000,p.postWheel*1000,p.postCOL*1000,p.stabilization*1000,
    p.preCOLContacts,p.postCOLContacts,p.groundMissing,
    p.colPoints,p.colNoGround,p.colOverlaps,p.colProjected}
  local cmd='if envTraffic and envTraffic._vluaTrafficPhysicsStages then envTraffic._vluaTrafficPhysicsStages('..
    string.format('%.8g'..string.rep(',%.8g',#values-1),unpack(values))..') end'
  obj:queueGameEngineLua(cmd)
end

local function reportTrafficProfiler()
  if not trafficProfilerEnabled or mode~="trafficPool" or not obj or not obj.queueGameEngineLua then return end
  local window=math.max(0.001,trafficProfilerWindow)
  local p=profileStats
  reportChassisProfiler()
  obj:queueGameEngineLua(string.format(
    "if envTraffic and envTraffic._vluaTrafficProfile then envTraffic._vluaTrafficProfile(%d,%.7g,%d,%d,%d,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%.7g,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%.7g"..string.rep(",%d",12)..",%.7g,%.7g) end",
    vehicleId,window,trafficProfilerStride,p.sampledPoolTicks,p.sampledCars,
    p.pool*1000,p.poolMax*1000,p.loadSave*1000,p.ai*1000,p.contacts*1000,p.physics*1000,p.floor*1000,
    p.report*1000,p.groundInput*1000,p.neighborInput*1000,collectgarbage("count"),p.poseSourceBytes,p.aiSkipped,p.aiEvaluated,p.idlePhysicsSkipped,
    p.idleRejectedAuthority,p.idleRejectedContacts,p.idleRejectedGround,p.idleRejectedSupport,
    p.idleRejectedDriver,p.idleRejectedMotion,p.idleRejectedSupportChange,p.idleSettling,
    p.deepSleepTicks,p.deepSleepEntries,p.deepSleepWakes,p.deepSleepAiChecks,
    p.deepSleepSeconds,p.deepSleepReached1s,p.deepSleepReached5s,
    p.deepSleepReached10s,p.deepSleepReached30s,p.deepSleepWakeThrottle,
    p.deepSleepWakeApproach,p.deepSleepWakeImpulse,p.deepSleepWakeManual,
    p.deepSleepWakeContact,p.deepSleepWakeAuthority,p.deepSleepWakeOther,
    p.deepSleepOldGateBypassed,p.aiNeighbor*1000,p.aiDriver*1000
  ))
  trafficProfilerWindow=0
  trafficProfilerReportTimer=0
  M._reportPhysicsStages()
  profileStats=newProfileStats()
end

-- ---------------------------------------------------------------------------
-- Controller lifecycle/API
-- ---------------------------------------------------------------------------

-- The profiler timers (and lifetime/ground-data freshness) continue to use
-- real GFX dt. Only the fixed-step accumulator is accelerated.
local function setTrafficSimulationSpeed(value)
  trafficSimulationSpeed=math.max(1,math.min(20,math.floor((tonumber(value) or 1)+0.5)))
  -- Do not retain prior warped time debt when changing speeds.
  accumulator=0
  return trafficSimulationSpeed
end

-- Event-only GELua attribution. A shared carrier has multiple logical models.
local function forwardStallToGe(job,episode)
  if obj and obj.queueGameEngineLua then
    obj:queueGameEngineLua(string.format(
      'if envTraffic and envTraffic._vluaTrafficStallDump then envTraffic._vluaTrafficStallDump(%d,%d,%d,%d) end',
      vehicleId,job.id or -1,job.populationEpoch or 0,episode))
  end
end

function M.setTrafficStallWatch(value)
  if value==(stallWatch~=nil) then return end
  if value then
    stallWatch=require("controller/envTrafficCarrier/diagnostics/stallWatch")
  else
    stallWatch=nil
    for i=1,#trafficJobs do
      local job=trafficJobs[i]
      job._stallWatch=nil
      job._stallPollSim=nil
    end
  end
end

local function updateGFX(dt)
  if M._ambientStartupTiming and M._ambientStartupTiming.now()>120000 then M.cancelAmbientStartupProfile() end
  local traceEnabled=trafficProfilerEnabled and mode=="trafficPool"
  local frameStart=traceEnabled and profileNow() or nil
  local context
  local poolMs,poseMs,otherMs=0,0,0
  if traceEnabled then
    context={neighborMs=0,worstCar=-1,worstCarMs=0,poolTicks=0,cars=0,
      catchup=0,dropped=0,pairs=collisionCounters.tested,hits=collisionCounters.contacts,
      wakes=profileStats.deepSleepWakes,poseBytes=profileStats.poseSourceBytes,sampled=0,
      aiStart=profileStats.ai,physicsStart=profileStats.physics,
      contactsStart=profileStats.contacts,floorStart=profileStats.floor,
      loadStart=profileStats.loadSave,chassisMs=0,neighborChecks=0,neighborCalls=0}
    spikeContext=context
  end
  dt = tonumber(dt) or 0
  if dt < 0 then dt = 0 end
  lifetime = lifetime + dt
  if M.worldTrace.activeId()>0 then M.worldTrace.clock(lifetime,ticks) end
  reportTimer = reportTimer + dt
  if trafficProfilerEnabled and mode=="trafficPool" then
    trafficProfilerWindow=trafficProfilerWindow+dt
    trafficProfilerReportTimer=trafficProfilerReportTimer+dt
  end

  local advancedTraffic=false
  if enabled and (mode=="traffic" or mode=="trafficPool") then
    accumulator = accumulator + math.min(dt,0.25)*trafficSimulationSpeed
    local catchup = 0
    -- Multiplying dt without increasing this limit would drop 95% of the
    -- requested simulation at 20x. Each substep still uses the original STEP.
    local catchupBudget=MAX_CATCHUP*trafficSimulationSpeed
    local poolStart=traceEnabled and profileNow() or nil
    while accumulator+1e-9 >= STEP and catchup < catchupBudget do
      if mode == "trafficPool" then trafficPoolTick()
      elseif mode == "traffic" then trafficTick() end
      accumulator = math.max(0,accumulator - STEP)
      catchup = catchup + 1

    end
    advancedTraffic=catchup>0
    if poolStart then poolMs=(profileNow()-poolStart)*1000 end
    if context then context.catchup=catchup end
    if accumulator >= STEP then
      local lost = math.floor(accumulator / STEP)
      if context then context.dropped=lost end
      if mode=="trafficPool" then
        for _,job in ipairs(trafficJobs) do job.droppedTicks=(job.droppedTicks or 0)+lost end
      else
        droppedTicks = droppedTicks + lost
      end
      accumulator = accumulator - lost * STEP
    end
  end

  -- Simulation-time, profiler-independent, read-only forensic watchdog.
  -- Checkpoint progress is each job's actually integrated physics time, not
  -- real GFX dt or the requested fast-forward factor. Profiler is unchanged.
  if stallWatch and mode=="trafficPool" and advancedTraffic then
    stallWatch.poll(trafficJobs,lifetime,trafficSimulationSpeed,vehicleId,log,forwardStallToGe)
  end
  local poseStart=traceEnabled and profileNow() or nil
  if mode=="traffic" or mode=="trafficPool" then
    -- At high acceleration we must exchange poses with GELua more often,
    -- otherwise terrain sampling/route continuations lag seconds behind.
    local reportPeriod=TRAFFIC_REPORT_PERIOD/trafficSimulationSpeed
    if reportTimer >= reportPeriod then
      reportTimer = reportTimer % reportPeriod
      if mode == "trafficPool" then reportTrafficPool() else reportTrafficPose() end
    end
  end
  if poseStart then poseMs=(profileNow()-poseStart)*1000 end
  if mode=="trafficPool" then
    reportManualTrafficContacts()
    if M._auxManualCollision then M._withAuxManualSlot(reportManualTrafficContacts) end
    for _,id in ipairs(M._registeredIds()) do
      M._withRegistered(id,reportManualTrafficContacts)
    end
  end
  if mode=="trafficPool" or mode=="traffic" then interactionEvents.report(obj,vehicleId) end
  if manualTraceEnabled then flushManualTrace() end
  M.worldTrace.flush(obj,vehicleId)
  if mode=="trafficPool" and lifetime-collisionReportedAt>=1 then
    collisionReportedAt=lifetime
    reportTrafficCollisions()
    reportAtlasCollisionStatus()
  end
  if trafficRecorder.active then trafficRecorder.flush(obj,vehicleId) end
  if traceEnabled then
    context.pairs=collisionCounters.tested-context.pairs
    context.hits=collisionCounters.contacts-context.hits
    context.wakes=profileStats.deepSleepWakes-context.wakes
    context.poseBytes=profileStats.poseSourceBytes-context.poseBytes
    context.aiMs=(profileStats.ai-context.aiStart)*1000
    context.physicsMs=(profileStats.physics-context.physicsStart)*1000
    context.contactsMs=(profileStats.contacts-context.contactsStart)*1000
    context.floorMs=(profileStats.floor-context.floorStart)*1000
    context.loadMs=(profileStats.loadSave-context.loadStart)*1000
    otherMs=math.max(0,(profileNow()-frameStart)*1000-poolMs-poseMs)
    local total=(profileNow()-frameStart)*1000
    if total>=0.5 then spikeRecord(1,total,poolMs,poseMs,otherMs,context) end
    spikeContext=nil
  end
  if trafficProfilerEnabled and mode=="trafficPool" and trafficProfilerReportTimer>=1.0 then
    -- One bounded numeric batch each existing one-second reporting window.
    reportSpikeWindow()
    reportPipelineWindow()
    reportTrafficProfiler()
  end
end

local function init(jbeamData)
  if M._ambientStartupTiming then M.cancelAmbientStartupProfile() end
  vehicleId = (obj and obj.getID and obj:getID()) or -1
  enabled = false
  accumulator = 0
  lifetime = 0
  ticks = 0
  solverPasses = 0
  droppedTicks = 0
  mode = "idle"
  trafficJobs={}
  trafficJobById={}
  clearManualCollisionBody()
  M._withAuxManualSlot(clearManualCollisionBody)
  for id in pairs(M._registeredManual) do M._registeredManual[id]=nil end
  M._registeredIdsDirty=true
  interactionEvents.clear()
  manualTraceEnabled=false;manualTraceSession=0;manualTraceRows={};manualTraceDrops=0
  clearAtlasCollisionBody()
  atlasVisualAlignmentEnabled=false
  if stallWatch then stallWatch.reset();stallWatch=nil end
  for i=#collisionOrder,1,-1 do collisionOrder[i]=nil end
  collisionCounters.tested=0;collisionCounters.contacts=0;collisionCounters.impulses=0
  collisionCounters.pairPredictedHits=0
  trafficJobId = -1
  trafficNeedsRoute = false
  trafficSeq = 0
  trafficRecorder.reset()
  resetTrafficProfiler()
  raycastUsable = type(castRayStatic) == "function" and vec3 ~= nil
  raycastValidated = false
  downVec = raycastUsable and vec3(0,0,-1) or nil
  reportTimer = 0
  state=nil; agent=nil; car=nil; neighbors=nil; contacts=nil
end

M.init = init
M.reset = function(jbeamData) init(jbeamData or {}) end
M.updateGFX = updateGFX
M.startTraffic = startTraffic
M.setTrafficRoute = setTrafficRoute
M.setTrafficNeighbors = setTrafficNeighbors
M.setTrafficGround = setTrafficGround
M.clearTrafficJobs = clearTrafficJobs
M.addTrafficJob = addTrafficJob
M.setTrafficCollisionJob = setTrafficCollisionJob
M.setAtlasCollisionBody = setAtlasCollisionBody
M.setAtlasLiveTriangleTopology=function(id,gen,nodeCount,triangles)
  return M.liveTriangleCollision.setTopology(atlasCollisions[id],gen,nodeCount,triangles)
end
M.setAtlasLiveTriangleFrame=function(id,gen,serial,nodes)
  return M.liveTriangleCollision.setFrame(atlasCollisions[id],gen,serial,nodes)
end
M.clearAtlasLiveTriangles=function(id)
  return M.liveTriangleCollision.clear(atlasCollisions[id])
end
M.setAtlasCollisionPose = setAtlasCollisionPose
M.clearAtlasCollisionBody = clearAtlasCollisionBody
M.setManualCollisionCapture = setManualCollisionCapture
M.setCrashPenetrationCapture = M.depthTrace.enable
M.removeTrafficJob = removeTrafficJob
M.setTrafficVehicleGeometry = setTrafficVehicleGeometry
M.setTrafficVehicleHandling = setTrafficVehicleHandling
M.activateTrafficPool = activateTrafficPool
M.setTrafficRouteJob = setTrafficRouteJob
M.setTrafficDetourResultJob = setTrafficDetourResultJob
M.setTrafficDecisionTimingPercent = setTrafficDecisionTimingPercent
M.setTrafficManualJob = setTrafficManualJob
M.setTrafficPausedJob = setTrafficPausedJob
M.repositionTrafficJob = repositionTrafficJob
M.setTrafficPopulationEpochJob = setTrafficPopulationEpochJob
M.setTrafficNeighborsJob = setTrafficNeighborsJob
M.setTrafficGroundJob = setTrafficGroundJob
M.setTrafficGroundSamplesJob = setTrafficGroundSamplesJob
M.setTrafficGroundBatch = setTrafficGroundBatch
M.setTrafficStaticWorldBatch = setTrafficStaticWorldBatch
M.setTrafficWorldTrace = function(id,token,enabled)
  M.worldTrace.configure(id,token,enabled,trafficJobs,trafficJobById)
end
M.setTrafficRatesBatch = setTrafficRatesBatch
M.setTrafficSimulationSpeed = setTrafficSimulationSpeed
M.setTrafficBodySlidingTuning = function(config) require('envTraffic/physics/bodySlidingSettings').setAll(config) end
M.setTrafficHandlingTuning = function(config) return physics.setTuningConfig(config) end
M.setTrafficNeighborsBatch = setTrafficNeighborsBatch
M.setTrafficSignalsBatch = setTrafficSignalsBatch
M.setTrafficReplay = function(enabled,session,stream)
  trafficRecorder.set(enabled,session,stream,obj,vehicleId,lifetime)
end
M.setTrafficProfiler = setTrafficProfiler
M.resetTrafficProfiler = resetTrafficProfiler


-- Explicit one-shot worker startup timing. Installed by the first queued startup
-- command and removed before the acknowledgement; never profiles physics ticks.
function M.beginAmbientStartupProfile(token,attempt)
  if M._ambientStartupTiming then M._ambientStartupTiming.uninstall() end
  M._ambientStartupTiming=nil
  local C
  local ok,err=pcall(function()
  local started=os.clock()
  C=require('envTraffic/startupTiming').new(function() return (os.clock()-started)*1000 end)
  M._ambientStartupTiming=C;C.token=token;C.attempt=attempt;C.phase="workerCommands"
  for _,key in ipairs({'setTrafficHandlingTuning','setTrafficBodySlidingTuning','clearTrafficJobs',
    'addTrafficJob','setTrafficCollisionJob',
    'setTrafficPausedJob','setTrafficManualJob','activateTrafficPool'}) do
    C.wrap(M,key,'VLUA.'..key,true)
  end
  C.bind('VLUA.startTraffic',startTraffic,function(f) startTraffic=f end)
  C.bind('VLUA.unpackPath',unpackPath,function(f) unpackPath=f end)
  C.bind('VLUA.saveTrafficJob',saveTrafficJob,function(f) saveTrafficJob=f end)
  C.wrap(physics,'parseHandlingLine','VLUA.handling.parse')
  C.wrap(physics,'convertHandlingToGameUnits','VLUA.handling.convert')
  C.wrap(physics,'newState','VLUA.physics.newState')
  C.wrap(trafficAI,'newAgent','VLUA.ai.newAgent')
  C.wrap(trafficAI,'prepareRoute','VLUA.ai.prepareRoute')
  C.wrap(drivingProfile,'configure','VLUA.profile.configure')
  C.wrap(drivingProfile,'prepare','VLUA.profile.prepare')
  C.wrap(require('envTraffic/ai/routeGeometry'),'build','VLUA.routeGeometry.build')
  C.wrap(colPhysics,'validate','VLUA.COL.validate')
  C.wrap(require('controller/envTrafficCarrier/ai/junctionConflict'),'prepare','VLUA.junction.prepare')
  obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._ambientStartupWorkerEntered(%d,%d) end',token,attempt))
  end)
  if not ok then
    if C then C.uninstall() end
    M._ambientStartupTiming=nil
    obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._ambientStartupWorkerReport(%d,%d,{error=%q}) end',token,attempt,tostring(err)))
  end
end
function M.cancelAmbientStartupProfile(token,attempt)
  local C=M._ambientStartupTiming
  if not C or (token and (C.token~=token or C.attempt~=attempt)) then return end
  M._ambientStartupTiming=nil;C.uninstall()
end
function M.endAmbientStartupProfile(token,attempt)
  local C=M._ambientStartupTiming
  if not C or C.token~=token or C.attempt~=attempt then return end
  M.cancelAmbientStartupProfile(token,attempt)
  local data=C.export();data.commandWindowMs=C.now();data.clock='os.clock milliseconds (platform dependent)';data.jobs=#trafficJobs
  obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._ambientStartupWorkerReport(%d,%d,%s) end',C.token,C.attempt,require('envTraffic/startupTiming').luaLiteral(data)))
end
return M
