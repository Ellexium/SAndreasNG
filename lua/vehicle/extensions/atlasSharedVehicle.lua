-- Native Atlas blast/prop pulse executor at the JBeam physics-step boundary.
-- BeamNG node output is applyForceVector(cid, float3).

local M = {}
local contactAcceleration=require("atlasShared/contactAcceleration")
local controlledCrumple=require("atlasShared/controlledCrumple")
local explosionProtection=require("atlasShared/explosionProtection")
local explosionStructure=require("atlasShared/explosionStructure")
local structuralProtection=require("atlasShared/structuralProtection")
local contactProfile=require("atlasShared/contactProfile")
local propLimit=require("atlasShared/propResponse").limit
M.getExplosionProtectionStatus=explosionProtection.status
function M.igniteExplosion()
  controlledCrumple.suspendForBlast(.25)
  fire.igniteVehicle()
  return explosionStructure.detach()
end
function M.startCrumple(...)
  if contactProfile.active then return contactProfile.measure('crumpleSetup',controlledCrumple.start,...) end
  return controlledCrumple.start(...)
end
M.startContactProfile=contactProfile.start
M.stopContactProfile=contactProfile.stop
M.getContactProfile=contactProfile.status
M.clearCrumple=controlledCrumple.clear
M.getCrumpleStatus=controlledCrumple.status
M.setContactAcceleration=contactAcceleration.set
M.clearContactAcceleration=contactAcceleration.clear
M.getContactAccelerationStatus=contactAcceleration.status
local impulses = {}
-- Optional end-to-end impulse tracing, keyed to the original GE reaction ID.
local traceEnabled=false
local traceConsumer=nil
local completed={}
local forceLimit=0 -- native force cap (shared with recorder metrics)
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
-- A sampled structural centroid is used by the opt-in recorder; not the physical COM.
local nativeCaptureClock=0
local nativeMomentReference=nil
local nativeReferenceIds=nil
local nativeReferenceAge=0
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
  local x,y,z,m=0,0,0,0
  for i=1,#nativeReferenceIds do
    local row=nativeReferenceIds[i]
    local p=obj:getNodePosition(row.id)
    recorderStats.momentNodeReads=recorderStats.momentNodeReads+1
    if safeXYZ(p) then
      x=x+p.x*row.m;y=y+p.y*row.m;z=z+p.z*row.m;m=m+row.m
    else recorderStats.momentNodeFailures=recorderStats.momentNodeFailures+1 end
  end
  if m>0 then
    nativeMomentReference={x/m,y/m,z/m}
  else nativeMomentReference=nil end
end
local function orientationSample(dt,stats)
  local f,up=obj:getDirectionVector(),obj:getDirectionVectorUp()
  if not safeXYZ(f) or not safeXYZ(up) then return end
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
  nativeReferenceIds=nil;nativeReferenceAge=0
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
  result.crumple=controlledCrumple.status()
  result.clusterAcceleration=contactAcceleration.status()
  result.explosionProtection=explosionProtection.status()
  result.forceLimit=forceLimit
  result.nativeTimeEndS=nativeCaptureClock
  result.momentReferenceStatus=nativeMomentReference and 'sampled' or 'unavailable'
  result.momentReferenceXYZM=nativeMomentReference
  result.referenceNodeCount=nativeReferenceIds and #nativeReferenceIds or 0
  recorderResetStats()
  return result
end
-- Explicit opt-in native VLua -> GE crash recording bridge. No periodic IPC
-- is initiated by Atlas. EnvTraffic requests each frame while the UI runs.
function M.sendCrashRecorderFrame(sessionId)
  if not recorderOn then return false end
  if type(jsonEncode)~='function' then return false end
  local payload=M.readRecorderFrame()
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
  local vid=obj:getID()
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

-- Aggregate overlapping pulses into one native force call per touched node.
local forceX,forceY,forceZ,forceStamp={},{},{},{}
local touchedNodes={}
local forceStepStamp=0

-- applyForceVector consumes the reused float3 synchronously.
local forceVectorScratch=float3()
-- Limit is in Newtons per native node after all concurrent pulses are
-- accumulated. Zero preserves the unmodified V043 output.
local monitorEnabled=false
local monitorElapsed=0
local monitorPeak=0
local monitorClips=0
local monitorQueued=0
local monitorMaxConcurrent=0
function M.setActuatorForceLimit(limit)
  -- The native executor owns the final safety bound, including console input.
  forceLimit=math.max(0,math.min(tonumber(limit) or 0,3000000))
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

local function vehicleMassKg()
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
        local nm=obj:getNodeMass(cid) or tonumber(node.nodeWeight or node.weight)
        if nm and nm>0 then total=total+nm end
      end
    end
  end
  if total>1 then return total end
  return 1500.0
