-- V041: shared authority timeline with causal worker presentation prediction.
-- Never writes a simulation state or changes authority. Sampling is delayed by
-- the existing 100 ms worker render buffer; V036's final PM slider remains the
-- only separately configurable filter. Fixed preallocated circular history.
local M={}
local sqrt,max,min,exp=math.sqrt,math.max,math.min,math.exp
local CAP=16
local DELAY=0.10 -- normal 10 Hz worker playback
local CONTACT_DELAY=0.02 -- near-contact visual alignment (no physics changes)
local DELAY_SLEW=0.70 -- seconds of delay change per second; never reverses playback
local NORMAL_MAX_AHEAD=0.05
local RESUME_MAX_AHEAD=0.22
-- Worker simulation still runs at 30 Hz and reports at 10 Hz. Keep the PM
-- moving between reports using the latest reported velocity and turn speed.
-- Prediction is presentation-only and never touches car.state / collision.
local WORKER_PREDICTION_HORIZON=0.14
local CORRECTION_TIME=0.115
local CONTACT_CORRECTION_TIME=0.070
local TELEPORT_RESET_METERS=6.0
local stats={workerSamples=0,handoffClaims=0,handoffReleases=0,
  heldForWorker=0,resumePredictions=0,discontinuities=0,discardedLate=0,
  workerPredictionFrames=0,workerPredictionCapped=0,packetReconciliations=0,
  largestCorrectionMeters=0,continuityResets=0}
local function vec() return {x=0,y=0,z=0} end
local function copy(dst,src)
  dst.x,dst.y,dst.z=src.x,src.y,src.z
end
local function sample(h,index)
  return h.slots[(h.first+index-2)%CAP+1]
end
local function history(car)
  local h=car._handoffPoseHistory
  if not h then h={slots={},first=1,n=0};car._handoffPoseHistory=h end
  return h
end
local function push(car,time,state,steer,wheels,kind)
  if type(time)~='number' or not state or not state.pos then return nil end
  local h=history(car)
  local last=h.n>0 and sample(h,h.n) or nil
  if last and time<last.simTime-0.0005 then
    stats.discardedLate=stats.discardedLate+1
    return nil
  end
  local slot
  if last and time<=last.simTime+0.0005 then
    slot=last -- update a same-timestep sample; don't create a fake dt=0 span
  else
    if h.n<CAP then
      h.n=h.n+1;slot=sample(h,h.n)
      if not slot then
        local idx=(h.first+h.n-2)%CAP+1
        slot={pos=vec(),right=vec(),forward=vec(),up=vec(),moveSpeed=vec(),turnSpeed=vec(),wheelCompression={}}
        h.slots[idx]=slot
      end
    else
      slot=h.slots[h.first]
      h.first=h.first%CAP+1
    end
  end
  slot.simTime=time -- GE backend clock: worker tick clocks do NOT advance while frozen
  copy(slot.pos,state.pos);copy(slot.right,state.right)
  copy(slot.forward,state.forward);copy(slot.up,state.up)
  copy(slot.moveSpeed,state.moveSpeed);copy(slot.turnSpeed,state.turnSpeed)
  slot.steerAngle=steer or 0
  slot.kind=kind
  local c=slot.wheelCompression
  for i=1,4 do
    if kind=='worker' then c[i]=(wheels and wheels[i]) or 1
    else
      local contact=car.contacts and car.contacts[i]
      c[i]=(contact and contact.hit and contact.compression) or 1
    end
  end
  return slot
end
function M.worker(car,time,state,steer,wheels)
  local s=push(car,time,state,steer,wheels,'worker')
  if s then
    stats.workerSamples=stats.workerSamples+1
    car._handoffAwaitWorker=nil
  end
  return s
end
function M.claim(car)
  stats.handoffClaims=stats.handoffClaims+1
  car._handoffAwaitWorker=nil
end
function M.release(car)
  stats.handoffReleases=stats.handoffReleases+1
  -- Keep sampled GE states, not a frozen GE state or a reset worker clock.
  car._handoffAwaitWorker=true
end
local function interpVec(dest,a,b,t)
  dest.x=a.x+(b.x-a.x)*t
  dest.y=a.y+(b.y-a.y)*t
  dest.z=a.z+(b.z-a.z)*t
