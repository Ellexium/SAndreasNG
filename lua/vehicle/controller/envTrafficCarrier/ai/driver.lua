-- Vehicle Lua traffic driving decisions and route following. GE Lua owns route authoring.


local M = {}
local physics = require("controller/envTrafficCarrier/physics/vehiclePhysics")
local drivingProfile = require("envTraffic/ai/drivingProfile")
local routeGeometry = require("envTraffic/ai/routeGeometry")
local trafficRecorder = require("controller/envTrafficCarrier/diagnostics/trafficRecorder")
local localRecovery = require("controller/envTrafficCarrier/ai/localRecovery")
local junctionConflict = require("controller/envTrafficCarrier/ai/junctionConflict")
local rearFollowerGuard = require("controller/envTrafficCarrier/ai/rearFollowerGuard")
local decisionTempo = require("controller/envTrafficCarrier/ai/decisionTempo")
local V = physics.V
local oppositeFacing=require("envTraffic/ai/laneFacing")

local abs = math.abs
local min = math.min
local max = math.max
local sqrt = math.sqrt
local atan2 = math.atan2 or function(y,x) return math.atan(y,x) end

local DEFAULT_CRUISE_MPS = 13.5
local STEER_PREVIEW_SECONDS = 0.18
local MIN_CRUISE_MPS = 5.5
local MAX_CRUISE_MPS = 24.0
local PREDICTION_HORIZON = 1.0
local GTA_PROXIMITY_DEADZONE = 0.20
local GTA_PROXIMITY_SCALE = 1.25
local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end

local function sign(v)
  if v<0 then return -1 elseif v>0 then return 1 end
  return 0
end


local function horizontal(v)
  local r=V.new(v.x or 0,v.y or 0,0)
  local n,l=V.norm(r)
  if l<1e-8 then return V.new(0,1,0) end
  return n
end

local function speedForwardMps(state)
  return V.dot(state.moveSpeed,state.forward)*50
end

