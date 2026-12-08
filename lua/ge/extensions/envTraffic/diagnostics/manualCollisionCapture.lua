-- V254 opt-in, session-scoped manual rigid-body collision recorder.
-- No samples, event allocations, or disk writes when disabled.
local M={}
local storage=require('envTraffic/config/storage')
local enabled=false
local stopping=false
local session=0
local data=nil
local frames=0
local events=0
local droppedFrames=0
local droppedEvents=0
local MAX_FRAMES=60000
local MAX_EVENTS=120000
local lastPath=nil
local lastError=nil
local elapsed=0
local stopElapsed=0
local awaitingAck=false
-- Frame-to-frame residual separates known manual dynamics/contacts from any
-- remaining external motion. Residuals have NO inferred collision source.
local expected={0,0,0,0,0,0,0,0,0}
local lastFrameState=nil
local function finite(x)
  if type(x)~='number' or x~=x or x==math.huge or x==-math.huge then return 0 end
  return x
end
local function accumulate(before,after)
  if not before or not after then return end
  local bb={before.velocityMps,before.angularVelocityRadS,before.pos}
  local aa={after.velocityMps,after.angularVelocityRadS,after.pos}
  local j=1
  for k=1,3 do
    local b,a=bb[k],aa[k]
    if b and a then
      for d=1,3 do expected[j]=expected[j]+finite(a[d]-b[d]);j=j+1 end
    else j=j+3 end
  end
end

local function vec(v,scale)
  if not v then return nil end
  scale=scale or 1
  return {finite(v.x*scale),finite(v.y*scale),finite(v.z*scale)}
end
local function stateRow(s)
  if not s then return nil end
  return {pos=vec(s.pos),velocityMps=vec(s.moveSpeed,50),angularVelocityRadS=vec(s.turnSpeed,50),
    right=vec(s.right),forward=vec(s.forward),up=vec(s.up),
    massKg=finite(s.mass),turnMass=finite(s.turnMass),centreOfMassLocal=vec(s.centreOfMass),
    steerRad=finite(s.effectiveSteerAngle or s.steerAngle),
    headingDeg=(s.forward and finite(math.deg(math.atan2(s.forward.y,s.forward.x))) or 0),
    frictionMoveSpeed=vec(s.frictionMoveSpeed,50),frictionTurnSpeed=vec(s.frictionTurnSpeed,50)}
end
M.stateRow=stateRow
function M.active() return enabled and not stopping end
function M.session() return session end
function M.begin(s,model,path,generation)
  if enabled then return false,'Capture already active' end
  if not s then return false,'Spawn a manual car first' end
  session=session+1
  enabled=true;stopping=false;awaitingAck=false
  frames=0;events=0;droppedFrames=0;droppedEvents=0;elapsed=0;stopElapsed=0
  expected={0,0,0,0,0,0,0,0,0};lastFrameState=stateRow(s)
  lastError=nil
  data={format='EnvTrafficManualCollisionTraceV1',build='V258',session=session,
    startedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ'),model=model,path=path,generation=generation,
    units={position='metres',linearVelocity='m/s',angularVelocity='rad/s',impulse='N*s',time='simulation seconds',correction='metres'},
    notes={
      'Collision impulse rows come directly from the shared Vehicle Lua contact solver.',
      'V255+ Atlas/JBeam depenetration includes possible direct yaw pose correction, separately from collision impulses.',
      'V258 presentation A/B may disable visual prediction independently of collision physics.',
      'Worker impact impulse is GTA impulse multiplied by 50 to express N*s.',
      'Ground and drive are sampled independently within GE manual physics.',
      'Frame residual subtracts measured physics, ground and worker-reply deltas; it can reveal uninstrumented motion but does not identify unknown external mods.',
      'The source is the manual car spawned by the Manual test car Spawn button, not catalog Traffic-spawned cars.'},
    initial=stateRow(s),frames={},steps={},contacts={},events={}}
  return true,session
