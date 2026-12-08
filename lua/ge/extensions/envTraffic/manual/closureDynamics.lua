-- Single owner of manual and ambient closure hinge motion.
local M={}
local rad=math.pi/180
local deg=180/math.pi
local abs,min,max,sin,cos,exp,sqrt=math.abs,math.min,math.max,math.sin,math.cos,math.exp,math.sqrt
local function clamp(v,a,b) return max(a,min(b,v)) end
local function sign(v) return v<0 and -1 or 1 end

-- Acceleration units are radians/s^2; moveSpeed uses GTA's 1/50 s scale.
local DAMPING=2.4
local KINETIC_FRICTION=0.22
local STATIC_FRICTION=0.32
local REST_OMEGA=0.020
local REST_SECONDS=0.30
local AERO_SPEED_DEADBAND=0.6
local AERO_CLOSE_PER_MPS_SQUARED=0.018
local AERO_CLOSE_LIMIT=16
local AERO_BARN_OPEN_PER_MPS_SQUARED=0.038
local AERO_BARN_OPEN_LIMIT=18
local LATCH_IMPACT_OMEGA=0.90
local SOFT_CLOSE_REBOUND=0.20
local SOFT_CLOSE_AJAR=2.5*rad
local BOUNCE_SPEED=0.16
local STILL_SPEED=0.35
local STILL_TURN_SPEED=0.05

function M.new()
  return {parts={},prepared={},count=0,lastVX=nil,lastVY=nil,lastVZ=nil,
    lastTX=nil,lastTY=nil,lastTZ=nil}
end

function M.clear(controller,permanent)
  for id in pairs(controller.parts) do controller.parts[id]=nil end
  if permanent then controller.prepared={} end
  controller.count=0
  controller.lastVX,controller.lastVY,controller.lastVZ=nil,nil,nil
  controller.lastTX,controller.lastTY,controller.lastTZ=nil,nil,nil
end

function M.stop(controller,id)
  if controller.parts[id] then
    controller.parts[id]=nil
    controller.count=controller.count-1
  end
end

local function sampleMotion(c,state)
  local v,t=state.moveSpeed,state.turnSpeed
  local vx,vy,vz=v.x*50,v.y*50,v.z*50
  local tx,ty,tz=t.x*50,t.y*50,t.z*50
  local ax,ay,az,px,py,pz=0,0,0,0,0,0
  if c.lastVX then
    ax=clamp((vx-c.lastVX)*30,-40,40)
    ay=clamp((vy-c.lastVY)*30,-40,40)
    az=clamp((vz-c.lastVZ)*30,-40,40)
    px=clamp((tx-c.lastTX)*30,-16,16)
    py=clamp((ty-c.lastTY)*30,-16,16)
    pz=clamp((tz-c.lastTZ)*30,-16,16)
    if max(sqrt(vx*vx+vy*vy+vz*vz),sqrt(c.lastVX*c.lastVX+c.lastVY*c.lastVY+c.lastVZ*c.lastVZ))<STILL_SPEED then
      ax,ay,az=0,0,0
    end
    if max(sqrt(tx*tx+ty*ty+tz*tz),sqrt(c.lastTX*c.lastTX+c.lastTY*c.lastTY+c.lastTZ*c.lastTZ))<STILL_TURN_SPEED then
      px,py,pz=0,0,0
    end
  end
  c.lastVX,c.lastVY,c.lastVZ=vx,vy,vz
  c.lastTX,c.lastTY,c.lastTZ=tx,ty,tz
  return ax,ay,az,px,py,pz,sqrt(vx*vx+vy*vy+vz*vz)
end

