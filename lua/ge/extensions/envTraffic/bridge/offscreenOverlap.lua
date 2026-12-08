-- Detection only: the fleet owns retirement, the bridge owns job poses and admission.
local M={}
local lod=require('envTraffic/presentation/lod')
local narrowRoadPass=require('envTraffic/ai/narrowRoadPass')
local abs,sqrt,min,max=math.abs,math.sqrt,math.min,math.max
local DEPTH=.25

local function bounds(job,car)
  local s=car.state
  -- A horizontal SAT is only appropriate for approximately upright road bodies.
  if s.up.z<.97 then return false end
  local p,f=s.pos,s.forward
  local fx,fy=f.x,f.y
  local length2=fx*fx+fy*fy
  if length2<.01 then return false end
  local inv=1/sqrt(length2)
  fx,fy=fx*inv,fy*inv
  local hx,hy=car.halfWidth,(car.frontExtent+car.rearExtent)*.5
  local offset=(car.frontExtent-car.rearExtent)*.5
  local x,y=p.x+fx*offset,p.y+fy*offset
  local ex,ey=hx*abs(fy)+hy*abs(fx),hx*abs(fx)+hy*abs(fy)
  job._overlapX,job._overlapY=x,y
  job._overlapFx,job._overlapFy=fx,fy
  job._overlapWidth,job._overlapLength=hx,hy
  job._overlapMinX,job._overlapMaxX=x-ex,x+ex
  job._overlapMinY,job._overlapMaxY=y-ey,y+ey
  -- Keep the common vertical interior of the tilted box; do not cull traffic
  -- from a broad-phase overlap between ramps or stacked road surfaces.
  local z=p.z+offset*f.z
  local margin=hx*abs(s.right.z)+hy*abs(f.z)
  job._overlapMinZ=z-car.chassisBottomExtent*s.up.z+margin
  job._overlapMaxZ=z+car.chassisTopExtent*s.up.z-margin
  return job._overlapMaxZ-job._overlapMinZ>DEPTH
end

local function intersects(a,b)
  local dx,dy=b._overlapX-a._overlapX,b._overlapY-a._overlapY
  local ax,ay,bx,by=a._overlapFx,a._overlapFy,b._overlapFx,b._overlapFy
  local aw,al,bw,bl=a._overlapWidth,a._overlapLength,b._overlapWidth,b._overlapLength
  local c,d=abs(ax*bx+ay*by),abs(ax*by-ay*bx)
  return aw+bw*c+bl*d-abs(dx*ay-dy*ax)>DEPTH and
    al+bw*d+bl*c-abs(dx*ax+dy*ay)>DEPTH and
    bw+aw*c+al*d-abs(dx*by-dy*bx)>DEPTH and
    bl+aw*d+al*c-abs(dx*bx+dy*by)>DEPTH
end

local function eligible(job,clock,realClock)
  local car=job.car
  if not job.configured or not car or car.parkedStatus or car.dormant or car.paused or car.manualControlled or
      car._catalogManual or car._ambientAwaitingPose or car._ambientEmergencyPending or
      car._ambientPhaseQuarantineRequested or car._trafficPhysicalEligible~=false then return false end
  return job.lastSeen>=clock-.35 and job.lastSeenReal and job.lastSeenReal>=realClock-1
end

local function canRetire(car,protectedId)
  return not (car.dormant or car.paused or car.manualControlled or car._catalogManual or
    car.disabled or car._playerInteracted or car.id==protectedId or car._ambientAwaitingPose or
    car._ambientEmergencyPending or car._ambientPhaseQuarantineRequested or car._ambientFalling or
    car._overtakeEscape or car._queueBreaker)
end

local function cameraDistance2(car,cam)
  local p,c=car.state.pos,cam.pos
  local x,y,z=p.x-c.x,p.y-c.y,p.z-c.z
  return x*x+y*y+z*z
end

local function offscreen(car,cam,th,tv)
  if lod.visible(cam,car,th,tv) then return false end
  -- A submitted visible pose can lag the authoritative worker pose.
  return not (car.renderPose and (car._bodyVisible or car._nativeVisible) and
    lod.visible(cam,car,th,tv,car.renderPose))
end

function M.clear(w)
  local order=w._overlapOrder
  if not order then return end
  for i=#order,1,-1 do
    order[i]._overlapListed=nil
    order[i]=nil
  end
end

function M.scan(w,cam,clock,realClock,protectedId,retire,playerPos)
  if not cam or not retire then M.clear(w);return 0 end
  local order=w._overlapOrder
  if not order then order={};w._overlapOrder=order end
  local stamp=(w._overlapStamp or 0)+1
  w._overlapStamp=stamp
  local count=#order
  local victims=0
  for _,job in ipairs(w.jobs) do
    if eligible(job,clock,realClock) and bounds(job,job.car) then
      job._overlapStamp=stamp
      local victim=canRetire(job.car,protectedId)
      job._overlapVictim=victim
      if victim then victims=victims+1 end
      if not job._overlapListed then
        count=count+1;order[count]=job;job._overlapListed=true
      end
    end
  end
  -- Preserve the previous sweep ordering across samples and discard removed jobs.
  local n=0
  for i=1,count do
    local job=order[i]
    if job._overlapStamp==stamp then n=n+1;order[n]=job
    else job._overlapListed=nil end
  end
  for i=n+1,count do order[i]=nil end
  if n<2 or victims==0 then return 0 end
  for i=2,n do
    local a=order[i]
    local x,k=a._overlapMinX,i-1
    while k>=1 and order[k]._overlapMinX>x do order[k+1]=order[k];k=k-1 end
    order[k+1]=a
  end
  local retired=0
  local th,tv=cam.tanH*1.1,cam.tanV*1.1
  for i=1,n-1 do
    local a=order[i]
    if not a.car.dormant then
      for k=i+1,n do
        local b=order[k]
        if b._overlapMinX>=a._overlapMaxX-DEPTH then break end
        if not b.car.dormant and (a._overlapVictim or b._overlapVictim) and
            ((a.lastRateFar~=nil and a.lastPhysicalEligible==false) or
              (b.lastRateFar~=nil and b.lastPhysicalEligible==false)) and
            min(a._overlapMaxX,b._overlapMaxX)-b._overlapMinX>DEPTH and
            min(a._overlapMaxY,b._overlapMaxY)-max(a._overlapMinY,b._overlapMinY)>DEPTH and
            min(a._overlapMaxZ,b._overlapMaxZ)-max(a._overlapMinZ,b._overlapMinZ)>DEPTH and
            intersects(a,b) then
          local ac,bc=a.car,b.car
          local victim
          if a._overlapVictim and b._overlapVictim then
            local ad,bd=cameraDistance2(ac,cam),cameraDistance2(bc,cam)
            victim=(ad>bd or (ad==bd and ac.id>bc.id)) and ac or bc
          else victim=a._overlapVictim and ac or bc end
          if offscreen(ac,cam,th,tv) and offscreen(bc,cam,th,tv) and
              not (playerPos and narrowRoadPass.eligible(ac,ac.ai,bc,bc.ai,playerPos.x,playerPos.y,playerPos.z)) then
            -- A failed queue submission leaves the vehicle live; do not repeatedly
            -- attempt retirement against the same unavailable worker this cycle.
            if not retire(victim,'offscreen_penetration') then return retired end
            retired=retired+1
            if victim==ac then break end
          end
        end
      end
    end
  end
  return retired
end

return M
