-- Road-sampled population policy. No BeamNG vehicle spawning here.
-- The fleet owns each persistent PM/worker job; this module only supplies slots
-- and low-frequency activation/retirement decisions.
local M={}
local storage=require('envTraffic/config/storage')
local ai=require('envTraffic/ai/driver')
local roadPolicy=require('envTraffic/traffic/roadPolicy')
local spawnRoadIndex=require('envTraffic/traffic/spawnRoadIndex')
local spawnTrace=require('envTraffic/diagnostics/spawnTrace')
local lod=require('envTraffic/presentation/lod')
local driverFocus=require('envTraffic/traffic/driverFocus')
local players,views={},{}
local V=require('envTraffic/physics/geRuntime').V
local CELL=100
-- The active population radius is the distribution region, not just a spawn search limit.
-- Give cars some breathing room while cruising out of the region, but reclaim
-- them before the pool is wasted on the distant road network.
local NORMAL_RECYCLE_OVERHANG=75
local FORCED_RECYCLE_OVERHANG=175
-- At <=30 km/h prefer distant arrivals whose legal road direction points
-- toward the player. This changes spawn selection only, not driving or physics.
local LOW_SPEED_APPROACH_LIMIT=30/3.6
local LOW_SPEED_APPROACH_DOT=.30 -- broad ~73 degree cone toward the player
local LOW_SPEED_FALLBACK_ATTEMPTS=4 -- do not strand the pool on one-way roads

local buckets={}
local roadSearches={}
local roadSearch
local adjacency={}
-- Candidate weights and along-road corridors are cached with the nearby
-- navigation edges. None of this runs in the fleet/physics hot loop.

local graphIdentity=nil
local segmentCount=0
local graphEdgeCount,oneSidedCount=0,0
local eligibleEdgeCount,splitEdgeCount=0,0
local indexRejections={private=0,drivability=0,width=0,length=0,redundant_branch=0,parking_access=0,terminal_access=0}
local indexedKeys={}
local indexReady=false
local stats
-- Active demand is bounded by the reserved capacity.
local settings={pool=50,activeTarget=35,parkedBudget=30,density=100,range=500,roadPriority=75,forwardPressure=100,forwardSpawnWindow=166}
local function forwardMinimum() return settings.forwardSpawnWindow end
local function forwardMaximum() return settings.range end
-- The forward minimum is a fixed world-space distance along the player's
-- direction of travel. No speed interpolation. Above 40 km/h the population
-- manager uses [minimum, radius] for all new forward placements.
function M.forwardSpawnMinimum() return forwardMinimum() end
function M.forwardSpawnMaximum() return forwardMaximum() end
function M.forwardSpawningActive(focus)
  return focus and (tonumber(focus.speedMps) or 0)>40/3.6
    and focus.forward~=nil
end
-- Existing vehicles already in front are not moved to enforce this boundary.
-- Apply this rule to BOTH road anchors and snapped lane positions.
function M.forwardPlacementAllowed(pos,focus,forwardIntent)
  if not M.forwardSpawningActive(focus) then return true end
  local f=focus.forward
  local dx,dy=pos.x-focus.x,pos.y-focus.y
  local along=dx*f.x+dy*f.y
  if along>0 and along<forwardMinimum() then return false end
  if forwardIntent then
    local lateral=math.abs(dx*(-f.y)+dy*f.x)
    return along>=forwardMinimum() and along<=forwardMaximum()
      and lateral<=math.min(160,50+along*.40)
  end
  return true
end
local function normalRecycleRadius() return settings.range+NORMAL_RECYCLE_OVERHANG end
local function forcedRecycleRadius() return settings.range+FORCED_RECYCLE_OVERHANG end
stats={mode='off',active=0,dormant=0,target=0,allocated=0,recycled=0,activated=0,retired=0,initialPlaced=0,
  forwardTarget=0,forwardActive=0,forwardDeficit=0,forwardOncoming=0,forwardSameDirection=0,
  forwardMoves=0,forwardAttempts=0,visibleFarAdmitted=0,
  attempts=0,rejectedRoad=0,rejectedOccupied=0,rejectedVisible=0,rejectedRange=0,rejectedGround=0,
  workerFailures=0,overspeedDetections=0,overspeedQuarantined=0,emergencyPending=0,
  forwardSourceCandidates=0,forwardProtected=0,approachActive=0,
  forwardSearchFailures=0,longRangeCandidates=0,longRangeRecycled=0,
  longRangeDormant=0,longRangeNoSlot=0,
  insideActive=0,outsideActive=0,insideTarget=0,insideShortfall=0,
  radiusRefills=0,radiusRecycles=0,radiusSearchFailures=0,
  reserveSwaps=0,reserveSwapFailures=0,
  lastEvent='No ambient fleet started'}
