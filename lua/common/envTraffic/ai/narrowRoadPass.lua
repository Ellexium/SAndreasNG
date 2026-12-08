-- Pair-only VLua traffic exemption. Reverse graph edges are the road
-- identity; headings alone cannot distinguish parallel roads or junctions.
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
          dz=v.z-u.z,l2=l2,radius=a.radius,radiusDelta=b.radius-a.radius}
        index[k]=index[k] and 0 or i
      end
    end
  end
  path._narrowEdges,path._narrowIndex=edges,index
end
local function onEdge(car,e)
  local p,f=car.state.pos,car.state.forward
  local dx,dy,l2=e.dx,e.dy,e.l2
  local dot=f.x*dx+f.y*dy
  if dot<=0 or 2*dot*dot<l2*(f.x*f.x+f.y*f.y) then return false end
  local ox,oy=p.x-e.x,p.y-e.y
  local k=max(0,min(1,(ox*dx+oy*dy)/l2))
  local ex,ey=ox-k*dx,oy-k*dy
  local r=e.radius+e.radiusDelta*k
  return ex*ex+ey*ey<=r*r and abs(p.z-e.z-k*e.dz)<=2.5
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
function M.eligible(a,aa,b,ba,x,y,z,focusId)
  if not active(a,aa) or not active(b,ba) then return false end
  local sa,sb=a.state,b.state
  local p,q=sa.pos,sb.pos
  local dx,dy=p.x-q.x,p.y-q.y
  if dx*dx+dy*dy>4225 or abs(p.z-q.z)>4.5 then return false end
  local am,bm=a.manualControlled or a._junctionManual,b.manualControlled or b._junctionManual
  local testing=focusId and ((am and a.id==focusId) or (bm and b.id==focusId))
  if not testing and (not x or not far(p,x,y,z) or not far(q,x,y,z)) then return false end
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
  return match and onEdge(a,ea) and onEdge(b,eb)
end
local px,py,pz,untilTime,focusId
function M.setPlayer(x,y,z,now,id)
  px,py,pz,focusId=x,y,z,id;untilTime=now+.35
end
function M.workerIgnore(a,b,now)
  return (px or focusId) and now<=untilTime and not a.paused and not b.paused
    and M.eligible(a.car,a.agent,b.car,b.agent,px,py,pz,focusId)
end
return M
