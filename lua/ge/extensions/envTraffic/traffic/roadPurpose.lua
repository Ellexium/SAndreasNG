-- Map-load analysis only. Rules describe equivalent directed movements, not
-- forbidden physical roads. Parking networks are a separate spawn/entry policy.
local M={}
local P = {
  searchDistance = 350, -- Branch search distance (m)
  searchStates = 600, -- Branch search state limit
  searchNodes = 70, -- Maximum path nodes
  goodTurnMax = 45, -- Preferred route maximum total turn (deg)
  lengthRatio = 1.03, -- Preferred length ratio ceiling
  timeRatio = 1.05, -- Preferred travel time ratio ceiling
  widthRatio = 0.85, -- Preferred width ratio floor
  driveSlack = 0.03, -- Preferred drivability tolerance
  speedRatio = 1.15, -- Speed superiority ratio
  driveGain = 0.08, -- Drivability superiority
  turnGain = 45, -- Minimum turning advantage (deg)
  longRatio = 1.5, -- Long detour length ratio
  longTurnGain = 25, -- Long detour turning advantage (deg)
  highwayMinLength = 60, -- Minimum same-drivability highway comparison length (m)
  highwayLengthRatio = 1.2, -- Maximum same-drivability highway detour ratio
  highwaySeparation = 15, -- Maximum same-drivability highway separation (m)
  minorGrade = 0.95, -- Upper drivability bound for minor-road evidence
  corridorGradeSlack = 0.05, -- Maximum length-weighted drivability loss in a replacement
  majorSpeed = 22, -- Minimum faster-road speed for highway connector (m/s)
  majorWidthRatio = 1.15, -- Width advantage for lower-grade highway connectors
  maxDetourRatio = 2.5, -- Maximum detour/direct length ratio
  maxSeparation = 45, -- Maximum lateral path separation (m)
  separationRatio = 0.4, -- Maximum separation relative to direct length
  parallelMaxLength = 160, -- Same-class roadside loop maximum length (m)
  parallelSeparation = 15, -- Same-class roadside loop maximum separation (m)
  parallelTurnGain = 20, -- Same-class roadside loop turning advantage (deg)
  parallelJoinGain = 10, -- Same-class roadside loop continuity advantage (deg)
  terminalMaxLength = 180, -- Maximum terminal appendage length (m)
  terminalMaxSpeed = 16.7, -- Maximum terminal appendage speed (m/s)
  terminalMaxDrive = 0.95, -- Terminal branches require lower road grade
  terminalMaxWidth = 7, -- Maximum terminal appendage width (m)
  parkingMaxNodes = 100, -- Parking cluster max nodes
  parkingMinNodes = 5, -- Parking cluster min nodes
  parkingMaxLength = 1000, -- Parking cluster max length (m)
  parkingMinorShare = 0.7, -- Minor-road length share
  parkingSpeed = 16.7, -- Minor road maximum speed (m/s)
  parkingWidth = 7, -- Minor road max width (m)
  parkingDrive = 0.95, -- Minor road drivability ceiling
  parkingNarrow = 4.5, -- Very narrow road width (m)
  parkingRadius = 25, -- Parking anchor distance (m)
  parkingZ = 3, -- Parking elevation tolerance (m)
  parkingDefs = 3, -- Minimum parking definitions
  parkingSpaces = 12, -- Minimum parking spaces
  parkingDensity = 0.06, -- Spaces per metre
  parkingCoverage = 0.5, -- Parking node coverage
}

