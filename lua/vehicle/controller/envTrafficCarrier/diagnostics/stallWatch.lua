-- V229.2: Simulated-time staged VLUA AI stall diagnostics.
-- Each car uses its own actually-integrated VLUA simTime; dropped steps never
-- count toward a stall. Profiler/lifetime clocks remain real elapsed time.
-- No strings, neighbor searches or IPC are produced until a 5s checkpoint fires.
local M={}
local sqrt,abs=math.sqrt,math.abs
local POLL_SIM_INTERVAL=0.10
local CHECKPOINT_SECONDS=5
local CHECKPOINT_COUNT=3
local MAX_SPEED_MPS=0.5
local MAX_DRIVE=0.20
local MAX_DISPLACEMENT=2.0
local episodeSerial=0
local function num(v) return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge and v or 0 end
local function str(v) if v==nil then return 'nil' end return tostring(v) end
local function bool(v) return v and 'true' or 'false' end
local function xyz(v)
  if not v then return 'nil' end
  return string.format('%.3f,%.3f,%.3f',num(v.x),num(v.y),num(v.z))
end
local function wp(path,i)
  local p=path and path[i]
  if not p then return 'none' end
  return string.format('%d:%s lane=%s lanes=%s junction=%s',i,xyz(p.pos),str(p.lane),str(p.laneCount),bool(p.flowJunction))
end
local function reason(job)
  local a=job.agent
  if not a then return nil end
  local r=a._recovery
  if job.wakeGroundPending then return 'GROUND WAIT' end
  if a._routeEndHold and num(job.lastAllowedSpeed)<0.40 then return 'ROUTE END' end
  if not a.path or #a.path<2 then return 'NO ROUTE' end
  if job.trafficGroundMode==3 then return 'GROUND STALE' end
  local limit=a.lastLimiterKind
  if limit=='following' or limit=='traffic_signal' then return nil end
  if limit=='junction_conflict' then return 'JUNCTION YIELD' end
  if limit=='stationary_obstacle' then return 'OBSTACLE WAIT' end
  if limit=='collision_prediction' then return 'PREDICTION WAIT' end
  if r and r.active then return limit=='adaptive_reverse' and 'ADAPTIVE REVERSE'
      or limit=='adaptive_forward' and 'ADAPTIVE FORWARD' or 'ADAPTIVE BLOCKED' end
  if a._rerouteRequest then return 'REROUTE PENDING' end
  if limit==nil or limit=='clear' or limit=='unknown' then return 'DRIVE (UNEXPLAINED STOP)' end
  return nil
