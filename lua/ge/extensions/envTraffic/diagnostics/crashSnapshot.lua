-- EnvTraffic V303 | Opt-in native-player vs traffic crash flight recorder.
-- Observational only. This module does not change collision, worker or JBeam authority.
-- Low-level Atlas GE and native VLua streams are *both* captured when Atlas V054 is present.
local M={}
local storage=require('envTraffic/config/storage')
local capturing=false
local finishing=false
local runId=0
local data=nil
local atlas=nil
local playerId=nil
local playerObject=nil
local elapsed=0
local simElapsed=0
local finishTimer=0
local nativeTimer=0
local trafficTimer=0
local prevAngular=nil
local prevBodyQuaternion=nil
local prevBodyT=nil
local prevBodyOmega=nil
local prevBodyOmegaT=nil
local prevYaw=nil
local runningYaw=0
local maxBodyAngular=0
local maxBodyAngularAccel=0
local bodySamples=0
local contactCounts={}
-- V305 depth instrumentation is sampled in the shared traffic worker.
local depthPackets=0
local depthSamples=0
local depthOverlaps=0
local peakRealDepth=0
local peakSolverDepth=0
local peakSimultaneousReal=0
local peakSimultaneousSolver=0
local maxSimultaneousRealDepthSum=0
local depthCarSummary={}
local depthBridge=nil
local lastDepthPacketSerial={}
local MAX_DEPTH_PACKETS=6400
local MAX_DEPTH_CONTACTS=4
local function setWorkerDepth(enabled)
  if not depthBridge then
    local ok,result=pcall(require,'envTraffic/bridge/workerBridge')
    if ok and type(result)=='table' then depthBridge=result end
  end
  if depthBridge and type(depthBridge.setCrashPenetrationCapture)=='function' then
    local ok,err=pcall(depthBridge.setCrashPenetrationCapture,enabled,runId,playerId or 0)
    if not ok and data then data.limitations[#data.limitations+1]='Worker depth capture toggle failed: '..tostring(err) end
    return ok
  end
  if enabled and data then
    data.limitations[#data.limitations+1]='Worker depth telemetry could not be armed (bridge unavailable)'
  end
  return false
end

local lastContactByCar={}
local repeatedContacts=0
local maxConsecutiveContacts=0
local workerCarNames={}
local nativeMomentSamples=0
local maxNativeMomentAbsYaw=0
local totalNativeMoment={0,0,0}
local totalPositiveYaw=0
local totalNegativeYaw=0
local nativeOrientationSamples=0
local maxNativeOrientationRate=0
local prevSampleTime=nil
local frames=0
local workerEvents=0
local nativePackets=0
local droppedFrames=0
local droppedEvents=0
local maxAngular=0
local maxAngularAccel=0
local maxImpulse=0
local totalReactionEvents=0
local nativeReady=false
local lastPath=nil
local lastError=nil
local lastSummary=nil
local MAX_FRAMES=5400
local MAX_WORKER_EVENTS=18000
local MAX_REACTION_EVENTS=18000
local MAX_NATIVE_PACKETS=2400
local function sane(v)
  return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge and math.abs(v)<1e15
end
local function vec(v)
  if not v or not sane(v.x) or not sane(v.y) or not sane(v.z) then return nil end
  return {v.x,v.y,v.z}
end
local function magnitude(v)
  if not v then return nil end
  return math.sqrt(v[1]^2+v[2]^2+v[3]^2)
end
local function deriveBodyAngular(q,tm)
  if type(q)~='table' or #q~=4 then return nil end
  local x,y,z,w=q[1],q[2],q[3],q[4]
  if not (sane(x) and sane(y) and sane(z) and sane(w)) then return nil end
  local n=math.sqrt(x*x+y*y+z*z+w*w)
  if n<1e-9 then return nil end
  x,y,z,w=x/n,y/n,z/n,w/n
  local yaw=math.atan2(2*(w*z+x*y),1-2*(y*y+z*z))
  local yawIncrement=nil
  local row={orientationXYZW={x,y,z,w},yawWrappedRad=yaw,yawUnwrappedRad=runningYaw,
    status='first_sample',basis='Atlas_body_quaternion_world_axes'}
  if prevYaw then
    local dy=yaw-prevYaw
    if dy>math.pi then dy=dy-2*math.pi elseif dy< -math.pi then dy=dy+2*math.pi end
    runningYaw=runningYaw+dy
    yawIncrement=dy
    row.yawUnwrappedRad=runningYaw
    row.cumulativeYawTurns=runningYaw/(2*math.pi)
  end
  prevYaw=yaw
  if prevBodyQuaternion and prevBodyT and tm>prevBodyT then
    local dt=tm-prevBodyT
    local a=prevBodyQuaternion
    -- qCurrent * conjugate(qPrevious) gives WORLD-frame delta rotation.
    local ax,ay,az,aw=a[1],a[2],a[3],a[4]
    local dx=w*(-ax)+x*aw+y*(-az)-z*(-ay)
    local dy=w*(-ay)-x*(-az)+y*aw+z*(-ax)
    local dz=w*(-az)+x*(-ay)-y*(-ax)+z*aw
    local dw=w*aw+x*ax+y*ay+z*az
    if dw<0 then dx,dy,dz,dw=-dx,-dy,-dz,-dw end
    local sn=math.sqrt(dx*dx+dy*dy+dz*dz)
    local angle=2*math.atan2(sn,math.max(0,dw))
    if dt>0 and dt<0.5 and angle<math.pi then
      local scale=sn>1e-9 and angle/(sn*dt) or 0
      local omega={dx*scale,dy*scale,dz*scale}
      row.angularVelocityWorldXYZRadps=omega
      row.angularSpeedRadps=magnitude(omega)
      row.signedYawRateRadps=yawIncrement and yawIncrement/dt
      row.status='sampled'
      bodySamples=bodySamples+1
      if row.angularSpeedRadps>maxBodyAngular then maxBodyAngular=row.angularSpeedRadps end
      if prevBodyOmega and prevBodyOmegaT and tm>prevBodyOmegaT then
        local accelDt=tm-prevBodyOmegaT
        row.angularAccelerationWorldXYZRadps2={(omega[1]-prevBodyOmega[1])/accelDt,
          (omega[2]-prevBodyOmega[2])/accelDt,(omega[3]-prevBodyOmega[3])/accelDt}
        row.angularAccelerationMagnitudeRadps2=magnitude(row.angularAccelerationWorldXYZRadps2)
        if row.angularAccelerationMagnitudeRadps2>maxBodyAngularAccel then
          maxBodyAngularAccel=row.angularAccelerationMagnitudeRadps2
        end
      end
      prevBodyOmega=omega;prevBodyOmegaT=tm
    end
  end
  prevBodyQuaternion={x,y,z,w};prevBodyT=tm
  return row
end
local function invoke(obj,method)
  if not obj then return nil end
  local f=obj[method]
  if type(f)~='function' then return nil end
  local ok,value=pcall(f,obj)
  return ok and value
end
local function vehicle()
  if not be or type(be.getPlayerVehicle)~='function' then return nil end
  local ok,value=pcall(be.getPlayerVehicle,be,0)
  if ok then return value end
end
local function playerState(v,dt)
  if not v then return {status='no_player_vehicle'} end
  local p=vec(invoke(v,'getPosition'))
  local lv=vec(invoke(v,'getVelocity'))
  local q=invoke(v,'getRotation')
  local qrow=q and sane(q.x) and sane(q.y) and sane(q.z) and sane(q.w) and {q.x,q.y,q.z,q.w} or nil
  local mass=invoke(v,'getMass')
  local id=invoke(v,'getID')
  local model=invoke(v,'getJBeamFilename')
  return {status='sampled',id=id,model=model,positionXYZM=p,velocityXYZMps=lv,
    orientationXYZW=qrow,massKg=mass,speedMps=magnitude(lv)}
end
local function append(list,row,cap)
  if #list>=cap then droppedEvents=droppedEvents+1;return false end
  list[#list+1]=row
  return true
end
local function nativeCommand(v,command)
  if not v then return false end
  local f=v.queueLuaCommand
  if type(f)~='function' then return false end
  return pcall(f,v,command)
end
local function nativeBegin(v)
  if not v then return false end
  return nativeCommand(v,'if extensions.atlasSharedVehicle and extensions.atlasSharedVehicle.setRecorderCapture then extensions.atlasSharedVehicle.setRecorderCapture(true) end')
end
local function nativeRequest(v)
  if not v or not data or not nativeReady then return end
  -- Actual Atlas actuator telemetry is encoded by the vehicle and returned to GE.
  local cmd='if extensions.atlasSharedVehicle and extensions.atlasSharedVehicle.sendCrashRecorderFrame then extensions.atlasSharedVehicle.sendCrashRecorderFrame('..runId..') end'
  nativeCommand(v,cmd)
end
local function nativeEnd(v)
  if v then nativeRequest(v) end
  nativeCommand(v,'if extensions.atlasSharedVehicle and extensions.atlasSharedVehicle.setRecorderCapture then extensions.atlasSharedVehicle.setRecorderCapture(false) end')
end
local function setupAtlas()
  local ok,value=pcall(require,'atlasShared/vehicleAtlas')
  if not ok or type(value)~='table' then
    data.limitations[#data.limitations+1]='Atlas GE API was not available: '..tostring(value)
    return
  end
  atlas=value
  if type(atlas.acquire)=='function' then atlas.acquire('envTrafficCrashRecorder',false) end
  if type(atlas.ensureVehicle)=='function' then atlas.ensureVehicle(playerObject) end
  if type(atlas.setRecorderCapture)=='function' and type(atlas.sampleRecorderFrame)=='function' then
    atlas.setRecorderCapture(true,playerId)
  else
    data.limitations[#data.limitations+1]='Atlas GE contact/receiver recorder API not available'
  end
  if type(atlas.setReactionTraceReceiver)=='function' and type(atlas.setReactionTrace)=='function' then
    atlas.setReactionTraceReceiver('envTraffic',function(vid,traceId,rx,ry,rz,ix,iy,iz,steps,nodes,age,startSpeed,endSpeed)
      if not data then return end
      append(data.execution,{t=elapsed,vehicleId=vid,traceId=traceId,
        requestedImpulseXYZNs={rx,ry,rz},integratedImpulseXYZNs={ix,iy,iz},
        steps=steps,nodeCalls=nodes,durationS=age,startSpeedMps=startSpeed,endSpeedMps=endSpeed},MAX_REACTION_EVENTS)
    end)
    atlas.setReactionTrace('envTraffic',playerObject,true)
  else
    data.limitations[#data.limitations+1]='Atlas end-to-end trace callback unavailable'
  end
end
local function drainAtlas()
  if not atlas or type(atlas.sampleRecorderFrame)~='function' or not data then return end
  local ok,frame=pcall(atlas.sampleRecorderFrame,playerId)
  if not ok or type(frame)~='table' or frame.available~=true then return end
  -- An Atlas body sample is derived on EVERY GE tick, not only 10 Hz.
  -- The native GE getRotation() field stayed nearly static in both V303 cases.
  local body=deriveBodyAngular(frame.orientation,simElapsed)
  local current=data.frames[#data.frames]
  if current and current.t==elapsed then
    current.atlasBody=body
    if body then
      current.atlasBody.originXYZM=frame.origin
      current.atlasBody.rotationMode=frame.rotationMode
    end
  end
  local ev=frame.events or {}
  for i=1,#ev do
    local item=ev[i]
    item.t=elapsed
    if item.contactPoint and item.deliveredImpulse then
      local cp,imp=item.contactPoint,item.deliveredImpulse
      local origin=(tonumber(item.vehicleId)==tonumber(playerId)) and frame.origin
      if type(cp)=='table' and type(imp)=='table' and origin then
        local rx,ry,rz=cp[1]-origin[1],cp[2]-origin[2],cp[3]-origin[3]
        local ix,iy,iz=imp[1],imp[2],imp[3]
        item.approximateContactAngularImpulseXYZNms={ry*iz-rz*iy,rz*ix-rx*iz,rx*iy-ry*ix}
        item.approximationCaveat='Single contact point around Atlas proxy origin; excludes structural compensation and any native force clipping'
      end
      local mag=magnitude(imp)
      if mag and mag>maxImpulse then maxImpulse=mag end
    end
    if append(data.atlasReactions,item,MAX_REACTION_EVENTS) then totalReactionEvents=totalReactionEvents+1 end
  end
  if frame.droppedEvents and frame.droppedEvents>0 then data.atlasInternalDrops=data.atlasInternalDrops+frame.droppedEvents end
  frame.events=nil
  -- Full box state retained at 10 Hz; event details are retained at every drain.
  if frames%6==0 then
    append(data.atlasGeometry,{t=elapsed,frame=frame},MAX_FRAMES)
  end
end
-- V320: reuse the current-frame Atlas body angular sample. The GE vehicle
-- getRotation()/getAngularVelocity() paths do not report dependable motion.
local function syncPlayerBodyAngular()
  local row=data and data.frames[#data.frames]
  local player=row and row.player
  local body=row and row.atlasBody
  if not player or not body then return end
  local av=body.angularVelocityWorldXYZRadps
  if not av then return end
  player.angularVelocityXYZRadps=av
  player.angularSpeedRadps=body.angularSpeedRadps
  player.angularMotionSource='atlas_body_quaternion'
  if prevAngular and prevSampleTime then
    local dt=simElapsed-prevSampleTime
    if dt>0.000001 then
      player.angularAccelerationXYZRadps2={(av[1]-prevAngular[1])/dt,
        (av[2]-prevAngular[2])/dt,(av[3]-prevAngular[3])/dt}
      player.angularAccelerationMagnitudeRadps2=magnitude(player.angularAccelerationXYZRadps2)
      if player.angularAccelerationMagnitudeRadps2>maxAngularAccel then
        maxAngularAccel=player.angularAccelerationMagnitudeRadps2
      end
    end
  end
  prevAngular=av;prevSampleTime=simElapsed
  if player.angularSpeedRadps and player.angularSpeedRadps>maxAngular then maxAngular=player.angularSpeedRadps end
end
-- V306: split reset functions to stay under LuaJIT's strict 60-upvalue
-- limit per function.  These are state-only resets, never physics actions.
local function resetMotionAndContactState()
  frames=0;workerEvents=0;nativePackets=0;droppedFrames=0;droppedEvents=0;trafficTimer=0
  maxAngular=0;maxAngularAccel=0;maxImpulse=0;totalReactionEvents=0
  prevAngular=nil;prevSampleTime=nil
  prevBodyQuaternion=nil;prevBodyT=nil;prevBodyOmega=nil;prevBodyOmegaT=nil
  prevYaw=nil;runningYaw=0;maxBodyAngular=0;maxBodyAngularAccel=0;bodySamples=0
  contactCounts={};lastContactByCar={};repeatedContacts=0;maxConsecutiveContacts=0
  workerCarNames={};nativeMomentSamples=0;maxNativeMomentAbsYaw=0
  totalNativeMoment={0,0,0};totalPositiveYaw=0;totalNegativeYaw=0
  nativeOrientationSamples=0;maxNativeOrientationRate=0
end
local function resetDepthState()
  depthPackets=0;depthSamples=0;depthOverlaps=0;peakRealDepth=0;peakSolverDepth=0
  peakSimultaneousReal=0;peakSimultaneousSolver=0;maxSimultaneousRealDepthSum=0
  depthCarSummary={};lastDepthPacketSerial={}
end
function M.start(context)
  if capturing then return false,'Crash snapshot already active' end
  local v=vehicle()
  if not v then lastError='Enter a native BeamNG player vehicle first';return false,lastError end
  runId=runId+1
  capturing=true;finishing=false;finishTimer=0;elapsed=0;simElapsed=0;nativeTimer=0
  resetMotionAndContactState()
  resetDepthState()
  lastError=nil;lastPath=nil;lastSummary=nil
  playerObject=v;playerId=invoke(v,'getID')
  data={format='EnvTrafficAtlasCrashSnapshotV3',sourceBuilds={envTraffic='V328',atlas='external'},
    startedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ'),session=runId,
    playerVehicleId=playerId,context=context or {},frames={},workerImpulses={},
    atlasReactions={},atlasGeometry={},execution={},nativePhysics={},nearbyTraffic={},
    penetrationFrames={},penetrationByCar={},
    atlasInternalDrops=0,limitations={},contactSummary={},
    units={position='m',velocity='m/s',angularVelocity='rad/s',angularAcceleration='rad/s^2',
      force='N',impulse='N*s',angularImpulse='N*m*s',time='seconds'},
    notes={
      'All values are observations. The recorder does not alter dynamics or the Atlas response tuning.',
      'Worker native rows are the solver output (not measured native impulse).',
      'V310 worker rows append pre-response traffic point velocity; GE rejects stale separating normal impulses.',
      'nativeGuardAction and nativeHandoffImpulseXYZNs show EACH GE contact decision (not just batch acceptance), when Atlas recorder was available.',
      'V310 native spin-work estimate uses current angular velocity dotted with contact torque impulse; it is not an energy measurement.',
      'V317 experimental triangle contacts use live native nodes. The existing realProxyDepthM field remains a rigid-box overlap diagnostic, NOT the live-triangle depth.',
      'Atlas GE reactions report contact/normal/node placement and projections. Actual vehicle-side forces are in nativePhysics.',
      'Atlas force execution callback totals are before the final per-node limiter; nativePhysics.appliedImpulse is after clipping.',
      'Player angular velocity/acceleration reuse Atlas body quaternion sampling, not an unavailable GE angular-velocity API or native torque measurement.',
      'Atlas approximate angular impulse uses its proxy origin, not a guaranteed physical center of mass.',
      'Speculative flag is from the worker collision type, not inferred from the current prediction setting.',
      'Native physics stream is batched and may arrive after GE samples. Ordering inside each stream is preserved.',
      'atlasBody rotation is derived from Atlas body quaternions and simulation delta time; GE getRotation is separately logged but not used to determine angular motion.',
      'Signed native torque is about a mass-weighted sampled LIVE-node centroid, an APPROXIMATION of the physical COM.',
      'Native torque integrates FINAL summed node forces AFTER the force limiter; other BeamNG forces are not measured.',
      'Worker contact rows describe cluster handoffs; Atlas point-reaction events describe explosion pulses.',
      'penetrationFrames records simultaneous traffic-body contacts grouped by ONE worker narrowphase pass, including passes with zero overlapping cars.',
      'realProxyDepthM is penetration of traffic authored COL spheres into Atlas JBeam-derived oriented boxes, not native node/triangle intersection depth.',
      'solverDepthM measures the active Atlas rigid-box or optional SA presentation contact overlap. Ghost COL is passive.',
      'contactAuthority distinguishes unshifted rigid boxes, shifted rigid boxes, and presentation-only SA contacts.',
      'Depth fields are geometric overlap estimates in metres, not native force measurements. Per-pair manifold is capped at 4 contacts.',
      'Depth samples arrive asynchronously from the worker; tGEArrivalS is not synchronized to worker lifetimeS; poseSerial identifies worker input.',
      'solverToNativeContactOffsetXYZM is worker contact minus native target and includes the active rigid-box shift.'}}
  setupAtlas()
  setWorkerDepth(true)
  nativeReady=nativeBegin(v)
  if not nativeReady then data.limitations[#data.limitations+1]='Native vehicle recorder enable command was unavailable' end
  return true,runId
end
function M.onWorkerImpulse(carrierId,vid,gen,seq,rows,accepted,guardDecisions)
  if not capturing or not data then return end
  for i=1,#(rows or {}) do
    local r=rows[i]
    workerEvents=workerEvents+1
    local row={t=elapsed,carrierId=carrierId,nativeVehicleId=vid,generation=gen,serial=seq,
      acceptedByBridge=accepted,boxIndex=r[1],impulseXYZNs={r[2],r[3],r[4]},
      contactPointXYZM={r[5],r[6],r[7]},normalXYZ={r[8],r[9],r[10]},
      trafficMassKg=r[11],trafficAwayVelocityGainMps=r[12],
      nativeFrictionImpulseXYZNs={r[13],r[14],r[15]},
      trafficTangentialVelocityXYZMps={r[16],r[17],r[18]},
      trafficContactVelocityXYZMps=(r[25] and math.abs(r[25])<1e7) and {r[25],r[26],r[27]} or nil,
      speculative=r[19]==1,trafficCarId=r[20],penetrationEstimateM=r[21],
      depenetrationAccelMps2=r[32],residualNormalImpulseNs=r[33],crumpleClosingMps=r[34],crumpleAvailableEnergyJ=r[35],
      contactResponse=r[28]==4 and "cluster_combined" or "invalid_response",
      solverContactPointXYZM={r[22] or r[5],r[23] or r[6],r[24] or r[7]},
      solverToNativeContactOffsetXYZM={
        (r[22] or r[5])-r[5],(r[23] or r[6])-r[6],(r[24] or r[7])-r[7]}}
    local guard=guardDecisions and guardDecisions[i]
    if guard then
      row.nativeGuardAction=guard.action
      row.nativeGuardNormalSpeedMps=guard.nativeNormalSpeedMps
      row.nativeGuardSpinWorkIndicator=guard.signedSpinWorkIndicator
      row.nativeGuardTangentialWorkIndicator=guard.tangentialWorkIndicator
      row.nativeHandoffImpulseXYZNs=guard.nativeHandoffImpulseXYZNs
      row.nativeGuardValidMotion=guard.validNativeMotion
    end
    local carKey=tostring(r[20] or 'unknown')
    local ct=contactCounts[carKey] or {trafficCarId=r[20],total=0,accepted=0,
      speculative=0,real=0,firstTimeS=elapsed,lastTimeS=elapsed,
      consecutiveWithin100ms=0,maxConsecutiveWithin100ms=0,
      totalImpulseAbsNs=0,peakImpulseNs=0}
    ct.total=ct.total+1
    if accepted then ct.accepted=ct.accepted+1 end
    if r[19]==1 then ct.speculative=ct.speculative+1 else ct.real=ct.real+1 end
    local impMag=magnitude(row.impulseXYZNs) or 0
    ct.totalImpulseAbsNs=ct.totalImpulseAbsNs+impMag
    if impMag>ct.peakImpulseNs then ct.peakImpulseNs=impMag end
    if elapsed-ct.lastTimeS<0.1 and ct.total>1 then
      ct.consecutiveWithin100ms=ct.consecutiveWithin100ms+1
      repeatedContacts=repeatedContacts+1
    else ct.consecutiveWithin100ms=1 end
    if ct.consecutiveWithin100ms>ct.maxConsecutiveWithin100ms then
      ct.maxConsecutiveWithin100ms=ct.consecutiveWithin100ms
    end
    if ct.consecutiveWithin100ms>maxConsecutiveContacts then maxConsecutiveContacts=ct.consecutiveWithin100ms end
    local last=lastContactByCar[carKey]
    row.secondsSincePreviousSameTrafficContact=last and elapsed-last
    row.workerContactKey=tostring(carrierId)..':'..tostring(seq)..':'..tostring(i)
    lastContactByCar[carKey]=elapsed
    ct.lastTimeS=elapsed
    contactCounts[carKey]=ct
    append(data.workerImpulses,row,MAX_WORKER_EVENTS)
  end
end
-- A packet corresponds to a single solver pass, so the rows describe all
-- simultaneous sampled overlaps. No extra worker-to-GE polls or corrections.
function M.onWorkerDepth(carrierId,sessionId,nativeId,poseSerial,sampleSerial,workerTime,rows)
  if not capturing or not data or tonumber(sessionId)~=runId then return false end
  if tonumber(nativeId)~=tonumber(playerId) then return false end
  if type(rows)~='table' or #rows>32 or not sane(workerTime) then return false end
  carrierId=tonumber(carrierId) or 0
  sampleSerial=tonumber(sampleSerial) or 0
  local key=tostring(carrierId)..':'..tostring(nativeId)
  if sampleSerial<=(lastDepthPacketSerial[key] or 0) then return false end
  lastDepthPacketSerial[key]=sampleSerial
  depthPackets=depthPackets+1
  local packet={tGEArrivalS=elapsed,tWorkerS=workerTime,carrierId=carrierId,
    nativeVehicleId=nativeId,poseSerial=poseSerial,workerSampleSerial=sampleSerial,
    overlappingRealCars=0,overlappingSolverCars=0,maxRealProxyDepthM=0,
    maxSolverDepthM=0,sumRealProxyDepthM=0,contacts={}}
  for i=1,#rows do
    local r=rows[i]
    if type(r)=='table' and sane(r[2]) and sane(r[5]) and
       sane(r[4]) and sane(r[7]) then
      local realMax=math.max(0,r[2]);local solverMax=math.max(0,r[5])
      local realCount=math.max(0,math.floor(r[4]))
      local solverCount=math.max(0,math.floor(r[7]))
      local row={trafficCarId=r[1],model=workerCarNames[tostring(r[1])] or (r[1]==-100000 and "standalone_manual_spawn" or nil),
        realProxyDepthM=realMax,realProxyMeanManifoldDepthM=realCount>0 and r[3]/realCount or 0,
        realContactCount=realCount,solverDepthM=solverMax,
        solverMeanManifoldDepthM=solverCount>0 and r[6]/solverCount or 0,
        solverContactCount=solverCount,solverSpeculative=(r[8]==1),
        solverGhostShell=false,shiftEnabled=(r[9]==1),manualControlled=(r[10]==1),
        contactAuthority=(r[16]==1) and 'ghost_probe_only' or
          ((solverCount>0) and (r[8]==1 and 'presentation_only' or
            (r[9]==1 and 'shifted_atlas_boxes' or 'real_atlas_boxes')) or 'none'),
        ghostShellDepthM=tonumber(r[17]) or 0,
        extendedGhostDepthM=tonumber(r[18]) or 0,
        trafficPositionXYZM={r[11],r[12],r[13]},realContacts={},solverContacts={}}
      for _,pair in ipairs({{input=r[14],output=row.realContacts},{input=r[15],output=row.solverContacts}}) do
        for j=1,math.min(type(pair.input)=='table' and #pair.input or 0,MAX_DEPTH_CONTACTS) do
          local c=pair.input[j]
          if type(c)=='table' then pair.output[#pair.output+1]={
            depthM=c[1],atlasBoxIndex=c[2],pointXYZM={c[3],c[4],c[5]},normalXYZ={c[6],c[7],c[8]}} end
        end
      end
      depthSamples=depthSamples+1
      if realMax>0 then
        depthOverlaps=depthOverlaps+1
        packet.overlappingRealCars=packet.overlappingRealCars+1
        packet.sumRealProxyDepthM=packet.sumRealProxyDepthM+realMax
      end
      if solverMax>0 then packet.overlappingSolverCars=packet.overlappingSolverCars+1 end
      if realMax>packet.maxRealProxyDepthM then packet.maxRealProxyDepthM=realMax end
      if solverMax>packet.maxSolverDepthM then packet.maxSolverDepthM=solverMax end
      if realMax>peakRealDepth then peakRealDepth=realMax end
      if solverMax>peakSolverDepth then peakSolverDepth=solverMax end
      local cid=tostring(r[1])
      local cs=depthCarSummary[cid]
      if not cs then
        cs={trafficCarId=r[1],samples=0,realOverlapSamples=0,
          solverOverlapSamples=0,peakRealProxyDepthM=0,peakSolverDepthM=0,
          firstSampleWorkerS=workerTime,lastSampleWorkerS=workerTime,
          approximateRealOverlapTimeS=0,realDepthTimeIntegralMSeconds=0,
          speculativeSolverSamples=0,ghostSolverSamples=0,ghostOnlyProbeSamples=0,
          peakGhostShellDepthM=0,peakExtendedGhostDepthM=0}
        depthCarSummary[cid]=cs
      end
      local previousT=cs.lastSampleWorkerS
      -- Only integrate near-contiguous sample intervals, never entire
      -- gaps when a traffic vehicle left the contact region.
      local delta=cs.samples>0 and workerTime-previousT or 0
      if delta>0 and delta<=0.15 and realMax>0 then
        cs.approximateRealOverlapTimeS=cs.approximateRealOverlapTimeS+delta
        cs.realDepthTimeIntegralMSeconds=cs.realDepthTimeIntegralMSeconds+realMax*delta
      end
      cs.samples=cs.samples+1
      cs.lastSampleWorkerS=workerTime
      if realMax>0 then cs.realOverlapSamples=cs.realOverlapSamples+1 end
      if solverMax>0 then cs.solverOverlapSamples=cs.solverOverlapSamples+1 end
      if row.solverSpeculative then cs.speculativeSolverSamples=cs.speculativeSolverSamples+1 end
      if row.solverGhostShell then cs.ghostSolverSamples=cs.ghostSolverSamples+1 end
      if row.contactAuthority=='ghost_probe_only' then cs.ghostOnlyProbeSamples=cs.ghostOnlyProbeSamples+1 end
      if row.ghostShellDepthM>cs.peakGhostShellDepthM then cs.peakGhostShellDepthM=row.ghostShellDepthM end
      if row.extendedGhostDepthM>cs.peakExtendedGhostDepthM then cs.peakExtendedGhostDepthM=row.extendedGhostDepthM end
      if realMax>cs.peakRealProxyDepthM then cs.peakRealProxyDepthM=realMax;cs.peakRealAtWorkerS=workerTime end
      if solverMax>cs.peakSolverDepthM then cs.peakSolverDepthM=solverMax;cs.peakSolverAtWorkerS=workerTime end
      packet.contacts[#packet.contacts+1]=row
    end
  end
  if packet.overlappingRealCars>peakSimultaneousReal then peakSimultaneousReal=packet.overlappingRealCars end
  if packet.overlappingSolverCars>peakSimultaneousSolver then peakSimultaneousSolver=packet.overlappingSolverCars end
  if packet.sumRealProxyDepthM>maxSimultaneousRealDepthSum then
    maxSimultaneousRealDepthSum=packet.sumRealProxyDepthM
  end
  append(data.penetrationFrames,packet,MAX_DEPTH_PACKETS)
  return true
end
function M.receiveNative(sessionId,vid,jsonText)
  if not data or not capturing or tonumber(sessionId)~=runId then return false end
  if tonumber(vid)~=tonumber(playerId) then return false end
  if type(jsonText)~='string' or type(jsonDecode)~='function' then return false end
  local ok,decoded=pcall(jsonDecode,jsonText)
  if not ok or type(decoded)~='table' then
    data.limitations[#data.limitations+1]='A native recorder batch could not be decoded'
    return false
  end
  nativePackets=nativePackets+1
  if decoded.forceNodePositionSamples and decoded.forceNodePositionSamples>0 then
    nativeMomentSamples=nativeMomentSamples+decoded.forceNodePositionSamples
    local moment=decoded.signedAppliedAngularImpulseXYZNms
    local yaw=moment and moment[3] and math.abs(moment[3]) or 0
    if yaw>maxNativeMomentAbsYaw then maxNativeMomentAbsYaw=yaw end
    if moment and #moment>=3 then
      for j=1,3 do totalNativeMoment[j]=totalNativeMoment[j]+moment[j] end
    end
    totalPositiveYaw=totalPositiveYaw+(decoded.positiveYawAngularImpulseNms or 0)
    totalNegativeYaw=totalNegativeYaw+(decoded.negativeYawAngularImpulseNms or 0)
  end
  nativeOrientationSamples=nativeOrientationSamples+(decoded.orientationAngularSamples or 0)
  if (decoded.maxOrientationAngularSpeedRadps or 0)>maxNativeOrientationRate then
    maxNativeOrientationRate=decoded.maxOrientationAngularSpeedRadps
  end
  append(data.nativePhysics,{tArrival=elapsed,batch=decoded},MAX_NATIVE_PACKETS)
  return true
end
local function captureFrame(realDt,simDt,fleet)
  if not capturing or not data then return end
  local dt=tonumber(realDt) or 0
  if dt<0 or dt>1 then dt=0 end
  elapsed=elapsed+dt
  local stepSim=tonumber(simDt)
  if not stepSim or stepSim<0 or stepSim>1 then stepSim=dt end
  simElapsed=simElapsed+stepSim
  local v=vehicle()
  if v and invoke(v,'getID')~=playerId then
    data.limitations[#data.limitations+1]='Player vehicle changed during recording; native capture continues on original ID'
    -- Keep sampling original car when still available, avoiding mixed-ID derivatives.
    v=playerObject
  end
  if frames<MAX_FRAMES then
    frames=frames+1
    data.frames[frames]={t=elapsed,tSim=simElapsed,dtReal=dt,dtSim=stepSim,player=playerState(v,dt)}
  else
    droppedFrames=droppedFrames+1
  end
  drainAtlas()
  syncPlayerBodyAngular()
  trafficTimer=trafficTimer+dt
  if trafficTimer>=0.10 then
    trafficTimer=trafficTimer%0.10
    local pp=data.frames[#data.frames]
    local pos=pp and pp.player and pp.player.positionXYZM
    if pos and fleet and type(fleet.getCrashSnapshotNearby)=='function' then
      local cars=fleet.getCrashSnapshotNearby(pos[1],pos[2],pos[3],45,12)
      for i=1,#(cars or {}) do
        local car=cars[i]
        if car.id~=nil and car.model then workerCarNames[tostring(car.id)]=car.model end
      end
      append(data.nearbyTraffic,{t=elapsed,cars=cars},MAX_FRAMES)
    end
  end
  nativeTimer=nativeTimer+dt
  if nativeTimer>=0.05 and not finishing then
    nativeTimer=nativeTimer%0.05
    nativeRequest(playerObject)
  end
  if finishing then
    finishTimer=finishTimer+dt
    if finishTimer>=0.35 then M.finish('user_stop') end
  end
end
function M.tick(realDt,simDt,fleet) captureFrame(realDt,simDt,fleet) end
function M.stop()
  if not capturing then return false,'Crash snapshot is not recording' end
  if finishing then return false,'Already saving crash snapshot' end
  finishing=true;finishTimer=0
  nativeRequest(playerObject)
  return true,'Saving after native flush'
end
function M.finish(reason)
  if not capturing or not data then return false end
  drainAtlas()
  local v=playerObject
  setWorkerDepth(false)
  nativeEnd(v)
  if atlas then
    if type(atlas.setReactionTrace)=='function' then atlas.setReactionTrace('envTraffic',v,false) end
    if type(atlas.setReactionTraceReceiver)=='function' then atlas.setReactionTraceReceiver('envTraffic',nil) end
    if type(atlas.setRecorderCapture)=='function' then atlas.setRecorderCapture(false) end
    if type(atlas.release)=='function' then atlas.release('envTrafficCrashRecorder') end
  end
  capturing=false;finishing=false
  data.endedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ')
  data.endReason=reason or 'manual'
  for _,ct in pairs(contactCounts) do
    ct.model=workerCarNames[tostring(ct.trafficCarId)]
    data.contactSummary[#data.contactSummary+1]=ct
  end
  table.sort(data.contactSummary,function(a,b)return a.total>b.total end)
  for _,cs in pairs(depthCarSummary) do
    cs.model=workerCarNames[tostring(cs.trafficCarId)] or (cs.trafficCarId==-100000 and "standalone_manual_spawn" or nil)
    data.penetrationByCar[#data.penetrationByCar+1]=cs
  end
  table.sort(data.penetrationByCar,function(a,b)
    return a.peakRealProxyDepthM>b.peakRealProxyDepthM
  end)
  data.summary={durationRealS=elapsed,durationSimS=simElapsed,frames=#data.frames,workerImpulses=#data.workerImpulses,
    atlasReactions=#data.atlasReactions,executionEvents=#data.execution,
    nativePackets=#data.nativePhysics,nearbyTrafficSamples=#data.nearbyTraffic,
    penetrationPackets=#data.penetrationFrames,penetrationPairs=depthSamples,
    realProxyOverlapSamples=depthOverlaps,peakRealProxyDepthM=peakRealDepth,
    peakSolverDepthM=peakSolverDepth,
    peakSimultaneouslyPenetratingRealTrafficVehicles=peakSimultaneousReal,
    peakSimultaneouslyCollidingSolverTrafficVehicles=peakSimultaneousSolver,
    peakSumSimultaneousRealProxyDepthM=maxSimultaneousRealDepthSum,
    maxAngularSpeedRadps=maxAngular,
    maxAngularSpeedDegps=maxAngular*180/math.pi,
    maxSampledAngularAccelerationRadps2=maxAngularAccel,
    maxAtlasContactImpulseNs=maxImpulse,
    maxAtlasBodyAngularSpeedRadps=maxBodyAngular,
    maxAtlasBodyAngularSpeedDegps=maxBodyAngular*180/math.pi,
    maxAtlasBodyAngularAccelerationRadps2=maxBodyAngularAccel,
    atlasBodyAngularSamples=bodySamples,unwrappedBodyYawTurns=runningYaw/(2*math.pi),
    repeatedSameCarContactsWithin100ms=repeatedContacts,
    longestSameCarContactBurstWithin100ms=maxConsecutiveContacts,
    nativeTorqueNodeSamples=nativeMomentSamples,
    nativeApproxSignedAngularImpulseXYZNms=totalNativeMoment,
    nativeApproxPositiveYawAngularImpulseNms=totalPositiveYaw,
    nativeApproxNegativeYawAngularImpulseNms=totalNegativeYaw,
    peakNativeBatchAbsYawAngularImpulseNms=maxNativeMomentAbsYaw,
    nativeOrientationAngularSamples=nativeOrientationSamples,
    maxNativeOrientationAngularSpeedRadps=maxNativeOrientationRate,
    droppedFrames=droppedFrames,
    droppedEvents=droppedEvents,atlasInternalDrops=data.atlasInternalDrops}
  if #data.penetrationFrames==0 then
    data.limitations[#data.limitations+1]='No worker penetration packets arrived. Check that V305 is installed and an EnvTraffic carrier was configured while recording.'
  end
  if #data.nativePhysics==0 then
    data.limitations[#data.limitations+1]='No native Atlas VLua force batches arrived. Verify Atlas V055 and its atlasSharedVehicle extension are installed.'
  end
  if nativeMomentSamples==0 and #data.workerImpulses>0 then
    data.limitations[#data.limitations+1]='No valid native live-node torque samples. Check that V055 loaded and vehicle exposes node positions / JBeam node mass data.'
  end
  if bodySamples==0 then
    data.limitations[#data.limitations+1]='Atlas JBeam-body quaternion rotation samples were unavailable during this capture.'
  end
  if nativeOrientationSamples==0 then
    data.limitations[#data.limitations+1]='Native orientation-vector angular velocity was unavailable; Atlas GE body quaternions remain the primary rotational evidence.'
  end
  local filename='crash_snapshot_'..os.date('!%Y%m%d_%H%M%S')..'_'..tostring(runId)..'.json'
  local path=storage.profile(filename)
  local ok,res=pcall(jsonWriteFile,path,data,true)
  if not ok or res==false then
    lastError=ok and 'jsonWriteFile returned false' or tostring(res)
    lastPath=nil
  else
    lastPath=path
    lastError=nil
  end
  lastSummary=data.summary
  data=nil;atlas=nil;playerObject=nil;playerId=nil;nativeReady=false
  log(lastError and 'E' or 'I','EnvTrafficCrashSnapshot',lastError or ('Saved '..lastPath))
  return lastError==nil,lastError or lastPath
end
function M.status()
  return {active=capturing,saving=finishing,path=lastPath,error=lastError,
    elapsedS=elapsed,frames=frames,workerImpulses=workerEvents,
    atlasReactions=totalReactionEvents,nativePackets=nativePackets,
    penetrationPackets=depthPackets,peakRealProxyDepthM=peakRealDepth,
    peakSimultaneouslyPenetratingRealTrafficVehicles=peakSimultaneousReal,
    droppedFrames=droppedFrames,droppedEvents=droppedEvents,
    maxAngularSpeedRadps=maxAngular,maxAtlasBodyAngularSpeedRadps=maxBodyAngular,
    summary=lastSummary,
    playerVehicleId=playerId}
end
return M