end
local function unit(v,x,y,z,fx,fy,fz)
  local n=sqrt(x*x+y*y+z*z)
  if n<1e-8 then v.x,v.y,v.z=fx,fy,fz
  else v.x,v.y,v.z=x/n,y/n,z/n end
end
local function copyPose(p,s)
  copy(p.pos,s.pos);copy(p.forward,s.forward);copy(p.right,s.right);copy(p.up,s.up)
  copy(p.moveSpeed,s.moveSpeed);copy(p.turnSpeed,s.turnSpeed)
  p.steerAngle=s.steerAngle
  local wc=p.wheelCompression
  if not wc then wc={};p.wheelCompression=wc end
  for i=1,4 do wc[i]=s.wheelCompression[i] end
  p.centreOfMass.x,p.centreOfMass.y,p.centreOfMass.z=0,0,0
end
-- Read-only latest completed packet, with no extrapolation, interpolation,
-- reconciliation, or mutation of historical slots.
function M.latest(car,pose)
  local h=car._handoffPoseHistory
  if not h or h.n==0 then return nil end
  local s=sample(h,h.n)
  if s.kind~='worker' then return nil end
  copyPose(pose,s)
  return s.simTime
end
function M.lastPacketAge(car,clock)
  local h=car._handoffPoseHistory
  if not h or h.n==0 then return nil end
  local s=sample(h,h.n)
  return max(0,(clock or s.simTime)-s.simTime)
end
function M.clearRenderHistory(car)
  local h=car._handoffPoseHistory
  if h then
    h.present=nil
    h.lastRenderTarget=nil
    h.lastWorkerRenderTarget=nil
  end
