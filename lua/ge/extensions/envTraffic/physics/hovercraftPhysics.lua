-- GTA SA-like GELua airplane rigid-body prototype. All model values arrive
-- through GTA base + '$' handling; no per-model tuning values are embedded here.
-- The coefficient interpretation is approximate, unlike recovered damping and
-- native input normalization. Fixed 30 Hz and SI state, like heliPhysics.
local M={}
local towAssist=require("envTraffic/physics/towAssist")
local powerSettings=require('envTraffic/config/vehicleRuntimeSettings')
local ground=require('envTraffic/physics/geRuntime')
local resistance=require('envTraffic/physics/heliNativeAero')
local sin,cos,sqrt,abs,min,max,exp=math.sin,math.cos,math.sqrt,math.abs,math.min,math.max,math.exp
local PI=math.pi
local function clamp(x,lo,hi) return max(lo,min(hi,x)) end
-- PHYSICS STEADY-STATE SCRATCH: vector constructors in M.step are ephemeral.
-- Keep the pool per vehicle, not per module, and never expose pooled vectors
-- as persistent state. Outside M.step constructors retain their ordinary ABI.
local activeVectorPool, activeVectorIndex
local function v(x,y,z)
  if activeVectorPool then
    local i=activeVectorIndex+1
    activeVectorIndex=i
    local row=activeVectorPool[i]
    if not row then
      row={x=0,y=0,z=0}
      activeVectorPool[i]=row
    end
    row.x=x or 0;row.y=y or 0;row.z=z or 0
    return row
  end
  return {x=x or 0,y=y or 0,z=z or 0}
end
local function copy(a) return v(a.x,a.y,a.z) end
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function sub(a,b) return v(a.x-b.x,a.y-b.y,a.z-b.z) end
local function mul(a,s) return v(a.x*s,a.y*s,a.z*s) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
local function length(a) return sqrt(dot(a,a)) end
local function unit(a) local n=length(a);return n>1e-8 and mul(a,1/n) or v(0,0,1) end
local function localV(s,a) return v(dot(s.right,a),dot(s.forward,a),dot(s.up,a)) end
local function worldV(s,a) return add(add(mul(s.right,a.x),mul(s.forward,a.y)),mul(s.up,a.z)) end
local function rotate(a,omega,dt)
  local w=length(omega)
  if w*dt<1e-9 then return add(a,mul(cross(omega,a),dt)) end
  local axis=mul(omega,1/w)
  local an=w*dt
  return add(add(mul(a,cos(an)),mul(cross(axis,a),sin(an))),mul(axis,dot(axis,a)*(1-cos(an))))
end
local FIELDS={'thrust','thrustFallOff','yaw','yawStab','sideSlip','roll','rollStab',
  'pitch','pitchStab','formLift','attackLift','gearUpR','gearDownL',
  'windMult','moveRes','turnResX','turnResY','turnResZ','speedResX','speedResY','speedResZ'}
function M.parseBase(line)
  if type(line)~='string' or #line>650 then return nil,'invalid base handling length' end
  local h,reason=ground.parseHandlingLine(line)
  if not h then return nil,reason end
  if not h.name or not h.name:match('^[%w_%-]+$') or
     h.mass<=0 or h.turnMass<=0 then return nil,'invalid base handling mass/ID' end
  h.name=h.name:upper()
  h.rawLine=line
  h.source='temporary GTA base handling pair'
  return h
