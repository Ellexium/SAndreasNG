-- GTA SA-like GELua airplane rigid-body prototype. All model values arrive
-- through GTA base + '$' handling; no per-model tuning values are embedded here.
-- The coefficient interpretation is approximate, unlike recovered damping and
-- native input normalization. Fixed 30 Hz and SI state, like heliPhysics.
local M={}
local vtol=require("envTraffic/physics/vtolSolver")
local towAssist=require("envTraffic/physics/towAssist")
local powerSettings=require('envTraffic/config/vehicleRuntimeSettings')
local ground=require('envTraffic/physics/geRuntime')
local resistance=require('envTraffic/physics/heliNativeAero')
local ballistic=require('envTraffic/physics/aircraftBallisticWreck')
local sin,cos,sqrt,abs,min,max=math.sin,math.cos,math.sqrt,math.abs,math.min,math.max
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
  -- force torques use acceleration gains, not the collision inertia tensor.
  s.inertia=v(base.turnMass*0.82,base.turnMass*1.04,base.turnMass*1.32)
  return true
end
function M.newState(pos,forward,base,h,isVtol)
  local f=v(forward.x,forward.y,0)
  if length(f)<.1 then f=v(0,1,0) end
  f=unit(f)
  local right=unit(cross(f,v(0,0,1)))
  local s={pos=copy(pos),prevPos=copy(pos),vel=v(),angVel=v(),right=right,forward=f,
    up=unit(cross(right,f)),grounded=false,lastCollision='none',steps=0,
    powerRampElapsed=0,powerFactor=0,damageEngineRpmFactor=1,damageEngineThrustFactor=1,throttle=0,inputs={throttleUp=0,throttleDown=0,pitch=0,roll=0,yaw=0},
    filtered={pitch=0,roll=0,yaw=0},
    debug={lift=0,thrust=0,drag=0,angleOfAttack=0,stallFactor=1,stallSpeed=0,authority=0,
      moveRetention=1,turnRetention=v(1,1,1)}}
  assert(M.setPair(s,base,h),'Invalid airplane handling pair')
  if isVtol then
    s.vtolPosition=vtol.initialPosition();s.vtolDelta={}
    s.inputs.vector=0
  end
  return s
end
function M.setInput(s,key,value)
  if not s or not s.inputs or s.inputs[key]==nil then return false end
  s.inputs[key]=clamp(tonumber(value) or 0,-1,1)
  return true
end
local function integrateOrientation(s,dt)
  s.right=unit(rotate(s.right,s.angVel,dt))
  s.forward=rotate(s.forward,s.angVel,dt)
  s.forward=unit(sub(s.forward,mul(s.right,dot(s.forward,s.right))))
  s.up=unit(cross(s.right,s.forward))
  s.forward=unit(cross(s.up,s.right))
end
local function applyAngular(s,dt,torque,forwardSpeed)
  local av=localV(s,s.angVel)
  av.x=av.x+torque.x*dt
  av.y=av.y+torque.y*dt
  av.z=av.z+torque.z*dt
  local fac=resistance.angularFactors(s.handling,av,dt,s.debug.turnRetention)
  av.x=clamp(av.x*fac.x,-2.8,2.8)
  av.y=clamp(av.y*fac.y,-2.8,2.8)
  -- A high yaw rate at speed requires lateral force the wings cannot supply.
  local yawCap=clamp(26/max(15,forwardSpeed),0.20,0.65)
  av.z=clamp(av.z*fac.z,-yawCap,yawCap)
  s.angVel=worldV(s,av)
  integrateOrientation(s,dt)
