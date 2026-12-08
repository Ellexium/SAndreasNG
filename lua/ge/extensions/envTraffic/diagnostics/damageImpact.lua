-- Passive contact attribution and impact-triggered state transitions.
-- The pair solver remains the sole source of collision forces.
local M={}
local sensors=require("envTraffic/diagnostics/damageSensors")
local abs,sqrt,max,min=math.abs,math.sqrt,math.max,math.min
local SENSOR_MARGIN=0.18
local SECONDARY_MARGIN=0.035
local DAMAGE_IMPULSE_NS=450
local POP_TORQUE_NS_M=65
local POP_SHOCK_NS=1300
local MIN_IMPACT_MPS=1.4
local REPEAT_SECONDS=0.40
local function finite(x) return type(x)=='number' and x==x and abs(x)<1e7 end
local function dot(x,y,z,v) return x*v.x+y*v.y+z*v.z end
local function closestSurface(box,px,py,pz)
  local dx,dy,dz=px-box.center.x,py-box.center.y,pz-box.center.z
  local hx,hy,hz=box.halfExtents[1],box.halfExtents[2],box.halfExtents[3]
  local x,y,z=abs(dot(dx,dy,dz,box.x)),abs(dot(dx,dy,dz,box.y)),abs(dot(dx,dy,dz,box.z))
  local ax,ay,az=max(0,x-hx),max(0,y-hy),max(0,z-hz)
  if ax>0 or ay>0 or az>0 then return sqrt(ax*ax+ay*ay+az*az) end
  return min(hx-x,hy-y,hz-z)
end
function M.new()
  return {events=0,matched=0,damageChanges=0,popReleases=0,lastPart=nil,
    lastReason='no contacts',cooldowns={},lastImpulseNs=0,lastSpeedMps=0,
    lastWheelLandingAt=-1e9}
end
function M.reset(c)
  c.events=0;c.matched=0;c.damageChanges=0;c.popReleases=0
  c.lastWheelLandingAt=-1e9
  c.lastPart=nil;c.lastReason='no contacts';c.lastImpulseNs=0;c.lastSpeedMps=0
  c.cooldowns={}
end
function M.snapshot(c)
  return {events=c.events,matched=c.matched,damageChanges=c.damageChanges,
    popReleases=c.popReleases,lastPart=c.lastPart,lastReason=c.lastReason,
    lastImpulseNs=c.lastImpulseNs,lastSpeedMps=c.lastSpeedMps}