end
-- Returns source, fraction, target time and seconds of (limited) prediction.
function M.render(car,p,clock,dt)
  local h=car._handoffPoseHistory
  if not h or h.n==0 then return nil end
  local last=sample(h,h.n)
  -- One presentation timeline for both authorities. Start reducing latency when
  -- the collision claim is sent, not when the ACK changes the physics owner.
  -- Once a resumed worker packet arrives, restore the normal render buffer
  -- gradually. Slew slower than time itself so playback NEVER moves backward.
  local nearContact=car._handoffAwaitWorker
  local desired=nearContact and CONTACT_DELAY or DELAY
  local d=h.presentationDelay or DELAY
  local reach=min(0.075,max(0,tonumber(dt) or 0))*DELAY_SLEW
  if desired<d then d=max(desired,d-reach)
  elseif desired>d then d=min(desired,d+reach) end
  h.presentationDelay=d
  car._handoffPresentationDelay=d
  local target=clock-d
  if h.lastRenderTarget and target<h.lastRenderTarget then target=h.lastRenderTarget end
  -- Unlike the historical 100 ms interpolation path, ordinary workers
  -- are displayed from their latest report projected into render time. A
  -- report's velocity is already in GTA metres / 50th-second units.
  -- The subsequent reconcile() call keeps this path continuous when a new
  -- worker packet changes the source pose.
  if last.kind=='worker' and not car._handoffAwaitWorker then
    copyPose(p,last)
    local renderTarget=clock-(nearContact and CONTACT_DELAY or 0)
    -- The switch into collision claiming must not turn the presentation
    -- clock backwards by CONTACT_DELAY even for a single frame.
    if h.lastWorkerRenderTarget and renderTarget<h.lastWorkerRenderTarget then
      renderTarget=h.lastWorkerRenderTarget
    end
    h.lastWorkerRenderTarget=renderTarget
    h.lastRenderTarget=renderTarget
    -- Profiler must report real effective prediction latency, not the
    -- historic interpolation buffer still being slewed in h.
    car._handoffPresentationDelay=nearContact and CONTACT_DELAY or 0
    local lead=max(0,renderTarget-last.simTime)
    local projected=min(WORKER_PREDICTION_HORIZON,lead)
    if projected>0 then
      p.pos.x=p.pos.x+p.moveSpeed.x*50*projected
      p.pos.y=p.pos.y+p.moveSpeed.y*50*projected
      p.pos.z=p.pos.z+p.moveSpeed.z*50*projected
      stats.workerPredictionFrames=stats.workerPredictionFrames+1
    end
    if lead>WORKER_PREDICTION_HORIZON then
      stats.workerPredictionCapped=stats.workerPredictionCapped+1
    end
    return 'worker-deadreckon',nil,renderTarget,projected
  end
  h.lastRenderTarget=target
  local a,b,alpha=nil,nil,nil
  if h.n>1 then
    for i=1,h.n-1 do
      local x=sample(h,i)
      local y=sample(h,i+1)
      if target<=y.simTime then
        a,b=x,y
        alpha=max(0,min(1,(target-x.simTime)/max(1e-7,y.simTime-x.simTime)))
        break
      end
    end
  end
  if a then
    interpVec(p.pos,a.pos,b.pos,alpha)
    interpVec(p.forward,a.forward,b.forward,alpha)
    interpVec(p.up,a.up,b.up,alpha)
    interpVec(p.moveSpeed,a.moveSpeed,b.moveSpeed,alpha)
    interpVec(p.turnSpeed,a.turnSpeed,b.turnSpeed,alpha)
    p.steerAngle=a.steerAngle+(b.steerAngle-a.steerAngle)*alpha
    local wc=p.wheelCompression
    if not wc then wc={};p.wheelCompression=wc end
    for i=1,4 do wc[i]=a.wheelCompression[i]+(b.wheelCompression[i]-a.wheelCompression[i])*alpha end
    local f,u,r=p.forward,p.up,p.right
    unit(f,f.x,f.y,f.z,0,1,0)
    unit(r,f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x,1,0,0)
    unit(u,r.y*f.z-r.z*f.y,r.z*f.x-r.x*f.z,r.x*f.y-r.y*f.x,0,0,1)
    p.centreOfMass.x,p.centreOfMass.y,p.centreOfMass.z=0,0,0
    return 'timeline-interpolated',alpha,target,0
  end
  local first=sample(h,1)
  local s=target<first.simTime and first or last
  copyPose(p,s)
  local ahead=max(0,target-last.simTime)
  local limit=nearContact and RESUME_MAX_AHEAD or NORMAL_MAX_AHEAD
  local projected=min(ahead,limit)
  if projected>0 then
    -- In GTA simulation units, moveSpeed is metres per 50th of a second.
    p.pos.x=p.pos.x+p.moveSpeed.x*50*projected
    p.pos.y=p.pos.y+p.moveSpeed.y*50*projected
    p.pos.z=p.pos.z+p.moveSpeed.z*50*projected
    if car._handoffAwaitWorker then stats.resumePredictions=stats.resumePredictions+1 end
  end
  if car._handoffAwaitWorker then stats.heldForWorker=stats.heldForWorker+1 end
  return target<first.simTime and 'timeline-early' or car._handoffAwaitWorker and 'timeline-resume' or 'timeline-latest',nil,target,projected
