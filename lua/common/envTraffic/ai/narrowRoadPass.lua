-- Shared pair-only road and incidental junction exemptions.
local M={}
local abs,min,max=math.abs,math.min,math.max
-- Actual graph identity, not rounded coordinates or a second global registry.
-- Interned directed keys are constructed only at route/manual-edge installation.
local function key(a,b) return #a..":"..a..b end
function M.prepare(path)
  local edges,index
  local run=0
  for i=1,#path-1 do
    local a,b=path[i],path[i+1]
    local u,v=a.roadPos,b.roadPos
    if a.roadNode and b.roadNode and u and v and not a.laneTransition and not b.laneTransition
        and a.laneCount and a.laneCount<=2 and a.laneOptions==1 and a.radius and b.radius then
      local dx,dy=v.x-u.x,v.y-u.y
      local l2=dx*dx+dy*dy
      if l2>=.01 then
        if not edges then edges,index={},{} end
        local k,rev=key(a.roadNode,b.roadNode),key(b.roadNode,a.roadNode)
        if not edges[i-1] then run=i end
        edges[i]={key=k,reverse=rev,run=run,x=u.x,y=u.y,z=u.z,dx=dx,dy=dy,
          dz=v.z-u.z,l2=l2,radius=a.radius,radiusDelta=b.radius-a.radius,side=a.opposingSide}
        index[k]=index[k] and 0 or i
      end
    end
  end
  if edges then
    for i=2,#path-1 do
      local a,b=edges[i-1],edges[i]
      if path[i].flowJunction and a and b and a.side and a.side~=0 and a.side==b.side then
        local dot=a.dx*b.dx+a.dy*b.dy
        local cross=a.dx*b.dy-a.dy*b.dx
        local lengths=math.sqrt(a.l2*b.l2)
        if dot>=.96*lengths then
          a.straightEnd=true;b.straightStart=true
        elseif dot>-.72*lengths and dot<.86*lengths and cross*a.side<-.49*lengths then
          -- Near-side movement: it does not cross the opposing through lane.
          a.turnNext=true;b.turnPrev=true
        end
      end
    end
  end
  path._narrowEdges,path._narrowIndex=edges,index
end
local function insideEdge(p,e)
  local dx,dy,l2=e.dx,e.dy,e.l2
  local ox,oy=p.x-e.x,p.y-e.y
  local k=max(0,min(1,(ox*dx+oy*dy)/l2))
  local ex,ey=ox-k*dx,oy-k*dy
  local r=e.radius+e.radiusDelta*k
  return ex*ex+ey*ey<=r*r and abs(p.z-e.z-k*e.dz)<=2.5
end
local function onEdge(car,e)
  local f=car.state.forward
  local dot=f.x*e.dx+f.y*e.dy
  return dot>0 and 2*dot*dot>=e.l2*(f.x*f.x+f.y*f.y) and insideEdge(car.state.pos,e)
end
local function far(p,x,y,z)
  local dx,dy,dz=p.x-x,p.y-y,p.z-z
  return dx*dx+dy*dy+dz*dz>=900
end
local function active(c,a)
  return a and (not c.parkedStatus or c.manualControlled or c._junctionManual) and not c.disabled and not c.paused
    and c.state.up.z>.7
end
-- Verify the same contiguous reverse corridor, at most 16 edges apart.
local function corridor(ea,ia,eb,ib,j)
  local d=j-ia
  if abs(d)>16 or ea[j].run~=ea[ia].run then return false end
  local step=d>0 and 1 or -1
  for k=1,abs(d) do
    local v=eb[ib+k*step]
    if not v or ea[j-k*step].key~=v.reverse then return false end
  end
  return true
end
local function chain(pa,ia,pb,ib,eb)
  local j=pa._narrowIndex[eb.reverse]
  if not j then return false end
  local ea,edgesB=pa._narrowEdges,pb._narrowEdges
  if j~=0 then return corridor(ea,ia,edgesB,ib,j) end
  -- Repeated directed edge: use the original bounded local search order.
  for step=1,-1,-2 do
    for n=1,16 do
      local k=ia+n*step
      local e=ea[k]
      if not e then break end
      if e.key==eb.reverse then
        if corridor(ea,ia,edgesB,ib,k) then return true end
        break
      end
    end
  end
  return false
end
local function edge(car,agent,manual)
  local p,i
  if manual then p,i=car._narrowManualPath,1
  elseif agent.routeIsRoad then p,i=agent.path,agent.pathIndex-1 end
  if p and p._narrowEdges then return p,i,p._narrowEdges[i] end
end
local function containsReverse(path,i,e,other)
  local j=path._narrowIndex[other.reverse]
  if not j then return false end
  local edges=path._narrowEdges
  if j~=0 then return abs(j-i)<=16 and edges[j].run==e.run end
  for step=-1,1,2 do
    for n=1,16 do
      local v=edges[i+n*step]
      if not v then break end
      if v.key==other.reverse then return true end
    end
  end
  return false
end
-- Do not extend ghosting to recovery, reversing, manual or non-road traffic.
local function ordinaryAI(car,agent)
  local s=car.state
  local v,f=s.moveSpeed,s.forward
  return not (car.manualControlled or car._junctionManual or car.parkedStatus or car.dormant
    or agent.reversing or (agent._recovery and agent._recovery.active))
    and v.x*f.x+v.y*f.y>=0