end
local function candidates(sensor,car,pose,offset,px,py,pz)
  local h=car.vehicleDef.hybrid
  local hinges=h.closureHinges or h.doorHinges or {}
  local angles=car._hybridContinuousClosureAngles or car._hybridClosureAngles or {}
  local measured={}
  local best=1e9
  for _,id in ipairs(sensor.order) do
    local entry=sensor.parts[id]
    local a=angles[id] or (car._hybridClosureAngles or {})[id] or 0
    local damaged=(car._hybridDamage or {})[id]==true
    local box=sensors.worldBox(entry,hinges[id],a,pose,offset,damaged)
    if box then
      local dist=closestSurface(box,px,py,pz)
      if dist<=SENSOR_MARGIN then
        measured[#measured+1]={id=id,dist=dist,hinge=hinges[id]}
        if dist<best then best=dist end
      end
    end
  end
  if best==1e9 then return nil end
  local found={}
  for _,hit in ipairs(measured) do
    if hit.dist<=best+SECONDARY_MARGIN then found[#found+1]=hit end
  end
  return found
end
local function hingeTorque(hinge,pose,offset,px,py,pz,ix,iy,iz)
  if not hinge or not hinge.pivot then return 0 end
  local p=hinge.pivot
  local right,forward,up=pose.right,pose.forward,pose.up
  local pxh=pose.pos.x-right.x*p[1]-forward.x*p[2]+up.x*(p[3]+(offset or 0))
  local pyh=pose.pos.y-right.y*p[1]-forward.y*p[2]+up.y*(p[3]+(offset or 0))
  local pzh=pose.pos.z-right.z*p[1]-forward.z*p[2]+up.z*(p[3]+(offset or 0))
  local rx,ry,rz=px-pxh,py-pyh,pz-pzh
  local tx,ty,tz=ry*iz-rz*iy,rz*ix-rx*iz,rx*iy-ry*ix
  local axis=hinge.axis=='x' and right or up
  local sign=(hinge.axis=='x' and -1 or 1)*(tonumber(hinge.direction) or 1)
  return (tx*axis.x+ty*axis.y+tz*axis.z)*sign
end
-- Contact rows: world xyz, signed impulse into manual chassis (N*s), approach m/s.
-- A single physics reply can affect several components, once each.
function M.process(c,sensor,car,pose,offset,contacts,now,damage,release,reportHit)
  if not car or not pose or not sensor or sensor.count==0 or type(contacts)~='table' then return 0 end
  local parts={}
  for _,row in ipairs(contacts) do
    if type(row)=='table' then
      local px,py,pz,ix,iy,iz,speed=row[1],row[2],row[3],row[4],row[5],row[6],row[7]
      if finite(px) and finite(py) and finite(pz) and finite(ix) and finite(iy) and finite(iz) and finite(speed) then
        local impulse=sqrt(ix*ix+iy*iy+iz*iz)
        if impulse>0.01 then
          c.events=c.events+1
          local hits=candidates(sensor,car,pose,offset,px,py,pz)
          if hits then
            local share=1/#hits
            for _,hit in ipairs(hits) do
              sensors.markHit(sensor,hit.id,px,py,pz)
              local p=parts[hit.id]
              if not p then p={impulse=0,torque=0,speed=0,hinge=hit.hinge,source=tonumber(row[10]) or 0};parts[hit.id]=p end
              p.impulse=p.impulse+impulse*share
              if speed>p.speed then p.speed=speed end
              p.torque=p.torque+hingeTorque(hit.hinge,pose,offset,px,py,pz,ix*share,iy*share,iz*share)
              c.matched=c.matched+1
            end
          end
        end
      end
    end
  end
  local changed=0
  for id,p in pairs(parts) do
    c.lastPart=id;c.lastImpulseNs=p.impulse;c.lastSpeedMps=p.speed
    local damagingContact=p.speed>=MIN_IMPACT_MPS and
      (now or 0)>=(c.cooldowns[id] or -1) and p.impulse>=DAMAGE_IMPULSE_NS
    if p.speed<MIN_IMPACT_MPS then
      c.lastReason='low approach speed'
    elseif (now or 0)<(c.cooldowns[id] or -1) then
      c.lastReason='cooldown'
    else
      local damaged=p.impulse>=DAMAGE_IMPULSE_NS
      local popped=p.hinge and (p.torque>=POP_TORQUE_NS_M or p.impulse>=POP_SHOCK_NS)
      if damaged and not (car._hybridDamage or {})[id] and damage(id) then
        c.damageChanges=c.damageChanges+1;changed=changed+1
      end
      if popped then
        local vel=min(3.8,max(0.55,p.torque*0.012))
        if release(id,vel) then c.popReleases=c.popReleases+1;changed=changed+1 end
      end
      c.lastReason=changed>0 and 'impact applied' or 'below damage / release threshold'
      if damaged or popped then c.cooldowns[id]=(now or 0)+REPEAT_SECONDS end
    end
    -- The chance-to-detach path runs after ordinary visual damage, so the
    -- fragment handoff always receives its prewarmed damaged variant.
    if reportHit then reportHit(id,p.impulse,p.speed,now,false,false,nil,p.source,damagingContact) end
  end
  return changed
end

-- A body-wide suspension shock opens only real authored hinges. It does not
-- switch any component's damage state or require a fabricated impact point.
function M.popWheelLanding(c,car,impulseNs,speedMps,now,release)
  if not car or not car.vehicleDef or not release or
      (tonumber(speedMps) or 0)<4.5 or (tonumber(impulseNs) or 0)<1800 or
      (now or 0)-(c.lastWheelLandingAt or -1e9)<1.0 then return 0 end
  c.lastWheelLandingAt=now or 0
  local h=car.vehicleDef.hybrid or {}
  local hinges=h.closureHinges or h.doorHinges or {}
  local ids={}
  for id,hinge in pairs(hinges) do
    if hinge.poses and #hinge.poses>0 then ids[#ids+1]=id end
  end
  local function priority(id)
    if id:find('bonnet',1,true) or id:find('hood',1,true) then return 1 end
    if id:find('boot',1,true) or id:find('trunk',1,true) or id:find('tailgate',1,true) then return 2 end
    if id:find('door',1,true) then return 3 end
    return 4
  end
  table.sort(ids,function(a,b)
    local ra,rb=priority(a),priority(b)
    return ra==rb and a<b or ra<rb
  end)
  local limit=speedMps>=9 and 4 or speedMps>=6.5 and 2 or 1
  local n=0
  for i=1,#ids do
    local id=ids[i]
    local angle=(car._hybridContinuousClosureAngles or {})[id]
      or (car._hybridClosureAngles or {})[id] or 0
    if angle<3.0 and release(id,min(2.2,max(0.8,speedMps*0.18))) then
      n=n+1;c.popReleases=c.popReleases+1
      c.lastPart=id
      if n>=limit then break end
    end
  end
  c.lastImpulseNs=impulseNs;c.lastSpeedMps=speedMps
  c.lastReason=n>0 and 'wheel landing: latch released, no damage' or 'wheel landing: no eligible latch'
  return n
end
return M