local function makePart(id,hinge,initial)
  local kind=hinge.motionType or 'standard'
  local axis=hinge.axis or (id:find('door_',1,true) and 'z' or 'x')
  local direction=(tonumber(hinge.direction) or 1)<0 and -1 or 1
  local pivot=hinge.pivot or {0,0,0}
  local rx,ry,rz=0,0,0
  if axis=='z' then
    if kind=='rear_cargo_door' then
      rx=(tonumber(pivot[1]) or 0)>0 and -0.48 or 0.48
    else
      ry=0.60
    end
  elseif kind=='drop_tailgate' then
    rz=0.52
  elseif kind=='liftgate' then
    rz=-0.58
  else
    ry=direction*0.64
  end
  local radiusSq=rx*rx+ry*ry+rz*rz
  local maxAngle=max(0,tonumber(hinge.maxAngle) or 75)*rad
  local angle=clamp((tonumber(initial) or 0)*rad,0,maxAngle)
  angle=max(angle,min(maxAngle,9*rad))
  return {id=id,kind=kind,axis=axis,direction=direction,
    rx=rx,ry=ry,rz=rz,inertia=radiusSq/3+0.085,
    limit=maxAngle,minAngle=min(maxAngle,SOFT_CLOSE_AJAR),
    angle=angle,omega=(kind=='drop_tailgate' and 0.75 or 1.35),
    sleeping=false,latched=false,restSeconds=0}
end

function M.prepare(c,car,preparedMeshes)
  c.prepared={}
  local h=car.vehicleDef.hybrid
  for id,hinge in pairs(h.closureHinges or h.doorHinges or {}) do
    if preparedMeshes[id] and hinge.poses and #hinge.poses>0 then
      local p=makePart(id,hinge,0)
      if p.limit>0 then c.prepared[id]=p end
    end
  end
end
local function resetPart(p,initial)
  p.angle=max(clamp((initial or 0)*rad,0,p.limit),min(p.limit,9*rad))
  p.omega=p.kind=='drop_tailgate' and .75 or 1.35
  p.sleeping=false;p.latched=false;p.restSeconds=0;p.hingeStrain=nil;p.noRelatch=nil;p.grabDriven=nil
end
function M.releaseAll(c,car,state,setAngle,exclude)
  if not car or not car.nativeComponents or not state then
    return false,'Spawn a manual hybrid vehicle first'
  end
  local hybrid=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinges=hybrid.closureHinges or hybrid.doorHinges or {}
  for id in pairs(c.parts) do c.parts[id]=nil end
  local count=0
  for id,hinge in pairs(hinges) do
    if not (exclude and exclude[id]) and (hinge.mode=='baked-poses-v1' or hinge.mode=='shared-geometry-poses-v1'
        or hinge.mode=='procedural-closures-v1') and hinge.poses and #hinge.poses>=1 then
      local p=c.prepared[id]
      if p then
        resetPart(p,(car._hybridClosureAngles or {})[id])
        c.parts[id]=p
        setAngle(car,id,p.angle*deg)
        count=count+1
      end
    end
  end
  c.count=count
  c.lastVX,c.lastVY,c.lastVZ=nil,nil,nil
  c.lastTX,c.lastTY,c.lastTZ=nil,nil,nil
  if count==0 then return false,'No supported closure hinges in this vehicle' end
  return true,count
end

-- An impact releases one latch into the existing physics solver. It never
-- starts an independent animation or resets another released door.
function M.releaseOne(c,car,state,id,openingOmega,setAngle)
  if not car or not car.nativeComponents or not state then return false end
  local hybrid=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinge=(hybrid.closureHinges or hybrid.doorHinges or {})[id]
  if not hinge or not hinge.poses or #hinge.poses<1 then return false end
  local p=c.parts[id]
  if not p then
    p=c.prepared[id]
    if not p then return false end
    resetPart(p,0)
    p.angle=p.minAngle
    p.omega=0
    c.parts[id]=p
    c.count=c.count+1
  end
  p.latched=false
  p.sleeping=false
  p.restSeconds=0
  p.omega=clamp(p.omega+max(0,tonumber(openingOmega) or 0),0,4.2)
  setAngle(car,id,p.angle*deg)
  return true
end

-- External grab torque releases the existing joint, retaining a manually held angle.
function M.releaseGrab(c,car,state,id,setAngle)
  local angle=(car._hybridClosureAngles or {})[id] or 0
  if not M.releaseOne(c,car,state,id,0,setAngle) then return false end
  local p=c.parts[id]
  p.angle=clamp(angle*rad,p.minAngle,p.limit)
  setAngle(car,id,p.angle*deg)
  return true
end

