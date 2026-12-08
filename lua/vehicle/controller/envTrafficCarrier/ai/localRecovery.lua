-- One worker-local owner for obstruction, prediction, junction and no-motion escape.
-- Receding-horizon chassis footprints; no reserved passing corridor or terminal failure.
local M={}
local trafficRecorder=require("controller/envTrafficCarrier/diagnostics/trafficRecorder")
local tempo=require('controller/envTrafficCarrier/ai/decisionTempo')
local abs,min,max,sqrt,sin,cos,tan=math.abs,math.min,math.max,math.sqrt,math.sin,math.cos,math.tan
local STEP=0.25
local HORIZON=4.0
local REPLAN=0.20
local STEERS=9
local function clamp(v,lo,hi) return max(lo,min(hi,v)) end

-- Signed separating distance on the four OBB axes. Negative means overlap.
-- Rectangles include asymmetric front/rear extents about the real origin.
local function separation(x,y,fx,fy,halfLength,halfWidth,o,t)
  local dx,dy=o.x+o.vx*t-x,o.y+o.vy*t-y
  local dot=fx*o.fx+fy*o.fy
  local cross=fx*o.fy-fy*o.fx
  local d,c=abs(dot),abs(cross)
  return max(abs(dx*fx+dy*fy)-halfLength-o.length*d-o.width*c,
    abs(dx*fy-dy*fx)-halfWidth-o.length*c-o.width*d,
    abs(dx*o.fx+dy*o.fy)-o.length-halfLength*d-halfWidth*c,
    abs(dx*o.fy-dy*o.fx)-o.width-halfLength*c-halfWidth*d)
end

local function collect(r,car,nearby,fx,fy)
  local s=car.state
  local x,y,z=s.pos.x,s.pos.y,s.pos.z
  local n=0
  local rows=r.neighbors
  local length=(car.frontExtent+car.rearExtent)*0.5
  local offset=(car.frontExtent-car.rearExtent)*0.5
  local width=car.halfWidth
  local blocker
  for i=1,#nearby do
    local other=nearby[i]
    local b=other.state
    local dx,dy=b.pos.x-x,b.pos.y-y
    local reach=HORIZON+max(car.frontExtent,car.rearExtent)+max(other.frontExtent,other.rearExtent)
    local vx,vy=b.moveSpeed.x*50,b.moveSpeed.y*50
    reach=reach+2*sqrt(vx*vx+vy*vy)+other.halfWidth+width
    if dx*dx+dy*dy<reach*reach and abs(b.pos.z-z)<car.halfHeight+other.halfHeight+0.35 then
      local len=sqrt(b.forward.x*b.forward.x+b.forward.y*b.forward.y)
      if len>0.1 then
        n=n+1
        local o=rows[n]
        if not o then o={};rows[n]=o end
        o.id=other.id;o.fx=b.forward.x/len;o.fy=b.forward.y/len
        local off=(other.frontExtent-other.rearExtent)*0.5
        o.x=b.pos.x+o.fx*off;o.y=b.pos.y+o.fy*off
        o.length=(other.frontExtent+other.rearExtent)*0.5;o.width=other.halfWidth
        o.vx,o.vy=vx,vy
        -- A player/native proxy is never an authorized contact target.
        o.protected=other.isPlayerProxy or other._junctionManual or other.id<0
        o.initial=separation(x+fx*offset,y+fy*offset,fx,fy,length,width,o,0)
        if o.id==r.blocker then blocker=o end
      end
    end
  end
  r.count=n
  return blocker
end

-- Existing GE-produced static contact planes are authoritative near a wall.
-- Do not keep steering a known chassis contact deeper into the wall.
local function wallClear(s,x,y,fx,fy)
  local manifold=s.chassisManifold
  if not manifold then return true end
  for i=1,#manifold.points do
    local c=manifold.points[i]
    if abs(c.nz)<0.65 then
      local oldX=s.pos.x+s.right.x*c.lx+s.forward.x*c.ly+s.up.x*c.lz
      local oldY=s.pos.y+s.right.y*c.lx+s.forward.y*c.ly+s.up.y*c.lz
      local oldZ=s.pos.z+s.right.z*c.lx+s.forward.z*c.ly+s.up.z*c.lz
      local depth=c.plane-(oldX*c.nx+oldY*c.ny+oldZ*c.nz)
      local newX=x+fy*c.lx+fx*c.ly+s.up.x*c.lz
      local newY=y-fx*c.lx+fy*c.ly+s.up.y*c.lz
      if depth>=-0.18 and (newX-oldX)*c.nx+(newY-oldY)*c.ny < -max(0.025,-depth) then return false end
    end
  end
  return true
end

