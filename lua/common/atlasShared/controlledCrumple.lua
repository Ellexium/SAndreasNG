-- Distributed contact load with live, mass-weighted rigid-wrench cancellation.
local M={}
local resistance=require("atlasShared/crumpleResistance")
local structuralProtection=require("atlasShared/structuralProtection")
local profile=require("atlasShared/contactProfile")
local active,force
local controllerPeriod=.008
local blastQuiet=0
local min,max,sqrt,abs=math.min,math.max,math.sqrt,math.abs
local stats
function M.clear() active=nil end
M.structureStatus=resistance.structureStatus
function M.prepare() return resistance.prepare() end
function M.unload() active=nil;resistance.unload() end
function M.reset()
  active=nil;blastQuiet=0
  resistance.reset()
  stats={accepted=0,busy=0,noPatch=0,finished=0,clusterStops=0,workJ=0,peakForceN=0,peakCompressionM=0,targetM=0,budgetJ=0,lastWorkJ=0,lastPeakForceN=0,lastPeakCompressionM=0,patchNodes=0,supportNodes=0,changedBeams=0,brokenBeams=0,peakRestDeltaM=0,lastRestDeltaM=0,lastCompressionM=0,stopReason='',peakNetForceN=0,peakNetTorqueNm=0,limitedNodes=0,limitedParts=0,detachedNodes=0,peakLocalRate=0,peakPatchForceN=0,supportRetries=0,supportBlockedSteps=0,peakRequestedPatchN=0,blastStops=0,blastRejected=0,protectedReceivers=0}
end
M.reset()
function M.status()
  local out={}
  for k,x in pairs(stats) do out[k]=x end
  out.activeNodes=active and not active.settling and #active.patch or 0
  out.settling=active and active.settling or false
  return out
end
local function cross(ax,ay,az,bx,by,bz)
  return ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx
end
local function basis()
  local f,u=obj:getDirectionVector(),obj:getDirectionVectorUp()
  local x,y,z=cross(f.x,f.y,f.z,u.x,u.y,u.z)
  return f,u,x,y,z
end
local function direction(s)
  local f,u,x,y,z=basis()
  local a,b,c=s.normal[1],s.normal[2],s.normal[3]
  local nx,ny,nz=x*a+f.x*b+u.x*c,y*a+f.y*b+u.y*c,z*a+f.z*b+u.z*c
  local l=sqrt(nx*nx+ny*ny+nz*nz)
  if l<1e-8 then return end
  return nx/l,ny/l,nz/l
end
local function read(s,p)
  local x,y,z=obj:getAbsNodePositionXYZ(p.cid)
  p.x,p.y,p.z=x-s.originX,y-s.originY,z-s.originZ
end
local function supportMass(s)
  local m=0
  for _,p in ipairs(s.support) do m=m+p.mass end
  s.supportMass=m
end
local function supportCenter(s)
  local mx,my,mz=0,0,0
  for _,p in ipairs(s.support) do
    local w=p.mass
    mx,my,mz=mx+p.x*w,my+p.y*w,mz+p.z*w
  end
  local m=s.supportMass
  return mx/m,my/m,mz/m
end
local function measureBeams(s)
  local changed,broken,peak=0,0,0
  for _,b in ipairs(s.beams) do
    if obj:beamIsBroken(b.cid) then broken=broken+1
    else
      local d=abs(obj:getBeamRestLength(b.cid)-b.rest)
      if d>.001 then changed=changed+1 end
      peak=max(peak,d)
    end
  end
  stats.changedBeams,stats.brokenBeams,stats.lastRestDeltaM=changed,broken,peak
  stats.peakRestDeltaM=max(stats.peakRestDeltaM,peak)
  return peak