-- Return the accepted change in angular velocity so the caller can subtract
-- precisely that relative momentum from the parent wrench.
function M.applyGrabImpulse(p,delta)
  local omega=p.omega
  local nextOmega=clamp(omega+delta,-4.2,4.2)
  if p.angle<=p.minAngle then nextOmega=max(0,nextOmega)
  elseif p.angle>=p.limit then nextOmega=min(0,nextOmega) end
  delta=nextOmega-omega
  p.omega=nextOmega
  if delta~=0 then p.sleeping=false;p.restSeconds=0;p.grabDriven=true end
  return delta
end

-- Rear panels with horizontal hinges use gravity and their hinge dynamics,
-- not the generic side-door closing drag.
local function aerodynamicDrive(p,speed)
  if p.kind=='drop_tailgate' or p.kind=='liftgate' then return 0 end
  local v=max(0,speed-AERO_SPEED_DEADBAND)
  if v<=0 then return 0 end
  local exposed=0.2+0.8*sin(clamp(p.angle/max(p.limit,0.001),0,1)*math.pi*0.5)
  if p.kind=='rear_cargo_door' then
    return min(AERO_BARN_OPEN_LIMIT,AERO_BARN_OPEN_PER_MPS_SQUARED*v*v*exposed)
  end
  if p.angle<=0 then return 0 end
  return -min(AERO_CLOSE_LIMIT,AERO_CLOSE_PER_MPS_SQUARED*v*v*exposed)
end

-- Converter closure geometry uses local X=-right, Y=-forward, Z=up.
-- Project gravity and chassis acceleration into that same hinge basis.
local function apparentBodyAcceleration(state,ax,ay,az)
  local r,f,u=state.right,state.forward,state.up
  local gx=9.81*r.z+(r.x*ax+r.y*ay+r.z*az)
  local gy=9.81*f.z+(f.x*ax+f.y*ay+f.z*az)
  local gz=-9.81*u.z-(u.x*ax+u.y*ay+u.z*az)
  return gx,gy,gz
end

local function updatePart(p,drive,dt)
  if p.latched then return false end
  -- An unlatched panel cannot enter the latch gap, including at rest.
  local stop=p.minAngle or min(p.limit,SOFT_CLOSE_AJAR)
  local oldAngle=p.angle
  if p.angle<stop then p.angle=stop end
  if p.angle<=stop and drive<0 then
    drive=0
    if p.omega>0 and p.omega<=BOUNCE_SPEED then p.omega=0 end
  elseif p.angle>=p.limit and drive>0 then
    drive=0
    if p.omega<0 and -p.omega<=BOUNCE_SPEED then p.omega=0 end
  end
  if p.sleeping then
    if abs(drive)<=STATIC_FRICTION then return abs(p.angle-oldAngle)>1e-10 end
    p.sleeping=false
    p.restSeconds=0
  end

  local omega=p.omega
  if abs(omega)<REST_OMEGA and abs(drive)<=STATIC_FRICTION then
    omega=0
    p.restSeconds=p.restSeconds+dt
    if p.restSeconds>=REST_SECONDS then p.sleeping=true end
  else
    p.restSeconds=0
    local frictionDirection=abs(omega)>0.000001 and sign(omega) or sign(drive)
    local effectiveAccel=drive-KINETIC_FRICTION*frictionDirection
    local nextOmega=clamp((omega+effectiveAccel*dt)*exp(-DAMPING*dt),-4.2,4.2)
    if omega~=0 and nextOmega*omega<=0 and abs(drive)<=STATIC_FRICTION then
      nextOmega=0
    end
    omega=nextOmega
  end

  local nextAngle=p.angle+omega*dt
  if nextAngle<=stop and omega<0 then
    if -omega>=LATCH_IMPACT_OMEGA and not p.noRelatch then
      -- Only the slam opens the final 2.5-degree travel to the native latch.
      p.angle=0
      omega=0
      p.latched=true
      p.sleeping=true
    else
      p.angle=stop
      omega=-omega*SOFT_CLOSE_REBOUND
      if omega<REST_OMEGA then omega=0 end
    end
  else
    p.angle=clamp(nextAngle,stop,p.limit)
    if p.angle>=p.limit and omega>0 then
      omega=omega>BOUNCE_SPEED and -omega*0.18 or 0
    end
  end
  p.omega=omega
  if omega==0 and p.angle==oldAngle and p.restSeconds<REST_SECONDS then
    p.restSeconds=min(REST_SECONDS,p.restSeconds+dt)
    if p.restSeconds>=REST_SECONDS then p.sleeping=true end
  end
  return abs(p.angle-oldAngle)>1e-10
