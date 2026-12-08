-- V197: common, read-only navigation intersection index for fleet routes and
-- road-width debug. Built once per BeamNG map graph, never in the 30 Hz loop.
-- Does not modify BeamNG's map nodes, route edges or the traffic physics.
local M={}
local cachedNodes,cached=nil,nil
local abs,sqrt,min,max=math.abs,math.sqrt,math.min,math.max
local floor,sort=math.floor,table.sort
local CROSS_CELL=48
local MERGE_CELL=9
local Z_TOLERANCE=2.5
local MERGE_DISTANCE=7
local function pairKey(a,b)
  a,b=tostring(a),tostring(b)
  return a<b and (a..'|'..b) or (b..'|'..a)
end
local function position(n)
  if not n or not n.pos then return nil end
  return {x=n.pos.x,y=n.pos.y,z=n.pos.z or 0}
end
local function offsetMs(key)
  local h=0
  key=tostring(key)
  for i=1,#key do h=(h*131+key:byte(i))%8000 end
  return h
end
local function cellKey(x,y) return floor(x)..':'..floor(y) end
local function segmentIntersection(a,b)
  local rx,ry=a.bx-a.ax,a.by-a.ay
  local sx,sy=b.bx-b.ax,b.by-b.ay
  local den=rx*sy-ry*sx
  if abs(den)<.38*a.length*b.length then return nil end
  local qx,qy=b.ax-a.ax,b.ay-a.ay
  local t=(qx*sy-qy*sx)/den
  local u=(qx*ry-qy*rx)/den
  if t<=.015 or t>=.985 or u<=.015 or u>=.985 then return nil end
  -- Reject tiny endpoint glitches and near-tangent branches.
  if min(t,1-t)*a.length<1.5 or min(u,1-u)*b.length<1.5 then return nil end
  local za=a.az+t*(a.bz-a.az)
  local zb=b.az+u*(b.bz-b.az)
  local hit={x=a.ax+rx*t,y=a.ay+ry*t,z=(za+zb)*.5,ta=t,tb=u}
  if abs(za-zb)>Z_TOLERANCE then return nil,'GRADE-SEPARATED',hit end
  return hit