end
-- Wheel-less planes rest on skids/floats rather than rolling tires. Ground
-- attitude and ground-track therefore follow the airflow as speed builds.
-- Apply bounded aerodynamic yaw/roll/pitch and lateral weathercock force, but
-- never simulate wheel steering or supply control authority when stationary.
local damageTuning=require('envTraffic/config/aircraftDamageTuning')
local function groundedRigidAero(s,dt,lv)
  local h,flt=s.handling,s.filtered
  local speed=abs(lv.y)
  -- No effective airflow at walking speed; reach full ground authority near
  -- a fast taxi/takeoff roll. Shared with forward and backward skid movement.
  local authority=clamp((speed-2)/26,0,1)
  authority=authority*authority*(3-2*authority)
  local pitchAngle=math.atan2(s.forward.z,max(.1,s.up.z))
  local bankAngle=math.atan2(-s.right.z,max(.1,s.up.z))
  local sideAngle=math.atan2(lv.x,max(3,speed))
  -- Signed velocity makes a rudder command turn opposite while backing up.
  local reverse=lv.y<0 and -1 or 1
  local yawGain=clamp(abs(h.yaw)*6000,.015,3.5)
  local rollGain=clamp(abs(h.roll)*950,.02,8)
  local pitchGain=clamp(abs(h.pitch)*6800,.02,8)
  local yawStab=clamp(abs(h.yawStab)*360,0,4)
  local rollStab=clamp(abs(h.rollStab)*280,0,3)
  local pitchStab=clamp(abs(h.pitchStab)*320,0,3)
  local speedGain=clamp(speed/24,.15,1.15)
  -- Ground contact constrains banking and pitching. Reduce those controls
  -- compared to flight and avoid banking the floats through the runway.
  local pitchTorque=(flt.pitch*pitchGain*speedGain*.20-pitchStab*pitchAngle*.6)*authority
    *(s.damagePitchControlLost and 0 or 1)
  local damage=damageTuning.get()
  local leftLost=s.damageAileronLeft and 1 or 0
  local rightLost=s.damageAileronRight and 1 or 0
  local fractionLeft=s.damageAileronFractionLeft
  local fractionRight=s.damageAileronFractionRight
  local control
  if fractionLeft~=nil and fractionRight~=nil then
    -- With one whole wing side disabled, preserve the previously tuned
    -- single-aileron authority; with both sides disabled, reach zero.
    control=math.max(0,1-(fractionLeft+fractionRight)*(1-damage.aileronSingleAuthority))
    if fractionLeft+fractionRight>1 then
      control=damage.aileronSingleAuthority*(2-fractionLeft-fractionRight)
    end
  else
    control=(leftLost+rightLost==2 and 0 or (leftLost+rightLost==1 and damage.aileronSingleAuthority or 1))
  end
  local rollTorque=(flt.roll*rollGain*speedGain*.14*control-rollStab*bankAngle*.8)*authority
  local yawTorque=(-flt.yaw*yawGain*speedGain*.72*reverse-yawStab*sideAngle*.85)*authority
  local av=localV(s,s.angVel)
  av.x=av.x+pitchTorque*dt
  av.y=av.y+rollTorque*dt
  av.z=av.z+yawTorque*dt
  -- Aerodynamic angular damping, rather than a permanent ground steering
  -- lock. Leave resting/skid collision friction to the contact solver.
  local damp=math.exp(-dt*authority*1.4)
  av.x=clamp(av.x*damp,-.22,.22)
  av.y=clamp(av.y*damp,-.20,.20)
  av.z=clamp(av.z*damp,-.48,.48)
  s.angVel=worldV(s,av)
  integrateOrientation(s,dt)
  -- Tail and fin also influence *travel direction*, not just heading. This
  -- deflects a moving slide gradually rather than snapping velocity to nose.
  local newSide=dot(s.vel,s.right)
  local yawRate=dot(s.angVel,s.up)
  local headingFollow=clamp(-yawRate*speed-newSide*(.20+1.5*authority),-9,9)*authority
  local bankForce=clamp(-bankAngle*speed*speed*.013,-3,3)*authority
  return add(mul(s.right,headingFollow+bankForce),v(0,0,0)),authority