end

local function updateHinges(c,state,dt,setAngle,car,onLatched)
  if c.count<=0 or not state then return end
  local ax,ay,az,px,py,pz,speed=sampleMotion(c,state)
  local right,forward,up=state.right,state.forward,state.up
  if not (right and forward and up) then return end
  local fx,fy,fz=apparentBodyAcceleration(state,ax,ay,az)
  local pitch=-(right.x*px+right.y*py+right.z*pz)
  local yaw=up.x*px+up.y*py+up.z*pz
  for id,p in pairs(c.parts) do
    local theta=p.direction*p.angle
    local cs,ss=cos(theta),sin(theta)
    local torque,rotAccel
    local bx,by,bz=fx,fy,fz
    local yawDrive,pitchDrive=yaw,pitch
    if p.grabDriven then
      -- The articulated grab has already integrated the joint's reaction to
      -- its own chassis impulse. Do not feed that impulse back through the
      -- legacy apparent-acceleration approximation on this hinge update.
      bx,by,bz=apparentBodyAcceleration(state,0,0,0)
      yawDrive,pitchDrive=0,0
      p.grabDriven=nil
    end
    if p.axis=='z' then
      local rx=p.rx*cs-p.ry*ss
      local ry=p.rx*ss+p.ry*cs
      torque=rx*by-ry*bx
      rotAccel=yawDrive
    else
      local ry=p.ry*cs-p.rz*ss
      local rz=p.ry*ss+p.rz*cs
      torque=ry*bz-rz*by
      rotAccel=pitchDrive
    end
    local accel=p.direction*(torque*0.42/p.inertia-rotAccel*0.55)
    if p.kind=='liftgate' then
      accel=accel+8.0*(p.limit*0.75-p.angle)
    end
    accel=clamp(accel+aerodynamicDrive(p,speed),-24,24)
    if updatePart(p,accel,dt) and setAngle then
      setAngle(car,id,p.angle*deg)
    end
    if p.latched then
      if onLatched then onLatched(id) end
      M.stop(c,id)
    end
  end
end

function M.update(c,car,state,dt,setAngle,onLatched)
  if not car then return end
  updateHinges(c,state,dt,setAngle,car,onLatched)
end
-- Same hinge motion as car closures, adapted once to SI aircraft velocities.
function M.releaseAircraft(c,id,hinge,impulse)
  local p=c.parts[id]
  if not p then
    p=makePart(id,hinge,0)
    p.angle=p.minAngle
    p.omega=0
    c.parts[id]=p;c.count=c.count+1
  end
  p.latched=false;p.sleeping=false;p.restSeconds=0
  p.omega=clamp(p.omega+clamp(impulse or 1,0,4.2),0,4.2)
  return true
end
function M.updateAircraft(c,state,dt)
  if c.count<=0 or not state or not state.vel then return end
  local proxy=c.aircraftProxy
  if not proxy then
    proxy={moveSpeed={x=0,y=0,z=0},turnSpeed={x=0,y=0,z=0}}
    c.aircraftProxy=proxy
  end
  local v,t=proxy.moveSpeed,proxy.turnSpeed
  v.x,v.y,v.z=state.vel.x/50,state.vel.y/50,state.vel.z/50
  local w=state.angVel
  t.x,t.y,t.z=w.x/50,w.y/50,w.z/50
  proxy.right,proxy.forward,proxy.up=state.right,state.forward,state.up
  updateHinges(c,proxy,dt)
end
function M.count(c) return c.count end
function M.sleepCount(c)
  local n=0
  for _,p in pairs(c.parts) do if p.sleeping then n=n+1 end end
  return n
end
function M.isReleased(c,id) return c.parts[id]~=nil end
return M