end
local function emit(job,startReason,currentReason,nowReal,speed,carrierId,speedMultiplier,jobs,logger,checkpoint)
  local w=job._stallWatch
  if not w.episode then
    episodeSerial=episodeSerial+1
    w.episode=episodeSerial
  end
  local episode=w.episode
  local a=job.agent or {}
  local s=job.state
  local r=a._recovery or {}
  local path=a.path
  local idx=math.floor(num(a.pathIndex))
  local head=string.format('=== STALL BEGIN episode=%d checkpoint=%ds snapshot=%d/%d carrier=%d car=%d epoch=%d simDwell=%.2fs realDwell=%.2fs requestedSpeed=%dx start=%s current=%s ===',
    episode,checkpoint,checkpoint/CHECKPOINT_SECONDS,CHECKPOINT_COUNT,
    carrierId,job.id or -1,job.populationEpoch or 0,
    num(job.simTime)-w.sinceSim,nowReal-w.sinceReal,speedMultiplier,startReason,currentReason)
  local function out(line) logger('W','EnvTrafficStallWatch',string.format('[car=%d episode=%d checkpoint=%ds] %s',job.id or -1,episode,checkpoint,line)) end
  out(head)
  out(string.format('clock real=%.3f sim=%.3f workerTicks=%d dropped=%d speedMps=%.4f speedKmh=%.3f startXY=%.2f,%.2f distanceFromStart=%.3f',
    nowReal,num(job.simTime),num(job.ticks),num(job.droppedTicks),speed,speed*3.6,w.x,w.y,
    sqrt((s.pos.x-w.x)^2+(s.pos.y-w.y)^2)))
  out(string.format('job parked=%s parkedStatus=%s disabled=%s sleeping=%s manual=%s simplePathOnly=%s physicalEligible=%s',
    bool(job.car.parkedStatus),str(job.car.parkedStatus),bool(job.disabled),bool(job.physicsSleeping),bool(job.manualEnabled),bool(job.simplePathOnly),bool(job.trafficPhysicalEligible)))
  out(string.format('pose xyz=%s forward=%s velocityTick=%s turnTick=%s steerAngle=%s gear=%s groundZ=%.3f',
    xyz(s.pos),xyz(s.forward),xyz(s.moveSpeed),xyz(s.turnSpeed),str(s.effectiveSteerAngle or s.steerAngle),str(s.currentGear),num(job.groundPoint and job.groundPoint.z)))
  out(string.format('commands FINAL drive=%.3f brake=%.3f steer=%.3f handbrake=%s | allowedMps=%.3f cruiseMps=%.3f limiter=%s braking=%s proximity=%.3f',
    num(job._finalDrive),num(job._finalBrake),num(job._finalSteer),bool(job._finalHandbrake),
    num(job.lastAllowedSpeed),num(a.cruiseMps),str(a.lastLimiterKind),bool(job.lastBraking),num(job.lastProximity)))
  out(string.format('route idx=%d/%d endHold=%s needsRoute=%s routeError=%s routeIsRoad=%s target=%s headingError=%s',
    idx,path and #path or 0,bool(a._routeEndHold),str(job.trafficNeedsRoute),str(a.routeError),bool(a.routeIsRoad),xyz(a.lastTarget),str(a.lastHeadingError)))
  out('routeWaypoints prev=['..wp(path,idx-1)..'] current=['..wp(path,idx)..'] next=['..wp(path,idx+1)..'] last=['..wp(path,path and #path or 0)..']')
  out(string.format('ground mode=%s valid=%s sampleAgeReal=%.3fs pendingWake=%s physicsSleeping=%s sleepResidence=%.3f groundPoint=%s normal=%s wheelSamples=%s',
    str(job.trafficGroundMode),bool(job.geGroundValid),nowReal-num(job.geGroundUpdatedAt),
    bool(job.wakeGroundPending),bool(job.physicsSleeping),num(job.sleepResidence),xyz(job.geGroundPoint),xyz(job.geGroundNormal),
    job.geWheelGround and tostring(#job.geWheelGround) or 'nil'))
  out(string.format('worker paused=%s manual=%s rateHz=%s',bool(job.paused),bool(job.manualEnabled),str(job.rateHz)))
  out(string.format('queueFollow confirmedLeader=%s',str(a._queueFollowId)))
  out(string.format('obstacle threatId=%s primary=%s prediction=%s junction=%s followingClearance=%s leadMps=%s signalControl=%s',
    str(job.lastThreatId),str(a._primaryBlockerId),str(a._predictionThreatId),str(a.junctionThreatId),
    str(a.lastFollowingClearance),str(a.lastLeadSpeed),bool(a.signalControl)))
  out(string.format('decision passCode=%s routePending=%s rerouteReason=%s rerouteBlocker=%s rerouteOutcome=%s outcomeReason=%s ackSeq=%s backoffUntil=%s',
    str(a.passDecisionCode),bool(a._rerouteRequest),str(a._rerouteReason),str(a._rerouteBlocker),str(a._rerouteOutcome),
    str(a._rerouteOutcomeReason),str(a._rerouteAckSeq),str(a._rerouteBackoffUntil)))
  out(string.format('normalCaps follow=%s other=%s junction=%s signal=%s junctionControlling=%s junctionReason=%s junctionThreat=%s',
    str(a._predictionFollowCap),str(a._predictionOtherCap),str(a._junctionCapMps),str(a._signalCapMps),
    bool(a._junctionControlling),str(a.junctionReason),str(a.junctionThreatId)))
  out(string.format('adaptive active=%s wait=%.2fs activeTime=%.2fs direction=%s signedTargetMps=%.3f steer=%s checkedDistance=%s minGap=%s blocker=%s reason=%s worldProbe=%s noProgress=%.2fs netStall=%.2fs lastFailure=%s noMotionThrottleSim=%.2fs',
    bool(r.active),num(r.wait),num(r.activeTime),str(r.direction),num(r.direction)*num(r.speed),str(r.steer),
    str(r.distance),str(r.clearance),str(r.blocker),str(r.reason),str(r.worldProbe),num(r.failedSeconds),num(r.netStall),str(r.lastFailure),num(job.noMotionThrottleSeconds)))
  local compress={}
  for i=1,4 do
    local c=job.contacts and job.contacts[i]
    compress[i]=c and string.format('%d:hit=%s compression=%s',i,bool(c.hit),str(c.compression)) or (i..':none')
  end
  out('wheelContacts '..table.concat(compress,' '))
  local near={}
  for i=1,#jobs do
    local other=jobs[i]
    if other~=job and not other.paused and other.state and other.state.pos then
      local p=other.state.pos
      local dx,dy=p.x-s.pos.x,p.y-s.pos.y
      local d2=dx*dx+dy*dy
      if d2<=80*80 and abs(p.z-s.pos.z)<5 then
        local item={other=other,d2=d2,ahead=dx*s.forward.x+dy*s.forward.y,lateral=dx*s.forward.y-dy*s.forward.x}
        near[#near+1]=item
      end
    end
  end
  table.sort(near,function(x,y) return x.d2<y.d2 end)
  local blockerId=a._primaryBlockerId or a.junctionThreatId or r.blocker or job.lastThreatId
  local blocker
  if blockerId and blockerId>=0 then
    for i=1,#jobs do
      if jobs[i].id==blockerId then blocker=jobs[i];break end
    end
  end
  if blocker then
    out(string.format('blocker id=%d parked=%s parkedStatus=%s disabled=%s sleeping=%s paused=%s limiter=%s allowedMps=%.2f pos=%s',
      blocker.id,bool(blocker.car.parkedStatus),str(blocker.car.parkedStatus),bool(blocker.disabled),bool(blocker.physicsSleeping),bool(blocker.paused),
      str(blocker.agent and blocker.agent.lastLimiterKind),num(blocker.lastAllowedSpeed),xyz(blocker.state.pos)))
  else
    out('blocker id='..str(blockerId)..' workerJob=unresolved')
  end
  out('nearby in 80m='..#near..' (nearest up to 8 follow)')
  for i=1,math.min(8,#near) do
    local n=near[i];local o=n.other;local v=o.state.moveSpeed
    out(string.format('nearby[%d] id=%d dist=%.2fm ahead=%.2fm lateral=%.2fm speedMps=%.2f limiter=%s allowed=%.2f paused=%s parked=%s parkedStatus=%s disabled=%s sleeping=%s pose=%s',
      i,o.id or -1,sqrt(n.d2),n.ahead,n.lateral,
      sqrt(v.x*v.x+v.y*v.y)*50,str(o.agent and o.agent.lastLimiterKind),num(o.lastAllowedSpeed),bool(o.paused),bool(o.car.parkedStatus),str(o.car.parkedStatus),bool(o.disabled),bool(o.physicsSleeping),xyz(o.state.pos)))
  end
  for i=1,math.min(4,#(job.neighbors or {})) do
    local o=job.neighbors[i]
    local p=o.state and o.state.pos
    out(string.format('externalNeighbor[%d] id=%s player=%s parked=%s parkedStatus=%s disabled=%s pos=%s',i,str(o.id),bool(o.isPlayerProxy),bool(o.parkedStatus),str(o.parkedStatus),bool(o.disabled),xyz(p)))
  end
  out(string.format('=== STALL END episode=%d checkpoint=%ds car=%d ===',episode,checkpoint,job.id or -1))
  return episode
end
-- Keep a tiny end-of-episode breadcrumb if another car pushes a stalled car away
-- between snapshots. Never emit a second full report merely for recovering.
local function endEpisode(job,w,nowReal,speed,why,logger)
  if not w or not w.episode then return end
  local p=job.state and job.state.pos
  local displacement=p and sqrt((p.x-w.x)^2+(p.y-w.y)^2) or 0
  logger('W','EnvTrafficStallWatch',string.format(
    '[car=%d episode=%d] === STALL EPISODE EXIT simDwell=%.2fs realDwell=%.2fs lastCheckpoint=%ds cause=%s speedMps=%.3f displacement=%.3fm drive=%.3f brake=%.3f limiter=%s ===',
    job.id or -1,w.episode,num(job.simTime)-w.sinceSim,nowReal-w.sinceReal,w.checkpoints*CHECKPOINT_SECONDS,why,
    speed or 0,displacement,num(job._finalDrive),num(job._finalBrake),
    str(job.agent and job.agent.lastLimiterKind)))
end

function M.reset() episodeSerial=0 end
function M.poll(jobs,nowReal,speedMultiplier,carrierId,logger,onDump)
  for i=1,#jobs do
    local job=jobs[i]
    -- Per-job integrated simulation time is the authoritative clock. It
    -- includes only fixed simulation steps actually executed by VLUA, unlike
    -- real dt * requested multiplier, which would count dropped catch-up.
    local nowSim=num(job.simTime)
    local lastPoll=job._stallPollSim
    if not job.car.parkedStatus and (lastPoll==nil or nowSim<lastPoll or nowSim-lastPoll+1e-7>=POLL_SIM_INTERVAL) then
      job._stallPollSim=nowSim
      local s=job.state
      local eligible=not job.paused and not job.manualEnabled and not job.disabled and s and s.pos and job.agent
      local speed=0
      local current
      if eligible then
        local v=s.moveSpeed
        speed=sqrt(v.x*v.x+v.y*v.y)*50
        if speed<=MAX_SPEED_MPS and (abs(num(job._finalDrive))<=MAX_DRIVE or job.agent._recovery and job.agent._recovery.active) then
          current=reason(job)
        end
      end
      local w=job._stallWatch
      local displacement=w and s and s.pos and sqrt((s.pos.x-w.x)^2+(s.pos.y-w.y)^2) or 0
      if w and nowSim<w.sinceSim then
        endEpisode(job,w,nowReal,speed,'SIM RESET',logger)
        w=nil
      end
      if current and w and displacement>MAX_DISPLACEMENT then
        endEpisode(job,w,nowReal,speed,'DISPLACED',logger)
        w=nil
      end
      if current then
        if not w then
          w={sinceSim=nowSim,sinceReal=nowReal,x=s.pos.x,y=s.pos.y,initialReason=current,checkpoints=0}
          job._stallWatch=w
        end
        -- Full snapshots at 5s, 10s and 15s of *actual simulation* elapsed.
        -- Poll every ~0.1 simulated seconds (or once per GFX update at 20x).
        -- At most one dump per poll avoids bursting after frame hitches.
        local nextCheckpoint=w.checkpoints+1
        if nextCheckpoint<=CHECKPOINT_COUNT and nowSim-w.sinceSim+1e-7>=nextCheckpoint*CHECKPOINT_SECONDS then
          w.checkpoints=nextCheckpoint
          local episode=emit(job,w.initialReason,current,nowReal,speed,carrierId,speedMultiplier,jobs,logger,
            nextCheckpoint*CHECKPOINT_SECONDS)
          if onDump then onDump(job,episode,current) end
        end
      else
        if w then
          local why=not eligible and 'INACTIVE' or speed>MAX_SPEED_MPS and 'MOVING'
            or num(job._finalDrive)>MAX_DRIVE and 'THROTTLE' or 'STATE CHANGED'
          endEpisode(job,w,nowReal,speed,why,logger)
        end
        job._stallWatch=nil
      end
    end
  end
end
return M