end
function M.frame(s,dt,inputs,groundSupports,manualResponses,ticks)
  if not enabled or stopping or not s then return end
  elapsed=elapsed+math.max(0,finite(dt))
  if frames>=MAX_FRAMES then droppedFrames=droppedFrames+1;return end
  frames=frames+1
  local row={t=elapsed,tick=ticks,dt=finite(dt),state=stateRow(s),
    groundSupports=groundSupports,manualTrafficReplies=manualResponses}
  if inputs then row.inputs={throttle=inputs.throttle,reverse=inputs.reverse,brake=inputs.brake,
      left=inputs.left,right=inputs.right,handbrake=inputs.handbrake} end
  if lastFrameState then
    local bb={lastFrameState.velocityMps,lastFrameState.angularVelocityRadS,lastFrameState.pos}
    local aa={row.state.velocityMps,row.state.angularVelocityRadS,row.state.pos}
    local residual={}
    local j=1
    for k=1,3 do
      for d=1,3 do
        residual[j]=finite(aa[k][d]-bb[k][d]-expected[j])
        j=j+1
      end
    end
    row.unattributedMotion={deltaVelocityMps={residual[1],residual[2],residual[3]},
      deltaAngularVelocityRadS={residual[4],residual[5],residual[6]},
      deltaPositionM={residual[7],residual[8],residual[9]}}
  end
  lastFrameState=row.state
  for j=1,9 do expected[j]=0 end
  data.frames[frames]=row
end
function M.presentation(pose)
  if not enabled or stopping or frames==0 or not pose then return end
  local row=data.frames[frames]
  row.presentation={pos=vec(pose.pos),right=vec(pose.right),forward=vec(pose.forward),up=vec(pose.up)}
  local base=row.state and row.state.pos
  if base and pose.pos then
    row.presentationOffset={finite(pose.pos.x-base[1]),finite(pose.pos.y-base[2]),finite(pose.pos.z-base[3])}
  end
