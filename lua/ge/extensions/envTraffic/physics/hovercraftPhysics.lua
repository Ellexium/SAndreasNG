local M={}
local powerSettings=require('envTraffic/config/vehicleRuntimeSettings')
local ground=require('envTraffic/physics/geRuntime')
local native=require('envTraffic/physics/vortexNative')
local sin,cos,sqrt,abs,min,max=math.sin,math.cos,math.sqrt,math.abs,math.min,math.max
local PI=math.pi
local function clamp(x,lo,hi) return max(lo,min(hi,x)) end
local function v(x,y,z) return {x=x or 0,y=y or 0,z=z or 0} end
local function copy(a) return v(a.x,a.y,a.z) end
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function sub(a,b) return v(a.x-b.x,a.y-b.y,a.z-b.z) end
local function mul(a,s) return v(a.x*s,a.y*s,a.z*s) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
local function length(a) return sqrt(dot(a,a)) end
local function unit(a) local n=length(a);return n>1e-8 and mul(a,1/n) or v(0,0,1) end
local function localV(s,a) return v(dot(s.right,a),dot(s.forward,a),dot(s.up,a)) end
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
  -- Native scalar turn mass; external collision adapters retain SI state.
  s.inertia=v(base.turnMass,base.turnMass,base.turnMass)
  s.nativeDrag=base.dragMult>0.01 and base.dragMult*.0005 or base.dragMult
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
    debug={lift=0,thrust=0,drag=0,angleOfAttack=0}}
  s.native={velocity=v(),omega=v(),frictionVelocity=v(),frictionOmega=v()}
  s.comWorld=v();s.air=v()
  assert(M.setPair(s,base,h),'Invalid hovercraft handling pair')
  return s
end
function M.setInput(s,key,value)
  if not s or not s.inputs or s.inputs[key]==nil then return false end
  s.inputs[key]=clamp(tonumber(value) or 0,-1,1)
  return true
end
-- SI state is authoritative outside each native force stage.
local function assign(d,a,k) d.x,d.y,d.z=a.x*k,a.y*k,a.z*k end
function M.nativeState(s)
  local n=s.native
  n.position,n.right,n.forward,n.up=s.pos,s.right,s.forward,s.up
  n.mass,n.turnMass=s.mass,s.turnMass
  assign(n.velocity,s.vel,.02);assign(n.omega,s.angVel,.02)
  return n
end
function M.beginStep(s,dt)
  local off=s.disabled or s.waterDisabled
  local inp=s.inputs
  if off then s.powerRampElapsed=0;s.powerFactor=0 else
    local duration=powerSettings.getPower().hovercraftPowerRampSeconds
    s.powerRampElapsed=s.powerRampElapsed+dt
    s.powerFactor=duration==0 and 1 or min(1,s.powerRampElapsed/duration)
  end
  s.throttle=off and 0 or clamp(inp.throttleUp-inp.throttleDown,-1,1)*s.powerFactor
  local f=s.filtered
  f.yaw=native.steer(f.yaw,off and 0 or inp.yaw*128,dt*50,false)
  f.pitch=native.steer(f.pitch,off and 0 or inp.pitch*128,dt*50,false)
  f.roll=native.steer(f.roll,off and 0 or inp.roll*128,dt*50,false)
  local n=M.nativeState(s)
  local vx,vy,vz=n.velocity.x,n.velocity.y,n.velocity.z-.008*dt*50
  local speed=sqrt(vx*vx+vy*vy+vz*vz)
  native.gravityDrag(n,dt*50,s.nativeDrag)
  s.debug.drag=(speed-length(n.velocity))*50/dt
  assign(s.vel,n.velocity,50);assign(s.angVel,n.omega,50)
end
function M.step(s,dt)
  local n=M.nativeState(s)
  local R,F,U=s.right,s.forward,s.up
  local c,w=s.centreOfMass,s.comWorld
  w.x=R.x*c.x+F.x*c.y+U.x*c.z
  w.y=R.y*c.x+F.y*c.y+U.y*c.z
  w.z=R.z*c.x+F.z*c.y+U.z*c.z
  assign(s.air,n.velocity,1)
  local T=dt*50
  -- Rear COL lever reverses the host aircraft pitch command convention.
  local thrust,lift,alpha=native.aero(n,s.handling,T,s.throttle,s.filtered.yaw,s.filtered.roll,-s.filtered.pitch,s.air,s.aeroLever,w)
  s.debug.thrust=thrust*20;s.debug.lift=lift*50/dt;s.debug.angleOfAttack=alpha*180/PI
  native.angularResistance(n,s.handling,T)
  native.cap(n)
  assign(s.prevPos,s.pos,1)
  native.integrate(n,T,c)
  -- Host orthogonalization, required by the native resistance kernel.
  local rn=sqrt(dot(R,R));R.x,R.y,R.z=R.x/rn,R.y/rn,R.z/rn
  local d=dot(F,R);F.x,F.y,F.z=F.x-d*R.x,F.y-d*R.y,F.z-d*R.z
  local fn=sqrt(dot(F,F));F.x,F.y,F.z=F.x/fn,F.y/fn,F.z/fn
  U.x,U.y,U.z=R.y*F.z-R.z*F.y,R.z*F.x-R.x*F.z,R.x*F.y-R.y*F.x
  assign(s.vel,n.velocity,50);assign(s.angVel,n.omega,50)
  s.steps=s.steps+1;s._envTowLoad=nil
end
function M.predict(s,dt)
  dt=clamp(dt,0,1/50)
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
    angleOfAttack=s.debug.angleOfAttack,
    liftMps2=s.debug.lift,thrustMps2=s.debug.thrust,dragMps2=s.debug.drag,
    pitchDeg=math.asin(clamp(s.forward.z,-1,1))*180/PI,
    rollDeg=math.atan2(-s.right.z,max(0.01,s.up.z))*180/PI,
    grounded=s.grounded,steps=s.steps,lastCollision=s.lastCollision}
end
M.v=v;M.copy=copy;M.add=add;M.sub=sub;M.mul=mul
M.dot=dot;M.cross=cross;M.length=length;M.unit=unit
return M
