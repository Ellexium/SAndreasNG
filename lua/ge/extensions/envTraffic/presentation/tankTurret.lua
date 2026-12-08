-- Articulated GTA SA tank turret, attached to the same IDE tank classification
-- that enables twelve independent Rhino roadwheel visuals. Visual-only.
local M={}
local sin,cos,pi=math.sin,math.cos,math.pi
local settings=require("envTraffic/config/tankTurretSettings")
function M.new(pivots)
  return {pivots=pivots,yaw=0,pitch=0,
    yawSpeed=45,pitchSpeed=25,pitchMin=-5,pitchMax=40,
    yawVelocity=0,pitchVelocity=0}
end
-- The minimum elevation rises smoothly toward the rear. Yaw zero is forward.
-- A cosine ramp has zero derivative at the front and at the rear transition.
function M.pitchLimits(yaw,cfg)
  cfg=cfg or settings.get()
  local rearDistance=math.abs((yaw+180)%360-180)
  local ramp=math.min(1,rearDistance/math.max(1,cfg.rearTransitionDegrees))
  local blend=(1-math.cos(ramp*pi))*0.5
  local lower=cfg.pitchLowerFront+(cfg.pitchLowerRear-cfg.pitchLowerFront)*blend
  return math.min(lower,cfg.pitchUpper),cfg.pitchUpper
end
local function approachMotor(velocity,error,maxSpeed,accel,decel,dt)
  -- Braking-distance control avoids overshoot and eases to a genuine stop.
  local sign=error<0 and -1 or 1
  local desired=sign*math.min(maxSpeed,math.sqrt(2*decel*math.abs(error)))
  local rate=(velocity*desired<0 or math.abs(desired)>math.abs(velocity)) and accel or decel
  local dv=math.max(-rate*dt,math.min(rate*dt,desired-velocity))
  local newVel=velocity+dv
  local movement=newVel*dt
  if math.abs(movement)>=math.abs(error) and movement*error>=0 then return error,0 end
  return movement,newVel
end
function M.step(turret,dt)
  if not turret then return end
  -- A released key removes the target but does not instantly erase motor momentum.
  -- Coast to rest under the SAME braking rates as camera targeting.
  if not turret.cameraAiming then
    local cfg=settings.get()
    local remaining=math.max(0,math.min(tonumber(dt) or 0,0.15))
    while remaining>1e-7 do
      local h=math.min(remaining,1/120);remaining=remaining-h
      local function brake(velocity,deceleration)
        local dv=deceleration*h
        if velocity>0 then return math.max(0,velocity-dv) end
        return math.min(0,velocity+dv)
      end
      local oldYaw=turret.yawVelocity or 0
      local oldPitch=turret.pitchVelocity or 0
      local yawV=brake(oldYaw,cfg.yawDeceleration)
      local pitchV=brake(oldPitch,cfg.pitchDeceleration)
      turret.yaw=(turret.yaw+(oldYaw+yawV)*0.5*h)%360
      local low,high=M.pitchLimits(turret.yaw,cfg)
      turret.pitch=math.max(low,math.min(high,turret.pitch+(oldPitch+pitchV)*0.5*h))
      if turret.pitch<=low and pitchV<0 or turret.pitch>=high and pitchV>0 then pitchV=0 end
      turret.yawVelocity=yawV;turret.pitchVelocity=pitchV
    end
  end
  local low,high=M.pitchLimits(turret.yaw,settings.get())
  turret.pitch=math.max(low,math.min(high,turret.pitch))
end
function M.stopAim(turret)
  if turret then turret.cameraAiming=false end
end
-- Camera forward is world-space. Convert into chassis-local axes, then
-- smoothly approach the constrained target with independent yaw/pitch motors.
function M.aimAtCamera(turret,cameraForward,x,y,z,dt,origin)
  -- Never accept a new camera target or move motors while simulation is paused.
  if not (tonumber(dt) and tonumber(dt)>0) then return false end
  if not turret or not cameraForward or not x or not y or not z then return false end
  local fx,fy,fz=tonumber(cameraForward.x),tonumber(cameraForward.y),tonumber(cameraForward.z)
  if not (fx and fy and fz) then return false end
  local lx=fx*x.x+fy*x.y+fz*x.z
  local ly=fx*y.x+fy*y.y+fz*y.z
  local lz=fx*z.x+fy*z.y+fz*z.z
  local horizontal=math.sqrt(lx*lx+ly*ly)
  if horizontal<0.0001 then return false end
  local cfg=settings.get()
  local targetYaw=math.deg(math.atan2(lx,-ly))%360
  local low,high=M.pitchLimits(targetYaw,cfg)
  local targetPitch=math.max(low,math.min(high,math.deg(math.atan2(lz,horizontal))))
  local remaining=math.max(0,math.min(tonumber(dt) or 0,0.15))
  turret.cameraAiming=true
  -- Substeps give consistent damping during fluctuating frame rates.
  while remaining>0 do
    local h=math.min(remaining,1/120)
    remaining=remaining-h
    local yawError=(targetYaw-turret.yaw+540)%360-180
    local yawMove,yawV=approachMotor(turret.yawVelocity or 0,yawError,cfg.yawSpeed,cfg.yawAcceleration,cfg.yawDeceleration,h)
    turret.yaw=(turret.yaw+yawMove)%360
    turret.yawVelocity=yawV
    local currentLow,currentHigh=M.pitchLimits(turret.yaw,cfg)
    -- Apply the current yaw-dependent lower bound while traversing the rear.
    local constrainedTarget=math.max(currentLow,math.min(currentHigh,targetPitch))
    local pitchMove,pitchV=approachMotor(turret.pitchVelocity or 0,constrainedTarget-turret.pitch,cfg.pitchSpeed,cfg.pitchAcceleration,cfg.pitchDeceleration,h)
    turret.pitch=math.max(currentLow,math.min(currentHigh,turret.pitch+pitchMove))
    turret.pitchVelocity=pitchV
    if turret.pitch==currentLow and pitchV<0 then turret.pitchVelocity=0 end
    if turret.pitch==currentHigh and pitchV>0 then turret.pitchVelocity=0 end
  end
  return true