function M.prepareRoute(agent,car,previousPath,previousProgress)
  local path,state=agent.path,car.state
  if not path or #path<2 then return end
  local profile=car.drivingProfile
  local drive=path._drivePath
  if not drive or path._drivingProfile~=profile then
    drive=routeGeometry.build(path,profile,agent.routeIsRoad)
    if not drive then return end
    -- Precompute the assigned road envelope from the graph, not the smoothed
    -- lane target. Only recovery consumes these local segments.
    local road={}
    if agent.routeIsRoad then
      for i=1,#path-1 do
        local a,b=path[i],path[i+1]
        if a.roadPos and b.roadPos and a.radius and b.radius then
          local dx,dy=b.roadPos.x-a.roadPos.x,b.roadPos.y-a.roadPos.y
          local len=sqrt(dx*dx+dy*dy)
          if len>0.01 then
            road[i]={x=a.roadPos.x,y=a.roadPos.y,tx=dx/len,ty=dy/len,
              length=len,radius=a.radius,radiusRate=(b.radius-a.radius)/len}
          end
        end
      end
    end
    path._recoveryRoad=road
    if agent.routeIsRoad then junctionConflict.prepare(path,drive,profile) end
    path._drivingProfile=profile
    agent._routePathRef=nil
  end
  local arc=path._arcMeters
  drivingProfile.prepare(drive,arc,path,profile,agent.cruiseMps)
  if agent._routePathRef~=path then
    -- One-time closest-segment initialization: spawn/recycle/reroute can
    -- place a car halfway down an existing road. Avoid making it chase the
    -- start of a newly sampled connector after a valid route handoff.
    local node=clamp(agent.pathIndex or 2,2,#path)
    local edge,bestT,bestDistance=1,0,math.huge
    for i=1,#drive-1 do
      local waypoint=drive[i+1].navIndex
      if waypoint>=node-1 then
        local a,b=drive[i].pos,drive[i+1].pos
        local dx,dy=b.x-a.x,b.y-a.y
        local l2=dx*dx+dy*dy
        local t=l2>1e-6 and clamp(((state.pos.x-a.x)*dx+(state.pos.y-a.y)*dy)/l2,0,1) or 0
        local ox=state.pos.x-a.x-dx*t
        local oy=state.pos.y-a.y-dy*t
        local z=a.z+(b.z-a.z)*t
        local oz=(state.pos.z or 0)-z
        local d2=ox*ox+oy*oy+max(0,abs(oz)-2)^2*4
        -- Respect the supplied graph cursor when two road links overlap.
        if waypoint<node then d2=d2+9 end
        if d2<bestDistance then edge,bestT,bestDistance=i,t,d2 end
      end
    end
    agent._routePathRef=path
    agent._routeEdge=edge
    agent._routeMeters=arc[edge]+bestT*(arc[edge+1]-arc[edge])
    agent._routeT=bestT
    agent._rollingX=nil;agent._rollingY=nil
    agent._indicatorTurnCursor=1 -- reset the signal on route replacement
    agent._junctionCursor=1
    junctionConflict.routeChanged(agent,car,previousPath,previousProgress)
  end
end

local function advanceTarget(agent,state)
  local path=agent.path
  local drive=path and path._drivePath
  if not drive then return end
  local arc=path._arcMeters
  local edge=agent._routeEdge or 1
  local progress=agent._routeMeters or 0
  -- Roll the driving cursor, not the graph cursor. Real car position advances
  -- along the clipped turn, and never has to touch the original vertex.
  for _=1,16 do
    local p=drive[edge]
    local dx,dy=state.pos.x-p.pos.x,state.pos.y-p.pos.y
    local along=dx*p.tx+dy*p.ty
    local t=along*p.invLength
    local len=p.length
    local lateral=dx*p.ty-dy*p.tx
    local near2=lateral*lateral
    if near2<100 then
      progress=max(progress,arc[edge]+clamp(t,0,1)*len)
      if t>=0.985 and edge<#drive-1 then edge=edge+1
      else break end
    else break end
  end
  agent._routeEdge=edge
  agent._routeMeters=min(progress,arc[#drive])
  agent._routeT=clamp((agent._routeMeters-arc[edge])*drive[edge].invLength,0,1)
  agent.pathIndex=clamp(drive[min(edge+1,#drive)].navIndex,2,#path)
  agent._turnConnectorActive=(drive[edge].corner or drive[edge+1].corner)==true
end

local function sampleAhead(agent,meters)
  local path=agent.path
  local drive=path and path._drivePath
  if not drive then return end
  local arc=path._arcMeters
  local wanted=min(arc[#drive],agent._routeMeters+meters)
  local edge=agent._routeEdge
  while edge<#drive-1 and wanted>arc[edge+1] do edge=edge+1 end
  local p,q=drive[edge],drive[edge+1]
  local along=clamp(wanted-arc[edge],0,p.length)
  return p,q,along,along*p.invLength
end

-- Ambient turn signals: maneuver intent, not instantaneous steering angle.
-- 0=off, 1=right, 2=left. Called when publishing the already-existing 10 Hz
-- worker telemetry, so no additional data fields or polling are needed.
function M.indicatorDirection(agent,car)
  if not agent or not car or not car.state then return 0 end
  local r=agent._recovery
  if r and r.active then
    if r.direction<=0 then return 0 end
    -- Steering intent, not the former fixed passing waypoint.
    if r.steer>0.18 then return 2 elseif r.steer< -0.18 then return 1 end
    return 0
  end
  local path=agent.path
  local turns=path and path._indicatorTurns
  if not turns or not agent.routeIsRoad or not agent._routeMeters then return 0 end
  local cursor=agent._indicatorTurnCursor or 1
  local progress=agent._routeMeters
  local rear=(car.rearExtent or 2.2)+3.0
  while cursor<=#turns and progress>turns[cursor].meters+rear do
    cursor=cursor+1
  end
  agent._indicatorTurnCursor=cursor
  local turn=turns[cursor]
  if not turn then return 0 end
  local v=car.state.moveSpeed
  local speed=v and sqrt(v.x*v.x+v.y*v.y)*50 or 0
  local preview=clamp(10+speed*1.7,15,32)
  if turn.meters-progress<=preview then return turn.side end
  return 0
end

local function desiredHeading(agent,state,speed)
  advanceTarget(agent,state)
  local path=agent.path
  local index=agent.pathIndex
  if not path or not path[index] then return horizontal(state.forward),nil end
  -- More lookahead at speed, particularly while accelerating aggressively.
  local ahead=clamp(2.6+speed*0.24,3.0,7.0)
  local p,q,along,t=sampleAhead(agent,ahead)
  if not p then return horizontal(state.forward),nil end
  local x,y,z=p.pos.x+p.tx*along,p.pos.y+p.ty*along,p.pos.z+(q.pos.z-p.pos.z)*t
  local target=agent._rollingTarget
  if not target then target=V.new();agent._rollingTarget=target end
  target.x,target.y,target.z=x,y,z
  agent._rollingX,agent._rollingY=x,y
  agent._rollingTanX,agent._rollingTanY=p.tx,p.ty
  return horizontal(V.sub(target,state.pos)),target
end

-- Interpolate the prepared envelope at the current rolling cursor.
local function preparedSpeed(agent)
  local drive=agent.path and agent.path._drivePath
  if not drive then return agent.cruiseMps end
  local edge=agent._routeEdge
  local p,q=drive[edge],drive[edge+1]
  return sqrt(min(p.roadSpeedSq,p.speedSq+(q.speedSq-p.speedSq)*agent._routeT))
end

local function projectionRadius(rect,axis)
  return abs(V.dot(rect.right,axis))*rect.halfWidth + abs(V.dot(rect.forward,axis))*rect.halfLength
end

local function sweptOBB(a,b,relativeVel,horizon)
  horizon=horizon or PREDICTION_HORIZON
  local dx,dy,dz=b.center.x-a.center.x,b.center.y-a.center.y,b.center.z-a.center.z
  local entry,exit=0,horizon
  -- These are the same four separating axes as the V029X predictor.
  -- Iterating them directly avoids an axes array and delta vector per test.
  for i=1,4 do
    local axis=i==1 and a.right or i==2 and a.forward or i==3 and b.right or b.forward
    local dist=dx*axis.x+dy*axis.y+dz*axis.z
    local radius=projectionRadius(a,axis)+projectionRadius(b,axis)
    local vel=V.dot(relativeVel,axis)
    if abs(vel)<1e-7 then
      if abs(dist)>radius then return 1 end
    else
      local t1=(-radius-dist)/vel
      local t2=( radius-dist)/vel
      if t1>t2 then t1,t2=t2,t1 end
      if t1>entry then entry=t1 end
      if t2<exit then exit=t2 end
      if entry>exit then return 1 end
    end
  end
  if exit<0 or entry>horizon then return 1 end
  if entry<0 then entry=0 end
  return clamp(entry/horizon,0,1)
end

local function horizontalInto(out,v)
  local x,y=v.x or 0,v.y or 0
  local l=sqrt(x*x+y*y)
  if l<1e-8 then out.x,out.y,out.z=0,1,0
  else out.x,out.y,out.z=x/l,y/l,0 end
  return out
end

local function newPredictionScratch()
  local function rect() return {center=V.new(),right=V.new(),forward=V.new()} end
  return {other=rect(),front=rect(),egoForward=V.new(),egoRight=V.new(),
    delta=V.new(),relativeVel=V.new()}
end

-- A lane-center corridor, not the sum of both chassis widths. Two vehicles
-- whose doors are adjacent must not control each other's cruising speed.
local function frontLaneHalfWidth(halfWidth)
  return clamp((halfWidth or 1.05)*0.85+0.30,0.90,1.65)
end

local function frontBumperRectInto(car,out)
  local s=car.state
  local f=horizontalInto(out.forward,s.forward)
  local thickness=0.12
  local center=out.center
  local front=car.frontExtent
  center.x=s.pos.x+f.x*(front-thickness)
  center.y=s.pos.y+f.y*(front-thickness)
  center.z=s.pos.z+f.z*(front-thickness)
  horizontalInto(out.right,s.right)
  out.halfWidth=car.halfWidth
  out.halfLength=thickness
  return out
end

function M.predictCarConflict(ego,other,testSpeedMps,agent)
  if not ego or not other or ego==other or not ego.state or not other.state then return 1 end
  local es,os=ego.state,other.state
  local scratch=ego._trafficPredictionScratch
  if not scratch then scratch=newPredictionScratch();ego._trafficPredictionScratch=scratch end
  local ef=scratch.egoForward
  local delta=scratch.delta
  delta.x=os.pos.x-es.pos.x;delta.y=os.pos.y-es.pos.y;delta.z=os.pos.z-es.pos.z
  -- Within the close bumper-safety zone follow real heading,
  -- rather than the route-predicted steering sight.
  -- Beyond the bumper-safety zone, use the wheels + active route target to
  -- avoid treating adjacent/opposite-lane traffic as a persistent wall.
  -- Real chassis dimensions remain unchanged; this is AI gating only.
  local closeGuard=max(8.0,(ego.frontExtent or 2.2)+(other.rearExtent or 2.2)
    +2.0)
  local physical=delta.x*delta.x+delta.y*delta.y < closeGuard*closeGuard
  if physical then horizontalInto(ef,es.forward)
  else
    local sightAgent=agent or ego.ai
    if sightAgent and sightAgent._sightFx then
      ef.x,ef.y=sightAgent._sightFx,sightAgent._sightFy
    else ef.x,ef.y=physics.trafficLookDirection(es,sightAgent) end
    ef.z=0
  end
  local ahead=V.dot(delta,ef)
  -- The speed limiter looks ahead from the front, never alongside the body or
  -- behind it. Actual side contact remains owned by the physics solver.
  if ahead<=0.45 or ahead>65 then return 1 end
  if abs(delta.z)>(other.isPlayerProxy and ((ego.halfHeight or 1.2)+(other.halfHeight or 1.2)+0.65) or 4.5) then return 1 end
  local er=scratch.egoRight
  if physical then horizontalInto(er,es.right)
  else er.x,er.y,er.z=ef.y,-ef.x,0 end
  local lateral=V.dot(delta,er)
  -- If two centerlines are already interpenetrating, the front half may be
  -- closer than an ordinary bumper. Still brake there, but never for a side
  -- overlap where the other centerline is outside our narrow frontal center.
  if ahead<max(0.65,(ego.frontExtent or 2.2)*0.65)
      and abs(lateral)>max(0.45,(ego.halfWidth or 1.05)*0.5) then return 1 end
  local otherForward=horizontalInto(scratch.other.forward,os.forward)
  local parallel=ef.x*otherForward.x+ef.y*otherForward.y>0.78
  local otherSideSpeed=((os.moveSpeed.x or 0)*er.x+(os.moveSpeed.y or 0)*er.y)*50
  local futureLateral=lateral+otherSideSpeed*PREDICTION_HORIZON
  local minLateral=abs(lateral)
  if lateral*futureLateral<=0 then minLateral=0
  elseif abs(futureLateral)<minLateral then minLateral=abs(futureLateral) end
  if parallel then
    -- Adjacent cars traveling together cannot become an obstruction merely
    -- because their full chassis rectangles touch. A genuine cut-in remains
    -- eligible once its center is heading into the same frontal corridor.
    if minLateral>frontLaneHalfWidth(ego.halfWidth) then return 1 end
  else
    -- For a crossing/angled vehicle, project its *oriented* length onto our
    -- lane axis. Its center can be to the side while its nose crosses ahead.
    local otherRight=horizontalInto(scratch.other.right,os.right)
    local sideReach=abs(otherRight.x*er.x+otherRight.y*er.y)*(other.halfWidth or 1.05)
      +abs(otherForward.x*er.x+otherForward.y*er.y)
        *(((other.frontExtent or 2.2)+(other.rearExtent or 2.2))*0.5)
    if minLateral>sideReach+max(0.60,(ego.halfWidth or 1.05)*0.55) then return 1 end
  end
  local predictedSpeed=max(0,testSpeedMps or 0)
  local relativeVel=scratch.relativeVel
  relativeVel.x=os.moveSpeed.x*50-ef.x*predictedSpeed
  relativeVel.y=os.moveSpeed.y*50-ef.y*predictedSpeed
  relativeVel.z=os.moveSpeed.z*50-ef.z*predictedSpeed
  local b=scratch.other
  b.center.x,b.center.y,b.center.z=os.pos.x,os.pos.y,os.pos.z
  horizontalInto(b.right,os.right)
  b.halfWidth=other.halfWidth
  b.halfLength=((other.frontExtent or 2.2)+(other.rearExtent or 2.2))*0.5
  local front=frontBumperRectInto(ego,scratch.front)
  -- One swept front-bumper test only. The old full-body sweep gave braking
  -- authority to vehicles rubbing along the sides, even in a different lane.
  return sweptOBB(front,b,relativeVel,PREDICTION_HORIZON),ahead,lateral
end


local function steeringInputForDirection(agent,car,desiredDir,current)
  local state=car.state
  local f=horizontal(state.forward)
  local r=horizontal(state.right)
  local err=atan2(V.dot(desiredDir,r),max(-0.999,V.dot(desiredDir,f)))
  local profile=car.drivingProfile
  local drive=agent.path and agent.path._drivePath
  local normalized=-err*profile.invLock
  if drive and drive[agent._routeEdge].steerActive then
    local edge=agent._routeEdge
    local p,q=drive[edge],drive[edge+1]
    local t=agent._routeT
    local along=t*p.length
    local tx=p.bodyTx+(q.bodyTx-p.bodyTx)*t
    local ty=p.bodyTy+(q.bodyTy-p.bodyTy)*t
    local dx=state.pos.x-(p.pos.x+p.tx*along)
    local dy=state.pos.y-(p.pos.y+p.ty*along)
    local lateral=dy*p.tx-dx*p.ty
    local heading=atan2(f.x*ty-f.y*tx,f.x*tx+f.y*ty)
    local a,b,_,u=sampleAhead(agent,min(5.0,0.4+current*STEER_PREVIEW_SECONDS))
    local nominal=a.nominal+(b.nominal-a.nominal)*u
    local here=p.nominal+(q.nominal-p.nominal)*t
    -- Lead steering into a bend, but do not unwind it before the
    -- chassis has reached the exit. Avoid a premature wide departure.
    if here*nominal>=0 and abs(here)>abs(nominal) then nominal=here end
    -- Curvature feed-forward plus live tracking correction. For large
    -- departures from the route use the original target-chasing control.
    local tracking=(1.15*heading-atan2(lateral,2.2+current*0.22))*profile.invLock
    local blend=clamp((5.0-abs(lateral))/2.5,0,1)*clamp((1.25-abs(heading))/0.6,0,1)
    normalized=normalized+(nominal+tracking-normalized)*blend
  end
  normalized=clamp(normalized,-1,1)
  return sign(normalized)*sqrt(abs(normalized)),err
end

-- V148: a coast band avoids switching brake/throttle on every small
-- speed-limit or predictor variation. Only a material speed excess asks for
-- friction braking. Small speed errors use a proportional maintenance pedal.
local function speedControls(current,target)
  if target<0.35 then
    -- Real hold for signals, yields, and contact stops. Do not pulse the
    -- throttle at zero speed: the chassis must remain stationary.
    return 0, current>0.18 and clamp(0.27+current/3.5,0.30,1) or 0.38
  end
  local err=target-current
  if err < -1.0 then
    return 0,clamp((-err-0.55)/4.1,0.12,1)
  elseif err > 0.70 then
    return clamp(0.12+err/5.8,0,1),0
  end
  return clamp(0.09+err*0.11,0,0.24),0
end

-- Signed, tightly regulated crawl. Brake before a direction change, then
-- give the solver enough pedal to wake and move rather than hovering at zero.
local function recoveryPedals(s,r)
  if r.direction==0 then return 0,0.55 end
  local v=speedForwardMps(s)*r.direction
  if v< -0.15 then return 0,0.65 end
  local err=r.speed-v
  if err< -0.15 then return 0,clamp(-err*0.55,0.15,0.8) end
  if err<=0 then return 0,0 end
  local drive=clamp(0.12+err*0.48,0.12,0.65)
  if err>0.2 then drive=max(drive,0.25) end
  return drive*r.direction,0
end

-- Restrict only upward recovery after a temporary following/passing brake.
-- Never delay lowering a speed limit: emergency obstacle/contact detection,
-- traffic signals, and road curvature still take effect on the same tick.
local function stableSpeedLimit(agent,raw,dt)
  local old=agent._pedalSpeedTarget
  local target=old and min(raw,old+4.0*clamp(dt or 0,0,0.15)) or raw
  agent._pedalSpeedTarget=target
  return target
end

-- V149: Same-lane car following uses real gap and lead velocity rather than
-- converting the 1s swept-OBB contact fraction into a near-zero speed cap.
-- The OBB sweep is still used for crossing / non-collinear traffic.
local function followingLimit(ego,other,current,desired,agent)
  if other.disabled or other.parkedStatus then return nil end
  local es,os=ego.state,other.state
  -- Defensive gate: a proxy above or below the road is not a lead car.
  if abs((os.pos.z or 0)-(es.pos.z or 0))>
      ((ego.halfHeight or 1.2)+(other.halfHeight or 1.2)+0.65) then return nil end
  -- A diagonal car follows traffic in its STEERED corridor, not merely in
  -- the fixed projection straight out of its windscreen. Actual contact is
  -- still protected separately by the physical oriented-body predictor.
  local fx,fy
  if agent and agent._sightFx then fx,fy=agent._sightFx,agent._sightFy
  else fx,fy=physics.trafficLookDirection(es,agent) end
  local ofx,ofy=os.forward.x or 0,os.forward.y or 0
  local onorm=sqrt(ofx*ofx+ofy*ofy)
  if onorm<0.5 or (fx*ofx+fy*ofy)/onorm<0.78 then return nil end
  local dx,dy=os.pos.x-es.pos.x,os.pos.y-es.pos.y
  local ahead=dx*fx+dy*fy
  if ahead<=0 or ahead>65 then return nil end
  local lateral=abs(dx*fy-dy*fx)
  if lateral>frontLaneHalfWidth(ego.halfWidth) then return nil end
  local gap=ahead-(ego.frontExtent or 2.2)-(other.rearExtent or 2.2)
  local ov=os.moveSpeed or {}
  local lead=max(0,((ov.x or 0)*fx+(ov.y or 0)*fy)*50)
  -- 0.7 s headway plus a modest fixed gap. Small lead-speed drops mainly
  -- cause lift-off / coasting, not a command to come nearly to a stop.
  local closing=max(0,current-lead)
  local desiredGap=2.5+current*0.90+closing*closing/9.0
  local cap=clamp(lead+(gap-desiredGap)*0.53,0,desired)
  return cap,gap,lead
end

-- Brake only when passive coast cannot dissipate the closing speed before
-- bumper clearance is consumed. The lead velocity is held constant across
-- this short horizon; the 10 Hz predictor updates for changed motion.
local function followingPedals(current,target,gap,lead)
  local closing=max(0,current-lead)
  local room=max(0.18,gap-1.7-closing*0.42)
  local needed=closing*closing/(2*room)
  local coastDecel=0.65 -- conservative expected natural roll-off (m/s^2)
  if gap<0.50 then return 0,clamp(0.50+closing*0.12,0.50,1),false end
  if gap<max(1.8,current*0.26) then
    return 0,clamp(0.18+(max(0,needed-coastDecel))/5.5,0.18,1),false
  end
  if needed>coastDecel then
    return 0,clamp((needed-coastDecel)/5.5,0.11,1),false
  end
  local headway=2.5+current*0.90
  -- Start lifting the throttle as soon as the closing trend would eat the
  -- comfortable headway within ~5 s. No brake while coasting can handle it.
  if closing>0.35 and gap<headway+closing*5.0 then return 0,0,true end
  if abs(current-lead)<0.35 and gap<headway+4.0 and target>=0.35 then
    return 0.08,0,false -- a small rolling maintenance pedal, not acceleration
  end
  if target<0.35 and current<0.30 then
    -- Proper stationary queue holding, no creep into the lead's bumper.
    local gas,brake=speedControls(current,target)
    return gas,brake,false
  end
  if current>target-0.20 then return 0,0,true end
  local gas,brake=speedControls(current,target)
  return gas,brake,false
end

-- Actual BeamNG traffic-signal braking; there are no synthetic junctions.
local function trafficLightSpeedLimit(agent,state,frontExtent,current,allowed)
  local sig=agent.signalControl
  if not sig or (sig.action or 0)==0 then return allowed,false end
  local deltaX,deltaY=sig.x-state.pos.x,sig.y-state.pos.y
  local front=(frontExtent or 2.2)
  local dist=deltaX*sig.dx+deltaY*sig.dy-front
  if dist< -0.8 or dist>145 then return allowed,false end
  -- Amber is allowed to clear when stopping would require exceeding a
  -- realistic deceleration. Red always attempts a stop if not crossed.
  if sig.action==1 and dist<max(2,current*current/7.0+1.1) then
    return allowed,false
  end
  local space=max(0,dist-1.0)
  local limit=sqrt(2*3.25*space)
  -- Ease all the way down to the line instead of a final abrupt stop from
  -- 2-3 m/s, which would overshoot if the worker is running at 20 Hz.
  if dist<3.4 then limit=min(limit,max(0,(dist-1.0)*0.85)) end
  if space<0.40 then limit=0 end
  return min(allowed,limit),true
end

local function proximitySpeedLimit(current,testSpeed,p)
  if not p or p>=1 then return testSpeed end
  local scale=clamp((p-GTA_PROXIMITY_DEADZONE)*GTA_PROXIMITY_SCALE,0,1)
  -- The SA routine progressively lowers a shared max-speed value. Use the
  -- current forward speed as its recovered scaling base, with a small minimum
  -- base to avoid a stopped car being unable to start once the path clears.
  local base=max(current,2.0)
  return min(testSpeed,base*scale)
end

function M.newAgent(path,pathIndex,opts)
  opts=opts or {}
  return {
    path=path,
    pathIndex=clamp(pathIndex or 2,2,max(2,#(path or {}))),
    cruiseMps=clamp(opts.cruiseMps or DEFAULT_CRUISE_MPS,MIN_CRUISE_MPS,MAX_CRUISE_MPS),
    routeIsRoad=(not not opts.routeIsRoad),
    routeError=opts.routeError,
    lastTarget=nil,
    lastHeadingError=0,
    lastAllowedSpeed=0,
    lastProximity=1,
    lastThreatId=nil,

    braking=false,
    lastLimiterKind="clear",
    lastFollowingClearance=nil,
    -- Authoritative world-space path, not a blend on the original route.
    passDecisionCode=0,
    -- Staggered safety-speed decisions. Steering and pedal calculation still
    -- run every tick; only the comparatively expensive swept-OBB loop is cached.


    _predictionElapsed=0,
    _predictionPhase=nil,
  }
end

function M.resetDecision(agent,keepJunction)
  if not keepJunction then
    junctionConflict.clearWait(agent)
    agent._junctionCommit=nil
  end
  agent._junctionStopAt=nil;agent._junctionHoldSeen=nil
  agent._junctionState=nil;agent.junctionReason=nil;agent.junctionThreatId=nil;agent._junctionCapMps=nil
  agent._pedalSpeedTarget=nil
  agent._predictionDesiredSpeed=nil
  agent._recovery=nil
  agent._normalBlockerId=nil;agent._normalAllowed=nil;agent._normalReason=nil
  agent.passDecisionCode=0
end

-- Before predicting an obstruction, check the car's *authored travel lane*
-- when the body is still diagonally aligned from a turn. A vehicle occupying
-- the opposing lane is not a forward obstacle merely because it lies ahead of
-- the physical windscreen. This is a cheap path-node check, not a new survey.
-- Nearby chassis and uncertain junction/curve geometry still use swept OBB.
local function safelyOutsideRoadLane(agent,car,other)
  local path=agent and agent.routeIsRoad and agent.path
  local idx=agent and agent.pathIndex
  if not path or not idx or idx<2 or idx>#path then return false end
  local a,b=path[idx-1],path[idx]
  if not a or not b or not a.roadPos or not b.roadPos
      or not a.pos or not b.pos or not a.radius or not b.radius
      or a.flowJunction or b.flowJunction or a.laneTransition or b.laneTransition then return false end
  local s,o=car.state,other.state
  if not s or not o or not o.pos or not o.forward then return false end
  local ox,oy=o.pos.x-s.pos.x,o.pos.y-s.pos.y
  if ox*ox+oy*oy<5.2*5.2 or abs(o.pos.z-s.pos.z)>4.5 then return false end
  local dx,dy=b.roadPos.x-a.roadPos.x,b.roadPos.y-a.roadPos.y
  local len=sqrt(dx*dx+dy*dy)
  if len<1.0 then return false end
  local fx,fy=dx/len,dy/len
  local lookX,lookY
  if agent and agent._sightFx then lookX,lookY=agent._sightFx,agent._sightFy
  else lookX,lookY=physics.trafficLookDirection(s,agent) end
  -- Use the intended steering corridor rather than the transient body yaw.
  -- A near-reversed path is considered stale and cannot skip collision tests.
  if fx*s.forward.x+fy*s.forward.y < -0.30
      or fx*lookX+fy*lookY<0.65 then return false end
  local nx,ny=-fy,fx
  if abs((s.pos.x-a.roadPos.x)*nx+(s.pos.y-a.roadPos.y)*ny)
      > min(a.radius,b.radius)+2 then return false end
  -- If a bend is imminent, a side car can be squarely in the *next* lane;
  -- keep the normal collision prediction until we know the next tangent.
  local c=path[idx+1]
  if c and c.roadPos then
    local nx,ny=c.roadPos.x-b.roadPos.x,c.roadPos.y-b.roadPos.y
    local nlen=sqrt(nx*nx+ny*ny)
    if nlen>1 and (fx*nx+fy*ny)/nlen<0.94 then return false end
  end
  local along=(o.pos.x-a.roadPos.x)*fx+(o.pos.y-a.roadPos.y)*fy
  if along< -4 or along>len+7 then return false end
  local otherHalf=other.halfWidth or 1.05
  local otherLength=max(other.frontExtent or 2.2,other.rearExtent or 2.2)
  local sideX,sideY=-fy,fx
  local reach=(car.halfWidth or 1.05)+0.40
    +otherLength*abs(o.forward.x*sideX+o.forward.y*sideY)
    +otherHalf*abs(o.forward.x*fx+o.forward.y*fy)
  local current=(o.pos.x-a.pos.x)*sideX+(o.pos.y-a.pos.y)*sideY
  local vel=o.moveSpeed
  local future=current+((vel and vel.x or 0)*sideX+(vel and vel.y or 0)*sideY)*50*PREDICTION_HORIZON
  return current*future>0 and abs(current)>reach and abs(future)>reach
end

-- Stationary-body approach distance uses oriented extents. This is part of
-- the normal nearby prediction pass, not a separate recovery/hold owner.
local function stationaryApproachCap(car,other,desired)
  local s,b=car.state,other.state
  local vx,vy=b.moveSpeed.x,b.moveSpeed.y
  if (vx*vx+vy*vy)*2500>=0.8*0.8 then return desired end
  if abs(b.pos.z-s.pos.z)>car.halfHeight+other.halfHeight+0.35 then return desired end
  local fx,fy=s.forward.x,s.forward.y
  local dx,dy=b.pos.x-s.pos.x,b.pos.y-s.pos.y
  local ahead=dx*fx+dy*fy
  if ahead<=0.45 or ahead>=23 then return desired end
  local ofx,ofy=b.forward.x,b.forward.y
  local length=(other.frontExtent+other.rearExtent)*0.5
  local offset=(other.frontExtent-other.rearExtent)*0.5
  dx,dy=dx+ofx*offset,dy+ofy*offset
  local parallel=abs(fx*ofx+fy*ofy)
  local cross=abs(fx*ofy-fy*ofx)
  if abs(dx*fy-dy*fx)>=car.halfWidth+other.halfWidth*parallel+length*cross+0.15 then return desired end
  local gap=dx*fx+dy*fy-length*parallel-other.halfWidth*cross-car.frontExtent
  return gap<=2.15 and 0 or min(desired,sqrt(max(0,6.4*(gap-1.2))))
end

-- Continuous route following uses cheap longitudinal car spacing for same-
-- lane leaders, and swept OBB only for non-collinear/crossing conflicts.
local detectRouteStall

-- A head-on external vehicle can initiate a lane change, regardless of ownership.
local function considerLane(agent,car,nearby,reason,blocker)
  if agent._rerouteRequest then return agent._rerouteRequest==3 end
  if not blocker or blocker>=-100000 or not agent.routeIsRoad then return false end
  if reason~='following' and reason~='stationary_obstacle' and reason~='collision_prediction' and reason~='junction_conflict' then return false end
  local a=agent.path[agent.pathIndex-1]
  if not a or a.laneOptions<2 or a.laneTransition or agent._laneAttemptEdge==a then return false end
  -- Reuse the existing neighbor snapshot, only for an external blocker on a multilane road.
  local external
  for i=1,#nearby do
    local other=nearby[i]
    if other.id==blocker then external=other;break end
  end
  if not external or not oppositeFacing(car.state.forward,external.state.forward) then return false end
  agent._laneAttemptEdge=a
  agent._rerouteRequest=3
  agent._rerouteReason='lane_'..reason
  agent._rerouteBlocker=blocker
  return true
end
-- Strict offscreen low-intelligence mode. No surrounding traffic scan, swept
-- collision prediction, junction admission, overtakes, or recovery evaluation.
-- Keep the existing road lookahead, speed caps, steering and drive controls.
function M.updateSimplePath(agent,car,unused,dt,outControls)
  local s=car.state
  local current=max(0,speedForwardMps(s))
  local direction,target=desiredHeading(agent,s,current)
  agent.lastTarget=target
  local wanted=preparedSpeed(agent)
  local prepared=agent._diagCapture and wanted
  local headingCos=clamp(V.dot(horizontal(s.forward),direction),-1,1)
  wanted=wanted*clamp(0.35+0.65*max(0,headingCos),0.32,1)
  local path=agent.path
  if path and #path>=2 and (agent.pathIndex or 2)>=#path then
    local finish=path[#path] and path[#path].pos
    if finish then
      local dx,dy=finish.x-s.pos.x,finish.y-s.pos.y
      wanted=min(wanted,max(0,(sqrt(dx*dx+dy*dy)-1.5)*0.65))
    end
  end
  local steer=steeringInputForDirection(agent,car,direction,current)
  local drive,brake=speedControls(current,wanted)
  agent.lastAllowedSpeed=wanted
  agent.lastProximity=1
  agent.lastThreatId=-2
  agent.lastLimiterKind='offscreen_path_only'
  agent.passDecisionCode=0
  agent._queueFollowId=nil
  agent._primaryBlockerId=nil
  agent._normalBlockerId=nil;agent._normalAllowed=nil;agent._normalReason=nil
  agent._predictionThreatId=nil


  agent.braking=brake>0.1
  agent.reversing=false
  agent.coastingForLead=false
  local out=outControls or agent._controls
  if not out then out={};agent._controls=out end
  out.drive=drive;out.brake=brake;out.steer=steer;out.handbrake=false
  if agent._diagCapture then trafficRecorder.decision(agent,car,dt,direction,target,prepared,wanted,wanted,steer,"offscreen_path_only",nil,out,true) end
  return out
end
function M.update(agent,car,nearby,dt,outControls)
  local s=car.state
  -- Updated on every AI decision, including early-return recovery branches.
  -- False means the route endpoint is NOT an established cause of a stop.
  agent._routeEndHold=false
  agent._queueFollowId=nil -- per-decision admission attribution
  local current=max(0,speedForwardMps(s))
  local desiredDir,target=desiredHeading(agent,s,current)
  agent.lastTarget=target
  local desiredSpeed=preparedSpeed(agent)
  local prepared=agent._diagCapture and desiredSpeed
  local headingCos=clamp(V.dot(horizontal(s.forward),desiredDir),-1,1)
  desiredSpeed=desiredSpeed*clamp(0.35+0.65*max(0,headingCos),0.32,1)

  local endpointLimited=false
  -- A rejected graph continuation must not turn the final old waypoint into
  -- an infinite drive-through target. Normal reroutes arrive two nodes early;
  -- only a vehicle reaching the actual endpoint decelerates to a safe stop.
  local route=agent.path
  if route and #route>=2 and (agent.pathIndex or 2)>=#route then
    local finish=route[#route] and route[#route].pos
    if finish then
      local dx,dy=finish.x-s.pos.x,finish.y-s.pos.y
      local remaining=sqrt(dx*dx+dy*dy)
      local terminalCap=max(0,(remaining-1.5)*0.65)
      if terminalCap<desiredSpeed then endpointLimited=true end
      desiredSpeed=min(desiredSpeed,terminalCap)
    end
  end

  -- Junction priority remains authoritative before entry; recovery may
  -- back out of an actual physical dependency cycle.
  local junctionCap,junctionReason,junctionThreat=junctionConflict.evaluate(
    agent,car,car._junctionPeers or nearby,dt)
  local junctionHold=junctionCap~=nil and junctionCap<desiredSpeed
  if agent._junctionWasHeld and not junctionHold then agent._pedalSpeedTarget=nil end
  agent._junctionWasHeld=junctionHold
  agent.junctionReason=junctionHold and junctionReason
  agent.junctionThreatId=junctionHold and junctionThreat
  local allowed=desiredSpeed
  local followCap,otherCap=desiredSpeed,desiredSpeed
  local followGap,followLead,followId=nil,nil,nil
  local otherId,otherReason
  local closestP=1

  local interval=(current<0.55 and (agent.lastAllowedSpeed or 0)<1.25) and 0.20 or 0.10
  if agent._predictionPhase==nil then
    agent._predictionPhase=((tonumber(car.id) or 0)%5)*0.022
  end
  agent._predictionElapsed=(agent._predictionElapsed or 0)+max(0,dt or 0)
  local refresh=agent._predictionDesiredSpeed==nil
    or agent._predictionElapsed>=interval-agent._predictionPhase
    or agent._predictionNeighbors~=nearby
    or abs(desiredSpeed-agent._predictionDesiredSpeed)>1.25
    or abs(current-agent._predictionOwnSpeed)>2.5
    or (agent._predictionHeadingError and
      abs((agent.lastHeadingError or 0)-agent._predictionHeadingError)>0.20)
  if refresh then
    -- One steering-sight calculation per 10 Hz prediction batch, reused by
    -- every nearby vehicle. Avoid repeated trigonometry in a dense queue.
    agent._sightFx,agent._sightFy=physics.trafficLookDirection(s,agent)
    for i=1,#nearby do
      local other=nearby[i]
      if not rearFollowerGuard.isTrailing(car,other) then
        if safelyOutsideRoadLane(agent,car,other) then
          local path=agent.path
          local a,b=path[agent.pathIndex-1],path[agent.pathIndex]
          local fx,fy=b.roadPos.x-a.roadPos.x,b.roadPos.y-a.roadPos.y
          local len=sqrt(fx*fx+fy*fy)
          if len>0.5 and (fx*s.forward.x+fy*s.forward.y)/len<0.88 and otherCap>2.0 then
            otherCap=2.0;otherId=other.id;otherReason='collision_prediction'
          end
          if agent._diagCapture then trafficRecorder.prediction(other,'outside_lane',otherId==other.id and otherCap or nil) end
        else
          local cap,gap,lead=followingLimit(car,other,current,desiredSpeed,agent)
          if cap then
            if agent._diagCapture then trafficRecorder.prediction(other,"following",cap,gap,lead) end
            if cap<followCap then
              followCap=cap;followGap=gap;followLead=lead;followId=other.id
            end
          else
            local p=M.predictCarConflict(car,other,desiredSpeed,agent)
            closestP=min(closestP,p)
            cap=proximitySpeedLimit(current,desiredSpeed,p)
            local obstacle=stationaryApproachCap(car,other,desiredSpeed)
            if agent._diagCapture then trafficRecorder.prediction(other,"prediction",cap,nil,nil,p,obstacle) end
            if min(cap,obstacle)<otherCap then
              otherCap=min(cap,obstacle);otherId=other.id
              otherReason=obstacle<=cap and 'stationary_obstacle' or 'collision_prediction'
            end
          end
        end
      elseif agent._diagCapture then trafficRecorder.prediction(other,"rear_follower_excluded") end
    end
    allowed=min(followCap,otherCap)
    agent._predictionFollowCap=followCap;agent._predictionOtherCap=otherCap
    agent._predictionFollowGap=followGap;agent._predictionFollowLead=followLead
    agent._predictionFollowId=followId
    agent._predictionAllowed=allowed;agent._predictionDesiredSpeed=desiredSpeed
    agent._predictionOwnSpeed=current;agent._predictionNeighbors=nearby
    agent._predictionHeadingError=agent.lastHeadingError or 0
    agent._predictionElapsed=0;agent._predictionPhase=0
    agent._predictionThreatId=otherId
    agent._predictionOtherReason=otherReason
    agent._predictionProximity=closestP

  else
    allowed=min(desiredSpeed,agent._predictionAllowed or desiredSpeed)
    closestP=agent._predictionProximity or 1

  end
  agent.lastPredictionReused=not refresh
  agent.lastProximity=closestP
  agent.coastingForLead=false
  -- Attribute the actual raw minimum before smoothing or recovery.
  local reason,blocker='clear',nil
  if (agent._predictionOtherCap or desiredSpeed)<desiredSpeed-0.05
      and (agent._predictionOtherCap or desiredSpeed)<=allowed+0.01 then
    reason=agent._predictionOtherReason or 'collision_prediction';blocker=agent._predictionThreatId
  end
  if (agent._predictionFollowCap or desiredSpeed)<desiredSpeed-0.05
      and (agent._predictionFollowCap or desiredSpeed)<=allowed+0.01 then
    reason='following';blocker=agent._predictionFollowId
  end
  if junctionHold and junctionCap<=allowed+0.01 then
    reason=junctionReason;blocker=junctionThreat
  end
  if junctionHold then allowed=min(allowed,junctionCap) end
  local signalHold,signalOnlyCap
  allowed,signalHold=trafficLightSpeedLimit(agent,s,car.frontExtent,current,allowed)
  if signalHold then
    signalOnlyCap=trafficLightSpeedLimit(agent,s,car.frontExtent,current,desiredSpeed)
    if signalOnlyCap<=allowed+0.01 then reason='traffic_signal';blocker=nil end
  end
  local rawAllowed=allowed
  local junctionControls=reason=='junction_conflict'
  allowed=stableSpeedLimit(agent,allowed,dt)
  local steer,headingErr=steeringInputForDirection(agent,car,desiredDir,current)
  local throttle,brake=speedControls(current,allowed)
  local following=reason=='following' and not signalHold and agent._predictionFollowGap~=nil
  if following then
    throttle,brake,agent.coastingForLead=followingPedals(current,allowed,
      agent._predictionFollowGap,agent._predictionFollowLead or 0)
  end
  if not following and allowed<2.5 and current>allowed+0.7 and brake<0.18 then
    throttle=0;brake=0.18
  end
  if signalHold or junctionControls then
    if current>allowed+0.3 then
      throttle=0;brake=max(brake,clamp((current-allowed)/2.7,0.12,1))
    elseif allowed<0.35 then throttle=0;brake=max(brake,0.55) end
  end
  agent._routeEndHold=endpointLimited and desiredSpeed<0.35 and current<0.70 and reason=='clear'
  agent.lastHeadingError=headingErr
  agent.lastAllowedSpeed=allowed
  agent.lastLimiterKind=reason
  agent.lastThreatId=blocker
  agent._primaryBlockerId=blocker
  agent._junctionCapMps=junctionCap
  agent._signalCapMps=signalOnlyCap
  agent._junctionControlling=junctionControls
  agent.lastFollowingClearance=following and agent._predictionFollowGap
  agent.lastLeadSpeed=following and agent._predictionFollowLead
  agent.passDecisionCode=junctionControls and 28 or 0
  -- Recovery is subordinate to legitimate junction, queue and signal waits.
  local normalSteer=agent._diagCapture and steer
  local wasRecovery=agent._recovery and agent._recovery.active
  local endpointHold=endpointLimited and desiredSpeed<0.35 or not target
  local lanePending=considerLane(agent,car,nearby,reason,blocker)
  local r
  if lanePending then
    -- Normal brakes/collision limits stay authoritative while GE evaluates.
    -- Release recovery ownership so a reverse/forward arc cannot invalidate
    -- the pose used to author the lane transition.
    local recovery=agent._recovery
    if recovery then
      recovery.planIn=0;recovery.direction=0;recovery.speed=0;recovery.offerScore=nil;recovery.offerAt=nil
    end
    agent._normalAllowed,agent._normalBlockerId,agent._normalReason=rawAllowed,blocker,reason
    if agent._diagCapture then agent._diagAdmission='lane_request_pending' end
  else
    r=localRecovery.update(agent,car,nearby,desiredDir,steer,rawAllowed,reason,blocker,
      signalHold,endpointHold,dt,throttle)
  end
  if r then
    steer=r.steer
    throttle,brake=recoveryPedals(s,r)
    agent.lastAllowedSpeed=r.direction>0 and r.speed or 0
    agent.lastLimiterKind=r.direction>0 and 'adaptive_forward'
      or r.direction<0 and 'adaptive_reverse' or 'adaptive_blocked'
    agent._primaryBlockerId=r.blocker or blocker
    agent.lastThreatId=agent._primaryBlockerId
    agent.passDecisionCode=r.direction>0 and 17 or r.direction<0 and 10 or 18
    agent.coastingForLead=false
    agent._junctionControlling=false
    agent._pedalSpeedTarget=r.direction>0 and r.speed or 0
  elseif wasRecovery then
    agent._predictionDesiredSpeed=nil
  end
  agent.braking=brake>0.1
  agent.reversing=throttle<0
  local out=outControls or agent._controls
  if not out then out={};agent._controls=out end
  out.drive=throttle;out.brake=brake;out.steer=steer;out.handbrake=false
  detectRouteStall(agent,car,nearby,desiredDir,dt)
  if agent._diagCapture then trafficRecorder.decision(agent,car,dt,desiredDir,target,prepared,desiredSpeed,rawAllowed,normalSteer,reason,blocker,out,false) end
  return out
end

-- SR7: bounded worker-local route-stall detector, inspired by native BeamNG's
-- separate obstacle timer. This never searches roads or allocates per tick.
-- Ordinary following, signals and safely moving cars do not
-- request detours; only a sustained *own* immobility can request one.
detectRouteStall=function(agent,car,nearby,desiredDir,dt)
  local state=car and car.state
  if not state or not agent.path or not agent.routeIsRoad then return end
  agent._simClock=(agent._simClock or 0)+max(0,dt or 0)
  local d=agent._rerouteStall
  if not d then d={time=0,x=state.pos.x,y=state.pos.y,requests=0};agent._rerouteStall=d end
  -- SR28: a missing GELua acknowledgement cannot leave a sleeping agent in
  -- pending forever. Retry via the existing bounded backoff, never by driving
  -- past an unverified road endpoint. This runs at normal AI decision cadence.
  if agent._rerouteRequest then
    agent._reroutePendingSeconds=(agent._reroutePendingSeconds or 0)+max(0,dt or 0)
    if agent._reroutePendingSeconds>=decisionTempo.seconds(18) then
      local laneOnly=agent._rerouteRequest==3
      agent._rerouteRequest=nil
      agent._rerouteOutcome=laneOnly and 'lane_failed' or 'failed'
      agent._rerouteOutcomeReason='request_ack_timeout'
      if laneOnly then agent._laneAttemptEdge=nil
      else agent._rerouteBackoffUntil=agent._simClock+decisionTempo.seconds(6) end
      agent._reroutePendingSeconds=0
      d.time=0
    end
  else
    agent._reroutePendingSeconds=0
  end
  if agent._rerouteRequest==3 then return end
  local dx,dy=state.pos.x-d.x,state.pos.y-d.y
  if dx*dx+dy*dy>2.25 then
    d.time=0;d.x=state.pos.x;d.y=state.pos.y
    d.failedBlocker=nil;d.failedPath=nil
  end
  local why=agent.lastLimiterKind
  local r=agent._recovery
  local velocity=state.moveSpeed
  local speed=sqrt(velocity.x*velocity.x+velocity.y*velocity.y)*50
  local eligible=why=='adaptive_blocked' or why=='adaptive_forward' or why=='adaptive_reverse'
    or why=='stationary_obstacle' or why=='collision_prediction' or why=='junction_conflict'
  local blocked=eligible and not agent._queueFollowId and not agent._routeEndHold
    and not agent._signalCapMps and speed<0.70
    and (not r or not r.active or r.failedSeconds>=3 or r.netStall>=6)
  if blocked then
    d.time=d.time+max(0,dt or 0)
    if d.time>=decisionTempo.seconds(6) and not agent._rerouteRequest
        and (not d.failedPath or d.failedPath~=agent.path
          or d.failedBlocker~=agent._primaryBlockerId)
        and (not agent._rerouteBackoffUntil or (agent._simClock or 0)>=agent._rerouteBackoffUntil) then
      agent._rerouteRequest=true;d.requests=d.requests+1
      agent._rerouteReason=why
      agent._rerouteBlocker=agent._primaryBlockerId or -2
    end
  else
    d.time=max(0,d.time-max(0,dt or 0)*3)
  end
end



return M