end
function M.step(tick,stage,before,after,meta)
  if not enabled or stopping then return end
  accumulate(before,after)
  if #data.steps>=MAX_FRAMES*2 then return end
  data.steps[#data.steps+1]={t=elapsed,tick=tick,stage=stage,before=before,after=after,meta=meta}
end
function M.event(kind,details)
  if not enabled then return end
  if kind=='worker_collision_applied' and details then accumulate(details.before,details.after) end
  if events>=MAX_EVENTS then droppedEvents=droppedEvents+1;return end
  events=events+1
  data.events[events]={t=elapsed,kind=kind,details=details}
end
-- Per-contact trace data is generated in the native worker only while recording.
function M.worker(carrierId,captureSession,rows,workerDrops)
  if not enabled or session~=captureSession or type(rows)~='table' then return false end
  droppedEvents=droppedEvents+math.max(0,tonumber(workerDrops) or 0)
  for i=1,#rows do
    if #data.contacts>=MAX_EVENTS then droppedEvents=droppedEvents+1;break end
    data.contacts[#data.contacts+1]={workerCarrier=carrierId,values=rows[i]}
  end
  return true
end
local fields={'workerTime','contactKind','otherId','otherMassKg','manualGeneration','manualPoseSerial',
 'pointX','pointY','pointZ','normalX','normalY','normalZ','penetrationM','closingVelocityMps',
 'normalImpulseNs','frictionImpulseNs','depenetrationTotalM','manualCorrectionX','manualCorrectionY','manualCorrectionZ',
 'manualDeltaVelocityX','manualDeltaVelocityY','manualDeltaVelocityZ',
 'manualDeltaAngularX','manualDeltaAngularY','manualDeltaAngularZ',
 'otherDeltaVelocityX','otherDeltaVelocityY','otherDeltaVelocityZ',
 'otherDeltaAngularX','otherDeltaAngularY','otherDeltaAngularZ',
 'manualBeforeVelocityX','manualBeforeVelocityY','manualBeforeVelocityZ',
 'manualAfterVelocityX','manualAfterVelocityY','manualAfterVelocityZ',
 'manualBeforeAngularX','manualBeforeAngularY','manualBeforeAngularZ',
 'manualAfterAngularX','manualAfterAngularY','manualAfterAngularZ',
 'manualBeforePosX','manualBeforePosY','manualBeforePosZ',
 'manualAfterPosX','manualAfterPosY','manualAfterPosZ',
 'manualMassKg','manualTurnMass','otherTurnMass','normalEffectiveInverseMass',
 'normalContactArmX','normalContactArmY','normalContactArmZ',
 'contactCount','normalImpulseApplied','depenetrationApplied',
 'manualDepenetrationYawRad','otherDepenetrationYawRad'}
local function summariseContacts(rows)
  local s={bySource={envtraffic=0,jbeam=0,unknown=0},
    correctionOnly=0,withImpulse=0,withCorrection=0,withoutBoth=0,
    peakDepthM=0,peakCorrectionM=0,peakNormalImpulseNs=0,
    totalManualTranslationCorrectionM=0,
    peakManualAngularDeltaRadS=0,angularDepenetrationContacts=0,
    totalManualAbsoluteDepenetrationYawRad=0,peakManualDepenetrationYawRad=0,
    perOtherVehicle={}}
  for i=1,#rows do
    local v=rows[i].values
    local kind=v[2]==1 and 'envtraffic' or (v[2]==2 and 'jbeam' or 'unknown')
    s.bySource[kind]=s.bySource[kind]+1
    local id=tostring(v[3] or 0)
    local key=kind..':'..id
    local other=s.perOtherVehicle[key]
    if not other then other={contacts=0,correctionOnly=0,impulses=0,peakPenetrationM=0};s.perOtherVehicle[key]=other end
    other.contacts=other.contacts+1
    local isImpulse=(v[59] or 0)>0
    local isCorrection=(v[60] or 0)>0
    if isImpulse then s.withImpulse=s.withImpulse+1;other.impulses=other.impulses+1 end
    if isCorrection then s.withCorrection=s.withCorrection+1 end
    if not isImpulse and isCorrection then s.correctionOnly=s.correctionOnly+1;other.correctionOnly=other.correctionOnly+1 end
    if not isImpulse and not isCorrection then s.withoutBoth=s.withoutBoth+1 end
    local depth=v[13] or 0
    s.peakDepthM=math.max(s.peakDepthM,depth)
    other.peakPenetrationM=math.max(other.peakPenetrationM,depth)
    s.peakCorrectionM=math.max(s.peakCorrectionM,v[17] or 0)
    s.peakNormalImpulseNs=math.max(s.peakNormalImpulseNs,v[15] or 0)
    local x,y,z=v[18] or 0,v[19] or 0,v[20] or 0
    s.totalManualTranslationCorrectionM=s.totalManualTranslationCorrectionM+math.sqrt(x*x+y*y+z*z)
    x,y,z=v[24] or 0,v[25] or 0,v[26] or 0
    s.peakManualAngularDeltaRadS=math.max(s.peakManualAngularDeltaRadS,math.sqrt(x*x+y*y+z*z))
    local dyaw=math.abs(v[61] or 0)
    if dyaw>0 then s.angularDepenetrationContacts=s.angularDepenetrationContacts+1 end
    s.totalManualAbsoluteDepenetrationYawRad=s.totalManualAbsoluteDepenetrationYawRad+dyaw
    s.peakManualDepenetrationYawRad=math.max(s.peakManualDepenetrationYawRad,dyaw)
  end
  return s
end
local function finish(reason)
  if not enabled then return false,'No active capture' end
  enabled=false;stopping=false;awaitingAck=false
  data.stoppedUTC=os.date('!%Y-%m-%dT%H:%M:%SZ')
  data.stopReason=reason or 'manual_stop';data.elapsedSimulationSeconds=elapsed
  data.droppedFrames=droppedFrames;data.droppedEvents=droppedEvents
  data.contactColumns=fields
  data.collisionSummary=summariseContacts(data.contacts)
  data.summary={frames=frames,steps=#data.steps,contacts=#data.contacts,events=events,
    droppedFrames=droppedFrames,droppedEvents=droppedEvents}
  local path=storage.profile(string.format('envtraffic_manual_collision_%s_session%03d.json',os.date('%Y%m%d_%H%M%S'),session))
  if type(jsonWriteFile)~='function' then lastError='jsonWriteFile unavailable';data=nil;return false,lastError end
  local ok,err=pcall(jsonWriteFile,path,data,true)
  data=nil
  if not ok or err==false then
    lastError=tostring(ok and 'jsonWriteFile returned false' or err)
    return false,lastError
  end
  lastError=nil;lastPath=path
  log('I','EnvTrafficManualCapture','saved '..path)
  return true,path
end
function M.stop(workerPresent)
  if not enabled or stopping then return false,'Capture is not running' end
  stopping=true;awaitingAck=workerPresent==true;stopElapsed=0
  if not awaitingAck then return finish('manual_stop') end
  return true,'Waiting for final worker collision events'
end
function M.ack(captureSession)
  if enabled and stopping and session==captureSession then return finish('manual_stop') end
  return false,'No pending matching stop'
end
function M.poll(realDt)
  if not stopping then return end
  stopElapsed=stopElapsed+math.max(0,finite(realDt))
  if stopElapsed>=1 then finish('manual_stop_worker_timeout') end
end
function M.force(reason)
  if enabled then return finish(reason or 'vehicle_deleted') end
  return false,'Capture not running'
end
function M.status()
  return {active=enabled and not stopping,saving=stopping,session=session,frames=frames,
    contacts=data and #data.contacts or 0,events=events,
    droppedFrames=droppedFrames,droppedEvents=droppedEvents,
    path=lastPath,error=lastError}
end
return M