end
-- Airspeed and wing incidence are separate constraints. The earlier model
-- retained 16% lift at any incidence, had no low-speed stall boundary, and
-- allowed full airborne thrust even while nearly hanging on the propeller.
-- These are generic flight-model rules, not vehicle-name special cases.
local function calculateLift(s,lv,forwardSpeed)
  local h=s.handling
  local aoa=math.atan2(-lv.z,max(1,forwardSpeed))
  local absAlpha=abs(aoa)
  -- V576: Low airspeed already reduces aerodynamic lift via V^2 below.
  -- An additional near-binary low-speed stall multiplier was removing lift
  -- from shallow glides and causing vertical falling instead of energy trade.
  -- Separation is primarily angle-of-attack driven. A steep, slow climb
  -- additionally loses attachment as the craft runs out of forward airflow.
  local referenceLift=max(0.025,max(0,h.formLift)*0.95+max(0,h.attackLift)*0.12)
  local stallSpeed=clamp(sqrt(9.81/referenceLift)*1.12,12,65)
  local airspeed=length(s.vel)
  local angleStall=clamp((0.88-absAlpha)/(0.88-0.31),0,1)
  angleStall=angleStall*angleStall*(3-2*angleStall)
  local climbPitch=clamp((s.forward.z-0.25)/0.65,0,1)
  climbPitch=climbPitch*climbPitch*(3-2*climbPitch)
  local climbStarvation=clamp((stallSpeed*1.15-forwardSpeed)/(stallSpeed*0.85),0,1)
  climbStarvation=climbStarvation*climbStarvation*(3-2*climbStarvation)
  local climbSeparation=climbPitch*climbStarvation
  local stall=angleStall*(1-0.92*climbSeparation)
  local liftCoeff=max(0,h.formLift)*0.95+aoa*max(0,h.attackLift)*0.70
  local glidePowerBlend=0.78+0.22*s.throttle
  local steepDive=clamp((-s.forward.z-0.12)/0.72,0,1)
  local diveRetention=1-0.40*steepDive
  local structuralFactor=clamp(1-0.22*(s.detachedStructuralCount or 0),0.12,1)
  local liftAccel=clamp(forwardSpeed*forwardSpeed*liftCoeff*stall*diveRetention*glidePowerBlend*structuralFactor,-18,42)
  local liftAxis=s.up
  if airspeed>2 then
    local airDir=mul(s.vel,1/airspeed)
    local perpendicular=sub(s.up,mul(airDir,dot(s.up,airDir)))
    if length(perpendicular)>0.1 then liftAxis=unit(perpendicular) end
  end
  return mul(liftAxis,liftAccel),liftAccel,aoa,stall,diveRetention,glidePowerBlend,stallSpeed
end
-- A propulsive power budget prevents infinite near-vertical powered climbs.
-- Do not affect ground taxi thrust. At flight speed the original handling
-- thrust is preserved up to a sub-gravity sustained-climb envelope.
local function airborneThrust(s,h,forwardSpeed)
  if s.waterDisabled or s.disabled then return 0 end
  local falloff=clamp(1-max(0,h.thrustFallOff)*forwardSpeed/160,0.28,1)
  -- V575: the former 0.25 low-speed factor removed up to 75% of the
  -- available propulsive acceleration just when a stalled prop plane needed
  -- airspeed to recover. Keep the original sub-gravity power ceiling and
  -- speed/falloff envelope, but retain 65% static propulsive authority.
  -- This is flight-only: ground acceleration remains exactly as before.
  local powerFactor=0.65+0.35*clamp(forwardSpeed/40,0,1)
  return min(9.35,max(0,h.thrust)*23*falloff*s.throttle*powerFactor*s.powerFactor)
    *clamp(s.damagePropThrustFactor or 1,0,1)*s.damageEngineThrustFactor
end

local function updatePowerRamp(s,dt)
  local off=s.disabled or s.waterDisabled
  if off then s.powerRampElapsed=0;s.powerFactor=0;return end
  local duration=powerSettings.getPower().planePowerRampSeconds
  s.powerRampElapsed=(s.powerRampElapsed or 0)+dt
  s.powerFactor=duration==0 and 1 or math.min(1,s.powerRampElapsed/duration)
end
local function thrustDirection(s)
  if s.vtolPosition then return v(vtol.direction(s.vtolPosition,s.forward,s.up)) end
  return s.forward
