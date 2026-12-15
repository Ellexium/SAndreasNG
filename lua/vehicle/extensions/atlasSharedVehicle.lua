-- Native Atlas pulse executor: aggregated contact forces and optional
-- structural rotational protection at the JBeam physics-step boundary.
-- BeamNG node output is applyForceVector(cid, float3).

local M = {}
local impulses = {}
-- Optional end-to-end impulse tracing, keyed to the original GE reaction ID.
local traceEnabled=false
local traceConsumer=nil
local completed={}
local forceLimit=0 -- native force cap (shared with recorder metrics)
local strictEnabled=false
local strictClamped,strictBeforeNm,strictAfterNm=0,0,0
-- Diagnostic mode is explicitly opt-in. Native force recording is OFF by
-- default, including when the Node Snapshot UI is merely open.
local recorderOn=false
local recorderEvents={}
local recorderDropped=0
local recorderStats={}
local recorderNodePeaks={}
local RECORDER_EVENT_LIMIT=128
local recorderLastAngular=nil
-- The live JBeam node API reports vehicle-position-relative nodes in WORLD axes.
-- A sampled structural centroid is shared by the opt-in recorder and strict
-- native torque correction. It is not guaranteed to be the physical COM.
local nativeCaptureClock=0
local nativeMomentReference=nil
local nativeReferenceIds=nil
local nativeReferenceAge=0
local nativeReferenceValid=false
local nativeOrientLast=nil
local nativeAngLast=nil
local function safeXYZ(a)
  return a and type(a.x)=='number' and type(a.y)=='number' and type(a.z)=='number'
    and a.x==a.x and a.y==a.y and a.z==a.z
