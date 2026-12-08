-- Detailed selected presentation samples, exported by independent traffic replay.
-- No filtering or authority writes. Two bounded rings plus aggregate counters.
-- Detailed samples follow the three closest traffic cars; packet/order counters
-- cover every accepted worker packet. Nothing is logged per frame to console.
local M={}
local sqrt,abs,max,min,acos=math.sqrt,math.abs,math.max,math.min,math.acos
local SAMPLE_CAP,EVENT_CAP,FOCUS_COUNT=10800,768,3
local clock=type(HighPerfTimer)=="function" and HighPerfTimer() or nil
local epoch=0
local enabled=false
local captureGeneration=0
local samples,events={},{}
local index,count,eventIndex,eventCount=0,0,0,0
local totals={}
local focus,lastSelect={},-1
local previousById={}
local function now() return (clock and clock.elapsed and clock:elapsed()) or os.clock() end
local function elapsed() return max(0,now()-epoch) end
local function event(typ,id,reason,a,b,c)
  eventIndex=eventIndex%EVENT_CAP+1
  local r=events[eventIndex]
  if not r then r={};events[eventIndex]=r end
  r.t=elapsed();r.type=typ;r.id=id;r.reason=reason;r.a=a;r.b=b;r.c=c
  eventCount=min(EVENT_CAP,eventCount+1)
  totals.events=totals.events+1
end
local function dist(ax,ay,az,bx,by,bz)
  local x,y,z=ax-bx,ay-by,az-bz
  return sqrt(x*x+y*y+z*z)
end
local function resetTotals()
  totals={packets=0,rejectedPackets=0,outOfOrderSeq=0,outOfOrderTime=0,duplicateSeq=0,
    workerJumps=0,workerBacksteps=0,sourceTransitions=0,
    inputBacksteps=0,filterBacksteps=0,pmBacksteps=0,
    inputJumps=0,filterJumps=0,pmJumps=0,filterClamps=0,
    inputHeadingJumps=0,filteredHeadingJumps=0,
    renders=0,skipped=0,samples=0,events=0,
    maxRawPacketStepM=0,maxStateToIncomingM=0,maxStateToFilteredM=0,
    maxInputToFilteredM=0,maxFilterToPmOriginM=0,
    maxInputStepM=0,maxFilterStepM=0,maxPmStepM=0,
    maxInputHeadingStepDeg=0,maxFilteredHeadingStepDeg=0}
end
function M.reset()
  epoch=now();index,count,eventIndex,eventCount=0,0,0,0
  for _,car in pairs(focus) do car._poseTraceFocus=false end
  focus={};lastSelect=-1
  previousById={}
  resetTotals()
  samples,events={},{}
end
M.reset()
function M.setEnabled(v)
  local active=not not v
  if active and not enabled then captureGeneration=captureGeneration+1 end
  if not active and enabled then
    for _,car in pairs(focus) do car._poseTraceFocus=false end
    focus={};previousById={}
  end
  enabled=active
end
function M.isEnabled() return enabled end
local function chosen(car) return enabled and car and car._poseTraceFocus end
function M.choose(cars,ref,t)
  if not enabled or not ref or (t>=lastSelect and (t-lastSelect)<1.5) then return end
  lastSelect=t
  local nearest={};local ids={}
  for i=1,#cars do
    local car=cars[i]
    if car.body and car.state and car.state.pos then
      local p=car.state.pos
      local d=(p.x-ref.x)^2+(p.y-ref.y)^2+(p.z-ref.z)^2
      for n=1,FOCUS_COUNT do
        if not nearest[n] or d<nearest[n].d then
          table.insert(nearest,n,{car=car,d=d})
          if #nearest>FOCUS_COUNT then table.remove(nearest) end
          break
        end
      end
    end
  end
  for i=1,#cars do cars[i]._poseTraceFocus=false end
  for i=1,#nearest do
    local c=nearest[i].car
    c._poseTraceFocus=true;c._poseTraceDistance=sqrt(nearest[i].d)
    ids[i]=c.id
    if not focus[c.id] then event("focus",c.id,"start",c._poseTraceDistance,nil,nil) end
  end
  for id in pairs(focus) do
    local found=false
    for i=1,#ids do if ids[i]==id then found=true;break end end
    if not found then
      event("focus",id,"stop",nil,nil,nil)
      previousById[id]=nil
    end
  end
  focus={};for i=1,#nearest do local car=nearest[i].car;focus[car.id]=car end