end

local function reportVehicleMass()
  local vid=obj:getID()
  local mass=vehicleMassKg()
  obj:queueGameEngineLua(string.format(
    "local a=require(\"atlasShared/vehicleAtlas\"); a.setVehicleMass(%d,%.9g)",
    vid,mass))
end

-- Reconstruct disconnected JBeam islands only for an explosion request.
-- Beams remain in the topology even when their native constraint has broken.
local function detachedIslands(prop,liveMass)
  local nodes=v.data.nodes
  local parents,masses={},{}
  for key,node in pairs(nodes) do
    local cid=tonumber(node.cid or node.id or key)
    if cid then
      parents[cid]=cid
      masses[cid]=(prop or liveMass) and obj:getNodeMass(cid) or tonumber(node.nodeWeight or node.nodeMass or node.mass or node.weight) or 1
    end
  end
  if next(parents)==nil then return {},{},nil end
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
    if authored and parents[a] and parents[b] then authored[a]=true;authored[b]=true end
    if parents[a] and parents[b] and beamId and not obj:beamIsBroken(beamId) then
      local ra,rb=root(a),root(b)
      if ra~=rb then parents[ra]=rb end
    end
  end
  -- The native ball uses a rail-constrained reference node rather than a
  -- beam to its shell. Keep that camera/reference assembly with the body;
  -- a broken structural beam must never be mistaken for such a reference.
  if reference and not referenceHasBeam and parents[reference.ref] and parents[reference.back] and v.data.slidenodes then
    for _,slide in pairs(v.data.slidenodes) do
      if slide.id==reference.ref and slide.attached and slide.fixToRail then
        parents[root(reference.ref)]=root(reference.back)
        break
      end
    end
  end
  local groups={}
  for cid in pairs(parents) do
    local id=root(cid)
    local group=groups[id]
    if not group then group={nodes={},mass=0,masses=(prop or liveMass) and masses or nil};groups[id]=group end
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
  return islands,detached,groups[primary]
end