end
local function buildNativeReferenceIds()
  nativeReferenceIds={}
  local src=v and v.data and v.data.nodes
  if type(src)~='table' then return end
  local candidates={}
  for key,node in pairs(src) do
    if type(node)=='table' then
      local id=tonumber(node.cid or node.id or key)
      local mass=tonumber(node.nodeWeight or node.nodeMass or node.mass or node.weight)
      if id and id>=0 and mass and mass>=1.75 then
        candidates[#candidates+1]={id=id,m=mass}
      end
    end
  end
  table.sort(candidates,function(a,b) return a.id<b.id end)
  -- Distribute samples over the entire chassis rather than using only one face.
  local count=math.min(48,#candidates)
  for i=1,count do
    local idx=math.floor((i-0.5)*#candidates/count)+1
    nativeReferenceIds[i]=candidates[idx]
  end
end
local function updateNativeReference()
  if not nativeReferenceIds then buildNativeReferenceIds() end
  if type(obj.getNodePosition)~='function' then
    nativeReferenceValid=false;return
  end
  local x,y,z,m=0,0,0,0
  for i=1,#nativeReferenceIds do
    local row=nativeReferenceIds[i]
    local ok,p=pcall(obj.getNodePosition,obj,row.id)
    if recorderStats then recorderStats.momentNodeReads=(recorderStats.momentNodeReads or 0)+1 end
    if ok and safeXYZ(p) then
      x=x+p.x*row.m;y=y+p.y*row.m;z=z+p.z*row.m;m=m+row.m
    elseif recorderStats then recorderStats.momentNodeFailures=(recorderStats.momentNodeFailures or 0)+1 end
  end
  if m>0 then
    nativeMomentReference={x/m,y/m,z/m}
    nativeReferenceValid=true
  else nativeReferenceValid=false end
end
local function orientationSample(dt,stats)
  if type(obj.getDirectionVector)~='function' or
     type(obj.getDirectionVectorUp)~='function' then return end
  local ok,f,up=pcall(function() return obj:getDirectionVector(),obj:getDirectionVectorUp() end)
  if not ok or not safeXYZ(f) or not safeXYZ(up) then return end
  -- Right vector and unit frame all use the same world axes as node velocities.
  local rx=f.y*up.z-f.z*up.y
  local ry=f.z*up.x-f.x*up.z
  local rz=f.x*up.y-f.y*up.x
  local new={f.x,f.y,f.z,up.x,up.y,up.z,rx,ry,rz}
  if nativeOrientLast and dt>0 and dt<=0.03 then
    local old=nativeOrientLast
    local function cross(ax,ay,az,bx,by,bz)
      return ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx
    end
    local fx,fy,fz=cross(old[1],old[2],old[3],new[1],new[2],new[3])
    local ux,uy,uz=cross(old[4],old[5],old[6],new[4],new[5],new[6])
    local xx,xy,xz=cross(old[7],old[8],old[9],new[7],new[8],new[9])
    local wx,wy,wz=(fx+ux+xx)/(2*dt),(fy+uy+xy)/(2*dt),(fz+uz+xz)/(2*dt)
    local mag=math.sqrt(wx*wx+wy*wy+wz*wz)
    if mag<300 and mag==mag then
      stats.orientationAngularSamples=stats.orientationAngularSamples+1
      if mag>stats.maxOrientationAngularSpeedRadps then
        stats.maxOrientationAngularSpeedRadps=mag
        stats.maxOrientationAngularVelocityXYZRadps={wx,wy,wz}
      end
      stats.orientationAngularLastXYZRadps={wx,wy,wz}
      if nativeAngLast then
        local ax,ay,az=(wx-nativeAngLast[1])/dt,(wy-nativeAngLast[2])/dt,(wz-nativeAngLast[3])/dt
        local am=math.sqrt(ax*ax+ay*ay+az*az)
        if am>stats.maxOrientationAngularAccelRadps2 then stats.maxOrientationAngularAccelRadps2=am end
      end
      nativeAngLast={wx,wy,wz}
    end
  end
  nativeOrientLast=new
end
local function recorderResetStats()
  recorderStats={physicsSteps=0,activePhysicsSteps=0,physicsDt=0,
    maxPhysicsDt=0,maxConcurrent=0,maxUniqueForceNodes=0,
    peakNodeForce=0,peakForceCid=nil,forceClips=0,
    summedNodeForceNs=0,appliedImpulse={0,0,0},
    maxNativeAngularSpeedRadps=0,maxNativeAngularVelocityXYZRadps=nil,
    maxNativeAngularAccelRadps2=0,angularTelemetrySamples=0,
    queued=0,completed=0,forceCalls=0,
    nativeTimeStartS=nativeCaptureClock,nativeTimeEndS=nativeCaptureClock,
    orientationAngularSamples=0,maxOrientationAngularSpeedRadps=0,
    maxOrientationAngularAccelRadps2=0,orientationAngularLastXYZRadps=nil,
    signedAppliedAngularImpulseXYZNms={0,0,0},
    positiveYawAngularImpulseNms=0,negativeYawAngularImpulseNms=0,
    maxStepYawTorqueNm=0,maxStepTorqueMagnitudeNm=0,
    referenceNodeCount=nativeReferenceIds and #nativeReferenceIds or 0,
    momentReferenceMethod='mass_weighted_live_node_centroid_sample',
    momentReferenceStatus='not_yet_sampled',momentReferenceXYZM=nil,
    momentNodeReads=0,momentNodeFailures=0,
    forceNodePositionSamples=0}

  recorderEvents={}
  recorderDropped=0
  recorderNodePeaks={}
  -- Carry the prior angular velocity across readRecorderFrame boundaries so
  -- per-physics-step acceleration is continuous during the recording.
end
local function recorderEvent(row)
  if #recorderEvents<RECORDER_EVENT_LIMIT then
    recorderEvents[#recorderEvents+1]=row
  else
    recorderDropped=recorderDropped+1
  end
end
function M.setRecorderCapture(want)
  recorderOn=want==true
  recorderLastAngular=nil
  nativeCaptureClock=0; nativeMomentReference=nil
  nativeReferenceIds=nil;nativeReferenceAge=0; nativeReferenceValid=false
  nativeOrientLast=nil;nativeAngLast=nil
  recorderResetStats()
  if recorderOn then
    -- Existing pulses may already be mid-flight when the user toggles ON.
    -- Seed their counters rather than attempting arithmetic on nil.
    buildNativeReferenceIds()
    updateNativeReference()
    for i=1,#impulses do
      local imp=impulses[i]
      imp.recorderId=nil
      imp.recorderIX,imp.recorderIY,imp.recorderIZ=0,0,0
      imp.recorderSteps=0
      recorderEvent({kind='inFlightAtEnable',impulse={imp.jx,imp.jy,imp.jz},
        duration=imp.duration,alreadyElapsed=imp.age})
    end
  end
end
function M.readRecorderFrame()
  if not recorderOn then return nil end
  local peaks={}
  for cid,force in pairs(recorderNodePeaks) do peaks[#peaks+1]={cid,force} end
  table.sort(peaks,function(a,b)return a[2]>b[2] end)
  for i=#peaks,25,-1 do peaks[i]=nil end
  local result=recorderStats
  result.peakNodes=peaks
  result.events=recorderEvents
  result.droppedEvents=recorderDropped
  result.activePulsesAtFrameEnd=#impulses
  result.forceLimit=forceLimit -- forceLimit forward-declared below
  result.strictRotationEnabled=strictEnabled
  result.strictRotationClampedSteps=strictClamped
  result.strictRotationRemovedAngularImpulseNms=strictBeforeNm-strictAfterNm
  result.nativeTimeEndS=nativeCaptureClock
  result.momentReferenceStatus=nativeReferenceValid and 'sampled' or 'unavailable'
  if nativeReferenceValid then result.momentReferenceXYZM=nativeMomentReference end
  result.referenceNodeCount=nativeReferenceIds and #nativeReferenceIds or 0
  recorderResetStats()
  strictClamped=0;strictBeforeNm=0;strictAfterNm=0
  return result
end
-- Explicit opt-in native VLua -> GE crash recording bridge. No periodic IPC
-- is initiated by Atlas. EnvTraffic requests each frame while the UI runs.
function M.sendCrashRecorderFrame(sessionId)
  if not recorderOn then return false end
  if type(jsonEncode)~='function' or not obj or not obj.queueGameEngineLua then return false end
  local payload=M.readRecorderFrame()
  if not payload then return false end
  local ok,encoded=pcall(jsonEncode,payload)
  if not ok or type(encoded)~='string' then return false end
  local vid=obj:getID()
  obj:queueGameEngineLua(string.format(
    'if extensions.envTraffic and extensions.envTraffic._crashSnapshotReceiveNative then extensions.envTraffic._crashSnapshotReceiveNative(%d,%d,%q) end',
    tonumber(sessionId) or 0,vid,encoded))
  return true
end
local function speedNow()
  local ok,v=pcall(function() return obj:getVelocity() end)
  if not ok or not v then return -1 end
  return math.sqrt(v.x*v.x+v.y*v.y+v.z*v.z)
end
local function reportExecuted(imp)
  local vid=0
  pcall(function() vid=obj:getID() end)
  obj:queueGameEngineLua(string.format(
    'require("atlasShared/vehicleAtlas").reportReactionExecution(%q,%d,%d,%.12g,%.12g,%.12g,%.12g,%.12g,%.12g,%d,%d,%.12g,%.12g,%.12g)',
    imp.traceConsumer,vid,imp.traceId,imp.jx,imp.jy,imp.jz,
    imp.traceIX,imp.traceIY,imp.traceIZ,imp.traceSteps,imp.traceNodes,
    imp.age,imp.traceStartSpeed,speedNow()))
end
function M.setReactionTrace(want,consumer)
  traceEnabled=want==true
  traceConsumer=traceEnabled and consumer or nil
end

-- V044G26: reusable per-node force accumulation. Multiple active reaction
-- pulses often address the same 12-node Atlas face patch in the same physics
-- step. BeamNG force application is additive within a step, so sum those
-- contributions first and issue one applyForceVector call per touched node.
local forceX,forceY,forceZ,forceStamp={},{},{},{}
local touchedNodes={}
local forceStepStamp=0

-- V044G26: BeamNG float3 supports in-place :set(). Reuse one native force
-- vector for every applyForceVector call instead of allocating vec3()+toFloat3()
-- hundreds of thousands of times per capture. applyForceVector consumes the
-- value synchronously, so the same scratch object can be overwritten next call.
local forceVectorScratch=float3()
local strictLastFrame=nil
local strictFrameAge=0
local strictWX,strictWY,strictWZ=0,0,0
local strictReady=false
local strictSupport={}
local STRICT_MAX_SPEED=4.0 -- rad/s: permit legitimate low-speed impact rotation
local STRICT_MAX_ACCEL=35.0 -- rad/s^2: cap newly introduced native spin
local strictMass=1500

local function strictBuildSupport()
  if not nativeReferenceIds then buildNativeReferenceIds() end
  strictSupport={}
  -- Chassis node samples are selected once per native vehicle generation.
  for i=1,#nativeReferenceIds,2 do
    local n=nativeReferenceIds[i]
    strictSupport[#strictSupport+1]={cid=n.id,m=n.m,x=0,y=0,z=0}
  end
  strictMass=vehicleMassKg()
end

function M.setStrictRotationEnabled(enabled)
  if strictEnabled~=(enabled==true) then
    strictEnabled=enabled==true
    strictLastFrame=nil;strictFrameAge=0;strictReady=false
    strictWX,strictWY,strictWZ=0,0,0
    if strictEnabled then strictBuildSupport() end
  end
end

local function strictSampleAngular(dt)
  local f=obj:getDirectionVector()
  local u=obj:getDirectionVectorUp()
  local rx=f.y*u.z-f.z*u.y
  local ry=f.z*u.x-f.x*u.z
  local rz=f.x*u.y-f.y*u.x
  local old=strictLastFrame
  strictFrameAge=strictFrameAge+dt
  if not old then
    strictLastFrame={f.x,f.y,f.z,u.x,u.y,u.z,rx,ry,rz}
    strictReady=false
    strictFrameAge=0
    return
  end
  local changed=(f.x-old[1])^2+(f.y-old[2])^2+(f.z-old[3])^2+
    (u.x-old[4])^2+(u.y-old[5])^2+(u.z-old[6])^2>1e-12
  if not changed then
    if strictFrameAge>0.12 then strictWX,strictWY,strictWZ=0,0,0;strictReady=true end
    return
  end
  local inv=0.5/strictFrameAge
  local wx=((old[2]*f.z-old[3]*f.y)+(old[5]*u.z-old[6]*u.y)+(old[8]*rz-old[9]*ry))*inv
  local wy=((old[3]*f.x-old[1]*f.z)+(old[6]*u.x-old[4]*u.z)+(old[9]*rx-old[7]*rz))*inv
  local wz=((old[1]*f.y-old[2]*f.x)+(old[4]*u.y-old[5]*u.x)+(old[7]*ry-old[8]*rx))*inv
  strictFrameAge=0
  old[1],old[2],old[3]=f.x,f.y,f.z
  old[4],old[5],old[6]=u.x,u.y,u.z
  old[7],old[8],old[9]=rx,ry,rz
  -- A discontinuous orientation (reset/teleport) is not angular velocity.
  if wx*wx+wy*wy+wz*wz<10000 then
    strictWX,strictWY,strictWZ=wx,wy,wz
    strictReady=true
  else
    strictReady=false
  end
end

-- Apply a zero-net-force structural couple to the already aggregated native
-- forces. The mode changes only angular work; total linear impact remains.
local function strictProtectStep(count,dt)
  strictSampleAngular(dt)
  if not strictReady or count==0 then return end
  if #strictSupport<6 then return end
  local cx,cy,cz,mt=0,0,0,0
  for i=1,#strictSupport do
    local n=strictSupport[i]
    local pos=obj:getNodePosition(n.cid)
    n.x,n.y,n.z=pos.x,pos.y,pos.z
    cx=cx+n.x*n.m;cy=cy+n.y*n.m;cz=cz+n.z*n.m;mt=mt+n.m
  end
  if mt<=0 then return end
  cx,cy,cz=cx/mt,cy/mt,cz/mt
  local tx,ty,tz=0,0,0
  for i=1,count do
    local cid=touchedNodes[i]
    local p=obj:getNodePosition(cid)
    local x,y,z=p.x-cx,p.y-cy,p.z-cz
    local fx,fy,fz=forceX[cid],forceY[cid],forceZ[cid]
    tx=tx+y*fz-z*fy;ty=ty+z*fx-x*fz;tz=tz+x*fy-y*fx
  end
  local mag2=tx*tx+ty*ty+tz*tz
  if mag2<=1e-12 then return end
  local inertia=0
  -- The scalar inertia is a structural approximation for angular-impulse
  -- budgeting; the correction couple uses the exact sampled node positions.
  local kxx,kyy,kzz,kxy,kxz,kyz=0,0,0,0,0,0
  for i=1,#strictSupport do
    local n=strictSupport[i]
    local x,y,z=n.x-cx,n.y-cy,n.z-cz
    local weight=n.m/mt
    local xx,yy,zz=x*x,y*y,z*z
    inertia=inertia+weight*(xx+yy+zz)
    kxx=kxx+weight*(yy+zz);kyy=kyy+weight*(xx+zz);kzz=kzz+weight*(xx+yy)
    kxy=kxy-weight*x*y;kxz=kxz-weight*x*z;kyz=kyz-weight*y*z
  end
  inertia=strictMass*math.max(0.7,inertia*0.5)
  local dwx,dwy,dwz=tx*dt/inertia,ty*dt/inertia,tz*dt/inertia
  local delta=math.sqrt(dwx*dwx+dwy*dwy+dwz*dwz)
  if delta<=1e-12 then return end
  local allowed=math.min(1,STRICT_MAX_ACCEL*dt/delta)
  local wx,wy,wz=strictWX,strictWY,strictWZ
  local w2=wx*wx+wy*wy+wz*wz
  local limit2=math.max(STRICT_MAX_SPEED*STRICT_MAX_SPEED,w2)
  local b=2*(wx*dwx+wy*dwy+wz*dwz)
  local c=w2-limit2
  local root=(-b+math.sqrt(math.max(0,b*b-4*delta*delta*c)))/(2*delta*delta)
  allowed=math.max(0,math.min(allowed,root))
  if allowed>=0.999999 then return end
  -- K is the mass-weighted structural moment matrix. Inversion solves the
  -- desired torque correction with zero resultant force at the node centroid.
  local det=kxx*(kyy*kzz-kyz*kyz)-kxy*(kxy*kzz-kyz*kxz)+kxz*(kxy*kyz-kyy*kxz)
  if math.abs(det)<1e-6 then return end -- genuine degenerate node geometry
  local qx=(allowed-1)*tx
  local qy=(allowed-1)*ty
  local qz=(allowed-1)*tz
  local ax=((kyy*kzz-kyz*kyz)*qx+(kxz*kyz-kxy*kzz)*qy+(kxy*kyz-kxz*kyy)*qz)/det
  local ay=((kxz*kyz-kxy*kzz)*qx+(kxx*kzz-kxz*kxz)*qy+(kxy*kxz-kxx*kyz)*qz)/det
  local az=((kxy*kyz-kxz*kyy)*qx+(kxy*kxz-kxx*kyz)*qy+(kxx*kyy-kxy*kxy)*qz)/det
  -- A finite node-force limit is a real user-owned actuator contract.
  -- Scale the WHOLE zero-sum couple to fit it, rather than clipping each node
  -- independently (which would reintroduce torque and spurious translation).
  local correctionScale=1
  if forceLimit>0 then
    local limit2=forceLimit*forceLimit
    for i=1,#strictSupport do
      local n=strictSupport[i]
      local x,y,z=n.x-cx,n.y-cy,n.z-cz
      local weight=n.m/mt
      local fx=weight*(ay*z-az*y)
      local fy=weight*(az*x-ax*z)
      local fz=weight*(ax*y-ay*x)
      local mag2=fx*fx+fy*fy+fz*fz
      if mag2>0 then
        local cid=n.cid
        local bx,by,bz=0,0,0
        if forceStamp[cid]==forceStepStamp then
          bx,by,bz=forceX[cid],forceY[cid],forceZ[cid]
        end
        local b=2*(bx*fx+by*fy+bz*fz)
        local c=bx*bx+by*by+bz*bz-limit2
        local limit=(-b+math.sqrt(math.max(0,b*b-4*mag2*c)))/(2*mag2)
        correctionScale=math.min(correctionScale,math.max(0,limit))
      end
    end
  end
  if correctionScale<=1e-9 then return end
  for i=1,#strictSupport do
    local n=strictSupport[i]
    local x,y,z=n.x-cx,n.y-cy,n.z-cz
    local weight=n.m/mt*correctionScale
    local fx=weight*(ay*z-az*y)
    local fy=weight*(az*x-ax*z)
    local fz=weight*(ax*y-ay*x)
    local cid=n.cid
    if forceStamp[cid]~=forceStepStamp then
      forceStamp[cid]=forceStepStamp
      forceX[cid],forceY[cid],forceZ[cid]=fx,fy,fz
      count=count+1;touchedNodes[count]=cid
    else
      forceX[cid]=forceX[cid]+fx;forceY[cid]=forceY[cid]+fy;forceZ[cid]=forceZ[cid]+fz
    end
  end
  strictClamped=strictClamped+1
  strictBeforeNm=strictBeforeNm+math.sqrt(mag2)*dt
  strictAfterNm=strictAfterNm+math.sqrt(mag2)*(1-(1-allowed)*correctionScale)*dt
  return count
end

-- Limit is in Newtons per native node after all concurrent pulses are
-- accumulated. Zero preserves the unmodified V043 output.
local monitorEnabled=false
local monitorElapsed=0
local monitorPeak=0
local monitorClips=0
local monitorQueued=0
local monitorMaxConcurrent=0
function M.setActuatorForceLimit(limit)
  limit=tonumber(limit) or 0
  forceLimit=math.max(0,math.min(limit,3000000))
end
function M.setReactionMonitor(enabled)
  monitorEnabled=(enabled==true)
  monitorElapsed=0;monitorPeak=0;monitorClips=0
  monitorQueued=0;monitorMaxConcurrent=0
end
local function sendMonitor()
  local vid=obj:getID()
  obj:queueGameEngineLua(string.format(
    'require("atlasShared/vehicleAtlas").reportReactionMonitor(%d,%d,%.9g,%d,%d,%d)',
    vid,#impulses,monitorPeak,monitorClips,monitorQueued,monitorMaxConcurrent))
  monitorPeak=0;monitorClips=0;monitorQueued=0;monitorMaxConcurrent=0
end

local profiler={
  active=false,
  physicsSteps=0,
  activePhysicsSteps=0,
  impulseVisits=0,
  forceCalls=0,
  naiveForceCalls=0,
  forceCallsAvoided=0,
  forceVectorScratchReuses=0,
  maxUniqueForceNodes=0,
  queuedImpulses=0,
  queuedBatches=0,
  maxActiveImpulses=0,
  maxPatchNodes=0,
  sampleEvery=32,
  sampleCounter=0,
  sampledSteps=0,
  sampledCpuSec=0,
  maxSampleSec=0,
}


vehicleMassKg=function()
  local ok,m=pcall(function() return obj:getMass() end)
  m=ok and tonumber(m) or nil
  if m and m>1 then return m end

  local total=0.0
  local seen={}
  if v and v.data and v.data.nodes then
    for _,node in pairs(v.data.nodes) do
      local cid=node and (node.cid or node.id)
      if cid~=nil and not seen[cid] then
        seen[cid]=true
        local okMass,nm=pcall(function() return obj:getNodeMass(cid) end)
        nm=okMass and tonumber(nm) or tonumber(node.nodeWeight or node.weight)
        if nm and nm>0 then total=total+nm end
      end
    end
  end
  if total>1 then return total end
  return 1500.0
end

local function reportVehicleMass()
  local vid=0
  pcall(function() vid=obj:getID() end)
  local mass=vehicleMassKg()
  obj:queueGameEngineLua(string.format(
    "local a=require(\"atlasShared/vehicleAtlas\"); a.setVehicleMass(%d,%.9g)",
    vid,mass))
end

local function resetProfiler()
  profiler.physicsSteps=0
  profiler.activePhysicsSteps=0
  profiler.impulseVisits=0
  profiler.forceCalls=0
  profiler.naiveForceCalls=0
  profiler.forceCallsAvoided=0
  profiler.forceVectorScratchReuses=0
  profiler.maxUniqueForceNodes=0
  profiler.queuedImpulses=0
  profiler.queuedBatches=0
  profiler.maxActiveImpulses=0
  profiler.maxPatchNodes=0
  profiler.sampleCounter=0
  profiler.sampledSteps=0
  profiler.sampledCpuSec=0
  profiler.maxSampleSec=0
end

function M.startProfile()
  resetProfiler()
  profiler.active=true
end

function M.cancelProfile()
  profiler.active=false
end

function M.finishProfile()
  local sampledAvg=profiler.sampledSteps>0 and profiler.sampledCpuSec/profiler.sampledSteps or 0
  local estimatedActiveCpu=sampledAvg*profiler.activePhysicsSteps
  profiler.active=false
  local vid=0
  pcall(function() vid=obj:getID() end)
  obj:queueGameEngineLua(string.format(
    "require(\"atlasShared/vehicleAtlas\").reportVehicleProfile(%d,%d,%d,%d,%d,%d,%d,%d,%d,%.12g,%.12g,%.12g,%d,%d,%d,%d)",
    vid,
    profiler.physicsSteps,
    profiler.activePhysicsSteps,
    profiler.impulseVisits,
    profiler.forceCalls,
    profiler.queuedImpulses,
    profiler.queuedBatches,
    profiler.maxActiveImpulses,
    profiler.maxPatchNodes,
    profiler.sampledCpuSec,
    profiler.maxSampleSec,
    estimatedActiveCpu,
    profiler.naiveForceCalls,
    profiler.forceCallsAvoided,
    profiler.maxUniqueForceNodes,
    profiler.forceVectorScratchReuses
  ))
end

-- Reconstruct disconnected JBeam islands only for an explosion request.
-- Beams remain in the topology even when their native constraint has broken.
local function detachedIslands(prop)
  local nodes=v.data.nodes
  local parents, masses, valid={}, {}, {}
  local total=0
  for key,node in pairs(nodes) do
    local cid=tonumber(node.cid or node.id or key)
    if cid then
      parents[cid]=cid
      masses[cid]=prop and obj:getNodeMass(cid) or tonumber(node.nodeWeight or node.nodeMass or node.mass or node.weight) or 1
      valid[cid]=true
      total=total+1
    end
  end
  if total==0 then return {},{},nil end
  local function root(id)
    local p=parents[id]
    while p and p~=id do
      local ancestor=parents[p]
      if ancestor and ancestor~=p then parents[id]=ancestor end
      id=p;p=parents[id]
    end
    return id
  end
  local reference=prop and v.data.refNodes and v.data.refNodes[0]
  local referenceHasBeam=false
  local authored=prop and {}
  for _,beam in pairs(v.data.beams) do
    local a,b=tonumber(beam.id1),tonumber(beam.id2)
    local beamId=tonumber(beam.cid)
    if reference and (a==reference.ref or b==reference.ref) then referenceHasBeam=true end
    if authored and valid[a] and valid[b] then authored[a]=true;authored[b]=true end
    if valid[a] and valid[b] and beamId and not obj:beamIsBroken(beamId) then
      local ra,rb=root(a),root(b)
      if ra~=rb then parents[ra]=rb end
    end
  end
  -- The native ball uses a rail-constrained reference node rather than a
  -- beam to its shell. Keep that camera/reference assembly with the body;
  -- a broken structural beam must never be mistaken for such a reference.
  if reference and not referenceHasBeam and valid[reference.ref] and valid[reference.back] and v.data.slidenodes then
    for _,slide in pairs(v.data.slidenodes) do
      if slide.id==reference.ref and slide.attached and slide.fixToRail then
        parents[root(reference.ref)]=root(reference.back)
        break
      end
    end
  end
  local groups={}
  for cid in pairs(valid) do
    local id=root(cid)
    local group=groups[id]
    if not group then group={nodes={},mass=0,masses=prop and masses or nil};groups[id]=group end
    group.nodes[#group.nodes+1]=cid
    group.mass=group.mass+masses[cid]
  end
  local primary=nil
  for id,group in pairs(groups) do
    if not primary or group.mass>groups[primary].mass then primary=id end
  end
  local detached={}
  local islands={}
  for id,group in pairs(groups) do
    if id~=primary and ((prop and group.mass>0 and (#group.nodes>=2 or authored[group.nodes[1]])) or (#group.nodes>=2 and group.mass>=1)) then
      islands[#islands+1]=group
      for _,cid in ipairs(group.nodes) do detached[cid]=true end
    end
  end
  local byNode
  if prop then
    byNode={}
    for _,group in pairs(groups) do
      for _,cid in ipairs(group.nodes) do byNode[cid]=group end
    end
  end
  return islands,detached,groups[primary],byNode
end

function M.queueDetachedExplosion(blast)
  local islands=detachedIslands(blast.prop)
  if #islands==0 then return 0 end
  local center=obj:getPosition()
  local count=0
  for _,group in ipairs(islands) do
    local cx,cy,cz=0,0,0
    for _,cid in ipairs(group.nodes) do
      local pos=obj:getNodePosition(cid)
      cx=cx+pos.x;cy=cy+pos.y;cz=cz+pos.z
    end
    local inv=1/#group.nodes
    cx=cx*inv+center.x;cy=cy*inv+center.y;cz=cz*inv+center.z
    local dx,dy,dz=cx-blast.x,cy-blast.y,cz-blast.z
    local d=math.sqrt(dx*dx+dy*dy+dz*dz)
    if d<=blast.radius then
      local falloff=(1-d/math.max(blast.radius,0.001))^(blast.falloff or 1)
      local requested=blast.impulse*falloff
      local strength=blast.prop and requested or math.min(requested,group.mass*18)
      if strength>0 then
        if d<0.001 then dx,dy,dz=0,0,1;d=1 end
        local patch={}
        for _,cid in ipairs(group.nodes) do
          patch[#patch+1]={cid=cid,weight=1/#group.nodes}
        end
        M.queueImpulse({patch=patch,
          impulse={x=dx/d*strength,y=dy/d*strength,z=(dz/d+(blast.upBias or 0))*strength},
          duration=0.065,damageScale=1,strictContact=false,
          prop=blast.prop and {x=cx,y=cy,z=cz,speed=blast.prop.speed,up=blast.prop.up}},nil,group)
        count=count+1
      end
    end
  end
  return count
end

-- Whole-island response. Contact witnesses stay exterior in GE; the rigid
-- acceleration is distributed through real connected masses, not a light shell patch.
local function prepareProp(data,group)
  if not group then return false end
  local policy=require('atlasShared/propResponse')
  local nodes,byId={},{}
  local mass,cx,cy,cz,vx,vy,vz=0,0,0,0,0,0,0
  for _,cid in ipairs(group.nodes) do
    local node=v.data.nodes[cid]
    if node and (node.fixed==true or node.fixed==1) then return false end
    local m=group.masses[cid]
    if m>0 then
      local p,u=obj:getNodePosition(cid),obj:getNodeVelocityVector(cid)
      local row={cid=cid,m=m,x=p.x,y=p.y,z=p.z,vx=u.x,vy=u.y,vz=u.z,px=0,py=0,pz=0}
      nodes[#nodes+1]=row;byId[cid]=row
      mass=mass+m;cx=cx+p.x*m;cy=cy+p.y*m;cz=cz+p.z*m
      vx=vx+u.x*m;vy=vy+u.y*m;vz=vz+u.z*m
    end
  end
  if mass<=0 then return false end
  -- Reserve the UNDELIVERED part of every pulse, including other workers and
  -- blast stages. Membership is tested by node ID so a broken island cannot
  -- inherit another island's pending momentum.
  local pendingGain=0
  for _,imp in ipairs(impulses) do
    if imp.propPulse then
      local rem=(1+math.cos(math.pi*math.min(1,imp.age/imp.duration)))*0.5
      local share=0
      for _,pt in ipairs(imp.patch) do
        local row=byId[pt.cid]
        if row then
          local w=pt.weight*rem
          share=share+w
          row.px=row.px+imp.jx*w;row.py=row.py+imp.jy*w;row.pz=row.pz+imp.jz*w
        end
      end
      pendingGain=pendingGain+share*math.sqrt(imp.jx^2+imp.jy^2+imp.jz^2)/mass
      for _,pt in ipairs(imp.balancing) do
        local row=byId[pt.cid]
        if row then row.px=row.px+pt.x*rem;row.py=row.py+pt.y*rem;row.pz=row.pz+pt.z*rem end
      end
    end
  end
  cx,cy,cz=cx/mass,cy/mass,cz/mass
  for _,p in ipairs(nodes) do vx=vx+p.px;vy=vy+p.py;vz=vz+p.pz end
  vx,vy,vz=vx/mass,vy/mass,vz/mass
  local j,prop=data.impulse,data.prop
  local scale=policy.limit(vx,vy,vz,j.x/mass,j.y/mass,j.z/mass,prop.speed,prop.up)
  local gain=math.sqrt(j.x*j.x+j.y*j.y+j.z*j.z)/mass
  scale=math.min(scale,math.max(0,prop.speed-pendingGain)/math.max(gain,1e-12))
  if scale<=1e-8 then return false end
  j.x,j.y,j.z=j.x*scale,j.y*scale,j.z*scale
  local origin=obj:getPosition()
  local rx,ry,rz=prop.x-origin.x-cx,prop.y-origin.y-cy,prop.z-origin.z-cz
  local tx,ty,tz=ry*j.z-rz*j.y,rz*j.x-rx*j.z,rx*j.y-ry*j.x
  local torque=math.sqrt(tx*tx+ty*ty+tz*tz)
  local ax,ay,az=0,0,0
  if torque>1e-8 then
    ax,ay,az=tx/torque,ty/torque,tz/torque
  end
  local inertia,angularMomentum=0,0
  for _,p in ipairs(nodes) do
    p.x,p.y,p.z=p.x-cx,p.y-cy,p.z-cz
    p.tx,p.ty,p.tz=ay*p.z-az*p.y,az*p.x-ax*p.z,ax*p.y-ay*p.x
    inertia=inertia+p.m*(p.tx*p.tx+p.ty*p.ty+p.tz*p.tz)
    angularMomentum=angularMomentum+(p.m*(p.vx-vx)+p.px)*p.tx+
      (p.m*(p.vy-vy)+p.py)*p.ty+(p.m*(p.vz-vz)+p.pz)*p.tz
  end
  -- Scalar moment about the requested torque axis; additionally constrain
  -- the rotational velocity at every node, including pending torque.
  local spin=inertia>1e-8 and math.min(torque/inertia,math.max(0,8-math.max(0,angularMomentum/inertia))) or 0
  local spinScale=1
  for _,p in ipairs(nodes) do
    local dx,dy,dz=p.tx*spin,p.ty*spin,p.tz*spin
    if dx*dx+dy*dy+dz*dz>1e-16 then
      spinScale=math.min(spinScale,policy.limit(p.vx+p.px/p.m-vx,p.vy+p.py/p.m-vy,p.vz+p.pz/p.m-vz,
        dx,dy,dz,4,math.huge))
    end
  end
  spin=spin*spinScale
  local patch,balance={},{}
  for i,p in ipairs(nodes) do
    patch[i]={cid=p.cid,weight=p.m/mass}
    if spin>0 then balance[#balance+1]={cid=p.cid,x=p.m*p.tx*spin,y=p.m*p.ty*spin,z=p.m*p.tz*spin} end
  end
  data.patch,data.balancing=patch,balance
  data.damageScale,data.strictContact,data.propPulse=1,false,true
  return true
end

function M.queueImpulse(data,detached,group,byNode)
  if data.prop then
    if not group then
      local _,_,main,membership=detachedIslands(true)
      group,byNode=main,membership
    end
    if byNode and not data.excludeDetached then
      local scores,best={},0
      for _,pt in ipairs(data.patch) do
        local island=byNode[pt.cid]
        if island then
          local score=(scores[island] or 0)+pt.weight
          scores[island]=score
          if score>best then best,group=score,island end
        end
      end
    end
    if not prepareProp(data,group) then return end
  elseif data.excludeDetached then
    detached=detached or select(2,detachedIslands())
    local kept,sum={},0
    for _,node in ipairs(data.patch) do
      if not detached[node.cid] then
        kept[#kept+1]={cid=node.cid,weight=node.weight}
        sum=sum+node.weight
      end
    end
    if sum<=0 then return end
    for _,node in ipairs(kept) do node.weight=node.weight/sum end
    data.patch=kept
    if data.balancing then
      local retained={}
      for _,node in ipairs(data.balancing) do
        if not detached[node.cid] then retained[#retained+1]=node end
      end
      data.balancing=retained
    end
  end
  if profiler.active then
    profiler.queuedImpulses=profiler.queuedImpulses+1
    local pn=data and data.patch and #data.patch or 0
    if pn>profiler.maxPatchNodes then profiler.maxPatchNodes=pn end
  end
  local imp={
    patch=data.patch,
    jx=data.impulse.x,jy=data.impulse.y,jz=data.impulse.z,
    duration=data.duration,
    age=0.0,
    damageScale=data.damageScale or 1,
    balancing=data.balancing,strictContact=data.strictContact==true,propPulse=data.propPulse,
  }
  if traceEnabled and data.traceId and data.traceConsumer==traceConsumer then
    imp.traceConsumer=data.traceConsumer;imp.traceId=data.traceId
    imp.traceIX=0;imp.traceIY=0;imp.traceIZ=0
    imp.traceSteps=0;imp.traceNodes=0;imp.traceStartSpeed=speedNow()
  end
  if recorderOn then
    imp.recorderId=data.recorderId
    imp.recorderIX,imp.recorderIY,imp.recorderIZ=0,0,0
    imp.recorderSteps=0
    recorderStats.queued=recorderStats.queued+1
    local nodes={}
    for i=1,#(data.patch or {}) do
      nodes[i]={data.patch[i].cid,data.patch[i].weight}
    end
    recorderEvent({kind='queued',nativeTimeS=nativeCaptureClock,id=data.recorderId,consumer=data.traceConsumer,
      impulse={imp.jx,imp.jy,imp.jz},duration=imp.duration,
      damageScale=imp.damageScale,balancingNodes=imp.balancing and #imp.balancing or 0,
      atlasBox=data.atlasBox,atlasFace=data.atlasFace,patch=nodes})
  end
  impulses[#impulses+1]=imp
  if monitorEnabled then monitorQueued=monitorQueued+1 end
end

function M.queueImpulses(batch)
  if not batch then return end
  if profiler.active then profiler.queuedBatches=profiler.queuedBatches+1 end
  local detached,group,byNode
  for i=1,#batch do
    if batch[i].prop then
      local islands
      islands,detached,group,byNode=detachedIslands(true)
      break
    elseif batch[i].excludeDetached then
      detached=select(2,detachedIslands())
      break
    end
  end
  for i=1,#batch do
    M.queueImpulse(batch[i],detached,group,byNode)
  end
end

function M.onExtensionLoaded()
  impulses={}
  traceEnabled=false;traceConsumer=nil
  enablePhysicsStepHook()
  reportVehicleMass()
  log("I","AtlasVehicle","V062 native rigid-proxy actuator loaded; vehicle mass reported")
end

function M.onReset()
  impulses={}
  strictLastFrame=nil;strictFrameAge=0;strictReady=false
  if strictEnabled then strictBuildSupport() end
  if recorderOn then recorderResetStats() end
  reportVehicleMass()
end

function M.onPhysicsStep(dt)
  local activeCount=#impulses
  if strictEnabled and activeCount==0 and strictLastFrame then
    strictLastFrame=nil;strictFrameAge=0;strictReady=false
  end
  if recorderOn then
    nativeCaptureClock=nativeCaptureClock+dt
    nativeReferenceAge=nativeReferenceAge+dt
    -- Recompute structural center only at a manageable diagnostic cadence.
    if nativeReferenceAge>=0.0125 or not nativeReferenceValid then
      nativeReferenceAge=0
      updateNativeReference()
    end
    local s=recorderStats
    s.nativeTimeEndS=nativeCaptureClock
    orientationSample(dt,s)
    -- Native physics-step rotation, including short peaks between GE frames.
    -- The availability of obj:getAngularVelocity is engine-build dependent.
    local okAngular,ang=pcall(function() return obj:getAngularVelocity() end)
    if okAngular and ang and type(ang.x)=='number' and type(ang.y)=='number' and type(ang.z)=='number' then
      local x,y,z=ang.x,ang.y,ang.z
      if x==x and y==y and z==z then
        local rate=math.sqrt(x*x+y*y+z*z)
        if rate>s.maxNativeAngularSpeedRadps then
          s.maxNativeAngularSpeedRadps=rate
          s.maxNativeAngularVelocityXYZRadps={x,y,z}
        end
        if recorderLastAngular and dt>0 then
          local dx,dy,dz=x-recorderLastAngular[1],y-recorderLastAngular[2],z-recorderLastAngular[3]
          local accel=math.sqrt(dx*dx+dy*dy+dz*dz)/dt
          if accel>s.maxNativeAngularAccelRadps2 then s.maxNativeAngularAccelRadps2=accel end
        end
        recorderLastAngular={x,y,z}
        s.angularTelemetrySamples=s.angularTelemetrySamples+1
      end
    end
    s.physicsSteps=s.physicsSteps+1
    s.physicsDt=s.physicsDt+dt
    if dt>s.maxPhysicsDt then s.maxPhysicsDt=dt end
    if activeCount>0 then s.activePhysicsSteps=s.activePhysicsSteps+1 end
    if activeCount>s.maxConcurrent then s.maxConcurrent=activeCount end
  end
  if monitorEnabled and activeCount>monitorMaxConcurrent then monitorMaxConcurrent=activeCount end
  local doSample=false
  local sampleT0=nil

  if profiler.active then
    profiler.physicsSteps=profiler.physicsSteps+1
    if activeCount>0 then
      profiler.activePhysicsSteps=profiler.activePhysicsSteps+1
      if activeCount>profiler.maxActiveImpulses then profiler.maxActiveImpulses=activeCount end
      profiler.sampleCounter=profiler.sampleCounter+1
      if profiler.sampleCounter>=profiler.sampleEvery then
        profiler.sampleCounter=0
        doSample=true
        sampleT0=os.clock()
      end
    end
  end

  -- V044G26: sum every active pulse into a reusable per-node accumulator.
  -- This preserves the exact net external force for the step while avoiding
  -- repeated engine calls when several reaction pulses share actuator nodes.
  forceStepStamp=forceStepStamp+1
  local stamp=forceStepStamp
  local touchedCount=0
  local naiveCallsThisStep=0
  local completedCount=0
  local strictContactsOnly=true

  for i=#impulses,1,-1 do
    local imp=impulses[i]
    if strictEnabled and not imp.strictContact then strictContactsOnly=false end
    local duration=math.max(imp.duration,1e-5)
    local phase=math.min((imp.age+dt*0.5)/duration,1.0)
    local envelope=math.sin(math.pi*phase)
    local peakScale=math.pi/(2.0*duration)
    if imp.propPulse then
      -- Integrate the pulse exactly, including a short final partial step.
      envelope=(math.cos(math.pi*imp.age/duration)-
        math.cos(math.pi*math.min(1,(imp.age+dt)/duration)))/(2*dt)
      peakScale=1
    end
    local fx=imp.jx*peakScale*envelope
    local fy=imp.jy*peakScale*envelope
    local fz=imp.jz*peakScale*envelope
    local patch=imp.patch
    local patchCount=#patch
    local balance=imp.balancing
    local balanceCount=balance and #balance or 0
    local damageScale=imp.damageScale
    if recorderOn then
      -- Native-integrated totals below include balancing forces; do not
      -- mislabel pre-clamp local force as delivered momentum.
      local bx,by,bz=0,0,0
      if balanceCount>0 then
        for j=1,balanceCount do
          local pt=balance[j]
          bx=bx+pt.x;by=by+pt.y;bz=bz+pt.z
        end
      end
      imp.recorderIX=imp.recorderIX+(fx*damageScale+bx*peakScale*envelope)*dt
      imp.recorderIY=imp.recorderIY+(fy*damageScale+by*peakScale*envelope)*dt
      imp.recorderIZ=imp.recorderIZ+(fz*damageScale+bz*peakScale*envelope)*dt
      imp.recorderSteps=imp.recorderSteps+1
    end
    if imp.traceId then
      -- Integrate the force actually submitted to applyForceVector each physics
      -- step (weighted patches are normalized at Atlas build time).
      local weight=0
      for j=1,patchCount do weight=weight+patch[j].weight end
      local ix,iy,iz=fx*weight*damageScale,fy*weight*damageScale,fz*weight*damageScale
      if balanceCount>0 then
        for j=1,balanceCount do
          local v=balance[j]
          ix=ix+v.x*peakScale*envelope
          iy=iy+v.y*peakScale*envelope
          iz=iz+v.z*peakScale*envelope
        end
      end
      imp.traceIX=imp.traceIX+ix*dt
      imp.traceIY=imp.traceIY+iy*dt
      imp.traceIZ=imp.traceIZ+iz*dt
      imp.traceSteps=imp.traceSteps+1
      imp.traceNodes=imp.traceNodes+patchCount
    end

    if profiler.active then
      profiler.impulseVisits=profiler.impulseVisits+1
      naiveCallsThisStep=naiveCallsThisStep+patchCount+balanceCount
    end

    for j=1,patchCount do
      local pt=patch[j]
      local cid=pt.cid
      local w=pt.weight
      local wx,wy,wz=fx*w*damageScale,fy*w*damageScale,fz*w*damageScale
      if forceStamp[cid]~=stamp then
        forceStamp[cid]=stamp
        forceX[cid],forceY[cid],forceZ[cid]=wx,wy,wz
        touchedCount=touchedCount+1
        touchedNodes[touchedCount]=cid
      else
        forceX[cid]=forceX[cid]+wx
        forceY[cid]=forceY[cid]+wy
        forceZ[cid]=forceZ[cid]+wz
      end
    end

    -- Distributed structural reaction cancels ONLY rigid translation/rotation;
    -- it never places a single opposing impact on an arbitrary cabin node.
    -- Same smooth time envelope as the local damage impulse.
    if balanceCount>0 then
      for j=1,balanceCount do
        local pt=balance[j]
        local cid=pt.cid
        local wx,wy,wz=pt.x*peakScale*envelope,pt.y*peakScale*envelope,pt.z*peakScale*envelope
        if forceStamp[cid]~=stamp then
          forceStamp[cid]=stamp
          forceX[cid],forceY[cid],forceZ[cid]=wx,wy,wz
          touchedCount=touchedCount+1
          touchedNodes[touchedCount]=cid
        else
          forceX[cid]=forceX[cid]+wx
          forceY[cid]=forceY[cid]+wy
          forceZ[cid]=forceZ[cid]+wz
        end
      end
    end

    imp.age=imp.age+dt
    if imp.age>=duration then
      table.remove(impulses,i)
      if recorderOn then
        recorderStats.completed=recorderStats.completed+1
        recorderEvent({kind='completed',nativeTimeS=nativeCaptureClock,id=imp.recorderId,
          requestedImpulse={imp.jx,imp.jy,imp.jz},
          integratedBeforeNodeClamp={imp.recorderIX,imp.recorderIY,imp.recorderIZ},
          steps=imp.recorderSteps,actualDuration=imp.age})
      end
      if imp.traceId then
        completedCount=completedCount+1
        completed[completedCount]=imp
      end
    end
  end

  if strictEnabled and strictContactsOnly and touchedCount>0 then
    -- Resolve existing per-node force caps first so the safeguard operates on
    -- the actual force scheduled for native submission, not an idealized pulse.
    if forceLimit>0 then
      for i=1,touchedCount do
        local cid=touchedNodes[i]
        local fx,fy,fz=forceX[cid],forceY[cid],forceZ[cid]
        local mag=math.sqrt(fx*fx+fy*fy+fz*fz)
        if mag>forceLimit then
          local scale=forceLimit/mag
          forceX[cid],forceY[cid],forceZ[cid]=fx*scale,fy*scale,fz*scale
          if monitorEnabled then monitorClips=monitorClips+1 end
          if recorderOn then recorderStats.forceClips=recorderStats.forceClips+1 end
        end
      end
    end
    touchedCount=strictProtectStep(touchedCount,dt) or touchedCount
  end
  for i=1,touchedCount do
    local cid=touchedNodes[i]
    local fx,fy,fz=forceX[cid],forceY[cid],forceZ[cid]
    if (forceLimit>0 and (not strictEnabled or not strictContactsOnly)) or monitorEnabled or recorderOn then
      local mag=math.sqrt(fx*fx+fy*fy+fz*fz)
      if monitorEnabled and mag>monitorPeak then monitorPeak=mag end
      if forceLimit>0 and (not strictEnabled or not strictContactsOnly) and mag>forceLimit then
        local mul=forceLimit/mag
        fx,fy,fz=fx*mul,fy*mul,fz*mul
        if monitorEnabled then monitorClips=monitorClips+1 end
        if recorderOn then recorderStats.forceClips=recorderStats.forceClips+1 end
      end
    end
    if recorderOn then
      local mag=math.sqrt(fx*fx+fy*fy+fz*fz)
      local s=recorderStats
      s.summedNodeForceNs=s.summedNodeForceNs+mag*dt
      s.appliedImpulse[1]=s.appliedImpulse[1]+fx*dt
      s.appliedImpulse[2]=s.appliedImpulse[2]+fy*dt
      s.appliedImpulse[3]=s.appliedImpulse[3]+fz*dt
      if mag>s.peakNodeForce then s.peakNodeForce=mag;s.peakForceCid=cid end
      if mag>(recorderNodePeaks[cid] or 0) then recorderNodePeaks[cid]=mag end
      -- Actual FINAL (aggregated, capped) force at the receiver's LIVE node.
      -- Both node coordinates and force vectors are world-aligned axes.
      if nativeReferenceValid and type(obj.getNodePosition)=='function' then
        local okPos,pos=pcall(obj.getNodePosition,obj,cid)
        if okPos and safeXYZ(pos) then
          local r=nativeMomentReference
          local dx,dy,dz=pos.x-r[1],pos.y-r[2],pos.z-r[3]
          local tx,ty,tz=dy*fz-dz*fy,dz*fx-dx*fz,dx*fy-dy*fx
          local result=s.signedAppliedAngularImpulseXYZNms
          result[1]=result[1]+tx*dt;result[2]=result[2]+ty*dt;result[3]=result[3]+tz*dt
          if tz>0 then s.positiveYawAngularImpulseNms=s.positiveYawAngularImpulseNms+tz*dt
          else s.negativeYawAngularImpulseNms=s.negativeYawAngularImpulseNms+tz*dt end
          local torqueMag=math.sqrt(tx*tx+ty*ty+tz*tz)
          if torqueMag>s.maxStepTorqueMagnitudeNm then s.maxStepTorqueMagnitudeNm=torqueMag end
          if math.abs(tz)>s.maxStepYawTorqueNm then s.maxStepYawTorqueNm=math.abs(tz) end
          s.forceNodePositionSamples=s.forceNodePositionSamples+1
        else s.momentNodeFailures=s.momentNodeFailures+1 end
      end
    end
    forceVectorScratch:set(fx,fy,fz)
    obj:applyForceVector(cid,forceVectorScratch)
  end

  if recorderOn then
    local s=recorderStats
    s.forceCalls=s.forceCalls+touchedCount
    if touchedCount>s.maxUniqueForceNodes then s.maxUniqueForceNodes=touchedCount end
  end

  -- The trace is emitted only after the native API saw the final node calls.
  for i=1,completedCount do reportExecuted(completed[i]) end

  if profiler.active and activeCount>0 then
    profiler.naiveForceCalls=profiler.naiveForceCalls+naiveCallsThisStep
    profiler.forceCalls=profiler.forceCalls+touchedCount
    profiler.forceVectorScratchReuses=profiler.forceVectorScratchReuses+touchedCount
    profiler.forceCallsAvoided=profiler.forceCallsAvoided+(naiveCallsThisStep-touchedCount)
    if touchedCount>profiler.maxUniqueForceNodes then profiler.maxUniqueForceNodes=touchedCount end
  end

  if monitorEnabled then
    monitorElapsed=monitorElapsed+dt
    if monitorElapsed>=0.4 then
      monitorElapsed=monitorElapsed-0.4
      sendMonitor()
    end
  end

  if doSample then
    local d=os.clock()-sampleT0
    profiler.sampledSteps=profiler.sampledSteps+1
    profiler.sampledCpuSec=profiler.sampledCpuSec+d
    if d>profiler.maxSampleSec then profiler.maxSampleSec=d end
  end
end

function M.onExtensionUnloaded()
  impulses={}
  recorderOn=false
  recorderResetStats()
end

return M