end
-- One call per *accepted* packet, BEFORE the car's authoritative state is
-- overwritten. Observe packet sequence and time without discarding/reordering.
function M.packet(car,seq,simTime,x,y,z,backendClock)
  if not enabled then return end
  if car._poseTraceGeneration~=captureGeneration then
    car._poseTraceGeneration=captureGeneration
    car.externalPrevSnapshot=nil
    car.externalCurrSnapshot=nil
    car.externalClockOffset=nil
  end
  totals.packets=totals.packets+1
  local last=car.externalCurrSnapshot
  local previousSeq=car.externalSeq
  if previousSeq~=nil and seq~=nil then
    if seq<previousSeq then
      totals.outOfOrderSeq=totals.outOfOrderSeq+1
      event("packet",car.id,"sequence-backward",seq,previousSeq,simTime)
    elseif seq==previousSeq then totals.duplicateSeq=totals.duplicateSeq+1 end
  end
  if last then
    if simTime<((last.workerSimTime or last.simTime or 0)-0.0001) then
      totals.outOfOrderTime=totals.outOfOrderTime+1
      event("packet",car.id,"time-backward",simTime,last.workerSimTime or last.simTime,seq)
    end
    local d=dist(x,y,z,last.pos.x,last.pos.y,last.pos.z)
    totals.maxRawPacketStepM=max(totals.maxRawPacketStepM,d)
    local interval=max(0,simTime-(last.workerSimTime or last.simTime or simTime))
    local v=car.state and car.state.moveSpeed
    local speed=v and sqrt(v.x*v.x+v.y*v.y+v.z*v.z)*50 or 0
    if d>max(0.65,interval*speed*1.65+0.35) then
      totals.workerJumps=totals.workerJumps+1
      event("packet",car.id,"large-worker-step",d,interval,speed)
    end
    local f=car.state and car.state.forward
    if f and v and speed>2 and (x-last.pos.x)*f.x+(y-last.pos.y)*f.y+(z-last.pos.z)*f.z < -0.15 then
      totals.workerBacksteps=totals.workerBacksteps+1
      event("packet",car.id,"worker-backstep",d,interval,speed)
    end
  end
  if chosen(car) then
    event("packet",car.id,"received",seq,simTime,backendClock)
  end
end
function M.rejected(car,reason,seq,epoch)
  if not enabled then return end
  totals.rejectedPackets=totals.rejectedPackets+1
  if car and chosen(car) and car._poseTraceLastReject~=reason then
    event("packet",car.id,"rejected:"..reason,seq,epoch)
    car._poseTraceLastReject=reason
  end
end
function M.meta(car,source,alpha,target,ahead)
  if not chosen(car) then return end
  car._poseTraceSource=source
  car._poseTraceAlpha=alpha
  car._poseTraceTarget=target
  car._poseTraceAhead=ahead
end
function M.skip(car,reason)
  if not chosen(car) then return end
  totals.skipped=totals.skipped+1
  if car._poseTraceSkip~=reason then event("presentation",car.id,"skip:"..reason,nil,nil,nil) end
  car._poseTraceSkip=reason
end
function M.before(car,pose,clockTime,renderDt,backend)
  if not chosen(car) then return end
  local s=car._poseTracePending
  if not s then s={};car._poseTracePending=s end
  s.inputX,s.inputY,s.inputZ=pose.pos.x,pose.pos.y,pose.pos.z
  s.inputFX,s.inputFY,s.inputFZ=pose.forward.x,pose.forward.y,pose.forward.z
  s.stateFX,s.stateFY,s.stateFZ=car.state.forward.x,car.state.forward.y,car.state.forward.z
  s.stateX,s.stateY,s.stateZ=car.state.pos.x,car.state.pos.y,car.state.pos.z
  s.clock,s.dt,s.backend=clockTime,renderDt,backend
  s.source=car._poseTraceSource or "unknown"
  if car._poseTraceSkip then event("presentation",car.id,"resume:"..car._poseTraceSkip,nil,nil,nil);car._poseTraceSkip=nil end
