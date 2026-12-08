-- Opt-in observations only. All authoritative poses are sampled AFTER the
-- complete pool step, including pair contacts; decisions precede integration.
local M={active=false}
local schema=require('envTraffic/diagnostics/trafficReplaySchema')
local session,stream,tick,elapsed,packet,routeSerial=0,0,0,0,0,0
local records,defs,job,predictions,junctions,plan
local function opt(v) if v==nil then return false end return v end
local function xyz(v) return v and {v.x,v.y,v.z} or false end
local function push(row) records[#records+1]=row end
local function pose(s)
  local p,f,u,v=s.pos,s.forward,s.up,s.moveSpeed
  return {p.x,p.y,p.z,f.x,f.y,f.z,u.x,u.y,u.z,v.x*50,v.y*50,v.z*50,opt(s.rawSteer),opt(s.effectiveSteerAngle or s.steerAngle)}
end
local function route(j)
  local a,c=j.agent,j.car
  local path,profile=a.path,c.drivingProfile
  local drive=path and path._drivePath
  local d=defs[j]
  if d and d.path==path and d.drive==drive and d.profile==profile and d.cruise==a.cruiseMps and d.epoch==j.populationEpoch then return d.id end
  routeSerial=routeSerial+1
  defs[j]={id=routeSerial,path=path,drive=drive,profile=profile,cruise=a.cruiseMps,epoch=j.populationEpoch}
  local nodes,prepared,wheels={},{},{}
  for i=1,#(path or {}) do
    local n=path[i];local p,q,l=n.pos,n.roadPos,n.link
    nodes[i]={p.x,p.y,p.z,q and q.x or false,q and q.y or false,q and q.z or false,opt(n.radius),opt(n.id),opt(n.lane),opt(n.laneCount),n.flowJunction==true,l and opt(l.speedLimit) or false,l and opt(l.drivability) or false,opt(n.opposingSide)}
  end
  for i=1,#(drive or {}) do
    local n=drive[i];local p=n.pos
    prepared[i]={p.x,p.y,p.z,n.navIndex,n.corner==true,path._arcMeters[i],opt(n.length),opt(n.tx),opt(n.ty),opt(n.bodyTx),opt(n.bodyTy),opt(n.curvature),opt(n.nominal),opt(n.speedSq),opt(n.localSpeedSq)}
  end
  for i=1,#(j.wheelLocals or {}) do wheels[i]=xyz(j.wheelLocals[i]) end
  local pf=profile and {profile.wheelbase,profile.pivot,profile.lock,profile.minRadius,profile.steerSpeedSq,profile.lateralAccel,profile.brake,profile.accel,profile.entryLead,profile.exitTail} or false
  push({'route',routeSerial,j.id,j.populationEpoch or 0,a.cruiseMps,a.routeIsRoad==true,{c.frontExtent,c.rearExtent,c.halfWidth,c.halfHeight},pf,wheels,nodes,prepared})
  return routeSerial
end
function M.beginJob(j)
  job=j;predictions=nil;junctions=nil;plan=nil
end
local function neighbor(o)
  local s=o.state;local p,f,v=s.pos,s.forward,s.moveSpeed
  return {o.id,p.x,p.y,p.z,f.x,f.y,f.z,v.x*50,v.y*50,v.z*50,o.frontExtent,o.rearExtent,o.halfWidth,opt(o.halfHeight),opt(o.parkedStatus),o.disabled==true,o._junctionManual==true,o.isPlayerProxy==true}
end
function M.prediction(o,branch,cap,gap,lead,p,stationary)
  if not predictions then predictions={} end
  predictions[#predictions+1]={neighbor(o),branch,opt(cap),opt(gap),opt(lead),opt(p),opt(stationary)}
end
function M.junction(o,marker,myDist,otherDist,x,y,occupies,unable,ownETA,foeETA,movingCommit,outcome)
  if not junctions then junctions={} end
  junctions[#junctions+1]={neighbor(o),opt(marker),opt(myDist),opt(otherDist),opt(x),opt(y),opt(occupies),opt(unable),opt(ownETA),opt(foeETA),opt(movingCommit),outcome}
end
function M.plan(row) plan=row end
function M.decision(a,c,dt,direction,target,prepared,desired,rawAllowed,normalSteer,normalReason,normalBlocker,controls,simple)
  local j=job
  if not j then return end
  local r,sig=a._recovery,a.signalControl
  local recovery=r and {r.active,r.wait,r.activeTime,r.direction,r.direction*r.speed,r.steer,opt(r.distance),opt(r.clearance),opt(r.blocker),opt(r.reason),opt(r.worldProbe),r.failedSeconds,r.netStall,opt(r.lastFailure)} or false
  push({'decision',tick+1,j.id,j.populationEpoch or 0,j.simTime,dt,route(j),pose(c.state),xyz(direction),xyz(target),prepared,desired,rawAllowed,normalSteer,normalReason,opt(normalBlocker),a.lastAllowedSpeed,a.lastLimiterKind,opt(a._primaryBlockerId),controls.drive,controls.brake,controls.steer,controls.handbrake==true,a.pathIndex,opt(a._routeMeters),opt(a.lastHeadingError),
    not simple and opt(a._predictionFollowCap) or false,not simple and opt(a._predictionOtherCap) or false,not simple and opt(a._junctionCapMps) or false,not simple and opt(a._signalCapMps) or false,not simple and a.lastPredictionReused==true,not simple and opt(a._predictionThreatId) or false,not simple and opt(a._predictionFollowId) or false,not simple and opt(a._predictionFollowGap) or false,not simple and opt(a._predictionFollowLead) or false,
    not simple and opt(a._junctionState) or false,not simple and opt(a._junctionMarker) or false,not simple and opt(a._junctionDistance) or false,not simple and opt(a._junctionOwnEta) or false,not simple and opt(a._junctionOtherEta) or false,not simple and opt(a.junctionThreatId) or false,not simple and a._junctionCommit~=nil,sig and {opt(sig.action),opt(sig.x),opt(sig.y),opt(sig.dx),opt(sig.dy)} or false,opt(a._queueFollowId),a._routeEndHold==true,a._rerouteRequest~=nil,opt(a._rerouteReason),opt(a._rerouteBlocker),opt(a._rerouteOutcome),opt(a._rerouteOutcomeReason),opt(a._rerouteAckSeq),not simple and recovery or false,predictions or false,junctions or false,plan or false,not simple and opt(a._diagAdmission) or false,not simple and opt(a._junctionWaitSince) or false,not simple and opt(a._junctionClaimSince) or false})
  predictions=nil;junctions=nil;plan=nil
end
function M.contact(a,b,manifold,count,isCOL,predicted)
  local points={}
  for i=1,count do local n=manifold[i];points[i]={n[1],n[2],n[3],n[4],n[5],n[6],n[7]} end
  -- Manual mirrors have their own negative IDs; their job clocks/epochs
  -- need not exist. Mark their ownership explicitly.
  local row={'contact',tick+1,a.id,a.populationEpoch or false,b.id,b.populationEpoch or false,opt(a.simTime),opt(b.simTime),isCOL==true,not not predicted,a.agent~=nil,b.agent~=nil,points,pose(a.state),pose(b.state),false,false}
  push(row)
  return row
end
function M.contactAfter(row,a,b)
  row[16],row[17]=pose(a.state),pose(b.state)
end
function M.frame(jobs,step,clock)
  tick=tick+1;elapsed=elapsed+step
  local rows={}
  for i=1,#jobs do
    local j=jobs[i];local s,a,c=j.state,j.agent,j.car
    local p,f,u,v,w=s.pos,s.forward,s.up,s.moveSpeed,s.turnSpeed
    local r=a._recovery
    local ground=false;local gp,gn=j.geGroundPoint,j.geGroundNormal
    if gp and gn then ground={j.geGroundValid==true,gp.x,gp.y,gp.z,gn.x,gn.y,gn.z,j.geGroundValid and j.geGroundUpdatedAt and math.max(0,clock-j.geGroundUpdatedAt) or false} end
    local wheels={}
    for k=1,4 do local w=j.contacts and j.contacts[k];wheels[k]={w and w.hit==true or false,w and opt(w.compression) or false} end
    rows[i]={j.id,j.populationEpoch or 0,route(j),opt(j.simTime),opt(j.ticks),opt(j.droppedTicks),p.x,p.y,p.z,f.x,f.y,f.z,u.x,u.y,u.z,v.x*50,v.y*50,v.z*50,w.x,w.y,w.z,opt(s.rawSteer),opt(s.effectiveSteerAngle or s.steerAngle),opt(j._finalDrive),opt(j._finalBrake),opt(j._finalSteer),j._finalHandbrake==true,opt(j.lastAllowedSpeed),opt(a.lastLimiterKind),opt(a.passDecisionCode),opt(a._primaryBlockerId),opt(a._predictionThreatId),opt(a.junctionThreatId),a.pathIndex,opt(a._routeMeters),opt(a._routeEdge),opt(j.trafficNeedsRoute),a._routeEndHold==true,opt(c.parkedStatus),j.disabled==true,j.paused==true,j.physicsSleeping==true,j.manualEnabled==true,j.simplePathOnly==true,j.trafficPhysicalEligible==true,j.wakeGroundPending==true,opt(j.trafficGroundMode),opt(j.rateHz),opt(s.currentGear),r and r.direction or false,r and r.direction*r.speed or false,r and opt(r.reason) or false,opt(a._queueFollowId),opt(j.noMotionThrottleSeconds),ground,wheels,opt(s.surfaceAdhesion),opt(s.gasPedal),opt(j.bodyGroundContacts),opt(j.sleepResidence),j.playerInteracted==true}
  end
  push({'frame',tick,elapsed,clock,rows})
end
-- Chunk limits bound normal command size; a single oversized record is sent
-- intact so its explicit frame/decision boundary is never lost.
function M.flush(obj,id)
  if not M.active or #records==0 then return end
  local parts,bytes={},0
  local function send()
    if #parts==0 then return end
    packet=packet+1
    obj:queueGameEngineLua('if envTraffic then envTraffic._vluaTrafficReplay('..session..','..stream..','..id..','..packet..','..bytes..',{'..table.concat(parts,',')..'}) end')
    parts={};bytes=0
  end
  for i=1,#records do
    local encoded=schema.encode(records[i])
    if bytes+#encoded>100000 then send() end
    parts[#parts+1]=encoded;bytes=bytes+#encoded+1
  end
  send();records={}
end
function M.set(enabled,sid,st,obj,id,clock)
  if enabled then
    if M.active and session==sid and stream==st then return end
    if M.active then M.set(false,session,stream,obj,id,clock) end
    session,stream,tick,elapsed,packet,routeSerial=sid,st,0,0,0,0
    records={};defs=setmetatable({},{__mode='k'});job=nil;predictions=nil;junctions=nil;plan=nil;M.active=true
    push({'start',clock})
  elseif M.active and session==sid and stream==st then
    M.flush(obj,id);M.active=false;records=nil;defs=nil;job=nil;predictions=nil;junctions=nil;plan=nil
    obj:queueGameEngineLua('if envTraffic then envTraffic._vluaTrafficReplayEnd('..sid..','..st..','..id..','..packet..','..tick..') end')
  else
    obj:queueGameEngineLua('if envTraffic then envTraffic._vluaTrafficReplayEnd('..sid..','..st..','..id..',0,0) end')
  end
end
function M.reset()
  M.active=false;records=nil;defs=nil;job=nil;predictions=nil;junctions=nil;plan=nil
end
return M