end
local function nearJunction(car,e)
  local p=car.state.pos
  local dx,dy=p.x-e.x,p.y-e.y
  -- Ordinary fillets are capped at 17 m; retain clearance for the body.
  local reach=17+max(car.frontExtent,car.rearExtent)
  return dx*dx+dy*dy<=reach*reach and abs(p.z-e.z)<=2.5
end
-- Reject intersecting intended lane segments even when the graph movement
-- looks compatible. The allowance is for body intrusion, not crossing paths.
local function crosses(a,b,c,d)
  local rx,ry=b.x-a.x,b.y-a.y
  local sx,sy=d.x-c.x,d.y-c.y
  local qx,qy=c.x-a.x,c.y-a.y
  local det=rx*sy-ry*sx
  if abs(det)<1e-6 then
    if abs(qx*ry-qy*rx)>1e-6 then return false end
    local l2=rx*rx+ry*ry
    if l2<1e-6 then return true end
    local u=(qx*rx+qy*ry)/l2
    local v=u+(sx*rx+sy*ry)/l2
    return max(u,v)>=0 and min(u,v)<=1
  end
  local t=(qx*sy-qy*sx)/det
  local u=(qx*ry-qy*rx)/det
  return t>=0 and t<=1 and u>=0 and u<=1
end
local function turningPast(a,pa,i,b,pb,j,other)
  local incoming,outgoing=pa._narrowEdges[i-1],pa._narrowEdges[i]
  local k
  if incoming.reverse==other.key and other.straightStart then k=j
  elseif outgoing.reverse==other.key and other.straightEnd then k=j+1
  else return false end
  if incoming.side~=other.side or not onEdge(b,other)
      or not nearJunction(a,outgoing) or not nearJunction(b,outgoing) then return false end
  local s=a.state
  local f=s.forward
  -- Mid-turn heading may be unaligned with either graph edge. Still require
  -- a forward-facing pose inside the known road corridor, not a spun-out car.
  if f.x*incoming.dx+f.y*incoming.dy<=0 and f.x*outgoing.dx+f.y*outgoing.dy<=0 then return false end
  if not insideEdge(s.pos,incoming) and not insideEdge(s.pos,outgoing) then return false end
  local ap,aq,ar=pa[i-1].pos,pa[i].pos,pa[i+1].pos
  local bp,bq,br=pb[k-1].pos,pb[k].pos,pb[k+1].pos
  return not (crosses(ap,aq,bp,bq) or crosses(ap,aq,bq,br)
    or crosses(aq,ar,bp,bq) or crosses(aq,ar,bq,br))
end
local function junctionPass(a,aa,pa,ia,ea,b,ba,pb,ib,eb)
  if not (ea.turnNext or ea.turnPrev or eb.turnNext or eb.turnPrev) then return false end
  if not ordinaryAI(a,aa) or not ordinaryAI(b,ba) then return false end
  return (ea.turnNext and turningPast(a,pa,ia+1,b,pb,ib,eb))
    or (ea.turnPrev and turningPast(a,pa,ia,b,pb,ib,eb))
    or (eb.turnNext and turningPast(b,pb,ib+1,a,pa,ia,ea))
    or (eb.turnPrev and turningPast(b,pb,ib,a,pa,ia,ea)) or false
end
function M.eligible(a,aa,b,ba,positions,focusId)
  if not active(a,aa) or not active(b,ba) then return false end
  local sa,sb=a.state,b.state
  local p,q=sa.pos,sb.pos
  local dx,dy=p.x-q.x,p.y-q.y
  if dx*dx+dy*dy>4225 or abs(p.z-q.z)>4.5 then return false end
  local am,bm=a.manualControlled or a._junctionManual,b.manualControlled or b._junctionManual
  local testing=focusId and ((am and a.id==focusId) or (bm and b.id==focusId))
  if not testing then
    if #positions==0 then return false end
    for i=1,#positions,3 do
      local x,y,z=positions[i],positions[i+1],positions[i+2]
      if not far(p,x,y,z) or not far(q,x,y,z) then return false end
    end
  end
  local pa,ia,ea=edge(a,aa,am)
  local pb,ib,eb=edge(b,ba,bm)
  if not ea or not eb then return false end
  if ea.key==eb.key then return false end
  local match=ea.key==eb.reverse
  if not match then
    if am then match=not bm and containsReverse(pb,ib,eb,ea)
    elseif bm then match=containsReverse(pa,ia,ea,eb)
    else match=chain(pa,ia,pb,ib,eb) end
  end
  if match and onEdge(a,ea) and onEdge(b,eb) then return true end
  return not testing and junctionPass(a,aa,pa,ia,ea,b,ba,pb,ib,eb)
end
local positions,untilTime,focusId
function M.setPlayers(values,now,id)
  positions,focusId=values,id;untilTime=now+.35
end
function M.workerIgnore(a,b,now)
  return positions and now<=untilTime and not a.paused and not b.paused
    and M.eligible(a.car,a.agent,b.car,b.agent,positions,focusId)
end
return M