local function clamp(x,lo,hi) return math.max(lo,math.min(hi,tonumber(x) or lo)) end
local function cell(x) return math.floor(x/CELL) end
local function sq(x,y,z) return x*x+y*y+(z or 0)*(z or 0) end
local function addSegment(seg)
  local ix,iy=cell(seg.x),cell(seg.y)
  local key=ix..':'..iy
  local row=buckets[key]
  if not row then row={};buckets[key]=row end
  row[#row+1]=seg
  segmentCount=segmentCount+1
end
-- Route/corridor traversal sees each ORIGINAL BeamNG edge only once. The
-- virtual children exist exclusively in the spawn spatial index.
local function addRoadEdge(edge)
  local a=adjacency[edge.a]
  if not a then a={};adjacency[edge.a]=a end
  a[#a+1]=edge
  local b=adjacency[edge.b]
  if not b then b={};adjacency[edge.b]=b end
  b[#b+1]=edge
end
local function appendSpawnSpans(parent)
  local count=spawnRoadIndex.spanCount(parent.length)
  if count>1 then splitEdgeCount=splitEdgeCount+1 end
  parent.parts={}
  local vx,vy,vz=parent.bx-parent.ax,parent.by-parent.ay,parent.bz-parent.az
  for i=1,count do
    local t0,t1=(i-1)/count,i/count
    local ax,ay,az=parent.ax+vx*t0,parent.ay+vy*t0,parent.az+vz*t0
    local bx,by,bz=parent.ax+vx*t1,parent.ay+vy*t1,parent.az+vz*t1
    local part={x=(ax+bx)*.5,y=(ay+by)*.5,z=(az+bz)*.5,
      ax=ax,ay=ay,az=az,bx=bx,by=by,bz=bz,
      fx=parent.fx,fy=parent.fy,length=parent.length/count,
      width=parent.width,oneWay=parent.oneWay,
      drivability=parent.drivability,drivabilityKnown=parent.drivabilityKnown,
      link=parent.link,a=parent.a,b=parent.b,parent=parent,t0=t0,t1=t1}
    parent.parts[i]=part
    addSegment(part)
  end
end
local function rebuild()
  if segmentCount>0 then return true end
  local ok,data=pcall(function() return map and map.getMap and map.getMap() end)
  local nodes=ok and data and data.nodes
  if not nodes then return false,'BeamNG navigation graph unavailable' end
  if nodes==graphIdentity and segmentCount>0 then return true end
  buckets={};roadSearches={};roadSearch=nil;adjacency={}
  segmentCount=0;graphIdentity=nodes
  graphEdgeCount,oneSidedCount=0,0
  eligibleEdgeCount,splitEdgeCount=0,0
  indexedKeys={};indexRejections={private=0,drivability=0,width=0,length=0,redundant_branch=0,parking_access=0,terminal_access=0}
  spawnRoadIndex.each(nodes,function(id,other,node,b,link,meta)
    graphEdgeCount=graphEdgeCount+1
    if meta.oneSided then oneSidedCount=oneSidedCount+1 end
    if not meta.eligible then
      indexRejections[meta.rejection]=indexRejections[meta.rejection]+1
      return
    end
    local a,p=node.pos,b.pos
    local dx,dy=p.x-a.x,p.y-a.y
    local len=meta.length
    local parent={x=(a.x+p.x)*.5,y=(a.y+p.y)*.5,z=(a.z+p.z)*.5,
      ax=a.x,ay=a.y,az=a.z,bx=p.x,by=p.y,bz=p.z,
      fx=dx/len,fy=dy/len,length=len,width=meta.width,
      oneWay=meta.oneWay,drivability=meta.drivability,
      drivabilityKnown=meta.drivabilityKnown,link=link,a=id,b=other}
    -- Preserve the ORIGINAL nodes for one-way/corridor permission and route
    -- building. Neither path ever sees a synthetic nav node.
    addRoadEdge(parent)
    appendSpawnSpans(parent)
    eligibleEdgeCount=eligibleEdgeCount+1
    indexedKeys[meta.key]=true
  end)
  indexReady=true
  if segmentCount>0 then return true end
  return false,'No eligible navigation roads'
end
local function refreshNear(pos,range)
  local f=pos.forward or pos.roadFacing
  local active=M.forwardSpawningActive(pos)
  local changed=not roadSearch.x or sq(pos.x-roadSearch.x,pos.y-roadSearch.y)>=30*30 or active~=roadSearch.forwardActive
  if not changed and f and roadSearch.fx then
    changed=(f.x*roadSearch.fx+f.y*roadSearch.fy)<0.82
  elseif not changed and ((f~=nil) ~= (roadSearch.fx~=nil)) then
    changed=true
  end
  if not changed then return false end
  roadSearch.x,roadSearch.y=pos.x,pos.y
  roadSearch.fx,roadSearch.fy=f and f.x,f and f.y
  roadSearch.forwardActive=active
  for i=#roadSearch.nearby,1,-1 do roadSearch.nearby[i]=nil end
  local n=0
  local r=range+200
  for x=cell(pos.x-r),cell(pos.x+r) do
    for y=cell(pos.y-r),cell(pos.y+r) do
      local row=buckets[x..':'..y]
      if row then
        for _,v in ipairs(row) do
          if sq(v.x-pos.x,v.y-pos.y)<(r+CELL)*(r+CELL) then
            n=n+1;roadSearch.nearby[n]=v
          end
        end
      end
    end
  end
  return true
end
-- Project onto the entire edge instead of its midpoint. Long BeamNG road
-- links otherwise pull the current-road score toward the wrong intersection.
local function projectEdge(seg,pos)
  local dx,dy=seg.bx-seg.ax,seg.by-seg.ay
  local t=math.max(0,math.min(1,((pos.x-seg.ax)*dx+(pos.y-seg.ay)*dy)/(dx*dx+dy*dy)))
  local x,y=seg.ax+t*dx,seg.ay+t*dy
  local dz=(seg.az+t*(seg.bz-seg.az))-(pos.z or 0)
  local lateral=sq(pos.x-x,pos.y-y)
  return lateral+math.max(0,math.abs(dz)-5)^2*4,t
end
local function appendEligible(group,profileKey,low,seg,weight)
  local entry=roadSearch.groups[group][profileKey][low and 'low' or 'regular']
  entry.total=entry.total+weight
  entry.rows[#entry.rows+1]={seg=seg,limit=entry.total}
end
local function groupAdd(group,seg,weight)
  if weight<=0 then return end
  local low=seg.drivability<0.80
  appendEligible(group,'any',low,seg,weight)
  -- Big vehicle candidate index honors BOTH width and strict drivability.
  -- Don't waste random spawn attempts on roads that cannot be selected.
  if seg.drivabilityKnown~=false and (seg.oneWay or seg.width>=5.8) and seg.drivability>=1.0 then
    appendEligible(group,'notBigRestricted',false,seg,weight)
  end
end
local function weightedPick(entry)
  if not entry or entry.total<=0 then return nil end
  local n=math.random()*entry.total
  local a,b=1,#entry.rows
  while a<b do
    local m=math.floor((a+b)/2)
    if n<=entry.rows[m].limit then b=m else a=m+1 end
  end
  return entry.rows[a].seg
end
local function randomFrom(group,profile)
  local classes=roadSearch.groups[group]
  if not classes then return nil end
  local class=roadPolicy.isBigRestricted(profile) and classes.notBigRestricted or classes.any
  local regular,low=class.regular,class.low
  if regular.total<=0 then
    -- On an all-low-drivability map, still honor the 1/4 acceptance rate;
    -- the 3/4 remainder cannot be reallocated without normal roads.
    if profile and profile.offroadSpecial and low.total>0 and math.random()<.25 then
      return weightedPick(low)
    end
    return nil
  end
  local lowShare=profile and profile.offroadSpecial and
    (.25*low.total/(regular.total+low.total)) or 0
  if lowShare>0 and math.random()<lowShare then return weightedPick(low) end
  return weightedPick(regular)
end
-- Walk the uninterrupted road in either direction. At intersections we favor
-- the straightest legal continuation, rather than using a rigid world-axis
-- corridor that misses curving roads. Nothing changes the cars' actual routes.
local function followRoad(startNode,inX,inY,limit,base,visited,output)
  local node=startNode
  local travelled=base
  for i=1,64 do
    local choices=adjacency[node]
    if not choices or travelled>limit then break end
    local best,bestScore,bestNext,bestX,bestY=nil,-2,nil,nil,nil
    for _,seg in ipairs(choices) do
      if not visited[seg] then
        local nextNode=node==seg.a and seg.b or seg.a
        local ox=node==seg.a and seg.fx or -seg.fx
        local oy=node==seg.a and seg.fy or -seg.fy
        local alignment=ox*inX+oy*inY
        -- Road widths help resolve nearly equal junction continuations.
        local score=alignment+math.min(0.12,seg.width*.003)
        if alignment>0.12 and score>bestScore then
          best,bestScore,bestNext,bestX,bestY=seg,score,nextNode,ox,oy
        end
      end
    end
    if not best then break end
    visited[best]=true
    output[best]=travelled+best.length*.5
    travelled=travelled+best.length
    node,inX,inY=bestNext,bestX,bestY
  end
end
local function refreshPreferences(focus,updated)
  if not updated then return end
  local forwardLimit=forwardMaximum()
  local forwardStart=forwardMinimum()
  roadSearch.groups={}
  for _,name in ipairs({'all','ahead','behind','frontBand'}) do
    roadSearch.groups[name]={}
    for _,kind in ipairs({'any','notBigRestricted'}) do
      roadSearch.groups[name][kind]={regular={rows={},total=0},low={rows={},total=0}}
    end
  end
  roadSearch.prioritySegments=0
  local nearest,nearDist,nearScore=nil,math.huge,math.huge
  local heading=focus.forward or focus.roadFacing
  local headingWeight=heading and (8+8*math.max(0,math.min(1,tonumber(focus.directionBias) or 0)))^2 or 0
  for _,seg in ipairs(roadSearch.nearby) do
    local d=projectEdge(seg,focus)
    -- At junctions the nearest geometric link may be a crossing street.
    -- Favor alignment with actual player velocity without overriding a much
    -- closer road when the player is between roads.
    local align=heading and math.abs(seg.fx*heading.x+seg.fy*heading.y) or 1
    local score=d+(1-align)*headingWeight
    if score<nearScore then nearest,nearDist,nearScore=seg,d,score end
  end
  local corridorAhead,corridorBehind={},{}
  -- Far-off-road players should receive generic nearby-road traffic rather
  -- than an implausibly concentrated queue on the closest distant road.
  if nearest and nearDist<80*80 then
    local parent=nearest.parent or nearest
    -- Projection along the FULL original edge matters for a vehicle midway
    -- through a long tunnel.
    local _,at=projectEdge(parent,focus)
    local f=focus.forward or focus.roadFacing
    local forwardAB=not f or (f.x*parent.fx+f.y*parent.fy)>=0
    local nextNode=forwardAB and parent.b or parent.a
    local prevNode=forwardAB and parent.a or parent.b
    local fx,fy=forwardAB and parent.fx or -parent.fx,forwardAB and parent.fy or -parent.fy
    local aheadDist=forwardAB and (1-at)*parent.length or at*parent.length
    local behindDist=parent.length-aheadDist
    -- Separate children on either side of the current location; using the
    -- entire parent for both would make traffic behind count as ahead.
    for _,part in ipairs(parent.parts or {}) do
      local signed=(((part.t0+part.t1)*.5)-at)*parent.length*(forwardAB and 1 or -1)
      if signed>=-part.length*.5 then corridorAhead[part]=math.max(0,signed) end
      if signed<=part.length*.5 then corridorBehind[part]=math.max(0,-signed) end
    end
    local visited={[parent]=true}
    followRoad(nextNode,fx,fy,focus._populationRange or settings.range,
      aheadDist,visited,corridorAhead)
    -- A separate walk permits the other side of the same road to be populated
    -- even when the player is stationary or reversing.
    visited={[parent]=true}
    followRoad(prevNode,-fx,-fy,focus._populationRange or settings.range,
      behindDist,visited,corridorBehind)
  end
  for _,seg in ipairs(roadSearch.nearby) do
    -- For subsequent edges, the corridor walker tracks original nav edges;
    -- spawn selection resolves that result onto each virtual child.
    local aheadPriority=corridorAhead[seg] or corridorAhead[seg.parent]
    local behindPriority=corridorBehind[seg] or corridorBehind[seg.parent]
    local d=math.sqrt(projectEdge(seg,focus))
    local mid=math.sqrt(sq(seg.x-focus.x,seg.y-focus.y))
    if d<=settings.range+20 and mid<=settings.range+math.min(180,seg.length*.5) then
      local w=math.sqrt(math.min(seg.length,130)/30)
        / (1+(math.max(0,d-65)/220)^2)
      groupAdd('all',seg,w)
      -- Dedicated fixed-minimum forward corridor; candidate links must
      -- intersect the actual [minimum, radius] band.
      -- Keeps spawn work local rather than repeatedly searching all roads.
      if M.forwardSpawningActive(focus) then
        local ax=(seg.ax-focus.x)*focus.forward.x+(seg.ay-focus.y)*focus.forward.y
        local bx=(seg.bx-focus.x)*focus.forward.x+(seg.by-focus.y)*focus.forward.y
        local lo,hi=math.min(ax,bx),math.max(ax,bx)
        if hi>=forwardStart and lo<=forwardLimit then
          local fx,fy=focus.forward.x,focus.forward.y
          local lateral=math.abs((seg.x-focus.x)*(-fy)+(seg.y-focus.y)*fx)
          if lateral<115+seg.length*.25 then
            -- The density knob actually concentrates candidate weight on the
            -- current road and connected continuation, not just its target.
            local pressure=settings.forwardPressure/100
            local sameRoad=aheadPriority and (4.0+14*pressure*pressure)
              or behindPriority and .35 or (.65-.40*pressure)
            local centerWeight=1/(1+(lateral/(85-27*pressure))^2)
            local alignment=math.abs(seg.fx*fx+seg.fy*fy)
            groupAdd('frontBand',seg,w*sameRoad*centerWeight*(.55+.45*alignment))
          end
        end
      end
      if aheadPriority then
        groupAdd('ahead',seg,w*(1+0.15*math.min(1,aheadPriority/130)))
        roadSearch.prioritySegments=roadSearch.prioritySegments+1
      elseif behindPriority then
        groupAdd('behind',seg,w)
        roadSearch.prioritySegments=roadSearch.prioritySegments+1
      end
    end
  end
end
local function pickSegment(focus,attempt,intent,profile)
  if intent=='rear-recycle' then
    local seg=randomFrom('ahead',profile) or randomFrom('frontBand',profile)
    if seg then return seg end
  end
  if intent=='forward' or intent=='forward-visible' then
    -- V206 could spend all 22 attempts on a single camera-visible edge
    -- despite other eligible segments nearby. Alternate the tight band with
    -- the connected ahead corridor and broad eligible roads after retries.
    local group=attempt<=8 and 'frontBand' or
      (attempt<=15 and (attempt%2==0 and 'frontBand' or 'ahead') or
      (attempt%3==0 and 'frontBand' or 'all'))
    local seg=randomFrom(group,profile)
    if seg then return seg end
    if group~='frontBand' then
      seg=randomFrom('frontBand',profile)
      if seg then return seg end
    end
  end
  local bias=math.max(0,math.min(1,tonumber(focus.directionBias) or 0))
  -- A few broad fallback attempts prevent a full major road from blocking
  -- placement on adjacent streets.
  local priority=(settings.roadPriority/100)*(.60+.40*bias)*(attempt<=8 and 1 or .42)
  if math.random()<priority then
    local ahead=math.random() < (.5+.35*bias)
    local seg=randomFrom(ahead and 'ahead' or 'behind',profile)
    if seg then return seg end
    seg=randomFrom(ahead and 'behind' or 'ahead',profile)
    if seg then return seg end
  end
  return randomFrom('all',profile)
end
-- Find the *sampled road point* on the first portion of the actual lane path.
-- The V164 fixed 12-metre offset inadvertently clustered different anchors
-- at the same graph junction, masking road priority and lowering density.
local function routeDistanceAtAnchor(path,anchor)
  local travelled,bestD,bestAt=0,math.huge,0
  for i=1,math.min(#path-1,9) do
    local a,b=path[i].pos,path[i+1].pos
    local dx,dy=b.x-a.x,b.y-a.y
    local lenSq=dx*dx+dy*dy
    if lenSq>1e-5 then
      local len=math.sqrt(lenSq)
      local t=math.max(0,math.min(1,((anchor.x-a.x)*dx+(anchor.y-a.y)*dy)/lenSq))
      local px,py=a.x+t*dx,a.y+t*dy
      local d=sq(px-anchor.x,py-anchor.y)
      if d<bestD then bestD,bestAt=d,travelled+t*len end
      travelled=travelled+len
      if travelled>450 then break end
    end
  end
  return bestAt,math.sqrt(bestD)
end
-- Directional clearance allows two distinct lanes to be populated alongside
-- each other. The old 13m *radial* test rejected perfectly legal parallel cars
-- on adjacent lanes and made the near-ahead population target unattainable.
-- Longitudinal gaps remain conservative; real physics and AI own driving.
local function overlapsLane(pos,dir,halfWidth,other,otherWidth,native,longitudinal,dirLengthSq)
  if not other then return false end
  local dx,dy=other.x-pos.x,other.y-pos.y
  if math.abs((other.z or 0)-(pos.z or 0))>4.5 then return false end
  local w=halfWidth+(otherWidth or 1.15)
  local margin=native and 1.15 or .80
  local crossClear=w+margin
  -- Bodies on intersecting headings still get physical clearance. Assume
  -- modest lengths unless a reliable native oriented box is available.
  local d2=dx*dx+dy*dy
  if d2<crossClear*crossClear then return true end
  if d2*dirLengthSq>=crossClear*crossClear+longitudinal*longitudinal then return false end
  local along=dx*dir.x+dy*dir.y
  local lateral=math.abs(dx*(-dir.y)+dy*dir.x)
  return lateral<crossClear and math.abs(along)<longitudinal
end
local function slotOccupied(pos,dir,halfWidth,cars,native)
  local longitudinal=13.5-2.5*(settings.forwardPressure/100)^1.4
  local dirLengthSq=dir.x*dir.x+dir.y*dir.y
  for _,car in ipairs(cars) do
    if not car.dormant and car.state and car.state.pos and
      overlapsLane(pos,dir,halfWidth,car.state.pos,car.halfWidth or 1.15,false,longitudinal,dirLengthSq) then
      return true
    end
  end
  for _,car in ipairs(native or {}) do
    if car.state and car.state.pos and
      overlapsLane(pos,dir,halfWidth,car.state.pos,car.halfWidth or 1.30,true,longitudinal,dirLengthSq) then
      return true
    end
  end
  return false
end
local function radiusSample(seg,focus,lo,hi,minRadius,maxRadius)
  local x,y=seg.ax-focus.x,seg.ay-focus.y
  local dx,dy=seg.bx-seg.ax,seg.by-seg.ay
  local a=dx*dx+dy*dy
  local center=-(x*dx+y*dy)/a
  local px,py=x+center*dx,y+center*dy
  local perpendicular=px*px+py*py
  local outer=(maxRadius*maxRadius-perpendicular)/a
  if outer<0 then return nil end
  outer=math.sqrt(outer)
  lo,hi=math.max(lo,center-outer),math.min(hi,center+outer)
  if lo>hi then return nil end
  local inner=(minRadius*minRadius-perpendicular)/a
  if inner<=0 then return lo+(hi-lo)*math.random() end
  inner=math.sqrt(inner)
  local left,right=math.min(hi,center-inner),math.max(lo,center+inner)
  local l,r=math.max(0,left-lo),math.max(0,hi-right)
  if l+r<=0 then return nil end
  local t=math.random()*(l+r)
  return t<l and lo+t or right+t-l
end
local function cameraSees(pos,cam)
  local dx,dy,dz=pos.x-cam.pos.x,pos.y-cam.pos.y,pos.z-cam.pos.z
  local depth=dx*cam.forward.x+dy*cam.forward.y+dz*cam.forward.z
  if depth<0 then return false end
  local horizontal=math.abs(dx*cam.right.x+dy*cam.right.y+dz*cam.right.z)
  local vertical=math.abs(dx*cam.up.x+dy*cam.up.y+dz*cam.up.z)
  return horizontal<=depth*cam.tanH+6 and vertical<=depth*cam.tanV+4
end
-- Refresh once per synchronous population pass (startup, road, parking or Inspector).
function M.refreshSafety()
  driverFocus.collect(players)
  lod.collectCameras(views)
  return players.complete and players.count>0 and views.complete and views.count>0
end
local function distanceSquared(pos,ref,xyz)
  local dx,dy=pos.x-ref.x,pos.y-ref.y
  if not xyz then return dx*dx+dy*dy end
  local dz=pos.z-ref.z
  return dx*dx+dy*dy+dz*dz
end
-- A single budget is divided among current physical bodies. Shared seats are
-- already deduplicated by driverFocus; overlapping regions share coverage.
local roadCursor,parkingCursor=0,0
local distributionCount=0
local schedules={}
local function prepareFocus(r,index)
  local f=r.focus
  if not f then f={roadFacing={},travel={}};r.focus=f end
  local p,v,h=r.pos,r.velocity,r.forward
  f.x,f.y,f.z=p.x,p.y,p.z
  f.player,f.regionIndex=r.player,index
  local length=math.sqrt(h.x*h.x+h.y*h.y)
  f.roadFacing.x,f.roadFacing.y,f.roadFacing.z=0,1,0
  if length>0.001 then f.roadFacing.x,f.roadFacing.y=h.x/length,h.y/length end
  local speed=math.sqrt(v.x*v.x+v.y*v.y)
  f.speedMps=speed;f.directionBias=math.max(0,math.min(1,(speed-2)/11))
  f.forward=nil
  if speed>3 then
    f.travel.x,f.travel.y,f.travel.z=v.x/speed,v.y/speed,0
    f.forward=f.travel
  end
  return f
end
function M.distributionFocus(primary,ordinal,parked)
  local n=players.count
  if distributionCount~=n then
    roadCursor,parkingCursor=0,0;distributionCount=n;schedules={}
  end
  if n<=1 then
    if n==1 and players[1].player~=0 then return prepareFocus(players[1],1) end
    return primary
  end
  local index
  if ordinal then index=(ordinal-1)%n+1
  elseif parked then parkingCursor=parkingCursor%n+1;index=parkingCursor
  else roadCursor=roadCursor%n+1;index=roadCursor end
  return prepareFocus(players[index],index)
end
function M.schedule(focus)
  local key=focus.player or 0
  local schedule=schedules[key]
  if not schedule then
    schedule={insideFailures=0,forwardFailures=0,nextInside=0,nextForward=0}
    schedules[key]=schedule
  end
  return schedule
end
function M.regionCount() return players.count end
function M.localTarget(focus,target)
  if players.count<=1 or not focus.regionIndex then return target end
  local n=players.count
  return math.floor(target/n)+(focus.regionIndex<=target%n and 1 or 0)
end
local coverageTarget,coverageRadius,coverageXYZ
function M.measureCoverage(cars,target,radius,xyz)
  coverageTarget,coverageRadius,coverageXYZ=target,radius,xyz
  for i=1,players.count do
    players[i].coverage=0
    if not xyz then prepareFocus(players[i],i) end
  end
  local union=0
  for _,car in ipairs(cars) do
    if not car.dormant and car.state and car.state.pos then
      local covered=false
      for i=1,players.count do
        local r=players[i]
        if distanceSquared(car.state.pos,r.pos,xyz)<=radius*radius then
          r.coverage=r.coverage+1;covered=true
        end
      end
      if covered then union=union+1 end
    end
  end
  return union
end
local function regionTarget(i)
  return math.floor(coverageTarget/players.count)+(i<=coverageTarget%players.count and 1 or 0)
end
function M.regionDeficit(focus)
  if players.count<=1 or not focus.regionIndex then return 0 end
  return math.max(0,regionTarget(focus.regionIndex)-players[focus.regionIndex].coverage)
end
function M.otherRegionDeficit(focus)
  for i=1,players.count do
    if i~=focus.regionIndex and players[i].coverage<regionTarget(i) then return true end
  end
  return false
end
-- Only redistribute surplus, unseen cars. Every region covering the donor
-- must retain its share; the physical clearance is global, not P1-relative.
function M.surplusSource(pos,focus,clearance)
  if players.count<=1 or not focus.regionIndex or not players.complete then return false end
  if distanceSquared(pos,focus,coverageXYZ)<=coverageRadius^2 then return false end
  local covered=false
  for i=1,players.count do
    local r=players[i]
    local d=distanceSquared(pos,r.pos,coverageXYZ)
    if d<=clearance^2 then return false end
    if d<=coverageRadius^2 then
      if r.coverage<=regionTarget(i) then return false end
      covered=true
    end
    if not coverageXYZ then
      local ahead,approach=M.forwardRegion(pos,r.focus)
      if ahead or approach then return false end
    end
  end
  return covered
end
-- Apply the local donor rule to the selected region and retain the full
-- protection radius around every other player. Nil radius is for invalid parking slots.
function M.outsidePlayerRadius(pos,focus,radius,xyz,secondaryRadius)
  if not players.complete or players.count==0 then return false end
  if radius and distanceSquared(pos,focus,xyz)<=radius*radius then return false end
  if views.split or players.count>1 then
    for i=1,players.count do
      local player=players[i]
      local limit=radius
      if player.player~=(focus.player or 0) then limit=secondaryRadius or radius end
      if limit and distanceSquared(pos,player.pos,xyz)<=limit*limit then return false end
    end
  end
  return true
end
local function cameraSeesAny(pos)
  if not views.complete or views.count==0 then return true end
  for i=1,views.count do if cameraSees(pos,views[i]) then return true end end
  return false
end
-- Preserve the solo placement policy. In split-screen, a nearby free camera
-- also protects its own view, even if its driver's body is far away.
function M.destinationBlocked(pos,focus,minimum,xyz,initialParking)
  if not players.complete or players.count==0 or not views.complete or views.count==0 then return true end
  local split=views.split or players.count>1
  local visibleSq=forwardMinimum()^2
  local minimumSq=minimum*minimum
  local near=distanceSquared(pos,focus,xyz)<visibleSq
  if split then
    for i=1,players.count do
      local d=distanceSquared(pos,players[i].pos,xyz)
      if d<minimumSq then return true,'player_clearance' end
      if d<visibleSq then near=true end
    end
  elseif initialParking then return false end
  for i=1,views.count do
    local cam=views[i]
    if (near or (split and distanceSquared(pos,cam.pos,true)<visibleSq)) and cameraSees(pos,cam) then return true end
  end
  return false
end
local function permittedDirection(seg,reverse)
  local link=seg.link
  if not seg.oneWay then return true end
  -- Link orientation used by BeamNG's lane builder.
  if link.inNode~=nil then
    return reverse and link.inNode==seg.b or (not reverse and link.inNode==seg.a)
  elseif link.outNode~=nil then
    return reverse and link.outNode==seg.a or (not reverse and link.outNode==seg.b)
  end
  return not reverse -- fail conservatively when direction is unspecified
end
local function updateSetting(field,value)
  if field=='pool' then settings.pool=math.floor(clamp(value,10,200))
  elseif field=='activeTarget' then settings.activeTarget=math.floor(clamp(value,0,200))
  elseif field=='parkedBudget' then settings.parkedBudget=math.floor(clamp(value,0,300))
  elseif field=='density' then settings.density=math.floor(clamp(value,0,200))
  elseif field=='range' then settings.range=math.floor(clamp(value,150,600))
  elseif field=='roadPriority' then settings.roadPriority=math.floor(clamp(value,0,100))
  elseif field=='forwardPressure' then settings.forwardPressure=math.floor(clamp(value,0,200))
  elseif field=='forwardSpawnWindow' then settings.forwardSpawnWindow=math.floor(clamp(value,100,500))
  else return false end
  if field=='range' or field=='forwardPressure' or field=='forwardSpawnWindow' or field=='roadPriority' then roadSearches={};roadSearch=nil end
  return true
end
local POPULATION_SETTINGS='population_presets.json'
local populationSettingsError=nil
function M.loadSettings()
  local saved=storage.readSetting(POPULATION_SETTINGS)
  if not saved then return false end
  local source=saved.standard
  if type(source)=='table' then
    for field,value in pairs(source) do
      if type(value)=='number' then updateSetting(field,value) end
    end
  end
  settings.activeTarget=math.min(settings.activeTarget,settings.pool)
  return true
end
function M.getSettingsError() return populationSettingsError end
function M.setSettings(field,value)
  local old,oldTarget=settings[field],settings.activeTarget
  if not updateSetting(field,value) then return false end
  settings.activeTarget=math.min(settings.activeTarget,settings.pool)
  local ok,err=storage.writeSetting(POPULATION_SETTINGS,{version=1,standard=settings})
  populationSettingsError=err
  if not ok then settings[field]=old;settings.activeTarget=oldTarget;return false end
  return true
end
local function copySettings(t)
  local o={}
  for k,v in pairs(t) do o[k]=v end
  return o
end
function M.getSettings() return copySettings(settings) end
function M.forwardPressure() return settings.forwardPressure end
function M.range() return settings.range end
function M.parkedBudget() return settings.parkedBudget end
function M.target()
  return settings.activeTarget
end
function M.setFocus(focus)
  stats.playerSpeedKph=(tonumber(focus and focus.speedMps) or 0)*3.6
  stats.directionBias=math.max(0,math.min(1,tonumber(focus and focus.directionBias) or 0))
end
function M.reset()
  stats.mode='off';stats.active=0;stats.dormant=0;stats.target=0;stats.allocated=0
  stats.lastSlotFailure='none'
  stats.recycled=0;stats.activated=0;stats.retired=0;stats.initialPlaced=0;stats.attempts=0
  stats.forwardTarget=0;stats.forwardActive=0;stats.forwardDeficit=0
  stats.forwardOncoming=0;stats.forwardSameDirection=0
  stats.forwardMoves=0;stats.forwardAttempts=0;stats.visibleFarAdmitted=0
  stats.rejectedRoad=0;stats.rejectedOccupied=0;stats.rejectedVisible=0
  stats.rejectedRange=0;stats.rejectedGround=0;stats.workerFailures=0
  for _,field in ipairs({'rejectedPolicy','rejectedDirection',
    'rejectedRouteBuild','rejectedRouteMismatch',
    'rejectedRouteOccupied','rejectedRouteRange','rejectedRouteBudget',
    'searchExhausted','slotSuccess','noCandidateRoads'}) do stats[field]=0 end
  stats.overspeedDetections=0;stats.overspeedQuarantined=0;stats.emergencyPending=0
  stats.forwardSourceCandidates=0;stats.forwardProtected=0;stats.approachActive=0
  stats.forwardSearchFailures=0
  stats.longRangeCandidates=0;stats.longRangeRecycled=0
  stats.longRangeDormant=0;stats.longRangeNoSlot=0
  stats.insideActive=0;stats.outsideActive=0;stats.insideTarget=0;stats.insideShortfall=0
  stats.radiusRefills=0;stats.radiusRecycles=0;stats.radiusSearchFailures=0
  stats.forcedRearRecycles=0;stats.forcedRearDormant=0;stats.rearRecycleCandidates=0
  stats.reserveSwaps=0;stats.reserveSwapFailures=0
  stats.lastEvent='No ambient fleet started'
  stats.playerSpeedKph=0;stats.directionBias=0
  roadSearches={};roadSearch=nil
  roadCursor,parkingCursor,distributionCount=0,0,0;schedules={}
end
function M.begin(pool)
  M.reset();segmentCount=0;graphIdentity=nil
  eligibleEdgeCount,splitEdgeCount=0,0
  indexReady=false;indexedKeys={}
  local allocated=math.floor(clamp(pool or settings.pool,1,200))
  settings.pool=allocated
  settings.activeTarget=math.min(settings.activeTarget,allocated)
  local ok,err=rebuild()
  if not ok then return false,err end
  stats.mode='ambient';stats.allocated=allocated;stats.target=M.target()
  stats.lastEvent='Road index: '..tostring(segmentCount)..' segments'
  return true
end
function M.note(event,id)
  if event=='initialPlaced' then stats.initialPlaced=stats.initialPlaced+1
  elseif event=='forwardMove' then stats.forwardMoves=stats.forwardMoves+1
  elseif event=='visibleFarArrival' then stats.visibleFarAdmitted=stats.visibleFarAdmitted+1
  elseif event=='activated' then stats.activated=stats.activated+1
  elseif event=='retired' then stats.retired=stats.retired+1
  elseif event=='recycled' then stats.recycled=stats.recycled+1
  elseif event=='workerFailure' then stats.workerFailures=stats.workerFailures+1
  elseif event=='overspeedDetected' then stats.overspeedDetections=stats.overspeedDetections+1
  elseif event=='overspeedQuarantined' then stats.overspeedQuarantined=stats.overspeedQuarantined+1
  elseif event=='longRangeRecycle' then stats.longRangeRecycled=stats.longRangeRecycled+1
  elseif event=='longRangeDormant' then stats.longRangeDormant=stats.longRangeDormant+1
  elseif event=='longRangeNoSlot' then stats.longRangeNoSlot=stats.longRangeNoSlot+1
  elseif event=='radiusRefill' then stats.radiusRefills=stats.radiusRefills+1
  elseif event=='radiusRecycle' then stats.radiusRecycles=stats.radiusRecycles+1
  elseif event=='radiusSearchFailed' then stats.radiusSearchFailures=stats.radiusSearchFailures+1
  elseif event=='reserveSwap' then stats.reserveSwaps=stats.reserveSwaps+1
  elseif event=='reserveSwapFailed' then stats.reserveSwapFailures=stats.reserveSwapFailures+1
  elseif event=='forcedRearRecycle' then stats.forcedRearRecycles=stats.forcedRearRecycles+1
  elseif event=='forcedRearDormant' then stats.forcedRearDormant=stats.forcedRearDormant+1 end
  stats.lastEvent=(id and ('Car #'..id..' ') or '')..event
end
-- Sightings are per low-frequency sample, not unique incidents.
function M.phaseScan(observed,blocked)
  stats.phaseOverlapSightings=stats.phaseOverlapSightings+(observed or 0)
  stats.phaseBlocked=stats.phaseBlocked+(blocked or 0)
end
function M.setLongRangeCandidates(n) stats.longRangeCandidates=n or 0 end
function M.setRearRecycleCandidates(n) stats.rearRecycleCandidates=n or 0 end
function M.setEmergencyPending(n) stats.emergencyPending=n or 0 end
-- The pool can be full globally while almost empty inside the selected region.
-- Count that deficit in map XY so recycling actively concentrates the fleet.
function M.insideRegion(pos,focus)
  if not pos or not focus then return false end
  local dx,dy=pos.x-focus.x,pos.y-focus.y
  -- Population is an area of the road map (XY), not a sphere: mountain
  -- switchbacks and elevated roads must still count as nearby traffic.
  return dx*dx+dy*dy<=settings.range*settings.range
end
function M.updateInsideStatus(cars,focus)
  local inside,outside,localInside=0,0,0
  local target=math.min(#cars,M.target())
  if players.count>1 and focus.regionIndex then
    inside=M.measureCoverage(cars,target,settings.range,false)
    localInside=players[focus.regionIndex].coverage
    for _,car in ipairs(cars) do if not car.dormant then outside=outside+1 end end
    outside=outside-inside
  else
    for _,car in ipairs(cars) do
      if not car.dormant and car.state and car.state.pos then
        if M.insideRegion(car.state.pos,focus) then inside=inside+1 else outside=outside+1 end
      end
    end
    localInside=inside
  end
  stats.insideActive=inside;stats.outsideActive=outside
  stats.insideTarget=target;stats.insideShortfall=math.max(0,target-inside)
  return localInside,M.localTarget(focus,target),outside
end
function M.setCounts(active,allocated)
  stats.active=active;stats.allocated=allocated
  stats.dormant=math.max(0,allocated-active);stats.target=math.min(allocated,M.target())
end
-- Shared membership function. Also used by retirement: don't cannibalize
-- a car that is already in (or about to enter) our high-priority corridor.
-- The wider approach lane serves as a passive reservoir to maintain arrivals.
function M.forwardRegion(pos,focus)
  if not pos or not focus or not focus.forward or (focus.directionBias or 0)<=.28 then
    return false,false
  end
  local f=focus.forward
  local dx,dy=pos.x-focus.x,pos.y-focus.y
  local along=dx*f.x+dy*f.y
  local side=math.abs(dx*(-f.y)+dy*f.x)
  if math.abs((pos.z or 0)-(focus.z or 0))>=16 then return false,false end
  local radius=settings.range
  local closeLimit=radius-12
  local approachLimit=radius+75
  local close=along>=28 and along<=closeLimit
    and side<=math.min(62,22+along*.25)
  local approach=along>closeLimit and along<=approachLimit
    and side<=math.min(105,37+along*.33)
  return close,approach
end
function M.forwardSourceStats(candidateCount,protectedCount)
  stats.forwardSourceCandidates=candidateCount or 0
  stats.forwardProtected=protectedCount or 0
end
function M.forwardSearchFailed() stats.forwardSearchFailures=stats.forwardSearchFailures+1 end
-- Live corridor target; the slider affects the share of active cars, the
-- selected road weights, and the rate of refill. Camera has no control of
-- demand, and the target fades smoothly to zero at low speed.
function M.forwardStatus(cars,focus)
  local bias=math.max(0,math.min(1,tonumber(focus.directionBias) or 0))
  local target=0
  if M.forwardSpawningActive(focus) and settings.forwardPressure>0 then
    local p=settings.forwardPressure/100
    local share=.10+.48*(p^1.45)
    -- Count only the part of the corridor where NEW forward traffic is
    -- allowed to arrive, not already-present traffic inside the minimum.
    local window=math.max(0,forwardMaximum()-forwardMinimum())
    local capacity=math.max(4,math.floor((window/12)*2*.85))
    target=math.min(capacity,math.floor(M.localTarget(focus,M.target())*math.min(.82,share)*bias+0.5))
  end
  local count,approachCount,oncoming,sameDirection=0,0,0,0
  if focus.forward then
    for _,car in ipairs(cars) do
      if not car.dormant and car.state and car.state.pos then
        local close,approach=M.forwardRegion(car.state.pos,focus)
        if close and (not M.forwardSpawningActive(focus) or
          ((car.state.pos.x-focus.x)*focus.forward.x+
           (car.state.pos.y-focus.y)*focus.forward.y)>=forwardMinimum()) then
          -- Crossing side-street traffic cannot satisfy the forward flow
          -- target. Both legal same-direction and oncoming lanes do count.
          local dir=car.state.forward
          local dot=dir and (dir.x*focus.forward.x+dir.y*focus.forward.y) or 0
          if not dir or math.abs(dot)>=0.35 then
            count=count+1
            if dot< -0.35 then oncoming=oncoming+1
            elseif dot>0.35 then sameDirection=sameDirection+1 end
          end
        elseif approach then approachCount=approachCount+1 end
      end
    end
  end
  stats.approachActive=approachCount
  stats.forwardOncoming=oncoming;stats.forwardSameDirection=sameDirection
  stats.forwardActive=count;stats.forwardTarget=target
  stats.forwardDeficit=math.max(0,target-count)
  return count,target
end
function M.forwardAttempt() stats.forwardAttempts=stats.forwardAttempts+1 end
function M.controls()
  return stats.mode=='ambient',settings.pool,settings.activeTarget,settings.range,stats.allocated,stats.active,stats.dormant
end
function M.snapshot()
  local out={}
  for k,v in pairs(stats) do out[k]=v end
  out.settingsError=populationSettingsError
  out.standardSettings=copySettings(settings)
  out.pool=settings.pool;out.activeTarget=settings.activeTarget;out.density=settings.density;out.range=settings.range
  out.roadPriority=settings.roadPriority;out.forwardPressure=settings.forwardPressure
  out.forwardSpawnWindow=settings.forwardSpawnWindow
  out.forwardSpawnMinimum=forwardMinimum()
  out.forwardSpawnMaximum=forwardMaximum()
  out.forwardSpawnActive=(stats.playerSpeedKph or 0)>40
  out.forcedRearRecycles=stats.forcedRearRecycles or 0
  out.forcedRearDormant=stats.forcedRearDormant or 0
  out.rearRecycleCandidates=stats.rearRecycleCandidates or 0
  out.priorityRoadSegments=roadSearch and roadSearch.prioritySegments or 0
  out.directionBias=stats.directionBias or 0
  out.playerSpeedKph=stats.playerSpeedKph or 0
  out.roadSegments=segmentCount -- spawnable virtual spans
  out.roadIndexedEdges=eligibleEdgeCount -- eligible original graph edges
  out.roadSplitEdges=splitEdgeCount
  out.roadMaxSpawnSpanM=spawnRoadIndex.MAX_SPAWN_SPAN_M
  out.roadGraphEdges=graphEdgeCount
  out.roadSingleSided=oneSidedCount
  out.roadFilteredPrivate=indexRejections.private
  out.roadFilteredDrivability=indexRejections.drivability
  out.roadFilteredWidth=indexRejections.width
  out.roadFilteredLength=indexRejections.length
  out.roadFilteredRedundant=indexRejections.redundant_branch
  out.roadFilteredParking=indexRejections.parking_access
  out.roadFilteredTerminal=indexRejections.terminal_access
  out.roadIndexReady=indexReady
  out.longRangeRecycleMeters=forcedRecycleRadius() -- Legacy telemetry field, now dynamic
  out.normalRecycleMeters=normalRecycleRadius()
  out.forcedRecycleMeters=forcedRecycleRadius()
  return out
end
-- Viewer uses the same unordered pair indexing; no graph rebuild in render.
function M.isIndexedRoad(a,b)
  return indexReady and indexedKeys[spawnRoadIndex.key(a,b)]==true
end
-- Shared graph budget is owned by the calling population cycle.
function M.findSlot(focus,cars,ordinal,halfWidth,initial,native,intent,profile,budget,callLimit)
  budget=budget or {remaining=initial and 4 or 2}
  local budgetFloor=math.max(0,budget.remaining-(callLimit or budget.remaining))
  if budget.remaining<=budgetFloor then return nil,'Graph route budget exhausted for this cycle' end
  local traceStart=spawnTrace.beginSearch()
  local traceActive=traceStart~=nil
  local traceContext=initial and 'initial' or (intent or 'general')
  local candidateAttempts=0
  local ok,err=rebuild()
  if not ok then
    if traceActive then
      spawnTrace.reject('navigation_graph_unavailable')
      spawnTrace.endSearch(traceStart,traceContext,false,err,0,ordinal)
    end
    return nil,err
  end
  local range=settings.range
  local key=focus.player or 0
  roadSearch=roadSearches[key]
  if not roadSearch then
    roadSearch={nearby={},prioritySegments=0}
    roadSearches[key]=roadSearch
  end
  local rebuilt=refreshNear(focus,range)
  refreshPreferences(focus,rebuilt)
  M.setFocus(focus)
  if #roadSearch.nearby==0 then
    stats.rejectedRoad=stats.rejectedRoad+1;stats.noCandidateRoads=stats.noCandidateRoads+1
    stats.lastSlotFailure='no nearby indexed edges'
    if traceActive then
      spawnTrace.reject('no_nearby_roads')
      spawnTrace.endSearch(traceStart,traceContext,false,'no_nearby_roads',0,ordinal)
    end
    return nil,'No nearby road segments'
  end
  local forwardIntent=intent=='forward' or intent=='forward-visible'
  local rearDonor=intent=='rear-recycle'
  local movingForward=forwardIntent and M.forwardSpawningActive(focus)
  local failedAB,failedBA={},{}
  local minimum=initial and 38 or math.min(85,math.max(50,range*.32))
  local maxAttempts=forwardIntent and 22 or 12
  local lowSpeedApproach=(tonumber(focus.speedMps) or 0)<=LOW_SPEED_APPROACH_LIMIT
  -- Forward minimum also controls near-visible placement exclusion.
  local visibleExclusionSq=forwardMinimum()*forwardMinimum()
  if forwardIntent and forwardMinimum()>=range then
    stats.lastSlotFailure='forward minimum must be smaller than population radius'
    if traceActive then
      spawnTrace.reject('forward_window_impossible')
      spawnTrace.endSearch(traceStart,traceContext,false,'forward_window_impossible',0,ordinal)
    end
    return nil,'Forward minimum is at or beyond population radius'
  end
  for attempt=1,maxAttempts do
    if budget.remaining<=budgetFloor then
      stats.rejectedRouteBudget=stats.rejectedRouteBudget+1
      stats.lastSlotFailure='route budget exhausted'
      if traceActive then
        spawnTrace.reject('route_budget_exhausted')
        spawnTrace.endSearch(traceStart,traceContext,false,'route_budget_exhausted',candidateAttempts,ordinal)
      end
      return nil,'Graph route budget exhausted for this cycle'
    end
    stats.attempts=stats.attempts+1
    candidateAttempts=candidateAttempts+1
    local seg=pickSegment(focus,attempt,intent,profile)
    if not seg then
      stats.noCandidateRoads=stats.noCandidateRoads+1
      if traceActive then spawnTrace.reject('no_eligible_road_candidate') end
      break
    end
    local eligible=roadPolicy.allowedSegment(profile,seg)
    if not eligible then
      stats.rejectedPolicy=stats.rejectedPolicy+1
      stats.rejectedRoad=stats.rejectedRoad+1
      if traceActive then spawnTrace.reject('vehicle_road_class_policy') end
    else
      local lo,hi=.22,.78
      local t=true
      -- On the forward pressure path choose a point in the actual ahead
      -- window, rather than an arbitrary location along a long road edge.
      if movingForward then
        local fa=(seg.ax-focus.x)*focus.forward.x+(seg.ay-focus.y)*focus.forward.y
        local fb=(seg.bx-focus.x)*focus.forward.x+(seg.by-focus.y)*focus.forward.y
        local upper=forwardMaximum()
        local lower=forwardMinimum()
        if math.abs(fb-fa)>1e-4 then
          -- Intersect the *actual* segment with the intended ahead band.
          -- Previously most random samples landed outside the band, even
          -- after a suitable road had been selected.
          local ta=(lower-fa)/(fb-fa)
          local tb=(upper-fa)/(fb-fa)
          lo=math.max(.025,math.min(ta,tb))
          hi=math.min(.975,math.max(ta,tb))
          if lo>hi then
            -- The segment cannot supply a position in the forward band;
            -- reject cheaply before building a route.
            t=nil
            stats.rejectedRange=stats.rejectedRange+1
            if traceActive then spawnTrace.reject('forward_segment_outside_window') end
          end
        else
          if fa<lower or fa>upper then
            t=nil;stats.rejectedRange=stats.rejectedRange+1
            if traceActive then spawnTrace.reject('forward_segment_outside_window') end
          end
        end
      end
    if t then
      t=radiusSample(seg,focus,lo,hi,minimum,range)
      if not t then
        stats.rejectedRange=stats.rejectedRange+1
        if traceActive then spawnTrace.reject('spawn_distance_or_direction') end
      end
    end
    local reverse=math.random(2)==1
    if forwardIntent and focus.forward then
      -- A same-direction car stays in the near-ahead flow much longer than
      -- one driving toward the player. Retain a minority of oncoming cars.
      local align=seg.fx*focus.forward.x+seg.fy*focus.forward.y
      -- V204's 83% same-direction probability (at 100% pressure) made
      -- oncoming cars unusually rare. Prefer roughly one-third opposing flow,
      -- and correct an existing oncoming shortage using live corridor counts.
      local sameChance=.58+.08*math.min(2,settings.forwardPressure/100)
      if stats.forwardOncoming<math.max(1,math.floor(stats.forwardTarget*.28+.5)) then
        sameChance=sameChance-.12
      end
      local sameFlow=math.random()<sameChance
      reverse=sameFlow and align<0 or (not sameFlow and align>=0)
    end
    if not permittedDirection(seg,reverse) then reverse=not reverse end
    -- For distant placements while the player is stopped or driving slowly,
    -- choose a road direction that approaches the player's position. The
    -- heading comes from the road itself, not the player's camera direction.
    -- Nearer off-camera spawns retain V219's original direction selection.
    if lowSpeedApproach and t then
      local anchorX=seg.ax+(seg.bx-seg.ax)*t
      local anchorY=seg.ay+(seg.by-seg.ay)*t
      local towardX,towardY=focus.x-anchorX,focus.y-anchorY
      local distanceSq=towardX*towardX+towardY*towardY
      if distanceSq>=visibleExclusionSq then
        local projected=seg.fx*towardX+seg.fy*towardY
        local preferredReverse=projected<0
        if permittedDirection(seg,preferredReverse) then
          reverse=preferredReverse
        elseif permittedDirection(seg,not preferredReverse) then
          reverse=not preferredReverse
        end
        local towardDot=(reverse and -projected or projected)/math.sqrt(distanceSq)
        if towardDot<LOW_SPEED_APPROACH_DOT and attempt<=maxAttempts-LOW_SPEED_FALLBACK_ATTEMPTS then
          -- Cheap preference: try another road before building a route.
          -- The final four attempts accept ordinary legal directions if no
          -- approaching lane exists, preserving density on one-way networks.
          t=nil
          if traceActive then spawnTrace.reject('low_speed_far_nonapproaching_deferred') end
        elseif traceActive then
          spawnTrace.decision(towardDot>=LOW_SPEED_APPROACH_DOT and
            'low_speed_far_approaching_candidate' or 'low_speed_far_outbound_fallback')
        end
      end
    end
    if t and not (reverse and failedBA or failedAB)[seg.parent] then
    if permittedDirection(seg,reverse) then
      local anchor=V.new(seg.ax+(seg.bx-seg.ax)*t,seg.ay+(seg.by-seg.ay)*t,
        seg.az+(seg.bz-seg.az)*t)
      local dir=reverse and V.new(-seg.fx,-seg.fy,0) or V.new(seg.fx,seg.fy,0)
      local distance=math.sqrt(sq(anchor.x-focus.x,anchor.y-focus.y))
      -- A 150m region must have some room for placement below 85m; still
      -- respect the camera, real road clearance, and player exclusion rules.

      -- Forward placement follows the player's actual velocity, never the
      -- camera. At <= ~7 km/h the field becomes completely omnidirectional.
      local forward=focus.forward
      local progress=forward and (anchor.x-focus.x)*forward.x+(anchor.y-focus.y)*forward.y or 0
      local bias=math.max(0,math.min(1,tonumber(focus.directionBias) or 0))
      local rejectBehind=forward and progress<-distance*.12
        and math.random() < .70*bias
      local inForwardBand=not forwardIntent or (movingForward and
        M.forwardPlacementAllowed(anchor,focus,true))
      -- Camera attention is secondary to velocity, never the sole input.
      -- Favor the central field of view when looking approximately ahead.
      -- Center-of-road weighting already occurs when frontBand is built;
      -- don't randomly discard otherwise valid slots for being off-camera.
      if distance<minimum or distance>range or rejectBehind or not inForwardBand
        or (rearDonor and progress<0)
        or not M.forwardPlacementAllowed(anchor,focus,false) then
        stats.rejectedRange=stats.rejectedRange+1
        if traceActive then spawnTrace.reject('spawn_distance_or_direction') end
      else
        -- Check secondary body clearance and every displayed camera before route construction.
        local blocked,why=M.destinationBlocked(anchor,focus,minimum,false)
        if blocked then
          if why=='player_clearance' then stats.rejectedRange=stats.rejectedRange+1
          else stats.rejectedVisible=stats.rejectedVisible+1 end
          if traceActive then spawnTrace.reject(why or 'camera_visible_inside_exclusion') end
        else
          if slotOccupied(anchor,dir,halfWidth,cars,native) then
            stats.rejectedOccupied=stats.rejectedOccupied+1
            if traceActive then spawnTrace.reject('occupied_anchor') end
          else
            local failed=reverse and failedBA or failedAB
            local parent=seg.parent
            local path,road=ai.buildRoute(anchor,dir,profile and profile.big and 450 or 900,0.35+math.random()*.2,ordinal,halfWidth,profile,false,
              reverse and seg.b or seg.a,reverse and seg.a or seg.b,budget)
            if not road then failed[parent]=true end
            if road and path and #path>=3 then
              local travel,routeError=routeDistanceAtAnchor(path,anchor)
              local pos,f,index=ai.samplePath(path,travel)
              -- A route onto a different road is not a valid placement for
              -- the selected weighted segment.
              if routeError>math.max(13,halfWidth*5+7) then
                stats.rejectedRoad=stats.rejectedRoad+1
                stats.rejectedRouteMismatch=stats.rejectedRouteMismatch+1
                if traceActive then spawnTrace.reject('route_anchor_mismatch') end
                pos=nil
              end
              -- Validate the LANE position as well as the graph midpoint.
              local valid=true
              if not pos then valid=false end
              -- A route can snap the road anchor onto a different lane.
              -- Enforce the same near-visible exclusion at the FINAL pose;
              -- distant in-frustum positions are legal regardless of heading.
              local routeDistSq=valid and sq(pos.x-focus.x,pos.y-focus.y) or 0
              if valid then
                local blocked,why=M.destinationBlocked(pos,focus,minimum,false)
                if blocked then
                  valid=false
                  if why=='player_clearance' then stats.rejectedRouteRange=stats.rejectedRouteRange+1
                  else stats.rejectedVisible=stats.rejectedVisible+1 end
                  if traceActive then spawnTrace.reject(why or 'route_position_visible_inside_exclusion') end
                end
              end
              if valid and slotOccupied(pos,f,halfWidth,cars,native) then
                valid=false
                stats.rejectedRouteOccupied=stats.rejectedRouteOccupied+1
                if traceActive then spawnTrace.reject('occupied_route_position') end
              end
              if valid and (sq(pos.x-focus.x,pos.y-focus.y)>range*range
                or not M.forwardPlacementAllowed(pos,focus,forwardIntent)
                or (rearDonor and focus.forward and
                  (pos.x-focus.x)*focus.forward.x+
                  (pos.y-focus.y)*focus.forward.y<0)) then
                valid=false;stats.rejectedRouteRange=stats.rejectedRouteRange+1
                if traceActive then spawnTrace.reject('route_position_outside_range') end
              end
              if valid then
                stats.slotSuccess=stats.slotSuccess+1
                stats.lastSlotFailure='none'
                if traceActive then spawnTrace.endSearch(traceStart,traceContext,true,nil,candidateAttempts,ordinal) end
                -- A profiler observation only; visible distant placements no
                -- longer need a special fallback or an admission cooldown.
                local visibleArrival=not initial and routeDistSq>=visibleExclusionSq
                  and cameraSeesAny(pos)
                return {path=path,pos=pos,forward=f,index=index,isRoad=true,
                  spawnDistance=travel,visibleFarAdmission=visibleArrival}
              end
              -- Keep legacy aggregate consistent for inspectors.
              if pos and not valid then stats.rejectedOccupied=stats.rejectedOccupied+1 end
            else
              stats.rejectedRoad=stats.rejectedRoad+1
              stats.rejectedRouteBuild=stats.rejectedRouteBuild+1
              if traceActive then spawnTrace.reject('route_build_failed') end
            end
          end
        end
      end
    else
      stats.rejectedRoad=stats.rejectedRoad+1
      stats.rejectedDirection=stats.rejectedDirection+1
      if traceActive then spawnTrace.reject('oneway_blocked') end
    end
    end -- sampled candidate (including low-speed preference skips)
    end -- class and road eligibility
  end
  stats.searchExhausted=stats.searchExhausted+1
  stats.lastSlotFailure='no safe slot after '..maxAttempts..' candidate attempts'
  if traceActive then
    spawnTrace.reject('search_exhausted')
    spawnTrace.endSearch(traceStart,traceContext,false,'search_exhausted',candidateAttempts,ordinal)
  end
  return nil,'No safe road slot after '..maxAttempts..' attempts'
end
-- Preserve the original rear viewport buffer in addition to the OBB test.
local function rearCameraRim(pos,cam)
  local dx,dy,dz=pos.x-cam.pos.x,pos.y-cam.pos.y,pos.z-cam.pos.z
  local depth=dx*cam.forward.x+dy*cam.forward.y+dz*cam.forward.z
  if depth< -25 then return false end
  local safeDepth=math.max(0,depth)
  local side=math.abs(dx*cam.right.x+dy*cam.right.y+dz*cam.right.z)
  local up=math.abs(dx*cam.up.x+dy*cam.up.y+dz*cam.up.z)
  return side<=safeDepth*(cam.tanH*1.35+.12)+30 and up<=safeDepth*(cam.tanV*1.35+.12)+24
end
function M.sourceOffscreen(car,rear)
  if not views.complete or views.count==0 then return false end
  local render=car.renderPose and (car._bodyVisible or car._nativeVisible) and car.renderPose
  for i=1,views.count do
    local cam=views[i]
    if lod.visible(cam,car) or (rear and rearCameraRim(car.state.pos,cam)) then return false end
    if render and (lod.visible(cam,car,nil,nil,render) or (rear and rearCameraRim(render.pos,cam))) then return false end
  end
  return true
end
function M.isLongRangeRecycleCandidate(car,focus,protectedId)
  if not car or car.dormant or car.paused or car.manualControlled or car._playerInteracted
    or car._ambientAwaitingPose or car._ambientPhaseQuarantineRequested or car._ambientEmergencyPending
    or car.id==protectedId or not car.state or not car.state.pos
    or not focus then return false end
  local p=car.state.pos
  if not M.outsidePlayerRadius(p,focus,forcedRecycleRadius(),true) then return false end
  return M.sourceOffscreen(car)
end
-- Priority source for refilling the real radius. Use soft recycling outside
-- the region only when off-camera. Prefer cars past the normal ring; never
-- steal from the protected forward corridor or an active interaction.
function M.radiusSourceCandidate(car,focus,protectedId)
  if not car or car.dormant or car.paused or car.manualControlled or car._playerInteracted
    or car._ambientAwaitingPose or car._ambientPhaseQuarantineRequested or car._ambientEmergencyPending
    or car._ambientFalling or car._overtakeEscape or car._queueBreaker

    or car.id==protectedId or not car.state or not car.state.pos or not focus then
    return false
  end
  local p=car.state.pos
  if not M.outsidePlayerRadius(p,focus,settings.range,false,normalRecycleRadius())
    and not M.surplusSource(p,focus,math.max(100,settings.range*.4)) then return false end
  if not M.sourceOffscreen(car) then return false end
  local close,approach=M.forwardRegion(p,focus)
  if close or approach then return false end
  return true
end
function M.recycleRadii() return settings.range,normalRecycleRadius(),forcedRecycleRadius() end
function M.densitySourceCandidate(car,focus,protectedId,target)
  if car.dormant or car.paused or car.manualControlled or car._playerInteracted
    or car._ambientAwaitingPose or car._ambientEmergencyPending or car.id==protectedId then return false end
  local p=car.state and car.state.pos
  if not p or not M.outsidePlayerRadius(p,focus,math.max(90,settings.range*.4),false,normalRecycleRadius()) then return false end
  if target>0 then
    local ahead,approaching=M.forwardRegion(p,focus)
    if ahead or approaching then return false end
  end
  return M.sourceOffscreen(car)
end
-- Mandatory rear recycling at >30 km/h: any ordinary ambient car beyond
-- 100m inside the wide rear wedge is eligible, but never pop an object just
-- outside the viewport. The expanded camera footprint includes an additional
-- angular and metre buffer, and requires a valid camera to make the decision.
function M.mandatoryRearCandidate(car,focus,protectedId)
  if not focus or (tonumber(focus.speedMps) or 0)<=30/3.6 or not focus.forward then return false end
  if not car or car.dormant or car.paused or car.manualControlled
    or car._playerInteracted or car._ambientAwaitingPose or car._ambientEmergencyPending
    or car._ambientPhaseQuarantineRequested or car._ambientFalling
    or car._overtakeEscape or car._queueBreaker or car.id==protectedId
    or not car.state or not car.state.pos then return false end
  local p=car.state.pos
  local dx,dy=p.x-focus.x,p.y-focus.y
  local distSq=dx*dx+dy*dy
  if not M.outsidePlayerRadius(p,focus,100,false,normalRecycleRadius()) then return false end
  local along=dx*focus.forward.x+dy*focus.forward.y
  -- Broad rear wedge (~104 degrees) rather than only a narrow line behind.
  if along>=-math.sqrt(distSq)*.12 then return false end
  return M.sourceOffscreen(car,true)
end
function M.recyclable(car,focus,protectedId,force,forwardSupply)
  if not car or car.disabled or car.dormant or car.manualControlled or car._playerInteracted
    or car._ambientAwaitingPose or car._ambientEmergencyPending or car.id==protectedId or
    car._overtakeEscape or car._queueBreaker then return false end
  local p=car.state and car.state.pos
  if not p then return false end
  -- Protect traffic already ahead, including cars approaching the forward
  -- corridor, from recycling into itself. Applies to routine retirement too.
  if settings.forwardPressure>0 and settings.density>0 then
    local close,approach=M.forwardRegion(p,focus)
    if close or approach then return false end
  end
  local threshold=force and 100 or forwardSupply and 110 or normalRecycleRadius()
  if not M.outsidePlayerRadius(p,focus,threshold,false,normalRecycleRadius()) then return false end
  if not M.sourceOffscreen(car) then return false end
  return true
end

function M._installStartupTiming(C)
  C.wrap(M,'begin','traffic.populationManager.begin',false)
  for _,key in ipairs({'refreshSafety','distributionFocus','destinationBlocked','forwardSpawningActive','setCounts'}) do
    C.wrap(M,key,'traffic.populationManager.'..key,false)
  end
  C.wrap(M,'findSlot','traffic.populationManager.findSlot',false)
  C.wrap(M,'setFocus','traffic.populationManager.setFocus',false)
  C.wrap(M,'forwardStatus','traffic.populationManager.forwardStatus',false)
  C.wrap(M,'reset','traffic.populationManager.reset',false)
  C.bind('traffic.populationManager.rebuild',rebuild,function(f) rebuild=f end,false)
  C.bind('traffic.populationManager.refreshNear',refreshNear,function(f) refreshNear=f end,false)
  C.bind('traffic.populationManager.refreshPreferences',refreshPreferences,function(f) refreshPreferences=f end,false)
  C.bind('traffic.populationManager.slotOccupied',slotOccupied,function(f) slotOccupied=f end,false)
  C.bind('traffic.populationManager.radiusSample',radiusSample,function(f) radiusSample=f end,false)
end
return M