end
-- Keep the first rendered frame after a fresh report continuous with the
-- previous frame. This is part of the same causal timeline, not an additional
-- filter on the published PM: the configurable final PM slider still owns
-- optional user-adjustable smoothing. All storage is per-car/reused.
-- The fleet performs its existing angular sub-tick step before this function.
function M.reconcile(car,p,clock,dt)
  local h=car._handoffPoseHistory
  if not h or h.n==0 then return end
  local q=h.present
  if not q then
    q={pos=vec(),forward=vec(),up=vec(),moveSpeed=vec(),time=clock}
    h.present=q
    copy(q.pos,p.pos);copy(q.forward,p.forward)
    copy(q.up,p.up);copy(q.moveSpeed,p.moveSpeed)
    q.sourceTime=sample(h,h.n).simTime
    q.sourceKind=sample(h,h.n).kind
    return
  end
  local elapsed=max(0,min(0.075,clock-(q.time or clock)))
  local newest=sample(h,h.n)
  if clock-(q.time or clock)>0.4 then
    h.cx,h.cy,h.cz=0,0,0
    h.cfx,h.cfy,h.cfz=0,0,0
    h.cux,h.cuy,h.cuz=0,0,0
    stats.continuityResets=stats.continuityResets+1
  elseif q.sourceTime~=newest.simTime or q.sourceKind~=newest.kind then
    -- A packet may correct acceleration/position. Predict the old displayed
    -- trajectory up to this frame, and express the correction as a decaying
    -- residual. The visual position itself never jumps at packet arrival.
    local dx=q.pos.x+q.moveSpeed.x*50*elapsed-p.pos.x
    local dy=q.pos.y+q.moveSpeed.y*50*elapsed-p.pos.y
    local dz=q.pos.z+q.moveSpeed.z*50*elapsed-p.pos.z
    local magnitude=sqrt(dx*dx+dy*dy+dz*dz)
    if magnitude>stats.largestCorrectionMeters then stats.largestCorrectionMeters=magnitude end
    if magnitude>TELEPORT_RESET_METERS then
      dx,dy,dz=0,0,0
      h.cfx,h.cfy,h.cfz=0,0,0
      h.cux,h.cuy,h.cuz=0,0,0
      stats.continuityResets=stats.continuityResets+1
    else
      h.cfx,h.cfy,h.cfz=q.forward.x-p.forward.x,q.forward.y-p.forward.y,q.forward.z-p.forward.z
      h.cux,h.cuy,h.cuz=q.up.x-p.up.x,q.up.y-p.up.y,q.up.z-p.up.z
      stats.packetReconciliations=stats.packetReconciliations+1
    end
    h.cx,h.cy,h.cz=dx,dy,dz
  end
  -- Decay residual only after receiving a new state. Ordinary between-packet
  -- translation is velocity prediction, not artificial interpolation holds.
  local near=car._handoffAwaitWorker
  local offsetSize=math.abs(h.cx or 0)+math.abs(h.cy or 0)+math.abs(h.cz or 0)
    +math.abs(h.cfx or 0)+math.abs(h.cfy or 0)+math.abs(h.cfz or 0)
    +math.abs(h.cux or 0)+math.abs(h.cuy or 0)+math.abs(h.cuz or 0)
  if offsetSize>0.00001 then
    local decay=exp(-elapsed/(near and CONTACT_CORRECTION_TIME or CORRECTION_TIME))
    h.cx,h.cy,h.cz=(h.cx or 0)*decay,(h.cy or 0)*decay,(h.cz or 0)*decay
    p.pos.x,p.pos.y,p.pos.z=p.pos.x+h.cx,p.pos.y+h.cy,p.pos.z+h.cz
    h.cfx,h.cfy,h.cfz=(h.cfx or 0)*decay,(h.cfy or 0)*decay,(h.cfz or 0)*decay
    h.cux,h.cuy,h.cuz=(h.cux or 0)*decay,(h.cuy or 0)*decay,(h.cuz or 0)*decay
    local f,u,r=p.forward,p.up,p.right
    unit(f,f.x+h.cfx,f.y+h.cfy,f.z+h.cfz,0,1,0)
    unit(u,u.x+h.cux,u.y+h.cuy,u.z+h.cuz,0,0,1)
    unit(r,f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x,1,0,0)
    unit(u,r.y*f.z-r.z*f.y,r.z*f.x-r.x*f.z,r.x*f.y-r.y*f.x,0,0,1)
  else
    -- Most steady workers have zero correction. Skip exponentials and three
    -- basis normalizations entirely on this hot path.
    h.cx,h.cy,h.cz=0,0,0
    h.cfx,h.cfy,h.cfz=0,0,0
    h.cux,h.cuy,h.cuz=0,0,0
  end
  copy(q.pos,p.pos);copy(q.forward,p.forward);copy(q.up,p.up)
  copy(q.moveSpeed,p.moveSpeed)
  q.time=clock;q.sourceTime=newest.simTime;q.sourceKind=newest.kind
end

function M.snapshot(out)
  out.handoffTimelineWorkerSamples=stats.workerSamples
  out.handoffTimelineClaims=stats.handoffClaims
  out.handoffTimelineReleases=stats.handoffReleases
  out.handoffTimelineWaitingFrames=stats.heldForWorker
  out.handoffTimelinePredictedFrames=stats.resumePredictions
  out.handoffTimelineLateSamples=stats.discardedLate
  out.workerPredictionFrames=stats.workerPredictionFrames
  out.workerPredictionCappedFrames=stats.workerPredictionCapped
  out.workerPredictionReconciliations=stats.packetReconciliations
  out.workerPredictionLargestCorrectionM=stats.largestCorrectionMeters
  out.workerPredictionContinuityResets=stats.continuityResets
end
function M.reset()
  for k in pairs(stats) do stats[k]=0 end
end
return M
