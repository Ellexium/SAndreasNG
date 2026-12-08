-- GE road-graph route authoring and worker-report state.

local M = {}
local intersectionIndex=require("envTraffic/traffic/intersectionIndex")
local physics = require("envTraffic/physics/geRuntime")
local roadPolicy=require("envTraffic/traffic/roadPolicy")
local V = physics.V
local profiler=require("envTraffic/diagnostics/profiler")
local narrowRoadPass=require("envTraffic/ai/narrowRoadPass")

local abs = math.abs
local min = math.min
local max = math.max
local sqrt = math.sqrt

local DEFAULT_ROUTE_DISTANCE = 900
local DEFAULT_RANDOMIZATION = 0.42
local DEFAULT_CRUISE_MPS = 13.5
local MIN_CRUISE_MPS = 5.5
local MAX_CRUISE_MPS = 24.0
local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end

local function toV(v)
  if not v then return V.new() end
  return V.new(v.x or 0,v.y or 0,v.z or 0)
end

local function horizontal(v)
  local r=V.new(v.x or 0,v.y or 0,0)
  local n,l=V.norm(r)
  if l<1e-8 then return V.new(0,1,0) end
  return n
end

local function nodePosition(node)
  return node and node.pos and toV(node.pos) or nil
end

local function getLink(nodes,a,b)
  if not nodes or not a or not b then return nil end
  local na,nb=nodes[a],nodes[b]
  if not na or not nb then return nil end
  local direct,reverse=na.links and na.links[b],nb.links and nb.links[a]
  if reverse and reverse.oneWay==true and (not direct or direct.oneWay~=true) then return reverse end
  return direct or reverse
end

-- BeamNG's navigation graph stores a road centerline and (when available)
-- directional lane metadata.  Do NOT use a fixed lateral road-side offset:
-- that is neither a lane center nor necessarily a legal driving lane.
-- The map road rule is named for STEERING WHEEL location: rightHandDrive=true
-- means LEFT-side traffic, not right-side traffic.
local function roadRules()
  local rules
  if map and type(map.getRoadRules)=='function' then
    local ok,r=pcall(map.getRoadRules)
    if ok and type(r)=='table' then rules=r end
  end
  return rules and rules.rightHandDrive==true or false
end

local function directionOfLink(link,from,to)
  if type(link)~='table' then return nil end
  if link.inNode~=nil then
    if link.inNode==from then return 1 end
    if link.inNode==to then return -1 end
  end
  if link.outNode~=nil then
    if link.outNode==to then return 1 end
    if link.outNode==from then return -1 end
  end
  return nil
end

local function laneString(link,leftTraffic)
  if type(link)~='table' then return nil end
  local str=link.lanes
  if type(str)=='string' and str:match('^[%+%-]+$') and #str>0 then return str end
  -- Some map builds keep counts on the link rather than the lane string.
  local l,r=tonumber(link.lanesLeft),tonumber(link.lanesRight)
  if l and r and l>=0 and r>=0 and l+r>0 then
    l=min(12,math.floor(l));r=min(12,math.floor(r))
    if leftTraffic then return string.rep('+',l)..string.rep('-',r) end
    return string.rep('-',l)..string.rep('+',r)
  end
  return nil
end

local function segmentLane(nodes,from,to,ordinal,leftTraffic,halfWidth)
  local a,b=nodes[from],nodes[to]
  if not a or not b then return nil,'road node missing' end
  local p,q=a.pos,b.pos
  if not p or not q then return nil,'road node position missing' end
  local link=getLink(nodes,from,to)
  if not link then return nil,'road connection missing' end
  local linkDir=directionOfLink(link,from,to)
  if link.oneWay and linkDir==-1 then return nil,'route opposes one-way road' end
  local dx,dy=q.x-p.x,q.y-p.y
  local len=sqrt(dx*dx+dy*dy)
  local rx,ry=1,0
  if len>=1e-8 then rx,ry=dy/len,-dx/len end
  local width=2*min(max(0,tonumber(a.radius) or 3),max(0,tonumber(b.radius) or 3))
  if width<=0 then width=6 end
  local laneWidth=width>=6.1 and 3.05 or 2.4
  local legalSide=leftTraffic and -1 or 1
  ordinal=max(1,math.floor(tonumber(ordinal) or 1))
  local lanes=laneString(link,leftTraffic)
  local laneCount,index,offset
  local laneOptions=1
  if lanes and linkDir then
    -- Each character is a physical lane, in the link's inNode -> outNode
    -- orientation. + and - indicate its legal direction of travel.
    local wanted=linkDir==1 and '+' or '-'
    local count=0
    for i=1,#lanes do if lanes:sub(i,i)==wanted then count=count+1 end end
    if count==0 then return nil,'no legal lane for requested road direction' end
    laneCount=#lanes
    laneOptions=count
    local rank=(ordinal-1)%count+1
    if linkDir==1 then rank=count-rank+1 end
    for i=1,#lanes do
      if lanes:sub(i,i)==wanted then rank=rank-1;if rank==0 then index=i;break end end
    end
    offset=(index-(laneCount+1)*0.5)*(width/laneCount)*legalSide*linkDir
  else
    laneCount=max(1,math.floor(width/laneWidth))
    if not link.oneWay and laneCount>1 and laneCount%2==1 then laneCount=laneCount-1 end
    local sameDirectionLanes=link.oneWay and laneCount or max(1,math.floor(laneCount/2))
    local rank=(ordinal-1)%sameDirectionLanes+1
    -- Use the road center for an unmarked single-track road.  Otherwise
    -- index from the outermost legal lane toward the center of the road.
    if laneCount==1 then offset=0;index=1
    else
      local physical=width/laneCount
      offset=legalSide*(width*0.5-(rank-0.5)*physical)
      index=rank
    end
  end
  -- Keep the center of the car inside the navigable road's half-width.
  -- A vehicle-specific footprint is NOT inferred from the road metadata.
  if not halfWidth or halfWidth<=0 then return nil,'missing vehicle half-width metadata' end
  offset=clamp(offset,-max(0,width*0.5-halfWidth-0.15),max(0,width*0.5-halfWidth-0.15))
  return rx,ry,offset,index,laneCount,link,link.oneWay==true,lanes~=nil,width,laneOptions
