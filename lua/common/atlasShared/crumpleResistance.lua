-- Directional load capacity from live incident beams and part attachment cuts.
local M={}
local min,max,sqrt=math.min,math.max,math.sqrt
local profile=require("atlasShared/contactProfile")
local nodes,measurementCids,broken,brokenCount,beamCount
local sourceNodes,sourceBeams,reference
local builds,lastBuildMs=0,0
function M.reset() broken=nil;brokenCount=nil;beamCount=nil end
function M.unload()
  M.reset()
  nodes,measurementCids,sourceNodes,sourceBeams,reference=nil,nil,nil,nil,nil
end
function M.prepare()
  local data=v.data
  local ref=data.refNodes and data.refNodes[0] and data.refNodes[0].ref
  -- Objects without an authored reference node cannot receive crumpling.
  if not ref or not data.nodes[ref] then
    local changed=reference~=nil
    if changed then M.unload() end
    return changed
  end
  if sourceNodes==data.nodes and sourceBeams==data.beams and reference==ref then return false end
  M.unload()
  sourceNodes,sourceBeams,reference=data.nodes,data.beams,ref
  local bucket,t=profile.begin("resistanceGraphBuild",true)
  local timer=HighPerfTimer()
  local started=timer:getTime()
  local parts={}
  nodes={};measurementCids={}
  local root=v.data.nodes[ref].partOrigin
  for _,n in pairs(v.data.nodes) do
    local id=n.cid
    local p=n.partOrigin
    local g
    if p and p~=root then
      g=parts[p]
      if not g then g={links={}};parts[p]=g end
    end
    nodes[id]={cid=id,links={},measurements={},group=g}
  end
  local order=0
  for _,b in pairs(v.data.beams) do
    local a,c=nodes[b.id1],nodes[b.id2]
    if a or c then
      order=order+1;measurementCids[order]=b.cid
      if a then a.measurements[#a.measurements+1]=order end
      if c and c~=a then c.measurements[#c.measurements+1]=order end
    end
    if a and c and a~=c and type(b.beamSpring)=='number' and b.beamSpring>0 and b.beamSpring<math.huge then
      -- Configured thresholds are not measured contact forces. Permit yielding;
      -- bound uncertain nonlinear beams using their nominal axial stiffness.
      local k=b.beamSpring
      local strength=type(b.beamStrength)=='number' and max(0,b.beamStrength) or math.huge
      local deform=type(b.beamDeform)=='number' and max(0,b.beamDeform) or math.huge
      local cap=min(strength*1.1,max(k*.02,min(deform*1.25,k*.08)))
      if cap>0 then
        local beam={cid=b.cid,a=a,b=c,cap=cap}
        local la,lb={beam=beam,sign=-1},{beam=beam,sign=1}
        a.links[#a.links+1]=la;c.links[#c.links+1]=lb
        if a.group~=c.group then
          if a.group then a.group.links[#a.group.links+1]=la end
          if c.group then c.group.links[#c.group.links+1]=lb end
        end
      end
    end
  end
  lastBuildMs=timer:getTime()-started;builds=builds+1
  profile.finish(bucket,t)
  return true
end
function M.structureStatus()
  return {prepared=reference~=nil,builds=builds,lastBuildMs=lastBuildMs}
end
function M.reference() return reference end
function M.receiver(cid)
  local n=nodes[cid]
  if not n or #n.links==0 then return end
  return n,n.group and #n.group.links>0 and n.group or nil
end
-- Measurements include authored beams excluded from nominal resistance.
function M.measurementBeams(ids)
  local bucket,t=profile.begin("crumpleSetupMeasurements",true)
  local seen,entries,beams={},{},{}
  for cid in pairs(ids) do
    local list=nodes[cid].measurements
    for _,entry in ipairs(list) do
      if not seen[entry] then seen[entry]=true;entries[#entries+1]=entry end
    end
  end
  table.sort(entries)
  for _,entry in ipairs(entries) do
    local cid=measurementCids[entry]
    if not obj:beamIsBroken(cid) then beams[#beams+1]={cid=cid,rest=obj:getBeamRestLength(cid)} end
  end
  if profile.active then
    profile.count("crumpleMeasurementCandidates",#entries)
    profile.count("crumpleMeasurementBeams",#beams)
  end
  profile.finish(bucket,t)
  return beams
end
-- Native beam CIDs span [0, beam_count). Track the whole vehicle, including
-- beams outside the resistance graph, so the native aggregate can reconcile it.
function M.invalidateBeam(cid,s)
  if not broken or broken[cid] or cid<0 or cid>=beamCount then return end
  local plan=s and s.resistancePlan
  local relevant=plan and plan.beamIds[cid]
  if relevant then s.nextController=0 end
  local isBroken=obj:beamIsBroken(cid)
  if profile.active then
    profile.count("resistanceIntegrityReads",1)
    profile.count("resistanceIntegrityEventReads",1)
    if not isBroken then profile.count("resistanceIntegrityUnconfirmedEvents",1) end
  end
  if isBroken then
    broken[cid]=true;brokenCount=brokenCount+1
    if relevant then plan.dirty=true end
    if profile.active then profile.count("resistanceIntegrityEventBreaks",1) end
  end
end
local function reconcile(s)
  local native=obj:calcBeamStats()
  local count,total=native.beam_count,native.beams_broken
  local initial=not broken
  -- Confirmed breaks are monotonic between resets. A changed total forces
  -- a full native reconciliation. Equal-total repairs are not detectable.
  local mismatch=not initial and (beamCount~=count or brokenCount~=total)
  if profile.active then
    profile.count("resistanceIntegrityAggregateReads",1)
    if mismatch then profile.count("resistanceIntegrityReconciliations",1) end
  end
  if not initial and not mismatch then return end
  local nextBroken={}
  local found=0
  -- A clean initial aggregate proves there are no broken beams to discover.
  local reads=0
  if not initial or total~=0 then
    for cid=0,count-1 do
      local value=obj:beamIsBroken(cid)
      if value then nextBroken[cid]=true;found=found+1 end
    end
    reads=count
  end
  broken,brokenCount,beamCount=nextBroken,found,count
  if mismatch then s.resistancePlan=nil end
  if profile.active then
    profile.count("resistanceIntegrityReads",reads)
    if initial then profile.count("resistanceIntegrityBaselineReads",reads) end
    if found~=total then profile.count("resistanceIntegrityAggregateDisagreements",1) end
  end
end
-- Compile the patch's incidence graph once; no recursive sampling or repeated
-- traversal of the same part cut on each controller update.
local function compile(s)
  local plan={receivers={},regions={},beams={},nodes={},beamIds={}}
  local seenRegion,seenBeam,seenNode={},plan.beamIds,{}
  for _,group in ipairs(s.groups) do
    for _,p in ipairs(group) do
      plan.receivers[#plan.receivers+1]=p
      seenNode[p.resistance]=true
    end
  end
  local function node(n)
    if not seenNode[n] then seenNode[n]=true;plan.nodes[#plan.nodes+1]=n end
  end
  local function region(r)
    if seenRegion[r] then return end
    seenRegion[r]=true
    plan.regions[#plan.regions+1]=r
    local links={}
    r.activeLinks=links
    for _,link in ipairs(r.links) do
      local b=link.beam
      if not broken[b.cid] then
        local i=#links
        links[i+1],links[i+2]=b,link.sign
        if not seenBeam[b.cid] then
          seenBeam[b.cid]=true;plan.beams[#plan.beams+1]=b
          node(b.a);node(b.b)
        end
      end
    end
  end
  for _,p in ipairs(plan.receivers) do
    region(p.resistance)
    if p.part then region(p.part) end
  end
  s.resistancePlan=plan
  return plan
end
-- Confirmed breaks only remove incidence; preserve order and cached endpoint
-- memberships. Aggregate reconciliation still rebuilds for possible repairs.
local function prune(plan)
  plan.dirty=nil
  local beams=plan.beams
  local old=#beams
  local kept=0
  for i=1,old do
    local b=beams[i]
    if not broken[b.cid] then kept=kept+1;beams[kept]=b else plan.beamIds[b.cid]=nil end
  end
  for i=kept+1,old do beams[i]=nil end
  local nodes=plan.nodes
  for _,n in ipairs(nodes) do n.planUsed=false end
  for _,b in ipairs(beams) do b.a.planUsed=true;b.b.planUsed=true end
  kept=0
  for i=1,#nodes do
    local n=nodes[i]
    if n.planUsed then kept=kept+1;nodes[kept]=n end
  end
  for i=kept+1,#nodes do nodes[i]=nil end
  for _,r in ipairs(plan.regions) do
    local links=r.activeLinks
    kept=0
    for i=1,#links,2 do
      local b=links[i]
      if not broken[b.cid] then links[kept+1],links[kept+2]=b,links[i+1];kept=kept+2 end
    end
    for i=kept+1,#links do links[i]=nil end
  end
  if profile.active then profile.count("resistancePrunedBeams",old-#beams) end
end
local function tensor(r)
  local xx,xy,xz,yy,yz,zz,vx,vy,vz,count=0,0,0,0,0,0,0,0,0,0
  local links=r.activeLinks
  for i=1,#links,2 do
    local b=links[i]
    if b.live then
      xx,xy,xz=xx+b.xx,xy+b.xy,xz+b.xz
      yy,yz,zz=yy+b.yy,yz+b.yz,zz+b.zz
      local sign=links[i+1]
      vx,vy,vz=vx+b.rateX*sign,vy+b.rateY*sign,vz+b.rateZ*sign
      count=count+1
    end
  end
  r.xx,r.xy,r.xz,r.yy,r.yz,r.zz,r.rateX,r.rateY,r.rateZ,r.count=xx,xy,xz,yy,yz,zz,vx,vy,vz,count
  r.zeroCap=max(1e-8,1e-8*(xx+yy+zz))
end
function M.refresh(s,cluster)
  local b,t=profile.begin("resistanceBeamIntegrity",true)
  reconcile(s)
  profile.finish(b,t)
  local plan=s.resistancePlan
  if not plan then
    b,t=profile.begin("resistancePlanBuild",true)
    plan=compile(s)
    profile.finish(b,t)
  elseif plan.dirty then
    b,t=profile.begin("resistancePlanPrune",true)
    prune(plan)
    profile.finish(b,t)
  end
  local profiling=profile.active
  -- Current step has already read receiver positions and verified their cluster.
  for _,p in ipairs(plan.receivers) do
    local r=p.resistance
    r.x,r.y,r.z=p.x,p.y,p.z
    r.cluster=cluster
  end
  b,t=profile.begin("resistanceNodeClusters",true)
  local generation=s.clusterGeneration
  local scan=generation<0 or plan.clusterGeneration~=generation
  local clusterReads=0
  if scan then
    for _,n in ipairs(plan.nodes) do
      n.cluster=obj:getNodeCluster(n.cid)
    end
    clusterReads=#plan.nodes
    plan.clusterGeneration=generation
  end
  profile.finish(b,t)
  -- Do not read geometry for separated islands. The unique node list
  -- is already prepared; only same-cluster non-receivers need additional reads.
  b,t=profile.begin("resistanceNodePositions",true)
  local geometryReads=0
  local ox,oy,oz=s.originX,s.originY,s.originZ
  for _,n in ipairs(plan.nodes) do
    if n.cluster==cluster then
      local x,y,z=obj:getAbsNodePositionXYZ(n.cid)
      n.x,n.y,n.z=x-ox,y-oy,z-oz;if profiling then geometryReads=geometryReads+1 end
    end
  end
  profile.finish(b,t)
  b,t=profile.begin("resistanceNodeVelocities",true)
  local velocityReads=0
  for _,p in ipairs(plan.receivers) do
    local r=p.resistance
    local x,y,z=obj:getNodeVelocityVectorXYZ(p.cid)
    r.vx,r.vy,r.vz=x,y,z
    p.vx,p.vy,p.vz=x,y,z
  end
  for _,n in ipairs(plan.nodes) do
    if n.cluster==cluster then
      n.vx,n.vy,n.vz=obj:getNodeVelocityVectorXYZ(n.cid);if profiling then velocityReads=velocityReads+1 end
    end
  end
  profile.finish(b,t)
  b,t=profile.begin("resistanceBeamGeometry",true)
  for _,beam in ipairs(plan.beams) do
    local a,c=beam.a,beam.b
    beam.live=a.cluster==cluster and c.cluster==cluster
    if beam.live then
      local x,y,z=c.x-a.x,c.y-a.y,c.z-a.z
      local l=sqrt(x*x+y*y+z*z)
      if l<1e-6 then
        beam.live=false
      else
        local w=beam.cap
        x,y,z=x/l,y/l,z/l
        local speed=(c.vx-a.vx)*x+(c.vy-a.vy)*y+(c.vz-a.vz)*z
        local wx,wy,wz=w*x,w*y,w*z
        beam.xx,beam.xy,beam.xz=wx*x,wx*y,wx*z
        beam.yy,beam.yz,beam.zz=wy*y,wy*z,wz*z
        local rate=w*speed
        beam.rateX,beam.rateY,beam.rateZ=rate*x,rate*y,rate*z
      end
    end
  end
  profile.finish(b,t)
  b,t=profile.begin("resistanceTensorAccumulation",true)
  for _,r in ipairs(plan.regions) do tensor(r) end
  profile.finish(b,t)
  if profiling then
    profile.count("resistanceClusterReads",clusterReads)
    if scan then profile.count("resistanceClusterScans",1) end
    profile.count("resistancePositionReads",geometryReads)
    profile.count("resistanceVelocityReads",velocityReads+#plan.receivers)
    profile.count("resistanceReusedReceiverSamples",#plan.receivers)
    profile.count("resistanceUniqueBeams",#plan.beams)
    profile.count("resistanceRegions",#plan.regions)
  end
end
function M.capacity(r,x,y,z,rate,dx,dy,dz)
  local ax,ay,az=r.xx*x+r.xy*y+r.xz*z,r.xy*x+r.yy*y+r.yz*z,r.xz*x+r.yz*y+r.zz*z
  local cap=x*ax+y*ay+z*az
  if cap<=r.zeroCap then return 0,0 end
  -- Axial relative velocity excludes rigid translation and rotation. A high
  -- local rate limits only loads doing positive work in that deforming mode.
  local speed=(r.rateX*x+r.rateY*y+r.rateZ*z+(dx and dx*ax+dy*ay+dz*az or 0))/cap
  return cap*max(0,1-max(0,speed)/rate),speed
end
return M