end
local function detectStep(row,prev,prefix,forwardX,forwardY,forwardZ,speed)
  if not prev then return end
  local x,y,z=row[prefix.."X"],row[prefix.."Y"],row[prefix.."Z"]
  local px,py,pz=prev[prefix.."X"],prev[prefix.."Y"],prev[prefix.."Z"]
  if not x or not px then return end
  local dx,dy,dz=x-px,y-py,z-pz
  local d=sqrt(dx*dx+dy*dy+dz*dz)
  row[prefix.."StepM"]=d
  if prefix=="input" then totals.maxInputStepM=max(totals.maxInputStepM,d)
  elseif prefix=="filtered" then totals.maxFilterStepM=max(totals.maxFilterStepM,d)
  else totals.maxPmStepM=max(totals.maxPmStepM,d) end
  local forward=dx*forwardX+dy*forwardY+dz*forwardZ
  row[prefix.."SignedForwardM"]=forward
  local dt=max(0.001,(row.t-prev.t))
  -- A normal forward packet at highway speeds is NOT a jump. Threshold uses
  -- expected speed and actual interval, plus an absolute correction allowance.
  if d>max(0.65,speed*dt*1.8+0.3) then
    totals[prefix=="input" and "inputJumps" or prefix=="filtered" and "filterJumps" or "pmJumps"]=
      totals[prefix=="input" and "inputJumps" or prefix=="filtered" and "filterJumps" or "pmJumps"]+1
    event("render",row.id,prefix.."-jump",d,dt,speed)
  end
  if speed>2 and forward< -max(0.045,speed*dt*0.12) then
    local key=prefix=="input" and "inputBacksteps" or prefix=="filtered" and "filterBacksteps" or "pmBacksteps"
    totals[key]=totals[key]+1
    event("render",row.id,prefix.."-backstep",forward,dt,speed)
  end