end
local function stepCore(s,dt)
  updatePowerRamp(s,dt)
  local h,inp,flt=s.handling,s.inputs,s.filtered
  s.prevPos=copy(s.pos)
  if s.damageLeftWing and s.damageRightWing then
    s.throttle=0
    ballistic.step(s,dt)
    return
  end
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
  s.throttle=(s.disabled or s.waterDisabled) and 0 or inp.throttleUp
  if s.vtolPosition then
    s.vtolPosition=vtol.advance(s.vtolPosition,inp.vector*128,dt)
    if vtol.isVertical(s.vtolPosition) and not s.disabled and not s.waterDisabled then
      local power=s.powerFactor*s.damageEngineThrustFactor*clamp(s.damagePropThrustFactor or 1,0,1)
      local d=vtol.step(s,s.vtolPosition,dt,flt.pitch, -flt.roll, flt.yaw, (inp.throttleUp-inp.throttleDown)*0.25,power,s.vtolDelta)
      s.vel.x=s.vel.x+d.dvx;s.vel.y=s.vel.y+d.dvy;s.vel.z=s.vel.z+d.dvz
      s.angVel.x=s.angVel.x+d.dwx;s.angVel.y=s.angVel.y+d.dwy;s.angVel.z=s.angVel.z+d.dwz
      integrateOrientation(s,dt)
      s.pos=add(s.pos,mul(s.vel,dt));s.steps=s.steps+1
      s.debug.lift=0;s.debug.thrust=0;s.debug.drag=0
      return
    end
  end
  local lv=localV(s,s.vel)
  local forwardSpeed=max(0,lv.y)
  if s.grounded then
    -- Real wheels still own ground steering. Rigid float/skid supports have
    -- no wheel steering, so aerodynamic surfaces steer only with airflow.
    local groundAero=v(0,0,0)
    local groundAuthority=0
    if s.rigidUndersideGround then
      groundAero,groundAuthority=groundedRigidAero(s,dt,lv)
    else
      integrateOrientation(s,dt)
    end
    lv=localV(s,s.vel)
    forwardSpeed=max(0,lv.y)
    local lift,liftAccel,aoa,stall,diveRetention,glidePowerBlend,stallSpeed=calculateLift(s,lv,forwardSpeed)
    local falloff=clamp(1-max(0,h.thrustFallOff)*forwardSpeed/160,0.28,1)
    local thrustAccel=(s.waterDisabled or s.disabled) and 0 or
      clamp(max(0,h.thrust)*23*falloff*s.throttle*s.powerFactor,0,40)*clamp(s.damagePropThrustFactor or 1,0,1)*s.damageEngineThrustFactor
    local direction=thrustDirection(s)
    if s._envTowLoad then thrustAccel=towAssist.acceleration(s,direction,thrustAccel,'power') end
    local acceleration=add(add(mul(direction,thrustAccel),groundAero),v(0,0,-9.81))
    -- Grounded wings contribute lift, but downward aerodynamic suction must
    -- not compress the landing struts further during a runway rollout.
    if liftAccel>0 then acceleration=add(acceleration,lift) end
    s.vel=add(s.vel,mul(acceleration,dt))
    s.pos=add(s.pos,mul(s.vel,dt))
    s.steps=s.steps+1
    local debug=s.debug
    debug.lift=max(0,liftAccel);debug.thrust=thrustAccel;debug.drag=0
    debug.angleOfAttack=aoa*180/PI;debug.stallFactor=stall;debug.stallSpeed=stallSpeed;debug.authority=groundAuthority
    debug.moveRetention=1;debug.turnRetention.x=1
    debug.turnRetention.y=1;debug.turnRetention.z=1
    debug.bankFactor=clamp(cos(math.atan2(-s.right.z,max(0.1,s.up.z))),-1,1)
    debug.diveRetention=diveRetention;debug.glidePowerBlend=glidePowerBlend
    return
  end
  -- At a deep stall the aircraft has little forward flow, but during the
  -- descent it gains usable air over the tail and elevators again. Never tie
  -- pitch control exclusively to forward speed: a falling aircraft must be
  -- able to lower its nose and recover instead of descending in a locked pose.
  local forwardAuthority=clamp(forwardSpeed/(forwardSpeed+11),0,1)
  local airspeed=length(s.vel)
  local airflowAuthority=clamp(airspeed/(airspeed+11),0,1)
  local pitchAngle=math.asin(clamp(s.forward.z,-1,1))
  local bankFactor=cos(math.atan2(-s.right.z,s.up.z))
  -- GTA handling parameters drive these calibrated prototype gains.
  local rollGain=clamp(abs(h.roll)*950,0.02,8)
  local pitchGain=clamp(abs(h.pitch)*6800,0.02,8)
  local yawGain=clamp(abs(h.yaw)*6000,0.015,3.5)
  local speedFactor=clamp(forwardSpeed/28,0.22,1.4)
  local rudderStabilizer=clamp(abs(h.yawStab)*360,0,4)
  local sideAngle=math.atan2(lv.x,max(2,forwardSpeed))
  -- Derive a pre-integrator stall factor to shape control authority this tick.
  -- Near the apex of a steep stall, all surfaces are weak. As downward
  -- airspeed builds, elevator authority comes back progressively; lowering
  -- the nose further restores flow and allows the aircraft to accelerate.
  local _,_,_,preStall=calculateLift(s,lv,forwardSpeed)
  local separation=1-preStall
  local descent=clamp((-s.vel.z-1)/17,0,1)
  descent=descent*descent*(3-2*descent)
  local noseRecovery=clamp((0.95-abs(pitchAngle))/0.70,0,1)
  noseRecovery=noseRecovery*noseRecovery*(3-2*noseRecovery)
  local recovery=clamp(0.10+0.78*descent+0.30*noseRecovery,0.10,1)
  local controlFlow=airflowAuthority*(1-separation*(1-recovery))
  -- Pilot-directed recovery retains the existing stall authority envelope.
  -- Passive pitch stability instead follows local airflow at the tail.
  local tailAuthority=s.damagePitchControlLost and 0 or 1
  local damage=damageTuning.get()
  local pitchRestoring=tailAuthority==0 and damage.tailPitchStabilityRemaining or 1
  -- Converter-authorized auxiliary pitch panels provide supplementary
  -- authority only; main tail elevator and pitch damping remain separate.
  local auxRemaining=1-math.max(0,math.min(1,s.damageAuxPitchFraction or 0))
  local auxiliaryPitchAuthority=s.hasAuxPitchSurfaces and (0.72+0.28*auxRemaining) or 1
  -- SA mode 3 uses signed quadratic point-velocity resistance. A unit
  -- longitudinal tail arm maps the native angular impulse into SI angular
  -- acceleration: the two velocity conversions cancel the 50^2 time scale.
  local tailUpVelocity=lv.z-dot(s.angVel,s.right)
  local pitchTorque=flt.pitch*pitchGain*controlFlow*speedFactor*tailAuthority*auxiliaryPitchAuthority
    +h.pitchStab*tailUpVelocity*abs(tailUpVelocity)*pitchRestoring
  -- A missing stabilizer changes the balance of aerodynamic pitching forces,
  -- not the pitch angle directly. Build the force smoothly and let the native
  -- angular integrator and surviving airframe determine the departure.
  local tailTarget=tailAuthority==0 and 1 or 0
  local tailBlend=s.damageTailPitchBlend or 0
  tailBlend=tailBlend+(tailTarget-tailBlend)*(1-math.exp(-dt/math.max(.05,damage.tailPitchBuildSeconds)))
  s.damageTailPitchBlend=tailBlend
  if tailBlend>0.00001 then
    local _,liftAcceleration=calculateLift(s,lv,forwardSpeed)
    local aerodynamicMoment=clamp(math.max(0,liftAcceleration)*.065,0,1.7)
    pitchTorque=pitchTorque-tailBlend*aerodynamicMoment*damage.tailPitchImbalanceStrength
  end
  local aileronsLost=(s.damageAileronLeft and 1 or 0)+(s.damageAileronRight and 1 or 0)
  local leftFraction=s.damageAileronFractionLeft
  local rightFraction=s.damageAileronFractionRight
  local rollControl
  if leftFraction~=nil and rightFraction~=nil then
    local n=leftFraction+rightFraction
    rollControl=n<=1 and math.max(0,1-n*(1-damage.aileronSingleAuthority))
      or math.max(0,damage.aileronSingleAuthority*(2-n))
  else
    rollControl=aileronsLost==2 and 0 or (aileronsLost==1 and damage.aileronSingleAuthority or 1)
  end
  local torque=v(
    pitchTorque,
    -- Existing per-axis angular resistance damps roll without a world-up target.
    flt.roll*rollGain*controlFlow*speedFactor*rollControl,
    -flt.yaw*yawGain*controlFlow*speedFactor*(s.damageYawControlLost and 0 or 1)
      -rudderStabilizer*sideAngle*controlFlow*(s.damageYawControlLost and .20 or 1)
  )
  -- The surviving wing still creates aerodynamic lift with its original
  -- moment arm. Missing only one side induces an uncommanded rolling moment
  -- growing with dynamic pressure, overriding the pilot's roll control.
  local leftLost=s.damageLeftWing and 1 or 0
  local rightLost=s.damageRightWing and 1 or 0
  local asymmetry=leftLost-rightLost
  -- Aircraft doesn't receive an instantaneous roll kick. A structural
  -- wing loss changes the distribution of aerodynamic lift; the resulting
  -- angular acceleration develops through the existing inertia integrator.
  -- Apply a first-order load buildup to avoid a discontinuous acceleration.
  local target=asymmetry
  local blend=s.damageWingImbalance or 0
  local duration=math.max(.05,damage.asymmetryBuildSeconds)
  blend=blend+(target-blend)*(1-math.exp(-dt/duration))
  s.damageWingImbalance=blend
  local _,currentLiftAccel=calculateLift(s,lv,forwardSpeed)
  -- The moment comes from the wing's existing lift production, so it
  -- naturally collapses when the wing is stalled or airflow disappears.
  local asymmetricLiftMoment=clamp(math.max(0,currentLiftAccel)*.075,0,2.2)
  torque.y=torque.y-blend*asymmetricLiftMoment*damage.asymmetryTorque
  -- Losing both ailerons eliminates direct stick-generated roll, not all roll.
  -- Rudder-driven sideslip still creates weaker dihedral/sweep-related roll.
  if aileronsLost==2 then
    torque.y=torque.y+clamp(sideAngle*damage.rudderRollCoupling,-.35,.35)*controlFlow
  end
  -- Propeller power comes from surviving authored static props, not an
  -- aircraft-wide damage penalty. Differential surviving engine thrust creates
  -- yaw through the normal angular integrator, rather than forcing heading.
  torque.z=torque.z+(s.damagePropYawBias or 0)*math.max(0,s.throttle or 0)*1.6*controlFlow
  -- Mild gyro inertia prevents frantic instantaneous reversal when the pilot
  -- releases a control, while the native axis resistance provides base decay.
  applyAngular(s,dt,torque,forwardSpeed)
  lv=localV(s,s.vel)
  forwardSpeed=max(0,lv.y)
  local lift,liftAccel,aoa,stall,diveRetention,glidePowerBlend,stallSpeed=calculateLift(s,lv,forwardSpeed)
  local thrustAccel=airborneThrust(s,h,forwardSpeed)
  local direction=thrustDirection(s)
  if s._envTowLoad then thrustAccel=towAssist.acceleration(s,direction,thrustAccel,'power') end
  local thrust=mul(direction,thrustAccel)
  -- Retain recovered signed-quadratic resistance shape, including sideslip.
  local baseDrag=max(0,s.baseHandling.dragMult)
  -- V575: GTA's base handling drag multiplier is NOT a dimensionless SI
  -- quadratic drag coefficient. Mapping it linearly made unusually high
  -- drag source rows (for example RCBARON=120) generate >4 m/s^2 drag
  -- at just 11 m/s, preventing them from reaching usable wing airspeed.
  -- Saturate only this empirical SI conversion; low source values stay
  -- nearly linear, large values cannot overpower full propeller thrust.
  local effectiveBaseDrag=baseDrag/(1+baseDrag/8)
  local cd=0.00020+effectiveBaseDrag*0.00030
  -- EnvTraffic's aero solver uses SI accelerations; this bounded multiplier
  -- represents the incremental resistance of exposed gear. The original
  -- GTA air-resistance coefficients cannot be substituted as SI drag gains.
  if s.gear and s.gear.retractable then
    cd=cd*(1+0.12*max(0,s.handling.gearDownL or 0)*(1-s.gear.position))
  end
  local fwdDrag=-lv.y*abs(lv.y)*cd
  local sideDrag=-lv.x*abs(lv.x)*(cd*1.9+max(0,h.sideSlip)*0.004)
  local verticalDrag=-lv.z*abs(lv.z)*(cd*1.35)
  -- Separated flow adds form drag and removes the excessive energy retention
  -- that previously supported indefinite steep climbing at low speed.
  local separation=1-stall
  local stallDrag=separation*(0.0018+cd*1.8)
  fwdDrag=fwdDrag-lv.y*abs(lv.y)*stallDrag
  verticalDrag=verticalDrag-lv.z*abs(lv.z)*stallDrag
  -- Steep ascents spend energy climbing. With nose-up thrust close to g,
  -- the original integrator could sustain a nearly stationary climb; the
  -- bounded upward-motion drag prevents that without penalizing level glides.
  local uphill=clamp((s.forward.z-0.28)/0.62,0,1)
  local rising=clamp(s.vel.z/5,0,1)
  local climbPowerCost=uphill*rising*(1.6+0.045*airspeed*airspeed)
  fwdDrag=fwdDrag-climbPowerCost
  local aeroDrag=worldV(s,v(sideDrag,fwdDrag,verticalDrag))
  -- Rudder yaw rotates the fuselage before the velocity vector turns. Supply
  -- bounded centripetal acceleration and damp residual sideslip in flight.
  local sideAuthority=clamp(forwardSpeed/20,0,1)
  local yawRate=dot(s.angVel,s.up)
  local headingFollow=clamp(-yawRate*forwardSpeed-lv.x*5,-32,32)*sideAuthority
  local acceleration=add(add(lift,thrust),add(aeroDrag,
    add(mul(s.right,headingFollow),v(0,0,-9.81))))
  s.vel=add(s.vel,mul(acceleration,dt))
  local retention=resistance.moveFactor(h,dt)
  s.vel=mul(s.vel,retention)
  local magnitude=length(s.vel)
  if magnitude>180 then s.vel=mul(s.vel,180/magnitude) end
  s.pos=add(s.pos,mul(s.vel,dt))
  s.steps=s.steps+1
  s.debug.lift=liftAccel;s.debug.thrust=thrustAccel
  s.debug.drag=length(aeroDrag)
  s.debug.dragCoefficient=cd
  s.debug.effectiveBaseDrag=effectiveBaseDrag
  s.debug.angleOfAttack=aoa*180/PI;s.debug.stallFactor=stall;s.debug.stallSpeed=stallSpeed
  s.debug.climbPowerCost=climbPowerCost
  s.debug.authority=controlFlow;s.debug.moveRetention=retention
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
  local r=unit(rotate(s.right,s.angVel,dt))
  local f=rotate(s.forward,s.angVel,dt)
  f=unit(sub(f,mul(r,dot(f,r))))
  local u=unit(cross(r,f));f=unit(cross(u,r))
  -- Rendering reads the current control state; pose prediction only advances motion.
  return {pos=add(s.pos,mul(s.vel,dt)),vel=s.vel,right=r,forward=f,up=u,
    inputs=s.inputs,filtered=s.filtered,grounded=s.grounded,vtolPosition=s.vtolPosition,
    throttle=s.throttle,disabled=s.disabled,waterDisabled=s.waterDisabled,steps=s.steps,gear=s.gear,
    damageEngineRpmFactor=s.damageEngineRpmFactor}
