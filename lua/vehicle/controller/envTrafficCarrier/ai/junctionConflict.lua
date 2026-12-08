-- Worker-owned crossing admission from route geometry and live peer poses.
local M={}
local trafficRecorder=require("controller/envTrafficCarrier/diagnostics/trafficRecorder")
local decisionTempo = require("controller/envTrafficCarrier/ai/decisionTempo")
local rearFollowerGuard = require("controller/envTrafficCarrier/ai/rearFollowerGuard")
local abs,sqrt,min,max=math.abs,math.sqrt,math.min,math.max
local LOOKAHEAD=90 -- cover high-speed braking distance at the 24 m/s fleet cap
local TRACE_DISTANCE=104
local Z_LIMIT=3.2
local SIN_MIN=0.32 -- ignore parallel lanes, ordinary following owns them
local CROSS_RADIUS=16 -- paths must cross near the *identified* junction
local BRAKE=3.5
local PRIORITY_SLOT=0.80 -- total ordering by ETA slot, then vehicle ID
local STALE_COMMIT_SECONDS=2.75 -- a genuinely motionless vehicle cannot hold crossing priority forever
local COMMIT_PROGRESS=0.30
local WAIT_PRIORITY_SECONDS=5
local CLAIM_LIMIT_SECONDS=15
local CLAIM_FRESH_SECONDS=1.0
local WAIT_APPROACH=4
local clock=0
function M.setClock(now) clock=now end

function M.clearWait(agent)
  agent._junctionWaitSince=nil
  agent._junctionWaitGroup=nil
  agent._junctionClaimSince=nil
  agent._junctionClaimSeen=nil
end

local function speed(car)
  local v=car.state.moveSpeed
  return sqrt(v.x*v.x+v.y*v.y)*50
end
-- Close graph markers may describe one crossing, not independent stop lines.
local GROUP_GAP=24
local GROUP_SPAN=36
local EDGE_MARGIN=5
local EXIT_GAP=2