end
-- Called AFTER publication attempt, including unchanged-transform gate.
-- `pm` is the actual chassis-origin visual transform, not the wheel offset.
function M.after(car,pose,pm,lastSubmitted,written,reenter,far,filterMs,backendClock)
  if not chosen(car) then return end
  local pending=car._poseTracePending
  if not pending then return end
  local t=elapsed()
  local prev=previousById[car.id]
  -- Cap detailed sampling at 60 Hz/car. Critical packet events stay unthrottled.
  if prev and t-prev.t<0.014 then return end
  index=index%SAMPLE_CAP+1
  local r=samples[index]
  if not r then r={};samples[index]=r end
  -- Assign every key every time: rings are reused across different cars.
  r.t=t;r.id=car.id;r.vehicleModel=car.vehicleModel;r.backend=pending.backend;r.source=pending.source
  r.simulationOwner="worker"
  r.renderDt=pending.dt;r.backendClock=backendClock;r.far=far;r.reenter=reenter;r.written=written
  r.focusDistanceM=car._poseTraceDistance
  local s=car.state
  r.stateX,r.stateY,r.stateZ=pending.stateX,pending.stateY,pending.stateZ
  r.inputX,r.inputY,r.inputZ=pending.inputX,pending.inputY,pending.inputZ
  r.filteredX,r.filteredY,r.filteredZ=pose.pos.x,pose.pos.y,pose.pos.z
  if written or not lastSubmitted then
    r.pmX,r.pmY,r.pmZ=pm.x,pm.y,pm.z
  else
    r.pmX,r.pmY,r.pmZ=lastSubmitted[1],lastSubmitted[2],lastSubmitted[3]
  end
  r.forwardX,r.forwardY,r.forwardZ=pending.inputFX,pending.inputFY,pending.inputFZ
  r.stateFX,r.stateFY,r.stateFZ=pending.stateFX,pending.stateFY,pending.stateFZ
  r.filteredFX,r.filteredFY,r.filteredFZ=pose.forward.x,pose.forward.y,pose.forward.z
  local v=s.moveSpeed
  r.velocityX,r.velocityY,r.velocityZ=v.x*50,v.y*50,v.z*50
  local speed=sqrt(r.velocityX^2+r.velocityY^2+r.velocityZ^2)
  r.speedMps=speed;r.signedSpeedMps=r.velocityX*r.forwardX+r.velocityY*r.forwardY+r.velocityZ*r.forwardZ
  r.filterMs=filterMs
  r.filterReason=car._finalPresentationReason or "unknown"
  r.filterRawErrorM=car._finalPresentationRawError or 0
  r.filterOffsetLimitM=car._finalPresentationOffsetLimit
  if r.filterReason=="offset-clamped" then totals.filterClamps=totals.filterClamps+1 end
  if car._poseTraceLastFilterReason~=r.filterReason then
    event("filter",r.id,r.filterReason,r.filterRawErrorM,r.filterOffsetLimitM,nil)
    car._poseTraceLastFilterReason=r.filterReason
  end
  r.inputToStateM=dist(r.inputX,r.inputY,r.inputZ,r.stateX,r.stateY,r.stateZ)
  r.filteredToStateM=dist(r.filteredX,r.filteredY,r.filteredZ,r.stateX,r.stateY,r.stateZ)
  r.inputToFilteredM=dist(r.inputX,r.inputY,r.inputZ,r.filteredX,r.filteredY,r.filteredZ)
  r.pmOffsetFromFilteredM=dist(r.pmX,r.pmY,r.pmZ,r.filteredX,r.filteredY,r.filteredZ)
  totals.maxStateToIncomingM=max(totals.maxStateToIncomingM,r.inputToStateM)
  totals.maxStateToFilteredM=max(totals.maxStateToFilteredM,r.filteredToStateM)
  totals.maxInputToFilteredM=max(totals.maxInputToFilteredM,r.inputToFilteredM)
  totals.maxFilterToPmOriginM=max(totals.maxFilterToPmOriginM,r.pmOffsetFromFilteredM)
  r.interpolationAlpha=car._poseTraceAlpha
  r.targetSimTime=car._poseTraceTarget -- V039: GE presentation clock, not worker sim time
  r.extrapolationSeconds=car._poseTraceAhead
  local curr,old=car.externalCurrSnapshot,car.externalPrevSnapshot
  r.packetSeq=car.externalSeq;r.packetSimTime=curr and (curr.workerSimTime or curr.simTime) or nil
  r.prevPacketSimTime=old and (old.workerSimTime or old.simTime) or nil
  r.workerX=curr and curr.pos.x;r.workerY=curr and curr.pos.y;r.workerZ=curr and curr.pos.z
  r.workerFX=curr and curr.forward and curr.forward.x
  r.workerFY=curr and curr.forward and curr.forward.y
  r.workerFZ=curr and curr.forward and curr.forward.z
  r.packetAgeBackendSeconds=car.externalLastSeen and backendClock-car.externalLastSeen
  r.inputToLatestWorkerM=curr and dist(r.inputX,r.inputY,r.inputZ,curr.pos.x,curr.pos.y,curr.pos.z) or nil
  r.clockOffsetSeconds=car.externalClockOffset
  r.presentationDelaySeconds=car._handoffPresentationDelay
  r.inputStepM=nil;r.filteredStepM=nil;r.pmStepM=nil
  r.inputSignedForwardM=nil;r.filteredSignedForwardM=nil;r.pmSignedForwardM=nil
  r.inputHeadingStepDeg=nil;r.filteredHeadingStepDeg=nil
  if prev then
    if prev.source~=r.source or prev.ownerEpoch~=r.ownerEpoch then
      totals.sourceTransitions=totals.sourceTransitions+1
      event("owner",r.id,"source-change",prev.source,r.source,r.ownerEpoch)
    end
    detectStep(r,prev,"input",r.forwardX,r.forwardY,r.forwardZ,speed)
    detectStep(r,prev,"filtered",r.forwardX,r.forwardY,r.forwardZ,speed)
    -- PM is actual last submitted origin even when the change gate skipped a write.
    -- A resumed write after LOD/offscreen time is measured across the true interval.
    detectStep(r,prev,"pm",r.forwardX,r.forwardY,r.forwardZ,speed)
    local function headingDelta(ax,ay,az,bx,by,bz)
      local d=ax*bx+ay*by+az*bz
      return acos(max(-1,min(1,d)))*180/math.pi
    end
    r.inputHeadingStepDeg=headingDelta(r.forwardX,r.forwardY,r.forwardZ,prev.forwardX,prev.forwardY,prev.forwardZ)
    r.filteredHeadingStepDeg=headingDelta(r.filteredFX,r.filteredFY,r.filteredFZ,prev.filteredFX,prev.filteredFY,prev.filteredFZ)
    totals.maxInputHeadingStepDeg=max(totals.maxInputHeadingStepDeg,r.inputHeadingStepDeg)
    totals.maxFilteredHeadingStepDeg=max(totals.maxFilteredHeadingStepDeg,r.filteredHeadingStepDeg)
    if r.inputHeadingStepDeg>12 then
      totals.inputHeadingJumps=totals.inputHeadingJumps+1
      event("render",r.id,"input-heading-jump",r.inputHeadingStepDeg,r.renderDt,speed)
    end
    if r.filteredHeadingStepDeg>12 then
      totals.filteredHeadingJumps=totals.filteredHeadingJumps+1
      event("render",r.id,"filtered-heading-jump",r.filteredHeadingStepDeg,r.renderDt,speed)
    end
  end
  -- A row in the circular ring cannot be used as persistent previous history:
  -- copy the small fixed subset into a dedicated car-owned record.
  if not prev then prev={};previousById[r.id]=prev end
  prev.t=r.t;prev.source=r.source;prev.ownerEpoch=r.ownerEpoch
  prev.inputX,prev.inputY,prev.inputZ=r.inputX,r.inputY,r.inputZ
  prev.filteredX,prev.filteredY,prev.filteredZ=r.filteredX,r.filteredY,r.filteredZ
  prev.pmX,prev.pmY,prev.pmZ=r.pmX,r.pmY,r.pmZ
  prev.forwardX,prev.forwardY,prev.forwardZ=r.forwardX,r.forwardY,r.forwardZ
  prev.filteredFX,prev.filteredFY,prev.filteredFZ=r.filteredFX,r.filteredFY,r.filteredFZ
  count=min(SAMPLE_CAP,count+1);totals.samples=totals.samples+1;totals.renders=totals.renders+1
