-- EnvTraffic V312 opt-in GE-only deformable JBeam triangle visualization.
-- READ-ONLY. No extra worker packets, no native force changes, no collider changes.
-- Compare live GE node positions against Atlas' calibrated *rigid* reference
-- points, using the SAME pose Atlas currently uses for its collision boxes.
local M={}
local math3d=nil -- load only when enabled; Atlas remains optional
local enabled=false
local collisionEnabled=false
local collisionStats={frames=0,topologyChanges=0,lastSerial=0}
local showReference=false
local showVectors=true
local showNodes=true
local lastSubmitted=0
local lastDrawReason='Off'
local drawPasses=0
local drawError=nil
local nodeDotRadius=.055 -- meters; live ImGui slider, no limit on node count
local drawnNodeDots=0
local drawnDisplacementVectors=0
local threshold=0.12
local accumulator=0
local SAMPLE_INTERVAL=1/30
local topology=nil
local frame=nil
local lastPoseSerial=nil
local lastVehicle=nil
local stats={enabled=false,reason='Off',sampledTriangles=0,availableTriangles=0,
  sampledNodes=0,deformedNodes=0,deformedTriangles=0,maxDeltaM=0,rmsDeltaM=0}
local colors=nil
local function finite(n)
  return type(n)=='number' and n==n and n<math.huge and n>-math.huge
end
local function clear(reason)
  frame=nil
  stats={enabled=enabled,reason=reason or 'Not sampled',sampledTriangles=0,
    availableTriangles=0,sampledNodes=0,deformedNodes=0,
    deformedTriangles=0,maxDeltaM=0,rmsDeltaM=0,
    thresholdM=threshold}
end
function M.isEnabled() return enabled end
function M.isCollisionEnabled() return collisionEnabled end
function M.setCollisionEnabled(v)
  collisionEnabled=v==true
  accumulator=SAMPLE_INTERVAL
  lastPoseSerial=nil
  if not collisionEnabled and not enabled then topology=nil;frame=nil end
  return collisionEnabled
