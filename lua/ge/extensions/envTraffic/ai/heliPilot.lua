local M={}
local abs,max,min,sqrt,atan2=math.abs,math.max,math.min,math.sqrt,math.atan2
local P=require('envTraffic/physics/heliPhysics')
local navigation=require('envTraffic/ai/heliNavigation')
local function clamp(x,lo,hi) return max(lo,min(hi,x)) end
local function resetPlan(a)
  a.nav=navigation.new();a.timer=0.1;a.arrived=false
end
function M.new()
  return {active=false,updates=0,arrived=false}
end
function M.setTarget(a,target)
  if not a or type(target)~='table' then return false end
  local x,y,z=tonumber(target.x),tonumber(target.y),tonumber(target.z)
  if not x or not y or not z or x~=x or y~=y or z~=z then return false end
  a.tracking=nil;a.airTarget=nil;a.trackedPosition=nil;a.targetVelocity=nil;a.target=P.v(x,y,z);a.active=true
  resetPlan(a)
  return true
end
function M.track(a,mode,x,y,z,vx,vy,vz,airTarget,trackedPosition)
  if a.tracking~=mode then resetPlan(a) end
  a.tracking=mode;a.airTarget=airTarget;a.active=true
  local target=a.target or P.v()
  local velocity=a.targetVelocity or P.v()
  target.x,target.y,target.z=x,y,z
  velocity.x,velocity.y,velocity.z=vx,vy,vz
  a.target,a.targetVelocity=target,velocity
  local tracked=a.trackedPosition or P.v()
  tracked.x,tracked.y,tracked.z=trackedPosition.x,trackedPosition.y,trackedPosition.z
  a.trackedPosition=tracked
end
function M.cancel(a,s)
  a.active=false;a.target=nil;a.tracking=nil;a.airTarget=nil;a.trackedPosition=nil;a.targetVelocity=nil;a.nav=nil;a.arrived=false
  if s then
    s.collectiveSource='pedal';s.collective=0.54
    s.inputs.pitch=0;s.inputs.roll=0;s.inputs.yaw=0
    s.inputs.collectiveUp=0;s.inputs.collectiveDown=0
  end
end
function M.hoverCollective(s)
  local thrust=s.handling.thrust
  local scale=thrust<.40 and (.40/.60)*(thrust/.40)^.15 or thrust/.60
  return .54/max(.25,scale*max(.5,s.up.z))
end
function M.update(a,s,dt,shell)
  if not a.active then return end
  s.collectiveSource='ai'
  local t,v=a.target,a.targetVelocity
  local dx,dy,dz=t.x-s.pos.x,t.y-s.pos.y,t.z-s.pos.z
  local tx,ty,tz=0,0,0
  if v then tx,ty,tz=v.x,v.y,v.z end
  local n=a.nav
  a.timer=a.timer+dt
  if a.timer>=0.1 then
    a.timer=a.timer%0.1
    local gain=a.tracking and .65 or .28
    local limit=a.tracking=='pursue' and 65 or (a.tracking and 50 or 15)
    navigation.plan(n,s,shell,t,tx,ty,tz,limit,gain,a.tracking,a.airTarget)
    a.updates=a.updates+1
  end
  local f,r,u=s.forward,s.right,s.up
  local fx,fy=f.x,f.y
  local fl=sqrt(fx*fx+fy*fy)
  if fl>.01 then fx,fy=fx/fl,fy/fl else fx,fy=-r.y,r.x end
  local ex,ey=n.vx-s.vel.x,n.vy-s.vel.y
  local ef,er=ex*fx+ey*fy,ex*fy-ey*fx
  -- Velocity errors request a bounded attitude; angular-rate feedback arrests
  -- banking before the next braking or turning manoeuvre.
  local pitchAngle,rollAngle=atan2(f.z,u.z),atan2(-r.z,u.z)
  local desiredPitch=clamp(-ef*.085,-.90,.90)
  local desiredRoll=clamp(er*.085,-.65,.65)
  local pitch=clamp((pitchAngle-desiredPitch)*2.8+P.dot(s.angVel,r)*.85,-.95,.95)
  local roll=clamp((desiredRoll-rollAngle)*2.6-P.dot(s.angVel,f)*.8,-.85,.85)
  local forward,lateral=n.vx*fx+n.vy*fy,n.vx*fy-n.vy*fx
  local yaw=clamp(P.dot(s.angVel,u)*.3,-.9,.9)
  if n.vx*n.vx+n.vy*n.vy>4 then
    -- Keep the nose steady during lateral/rearward escape; the velocity controller
    -- already commands backward pitch and sideways roll independently of yaw.
    if not (forward<0 and (n.mode=='overflight' or dx*dx+dy*dy<45^2)) then
      yaw=clamp(yaw+atan2(lateral,forward)*.85,-.9,.9)
    end
  end
  local hover=M.hoverCollective(s)
  local collective=clamp(hover+(n.vz-s.vel.z)*.065,0,1)
  -- A supported launch needs positive lift before skid settling can release it.
  -- Native damage and power ramp still own actual thrust.
  local launching=n.takeoffZ~=nil and n.vz>.5
  if launching and s.grounded and n.vz>2 then collective=1 end
  s.collective=s.collective+clamp(collective-s.collective,-dt*.65,dt*.65)
  local input=s.inputs
  input.pitch=pitch;input.roll=roll;input.yaw=yaw
  input.collectiveUp=launching and s.grounded and 1 or 0;input.collectiveDown=0
  if a.tracking and n.guide.z then dz=n.guide.z-s.pos.z;if not a.airTarget then tz=0 end end
  local vx,vy,vz=s.vel.x-tx,s.vel.y-ty,s.vel.z-tz
  a.arrived=dx*dx+dy*dy<25 and abs(dz)<2 and vx*vx+vy*vy+vz*vz<4 and n.mode=='direct'
end
function M.snapshot(a)
  local n=a.nav
  return {active=a.active,target=a.target,avoiding=n and n.mode~='direct',obstacleDist=n and n.obstacleDist,
    navigation=n and n.mode,navSpeed=n and sqrt(n.vx*n.vx+n.vy*n.vy),arrived=a.arrived,updates=a.updates}
end
return M