end
-- Account for the actual displacement under the preceding submitted load.
-- A stalled structure must not spend a fresh free-node kinetic estimate every step.
local function samplePositions(s)
  if not s.pending then
    for _,group in ipairs(s.groups) do for _,p in ipairs(group) do read(s,p) end end
    return
  end
  local work=0
  for _,group in ipairs(s.groups) do
    for _,p in ipairs(group) do
      read(s,p)
      work=work+p.lastFx*(p.x-p.lastX)+p.lastFy*(p.y-p.lastY)+p.lastFz*(p.z-p.lastZ)
    end
  end
  work=max(0,work)
  s.work=s.work+work;stats.workJ=stats.workJ+work;stats.lastWorkJ=s.work
  s.pending=false
end
local function stop(s,reason)
  s.settling=true;s.settleAge=0;stats.stopReason=reason
end
function M.suspendForBlast(duration)
  blastQuiet=max(blastQuiet,duration)
end
function M.start(patch,supports,normal,budget,target,strength,rate,limit,massLimit,duration)
  if blastQuiet>0 then stats.blastRejected=stats.blastRejected+1;return end
  if active then stats.busy=stats.busy+1;return end
  if budget<=0 or target<=0 or strength<=0 then return end
  local ref=resistance.reference()
  if not ref then stats.noPatch=stats.noPatch+1;return end
  local cluster=obj:getNodeCluster(ref)
  local auxiliary=structuralProtection.get()
  local function receiver(cid,weight)
    if auxiliary[cid] then stats.protectedReceivers=stats.protectedReceivers+1;return end
    local n=v.data.nodes[cid]
    if not n or n.fixed==true or n.fixed==1 or obj:getNodeCluster(cid)~=cluster then return end
    local r,part=resistance.receiver(cid)
    local m=obj:getNodeMass(cid)
    if not r or m<=0 then return end
    return {cid=cid,weight=weight,mass=m,limit=min(limit,massLimit*m),resistance=r,part=part}
  end
  local p,support,ids={},{},{}
  for _,r in ipairs(patch) do
    local n=receiver(r[1],r[2]);if n then p[#p+1]=n;ids[n.cid]=true end
  end
  for _,id in ipairs(supports) do
    local n=not ids[id] and receiver(id,0);if n then support[#support+1]=n end
  end
  if #p<3 or #support<6 then stats.noPatch=stats.noPatch+1;return end
  local beams=resistance.measurementBeams(ids)
  local f,u,x,y,z=basis()
  local nx,ny,nz=normal[1],normal[2],normal[3]
  local s={patch=p,support=support,beams=beams,ref=ref,age=0,work=0,budget=budget,target=target,rate=rate,duration=duration,nextSample=0,nextController=0,parts={},
    normal={nx*x+ny*y+nz*z,nx*f.x+ny*f.y+nz*f.z,nx*u.x+ny*u.y+nz*u.z},
    peakRequest=limit*min(1,sqrt(budget/5000))*strength}
  -- Fixed world-aligned origin for this impact, including displacement history.
  s.originX,s.originY,s.originZ=obj:getAbsNodePositionXYZ(ref)
  for _,group in ipairs({p,support}) do for _,n in ipairs(group) do read(s,n) end end
  supportMass(s)
  local mx,my,mz=supportCenter(s)
  nx,ny,nz=direction(s)
  if not nx then stats.noPatch=stats.noPatch+1;return end
  local startProjection,w=0,0
  for _,p in ipairs(s.patch) do
    startProjection=startProjection+((p.x-mx)*nx+(p.y-my)*ny+(p.z-mz)*nz)*p.weight;w=w+p.weight
  end
  startProjection=startProjection/w
  -- Do not aim past the interior of the structure.
  s.target=min(target,max(.025,-startProjection*.65))
  for _,p in ipairs(s.patch) do
    p.startProjection=p.x*nx+p.y*ny+p.z*nz
  end
  s.groups={s.patch,s.support}
  for _,group in ipairs(s.groups) do
    for _,p in ipairs(group) do
      if p.part then s.parts[p.part]=true end
    end
  end
  active=s
  stats.accepted=stats.accepted+1;stats.targetM=s.target;stats.budgetJ=budget
  stats.lastWorkJ=0;stats.lastPeakForceN=0;stats.lastPeakCompressionM=0
  stats.lastCompressionM=0;stats.lastRestDeltaM=0;stats.changedBeams=0;stats.brokenBeams=0
  stats.patchNodes=#p;stats.supportNodes=#support;stats.stopReason='loading'
  stats.limitedNodes,stats.limitedParts,stats.detachedNodes,stats.peakLocalRate,stats.peakPatchForceN,stats.supportRetries,stats.supportBlockedSteps,stats.peakRequestedPatchN=0,0,0,0,0,0,0,0
end
-- Solve the live support inertia tensor for the angular reaction. Reject
-- singular geometry instead of injecting an unbalanced structural force.
local function solve(a,b,c,d,e,f,x,y,z)
  local A,B,C=d*f-e*e,c*e-b*f,b*e-c*d
  local D,E,F=a*f-c*c,b*c-a*e,a*d-b*b
  local det=a*A+b*B+c*C
  if det<=1e-8 or det<1e-8*(a+d+f)^3 then return end
  return (A*x+B*y+C*z)/det,(B*x+D*y+E*z)/det,(C*x+E*y+F*z)/det
end
-- Cap a node against its own directional resistance and motion, not the
-- weakest member of the entire contact patch.
local function nodeLimit(s,p,x,y,z)
  local cap,speed=resistance.capacity(p.resistance,x,y,z,s.rate,p.dvx,p.dvy,p.dvz)
  stats.peakLocalRate=max(stats.peakLocalRate,abs(speed))
  return min(p.limit,cap)
end
local function compression(s,nx,ny,nz)
  local x,y,z=obj:getAbsNodePositionXYZ(s.ref)
  x,y,z=x-s.originX,y-s.originY,z-s.originZ
  local total,w=0,0
  local cluster=s.settling and obj:getNodeCluster(s.ref)
  for _,p in ipairs(s.patch) do
    if not s.settling or obj:getNodeCluster(p.cid)==cluster then
      local d=(p.x-x)*nx+(p.y-y)*ny+(p.z-z)*nz-p.startProjection
      total,w=total+d*p.weight,w+p.weight
    end
  end
  return w>0 and total/w or stats.lastCompressionM
end
local function refreshClusters(s)
  local generation=obj:getNodeClusterGeneration()
  local changed=generation~=s.clusterGeneration
  local scan=changed or generation<0
  local reads=0
  if scan then
    local cluster=obj:getNodeCluster(s.ref)
    reads=1
    if changed or cluster~=s.cluster then s.nextController=0 end
    s.cluster,s.clusterGeneration=cluster,generation
    local oldSupportCount=#s.support
    for _,group in ipairs(s.groups) do
      for i=#group,1,-1 do
        local p=group[i]
        reads=reads+1
        if obj:getNodeCluster(p.cid)~=cluster then
          table.remove(group,i);stats.detachedNodes=stats.detachedNodes+1
          s.nextController=0;s.resistancePlan=nil
        end
      end
    end
    if #s.support~=oldSupportCount then supportMass(s) end
  end
  if profile.active then
    profile.count("crumpleClusterGenerationReads",1)
    profile.count("crumpleClusterReads",reads)
    if scan then profile.count("crumpleClusterScans",1) end
    if generation<0 then profile.count("crumpleClusterUninitializedSteps",1) end
  end
  return s.cluster
end
-- Bounded support allocation. Saturated supports retain their permitted force;
-- the residual wrench is solved on the remaining supports, not discarded.
local function supportSolve(s,mx,my,mz,fx,fy,fz,tx,ty,tz)
  local originalX,originalY,originalZ,originalTX,originalTY,originalTZ=fx,fy,fz,tx,ty,tz
  for _,p in ipairs(s.support) do p.free=true;p.fx,p.fy,p.fz=0,0,0 end
  for pass=1,8 do
    local cx,cy,cz,m=0,0,0,0
    for _,p in ipairs(s.support) do
      if p.free then
        local h=p.mass
        cx,cy,cz,m=cx+h*p.x,cy+h*p.y,cz+h*p.z,m+h
      end
    end
    if m<=0 then return end
    cx,cy,cz=cx/m,cy/m,cz/m
    local dx,dy,dz=cross(cx-mx,cy-my,cz-mz,fx,fy,fz)
    local a,b,c,d,e,f=0,0,0,0,0,0
    for _,p in ipairs(s.support) do
      if p.free then
        local x,y,z,h=p.x-cx,p.y-cy,p.z-cz,p.mass
        p.rx,p.ry,p.rz=x,y,z
        a=a+h*(y*y+z*z);b=b-h*x*y;c=c-h*x*z
        d=d+h*(x*x+z*z);e=e-h*y*z;f=f+h*(x*x+y*y)
      end
    end
    local ax,ay,az=solve(a,b,c,d,e,f,tx-dx,ty-dy,tz-dz)
    if not ax then return end
    local saturated=false
    local lx,ly,lz=fx/m,fy/m,fz/m
    for _,p in ipairs(s.support) do
      if p.free then
        local x,y,z=cross(ax,ay,az,p.rx,p.ry,p.rz)
        local h=p.mass
        x,y,z=h*(x+lx),h*(y+ly),h*(z+lz)
        local mag=sqrt(x*x+y*y+z*z)
        if mag>1e-8 then
          local nx,ny,nz=x/mag,y/mag,z/mag
          local cap=nodeLimit(s,p,nx,ny,nz)
          if p.part then
            local partCap=resistance.capacity(p.part,nx,ny,nz,s.rate)
            cap=min(cap,partCap*(1-p.part.used)*h/p.part.supportMass)
          end
          if mag>cap then
            local k=cap/mag;x,y,z=x*k,y*k,z*k
            p.free=false;saturated=true
          end
        end
        p.fx,p.fy,p.fz=x,y,z
      end
    end
    if not saturated then return true end
    -- Rebuild residual once, from the original demand and all fixed loads.
    fx,fy,fz,tx,ty,tz=originalX,originalY,originalZ,originalTX,originalTY,originalTZ
    for _,p in ipairs(s.support) do
      if not p.free then
        local x,y,z=p.fx,p.fy,p.fz
        fx,fy,fz=fx-x,fy-y,fz-z
        local a,b,c=cross(p.x-mx,p.y-my,p.z-mz,x,y,z)
        tx,ty,tz=tx-a,ty-b,tz-c
      end
    end
  end
end
-- A plan owns its allocation until the next controller tick or a relevant beam failure.
function M.invalidateBeam(cid)
  local s=active
  resistance.invalidateBeam(cid,s and not s.settling and s or nil)
end
local function plan(s,cluster,nx,ny,nz,mx,my,mz)
  local b,t=profile.begin("crumpleResistance",true)
  resistance.refresh(s,cluster)
  s.refVx,s.refVy,s.refVz=obj:getNodeVelocityVectorXYZ(s.ref)
  for _,group in ipairs(s.groups) do
    for _,p in ipairs(group) do p.dvx,p.dvy,p.dvz=0,0,0 end
  end
  profile.finish(b,t)
  local peak=s.peakRequest
  for part in pairs(s.parts) do part.demand,part.used,part.supportMass=0,0,0 end
  for _,p in ipairs(s.support) do if p.part then p.part.supportMass=p.part.supportMass+p.mass end end
  local b,t=profile.begin("crumpleAllocation",true)
  local requested,limited=0,0
  for _,p in ipairs(s.patch) do
    local q=peak*p.weight
    local cap,speed=resistance.capacity(p.resistance,nx,ny,nz,s.rate,p.dvx,p.dvy,p.dvz)
    cap=min(p.limit,cap)
    stats.peakLocalRate=max(stats.peakLocalRate,abs(speed))
    p.request=min(q,cap)
    requested=requested+q
    if p.request<q-1e-6 then limited=limited+1 end
    if p.part then p.part.demand=p.part.demand+p.request end
  end
  local limitedParts=0
  for part in pairs(s.parts) do
    part.cap=resistance.capacity(part,nx,ny,nz,s.rate)
    part.scale=part.demand>0 and min(1,part.cap/part.demand) or 1
    if part.scale<1 then limitedParts=limitedParts+1 end
  end
  stats.limitedNodes=max(stats.limitedNodes,limited)
  stats.limitedParts=max(stats.limitedParts,limitedParts)
  stats.peakRequestedPatchN=max(stats.peakRequestedPatchN,requested)
  profile.finish(b,t)
  local balanced,total=false,0
  b,t=profile.begin("crumpleCompensation",true)
  -- Independent patch caps are applied first. Only insufficient balancing
  -- capacity can reduce the entire already-allocated patch.
  for attempt=1,5 do
    local scale=0.5^(attempt-1)
    total=0
    local tx,ty,tz=0,0,0
    for part in pairs(s.parts) do
      part.used=part.cap>0 and min(1,part.demand*part.scale*scale/part.cap) or 0
    end
    for _,p in ipairs(s.patch) do
      local q=p.request*scale*(p.part and p.part.scale or 1)
      p.fx,p.fy,p.fz=nx*q,ny*q,nz*q;total=total+q
      local x,y,z=cross(p.x-mx,p.y-my,p.z-mz,p.fx,p.fy,p.fz)
      tx,ty,tz=tx+x,ty+y,tz+z
    end
    if total<=1e-8 then profile.finish(b,t);return false end
    if supportSolve(s,mx,my,mz,-nx*total,-ny*total,-nz*total,-tx,-ty,-tz) then balanced=true;break end
    stats.supportRetries=stats.supportRetries+1
  end
  profile.finish(b,t)
  if not balanced then stats.supportBlockedSteps=stats.supportBlockedSteps+1;return false end
  for _,group in ipairs(s.groups) do
    for _,p in ipairs(group) do p.baseX,p.baseY,p.baseZ=p.fx,p.fy,p.fz end
  end
  return true
end
-- One live correction, not another iterative allocation. Preserve a zero
-- wrench even when geometry changes or an individual receiver tapers.
local function liveCap(s,p,x,y,z,mag,support)
  if mag<=1e-8 then return 0 end
  x,y,z=x/mag,y/mag,z/mag
  local cap=nodeLimit(s,p,x,y,z)
  if support and p.part then
    local partCap=resistance.capacity(p.part,x,y,z,s.rate)
    cap=min(cap,partCap*(1-p.part.used)*p.mass/p.part.supportMass)
  end
  return cap
end
local function correct(s,mx,my,mz,fx,fy,fz,tx,ty,tz)
  local cx,cy,cz,m=0,0,0,0
  for _,p in ipairs(s.support) do
    if p.adjustable then local h=p.mass;cx,cy,cz,m=cx+h*p.x,cy+h*p.y,cz+h*p.z,m+h end
  end
  if m<=0 then return end
  cx,cy,cz=cx/m,cy/m,cz/m
  local dx,dy,dz=cross(cx-mx,cy-my,cz-mz,fx,fy,fz)
  local a,b,c,d,e,f=0,0,0,0,0,0
  for _,p in ipairs(s.support) do
    if p.adjustable then
      local x,y,z,h=p.x-cx,p.y-cy,p.z-cz,p.mass
      p.rx,p.ry,p.rz=x,y,z
      a=a+h*(y*y+z*z);b=b-h*x*y;c=c-h*x*z
      d=d+h*(x*x+z*z);e=e-h*y*z;f=f+h*(x*x+y*y)
    end
  end
  local ax,ay,az=solve(a,b,c,d,e,f,tx-dx,ty-dy,tz-dz)
  if not ax then return end
  local scale=1
  local lx,ly,lz=fx/m,fy/m,fz/m
  for _,p in ipairs(s.support) do
    if p.adjustable then
      local x,y,z=cross(ax,ay,az,p.rx,p.ry,p.rz)
      local h=p.mass
      x,y,z=p.fx+h*(x+lx),p.fy+h*(y+ly),p.fz+h*(z+lz)
      local mag=sqrt(x*x+y*y+z*z)
      if mag>1e-8 then scale=min(scale,liveCap(s,p,x,y,z,mag,true)/mag) end
      p.fx,p.fy,p.fz=x,y,z
    end
  end
  return scale
end
local function liveForces(s,mx,my,mz,envelope,refreshed)
  local dx,dy,dz
  if not refreshed then
    local vx,vy,vz=obj:getNodeVelocityVectorXYZ(s.ref)
    dx,dy,dz=vx-s.refVx,vy-s.refVy,vz-s.refVz
  end
  local fx,fy,fz,tx,ty,tz=0,0,0,0,0,0
  for g,group in ipairs(s.groups) do
    for _,p in ipairs(group) do
      if not refreshed then
        local x,y,z=obj:getNodeVelocityVectorXYZ(p.cid);local r=p.resistance
        p.vx,p.vy,p.vz=x,y,z
        p.dvx,p.dvy,p.dvz=x-r.vx-dx,y-r.vy-dy,z-r.vz-dz
      end
      local x,y,z=p.baseX*envelope,p.baseY*envelope,p.baseZ*envelope
      local mag=sqrt(x*x+y*y+z*z)
      local cap=liveCap(s,p,x,y,z,mag,g==2)
      if mag>cap then local k=cap/mag;x,y,z=x*k,y*k,z*k;mag=cap end
      -- Only use supports with known spare capacity; leave saturated and
      -- zero-capacity supports untouched by the residual correction.
      if g==2 then p.adjustable=cap>mag+1e-6 end
      p.fx,p.fy,p.fz=x,y,z
      fx,fy,fz=fx+x,fy+y,fz+z
      local a,b,c=cross(p.x-mx,p.y-my,p.z-mz,x,y,z)
      tx,ty,tz=tx+a,ty+b,tz+c
    end
  end
  if abs(fx)+abs(fy)+abs(fz)+abs(tx)+abs(ty)+abs(tz)<1e-8 then return 1 end
  return correct(s,mx,my,mz,-fx,-fy,-fz,-tx,-ty,-tz)
end
function M.profileState()
  return active and (active.settling and "crumpleSettling" or "crumpleLoading") or "crumpleIdle"
end
function M.step(dt)
  if dt<=0 then return end
  local s=active
  local blocked=blastQuiet>0
  if blocked then blastQuiet=max(0,blastQuiet-dt) end
  if not s then return end
  if s.settling then
    s.settleAge=s.settleAge+dt
    if s.settleAge>=.25 then
      local nx,ny,nz=direction(s)
      if nx then
        for _,p in ipairs(s.patch) do read(s,p) end
        stats.lastCompressionM=compression(s,nx,ny,nz)
      end
      measureBeams(s);stats.finished=stats.finished+1;M.clear()
    end
    return
  end
  s.age=s.age+dt
  local b,t=profile.begin("crumplePositionWork")
  samplePositions(s)
  profile.finish(b,t)
  if blocked then stats.blastStops=stats.blastStops+1;stop(s,'explosion');return end
  if s.age>s.duration then stop(s,'duration');return end
  b,t=profile.begin("crumpleClusterConnectivity")
  local cluster=refreshClusters(s)
  profile.finish(b,t)
  if #s.patch==0 or #s.support<3 then stats.clusterStops=stats.clusterStops+1;stop(s,'cluster');return end
  local mx,my,mz=supportCenter(s)
  local nx,ny,nz=direction(s)
  if not nx then stop(s,'direction');return end
  local compression=compression(s,nx,ny,nz)
  stats.lastCompressionM=compression
  stats.lastPeakCompressionM=max(stats.lastPeakCompressionM,compression)
  stats.peakCompressionM=max(stats.peakCompressionM,compression)
  if s.age>=s.nextSample then measureBeams(s);s.nextSample=s.age+.02 end
  local progress=max(0,compression,stats.lastRestDeltaM)
  if progress>=s.target then stop(s,'target');return end
  local remaining=s.budget-s.work
  if remaining<=.001 then stop(s,'budget');return end
  local refreshed=s.age+1e-9>=s.nextController or nx*s.planNX+ny*s.planNY+nz*s.planNZ<.999
  if refreshed then
    b,t=profile.begin("crumpleController",true)
    s.validPlan=plan(s,cluster,nx,ny,nz,mx,my,mz)
    s.planNX,s.planNY,s.planNZ=nx,ny,nz
    s.nextController=s.age+controllerPeriod
    profile.finish(b,t)
  end
  if not s.validPlan then return end
  b,t=profile.begin("crumpleVelocityBalance")
  local envelope=min(1,s.age/.015)*min(1,(s.target-progress)/(.35*s.target))
  local scale=liveForces(s,mx,my,mz,envelope,refreshed)
  profile.finish(b,t)
  if not scale or scale<=0 then stats.supportBlockedSteps=stats.supportBlockedSteps+1;return end
  b,t=profile.begin("crumpleBudget")
  local power,quadratic,total=0,0,0
  for g,group in ipairs(s.groups) do
    for _,p in ipairs(group) do
      local x,y,z=p.fx,p.fy,p.fz
      power=power+x*p.vx+y*p.vy+z*p.vz
      local mag2=x*x+y*y+z*z
      quadratic=quadratic+mag2/p.mass
      if g==1 then total=total+sqrt(mag2) end
    end
  end
  if quadratic==0 then profile.finish(b,t);return end
  local travel=max(0,power)*dt
  local coeff=quadratic*dt*dt
  scale=min(scale,2*remaining/(travel+sqrt(travel*travel+4*coeff*remaining)))
  profile.finish(b,t)
  if scale<=0 then return end
  stats.peakPatchForceN=max(stats.peakPatchForceN,total*scale)
  if not force then force=float3() end
  b,t=profile.begin("crumpleSubmission")
  local fx,fy,fz,rx,ry,rz=0,0,0,0,0,0
  for _,group in ipairs(s.groups) do
    for _,p in ipairs(group) do
      local x,y,z=p.fx*scale,p.fy*scale,p.fz*scale
      if x~=0 or y~=0 or z~=0 then force:set(x,y,z);obj:applyForceVector(p.cid,force) end
      local mag=sqrt(x*x+y*y+z*z)
      p.lastX,p.lastY,p.lastZ=p.x,p.y,p.z
      p.lastFx,p.lastFy,p.lastFz=x,y,z
      stats.lastPeakForceN=max(stats.lastPeakForceN,mag)
      fx,fy,fz=fx+x,fy+y,fz+z
      local a,b,c=cross(p.x-mx,p.y-my,p.z-mz,x,y,z)
      rx,ry,rz=rx+a,ry+b,rz+c
    end
  end
  s.pending=true
  stats.peakForceN=max(stats.peakForceN,stats.lastPeakForceN)
  stats.peakNetForceN=max(stats.peakNetForceN,sqrt(fx*fx+fy*fy+fz*fz))
  stats.peakNetTorqueNm=max(stats.peakNetTorqueNm,sqrt(rx*rx+ry*ry+rz*rz))
  profile.finish(b,t)
end
return M