function M.prepare(path,drive,profile)
  local groups={}
  local arc=path._arcMeters
  local cursor=1
  for i=2,#path-1 do
    local node=path[i]
    if node.flowJunction then
      while cursor<#drive-1 and drive[cursor+1].navIndex<i-1 do cursor=cursor+1 end
      local meters,best=arc[cursor],math.huge
      for j=cursor,#drive-1 do
        local a,b=drive[j],drive[j+1]
        if a.navIndex>i+1 then break end
        local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
        local l2=dx*dx+dy*dy
        if l2>0 then
          local t=max(0,min(1,((node.pos.x-a.pos.x)*dx+(node.pos.y-a.pos.y)*dy)/l2))
          local ex,ey=node.pos.x-a.pos.x-t*dx,node.pos.y-a.pos.y-t*dy
          local d2=ex*ex+ey*ey
          if d2<best then best,meters=d2,arc[j]+t*(arc[j+1]-arc[j]) end
        end
      end
      local g=groups[#groups]
      if g then meters=max(meters,g.lastMeters) end
      local x,y=node.pos.x,node.pos.y
      if g and meters-g.lastMeters<=GROUP_GAP and meters-g.firstMeters<=GROUP_SPAN then
        g.last,g.lastMeters=i,meters
        g.minX,g.maxX=min(g.minX,x),max(g.maxX,x)
        g.minY,g.maxY=min(g.minY,y),max(g.maxY,y)
      else
        groups[#groups+1]={first=i,last=i,firstMeters=meters,lastMeters=meters,
          minX=x,maxX=x,minY=y,maxY=y}
      end
    end
  end
  local edge,storageEdge=1,1
  for _,g in ipairs(groups) do
    g.entry=max(0,g.firstMeters-EDGE_MARGIN)
    g.exit=min(arc[#arc],g.lastMeters+EDGE_MARGIN)
    while edge<#drive-1 and arc[edge+1]<g.exit do edge=edge+1 end
    local a,b=drive[edge],drive[edge+1]
    local t=(g.exit-arc[edge])/(arc[edge+1]-arc[edge])
    local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
    local len=sqrt(dx*dx+dy*dy)
    g.exitX,g.exitY=a.pos.x+dx*t,a.pos.y+dy*t
    g.exitFx,g.exitFy=dx/len,dy/len
    -- Include storage for the whole chassis beyond the final crossing.
    local finish=min(arc[#arc],g.exit+profile.frontExtent+profile.rearExtent+EXIT_GAP)
    while storageEdge<#drive-1 and arc[storageEdge+1]<g.entry do storageEdge=storageEdge+1 end
    g.storageStart=storageEdge
    g.storageEndMeters=finish
    local x0,y0,x1,y1=math.huge,math.huge,-math.huge,-math.huge
    for j=storageEdge,#drive do
      local p=drive[j].pos
      x0,y0,x1,y1=min(x0,p.x),min(y0,p.y),max(x1,p.x),max(y1,p.y)
      if arc[j]>=finish then break end
    end
    g.storageMinX,g.storageMinY,g.storageMaxX,g.storageMaxY=x0,y0,x1,y1
  end
  path._junctionGroups=groups
end

local function nearMarker(agent,car)
  if not agent or not agent.routeIsRoad then return nil end
  local path=agent.path
  local groups=path and path._junctionGroups
  if not groups then return nil end
  local progress=agent._routeMeters
  if not progress then return nil end
  local cursor=agent._junctionCursor or 1
  local g=groups[cursor]
  while g and progress>g.exit+car.rearExtent do
    cursor=cursor+1;g=groups[cursor]
  end
  agent._junctionCursor=cursor
  if g and g.entry-progress<LOOKAHEAD and abs(path[g.first].pos.z-car.state.pos.z)<Z_LIMIT then
    return g,g.firstMeters-progress
  end
end

local function sameLaneNode(a,b)
  local p,q=a.pos,b.pos
  return (p.x-q.x)^2+(p.y-q.y)^2+(p.z-q.z)^2<=0.25^2
end

-- Same directed lane through the crossing is following, not an ETA conflict.
-- Require the shared corridor to include both current edges and the departure.
local function alignedLane(agent,car)
  local a,b=agent.path[agent.pathIndex-1],agent.path[agent.pathIndex]
  if not a or not b or not a.roadPos or not b.roadPos then return false end
  local p,f=car.state.pos,car.state.forward
  local u,v=a.roadPos,b.roadPos
  local dx,dy=v.x-u.x,v.y-u.y
  local l2=dx*dx+dy*dy
  if l2<0.01 or f.x*dx+f.y*dy<=0 then return false end
  local t=max(0,min(1,((p.x-u.x)*dx+(p.y-u.y)*dy)/l2))
  local ex,ey=p.x-u.x-t*dx,p.y-u.y-t*dy
  local r=a.radius+(b.radius-a.radius)*t
  return ex*ex+ey*ey<=r*r and abs(p.z-u.z-t*(v.z-u.z))<=Z_LIMIT
end
local function sameMovement(agent,car,g,oa,other,og)
  if not sameLaneNode(agent.path[g.first],oa.path[og.first]) or g.last-g.first~=og.last-og.first
      or (agent._recovery and agent._recovery.active) or (oa._recovery and oa._recovery.active) then return false end
  local offset=og.first-g.first
  local first=min(g.first-1,agent.pathIndex-1,oa.pathIndex-1-offset)
  local last=max(g.last+1,agent.pathIndex,oa.pathIndex-offset)
  if last-first>16 then return false end
  local p,q=agent.path,oa.path
  for i=first,last do
    local a,b=p[i],q[i+offset]
    if not a or not b or not a.roadPos or not b.roadPos or a.lane~=b.lane
        or a.laneTransition or b.laneTransition or not sameLaneNode(a,b) then return false end
    local u,v=a.roadPos,b.roadPos
    if abs(u.x-v.x)>=0.01 or abs(u.y-v.y)>=0.01 or abs(u.z-v.z)>=0.1 then return false end
  end
  return alignedLane(agent,car) and alignedLane(oa,other)
end

-- A reroute may trim the traversed prefix of a compound crossing. Match the
-- remaining ordered lane nodes and its departure, not route-local indices.
function M.routeChanged(agent,car,previousPath,previousProgress)
  local c=agent._junctionCommit
  local old=agent._junctionWaitGroup or (c and c.group)
  agent._junctionCommit=nil
  if not (old and previousPath and previousPath._junctionGroups and previousProgress) then
    M.clearWait(agent);return
  end
  local g=nearMarker(agent,car)
  if not g then M.clearWait(agent);return end
  local path=agent.path
  local i,k=old.last+1,g.last+1
  while i>=old.first-1 and k>=g.first-1 do
    if not sameLaneNode(previousPath[i],path[k]) then M.clearWait(agent);return end
    i=i-1;k=k-1
  end
  if (i>=old.first-1 and (k~=0 or previousProgress<old.firstMeters))
      or (k>=g.first-1 and (i~=0 or agent._routeMeters<g.firstMeters)) then
    M.clearWait(agent);return
  end
  if agent._junctionWaitGroup then
    agent._junctionWaitGroup=g
    -- A fresh claim is still valid for the same remaining movement. The next
    -- evaluation must recheck storage before renewing its original lease.
  end
  if c then
    c.path=path;c.groups=path._junctionGroups;c.group=g
    agent._junctionCommit=c
  end
end

-- One short forward lane polyline using reusable scratch arrays.
local function trace(agent,car,group)
  local path=agent.path
  local n=#path
  local index=min(max(agent.pathIndex or 2,2),n)
  local pts=agent._junctionTrace
  if not pts then pts={};agent._junctionTrace=pts end
  local p=car.state.pos
  local p0=pts[1] or {};pts[1]=p0
  p0.x,p0.y,p0.z,p0.d=p.x,p.y,p.z,0
  local count,dist=1,0
  for i=index,min(max(index+4,group.last+1),n) do
    local nextPos=path[i].pos
    local a=pts[count]
    local dx,dy=nextPos.x-a.x,nextPos.y-a.y
    local len=sqrt(dx*dx+dy*dy)
    if len>0.1 then
      local keep=min(len,TRACE_DISTANCE-dist)
      if keep<0.1 then break end
      count=count+1
      local b=pts[count] or {};pts[count]=b
      b.x,b.y,b.z=a.x+dx*(keep/len),a.y+dy*(keep/len),
        a.z+(nextPos.z-a.z)*(keep/len)
      b.d=dist+keep
      dist=dist+keep
      if dist>=TRACE_DISTANCE-0.1 then break end
    end
  end
  return pts,count
end

-- True segment intersection. A perpendicular road's *proximity* by itself
-- cannot create a hold, nor can another car simply being inside a circle.
local function conflictPoint(a,b,c,d)
  local rx,ry=b.x-a.x,b.y-a.y
  local sx,sy=d.x-c.x,d.y-c.y
  local rl,sl=sqrt(rx*rx+ry*ry),sqrt(sx*sx+sy*sy)
  if rl<0.1 or sl<0.1 then return nil end
  local cross=rx*sy-ry*sx
  if abs(cross)<SIN_MIN*rl*sl then return nil end
  local qx,qy=c.x-a.x,c.y-a.y
  local t=(qx*sy-qy*sx)/cross
  local u=(qx*ry-qy*rx)/cross
  if t<-0.001 or t>1.001 or u<-0.001 or u>1.001 then return nil end
  local za=a.z+(b.z-a.z)*t
  local zb=c.z+(d.z-c.z)*u
  if abs(za-zb)>Z_LIMIT then return nil end
  local x,y=a.x+rx*t,a.y+ry*t
  return x,y,a.d+rl*t,c.d+sl*u
end
local function inGroup(g,x,y)
  return x>=g.minX-CROSS_RADIUS and x<=g.maxX+CROSS_RADIUS
    and y>=g.minY-CROSS_RADIUS and y<=g.maxY+CROSS_RADIUS
end

local function activeCommit(agent,car,dt)
  local c=agent._junctionCommit
  if not c then return false end
  local g=c.group
  if c.path~=agent.path or c.groups~=agent.path._junctionGroups then
    agent._junctionCommit=nil;return false
  end
  local p=car.state.pos
  local along=(p.x-g.exitX)*g.exitFx+(p.y-g.exitY)*g.exitFy
  if agent._routeMeters>=g.exit+car.rearExtent and along>=car.rearExtent then
    agent._junctionCommit=nil;return false
  end
  -- A vehicle backing out relinquishes its admission. The route cursor is
  -- monotonic, so use the actual pose against the original entry plane.
  local entryAlong=(p.x-c.entryX)*c.entryFx+(p.y-c.entryY)*c.entryFy
  if entryAlong< -car.frontExtent-2 or
      (entryAlong< -car.frontExtent and speed(car)<0.5) then
    agent._junctionCommit=nil;return false
  end
  if dt and dt>0 then
    local moveX,moveY=p.x-c.lastX,p.y-c.lastY
    if moveX*moveX+moveY*moveY>COMMIT_PROGRESS*COMMIT_PROGRESS or speed(car)>0.85 then
      c.still=0;c.priorityStale=false;c.lastX,c.lastY=p.x,p.y
    else
      c.still=min(decisionTempo.seconds(STALE_COMMIT_SECONDS)+1,c.still+min(dt,0.25))
      if c.still>=decisionTempo.seconds(STALE_COMMIT_SECONDS) then c.priorityStale=true end
    end
  end
  return true
end

local function makeCommit(agent,car,g)
  local path=agent.path
  local drive,arc=path._drivePath,path._arcMeters
  local edge=agent._routeEdge or 1
  while edge>1 and arc[edge]>g.entry do edge=edge-1 end
  while edge<#drive-1 and arc[edge+1]<g.entry do edge=edge+1 end
  local a,b=drive[edge],drive[edge+1]
  local t=(g.entry-arc[edge])/(arc[edge+1]-arc[edge])
  local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
  local len=sqrt(dx*dx+dy*dy)
  local p,v=car.state.pos,car.state.moveSpeed
  local x,y,fx,fy=a.pos.x+dx*t,a.pos.y+dy*t,dx/len,dy/len
  if (p.x-x)*fx+(p.y-y)*fy< -car.frontExtent-0.75 or
      v.x*car.state.forward.x+v.y*car.state.forward.y<=0 then return false end
  M.clearWait(agent)
  agent._junctionCommit={path=path,groups=path._junctionGroups,group=g,
    entryX=x,entryY=y,entryFx=fx,entryFy=fy,lastX=p.x,lastY=p.y,still=0,priorityStale=false}
  return true
end

-- A stale admission flag does not grant priority, but a body still lying
-- across the actual conflict point must always be respected. Orientation and
-- extents matter; mere distance to a navigation marker does not.
local function physicallyOccupies(other,x,y)
  if not x or not y or not other.state or not other.state.forward then return false end
  local p,f=other.state.pos,other.state.forward
  local dx,dy=x-p.x,y-p.y
  local along=dx*f.x+dy*f.y
  local side=abs(dx*f.y-dy*f.x)
  return along<= (other.frontExtent or 2.2)+0.8
    and along>=-(other.rearExtent or 2.2)-0.8
    and side<=(other.halfWidth or 1.05)+0.6
end

local function diagnostic(agent,marker,dist,state,ownEta,otherEta,ignored,occupied)
  agent._junctionMarker=marker
  agent._junctionDistance=dist
  agent._junctionState=state
  agent._junctionOwnEta=ownEta
  agent._junctionOtherEta=otherEta
  agent._junctionSkipBlocked=ignored or 0
  agent._junctionOccupancyProtected=occupied or 0
end
local function hold(agent,car,dist,id)
  local room=max(0,dist-car.frontExtent-EDGE_MARGIN)
  agent._junctionStopAt=agent._routeMeters+room
  agent._junctionHoldSeen=clock
  local cap=room<0.55 and 0 or min(sqrt(2*BRAKE*room),room*0.85)
  return cap,'junction_conflict',id
end

-- Oriented body projection onto a lane segment. The exit check includes
-- stationary vehicles without a traffic route (parked, disabled, manual).
local function overlapsLane(car,other,x,y,z,tx,ty,lo,hi)
  local p,f=other.state.pos,other.state.forward
  if abs(p.z-z)>Z_LIMIT then return false end
  local dx,dy=p.x-x,p.y-y
  local along=dx*tx+dy*ty
  local lateral=dx*ty-dy*tx
  local dot=f.x*tx+f.y*ty
  local cross=f.x*ty-f.y*tx
  local half=(other.frontExtent+other.rearExtent)*0.5
  local offset=(other.frontExtent-other.rearExtent)*0.5
  local longitudinal=half*abs(dot)+other.halfWidth*abs(cross)
  local side=half*abs(cross)+other.halfWidth*abs(dot)
  along=along+offset*dot;lateral=lateral+offset*cross
  local width=car.halfWidth+0.25
  if along+longitudinal<=lo or along-longitudinal>=hi or abs(lateral)>=width+side then return end
  -- The lane axes alone can report overlap with a diagonal chassis whose
  -- corner misses the corridor. Test both chassis axes before denying entry.
  local center=along-(lo+hi)*0.5
  local length=(hi-lo)*0.5
  local fLen=sqrt(dot*dot+cross*cross)
  if fLen>0.9 then
    dot,cross=dot/fLen,cross/fLen
    if abs(center*dot+lateral*cross)>=half+length*abs(dot)+width*abs(cross)
        or abs(center*cross-lateral*dot)>=other.halfWidth+length*abs(cross)+width*abs(dot) then return end
  end
  return max(lo,along-longitudinal)
end

local function storageConflict(agent,car,other,g,otherSpeed,partial)
  local path=agent.path
  local drive,arc=path._drivePath,path._arcMeters
  -- Check the crossing and receiving lane, not the queue upstream of entry.
  if otherSpeed>2.5 then return false end
  local p=other.state.pos
  local reach=max(other.frontExtent,other.rearExtent)+other.halfWidth+car.halfWidth+0.25
  if p.x<g.storageMinX-reach or p.x>g.storageMaxX+reach or
      p.y<g.storageMinY-reach or p.y>g.storageMaxY+reach then return false end
  local finish=g.storageEndMeters
  local start=partial and agent._routeMeters or max(g.firstMeters,agent._routeMeters)
  local edge=partial and agent._routeEdge or max(g.storageStart,agent._routeEdge or 1)
  while edge<#drive-1 and arc[edge+1]<=start do edge=edge+1 end
  while edge<#drive and arc[edge]<finish do
    local a,b=drive[edge],drive[edge+1]
    local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
    local len=arc[edge+1]-arc[edge]
    local hit=overlapsLane(car,other,a.pos.x,a.pos.y,a.pos.z,dx/len,dy/len,
        max(0,start-arc[edge]),min(len,finish-arc[edge]))
    if hit then return arc[edge]+hit end
    edge=edge+1
  end
  return false
end

-- Travel estimates deliberately differ: ego must accelerate from its actual
-- speed and negotiate the turn; a moving foe can arrive sooner than expected.
local function travelTime(distance,v,limit,accel)
  if distance<=0 then return 0 end
  if v>=limit then return distance/limit end
  local ramp=(limit*limit-v*v)/(2*accel)
  if distance<=ramp then return (sqrt(v*v+2*accel*distance)-v)/accel end
  return (limit-v)/accel+(distance-ramp)/limit
end

-- A claim is only published after the entire storage scan succeeds. Its age
-- is worker simulation time, not render time or a per-physics-step counter.
local function waitEligible(agent)
  return not (agent.signalControl and agent.signalControl.action~=0)
    and not (agent._recovery and agent._recovery.active)
    and not agent._routeEndHold and agent.lastLimiterKind~='following'
    and agent.lastLimiterKind~='stationary_obstacle'
    and agent.lastLimiterKind~='collision_prediction'
end
local function claim(agent,g)
  if agent._junctionWaitGroup==g and agent._junctionClaimSince
      and clock-agent._junctionClaimSeen<=CLAIM_FRESH_SECONDS
      and clock-agent._junctionClaimSince<CLAIM_LIMIT_SECONDS
      and waitEligible(agent) then return agent._junctionWaitSince end
end
local function ahead(a,id,b,otherId)
  return a and (not b or a<b or (a==b and id<otherId))
end
local function canStop(v,room)
  return room>=0 and (v<=0.5 or room>=v*v/(2*BRAKE)+v*0.55)
end
local function noteWait(agent,g,entryDistance,mySpeed,held,storageClear)
  if not agent._junctionWaitSince and (not held or mySpeed>1.25) then return end
  if not waitEligible(agent) or entryDistance>WAIT_APPROACH then
    M.clearWait(agent);return
  end
  if held and mySpeed<=1.25 and not agent._junctionWaitSince then
    agent._junctionWaitGroup=g;agent._junctionWaitSince=clock
  end
  if not agent._junctionWaitSince then return end
  if agent._junctionClaimSince and clock-agent._junctionClaimSince>=CLAIM_LIMIT_SECONDS then
    -- A claimant that cannot advance must give others another opportunity.
    agent._junctionWaitSince=clock;agent._junctionClaimSince=nil
  end
  if storageClear and clock-agent._junctionWaitSince>=WAIT_PRIORITY_SECONDS then
    agent._junctionClaimSince=agent._junctionClaimSince or clock
    agent._junctionClaimSeen=clock
  else
    agent._junctionClaimSince=nil;agent._junctionClaimSeen=nil
  end
end

function M.needsPeers(agent,car)
  if agent and activeCommit(agent,car) then return false end
  return nearMarker(agent,car)~=nil
end

function M.evaluate(agent,car,nearby,dt)
  local priorStopAt,priorHoldSeen,priorMarker=agent._junctionStopAt,agent._junctionHoldSeen,agent._junctionMarker
  agent._junctionStopAt=nil;agent._junctionHoldSeen=nil
  if activeCommit(agent,car,dt) then
    local c=agent._junctionCommit
    diagnostic(agent,c.group.first,nil,c.priorityStale and 'committed_stalled' or 'committed')
    return nil
  end
  local g,dist=nearMarker(agent,car)
  if agent._junctionWaitGroup and agent._junctionWaitGroup~=g then M.clearWait(agent) end
  if not g then diagnostic(agent,nil,nil,'no_junction');return nil end
  local marker=g.first
  local me,mn=trace(agent,car,g)
  local mySpeed=speed(car)
  local skipped,occupiedCount=0,0
  local ownLimit=max(2.5,min(5,mySpeed+2))
  local entryDistance=dist-EDGE_MARGIN-car.frontExtent
  -- A car already inside the box may approach an obstruction, but only
  -- along a verified remaining corridor. Do not use its old stop line as
  -- a permanent hold when the obstruction is several metres downstream.
  local inside=agent._routeMeters>g.entry+0.5
  local partial=false
  if inside then
    local a,b=agent.path._drivePath[agent._routeEdge],agent.path._drivePath[agent._routeEdge+1]
    local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
    local p=car.state.pos
    partial=abs((p.x-a.pos.x)*dy-(p.y-a.pos.y)*dx)<=0.85*sqrt(dx*dx+dy*dy)
  end
  local ownClaim=claim(agent,g)
  -- Once aged, finish checking storage even if an earlier peer wins ETA
  -- priority. Otherwise a claim could stop traffic despite a blocked exit.
  local verifyStorage=partial or agent._junctionWaitSince and clock-agent._junctionWaitSince>=WAIT_PRIORITY_SECONDS
  local heldId,heldState,heldOwn,heldFoe,heldDist,courtesyAge
  local storageId,storageDist
  local ownPriority=math.floor(travelTime(entryDistance,mySpeed,ownLimit,1.8)/PRIORITY_SLOT)
  for i=1,#nearby do
    local other=nearby[i]
    local oa=other._junctionAgent
    if (not heldId or verifyStorage or (oa and oa._junctionClaimSince))
        and other~=car and not rearFollowerGuard.isTrailing(car,other) then
      local opos=other.state.pos
      local dx,dy=opos.x-car.state.pos.x,opos.y-car.state.pos.y
      if dx*dx+dy*dy<175*175 and abs(opos.z-car.state.pos.z)<Z_LIMIT then
        local otherSpeed=speed(other)
        local hit=(not heldId or verifyStorage) and storageConflict(agent,car,other,g,otherSpeed,partial)
        if hit then
          if agent._diagCapture then trafficRecorder.junction(other,nil,hit-agent._routeMeters,nil,g.exitX,g.exitY,true,false,nil,nil,false,hit<g.exit and 'blocked_crossing' or 'blocked_receiving_lane') end
          if not partial then
            noteWait(agent,g,entryDistance,mySpeed,true,false)
            diagnostic(agent,marker,dist,'yield_crossing_storage',nil,nil,skipped,occupiedCount)
            return hold(agent,car,dist,other.id)
          end
          local stop=hit-agent._routeMeters+EDGE_MARGIN-0.5
          if not storageDist or stop<storageDist then storageId,storageDist=other.id,stop end
        end
        if oa and (not heldId or oa._junctionClaimSince) and not (other.disabled or other.parkedStatus or other._junctionManual) then
          local og,odist=nearMarker(oa,other)
          if og and g.minX<=og.maxX+2*CROSS_RADIUS and og.minX<=g.maxX+2*CROSS_RADIUS
              and g.minY<=og.maxY+2*CROSS_RADIUS and og.minY<=g.maxY+2*CROSS_RADIUS
              and not sameMovement(agent,car,g,oa,other,og) then
            local ot,on=trace(oa,other,og)
            local movingCommit=activeCommit(oa,other) and not oa._junctionCommit.priorityStale
            local recovering=oa._recovery and oa._recovery.active
            local reciprocal=oa.junctionThreatId==car.id and oa.junctionReason=='junction_conflict'
            local foeClaim=not movingCommit and claim(oa,og)
            local unable=not movingCommit and ((oa.signalControl and oa.signalControl.action~=0)
              or (otherSpeed<0.85 and not reciprocal and not foeClaim
                and ((oa.lastAllowedSpeed or 0)<1.25 or recovering)))
            local foeOlder=foeClaim and ahead(foeClaim,other.id,ownClaim,car.id)
            local ownOlder=ownClaim and ahead(ownClaim,car.id,foeClaim,other.id)
            local foePriority=math.floor(travelTime(max(0,odist-EDGE_MARGIN-other.frontExtent),otherSpeed,
              max(2.5,min(5,otherSpeed+2)),1.8)/PRIORITY_SLOT)
            local peerHeld=false
            for j=1,mn-1 do
              for k=1,on-1 do
                local x,y,myDist,otherDist=conflictPoint(me[j],me[j+1],ot[k],ot[k+1])
                if x and myDist>=0 and otherDist>=0 and inGroup(g,x,y) and inGroup(og,x,y)
                    and myDist<=g.exit-agent._routeMeters+EDGE_MARGIN
                    and otherDist<=og.exit-oa._routeMeters+EDGE_MARGIN then
                  local occupies=physicallyOccupies(other,x,y)
                  if occupies then occupiedCount=occupiedCount+1 end
                  -- An acknowledged hold changes temporal priority, never body occupancy.
                  local storageYield=reciprocal and oa._junctionState=='yield_crossing_storage'
                  local courtesyYield=ownOlder and reciprocal and oa._junctionState=='yield_wait_priority'
                  local acknowledged=false
                  if not movingCommit and not occupies and (storageYield or courtesyYield)
                      and oa._junctionStopAt and clock-oa._junctionHoldSeen<=CLAIM_FRESH_SECONDS then
                    local foeRoom=otherDist-other.frontExtent-car.halfWidth-0.5
                    acknowledged=canStop(otherSpeed,foeRoom)
                      and max(0,oa._junctionStopAt-oa._routeMeters)<=foeRoom
                  end
                  local courtesy=false
                  if foeOlder and not occupies and not movingCommit then
                    local myRoom=myDist-car.frontExtent-other.halfWidth-0.5
                    local courtesyRoom=entryDistance>=-0.5 and min(max(0,entryDistance),myRoom)
                      or (agent.lastLimiterKind=='junction_conflict' and mySpeed<=0.5 and myRoom)
                    -- Retain a recent existing stop plan if the physical conflict
                    -- still affords safe braking, even when the padded boundary no longer does.
                    courtesy=(courtesyRoom and canStop(mySpeed,courtesyRoom))
                      or (priorStopAt and priorMarker==marker and clock-priorHoldSeen<=CLAIM_FRESH_SECONDS
                        and priorStopAt-agent._routeMeters<=myRoom and canStop(mySpeed,myRoom))
                  end
                  local passingClaim=foeOlder and not courtesy and not movingCommit and otherSpeed<=0.5
                    and oa.lastLimiterKind=='junction_conflict' and oa.junctionReason=='junction_conflict'
                    and (oa.lastAllowedSpeed or 0)<1.25
                  if not courtesy and (unable or acknowledged or passingClaim) and not occupies then
                    skipped=skipped+1
                    if agent._diagCapture then trafficRecorder.junction(other,og.first,myDist,otherDist,x,y,false,true,nil,nil,false,storageYield and acknowledged and 'reciprocal_storage_yield' or courtesyYield and acknowledged and 'cooperative_ack' or passingClaim and 'claim_cannot_stop' or (oa.lastLimiterKind=='junction_conflict' and not foeClaim) and 'unclaimed_wait' or 'unable') end
                  else
                    local ownETA=travelTime(max(0,myDist-car.frontExtent-other.halfWidth),mySpeed,max(8,mySpeed),1.8)
                    local ownClear=travelTime(myDist+car.rearExtent+other.halfWidth+1,mySpeed,ownLimit,1.8)
                    local foeLimit=max(5,otherSpeed)
                    local foeETA=travelTime(max(0,otherDist-other.frontExtent-car.halfWidth),otherSpeed,foeLimit,1.8)
                    local foeClear=travelTime(otherDist+other.rearExtent+car.halfWidth+1,otherSpeed,max(2.5,otherSpeed),1.8)
                    local overlap=ownClear+0.8>foeETA and foeClear+0.8>ownETA
                    -- Never assume a moving conflict will brake just because
                    -- our ID or approach ETA would win a stationary tie.
                    local priority=otherSpeed>0.85 or foePriority<ownPriority
                      or (foePriority==ownPriority and other.id<car.id)
                    if occupies or movingCommit or courtesy or (overlap and priority) then
                      local state=courtesy and 'yield_wait_priority' or 'yield_conflict'
                      local stopDist=courtesy and min(dist,myDist+EDGE_MARGIN-other.halfWidth-0.5) or dist
                      if agent._diagCapture then trafficRecorder.junction(other,og.first,myDist,otherDist,x,y,occupies,false,ownETA,foeETA,movingCommit,courtesy and 'yield_wait_priority' or 'yield') end
                      if not heldId or (courtesy and ahead(foeClaim,other.id,courtesyAge,heldId)) then
                        heldId,heldState,heldOwn,heldFoe=other.id,state,ownETA,foeETA
                        if courtesy then courtesyAge=foeClaim end
                      end
                      heldDist=heldDist and min(heldDist,stopDist) or stopDist
                      peerHeld=true;break
                    elseif agent._diagCapture then trafficRecorder.junction(other,og.first,myDist,otherDist,x,y,occupies,false,ownETA,foeETA,movingCommit,'clear_priority') end
                  end
                end
              end
              if peerHeld then break end
            end
          end
        end
      end
    end
  end
  if storageId then
    noteWait(agent,g,entryDistance,mySpeed,true,false)
    if not heldId or storageDist<=heldDist then
      diagnostic(agent,marker,dist,'yield_crossing_storage',nil,nil,skipped,occupiedCount)
      return hold(agent,car,storageDist,storageId)
    end
  else
    noteWait(agent,g,entryDistance,mySpeed,heldId~=nil,not heldId or verifyStorage)
  end
  if heldId then
    diagnostic(agent,marker,dist,heldState,heldOwn,heldFoe,skipped,occupiedCount)
    return hold(agent,car,heldDist,heldId)
  end
  -- A clear decision is not a reservation made at braking distance. Recheck
  -- until the moving nose reaches the entry boundary; then retain admission
  -- across all markers until the rear has cleared the departure boundary.
  if dist<=EDGE_MARGIN+car.frontExtent+0.75 and mySpeed>0.5
      and not (agent.signalControl and agent.signalControl.action~=0)
      and makeCommit(agent,car,g) then
    diagnostic(agent,marker,dist,'committed',nil,nil,skipped,occupiedCount)
  else
    diagnostic(agent,marker,dist,'clear',nil,nil,skipped,occupiedCount)
  end
  return nil
end
return M