end
function M.parse(line)
  if type(line)~='string' or #line>400 then return nil,'invalid $ handling length' end
  local t={}
  for token in line:gmatch('[^%s]+') do
    if token:sub(1,1)==';' or token:sub(1,1)=='#' then break end
    t[#t+1]=token
  end
  if #t~=23 or t[1]~='$' or not t[2]:match('^[%w_%-]+$') then
    return nil,'expected $ MODEL + exactly 21 flying-handling values'
  end
  local h={name=t[2]:upper(),rawLine=line}
  for i,key in ipairs(FIELDS) do
    local n=tonumber(t[i+2])
    if not n or n~=n or abs(n)>1e6 then return nil,'invalid $ parameter '..key end
    h[key]=n
  end
  if h.moveRes<=0 or h.moveRes>1.1 or h.thrust<0 then return nil,'invalid $ movement resistance or thrust' end
  h.turnRes=v(h.turnResX,h.turnResY,h.turnResZ)
  h.speedRes=v(h.speedResX,h.speedResY,h.speedResZ)
  return h
end
function M.parsePair(baseLine,flightLine)
  local b,err=M.parseBase(baseLine)
  if not b then return nil,nil,err end
  local h,why=M.parse(flightLine)
  if not h then return nil,nil,why end
  if b.name~=h.name then return nil,nil,'base/$ handling IDs do not match: '..b.name..' and '..h.name end
  return b,h
end
function M.setPair(s,base,h)
  if not s or not base or not h or base.name~=h.name then return false end
  s.baseHandling=base;s.handling=h;s.mass=base.mass;s.turnMass=base.turnMass
  s.centreOfMass=copy(base.centreOfMass)
  -- The source turn-mass remains exposed to collision impulses. Aerodynamic
  -- torques already scale by GTA turnMass, so it does not divide every control
  -- response again by the full (sometimes millions) turn-mass value.
  s.inertia=v(base.turnMass*0.82,base.turnMass*1.04,base.turnMass*1.32)
  return true
end
function M.newState(pos,forward,base,h)
  local f=v(forward.x,forward.y,0)
  if length(f)<.1 then f=v(0,1,0) end
  f=unit(f)
  local right=unit(cross(f,v(0,0,1)))
  local s={pos=copy(pos),prevPos=copy(pos),vel=v(),angVel=v(),right=right,forward=f,
    up=unit(cross(right,f)),grounded=false,lastCollision='none',steps=0,
    powerRampElapsed=0,powerFactor=0,throttle=0,inputs={throttleUp=0,throttleDown=0,pitch=0,roll=0,yaw=0},
    filtered={pitch=0,roll=0,yaw=0},
    debug={lift=0,thrust=0,drag=0,angleOfAttack=0,stallFactor=1,authority=0,
      moveRetention=1,turnRetention=v(1,1,1)}}
  assert(M.setPair(s,base,h),'Invalid airplane handling pair')
  return s
end
function M.setInput(s,key,value)
  if not s or not s.inputs or s.inputs[key]==nil then return false end
  s.inputs[key]=clamp(tonumber(value) or 0,-1,1)
  return true
end
local function applyAngular(s,dt,torque)
  local av=localV(s,s.angVel)
  av.x=av.x+torque.x*dt
  av.y=av.y+torque.y*dt
  av.z=av.z+torque.z*dt
  local fac=resistance.angularFactors(s.handling,av,dt,s.debug.turnRetention)
  av.x=clamp(av.x*fac.x,-2.8,2.8)
  av.y=clamp(av.y*fac.y,-2.8,2.8)
  av.z=clamp(av.z*fac.z,-2.8,2.8)
  s.angVel=worldV(s,av)
  s.right=unit(rotate(s.right,s.angVel,dt))
  s.forward=rotate(s.forward,s.angVel,dt)
  s.forward=unit(sub(s.forward,mul(s.right,dot(s.forward,s.right))))
  s.up=unit(cross(s.right,s.forward))
  s.forward=unit(cross(s.up,s.right))
end
local OFF_INPUT={throttleUp=0,throttleDown=0,pitch=0,roll=0,yaw=0}
local function updatePowerRamp(s,dt)
  local off=s.disabled or s.waterDisabled
  if off then s.powerRampElapsed=0;s.powerFactor=0;return end
  local duration=powerSettings.getPower().hovercraftPowerRampSeconds
  s.powerRampElapsed=(s.powerRampElapsed or 0)+dt
  s.powerFactor=duration==0 and 1 or math.min(1,s.powerRampElapsed/duration)
end
local function stepCore(s,dt)
  dt=clamp(dt,0,1/20)
  if dt==0 then return end
  updatePowerRamp(s,dt)
  local h,inp,flt=s.handling,((s.disabled or s.waterDisabled) and OFF_INPUT or s.inputs),s.filtered
  s.prevPos=copy(s.pos)
  -- Native SA pad values scale by 1/128. A per-game-tick interpolation uses
  -- the audited 0.2 constant, capped to avoid a scheduler hitch overshoot.
  local alpha=clamp(0.2*dt*50,0,1)
  flt.pitch=flt.pitch+(inp.pitch-flt.pitch)*alpha
  flt.roll=flt.roll+(inp.roll-flt.roll)*alpha
  flt.yaw=flt.yaw+(inp.yaw-flt.yaw)*alpha
  -- W is a momentary accelerator, as with the manual helicopter pedal.
  -- A full key press supplies 100% power; an analog 0.5 input gives 50%.
  -- Key-up immediately cuts engine power without removing airspeed or lift.
  -- S requests reverse taxi while grounded; wheel transmission first brakes
  -- forward travel, then engages reverse. It never reverses airborne thrust.
  s.throttle=clamp(inp.throttleUp,0,1)
  local lv=localV(s,s.vel)
  local forwardSpeed=max(0,lv.y)
  local authority=clamp(forwardSpeed/(forwardSpeed+11),0,1)
  local pitchAngle=math.atan2(s.forward.z,max(0.1,s.up.z))
  local bankAngle=math.atan2(-s.right.z,max(0.1,s.up.z))
  local bankFactor=clamp(cos(bankAngle),-1,1)
  -- Aircraft response is handling-driven. These scale factors are explicit
  -- prototype interpretation gains, not claimed recovered GTA literals.
  local rollGain=clamp(abs(h.roll)*950,0.02,8)
  local pitchGain=clamp(abs(h.pitch)*6800,0.02,8)
  local yawGain=clamp(abs(h.yaw)*6000,0.015,3.5)
  local speedFactor=clamp(forwardSpeed/28,0.22,1.4)
  local pitchStabilizer=clamp(abs(h.pitchStab)*320,0,3)
  local rollStabilizer=clamp(abs(h.rollStab)*280,0,3)
  local rudderStabilizer=clamp(abs(h.yawStab)*360,0,4)
  local sideAngle=math.atan2(lv.x,max(2,forwardSpeed))
  -- GTA aircraft have useful low-speed rudder/taxi response. The airborne
  -- rudder below loses authority with airspeed, but the landing gear can steer
  -- when supported. Supplement yaw on the ground only while actually rolling.
  -- In particular, this avoids a stationary plane rotating like a helicopter.
  local signedGroundSpeed=lv.y
  local taxiFactor=s.grounded and clamp(abs(signedGroundSpeed)/3.5,0,1) or 0
  local taxiYawGain=1.85*taxiFactor
  local torque=v(
    flt.pitch*pitchGain*authority*speedFactor-pitchStabilizer*pitchAngle*authority,
    flt.roll*rollGain*authority*speedFactor-rollStabilizer*bankAngle*authority,
    -flt.yaw*(yawGain*authority*speedFactor+taxiYawGain)-rudderStabilizer*sideAngle*authority
  )
  -- Mild gyro inertia prevents frantic instantaneous reversal when the pilot
  -- releases a control, while the native axis resistance provides base decay.
  applyAngular(s,dt,torque)
  lv=localV(s,s.vel)
  forwardSpeed=max(0,lv.y)
  -- Positive AoA when the fuselage faces above the relative oncoming stream.
  local aoa=math.atan2(-lv.z,max(1,forwardSpeed))
  local absAlpha=abs(aoa)
  local stall=1
  if absAlpha>0.36 then
    stall=clamp(1-(absAlpha-0.36)/1.05,0.16,1)
  end
  -- A wing generates aerodynamic force from the incoming air stream, not
  -- a free, always-upward acceleration. Negative AoA can therefore diminish
  -- or reverse lift. All values remain driven by the supplied $ handling.
  -- The slopes and dive attenuation are prototype feel calibration.
  local liftCoeff=max(0,h.formLift)*0.95 + aoa*max(0,h.attackLift)*0.70
  -- With power off, retain substantial wing lift for gliding but avoid
  -- the old engine-off level-flight climb at typical cruising speeds.
  local glidePowerBlend=0.78+0.22*s.throttle
  -- GTA's arcade flight behaviour should not pull out of an aggressively
  -- nose-down dive just because forward speed made the old positive lift huge.
  -- Keep moderate glide lift, but attenuate it as the nose points steeply down.
  local steepDive=clamp((-s.forward.z-0.12)/0.72,0,1)
  local diveRetention=1-0.92*steepDive
  local liftAccel=clamp(forwardSpeed*forwardSpeed*liftCoeff*stall*diveRetention*glidePowerBlend,-18,42)
  -- Project wing-up perpendicular to travel. This keeps lift aerodynamic
  -- during dives and banks instead of directly adding world-up velocity.
  local liftAxis=s.up
  local airspeed=length(s.vel)
  if airspeed>2 then
    local airDir=mul(s.vel,1/airspeed)
    local perpendicular=sub(s.up,mul(airDir,dot(s.up,airDir)))
    if length(perpendicular)>0.1 then liftAxis=unit(perpendicular) end
  end
  -- Vortex has no FormLift; dedicated hovercraft physics is separate.
  local lift=mul(liftAxis,liftAccel)
  local falloff=clamp(1-max(0,h.thrustFallOff)*forwardSpeed/160,0.28,1)
  local thrustAccel=clamp(max(0,h.thrust)*23*falloff*s.throttle*s.powerFactor,0,40)
  if s._envTowLoad then thrustAccel=towAssist.acceleration(s,s.forward,thrustAccel,'power') end
  local thrust=mul(s.forward,thrustAccel)
  -- Retain recovered signed-quadratic resistance shape, including sideslip.
  local baseDrag=max(0,s.baseHandling.dragMult)
  local cd=0.00020+baseDrag*0.00030
  local fwdDrag=-lv.y*abs(lv.y)*cd
  local sideDrag=-lv.x*abs(lv.x)*(cd*1.9+max(0,h.sideSlip)*0.004)
  local verticalDrag=-lv.z*abs(lv.z)*(cd*1.35)
  local aeroDrag=worldV(s,v(sideDrag,fwdDrag,verticalDrag))
  local acceleration=add(add(lift,thrust),add(aeroDrag,v(0,0,-9.81)))
  s.vel=add(s.vel,mul(acceleration,dt))
  local retention=resistance.moveFactor(h,dt)
  s.vel=mul(s.vel,retention)
  local magnitude=length(s.vel)
  if magnitude>180 then s.vel=mul(s.vel,180/magnitude) end
  s.pos=add(s.pos,mul(s.vel,dt))
  s.steps=s.steps+1
  s.debug.lift=liftAccel;s.debug.thrust=thrustAccel
  s.debug.drag=length(aeroDrag)
  s.debug.angleOfAttack=aoa*180/PI;s.debug.stallFactor=stall
  s.debug.authority=authority;s.debug.moveRetention=retention
  s.debug.bankFactor=bankFactor;s.debug.diveRetention=diveRetention
  s.debug.glidePowerBlend=glidePowerBlend
end
-- Preserve stable state identities for callers that cache position/axis
-- references. The arithmetic intermediates are recycled on the next tick.
-- The scratch tables grow only until this vehicle's maximum live vector count.
local function preserveVec(dest, src)
  if dest ~= src then dest.x=src.x;dest.y=src.y;dest.z=src.z end
  return dest
end
function M.step(s,dt)
  local pos,prevPos,vel,angVel=s.pos,s.prevPos,s.vel,s.angVel
  local right,forward,up=s.right,s.forward,s.up
  local pool=s._physicsVectorScratch
  if not pool then
    pool={}
    s._physicsVectorScratch=pool
  end
  activeVectorPool=pool
  activeVectorIndex=0
  stepCore(s,dt)
  s._envTowLoad=nil
  activeVectorPool=nil
  activeVectorIndex=0
  s.pos=preserveVec(pos,s.pos)
  s.prevPos=preserveVec(prevPos,s.prevPos)
  s.vel=preserveVec(vel,s.vel)
  s.angVel=preserveVec(angVel,s.angVel)
  s.right=preserveVec(right,s.right)
  s.forward=preserveVec(forward,s.forward)
  s.up=preserveVec(up,s.up)
end
function M.predict(s,dt)
  dt=clamp(dt,0,1/30)
  local r=unit(rotate(s.right,s.angVel,dt))
  local f=rotate(s.forward,s.angVel,dt)
  f=unit(sub(f,mul(r,dot(f,r))))
  local u=unit(cross(r,f));f=unit(cross(u,r))
  return {pos=add(s.pos,mul(s.vel,dt)),vel=s.vel,right=r,forward=f,up=u,
    inputs=s.inputs,filtered=s.filtered,grounded=s.grounded,throttle=s.throttle,
    disabled=s.disabled,waterDisabled=s.waterDisabled,steps=s.steps}
end
function M.snapshot(s)
  if not s then return {active=false} end
  local lv=localV(s,s.vel)
  return {active=true,pos=copy(s.pos),vel=copy(s.vel),speedKmh=length(s.vel)*3.6,
    forwardKmh=lv.y*3.6,verticalMps=s.vel.z,mass=s.mass,turnMass=s.turnMass,
    baseDrag=s.baseHandling.dragMult,centreOfMass=copy(s.centreOfMass),
    handlingId=s.handling.name,throttle=s.throttle,inputs=s.inputs,filtered=s.filtered,
    angleOfAttack=s.debug.angleOfAttack,stallFactor=s.debug.stallFactor,
    liftMps2=s.debug.lift,thrustMps2=s.debug.thrust,dragMps2=s.debug.drag,
    pitchDeg=math.asin(clamp(s.forward.z,-1,1))*180/PI,
    rollDeg=math.atan2(-s.right.z,max(0.01,s.up.z))*180/PI,
    turnRetention=s.debug.turnRetention,moveRetention=s.debug.moveRetention,
    grounded=s.grounded,steps=s.steps,lastCollision=s.lastCollision}
end
M.v=v;M.copy=copy;M.add=add;M.sub=sub;M.mul=mul
M.dot=dot;M.cross=cross;M.length=length;M.unit=unit
return M