local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local function ordered(row)
  local keys={};for k in pairs(row) do keys[#keys+1]=k end
  table.sort(keys,function(a,b)return tostring(a)<tostring(b)end);return keys
end
local function angle(a,b)
  return math.deg(math.acos(max(-1,min(1,a.fx*b.fx+a.fy*b.fy))))
end
local function push(h,v)
  local i=#h+1
  while i>1 do local p=math.floor(i/2);if h[p].length<=v.length then break end;h[i]=h[p];i=p end
  h[i]=v
end
local function pop(h)
  local first,last=h[1],table.remove(h)
  if #h>0 then
    local i=1
    while i*2<=#h do local c=i*2;if c<#h and h[c+1].length<h[c].length then c=c+1 end
      if h[c].length>=last.length then break end;h[i]=h[c];i=c end
    h[i]=last
  end
  return first
end
local function contains(path,id)
  for _,v in ipairs(path) do if v==id then return true end end
  return false
end
local function markSpawn(result,a,b,reason)
  local x=result.spawn[a] or {};result.spawn[a]=x;x[b]=reason
  local y=result.spawn[b] or {};result.spawn[b]=y;y[a]=reason
end
local function directed(nodes,policy)
  local a,u,degree,topology,fullDegree={}, {}, {}, {}, {}
  for id in pairs(nodes) do a[id]={};u[id]={};degree[id]=0;topology[id]={};fullDegree[id]=0 end
  for id,n in pairs(nodes) do
    for to in pairs(policy.junctionNeighbors(nodes,id) or {}) do
      local peer=nodes[to]
      if peer and n.pos and peer.pos then
        local l=n.links and n.links[to];local r=peer.links and peer.links[id]
        local private=(l and l.private) or (r and r.private)
        if r and r.oneWay==true and (not l or l.oneWay~=true) then l=r end
        l=l or r
        if l and not private and type(l.drivability)=='number' and l.drivability>=0 then
          local dx,dy,dz=peer.pos.x-n.pos.x,peer.pos.y-n.pos.y,peer.pos.z-n.pos.z
          local flat=sqrt(dx*dx+dy*dy);local width=policy.width(nodes,id,to)
          if flat>.001 then
            local e={length=sqrt(flat*flat+dz*dz),fx=dx/flat,fy=dy/flat,width=width,drive=l.drivability,speed=tonumber(l.speedLimit) or 0,oneWay=l.oneWay==true}
            topology[id][to]=e;fullDegree[id]=fullDegree[id]+1
            if e.drive>=0.80 and width>=2.4 then
            -- Missing lane/orientation metadata must not justify a replacement.
            local lanes=l.lanes;local sign=l.inNode==id and '+' or l.inNode==to and '-' or nil
            local count=0
            if sign and type(lanes)=='string' then for i=1,#lanes do if lanes:sub(i,i)==sign then count=count+1 end end end
            if count>0 and (not l.oneWay or sign=='+') and e.speed>0 then e.lanes=count;a[id][to]=e end
            u[id][to]=e;degree[id]=degree[id]+1
            end
          end
        end
      end
    end
  end
  return a,u,degree,topology,fullDegree
end
local function legal(a,degree,prev,via,to)
  return prev~=to and a[prev][via] and a[via][to] and (degree[via]<3 or angle(a[prev][via],a[via][to])<=105)
end
local function reach(a,degree,start,first)
  local h={{length=a[start][first].length,path={start,first}}};local visited,ends={},{};local count=0
  while #h>0 and count<P.searchStates do
    local row=pop(h);local p=row.path;local prev,via=p[#p-1],p[#p]
    local v=visited[prev];if not v then v={};visited[prev]=v end
    if not v[via] and row.length<=P.searchDistance then
      v[via]=true;count=count+1
      if not ends[via] then ends[via]=row end
      if #p<P.searchNodes then
        for _,to in ipairs(ordered(a[via])) do
          local e=a[via][to]
          if row.length+e.length<=P.searchDistance and not contains(p,to) and legal(a,degree,prev,via,to) and not (visited[via] and visited[via][to]) then
            local q={};for i=1,#p do q[i]=p[i] end;q[#q+1]=to
            push(h,{length=row.length+e.length,path=q})
          end
        end
      end
    end
  end
  return ends
end
local function metrics(a,p)
  local m={length=0,turn=0,width=math.huge,lanes=math.huge,speed=math.huge,drive=math.huge,time=0,meanDrive=0};local prev
  for i=1,#p-1 do
    local e=a[p[i]][p[i+1]]
    m.meanDrive=m.meanDrive+e.drive*e.length;m.length=m.length+e.length;m.time=m.time+e.length/e.speed
    m.width=min(m.width,e.width);m.lanes=min(m.lanes,e.lanes);m.speed=min(m.speed,e.speed);m.drive=min(m.drive,e.drive)
    if prev then m.turn=m.turn+angle(prev,e) end;prev=e
  end
  m.meanDrive=m.meanDrive/m.length
  return m
end
-- Compare full corridors, not merely costs between common endpoints.
local function separation(nodes,p,q)
  local worst=0
  for i=1,#q-1 do
    local a,b=nodes[q[i]].pos,nodes[q[i+1]].pos
    local steps=max(1,math.ceil(sqrt((b.x-a.x)^2+(b.y-a.y)^2)/8))
    for k=0,steps do
      local t=k/steps;local x,y,z=a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t,a.z+(b.z-a.z)*t
      local nearest=math.huge
      for j=1,#p-1 do
        local c,d=nodes[p[j]].pos,nodes[p[j+1]].pos
        local dx,dy,dz=d.x-c.x,d.y-c.y,d.z-c.z
        local f=max(0,min(1,((x-c.x)*dx+(y-c.y)*dy+(z-c.z)*dz)/(dx*dx+dy*dy+dz*dz)))
        nearest=min(nearest,(x-c.x-dx*f)^2+(y-c.y-dy*f)^2+(z-c.z-dz*f)^2)
      end
      worst=max(worst,nearest)
    end
  end
  return sqrt(worst)
end
local function terminal(u,degree,result)
  -- Peel terminal trees in the complete public-road graph. Evaluate the whole
  -- removed appendage before restricting origins; never block its exit.
  local left,removed,queue={}, {}, {}
  for v,n in pairs(degree) do left[v]=n;if n==1 then queue[#queue+1]=v end end
  local i=1
  while i<=#queue do
    local v=queue[i];i=i+1;removed[v]=true
    for w in pairs(u[v]) do if not removed[w] then left[w]=left[w]-1;if left[w]==1 then queue[#queue+1]=w end end end
  end
  local seen={}
  for _,seed in ipairs(queue) do if not seen[seed] then
    local members={seed};seen[seed]=true;local edges={};local length,wide,fast,grade,oneWay,gateways=0,0,0,0,false,{}
    local j=1
    while j<=#members do
      local v=members[j];j=j+1
      for w,e in pairs(u[v]) do
        if removed[w] then
          if not seen[w] then seen[w]=true;members[#members+1]=w end
        else gateways[w]=true end
        if not removed[w] or tostring(v)<tostring(w) then
          edges[#edges+1]={v,w};length=length+e.length;wide=max(wide,e.width);fast=max(fast,e.speed);grade=max(grade,e.drive);oneWay=oneWay or e.oneWay
        end
      end
    end
    local count=0;for _ in pairs(gateways) do count=count+1 end
    if count==1 and not oneWay and grade<P.terminalMaxDrive and length<=P.terminalMaxLength and wide<=P.terminalMaxWidth and fast<=P.terminalMaxSpeed then
      for _,e in ipairs(edges) do if not (result.spawn[e[1]] and result.spawn[e[1]][e[2]]) then markSpawn(result,e[1],e[2],'terminal_access') end end
    end
  end end
end
local function exclusivePath(q,u,result)
  local exclusive=#q>2
  for k=2,#q-1 do
    for w in pairs(u[q[k]]) do
      if w~=q[k-1] and w~=q[k+1] and not (result.spawn[q[k]] and result.spawn[q[k]][w]=='terminal_access') then exclusive=false;break end
    end
    if not exclusive then break end
  end
  return exclusive
end
local function dominates(nodes,a,u,degree,p,q,g,b,incoming,onward,result)
  if g.meanDrive+P.corridorGradeSlack<b.meanDrive or g.length>b.length*P.lengthRatio or g.time>b.time*P.timeRatio or g.turn>P.goodTurnMax or g.width<b.width*P.widthRatio or g.drive<b.drive-P.driveSlack or g.lanes<b.lanes then return false end
  if b.length>g.length*P.maxDetourRatio then return false end
  local exclusive=exclusivePath(q,u,result)
  local hierarchy=(g.drive>b.drive+P.driveGain) or (g.lanes>b.lanes and g.speed>b.speed*P.speedRatio and (b.drive<P.minorGrade or (g.length>=P.highwayMinLength and b.length<=g.length*P.highwayLengthRatio and separation(nodes,p,q)<=P.highwaySeparation))) or (g.width>b.width*P.majorWidthRatio and g.speed>b.speed*P.speedRatio and g.speed>=P.majorSpeed and b.drive<P.minorGrade)
  local gain=b.turn-g.turn
  if hierarchy and (gain>=P.turnGain or (g.lanes>b.lanes and g.speed>b.speed*P.speedRatio) or (b.length>g.length*P.longRatio and gain>=P.longTurnGain)) then
    return separation(nodes,p,q)<=min(P.maxSeparation,g.length*P.separationRatio+5)
  end
  -- Same-class lay-bys need stronger geometric evidence than hierarchy.
  -- They are spawn filters only: an equal-status road remains usable.
  if exclusive and g.drive<P.minorGrade and b.length<=P.parallelMaxLength and gain>=P.parallelTurnGain and b.length>=g.length*.99 then
    local best=-math.huge
    for _,from in ipairs(incoming) do if legal(a,degree,from,p[1],p[2]) and legal(a,degree,from,q[1],q[2]) then
      for _,to in ipairs(onward) do
        local pg=angle(a[from][p[1]],a[p[1]][p[2]])+angle(a[p[#p-1]][p[#p]],a[p[#p]][to])
        local bg=angle(a[from][q[1]],a[q[1]][q[2]])+angle(a[q[#q-1]][q[#q]],a[q[#q]][to])
        best=max(best,bg-pg)
      end
    end end
    if best>=P.parallelJoinGain and separation(nodes,p,q)<=P.parallelSeparation then return 'spawn_only' end
  end
  return false
end
local function branches(nodes,a,u,degree,result,topology)
  local preferredPaths={}
  for _,start in ipairs(ordered(a)) do
    if degree[start]>=3 then
      local out=ordered(a[start]);local incoming=ordered(u[start]);local reaches={}
      for i=1,#out-1 do for j=i+1,#out do
        local b,c=out[i],out[j];local shared=false
        for _,p in ipairs(incoming) do if legal(a,degree,p,start,b) and legal(a,degree,p,start,c) then shared=true;break end end
        if shared then
          reaches[b]=reaches[b] or reach(a,degree,start,b);reaches[c]=reaches[c] or reach(a,degree,start,c)
          local r,s=reaches[b],reaches[c];local common={}
          for endId,row in pairs(r) do if s[endId] then common[#common+1]={id=endId,length=row.length+s[endId].length} end end
          table.sort(common,function(x,y)if x.length==y.length then return tostring(x.id)<tostring(y.id) end;return x.length<y.length end)
          for _,entry in ipairs(common) do
            local e=entry.id;local p,q=r[e].path,s[e].path;local disjoint=true
            for k=2,#p-1 do if contains(q,p[k]) then disjoint=false;break end end
            if disjoint then
              local onward={}
              for _,to in ipairs(ordered(a[e])) do if legal(a,degree,p[#p-1],e,to) and legal(a,degree,q[#q-1],e,to) and not contains(p,to) and not contains(q,to) then onward[#onward+1]=to end end
              if #onward>0 then
                local pm,qm=metrics(a,p),metrics(a,q)
                local kind=dominates(nodes,a,topology,degree,p,q,pm,qm,incoming,onward,result)
                if not kind then
                  kind=dominates(nodes,a,topology,degree,q,p,qm,pm,incoming,onward,result)
                  if kind then p,q,pm,qm=q,p,qm,pm end
                end
                if kind then
                  preferredPaths[#preferredPaths+1]=p
                  -- A route can end just before the rejoin. Only finish
                  -- that subsection if every remaining legal forward choice
                  -- is forced. A genuine side-road exit stays available.
                  local tailStart=#q
                  for k=#q-1,2,-1 do
                    local unique=true
                    for to in pairs(a[q[k]]) do
                      if to~=q[k+1] and legal(a,degree,q[k-1],q[k],to) then unique=false;break end
                    end
                    if not unique then break end
                    tailStart=k
                  end
                  local rule={preferred=p,detour=q,preferredMetrics=pm,detourMetrics=qm,tailStart=tailStart,onward=onward}
                  if kind~='spawn_only' then
                    result.rules[#result.rules+1]=rule
                    local row=result.byStart[q[1]] or {};result.byStart[q[1]]=row;row[#row+1]=rule
                  end
                  -- Only spawn-filter the inferior branch if there is no
                  -- independent entry/exit in its interior. Never forbid turns.
                  -- High-confidence highway bypasses are poor ambient origins
                  -- even when they provide a genuine turning connection.
                  -- Keep the road and every legal access movement available.
                  local highwayBypass=kind~='spawn_only' and pm.lanes>=2 and qm.lanes==1
                    and pm.speed>=P.majorSpeed and pm.speed>qm.speed*P.speedRatio
                    and pm.width>=qm.width*1.5 and qm.turn-pm.turn>=90
                    and pm.length>=P.highwayMinLength
                  if exclusivePath(q,topology,result) or highwayBypass then
                    for k=1,#q-1 do markSpawn(result,q[k],q[k+1],'redundant_branch') end
                  end
                end
                break -- first disjoint, legally continuable rejoin
              end
            end
          end
        end
      end end
    end
  end
  return preferredPaths
end
-- Bounded articulation-component search. A parking lot must be a small
-- detached network with cycles, substantial off-street parking evidence,
-- and predominantly minor roads. Street parking cannot classify a street.
local function parking(nodes,u,degree,spots,result,topology)
  if #spots<P.parkingDefs then return end
  for _,gateway in ipairs(ordered(u)) do
    if degree[gateway]>=3 then
      local considered={}
      for _,seed in ipairs(ordered(u[gateway])) do
        if not considered[seed] then
          local members={[seed]=true};local q={seed};local i=1;local overflow=false
          while i<=#q and not overflow do
            for v in pairs(u[q[i]]) do
              if v~=gateway and not members[v] then
                members[v]=true;q[#q+1]=v
                if #q>P.parkingMaxNodes then overflow=true;break end
              end
            end
            i=i+1
          end
          for v in pairs(members) do considered[v]=true end
          if not overflow and #q>=P.parkingMinNodes then
            local exterior=false
            for v in pairs(u[gateway]) do if not members[v] then exterior=true;break end end
            if exterior then
              for _,v in ipairs(q) do for w in pairs(topology[v]) do if w~=gateway and not members[w] then exterior=false;break end end;if not exterior then break end end
            end
            if exterior then
              local length,minor,edges=0,0,0
              for _,v in ipairs(q) do for w,e in pairs(u[v]) do
                if w==gateway or (members[w] and tostring(v)<tostring(w)) then
                  length=length+e.length;edges=edges+1
                  if e.speed>0 and e.speed<=P.parkingSpeed and e.width<=P.parkingWidth and (e.drive<P.parkingDrive or e.width<P.parkingNarrow) then minor=minor+e.length end
                end
              end end
              if length<=P.parkingMaxLength and edges>#q and minor>=length*P.parkingMinorShare then
                local count,spaces=0,0;local covered={}
                for _,s in ipairs(spots) do
                  local near=false
                  for _,v in ipairs(q) do local p=nodes[v].pos
                    if abs(p.z-s.z)<=P.parkingZ and (p.x-s.x)^2+(p.y-s.y)^2<=P.parkingRadius^2 then covered[v]=true;near=true end
                  end
                  if near then count=count+1;spaces=spaces+s.amount end
                end
                local coverage=0;for _ in pairs(covered) do coverage=coverage+1 end
                if count>=P.parkingDefs and spaces>=P.parkingSpaces and spaces>=length*P.parkingDensity and coverage>=#q*P.parkingCoverage then
                  result.parking[#result.parking+1]={gateway=gateway,nodes=q,length=length,parkingDefinitions=count,parkingSpaces=spaces}
                end
              end
            end
          end
        end
      end
    end
  end
  table.sort(result.parking,function(x,y)
    if #x.nodes==#y.nodes then return tostring(x.gateway)<tostring(y.gateway) end
    return #x.nodes>#y.nodes
  end)
  local groups,owned={},{}
  for _,g in ipairs(result.parking) do
    if not owned[g.gateway] then
      groups[#groups+1]=g
      local members={};for _,v in ipairs(g.nodes) do members[v]=true;owned[v]=true end
      local entry=result.entry[g.gateway] or {};result.entry[g.gateway]=entry
      for _,v in ipairs(g.nodes) do for w in pairs(u[v]) do
        if w==g.gateway or members[w] then markSpawn(result,v,w,'parking_access') end
        if w==g.gateway then entry[v]=true end
      end end
    end
  end
  result.parking=groups
end
function M.build(nodes,policy,spots)
  local result={rules={},byStart={},spawn={},entry={},parking={}}
  local a,u,degree,topology,fullDegree=directed(nodes,policy)
  terminal(topology,fullDegree,result)
  local preferredPaths=branches(nodes,a,u,degree,result,topology)
  parking(nodes,u,degree,spots,result,topology)
  -- Do not exclude a spawn edge that is the preferred continuation of a
  -- separate rule. Parking classification is independent and higher priority.
  for _,p in ipairs(preferredPaths) do
    for i=1,#p-1 do local x,y=p[i],p[i+1];if result.spawn[x] and result.spawn[x][y]=='redundant_branch' then result.spawn[x][y]=nil;result.spawn[y][x]=nil end end
  end
  return result
end
return M