end
local function add(a,b) return {x=a.x+b.x,y=a.y+b.y,z=a.z+b.z} end
local function mul(a,k) return {x=a.x*k,y=a.y*k,z=a.z*k} end
local function worldPos(origin,x,y,z,localPoint)
  return add(origin,add(add(mul(x,localPoint.x),mul(y,localPoint.y)),mul(z,localPoint.z)))
end
-- The main chassis has already mapped DAE axes to -right,-forward,+up.
-- Both articulated PMs have their vertex positions recentered at the DFF pivot.
function M.pose(turret,origin,x,y,z)
  local a=turret.pivots.a
  local b=turret.pivots.b
  local r=turret.yaw*pi/180
  local cr,sr=cos(r),sin(r)
  local tx=add(mul(x,cr),mul(y,sr))
  local ty=add(mul(x,-sr),mul(y,cr))
  local turretOrigin=worldPos(origin,x,y,z,a)
  local cannonOrigin=worldPos(turretOrigin,tx,ty,z,
    {x=b.x-a.x,y=b.y-a.y,z=b.z-a.z})
  -- Barrel extends along negative local Y, so positive elevation rotates about -X.
  local q=-turret.pitch*pi/180
  local cq,sq=cos(q),sin(q)
  local cy=add(mul(ty,cq),mul(z,sq))
  local cz=add(mul(ty,-sq),mul(z,cq))
  local muzzle=turret.pivots.muzzle
  -- The exported muzzle is absolute vehicle local, not barrel local.
  local muzzleWorld=worldPos(cannonOrigin,tx,cy,cz,
    {x=muzzle.x-b.x,y=muzzle.y-b.y,z=muzzle.z-b.z})
  return turretOrigin,tx,ty,z,cannonOrigin,tx,cy,cz,muzzleWorld
end
-- Shared muzzle transform for BOTH the cyan diagnostic line and cannon shells.
-- Barrel faces negative local Y, so using this avoids camera-target mismatch.
function M.firingTransform(turret,origin,x,y,z)
  if not (turret and origin and x and y and z) then return nil end
  local _,_,_,_,_,_,barrelY,_,muzzle=M.pose(turret,origin,x,y,z)
  if not (muzzle and barrelY) then return nil end
  return {x=muzzle.x,y=muzzle.y,z=muzzle.z},
    {x=-barrelY.x,y=-barrelY.y,z=-barrelY.z}
end
-- World-space line based on the ACTUAL animated barrel basis, not the
-- camera's requested direction. Drawn in onPreRender even when Ctrl is up.
-- Uses the same debugDrawer/ColorF approach as radiusDebug and fleetDebug.
-- Do not test type(vec3) or type(ColorF) == 'function': BeamNG exposes
-- callable engine constructors which need not have Lua's function type.
function M.drawAimLine(turret,origin,x,y,z)
  if not (turret and origin and x and y and z and settings.get().debugAimLine
    and debugDrawer and vec3 and ColorF) then return false end
  local muzzle,direction=M.firingTransform(turret,origin,x,y,z)
  if not muzzle then return false end
  -- The original GTA barrel points along negative local Y.
  local length=35
  local start=vec3(muzzle.x,muzzle.y,muzzle.z)
  local finish=vec3(muzzle.x+direction.x*length,
    muzzle.y+direction.y*length,muzzle.z+direction.z*length)
  local color=ColorF(0.10,0.95,0.95,1.0)
  debugDrawer:drawLine(start,finish,color,4)
  if debugDrawer.drawSphere then debugDrawer:drawSphere(start,0.09,color) end
  return true
end
return M