end
function M.getCollisionPacket()
  if not collisionEnabled or not topology or not frame or not frame.poseSerial then return nil end
  local t=topology
  if not t.collisionIndex then
    local ids={}
    local used={}
    for i=1,#t.triangles do
      local tr=t.triangles[i]
      used[tr[1]]=true;used[tr[2]]=true;used[tr[3]]=true
    end
    for id in pairs(used) do ids[#ids+1]=id end
    table.sort(ids)
    local index={}
    for i=1,#ids do index[ids[i]]=i end
    local triangles={}
    for i=1,#t.triangles do
      local tr=t.triangles[i]
      triangles[#triangles+1]=index[tr[1]]
      triangles[#triangles+1]=index[tr[2]]
      triangles[#triangles+1]=index[tr[3]]
    end
    t.collisionIndex={ids=ids,triangles=triangles}
    collisionStats.topologyChanges=collisionStats.topologyChanges+1
  end
  local rows={}
  local origin=frame.origin
  for i,id in ipairs(t.collisionIndex.ids) do
    local node=frame.nodes[id]
    local v=node and node.live
    -- Original sampled body coordinates are relative to the same Atlas
    -- origin as the pose packet; avoid loss of precision in far-away worlds.
    if not v then return nil end
    rows[i]={v.x-origin.x,v.y-origin.y,v.z-origin.z}
  end
  return {vehicleId=stats.vehicleId,generation=frame.workerGeneration,
    serial=frame.poseSerial,topology=t.collisionIndex.triangles,
    points=rows,triangleCount=#t.triangles,nodeCount=#rows}
end
function M.setEnabled(v)
  enabled=v==true
  accumulator=SAMPLE_INTERVAL
  lastPoseSerial=nil;lastVehicle=nil
  lastSubmitted=0;lastDrawReason=enabled and 'Waiting for render pass' or 'Off'
  drawPasses=0;drawError=nil;drawnNodeDots=0;drawnDisplacementVectors=0
  if not enabled then topology=nil end
  clear(enabled and 'Waiting for JBeam sample' or 'Off')
  return enabled
end
function M.setReference(v) showReference=v==true;return showReference end
function M.setVectors(v) showVectors=v==true;return showVectors end
function M.setNodes(v) showNodes=v==true;return showNodes end
function M.setNodeDotRadius(v)
  local n=tonumber(v)
  if finite(n) then nodeDotRadius=math.max(.002,math.min(.3,n)) end
  return nodeDotRadius
end
function M.setThreshold(v)
  local n=tonumber(v)
  if finite(n) then threshold=math.max(.005,math.min(3,n));accumulator=SAMPLE_INTERVAL end
  return threshold
end
function M.status()
  local out={}
  for key,value in pairs(stats) do out[key]=value end
  out.enabled=enabled;out.collisionEnabled=collisionEnabled
  out.collisionFrames=collisionStats.frames;out.collisionTopologyChanges=collisionStats.topologyChanges
  out.collisionLastSerial=collisionStats.lastSerial
  out.reference=showReference;out.vectors=showVectors
  out.nodes=showNodes;out.nodeDotRadiusM=nodeDotRadius
  out.submittedDrawPrimitives=lastSubmitted
  out.renderDiagnostic=lastDrawReason
  out.drawPasses=drawPasses;out.drawError=drawError
  out.drawnNodeDots=drawnNodeDots
  out.drawnDisplacementVectors=drawnDisplacementVectors
  out.hasLiveMesh=frame~=nil and #frame.triangles>0
  out.drawnTriangles=frame and #frame.triangles or 0
  out.thresholdM=threshold
  return out
end
function M.reset()
  enabled=false;collisionEnabled=false;topology=nil;frame=nil;accumulator=0
  lastPoseSerial=nil;lastVehicle=nil
  lastSubmitted=0;lastDrawReason='Off'
  drawPasses=0;drawError=nil;drawnNodeDots=0;drawnDisplacementVectors=0
  clear('Off')
end
local function cid(vdata,id)
  if id==nil then return nil end
  if type(id)=='table' then return tonumber(id.cid) end
  local row=vdata.nodes and vdata.nodes[id]
  if row and row.cid~=nil then return tonumber(row.cid) end
  return tonumber(id)
end
local function rebuild(source)
  local state=source.state
  local vdata=state.vdataToken
  if not vdata and core_vehicle_manager then
    local vd=core_vehicle_manager.getVehicleData(state.vehicleId)
    vdata=vd and vd.vdata
  end
  if not vdata or not vdata.triangles or not vdata.nodes then return nil,'No JBeam triangle topology in native vehicle data' end
  local byCid={}
  for i=1,#(state.points or {}) do
    local p=state.points[i]
    if p.cid~=nil then byCid[p.cid]=p end
  end
  local all={}
  local inspected=0
  for _,tri in pairs(vdata.triangles) do
    inspected=inspected+1
    local a=cid(vdata,tri.id1 or tri[1])
    local b=cid(vdata,tri.id2 or tri[2])
    local c=cid(vdata,tri.id3 or tri[3])
    if a and b and c and a~=b and b~=c and a~=c and
        byCid[a] and byCid[b] and byCid[c] then
      all[#all+1]={a,b,c}
    end
  end
  topology={owner=source.vehicle,vdata=vdata,triangleTable=vdata.triangles,
    points=state.points,original=byCid,triangles=all,total=#all,inspected=inspected,
    pointCount=#(state.points or {}),generation=state.generation}
  return topology
end
local function sample(source)
  if not source or not source.vehicle or not source.state then clear('No Atlas player sample');return end
  local vehicle,state=source.vehicle,source.state
  if not state.q or not state.pos or not state.points then clear('Atlas rigid pose unavailable');return end
  local t=topology
  if not t or t.owner~=vehicle or t.vdata~=state.vdataToken or
      t.generation~=state.generation or
      (state.vdataToken and t.triangleTable~=state.vdataToken.triangles) then
    local err
    t,err=rebuild(source)
    if not t then clear(err);return end
  end
  if not t.triangles[1] then
    clear('No eligible triangles: '..tostring(t.inspected)..' topology entries; '..
      tostring(t.pointCount)..' Atlas source nodes');return
  end
  if not vehicle.getNodePosition or type(vec3)~='function' then
    clear('Live node position API unavailable');return
  end
  -- A snapshot of the EXACT worker-bound Atlas pose, not a newer mutable GE
  -- state. The native node API itself supplies up-to-date deformation.
  local pos=source.pose and source.pose.pos or state.pos
  local q=source.pose and source.pose.q or state.q
  local nodes={}
  local unreadable=0
  local n=0;local deformed=0;local sumSq=0;local largest=0
  local function getNode(id)
    if nodes[id] then return nodes[id] end
    local p=t.original[id]
    if not p then return nil end
    local ok,v=pcall(vehicle.getNodePosition,vehicle,id)
    if not ok or not v or not finite(v.x) or not finite(v.y) or not finite(v.z) then
      unreadable=unreadable+1;return nil
    end
    local rx,ry,rz=math3d.quatRotate(q,p.x,p.y,p.z)
    local x,y,z=pos.x+v.x,pos.y+v.y,pos.z+v.z
    local ex,ey,ez=pos.x+rx,pos.y+ry,pos.z+rz
    local dx,dy,dz=x-ex,y-ey,z-ez
    local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
    local row={live=vec3(x,y,z),rigid=vec3(ex,ey,ez),delta=dist}
    nodes[id]=row
    n=n+1;sumSq=sumSq+dist*dist
    if dist>largest then largest=dist end
    if dist>=threshold then deformed=deformed+1 end
    return row
  end
  local drawn={};local affected=0
  for i=1,#t.triangles do
    local tri=t.triangles[i]
    local a,b,c=getNode(tri[1]),getNode(tri[2]),getNode(tri[3])
    if a and b and c then
      local worst=math.max(a.delta,b.delta,c.delta)
      if worst>=threshold then affected=affected+1 end
      drawn[#drawn+1]={a,b,c,severity=worst}
    end
  end
  if #drawn==0 then
    clear('No readable live vertices: '..tostring(unreadable)..' node reads failed');return
  end
  frame={triangles=drawn,nodes=nodes,origin={x=pos.x,y=pos.y,z=pos.z},
    poseSerial=source.poseSerial,
    workerGeneration=source.workerGeneration or state.generation}
  if collisionEnabled then
    collisionStats.frames=collisionStats.frames+1
    collisionStats.lastSerial=source.poseSerial or 0
  end
  stats={enabled=true,reason='Live node positions / original JBeam triangles',
    vehicleId=state.vehicleId,model=state.modelName,proxyGeneration=state.generation,
    sampledTriangles=#drawn,availableTriangles=t.total,
    sampledNodes=n,failedNodeReads=unreadable,topologyEntries=t.inspected,
    deformedNodes=deformed,deformedTriangles=affected,
    maxDeltaM=largest,rmsDeltaM=n>0 and math.sqrt(sumSq/n) or 0,
    thresholdM=threshold}
end
function M.tick(dt,sourceFn)
  if not enabled and not collisionEnabled then return end
  accumulator=accumulator+math.max(0,tonumber(dt) or 0)
  if accumulator<SAMPLE_INTERVAL and not collisionEnabled then return end
  accumulator=0
  if not math3d then
    local ok,module=pcall(require,'atlasShared/math3d')
    if not ok or not module then clear('Atlas math module unavailable');return end
    math3d=module
  end
  -- Diagnostics must never take down traffic if a malformed JBeam or a
  -- temporarily destroyed native object throws during sampling.
  local ok,source,missingReason=pcall(function()
    if type(sourceFn)=='function' then return sourceFn() end
    return nil,'Atlas source callback not available'
  end)
  if not ok then clear('Atlas source error: '..tostring(source));return end
  if not source then clear(missingReason or 'No Atlas player sample');return end
  -- Never compare a new live native node frame with an older Atlas rigid
  -- pose. Skip until the EXACT worker-bound Atlas pose serial advances.
  if source and source.poseSerial and lastVehicle==source.vehicle and
      lastPoseSerial==source.poseSerial then return end
  local good,err=pcall(sample,source)
  if not good then clear('Triangle sample error: '..tostring(err)) end
  if good and source then
    lastPoseSerial=source.poseSerial;lastVehicle=source.vehicle
    stats.poseSerial=source.poseSerial
  end
end
-- No arbitrary geometry, dot or displacement-vector count caps. The overlay
-- is disabled by default; draw cost scales with native topology when enabled.
local function line(a,b,c,width)
  debugDrawer:drawLine(a,b,c,width)
end
-- V315: It is wrong to require ColorF to be a *Lua function*.
-- BeamNG engine constructors may be callable tables or LuaJIT cdata.
-- Test whether they actually work, and surface errors in the panel instead
-- of silently skipping rendering while displaying 'live mesh active'.
local function drawCore()
  lastSubmitted=0;drawnNodeDots=0;drawnDisplacementVectors=0
  if not frame then lastDrawReason='No live triangle frame';return end
  if not debugDrawer then lastDrawReason='debugDrawer unavailable';return end
  if not colors then
    -- BeamNG constructors may be callable tables/cdata, not Lua functions.
    -- Let the protected draw call report a real error instead of skipping.
    colors={normal=ColorF(.05,1,1,1),changed=ColorF(1,.72,.05,1),
      severe=ColorF(1,.16,.15,1),reference=ColorF(.68,.44,1,.7),
      vectors=ColorF(1,1,.16,1),node=ColorF(.1,.98,1,1)}
  end
  lastDrawReason='Live triangles and nodes submitted'
  for i=1,#frame.triangles do
    local tri=frame.triangles[i]
    local a,b,c=tri[1],tri[2],tri[3]
    local col=tri.severity>=math.max(.45,threshold*3) and colors.severe or
      (tri.severity>=threshold and colors.changed or colors.normal)
    line(a.live,b.live,col,3)
    line(b.live,c.live,col,3)
    line(c.live,a.live,col,3)
    lastSubmitted=lastSubmitted+3
    if showReference then
      line(a.rigid,b.rigid,colors.reference,1.5)
      line(b.rigid,c.rigid,colors.reference,1.5)
      line(c.rigid,a.rigid,colors.reference,1.5)
      lastSubmitted=lastSubmitted+3
    end
  end
  if showNodes and debugDrawer.drawSphere then
    for _,node in pairs(frame.nodes) do
      debugDrawer:drawSphere(node.live,nodeDotRadius,colors.node)
      drawnNodeDots=drawnNodeDots+1
    end
    lastSubmitted=lastSubmitted+drawnNodeDots
  end
  if showVectors then
    for _,node in pairs(frame.nodes) do
      if node.delta>=threshold then
        line(node.rigid,node.live,colors.vectors,2)
        drawnDisplacementVectors=drawnDisplacementVectors+1
      end
    end
    lastSubmitted=lastSubmitted+drawnDisplacementVectors
  end
end
function M.draw()
  if not enabled then return end
  drawPasses=drawPasses+1
  local ok,err=pcall(drawCore)
  if not ok then
    drawError=tostring(err)
    lastDrawReason='DRAW ERROR: '..drawError
  else
    drawError=nil
  end
end

return M