-- Test short reachable arcs, including rear swing, all nearby footprints and
-- short moving-body forecasts. A pre-existing overlap may only be reduced.
-- The safety margin is a speed/score preference, not a fixed passing width.
-- Distance outside the union of nearby authored road capsules. The graph
-- radii approximate pavement, so this is a cost, never a collision veto.
local function roadExcess(r,x,y,fx,fy,car)
  local road=r.road
  local excess=0
  for front=1,2 do
    local d=front==1 and car.frontExtent or -car.rearExtent
    for side=-1,1,2 do
      local px=x+fx*d-fy*car.halfWidth*side
      local py=y+fy*d+fx*car.halfWidth*side
      local nearest=math.huge
      for i=r.roadFirst,r.roadLast do
        local p=road[i]
        if p then
          local dx,dy=px-p.x,py-p.y
          local t=clamp(dx*p.tx+dy*p.ty,0,p.length)
          dx,dy=dx-p.tx*t,dy-p.ty*t
          local radius=p.radius+p.radiusRate*t
          local d2=dx*dx+dy*dy
          if d2<=radius*radius then nearest=0;break end
          nearest=min(nearest,sqrt(d2)-radius)
        end
      end
      excess=max(excess,nearest)
    end
  end
  return excess
end

local function evaluate(r,car,fx,fy,steer,direction,tx,ty,blocker,margin,contact,laneX,laneY,laneBlocked,crossing,trace)
  local s=car.state
  local length=(car.frontExtent+car.rearExtent)*0.5
  local off=(car.frontExtent-car.rearExtent)*0.5
  local width=car.halfWidth
  local profile=car.drivingProfile
  local pivot,wheelbase,lock=profile.pivot,profile.wheelbase,profile.lock
  local px,py=s.pos.x+fx*pivot,s.pos.y+fy*pivot
  local x,y=s.pos.x,s.pos.y
  local raw=s.rawSteer or 0 -- initial pose may predate the first physics step
  local distance,clearance=0,10
  local endExcess,peakExcess=r.startExcess,r.startExcess
  local endFx,endFy=fx,fy
  local startAlong=blocker and ((blocker.x-x)*tx+(blocker.y-y)*ty) or 0
  local startSide=blocker and ((x-blocker.x)*(-ty)+(y-blocker.y)*tx) or 0
  local bestSide=startSide
  local probeX,probeY,probeFx,probeFy=x,y,fx,fy
  for j=1,HORIZON/STEP do
    -- The solver slews raw steer then squares it. Model that transition over
    -- the first samples, rather than assuming instantaneous full steering lock.
    raw=raw+(steer-raw)*0.72
    local angle=lock*raw*abs(raw)
    local delta=tan(angle)*direction*STEP/wheelbase
    local c,d=cos(delta),sin(delta)
    local nfx,nfy=fx*c-fy*d,fx*d+fy*c
    local nx,ny=fx+nfx,fy+nfy
    local norm=sqrt(nx*nx+ny*ny)
    local nextPx,nextPy=px+nx/norm*direction*STEP,py+ny/norm*direction*STEP
    local ex,ey=nextPx-nfx*pivot,nextPy-nfy*pivot
    local cx,cy=ex+nfx*off,ey+nfy*off
    local stepClear=10
    local valid=wallClear(s,ex,ey,nfx,nfy)
    if trace and not valid then trace[19],trace[21]="contact_plane",j end
    if valid then
      for i=1,r.count do
        local o=r.neighbors[i]
        local t=min(2,j*STEP/1.15)
        local gap=separation(cx,cy,nfx,nfy,length,width,o,t)
        -- Check both current and forecast positions. A moving car must not
        -- make a narrow slot appear available merely by leaving it later.
        if o.vx~=0 or o.vy~=0 then gap=min(gap,separation(cx,cy,nfx,nfy,length,width,o,0)) end
        local floor=min(o.initial,0.025)-0.008
        if o.protected then floor=min(o.initial,0.12)
        elseif contact and o==blocker then floor=min(o.initial,-0.06) end
        if gap<floor then
          if trace then trace[19],trace[20],trace[21],trace[22]="vehicle_footprint",o.id,j,gap end
          valid=false;break
        end
        stepClear=min(stepClear,gap)
      end
    end
    if not valid then break end
    px,py=nextPx,nextPy;fx,fy=nfx,nfy;x,y=ex,ey
    endFx,endFy=fx,fy
    distance=j*STEP;clearance=min(clearance,stepClear)
    if r.road then
      endExcess=roadExcess(r,x,y,fx,fy,car)
      peakExcess=max(peakExcess,endExcess)
    end
    if distance<=1.25 then probeX,probeY,probeFx,probeFy=x,y,fx,fy end
    if blocker then bestSide=(x-blocker.x)*(-ty)+(y-blocker.y)*tx end
  end
  if trace then
    trace[9],trace[10],trace[11],trace[12],trace[13],trace[14]=distance,clearance,probeX,probeY,probeFx,probeFy
    trace[29],trace[30],trace[31],trace[32]=x,y,endFx,endFy
  end
  if distance==0 then return nil end
  -- Useful progress includes gaining angle or lateral separation, not only
  -- route arclength. No global passing waypoint is ever created.
  local dx,dy=x-s.pos.x,y-s.pos.y
  local along=dx*tx+dy*ty
  local heading=endFx*tx+endFy*ty
  local lateral=dx*(-ty)+dy*tx
  local side=bestSide>0 and 1 or -1
  local opening,overshoot=0,0
  if laneBlocked and not crossing then
    local dot=abs(tx*blocker.fx+ty*blocker.fy)
    local cross=abs(tx*blocker.fy-ty*blocker.fx)
    local needed=blocker.length*cross+blocker.width*dot+length*abs(endFx*ty-endFy*tx)+width*abs(heading)+margin
    opening=min(abs(bestSide),needed)-min(abs(startSide),needed)
    overshoot=max(0,abs(bestSide)-needed)-max(0,abs(startSide)-needed)
  end
  local score=distance*1.25+along*0.95+heading*2.1
    +min(clearance,margin)*1.8+opening*(startAlong> -car.rearExtent and 2.3 or 0)-overshoot*1.6
  if direction<0 then
    -- Reverse with useful heading/lateral gain; not a fixed straight backout.
    score=distance*0.65+heading*1.25+opening*1.9-overshoot*1.1
  end
  -- Lane centre is a preference, not an admission boundary. Only reward
  -- lateral opening when the selected body actually occupies our travel lane.
  local startLane=(s.pos.x-laneX)*(-ty)+(s.pos.y-laneY)*tx
  local endLane=(x-laneX)*(-ty)+(y-laneY)*tx
  local laneDrift=abs(endLane)-abs(startLane)
  local roadDrift=endExcess-r.startExcess
  local roadPeak=peakExcess-r.startExcess
  score=score-laneDrift*(crossing and 4.5 or direction<0 and 0.65 or laneBlocked and 0.85 or 3.0)
    -roadDrift*(crossing and 4.0 or 0.6)-roadPeak*(crossing and 3.0 or 0.4)
  -- Moving transverse traffic is clearing the route, not a parked object
  -- to pass. Value aligned travel rather than a long sideways escape.
  if crossing then
    score=score+along*(direction>0 and 0.75 or 0.15)-distance*0.65
      -max(0,1-heading)*4.0
  end
  if trace then trace[33],trace[34]=roadDrift,roadPeak end
  if r.side and side~=r.side and laneBlocked and not crossing and abs(startSide)<car.halfWidth+blocker.width+0.5 then score=score-0.55 end
  if r.direction==direction then score=score+0.18-abs(steer-r.steer)*0.14 end
  if trace then trace[15],trace[16],trace[17],trace[18],trace[26],trace[27],trace[28]=side,opening,lateral,laneDrift,along,heading,overshoot end
  if contact and opening<0.08 and abs(lateral)<0.08 then
    if trace then trace[19]="contact_no_opening" end
    return nil
  end
  if laneBlocked and side<0 then score=score+0.015 end -- prefer right for otherwise equal bypasses
  return score,distance,clearance,probeX,probeY,probeFx,probeFy,side,opening,lateral,laneDrift