end
function M.snapshot(s)
  if not s then return {active=false} end
  local lv=localV(s,s.vel)
  return {active=true,pos=copy(s.pos),vel=copy(s.vel),speedKmh=length(s.vel)*3.6,
    forwardKmh=lv.y*3.6,verticalMps=s.vel.z,mass=s.mass,turnMass=s.turnMass,
    baseDrag=s.baseHandling.dragMult,centreOfMass=copy(s.centreOfMass),
    handlingId=s.handling.name,throttle=s.throttle,inputs=s.inputs,filtered=s.filtered,
    angleOfAttack=s.debug.angleOfAttack,stallFactor=s.debug.stallFactor,
    stallSpeedMps=s.debug.stallSpeed,
    liftMps2=s.debug.lift,thrustMps2=s.debug.thrust,dragMps2=s.debug.drag,
    dragCoefficient=s.debug.dragCoefficient,effectiveBaseDrag=s.debug.effectiveBaseDrag,
    pitchDeg=math.asin(clamp(s.forward.z,-1,1))*180/PI,
    rollDeg=math.atan2(-s.right.z,s.up.z)*180/PI,
    turnRetention=s.debug.turnRetention,moveRetention=s.debug.moveRetention,
    grounded=s.grounded,steps=s.steps,lastCollision=s.lastCollision,
    gear=s.gear and {retractable=s.gear.retractable,phase=s.gear.phase,
      position=s.gear.position,signed=s.gear.signed,mode=s.gear.mode,
      contactsEnabled=s.gear.contactsEnabled,aboveGround=s.gear.aboveGround} or nil}
end
M.v=v;M.copy=copy;M.add=add;M.sub=sub;M.mul=mul
M.dot=dot;M.cross=cross;M.length=length;M.unit=unit
return M