end
function M.manualBefore(owner,state,pose,dt)
  if not enabled or not owner or not state or not pose then return end
  local p=owner._poseTraceManual
  if not p then p={};owner._poseTraceManual=p end
  p.x,p.y,p.z=pose.pos.x,pose.pos.y,pose.pos.z
  p.sx,p.sy,p.sz=state.pos.x,state.pos.y,state.pos.z
  p.dt=dt
end
function M.manualAfter(owner,pose,written)
  if not enabled or not owner or not owner._poseTraceManual or not pose then return end
  local p=owner._poseTraceManual
  local d=dist(p.x,p.y,p.z,pose.pos.x,pose.pos.y,pose.pos.z)
  totals.manualSamples=(totals.manualSamples or 0)+1
  totals.manualMaxFilterM=max(totals.manualMaxFilterM or 0,d)
  -- Manual's full movement is inspected in the existing fleet-specific trace
  -- only when an autonomous car is involved; do not claim it is worker data.
end
function M.summary()
  return {enabled=enabled,selectedIds=(function()local out={};for id in pairs(focus) do out[#out+1]=id end;table.sort(out);return out end)(),
    samplesStored=count,eventsStored=eventCount,
    counters=totals}
end
local function exportRing(ring,i,n,cap)
  local out={}
  for j=1,n do
    local slot=(i-n+j-1)%cap+1
    local src=ring[slot];if src then
      local copy={}
      for k,v in pairs(src) do copy[k]=v end
      out[#out+1]=copy
    end
  end
  return out
end
function M.export()
  return {version=1,description="Per-car, pre-filter, post-filter, collision state and PM body submissions. All positions are world-space metres. PM body origin differs from chassis by fixed vertical visual offset. Trace is observational, not a collision body readback. Timestamps use seconds since replay start; ring keeps latest samples. Focus targets are up to 3 nearest active fleet cars, refreshed every 1.5 seconds. Worker packets have independent timestamps/sequence.",
    sampleCapacity=SAMPLE_CAP,eventCapacity=EVENT_CAP,trackedCars=FOCUS_COUNT,
    sampleRateLimitHz=60,
    summary=M.summary(),samples=exportRing(samples,index,count,SAMPLE_CAP),
    events=exportRing(events,eventIndex,eventCount,EVENT_CAP)}
end
return M