end
local function pushArm(arms,dx,dy,key,len)
  local size=sqrt(dx*dx+dy*dy)
  if size>1e-3 then
    arms[#arms+1]={x=dx/size,y=dy/size,key=tostring(key),len=len or size}
  end
end
local function appendCandidate(candidates,p,kind,key,arms,nodeId,edgeKeys,radius)
  candidates[#candidates+1]={x=p.x,y=p.y,z=p.z,kind=kind,key=key,
    arms=arms,nodeId=nodeId,edgeKeys=edgeKeys,radius=radius or 5}
end
local function build(nodes)
  local edges,adj,seen={},{},{}
  local out={junctions={},byNode={},byEdge={},turnNodes={},rejected={},stats={}}
  for id,node in pairs(nodes) do
    if node and node.pos and node.links then
      for other,link in pairs(node.links) do
        local target=nodes[other]
        if target and target.pos and type(link)=='table' and tostring(other)~=tostring(id) then
          local key=pairKey(id,other)
          if not seen[key] then
            seen[key]=true
            -- A false one-way reverse entry is still a geometric road link.
            -- Reject non-drivable connections, not edges stored on one side.
            local reverse=target.links and target.links[id]
            local drive=tonumber(link.drivability) or tonumber(reverse and reverse.drivability) or 1
            local pa,pb=position(node),position(target)
            local dx,dy=pb.x-pa.x,pb.y-pa.y
            local length=sqrt(dx*dx+dy*dy)
            if drive>=0 and length>=2 and length<=400 then
              local edge={key=key,a=id,b=other,ax=pa.x,ay=pa.y,az=pa.z,
                bx=pb.x,by=pb.y,bz=pb.z,length=length}
              edges[#edges+1]=edge
              local al=adj[id] or {};adj[id]=al;al[#al+1]=edge
              local bl=adj[other] or {};adj[other]=bl;bl[#bl+1]=edge
            end
          end
        end
      end
    end
  end
  out.stats.edges=#edges
  local candidates={}
  for id,list in pairs(adj) do
    if #list>=3 then
      out.turnNodes[id]=true -- retain V192 turn fillets even at unsignaled Y splits
      local p=position(nodes[id]);local arms={}
      for i=1,#list do
        local e=list[i]
        local other=e.a==id and nodes[e.b] or nodes[e.a]
        local q=position(other)
        if q then pushArm(arms,q.x-p.x,q.y-p.y,tostring(e.a==id and e.b or e.a)) end
      end
      appendCandidate(candidates,p,'GRAPH NODE','N:'..tostring(id),arms,id,nil,
        tonumber(nodes[id].radius) or 5)
    end
  end
  local bins,checked={},{}
  for i=1,#edges do
    local e=edges[i]
    local minx,maxx=floor(min(e.ax,e.bx)/CROSS_CELL),floor(max(e.ax,e.bx)/CROSS_CELL)
    local miny,maxy=floor(min(e.ay,e.by)/CROSS_CELL),floor(max(e.ay,e.by)/CROSS_CELL)
    for x=minx,maxx do for y=miny,maxy do
      local key=cellKey(x,y)
      local bin=bins[key]
      if not bin then bin={};bins[key]=bin end
      bin[#bin+1]=i
    end end
  end
  local crossings,gradeSeparated=0,0
  for _,bin in pairs(bins) do
    for i=1,#bin do
      local a=edges[bin[i]]
      for j=i+1,#bin do
        local b=edges[bin[j]]
        if a.a~=b.a and a.a~=b.b and a.b~=b.a and a.b~=b.b then
          local key=pairKey(a.key,b.key)
          if not checked[key] then
            checked[key]=true
            local hit,reason,where=segmentIntersection(a,b)
            if reason=='GRADE-SEPARATED' then
              gradeSeparated=gradeSeparated+1
              if #out.rejected<4000 then
                out.rejected[#out.rejected+1]={x=where.x,y=where.y,z=where.z,
                  reason='GRADE-SEPARATED CROSSING',kind='CROSSING'}
              end
            elseif hit then
              local arms={}
              pushArm(arms,a.bx-a.ax,a.by-a.ay,a.key..'+')
              pushArm(arms,a.ax-a.bx,a.ay-a.by,a.key..'-')
              pushArm(arms,b.bx-b.ax,b.by-b.ay,b.key..'+')
              pushArm(arms,b.ax-b.bx,b.ay-b.by,b.key..'-')
              appendCandidate(candidates,hit,'CROSSING','X:'..key,arms,nil,{a.key,b.key},4)
              crossings=crossings+1
            end
          end
        end
      end
    end
  end
  out.stats.crossingCandidates=crossings
  out.stats.gradeSeparated=gradeSeparated
  out.stats.nodeCandidates=#candidates-crossings
  -- Spatial clustering merges multiple graph nodes and graphical crossings
  -- describing one physical junction. Cluster growth has a bounded diameter.
  local clusters,clusterCells={},{}
  for i=1,#candidates do
    local c=candidates[i]
    local cx,cy=floor(c.x/MERGE_CELL),floor(c.y/MERGE_CELL)
    local found=nil
    for x=cx-1,cx+1 do for y=cy-1,cy+1 do
      local bin=clusterCells[cellKey(x,y)]
      if bin then for k=1,#bin do
        local cl=clusters[bin[k]]
        if cl and not cl.discarded then
          local dx,dy=c.x-cl.x,c.y-cl.y
          if dx*dx+dy*dy<MERGE_DISTANCE*MERGE_DISTANCE and abs(c.z-cl.z)<Z_TOLERANCE then
            found=cl;break
          end
        end
      end end
      if found then break end
    end
      if found then break end
    end
    if not found then
      found={x=c.x,y=c.y,z=c.z,radius=c.radius,candidates={},arms={},
        nodeIds={},edgeKeys={},kind=c.kind,seed=c.key,index=#clusters+1}
      clusters[#clusters+1]=found
      local hash=cellKey(cx,cy)
      local cell=clusterCells[hash] or {};clusterCells[hash]=cell
      cell[#cell+1]=found.index
    end
    local count=#found.candidates
    found.x=(found.x*count+c.x)/(count+1)
    found.y=(found.y*count+c.y)/(count+1)
    found.z=(found.z*count+c.z)/(count+1)
    found.radius=max(found.radius,c.radius)
    found.candidates[#found.candidates+1]=c
    if c.key<found.seed then found.seed=c.key end
    if c.nodeId then found.nodeIds[c.nodeId]=true end
    if c.edgeKeys then for k=1,#c.edgeKeys do found.edgeKeys[c.edgeKeys[k]]=true end end
    for k=1,#c.arms do found.arms[#found.arms+1]=c.arms[k] end
    if c.kind=='CROSSING' and found.kind~='GRAPH NODE' then found.kind='CROSSING' end
  end
  out.stats.clusters=#clusters
  local rejected=0
  for i=1,#clusters do
    local c=clusters[i]
    -- Deduplicate nearly parallel arm vectors from several nearby nodes.
    local distinct={}
    sort(c.arms,function(a,b) return a.key<b.key end)
    for k=1,#c.arms do
      local a=c.arms[k];local duplicate=false
      for j=1,#distinct do
        local b=distinct[j]
        if a.x*b.x+a.y*b.y>.975 then duplicate=true;break end
      end
      if not duplicate then distinct[#distinct+1]=a end
    end
    local score,bx,by,bkey=2,1,0,nil
    for k=1,#distinct do for j=k+1,#distinct do
      local a,b=distinct[k],distinct[j]
      local dot=a.x*b.x+a.y*b.y
      local key=a.key<b.key and a.key..'/'..b.key or b.key..'/'..a.key
      if dot<score-1e-6 or (abs(dot-score)<=1e-6 and (not bkey or key<bkey)) then
        score,bx,by,bkey=dot,a.x,a.y,key
      end
    end end
    local group0,group1=0,0
    for k=1,#distinct do
      local a=distinct[k]
      local parallel=abs(a.x*bx+a.y*by)
      local across=abs(a.x*by-a.y*bx)
      a.group=parallel>=across and 0 or 1
      if a.group==0 then group0=group0+1 else group1=group1+1 end
    end
    if group0>0 and group1>0 then
      local signal={id=c.seed,x=c.x,y=c.y,z=c.z,
        pos={x=c.x,y=c.y,z=c.z},radius=max(2.5,min(8,c.radius)),
        axisX=bx,axisY=by,offset=offsetMs(c.seed),arms=distinct,
        kind=c.kind,nodeIds=c.nodeIds,edgeKeys=c.edgeKeys}
      out.junctions[#out.junctions+1]=signal
      for id in pairs(c.nodeIds) do out.byNode[id]=signal end
      for key in pairs(c.edgeKeys) do
        local list=out.byEdge[key] or {};out.byEdge[key]=list
        list[#list+1]=signal
      end
    else
      rejected=rejected+1
      -- Preserve connected node IDs for SR15's graphical turn classifier.
      -- Rejected *signal* candidates can still be genuine 3-arm road splits.
      out.rejected[#out.rejected+1]={x=c.x,y=c.y,z=c.z,
        reason='NON-CONFLICTING SPLIT',kind=c.kind,nodeIds=c.nodeIds,arms=distinct}
    end
  end
  out.stats.signals=#out.junctions
  out.stats.nonConflicting=rejected
  sort(out.junctions,function(a,b) return a.id<b.id end)
  return out
end
function M.get()
  -- BeamNG may expose fresh Lua graph wrappers for the same level. Cache for
  -- the level lifetime, explicitly reset by roadWidthViewer.reset().
  if cached then return cached end
  local data=map and map.getMap and map.getMap()
  local nodes=data and data.nodes
  if not nodes then return nil end
  if nodes~=cachedNodes or not cached then
    cached=build(nodes)
    cachedNodes=nodes
  end
  return cached
end
function M.clear() cachedNodes,cached=nil,nil end
function M.pairKey(a,b) return pairKey(a,b) end
function M.group(signal,dx,dy)
  local n=sqrt(dx*dx+dy*dy)
  if n<1e-5 then return 0 end
  return abs((dx*signal.axisX+dy*signal.axisY)/n)>=
    abs((dx*signal.axisY-dy*signal.axisX)/n) and 0 or 1
end
return M