end

local function passed(o,car,s,fx,fy,routeFx,routeFy)
    if not o then return true end
    local dot=abs(routeFx*o.fx+routeFy*o.fy)
    local cross=abs(routeFx*o.fy-routeFy*o.fx)
    local egoDot=abs(routeFx*fx+routeFy*fy)
    local egoCross=abs(routeFx*fy-routeFy*fx)
    return (s.pos.x-o.x)*routeFx+(s.pos.y-o.y)*routeFy >
      o.length*dot+o.width*cross+max(car.frontExtent,car.rearExtent)*egoDot+car.halfWidth*egoCross
end

local function choose(r,car,nearby,routeFx,routeFy,laneX,laneY,normalSteer,newBlocker,capture,agent,allowed,reverseOnly)
  local s=car.state
  local norm=sqrt(s.forward.x*s.forward.x+s.forward.y*s.forward.y)
  if norm<0.1 then
    if capture then trafficRecorder.plan({routeFx,routeFy,laneX,laneY,normalSteer,r.blocker or false,false,false,false,r.direction,r.steer,r.side or false,{},{},{},false,false,'invalid_planar_heading',false,0}) end
    return nil -- rolled/vertical chassis has no planar steering model
  end
  local fx,fy=s.forward.x/norm,s.forward.y/norm
  local blocker=collect(r,car,nearby,fx,fy)
  -- The selected obstacle is cleared when the actual projected footprints
  -- are longitudinally separate, not at a magic passing waypoint.
  local cleared=passed(blocker,car,s,fx,fy,routeFx,routeFy)
  if cleared and newBlocker and newBlocker~=r.blocker then
    for i=1,r.count do
      local o=r.neighbors[i]
      if o.id==newBlocker and not passed(o,car,s,fx,fy,routeFx,routeFy) then
        blocker=o;r.blocker=o.id;r.side=nil;cleared=false;break
      end
    end
  end
  if cleared then blocker=nil;r.blocker=nil;r.side=nil end
  local function blocksLane(o)
    local side=(o.x-laneX)*(-routeFy)+(o.y-laneY)*routeFx
    local width=o.length*abs(routeFx*o.fy-routeFy*o.fx)
      +o.width*abs(routeFx*o.fx+routeFy*o.fy)
    return abs(side)<width+car.halfWidth+0.025
  end
  local laneBlocked=blocker and blocksLane(blocker) or false
  -- Do not keep steering around an old body which has left our lane while
  -- a newly controlling body actually occupies it.
  if not laneBlocked and newBlocker and newBlocker~=r.blocker then
    for i=1,r.count do
      local o=r.neighbors[i]
      if o.id==newBlocker and blocksLane(o) and not passed(o,car,s,fx,fy,routeFx,routeFy)
          and (abs(o.vx*routeFy-o.vy*routeFx)>0.65 or abs(o.fx*routeFx+o.fy*routeFy)>0.85) then
        blocker=o;r.blocker=o.id;r.side=nil;laneBlocked=true;break
      end
    end
  end
  local crossing=laneBlocked and abs(routeFx*blocker.fx+routeFy*blocker.fy)<0.85
    and abs(blocker.vx*routeFy-blocker.vy*routeFx)>0.65
  if not laneBlocked or crossing then r.side=nil end
  r.road=nil;r.startExcess=0
  if agent.routeIsRoad then
    local road=agent.path._recoveryRoad
    local first,last=max(1,agent.pathIndex-3),min(#agent.path-1,agent.pathIndex+2)
    -- Only prepared, nondegenerate road segments in the local route window.
    for i=first,last do
      if road[i] then r.road=road;break end
    end
    r.roadFirst,r.roadLast=first,last
    if r.road then r.startExcess=roadExcess(r,s.pos.x,s.pos.y,fx,fy,car) end
  end
  r.worldProbe='no_vehicle_clear_arc'
  local margin=max(0.04,0.35-r.activeTime*0.055)
  local best,bestScore,shortForward
  local candidates=r.candidates
  local canContact=blocker and not blocker.protected and blocker.vx*blocker.vx+blocker.vy*blocker.vy<0.4*0.4 and r.activeTime>=6
  local trace,tests
  if capture then
    local others,planes={},{}
    for i=1,r.count do local o=r.neighbors[i];others[i]={o.id,o.x,o.y,o.fx,o.fy,o.vx,o.vy,o.length,o.width,o.initial,o.protected==true} end
    local manifold=s.chassisManifold
    if manifold then for i=1,#manifold.points do local p=manifold.points[i];planes[i]={p.lx,p.ly,p.lz,p.nx,p.ny,p.nz,p.plane} end end
    tests={}
    trace={routeFx,routeFy,laneX,laneY,normalSteer,r.blocker or false,laneBlocked,margin,not not canContact,r.direction,r.steer,r.side or false,others,planes,tests,false,false,'no_reachable_local_arc',not not crossing,r.startExcess}
    trafficRecorder.plan(trace)
  end
  -- The ordinary collision controller already owns braking. A moving
  -- transverse body predicted to clear shortly does not justify escaping
  -- into another carriageway when we are aligned and separated from it.
  if crossing and blocker.id==newBlocker and allowed<1.1 and blocker.initial>0.15
      and fx*routeFx+fy*routeFy>0.94
      and abs((s.pos.x-laneX)*(-routeFy)+(s.pos.y-laneY)*routeFx)<car.halfWidth*0.75 then
    local side=(blocker.x-laneX)*(-routeFy)+(blocker.y-laneY)*routeFx
    local vel=blocker.vx*(-routeFy)+blocker.vy*routeFx
    local width=blocker.length*abs(routeFx*blocker.fy-routeFy*blocker.fx)
      +blocker.width*abs(routeFx*blocker.fx+routeFy*blocker.fy)+car.halfWidth
    if abs(side+vel*2.5)>width+0.15 then
      if trace then trace[18]='crossing_clearance_handoff' end
      return nil,nil,laneBlocked,false,true
    end
  end
  -- A checked short forward arc is an option, not a commitment. Compare it
  -- with the best reverse when forward travel is too short to make useful
  -- progress; keep the short arc if backing offers no meaningful advantage.
  local reverseProgress=r.reverseX and (s.pos.x-r.reverseX)^2+(s.pos.y-r.reverseY)^2
  local completingReverse=r.direction==-1 and reverseProgress
  local forwardMinimum=completingReverse and min(HORIZON,max(3.0,sqrt(reverseProgress)+1.25)) or (crossing and 0.75 or 1.25)
  for phase=reverseOnly and 2 or 1,not reverseOnly and canContact and 3 or 2 do
    local direction=phase==2 and -1 or 1
    local contact=phase==3
    local count=0
    for i=1,STEERS+1 do
      local steer=i<=STEERS and (i-5)*0.25 or normalSteer
      local normal=i==STEERS+1
      local index=normal and math.floor(normalSteer*4+5.5) or i
      if normal and abs(normalSteer-(index-5)*0.25)>1e-6 then index=i end
      local key=(phase-1)*(STEERS+1)+index
      local row
      if tests then
        row={phase,key,steer,direction,normal,contact,'not_tested'}
        for n=8,34 do row[n]=false end
        tests[#tests+1]=row
      end
      if (normal or abs(steer-normalSteer)>1e-6) and (r.failed[key] or 0)<=r.activeTime then
        local score,distance,gap,x,y,efx,efy,side,opening,lateral,laneDrift=evaluate(r,car,fx,fy,steer,direction,routeFx,routeFy,blocker,margin,contact,laneX,laneY,laneBlocked,crossing,row)
        if row then row[7],row[8]=score and 'evaluated' or 'rejected',score or false end
        if score then
          -- A straight creep towards a dead end is not a useful departure
          -- after a reverse: require some new turning room, or room to advance.
          local useful=direction<0 or distance>=0.75 or opening>0.06 or abs(lateral)>0.06
          if useful then
            count=count+1
            local c=candidates[count]
            if not c then c={};candidates[count]=c end
            c.score,c.distance,c.gap,c.x,c.y,c.fx,c.fy,c.side,c.steer,c.key=score,distance,gap,x,y,efx,efy,side,steer,key
            -- If ordinary steering has a full checked opening and is not
            -- departing the lane, there is no reason to seek a bypass.
            c.rejoins=phase==1 and normal and distance>=HORIZON and laneDrift<=0.25
            if c.rejoins then c.score=c.score+20 end
            if row then row[7],row[8]="eligible",c.score end
            c.traceIndex=tests and #tests or nil
          elseif row then row[7]="no_useful_progress" end
        end
      elseif row then row[7]=(r.failed[key] or 0)>r.activeTime and "cooldown" or "duplicate_normal" end
    end
    -- Validate the best few trajectories against the native static world
    -- when that worker API is actually available. No full-fleet ray scan.
    for attempt=1,min(4,count) do
      best=nil;bestScore=-math.huge
      for i=1,count do local c=candidates[i];if c.score>bestScore then best,bestScore=c,c.score end end
      if best then
        local probes=tests and {}
        local clear,source=car.recoveryWorldClear(car,best.x,best.y,best.fx,best.fy,probes)
        r.worldProbe=source
        if tests then
          local row=tests[best.traceIndex]
          row[23],row[24],row[25]=clear,source,probes
          row[7]=clear and 'selected' or 'static_rejected'
        end
        if clear then
          if phase==1 and best.distance<forwardMinimum and not best.rejoins then
            shortForward=r.shortForward
            if not shortForward then shortForward={};r.shortForward=shortForward end
            shortForward.score,shortForward.distance,shortForward.gap=best.score,best.distance,best.gap
            shortForward.x,shortForward.y,shortForward.fx,shortForward.fy=best.x,best.y,best.fx,best.fy
            shortForward.side,shortForward.steer,shortForward.key=best.side,best.steer,best.key
            shortForward.rejoins,shortForward.traceIndex=best.rejoins,best.traceIndex
            if tests then tests[best.traceIndex][7]='short_forward_option' end
            break
          end
          if phase==2 and shortForward and best.distance<(completingReverse and 0.5 or max(1.25,shortForward.distance+0.75)) then
            if tests then tests[best.traceIndex][7]='reverse_no_advantage' end
            break
          end
          if tests then trace[16],trace[17],trace[18]=best.key,direction,'selected' end
          return direction,best,laneBlocked,contact
        end
      end
      if best then best.score=-math.huge end
    end
    if phase==2 and shortForward then
      if tests then
        tests[shortForward.traceIndex][7]='selected'
        trace[16],trace[17],trace[18]=shortForward.key,1,'selected'
      end
      return 1,shortForward,laneBlocked,false
    end
  end
  return nil,nil,laneBlocked,false
end

function M.clear(agent) agent._recovery=nil end

-- Work only on the existing nearby array and live worker-owned agents.
local function peer(nearby,id)
  if id then for i=1,#nearby do if nearby[i].id==id then return nearby[i] end end end
end
local function liveAI(o)
  return o and not (o.disabled or o.parkedStatus or o._junctionManual or o.isPlayerProxy) and o._junctionAgent
end
local function speedSq(o)
  local v=o.state.moveSpeed
  return (v.x*v.x+v.y*v.y)*2500
end
local function close(a,b)
  local p,q=a.state.pos,b.state.pos
  local reach=max(a.frontExtent,a.rearExtent)+max(b.frontExtent,b.rearExtent)+6
  return (p.x-q.x)^2+(p.y-q.y)^2<reach*reach and abs(p.z-q.z)<a.halfHeight+b.halfHeight+0.35
end
-- A bounded dependency walk follows only nearby, slow, physically conflicting
-- vehicles. A remote junction ETA is not a physical deadlock.
local function cycle(car,nearby,blocker)
  local prev,o=car,blocker
  local physical=false
  for _=1,8 do
    local a=liveAI(o)
    if not a or not close(prev,o) or speedSq(o)>1.21 or (a._normalAllowed or math.huge)>=1.1 then return false end
    physical=physical or a._normalReason=="stationary_obstacle" or a._normalReason=="collision_prediction" or a._normalReason=="following"
      or (a._normalReason=='junction_conflict' and a._junctionState=='yield_crossing_storage')
    if a._normalBlockerId==car.id then return close(o,car),physical end
    prev,o=o,peer(nearby,a._normalBlockerId)
  end
  return false
end
-- Follow the connected local blocker relationships in both directions.
-- Multiple incoming edges can point to the same stopped vehicle. A directed
-- walk alone misses competing owners on those branches. Scratch is reused
-- in this serial worker; this runs only for blocked/recovering vehicles.
local component,seen,depth={},{},{}
local byId,head,edgeTo,edgeNext,peers={},{},{},{},{}
local function addEdge(a,b,n)
  n=n+1;edgeTo[n],edgeNext[n],head[a]=b,head[a],n
  return n
end
local function connect(a,id,n)
  local b=byId[id]
  if b and b~=a and close(a,b) then
    n=addEdge(a.id,id,n)
    n=addEdge(id,a.id,n)
  end
  return n
end
local function cooperativeElection(car,nearby)
  -- Index the existing near array once. Each live agent contributes at most
  -- two edges; walking a component never rescans the whole neighbor list.
  local count,edges=1,0
  peers[1],byId[car.id]=car,car
  for j=1,#nearby do
    local b=nearby[j]
    if liveAI(b) then count=count+1;peers[count],byId[b.id]=b,b end
  end
  for j=1,count do
    local a=peers[j];local agent=a._junctionAgent
    edges=connect(a,agent._normalBlockerId,edges)
    local r=agent._recovery
    if r and r.active and r.blocker~=agent._normalBlockerId then edges=connect(a,r.blocker,edges) end
  end
  local n,i=1,1
  component[1],seen[car.id],depth[1]=car.id,true,0
  local owner,bid,bidScore
  local contenders=0
  while i<=n do
    local id=component[i]
    local r=byId[id]._junctionAgent._recovery
    if r and r.active then
      contenders=contenders+1
      if r.direction~=0 and (not owner or id<owner) then owner=id end
      if r.offerScore and (not bidScore or r.offerScore>bidScore or r.offerScore==bidScore and id<bid) then bid,bidScore=id,r.offerScore end
    end
    if depth[i]<8 then
      local e=head[id]
      while e and n<32 do
        local b=edgeTo[e]
        if not seen[b] then n=n+1;component[n],seen[b],depth[n]=b,true,depth[i]+1 end
        e=edgeNext[e]
      end
    end
    i=i+1
  end
  for j=1,n do seen[component[j]]=nil end
  for j=1,count do local id=peers[j].id;byId[id],head[id],peers[j]=nil,nil,nil end
  return owner~=car.id and owner or nil,contenders,bid
end
local function patient(car,o,dir,reason,deadlock)
  if not o or o.disabled or o.parkedStatus or deadlock then return false end
  local s,b=car.state,o.state
  local dx,dy=b.pos.x-s.pos.x,b.pos.y-s.pos.y
  local ahead=dx*dir.x+dy*dir.y
  local side=dx*(-dir.y)+dy*dir.x
  local dot=b.forward.x*dir.x+b.forward.y*dir.y
  local aligned=s.forward.x*dir.x+s.forward.y*dir.y>0.83
  local a=liveAI(o)
  local r=a and a._recovery
  local stranded=a and (a._routeEndHold or (r and r.active and (r.failedSeconds>=5 or r.netStall>=6)))
  -- True following includes the player. A stopped aligned leader need not
  -- be moving; queues must not all become independent bypass attempts.
  if aligned and ahead>0.6 and ahead<23 and abs(b.pos.z-s.pos.z)<2.5
      and abs(side)<car.halfWidth+o.halfWidth+0.35 and dot>0.78 and not stranded then return true end
  if reason=='following' and aligned and not stranded then return true end
  -- Slow turning/crossing traffic is clearing the route. Require actual
  -- velocity, not merely a planned route or a stale junction commitment.
  local vx,vy=b.moveSpeed.x*50,b.moveSpeed.y*50
  local along=vx*dir.x+vy*dir.y
  local across=vx*(-dir.y)+vy*dir.x
  local away=dx*vx+dy*vy
  if aligned and ahead>-o.rearExtent and dot>-0.65 and not stranded
      and (vx*vx+vy*vy)>=0.18^2 and (along>0.18 or (abs(across)>0.18 and (side*across>0 or away>0))) then return true end
  -- A stationary crossing car with its own live blocker is a queue until
  -- that root clears or the bounded dependency walk detects a cycle.
  if a and not stranded and a._normalBlockerId and (a._normalAllowed or math.huge)<1.1
      and aligned and dot>-0.65 and ahead>0 and close(car,o) then return true end
  return false
end

-- Return a signed movement intent only once recovery owns control. Ordinary
-- following/signal/endpoint braking is not a recovery failure. Nothing scans
-- or allocates during ordinary unobstructed driving.
function M.waitRemaining(r)
  return r and not r.active and max(0,max(3,tempo.seconds(r.delay))-r.wait) or 0
end

local function observe(s,blockerId,noMotion)
  return {active=false,wait=0,delay=noMotion and 3 or 3.5,activeTime=0,planIn=0,direction=0,steer=0,speed=0,
    progressTime=0,anchorX=s.pos.x,anchorY=s.pos.y,blocker=blockerId,clearTime=0,
    failedSeconds=0,reason='observing',netX=s.pos.x,netY=s.pos.y,netTime=0,netStall=0}
end

function M.update(agent,car,nearby,dir,normalSteer,allowed,reason,blockerId,signalHold,endpointHold,dt,normalDrive)
  local s=car.state
  local v=s.moveSpeed
  local speed=sqrt(v.x*v.x+v.y*v.y)*50
  local r=agent._recovery
  agent._normalAllowed,agent._normalBlockerId,agent._normalReason=allowed,blockerId,reason
  if agent._diagCapture then agent._diagAdmission=nil end
  if signalHold or endpointHold then
    M.clear(agent);return nil
  end
  if r and r.active then r.activeTime=r.activeTime+dt end
  local slow=speed<0.85
  local blocked=allowed<1.1 and reason~='clear' and reason~='traffic_signal'
  local noMotion=allowed>=1.1 and speed<0.32 and normalDrive>0.20
  local held=agent._junctionCapMps and agent._junctionCapMps<1.1 and not agent._junctionCommit
  local owner,contenders,deadlock,physical
  if (r or slow and (blocked or noMotion) or held) then
    local o=peer(nearby,blockerId)
    if blocked then deadlock,physical=cycle(car,nearby,o) end
    local physicalCycle=deadlock and (physical or (agent._predictionOtherCap or math.huge)<1.1)
    -- Never move forward through a legitimate junction hold. A physically
    -- trapped pre-entry participant may only back out, not claim priority.
    -- Let the existing six-second route request try lane adoption first.
    -- A storage-only cycle can then enter the existing reverse-only planner
    -- once navigation has rejected the local/road alternative.
    local storageCycle=physicalCycle and agent._junctionState=='yield_crossing_storage'
    if held and (not physicalCycle or (storageCycle and (agent._rerouteRequest or agent._rerouteOutcome~='failed'))) then
      if o and speedSq(o)>0.18^2 then agent._queueFollowId=blockerId end
      if agent._diagCapture then agent._diagAdmission="junction_entry_wait" end
      M.clear(agent);return nil
    end
    local patientWait=blocked and patient(car,o,dir,reason,deadlock)
    if patientWait and not r then
      agent._queueFollowId=o.id;if agent._diagCapture then agent._diagAdmission="patient_follow_or_clearance" end;return nil
    end
    owner,contenders=cooperativeElection(car,nearby)
    if owner and (blocked or r and r.active) then
      agent._queueFollowId=owner
      if agent._diagCapture then agent._diagAdmission="cooperative_wait" end
      if r and r.active then
        r.direction,r.speed,r.steer=0,0,0;r.key=nil;r.planIn=0;r.offerScore=nil;r.offerAt=nil
        r.progressTime=0;r.netTime=0;r.clearTime=0
        r.anchorX,r.anchorY=s.pos.x,s.pos.y;r.netX,r.netY=s.pos.x,s.pos.y
        r.reason='cooperative_wait';return r
      end
      -- Retain the wait already earned while the owner tries its escape.
      -- Start immediately after a failed owner releases, rather than waiting
      -- another admission interval and letting the same car reacquire.
      if not r then
        r=observe(s,blockerId,noMotion)
        agent._recovery=r
      end
      r.wait=3.5;r.blocker=blockerId;r.reason="cooperative_wait";return nil
    end
    if patientWait and not (r and r.active and liveAI(o) and (r.direction~=0 or contenders>1)) then
      agent._queueFollowId=o.id;if agent._diagCapture then agent._diagAdmission="patient_follow_or_clearance" end;M.clear(agent);return nil
    end
  end
  if not r then
    if not slow or not (blocked or noMotion) then return nil end
    r=observe(s,blockerId,noMotion)
    agent._recovery=r
  end
  if not r.active then
    if not slow or not (blocked or noMotion) then M.clear(agent);return nil end
    if r.blocker~=blockerId then r.blocker=blockerId;r.wait=0 end
    local dx,dy=s.pos.x-r.anchorX,s.pos.y-r.anchorY
    if dx*dx+dy*dy>0.65*0.65 then r.wait=0;r.anchorX,r.anchorY=s.pos.x,s.pos.y end
    r.wait=r.wait+dt
    r.delay=noMotion and 3 or 3.5
    if M.waitRemaining(r)>0 then return nil end
    if agent._diagCapture then agent._diagAdmission="persistent_obstruction" end
    r.active=true;r.activeTime=dt;r.planIn=0;r.anchorX,r.anchorY=s.pos.x,s.pos.y
    r.netX,r.netY,r.netTime=s.pos.x,s.pos.y,0
    r.failed={};r.neighbors={};r.candidates={}
  end
  r.netTime=r.netTime+dt
  if r.netTime>=6 then
    local nx,ny=s.pos.x-r.netX,s.pos.y-r.netY
    if nx*nx+ny*ny<0.75*0.75 then
      r.netStall=r.netStall+r.netTime
      if r.key then
        r.failed[r.key]=r.activeTime+4;r.planIn=0
        r.lastFailure='repeated_no_net_progress'
        r.yieldUntil=r.activeTime+1.0
      end
    else r.netStall=0 end
    r.netX,r.netY,r.netTime=s.pos.x,s.pos.y,0
  end
  if blockerId and blockerId~=r.blocker and r.direction==0 then r.blocker=blockerId;r.side=nil end
  local dx,dy=s.pos.x-r.anchorX,s.pos.y-r.anchorY
  if dx*dx+dy*dy>=0.35*0.35 then
    r.anchorX,r.anchorY=s.pos.x,s.pos.y;r.progressTime=0;r.failedSeconds=0
  else
    r.progressTime=r.progressTime+dt;r.failedSeconds=r.failedSeconds+dt
  end
  if r.progressTime>=2.5 and r.key then
    -- A physically ineffective control is temporarily excluded, not elected
    -- over and over. Other forward/reverse arcs remain eligible immediately.
    r.failed[r.key]=r.activeTime+4.0
    r.progressTime=0;r.planIn=0;r.key=nil
    r.lastFailure='no_physical_progress'
    r.yieldUntil=r.activeTime+1.0
  end
  if (r.yieldUntil or 0)>r.activeTime then
    r.direction,r.speed,r.steer=0,0,0;r.offerScore=nil;r.offerAt=nil;r.reason='yield_failed_maneuver';return r
  end
  if held and r.direction>0 then r.planIn=0 end
  r.planIn=r.planIn-dt
  if r.planIn<=0 then
    r.planIn=REPLAN
    local routeFx,routeFy=agent._rollingTanX,agent._rollingTanY
    -- The lane reference is the existing rolling route target, not the
    -- obstacle's centre or the transient chassis heading.
    local laneX,laneY=agent._rollingX,agent._rollingY
    local direction,best,laneBlocked,contact,handoff=choose(r,car,nearby,routeFx,routeFy,laneX,laneY,normalSteer,blockerId,agent._diagCapture,agent,allowed,held)
    if handoff then
      M.clear(agent);return nil
    end
    -- Rejoin only when the ordinary steering itself has a checked opening.
    -- No predetermined pass endpoint or route-space failure latch.
    if allowed>1.8 and direction==1 and best.rejoins and speed>0.45 and r.direction==1 then
      r.clearTime=r.clearTime+REPLAN
      if r.clearTime>=0.4 then M.clear(agent);return nil end
    else r.clearTime=0 end
    if direction then
      -- A blocked component gets a short local proposal round when nobody
      -- is executing. The best currently validated arc wins, not whichever
      -- sleeping job happened to wake first. An offer never reserves motion.
      if r.direction==0 and (deadlock or contenders and contenders>1) then
        local score=best.score
        if not r.offerAt then r.offerAt=r.activeTime end
        r.offerScore=score
        local currentOwner,_,winner=cooperativeElection(car,nearby)
        if currentOwner then
          r.offerScore=nil;r.offerAt=nil
          agent._queueFollowId=currentOwner
          if agent._diagCapture then agent._diagAdmission='cooperative_wait' end
          r.reason='cooperative_wait';r.speed,r.steer=0,0
          return r
        end
        if r.activeTime-r.offerAt<0.55 or winner~=car.id then
          if agent._diagCapture then agent._diagAdmission='cooperative_offer' end
          if winner~=car.id then agent._queueFollowId=winner end
          r.reason='cooperative_offer';r.distance,r.clearance=best.distance,best.gap
          r.speed,r.steer=0,0
          return r
        end
      end
      r.offerScore=nil;r.offerAt=nil
      if direction==-1 and r.direction~=-1 then r.reverseX,r.reverseY=s.pos.x,s.pos.y end
      r.direction,r.steer,r.key=direction,best.steer,best.key
      r.distance,r.clearance=best.distance,best.gap
      if laneBlocked then r.side=best.side end
      -- Tight gaps are usable at walking pace. A short horizon automatically
      -- slows the vehicle instead of demanding a fully open passing lane.
      local clearanceSpeed=clamp(0.65+max(0,best.gap)*3,0.65,2.5)
      r.speed=min(clearanceSpeed,sqrt(3.6*max(0.06,best.distance-0.10)),direction==1 and 2.5 or 1.5)
      if contact then r.speed=min(r.speed,0.55) end
      r.reason=contact and 'shallow_contact_arc' or best.rejoins and 'route_arc' or direction==1 and 'forward_arc' or 'reverse_arc'
    else
      r.direction,r.speed,r.steer=0,0,0;r.key=nil
      r.distance,r.clearance=0,0;r.offerScore=nil;r.offerAt=nil;r.reason='no_reachable_local_arc'
    end
  end
  if r.direction>0 and agent._junctionCapMps then r.speed=min(r.speed,agent._junctionCapMps) end
  return r
end
return M