end

local function makeLanePath(nodeIds,ordinal,nodes,leftTraffic,halfWidth)
  if not halfWidth or halfWidth<=0 then return nil,'missing vehicle half-width metadata' end
  local out,edges={},{}
  for i=1,#nodeIds-1 do
    local rx,ry,offset,lane,count,link,oneWay,explicit,width,laneOptions=segmentLane(nodes,nodeIds[i],nodeIds[i+1],ordinal,leftTraffic,halfWidth)
    if not rx then return nil,ry end
    edges[i]={rx=rx,ry=ry,offset=offset,lane=lane,count=count,link=link,oneWay=oneWay,explicit=explicit,width=width,laneOptions=laneOptions}
  end
  local legalSide=leftTraffic and -1 or 1
  local function opposed(e)
    if e.oneWay or e.count~=2 or e.offset*legalSide<=0 then return false end
    local lanes=laneString(e.link,leftTraffic)
    return not lanes or lanes:find('+',1,true) and lanes:find('-',1,true)
  end
  -- A short two-lane connector feeding one legal departure lane must not
  -- split traffic only to merge again. For shallow merges, choose the lane
  -- aligned with the departure side; retain the turning-side selection for
  -- sharper bends. The old angle gate missed shallow junction exits.
  for i=2,#edges-1 do
    local a,b,c=edges[i-1],edges[i],edges[i+1]
    local p,q=nodes[nodeIds[i]].pos,nodes[nodeIds[i+1]].pos
    local dx,dy=q.x-p.x,q.y-p.y
    if opposed(a) and b.oneWay and b.count>1 and (opposed(c) or (c.oneWay and c.count==1))
        and dx*dx+dy*dy<18*18 then
      -- Connector lanes must not pull the approach tangent back across its mouth.
      local dot=a.rx*b.rx+a.ry*b.ry
      local cross=a.rx*b.ry-a.ry*b.rx
      local best,bestExit=math.huge,math.huge
      for rank=1,b.count do
        local _,_,offset,lane=segmentLane(nodes,nodeIds[i],nodeIds[i+1],rank,leftTraffic,halfWidth)
        local delta=offset-a.offset*dot
        local reach=abs(cross)>0.25 and abs(delta/cross) or abs(delta)
        local exit=abs(offset*(b.rx*c.rx+b.ry*c.ry)-c.offset)
        if reach<best or (reach==best and exit<bestExit) then
          best,bestExit=reach,exit
          b.offset,b.lane=offset,lane
        end
      end
    elseif a.oneWay and a.count==1 and b.oneWay and b.count>1 and opposed(c)
        and dx*dx+dy*dy<18*18 then
      local cross=b.rx*c.ry-b.ry*c.rx
      local dot=b.rx*c.rx+b.ry*c.ry
      local _,_,firstOffset,firstLane=segmentLane(nodes,nodeIds[i],nodeIds[i+1],1,leftTraffic,halfWidth)
      local _,_,lastOffset,lastLane=segmentLane(nodes,nodeIds[i],nodeIds[i+1],b.count,leftTraffic,halfWidth)
      local first
      if dot>0.70 then
        first=abs(firstOffset*dot-c.offset)<=abs(lastOffset*dot-c.offset)
      else
        first=(cross<0 and firstOffset>=lastOffset) or (cross>=0 and firstOffset<=lastOffset)
      end
      if first then b.offset,b.lane=firstOffset,firstLane
      else b.offset,b.lane=lastOffset,lastLane end
    end
  end
  -- Departure clearance is authored in this same lane path, not by a
  -- competing steering controller. Restrict the outward target to marked
  -- junction mouths where a one-way approach enters a single lane per side.
  -- Hold the reserve for the first 12 m, taper it over the next 12 m at
  -- existing graph nodes. Preserve the lane count and graph topology.
  local index=intersectionIndex.get()
  local turnNodes=index and index.turnNodes
  local departure={}
  if turnNodes then
    for i=2,#edges do
      if edges[i-1].oneWay and opposed(edges[i]) and turnNodes[nodeIds[i]] then
        local distance=0
        for j=i,#edges do
          local e=edges[j]
          if not opposed(e) or distance>=24 then break end
          local available=e.width*0.5-halfWidth-0.40-abs(e.offset)
          if available>=0 then
            local reserve=min(0.8,available)
            local weight=clamp((24-distance)/12,0,1)
            departure[j]={offset=e.offset+legalSide*reserve*weight,mouth=j==i}
          end
          local p,q=nodes[nodeIds[j]].pos,nodes[nodeIds[j+1]].pos
          local dx,dy=q.x-p.x,q.y-p.y
          distance=distance+sqrt(dx*dx+dy*dy)
        end
      end
    end
  end
  for i,id in ipairs(nodeIds) do
    local node=nodes[id]
    local p=nodePosition(node)
    if not p then return nil,'road node position missing' end
    local b=edges[min(i,#edges)]
    local ox,oy=b.rx*b.offset,b.ry*b.offset
    local a=edges[i-1]
    if a and i<=#edges then
      local dot=a.rx*b.rx+a.ry*b.ry
      local cross=a.rx*b.ry-a.ry*b.rx
      local margin=max(0,max(0,tonumber(node.radius) or 3)-halfWidth-0.15)
      -- Intersect the two offset lane tangents. Averaging signed offsets at
      -- bends can place the junction waypoint on the opposing centreline.
      if abs(cross)>0.25 and dot> -0.72 then
        local along=(b.offset-a.offset*dot)/cross
        local x,y=a.rx*a.offset-a.ry*along,a.ry*a.offset+a.rx*along
        if x*x+y*y<=margin*margin then ox,oy=x,y
        else
          local scale=margin/sqrt(x*x+y*y);ox,oy=x*scale,y*scale
        end
      else
        local x,y=a.rx+b.rx,a.ry+b.ry
        local size=sqrt(x*x+y*y)
        if size>0.2 then
          x,y=x/size,y/size
          local miter=min(1.35,1/max(0.5,x*b.rx+y*b.ry))
          local distance=clamp((a.offset+b.offset)*0.5*miter,-margin,margin)
          ox,oy=x*distance,y*distance
        end
      end
      -- A clipped miter cannot move an opposed approach inward before its mouth.
      if opposed(a) and b.oneWay and (-a.ry*ox+a.rx*oy)<=0
          and (a.rx*ox+a.ry*oy)*legalSide<a.offset*legalSide then
        ox,oy=a.rx*a.offset,a.ry*a.offset
      end
    end
    local exit=departure[i]
    if exit then
      local margin=max(0,max(0,tonumber(node.radius) or 3)-halfWidth-0.40)
      local lateral=clamp(exit.offset,-margin,margin)
      -- Preserve the existing miter's longitudinal component, except at
      -- the actual mouth: anchor it to the outgoing road cross-section.
      local room=sqrt(max(0,margin*margin-lateral*lateral))
      local along=exit.mouth and 0 or clamp(-b.ry*ox+b.rx*oy,-room,room)
      ox,oy=b.rx*lateral-b.ry*along,b.ry*lateral+b.rx*along
    end
    out[i]={id=id,roadNode=tostring(id),pos=V.new(p.x+ox,p.y+oy,p.z),roadPos=p,radius=node.radius,link=i<=#edges and b.link or nil,
      lane=b.lane,laneCount=b.count,laneOptions=b.laneOptions,laneOffset=b.offset,laneExplicit=b.explicit,oneWay=b.oneWay,
      opposingSide=opposed(b) and legalSide or 0}
  end
  -- Shared immutable node order; per-car paths contain their own positions.
  out._roadNodeIds=nodeIds
  out._leftTraffic=leftTraffic
  out._laneOrdinal=ordinal
  return out
end

-- Junction location metadata is read-only. The map-wide index and its
-- road-width viewer are retained; no signal phase, reservation, checkpoint,
-- or virtual stopline is attached to a traffic route.
function M.markJunctions(path)
  if not path or not path._roadNodeIds then return false end
  local index=intersectionIndex.get()
  if not index then return false end
  local marked=false
  for i=1,#path do
    local node=path[i]
    if node then
      node.flowJunction=node.id~=nil and index.turnNodes[node.id]==true
      if node.flowJunction then marked=true end
    end
  end
  return marked
end

-- Recenter a shared graph route into each vehicle's legal driving lane.
function M.selectLanePath(path,ordinal,halfWidth)
  if not path or not path._roadNodeIds then return path end
  local ok,mapData=pcall(function() return map and map.getMap and map.getMap() end)
  local nodes=ok and mapData and mapData.nodes
  if not nodes then return path end
  local selected=makeLanePath(path._roadNodeIds,ordinal or 1,nodes,path._leftTraffic,halfWidth)
  return selected or path
end

-- Manual VLua cars have no advancing navigation cursor. Sample the nearest
-- authored edge only at the existing bridge rate cadence; never route them.
function M.narrowManualRoad(car)
  if not map or not map.findClosestRoad or not map.getMap then return nil end
  local s=car.state
  local p,f=s.pos,s.forward
  local ok,a,b=pcall(map.findClosestRoad,vec3(p.x,p.y,p.z))
  if not ok or not a or not b then return nil end
  local data=map.getMap()
  local nodes=data and data.nodes
  local na,nb=nodes and nodes[a],nodes and nodes[b]
  if not na or not nb then return nil end
  local u,v=na.pos,nb.pos
  if not u or not v or not na.radius or not nb.radius then return nil end
  if (v.x-u.x)*f.x+(v.y-u.y)*f.y<0 then a,b=b,a;na,nb=nb,na end
  local cached=car._narrowManualPath
  if cached and cached[1].id==a and cached[2].id==b then return cached end
  local left=roadRules()
  local rx,_,_,_,count,_,oneWay,_,_,options=segmentLane(nodes,a,b,1,left,car.halfWidth)
  if not rx or oneWay or count>2 or options~=1 then return nil end
  local reverseRx,_,_,_,reverseCount,_,_,_,_,reverseOptions=segmentLane(nodes,b,a,1,left,car.halfWidth)
  if not reverseRx or reverseCount>2 or reverseOptions~=1 then return nil end
  local path={{id=a,roadNode=tostring(a),roadPos=na.pos,radius=na.radius,laneCount=count,laneOptions=1},
    {id=b,roadNode=tostring(b),roadPos=nb.pos,radius=nb.radius,laneCount=count,laneOptions=1}}
  narrowRoadPass.prepare(path)
  return path
end

function M.straightPath(pos,forward,length)
  local f=horizontal(forward)
  local out={}
  local spacing=35
  -- Unknown roads have no verified lane boundaries or legal direction.
  for d=0,length,spacing do out[#out+1]={id=nil,pos=V.add(pos,V.mul(f,d)),radius=4,link=nil} end
  return out
end

-- The old assigned graph identifies the road the car is ACTUALLY on.
-- Proximity to a new graph edge alone never grants a heavy-vehicle exception.
function M.currentRoadEdge(path,pathIndex,pos,forward)
  if not path or not path._roadNodeIds or not pos then return nil end
  local ids=path._roadNodeIds
  if not map or not map.getMap then return nil end
  local data=map.getMap()
  if not data or not data.nodes then return nil end
  local nodes=data.nodes
  local index=path[pathIndex or 2]
  local i=max(1,min(#ids-1,(index and index._graphIndex or pathIndex or 2)-2))
  local best,bestDist=nil,math.huge
  for j=i,min(#ids-1,i+4) do
    local na,nb=nodes[ids[j]],nodes[ids[j+1]]
    if not na or not nb then return nil end
    local a,b=na.pos,nb.pos
    local x,y=b.x-a.x,b.y-a.y
    local len=x*x+y*y
    if len>1 and (not forward or x*forward.x+y*forward.y>0) then
      local t=clamp(((pos.x-a.x)*x+(pos.y-a.y)*y)/len,0,1)
      local dx,dy=pos.x-a.x-t*x,pos.y-a.y-t*y
      local dz=abs(pos.z-a.z-t*(b.z-a.z))
      local d=dx*dx+dy*dy+max(0,dz-3)^2*4
      if d<bestDist then best,bestDist={a=ids[j],b=ids[j+1],k=j},d end
    end
  end
  if bestDist<=25 then return best end
end

-- Resolve the current physical lane from the directed graph, not car ID.
-- Explicit direction metadata is required for adaptive lane changes.
local function laneContext(path,pathIndex,pos,forward,halfWidth)
  local edge=M.currentRoadEdge(path,pathIndex,pos,forward)
  if not edge then return end
  local nodes=map.getMap().nodes
  local ids=path._roadNodeIds
  local k=edge.k
  local a,b=nodes[edge.a].pos,nodes[edge.b].pos
  local rx,ry,_,_,_,link,_,explicit,_,options=segmentLane(nodes,edge.a,edge.b,1,path._leftTraffic,halfWidth)
  local direction=link and directionOfLink(link,edge.a,edge.b)
  if not rx or not explicit or not direction then return end
  local fx,fy=-ry,rx
  local lateral=(pos.x-a.x)*rx+(pos.y-a.y)*ry
  local laneList,nearest,best={},nil,math.huge
  for rank=1,options do
    local _,_,offset,lane=segmentLane(nodes,edge.a,edge.b,rank,path._leftTraffic,halfWidth)
    local item={rank=rank,offset=offset,lane=lane}
    laneList[#laneList+1]=item
    local d=abs(lateral-offset)
    if d<best then nearest,best=item,d end
  end
  if not nearest then return end
  return {nodes=nodes,ids=ids,k=k,a=a,b=b,fx=fx,fy=fy,
    lateral=lateral,nearest=nearest,lanes=laneList}
end
function M.continuationOrdinal(car,atEnd)
  local path=car.ai.path
  if not atEnd then
    local c=laneContext(path,car.ai.pathIndex,car.state.pos,car.state.forward,car.halfWidth)
    if c and #c.lanes>1 then return c.nearest.rank end
  end
  return path._laneOrdinal or car.id
end

-- Author a lane path, not a second collision planner. The ordinary worker
-- follows the installed geometry and owns all driving clearance decisions.
local function transitionPath(car,c,path,rank,target)
  local pos=car.state.pos
  local delta=abs(c.lateral-target.offset)
  local distance=max(car.frontExtent+car.rearExtent,2*delta)
  local out={_roadNodeIds=path._roadNodeIds,_leftTraffic=path._leftTraffic,_laneOrdinal=rank}
  local startAlong=clamp((pos.x-c.a.x)*c.fx+(pos.y-c.a.y)*c.fy,0,sqrt((c.b.x-c.a.x)^2+(c.b.y-c.a.y)^2))
  -- Determine the available consecutive legal lane span. Short spans shorten
  -- the blend rather than refusing the maneuver; do not invent graph edges.
  local available=0
  for i=1,#path-1 do
    local a,b=c.nodes[path._roadNodeIds[i]].pos,c.nodes[path._roadNodeIds[i+1]].pos
    local rx,ry,offset,lane,_,_,_,explicit=segmentLane(c.nodes,path._roadNodeIds[i],path._roadNodeIds[i+1],rank,path._leftTraffic,car.halfWidth)
    local _,_,sourceOffset,sourceLane=segmentLane(c.nodes,path._roadNodeIds[i],path._roadNodeIds[i+1],c.nearest.rank,path._leftTraffic,car.halfWidth)
    if not rx or not explicit or abs(lane-sourceLane)~=1 or abs(offset-sourceOffset)<0.1 or path[i].lane~=lane then break end
    local len=sqrt((b.x-a.x)^2+(b.y-a.y)^2)
    if len<0.001 then break end
    available=available+len-(i==1 and startAlong or 0)
    if available>=distance then break end
  end
  if available<=0.001 then return nil end
  distance=min(distance,available)
  local traveled=0
  for i=1,#path-1 do
    local a,b=c.nodes[path._roadNodeIds[i]].pos,c.nodes[path._roadNodeIds[i+1]].pos
    local rx,ry,offset=segmentLane(c.nodes,path._roadNodeIds[i],path._roadNodeIds[i+1],rank,path._leftTraffic,car.halfWidth)
    local len=sqrt((b.x-a.x)^2+(b.y-a.y)^2)
    local from=i==1 and startAlong or 0
    local to=min(len,from+distance-traveled)
    local steps=max(1,math.ceil((to-from)/2.5))
    for step=(i==1 and 0 or 1),steps do
      local at=from+(to-from)*step/steps
      local t=at/len
      local u=clamp((traveled+at-from)/distance,0,1)
      local lateral=c.lateral+(offset-c.lateral)*u*u*(3-2*u)
      local x,y,z=a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t,a.z+(b.z-a.z)*t
      local p=path[i]
      local real=step>0 and abs(at-len)<0.001
      local q=real and path[i+1] or {link=p.link,radius=p.radius+(path[i+1].radius-p.radius)*t,
        lane=p.lane,laneCount=p.laneCount,laneOptions=p.laneOptions,laneOffset=offset,oneWay=p.oneWay,opposingSide=p.opposingSide,roadPos=V.new(x,y,z)}
      q.pos=V.new(x+rx*lateral,y+ry*lateral,z)
      q._graphIndex=real and i+1 or i
      q.laneTransition=true
      if #out==0 then q.pos=V.new(pos.x,pos.y,z);q.id=path[1].id end
      out[#out+1]=q
    end
    traveled=traveled+to-from
    if traveled>=distance-0.001 then
      out[#out].laneTransition=nil
      for j=(to>=len-0.001 and i+2 or i+1),#path do
        path[j]._graphIndex=j;out[#out+1]=path[j]
      end
      return out
    end
  end
end

function M.adaptLane(car,budget,allowChange,source,pathIndex)
  local old=source or car.ai.path
  local s=car.state
  local c=laneContext(old,pathIndex or car.ai.pathIndex,s.pos,s.forward,car.halfWidth)
  if not c or #c.lanes<2 then return nil,false,'lane_geometry_incompatible' end
  local assigned=old[c.k].lane
  if old[1]._graphIndex then
    for _,p in ipairs(old) do
      if p._graphIndex==c.k and p.id==c.ids[c.k] then assigned=p.lane;break end
    end
  end
  local ids={}
  for i=c.k,#c.ids do ids[#ids+1]=c.ids[i] end
  local function select(v,adopt)
    local path=makeLanePath(ids,v.rank,c.nodes,old._leftTraffic,car.halfWidth)
    if not path or path[1].lane~=v.lane then return end
    M.markJunctions(path)
    if not adopt then path=transitionPath(car,c,path,v.rank,v) end
    if path then
      budget.remaining=budget.remaining-1
      return path,true,nil,adopt and 'lane_adoption' or 'lane_change'
    end
  end
  if c.nearest.lane~=assigned then
    local path,ok,err,action=select(c.nearest,true)
    if path then return path,ok,err,action end
  end
  if not allowChange then return nil,false,'lane_external_not_head_on' end
  for _,v in ipairs(c.lanes) do
    if abs(v.lane-c.nearest.lane)==1 then
      local path,ok,err,action=select(v,false)
      if path then return path,ok,err,action end
    end
  end
  return nil,false,'lane_geometry_incompatible'
end

-- Reject immediate backtracks and near-identical turnbacks at junctions.
local function reversalAt(nodes,a,b,c)
  if a==c then return 'immediate road-link backtrack' end
  local p,q,r=nodes[a] and nodes[a].pos,nodes[b] and nodes[b].pos,nodes[c] and nodes[c].pos
  if p and q and r then
    local ax,ay=q.x-p.x,q.y-p.y
    local bx,by=r.x-q.x,r.y-q.y
    local al,bl=sqrt(ax*ax+ay*ay),sqrt(bx*bx+by*by)
    if al>0.5 and bl>0.5 and (ax*bx+ay*by)/(al*bl)< -0.90 then
      if (p.x-r.x)^2+(p.y-r.y)^2<9 then return 'sharp road-graph junction reversal' end
      local links=nodes[b].links
      local degree=0
      if links then for _ in pairs(links) do
        degree=degree+1
        if degree>=3 then return 'sharp road-graph junction reversal' end
      end end
    end
  end
end
local function routeReversal(nodeIds,nodes)
  for i=2,#nodeIds-1 do
    local reason=reversalAt(nodes,nodeIds[i-1],nodeIds[i],nodeIds[i+1])
    if reason then return true,reason end
  end
  return false
end

local function randomPath(graph,node,dir,distance,randomization)
  local t,g=profiler.begin(true)
  local ok,path=pcall(graph.getRandomPathG,graph,node,dir,distance,randomization,1,false)
  profiler.finish('routing.graph',t,g,1)
  return ok,path
end
local function measuredLanePath(ids,ordinal,nodes,leftTraffic,halfWidth)
  local t,g=profiler.begin(true)
  local lane,err=makeLanePath(ids,ordinal,nodes,leftTraffic,halfWidth)
  profiler.finish('routing.laneGeometry',t,g,#ids)
  return lane,err
end
-- One native proposal supplies preferences, not authority. The bounded search
-- extends only legal directed edges and backtracks from non-continuable ends.
local ROUTE_SEARCH_LIMIT=192
local ROUTE_NODE_LIMIT=128
local MIN_SHORT_ROUTE_METERS=60
local function legalContinuation(nodes,n1,n2,pos,proposal,distance,randomization,ordinal,leftTraffic,halfWidth,profile,allowCurrentNarrow,forced,classification)
  local ids={n1,n2}
  local nextNarrow
  if not forced then
    local narrow=roadPolicy.narrowStart(profile,ids,allowCurrentNarrow)
    local ok,reason,carry=roadPolicy.edgeAllowed(profile,nodes,n1,n2,narrow,true)
    if not ok then return nil,reason end
    nextNarrow=carry
  end
  local rx,err=segmentLane(nodes,n1,n2,ordinal,leftTraffic,halfWidth)
  if not rx then return nil,err end
  local a,b=nodes[n1].pos,nodes[n2].pos
  local dx,dy=b.x-a.x,b.y-a.y
  local firstLen=sqrt(dx*dx+dy*dy)
  local along=firstLen>0 and clamp(((pos.x-a.x)*dx+(pos.y-a.y)*dy)/firstLen,0,firstLen) or 0
  local frames={[2]={length=firstLen,narrow=nextNarrow}}
  local depth=2
  local lastError='no_legal_forward_continuation'
  local expansions=0
  local errorFrom,errorTo
  while depth>=2 do
    local frame=frames[depth]
    if not frame.options then
      local previous,current=ids[depth-1],ids[depth]
      local p,q=nodes[previous].pos,nodes[current].pos
      local ix,iy=q.x-p.x,q.y-p.y
      local il=sqrt(ix*ix+iy*iy)
      local options={}
      local preferred=proposal and proposal[depth-1]==current and proposal[depth]
      for nextId in pairs(roadPolicy.junctionNeighbors(nodes,current) or {}) do
        local target=nodes[nextId]
        if nextId~=previous and nextId~=current and target and target.pos then
          local reverse=target.links and target.links[current]
          local direct=nodes[current].links and nodes[current].links[nextId]
          local allowed,why,carry
          if forced then
            allowed=(direct or reverse)~=nil
          else
            why=reversalAt(nodes,previous,current,nextId)
            if not why then allowed,why=roadPolicy.turnAllowed(nodes,previous,current,nextId) end
            if allowed then
              allowed,why,carry=roadPolicy.edgeAllowed(profile,nodes,current,nextId,frame.narrow,false)
            end
          end
          if allowed and not forced and classification.entry[current] and classification.entry[current][nextId] then
            allowed=false;why='parking_access_entry'
          end
          if allowed and ((direct and direct.private) or (reverse and reverse.private)) then
            allowed=false;why='private_road'
          elseif allowed then
            local link=getLink(nodes,current,nextId)
            local drive=tonumber(link.drivability)
            if drive and (drive<0 or (forced and drive==0)) then
              allowed=false;why='disabled_road'
            end
          end
          if allowed then
            local lane,laneError=segmentLane(nodes,current,nextId,ordinal,leftTraffic,halfWidth)
            allowed=lane~=nil;why=laneError
          end
          if allowed then
            local tx,ty=target.pos.x-q.x,target.pos.y-q.y
            local len=sqrt(tx*tx+ty*ty)
            local dot=il>0 and len>0 and (ix*tx+iy*ty)/(il*len) or 0
            options[#options+1]={id=nextId,length=len,narrow=carry,
              score=(nextId==preferred and 4 or 0)+dot*(1-randomization)+math.random()*randomization}
          elseif why then
            lastError,errorFrom,errorTo=why,current,nextId
          end
        end
      end
      table.sort(options,function(x,y)
        if x.score~=y.score then return x.score>y.score end
        return tostring(x.id)<tostring(y.id)
      end)
      frame.options=options;frame.cursor=1
      -- Normal routes require a new edge and a legal onward movement.
      if depth>=3 and frame.length-along>=distance and (#options>0 or forced) then return ids end
      -- A stranded vehicle may take a short real road even if it has no onward
      -- branch. Normal routing continues to reject such endpoints.
      if forced and depth>=3 and #options==0 and frame.length-along>3 then return ids end
    end
    local choice=frame.options[frame.cursor]
    if not choice then
      ids[depth]=nil;frames[depth]=nil;depth=depth-1
    elseif expansions>=ROUTE_SEARCH_LIMIT or depth>=ROUTE_NODE_LIMIT then
      -- Only retain a prefix with an untried legal onward movement.
      for i=depth,3,-1 do
        local prior=frames[i]
        if prior.length-along>=MIN_SHORT_ROUTE_METERS and prior.options[prior.cursor] then
          for j=depth,i+1,-1 do ids[j]=nil end
          return ids
        end
      end
      return nil,'route_search_limit: '..lastError
    else
      frame.cursor=frame.cursor+1
      expansions=expansions+1
      depth=depth+1
      ids[depth]=choice.id
      frames[depth]={length=frame.length+choice.length,narrow=choice.narrow}
    end
  end
  if errorFrom then lastError=lastError..' ['..tostring(errorFrom)..' -> '..tostring(errorTo)..']' end
  return nil,lastError
end

function M.buildTargetRoute(pos,target,halfWidth)
  local ids=map.getPointToPointPath(vec3(pos.x,pos.y,pos.z),vec3(target.x,target.y,target.z),0.25,1000,1,1000,1,1)
  if not ids or #ids<2 then return nil end
  local nodes=map.getMap().nodes
  if halfWidth then return measuredLanePath(ids,1,nodes,roadRules(),halfWidth) end
  local path={}
  for i=1,#ids do
    local p=nodePosition(nodes[ids[i]])
    if not p then return nil end
    path[i]={pos=p,radius=tonumber(nodes[ids[i]].radius)}
  end
  return path
end

function M.buildRoute(pos,forward,distance,randomization,ordinal,halfWidth,profile,allowCurrentNarrow,startA,startB,budget,forceAtEnd)
  distance=distance or DEFAULT_ROUTE_DISTANCE
  randomization=randomization or DEFAULT_RANDOMIZATION
  if not map or not map.getMap or not map.getGraphpath or (not startA and not map.findClosestRoad) then
    return nil,false,'navigation API unavailable'
  end
  local n1,n2=startA,startB
  if not n1 then
    local ok
    ok,n1,n2=pcall(map.findClosestRoad,vec3(pos.x,pos.y,pos.z))
    if not ok or not n1 or not n2 then return nil,false,'no nearby navigation road' end
  end
  local mapData=map.getMap()
  local nodes=mapData and mapData.nodes
  if not nodes or not nodes[n1] or not nodes[n2] then return nil,false,'closest road nodes missing' end
  local p1,p2=nodePosition(nodes[n1]),nodePosition(nodes[n2])
  if not p1 or not p2 then return nil,false,'closest road positions missing' end
  local f=horizontal(forward)
  if startA and not getLink(nodes,n1,n2) then return nil,false,'selected road connection missing' end
  if not startA then
    local seg=horizontal(V.sub(p2,p1))
    if V.dot(seg,f)<0 then n1,n2=n2,n1 end
    local initial=getLink(nodes,n1,n2)
    if initial and initial.oneWay and directionOfLink(initial,n1,n2)==-1 then n1,n2=n2,n1 end
  end
  local graph=map.getGraphpath()
  if not graph or not graph.getRandomPathG then return nil,false,'graph path generator unavailable' end
  if budget then
    if budget.remaining<=0 then return nil,false,'route budget exhausted' end
    budget.remaining=budget.remaining-1
  end
  local leftTraffic=roadRules()
  local okPath,proposal=randomPath(graph,n2,vec3(f.x,f.y,f.z),max(80,distance-30),clamp(randomization,0,1))
  if not okPath or type(proposal)~='table' or proposal[1]~=n2 then proposal=nil end
  local classification=roadPolicy.purpose(nodes)
  local t,g=profiler.begin(true)
  local ids,reason=legalContinuation(nodes,n1,n2,pos,proposal,distance,clamp(randomization,0,1),
    ordinal or 1,leftTraffic,halfWidth,profile,allowCurrentNarrow,false,classification)
  local forced=false
  local forcedReason
  if not ids and forceAtEnd then
    forcedReason=reason
    -- Same proposal and budget; bounded emergency search only at a stopped
    -- endpoint. Road width, drivability class and sharp turns are advisory.
    ids,reason=legalContinuation(nodes,n1,n2,pos,proposal,120,0,ordinal or 1,
      leftTraffic,halfWidth,profile,allowCurrentNarrow,true)
    forced=ids~=nil
  end
  profiler.finish('routing.policy',t,g,ids and #ids or 0)
  if not ids then return nil,false,reason end
  if not forced then
    local simplified=roadPolicy.simplifyAmbient(ids,nodes,profile,classification)
    -- Preserve the existing reversal checks on newly joined route edges.
    if simplified~=ids and not routeReversal(simplified,nodes) then ids=simplified end
  end
  local lane,err=measuredLanePath(ids,ordinal or 1,nodes,leftTraffic,halfWidth)
  if not lane then return nil,false,err end
  M.markJunctions(lane)
  return lane,true,nil,forced,forcedReason
end

-- Detours retain the verified road edge and branch at a reachable turn.
local function segmentDistanceSq(px,py,a,b)
  local dx,dy=b.x-a.x,b.y-a.y
  local l=dx*dx+dy*dy
  local t=l>0.001 and clamp(((px-a.x)*dx+(py-a.y)*dy)/l,0,1) or 0
  return (px-a.x-dx*t)^2+(py-a.y-dy*t)^2
end

-- A route request is *not* a license to enter an occupied road. Reject a
-- candidate whose first new branch runs through the actual stuck vehicle.
local function candidateObstructed(nodes,from,to,blocker,margin)
  if not blocker or not blocker.pos then return false end
  local a,b=nodePosition(nodes[from]),nodePosition(nodes[to])
  if not a or not b or abs((blocker.pos.z or 0)-(a.z or 0))>3.4 then return false end
  local r=max(2.7,(blocker.halfWidth or 1.1)+(margin or 1.1)+0.65)
  return segmentDistanceSq(blocker.pos.x,blocker.pos.y,a,b)<r*r
end

function M.buildDetourRoute(oldPath,pathIndex,pos,forward,ordinal,halfWidth,profile,blocker,history,budget,attemptOffset,car,allowLaneChange)
  if not oldPath or not oldPath._roadNodeIds or not pos then
    return nil,false,'no_authoritative_route_for_detour'
  end
  if not map or not map.getMap or not map.getGraphpath then
    return nil,false,'navigation_API_unavailable'
  end
  local data=map.getMap()
  local nodes=data and data.nodes
  local graph=map.getGraphpath()
  if not nodes or not graph or not graph.getRandomPathG then
    return nil,false,'graph_unavailable'
  end
  local edge=M.currentRoadEdge(oldPath,pathIndex,pos)
  if not edge then return nil,false,'current_road_edge_unverified' end
  local ids=oldPath._roadNodeIds
  local k=edge.k
  local prefix={ids[k],ids[k+1]}
  local branchIndex=k+1
  local travel=0
  local current=ids[branchIndex]
  local leftTraffic=roadRules()
  -- Branch at the first junction ahead. A branch far beyond the stopped car
  -- cannot help it, and a random new path from a different graph edge is unsafe.
  for look=0,3 do
    local options={}
    local previous=prefix[#prefix-1]
    local oldNext=ids[branchIndex+1]
    local node=nodes[current]
    if node then
      for nextId in pairs(roadPolicy.junctionNeighbors(nodes,current) or {}) do
        if nextId~=previous and nextId~=oldNext and nodes[nextId] then
          local turn=segmentLane(nodes,current,nextId,ordinal or 1,leftTraffic,halfWidth)
          if turn then
            local pa,pb,pc=nodePosition(nodes[previous]),nodePosition(node),nodePosition(nodes[nextId])
            if pa and pb and pc then
              local ax,ay=pb.x-pa.x,pb.y-pa.y
              local bx,by=pc.x-pb.x,pc.y-pb.y
              local al,bl=sqrt(ax*ax+ay*ay),sqrt(bx*bx+by*by)
              if al>1 and bl>1 then
                local dot=(ax*bx+ay*by)/(al*bl)
                local key=tostring(current)..'>'..tostring(nextId)
                local legalTurn=roadPolicy.turnAllowed(nodes,previous,current,nextId)
                local obstructed=candidateObstructed(nodes,current,nextId,blocker,halfWidth)
                if legalTurn and not (history and history[key])
                  and (not obstructed or (car and dot>0.90)) then
                  -- Prefer a straight through movement, especially where the
                  -- old route was an impossible turning conflict like #31.
                  options[#options+1]={id=nextId,score=dot,key=key,dir={x=bx/bl,y=by/bl},obstructed=obstructed}
                end
              end
            end
          end
        end
      end
    end
    table.sort(options,function(a,b)
      if a.score~=b.score then return a.score>b.score end
      return a.key<b.key
    end)
    local bestError='alternate_branches_rejected'
    for option=1,#options do
      local choice=options[(option-1+(attemptOffset or 0))%#options+1]
      -- Continuation begins beyond the new movement: never splice unrelated
      -- edges or accept A->B->A, even when randomization is increased.
      for attempt=1,2 do
        if budget then
          if budget.remaining<=0 then return nil,false,bestError end
          budget.remaining=budget.remaining-1
        end
        local ok,continuation=randomPath(graph,choice.id,
            vec3(choice.dir.x,choice.dir.y,0),max(220,900-travel),
            0.36+((attempt+(attemptOffset or 0)-1)%2+1)*0.19)
        if ok and type(continuation)=='table' and #continuation>=2 and continuation[1]==choice.id then
          local nextIds={}
          for i=1,#prefix do nextIds[#nextIds+1]=prefix[i] end
          nextIds[#nextIds+1]=choice.id
          for i=2,#continuation do nextIds[#nextIds+1]=continuation[i] end
          local backwards,why=routeReversal(nextIds,nodes)
          if not backwards then
            local allowed,validation=roadPolicy.validateNodes(profile,nextIds,nodes,edge)
            local lane,reason
            if allowed then lane,reason=measuredLanePath(nextIds,ordinal or 1,nodes,leftTraffic,halfWidth) end
            if lane then
              M.markJunctions(lane)
              local action
              if choice.obstructed then
                -- A road-centre blocker need not occupy both legal lanes.
                -- An alternate branch can use another legal lane; the
                -- normal driving controller owns collision avoidance.
                local adapted,okLane,why,kind=M.adaptLane(car,{remaining=1},allowLaneChange,lane,2)
                if okLane then lane,action=adapted,kind
                else lane=nil;bestError=why end
              end
              if lane then
                return lane,true,nil,{from=current,to=choice.id,oldNext=oldNext,
                  turnDot=choice.score,branchDistance=travel,attempts=attempt},action
              end
            else bestError=validation or reason or 'detour_lane_geometry_rejected' end
          else bestError=why or 'detour_reversal_rejected' end
        end
      end
    end
    if #options>0 then return nil,false,bestError end
    -- Follow the existing road only to a nearby junction, NEVER past the
    -- obstructing physical vehicle on the current approach.
    local nextId=ids[branchIndex+1]
    if not nextId or not nodes[nextId] then break end
    local a,b=nodePosition(nodes[current]),nodePosition(nodes[nextId])
    if not a or not b then break end
    local gap=sqrt((b.x-a.x)^2+(b.y-a.y)^2)
    if travel+gap>58 then break end
    if blocker and blocker.pos and segmentDistanceSq(blocker.pos.x,blocker.pos.y,a,b)
        < ((blocker.halfWidth or 1.1)+(halfWidth or 1.1)+0.8)^2 then break end
    prefix[#prefix+1]=nextId
    travel=travel+gap;branchIndex=branchIndex+1;current=nextId
  end
  return nil,false,'no_reachable_alternate_junction_before_blockage'
end

function M.sameObstructedMovement(old,oldIndex,new,pos,forward)
  local a=M.currentRoadEdge(old,oldIndex,pos,forward)
  local b=M.currentRoadEdge(new,2,pos,forward)
  if not a or not b or a.a~=b.a or a.b~=b.b then return false end
  if old[1]._graphIndex then return false end -- active transition has its own geometry
  local oldIds,newIds=old._roadNodeIds,new._roadNodeIds
  for i=0,2 do
    local x,y=old[a.k+i],new[b.k+i]
    if oldIds[a.k+i]~=newIds[b.k+i] or not x or not y
        or (x.pos.x-y.pos.x)^2+(x.pos.y-y.pos.y)^2>0.25^2 then return false end
  end
  return true
end

local function samplePath(path,distance)
  if not path or #path==0 then return V.new(),V.new(0,1,0),1 end
  if #path==1 then return V.copy(path[1].pos),V.new(0,1,0),1 end
  local remain=max(0,distance or 0)
  for i=1,#path-1 do
    local a,b=path[i].pos,path[i+1].pos
    local d=V.sub(b,a)
    local f,l=V.norm(d)
    if l>1e-6 then
      if remain<=l then return V.add(a,V.mul(f,remain)),f,i+1 end
      remain=remain-l
    end
  end
  local a,b=path[#path-1].pos,path[#path].pos
  return V.copy(b),horizontal(V.sub(b,a)),#path
end
M.samplePath=samplePath

function M.newAgent(path,pathIndex,opts)
  opts=opts or {}
  return {
    path=path,
    pathIndex=clamp(pathIndex or 2,2,max(2,#(path or {}))),
    cruiseMps=clamp(opts.cruiseMps or DEFAULT_CRUISE_MPS,MIN_CRUISE_MPS,MAX_CRUISE_MPS),
    routeIsRoad=(not not opts.routeIsRoad),
    routeError=opts.routeError,
    lastAllowedSpeed=0,
    lastProximity=1,
    braking=false,
    passDecisionCode=0,
  }
end


function M._installStartupTiming(C)
  C.wrap(M,'buildRoute','ai.driver.buildRoute',false)
  C.wrap(M,'selectLanePath','ai.driver.selectLanePath',false)
  C.wrap(M,'markJunctions','ai.driver.markJunctions',false)
  C.wrap(M,'newAgent','ai.driver.newAgent',false)
  C.wrap(M,'samplePath','ai.driver.samplePath',false)
  C.bind('ai.driver.makeLanePath',makeLanePath,function(f) makeLanePath=f end,false)
  C.bind('ai.driver.legalContinuation',legalContinuation,function(f) legalContinuation=f end,false)
  C.bind('ai.driver.randomPath',randomPath,function(f) randomPath=f end,false)
end
return M