local submitImpulse
function M.queueDetachedExplosion(blast)
  local islands=detachedIslands(blast.prop,true)
  if #islands==0 then return 0 end
  local center=obj:getPosition()
  local count=0
  for _,group in ipairs(islands) do
    local cx,cy,cz=0,0,0
    for _,cid in ipairs(group.nodes) do
      local pos=obj:getNodePosition(cid)
      local m=group.masses[cid]
      cx=cx+pos.x*m;cy=cy+pos.y*m;cz=cz+pos.z*m
    end
    local inv=1/group.mass
    cx=cx*inv+center.x;cy=cy*inv+center.y;cz=cz*inv+center.z
    local dx,dy,dz=cx-blast.x,cy-blast.y,cz-blast.z
    local d=math.sqrt(dx*dx+dy*dy+dz*dz)
    if d<=blast.radius and explosionStructure.isDebris(group) then
      local falloff=(1-d/math.max(blast.radius,0.001))^(blast.falloff or 1)
      local requested=blast.impulse*falloff
      local strength=blast.prop and requested or math.min(requested,group.mass*18)
      if strength>0 then
        if d<0.001 then dx,dy,dz=0,0,1;d=1 end
        local patch={}
        for _,cid in ipairs(group.nodes) do
          patch[#patch+1]={cid=cid,weight=group.masses[cid]/group.mass}
        end
        submitImpulse({patch=patch,
          impulse={x=dx/d*strength,y=dy/d*strength,z=(dz/d+(blast.upBias or 0))*strength},
          duration=0.065,damageScale=1,detachedExplosion=true,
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
  local scale=propLimit(vx,vy,vz,j.x/mass,j.y/mass,j.z/mass,prop.speed,prop.up)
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
      spinScale=math.min(spinScale,propLimit(p.vx+p.px/p.m-vx,p.vy+p.py/p.m-vy,p.vz+p.pz/p.m-vz,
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
  data.damageScale,data.propPulse=1,true
  return true
end

local function queueImpulse(data,detached,group)
  if data.prop then
    if not prepareProp(data,group) then return end
  elseif not data.detachedExplosion then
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
  controlledCrumple.suspendForBlast(data.duration+.15)
  explosionProtection.prepare(data)
  local imp={
    patch=data.patch,
    jx=data.impulse.x,jy=data.impulse.y,jz=data.impulse.z,
    duration=data.duration,
    age=0.0,
    damageScale=data.damageScale or 1,
    balancing=data.balancing,propPulse=data.propPulse,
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
    for i=1,#data.patch do
      nodes[i]={data.patch[i].cid,data.patch[i].weight}
    end
    recorderEvent({kind='queued',nativeTimeS=nativeCaptureClock,id=data.recorderId,consumer=data.traceConsumer,
      impulse={imp.jx,imp.jy,imp.jz},duration=imp.duration,
      damageScale=imp.damageScale,balancingNodes=imp.balancing and #imp.balancing or 0,
      atlasBox=data.atlasBox,atlasFace=data.atlasFace,patch=nodes,source='explosion'})
  end
  impulses[#impulses+1]=imp
  if monitorEnabled then monitorQueued=monitorQueued+1 end
end

submitImpulse=function(...)
  if contactProfile.active then return contactProfile.measure('pulseSetup',queueImpulse,...) end
  return queueImpulse(...)
end
function M.queueExplosionImpulses(batch)
  local first=batch[1]
  if not first then return end
  local _,detached,group=detachedIslands(first.prop and true or false)
  for i=1,#batch do
    submitImpulse(batch[i],detached,group)
  end
end

M.getStructureStatus=controlledCrumple.structureStatus
local function prepareStructure()
  structuralProtection.prepare()
  local changed=controlledCrumple.prepare()
  explosionStructure.prepare()
  return changed
end

-- A replacement notification can arrive for an already loaded VLua VM.
function M.refreshStructure()
  if prepareStructure() then
    nativeReferenceIds=nil;nativeMomentReference=nil
    M.onReset()
  else
    reportVehicleMass()
  end
end

function M.onExtensionLoaded()
  contactAcceleration.reset()
  controlledCrumple.reset()
  explosionProtection.reset()
  prepareStructure()
  explosionStructure.reset()
  impulses={}
  traceEnabled=false;traceConsumer=nil
  enablePhysicsStepHook()
  reportVehicleMass()
  log("I","AtlasVehicle","V095 collision actuator loaded")
end

function M.onReset()
  contactAcceleration.reset()
  controlledCrumple.reset()
  explosionProtection.reset()
  prepareStructure()
  explosionStructure.reset()
  impulses={}
  if recorderOn then recorderResetStats() end
  reportVehicleMass()
end

local function pulseStep(dt)
  explosionProtection.begin(dt)
  local activeCount=#impulses
  if activeCount==0 and not recorderOn and not monitorEnabled then return end
  if recorderOn then
    nativeCaptureClock=nativeCaptureClock+dt
    nativeReferenceAge=nativeReferenceAge+dt
    -- Recompute structural center only at a manageable diagnostic cadence.
    if nativeReferenceAge>=0.0125 or not nativeMomentReference then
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

  forceStepStamp=forceStepStamp+1
  local stamp=forceStepStamp
  local touchedCount=0
  local completedCount=0

  for i=#impulses,1,-1 do
    local imp=impulses[i]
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

    for j=1,patchCount do
      local pt=patch[j]
      local cid=pt.cid
      local w=pt.weight
      local wx,wy,wz=fx*w*damageScale,fy*w*damageScale,fz*w*damageScale
      explosionProtection.add(cid,wx,wy,wz)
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
        explosionProtection.add(cid,wx,wy,wz)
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

  for i=1,touchedCount do
    local cid=touchedNodes[i]
    local fx,fy,fz=forceX[cid],forceY[cid],forceZ[cid]
    fx,fy,fz=explosionProtection.limit(cid,fx,fy,fz,dt)
    if forceLimit>0 or monitorEnabled or recorderOn then
      local mag=math.sqrt(fx*fx+fy*fy+fz*fz)
      if monitorEnabled and mag>monitorPeak then monitorPeak=mag end
      if forceLimit>0 and mag>forceLimit then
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
      if nativeMomentReference then
        local pos=obj:getNodePosition(cid)
        if safeXYZ(pos) then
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
  for i=1,completedCount do reportExecuted(completed[i]);completed[i]=nil end

  if monitorEnabled then
    monitorElapsed=monitorElapsed+dt
    if monitorElapsed>=0.4 then
      monitorElapsed=monitorElapsed-0.4
      sendMonitor()
    end
  end

end

M.onBeamBroke=controlledCrumple.invalidateBeam

function M.onPhysicsStep(dt)
  if contactProfile.active then
    contactProfile.step(dt,contactAcceleration,controlledCrumple,pulseStep,#impulses>0)
  else
    contactAcceleration.step(dt)
    controlledCrumple.step(dt)
    pulseStep(dt)
  end
end

function M.clearConsumerResponses()
  contactAcceleration.clear()
  controlledCrumple.clear()
  impulses={}
end

function M.onExtensionUnloaded()
  contactProfile.stop()
  contactAcceleration.clear()
  controlledCrumple.unload()
  explosionProtection.reset()
  structuralProtection.reset()
  explosionStructure.unload()
  impulses={}
  recorderOn=false
  recorderResetStats()
end

return M
