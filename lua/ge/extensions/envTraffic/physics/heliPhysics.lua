-- Native helicopter flight solver, validated for modes 2 and 6.
-- Single solver, no approximate-solver toggle or duplicate fallback.
-- Recovered CPhysical force application, resistance and flight-control forces.
local M={}
local towAssist=require("envTraffic/physics/towAssist")
local powerSettings=require('envTraffic/config/vehicleRuntimeSettings')
local nativeAero=require('envTraffic/physics/heliNativeAero')
local ballistic=require('envTraffic/physics/aircraftBallisticWreck')
local land=require('envTraffic/physics/geRuntime')
local sin,cos,sqrt,abs,min,max=math.sin,math.cos,math.sqrt,math.abs,math.min,math.max
local PI=math.pi
local function clamp(x,a,b) return max(a,min(b,x)) end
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
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function sub(a,b) return v(a.x-b.x,a.y-b.y,a.z-b.z) end
local function mul(a,s) return v(a.x*s,a.y*s,a.z*s) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
local function length(a) return sqrt(dot(a,a)) end
local function unit(a) local n=length(a);return n>1e-9 and mul(a,1/n) or v(0,0,1) end
local function copy(a) return v(a.x,a.y,a.z) end
-- Handling-derived RC classification, retained for effects and mode selection. This is not a GTA
-- flight-model-ID or vehicle-name switch: all three unusual attributes must
-- coincide. Ordinary helicopter handling evaluates to zero and is unchanged.
local function rcAgilityFor(handling,base)
  local mass=tonumber(base.mass) or 0
  local turnMass=tonumber(base.turnMass) or 0
  local thrust=tonumber(handling.thrust) or 0
  local massFactor=clamp((300-mass)/200,0,1)
  local inertiaFactor=clamp((60-turnMass)/40,0,1)
  local thrustFactor=clamp((0.40-thrust)/0.20,0,1)
  return massFactor*inertiaFactor*thrustFactor
end
local UP=v(0,0,1)
local names={'thrust','thrustFallOff','yaw','yawStab','sideSlip','roll','rollStab',
             'pitch','pitchStab','formLift','attackLift','gearUpR','gearDownL',
             'windMult','moveRes','turnResX','turnResY','turnResZ',
             'speedResX','speedResY','speedResZ'}
-- Per-aircraft handling is required from the selected vehicle descriptor.
-- This physics module contains no model-specific handling or mass database.
function M.parseBase(line)
  local handling,err=land.parseHandlingLine(line)
  if not handling then return nil,err end
  if not handling.name or handling.mass<=0 or handling.turnMass<=0 then
    return nil,'invalid GTA automobile handling'
  end
  handling.rawLine=line
  handling.source='vehicle.json original GTA base handling'
  return handling
end
function M.parse(line)
  local tokens={}
  for x in tostring(line or ''):gmatch('[^%s]+') do
    if x:sub(1,1)==';' or x:sub(1,1)=='#' then break end
    tokens[#tokens+1]=x
  end
  if tokens[1]~='$' or not tokens[2] or #tokens~=23 then
    return nil,'expected $ MODEL followed by 21 flying-handling numbers (GTA SA format)'
  end
  local h={name=tokens[2]:upper(),rawLine=line}
  for i,key in ipairs(names) do
    local number=tonumber(tokens[i+2])
    if not number or number~=number or abs(number)>1e6 then return nil,'invalid flying handling: '..key end
    h[key]=number
  end
  if h.thrust<=0 or h.moveRes<=0 or h.moveRes>1.1 then return nil,'invalid thrust or movement resistance' end
  h.turnRes=v(h.turnResX,h.turnResY,h.turnResZ)
  h.speedRes=v(h.speedResX,h.speedResY,h.speedResZ)
  return h
end
local function rotationPair(r,f,omega,dt)
  local speed=length(omega)
  local angle=speed*dt
  if angle<1e-10 then
    return add(r,mul(cross(omega,r),dt)),add(f,mul(cross(omega,f),dt))
  end
  local axis=mul(omega,1/speed)
  local c,si=cos(angle),sin(angle)
  local rx=dot(axis,r)*(1-c)
  local fx=dot(axis,f)*(1-c)
  return add(add(mul(r,c),mul(cross(axis,r),si)),mul(axis,rx)),
    add(add(mul(f,c),mul(cross(axis,f),si)),mul(axis,fx))
end
local function getAngles(s)
  -- Positive pitch is nose UP; positive roll means right-side DOWN.
  local pitch=math.atan2(s.forward.z,s.up.z)
  local roll=math.atan2(-s.right.z,s.up.z)
  return pitch,roll
end
local function localV(s,world) return v(dot(world,s.right),dot(world,s.forward),dot(world,s.up)) end
local function worldV(s,localAxis)
  return add(add(mul(s.right,localAxis.x),mul(s.forward,localAxis.y)),mul(s.up,localAxis.z))
end
function M.newState(position,forward,handling,baseHandling)
  local f=v(forward.x,forward.y,0)
  if length(f)<0.1 then f=v(0,1,0) end
  f=unit(f)
  local r=unit(cross(f,UP))
  local u=unit(cross(r,f))
  assert(type(handling)=='table' and handling.thrust,'Helicopter flight metadata is required')
  assert(type(baseHandling)=='table' and baseHandling.mass and baseHandling.turnMass and baseHandling.centreOfMass,
    'Helicopter base handling metadata is required')
  local base=baseHandling
  -- GTA turnMass is a shared angular inertia scalar, not a three-axis inertia tensor.
  local turn=base.turnMass
  return {pos=copy(position),prevPos=copy(position),vel=v(),angVel=v(),right=r,forward=f,up=u,
    handling=handling,baseHandling=base,collective=0.38,collectiveSource='pedal',rotorRPM=0,rotorAngle=0,tailAngle=0,
    rotary={main={omega=0,maxSpeed=30},tail={omega=0,maxSpeed=125}},
    mass=base.mass,turnMass=turn,centreOfMass=copy(base.centreOfMass),powerRampElapsed=0,powerFactor=0,damageEngineRpmFactor=1,damageEngineThrustFactor=1,tailSpinRearm=false,tailSpinFullSeconds=0,
    rcAgility=rcAgilityFor(handling,base),
    grounded=false,lastCollision='none',collisions=0,steps=0,
    inputs={pitch=0,roll=0,yaw=0,collectiveUp=0,collectiveDown=0},
    nativeControls={steeringUpDown=0,steeringLeftRight=0,leftRightSkid=0,accelerateBrake=0},
    liftAcceleration=0,moveRetention=1,turnRetention=v(1,1,1)}
end
function M.setInput(s,key,value)
  if not s or not s.inputs or s.inputs[key]==nil then return false end
  s.inputs[key]=clamp(tonumber(value) or 0,-1,1)
  return true
end
-- Native flight impulses contain the same mass/inertia that ApplyMoveForce
-- and ApplyTurnForce divide out. Apply the equivalent SI velocity deltas.
local function applyMoveDelta(s,direction,scale)
  local vel=s.vel
  s.vel=v(vel.x+direction.x*scale,vel.y+direction.y*scale,vel.z+direction.z*scale)
end
local function applyTurnDelta(s,direction,scale,offset)
  local av=s.angVel
  s.angVel=v(av.x+(offset.y*direction.z-offset.z*direction.y)*scale,
    av.y+(offset.z*direction.x-offset.x*direction.z)*scale,
    av.z+(offset.x*direction.y-offset.y*direction.x)*scale)
end

-- 0x6DA900..0x6DAB05: local-axis scalar retention. Positive speedRes
-- is translated to its equivalent angular delta for our scalar turn mass.
local function nativeHeliRetention(r,k,omega,ts,q)
  local retention=max(0.000001,r)^ts
  if k>0 then
    local w=omega/nativeAero.GAME_TIMESTEP_PER_SECOND
    return 1+q*((retention/(1+k*w*w))^ts-1)
  end
  return retention^q
end

-- 0x6D9EF9..0x6DA26F: wind-adjusted native stabilization.
-- Native-unit replay input or live BeamNG ground wind. Effective lever
-- arms are COM-relative, as required by applyTurnDelta above.
local function applyNativeStabilization(s,dt)
  local h=s.handling
  local limit=max(0,h.formLift)
  local roll,pitch
  if s.up.z>0 then
    local reference=UP
    -- Explicit native-unit input is retained for deterministic replay.
    -- BeamNG ground wind is world-space m/s; cloud wind is visual only.

	-- TODO: move shared environmental wind knowledge to Terra.
	-- Terra lua/ge/extensions/terra.lua: expose getGroundWind() as world-space
	-- m/s x, y, z scalars and advertise the capability; use the native getter
	-- directly unless measured need justifies a shared snapshot. 
    local wind=s.nativeWind
    local scale=h.windMult
    if not wind and core_environment then
      wind=core_environment.getGroundWind()
      scale=scale/nativeAero.GAME_TIMESTEP_PER_SECOND
    end
    if wind and (wind.x~=0 or wind.y~=0 or wind.z~=0) then
      reference=unit(v(wind.x*scale,wind.y*scale,1+wind.z*scale))
    end
    roll=-clamp(dot(reference,s.right),-limit,limit)
    pitch=-clamp(dot(reference,s.forward),-limit,limit)
  else
    roll=s.right.z<0 and limit or -limit
    pitch=s.forward.z<0 and limit or -limit
  end
  local hz=nativeAero.GAME_TIMESTEP_PER_SECOND
  local scale=h.attackLift*dt*hz*hz
  applyTurnDelta(s,s.up,roll*scale,s.right)
  applyTurnDelta(s,s.up,pitch*scale,s.forward)
end

local function integrateOrientation(s,dt,speed)
  local av=localV(s,s.angVel)
  -- Native mode 2 uses q=1; mode 6 uses q=1+native speed.
  local ts=dt*nativeAero.GAME_TIMESTEP_PER_SECOND
  local h=s.handling
  local q=s.rcAgility>0 and 1 or 1+speed/nativeAero.GAME_TIMESTEP_PER_SECOND
  local factor=s.turnRetention
  factor.x=nativeHeliRetention(h.turnResX,h.speedResX,av.x,ts,q)
  factor.y=nativeHeliRetention(h.turnResY,h.speedResY,av.y,ts,q)
  factor.z=nativeHeliRetention(h.turnResZ,h.speedResZ,av.z,ts,q)
  av.x=av.x*factor.x
  av.y=av.y*factor.y
  av.z=av.z*factor.z
  -- V1579: FlyingControl 0x6DAE4A..0x6DAED6 caps total angular
  -- magnitude at 0.2 native units, not individual body axes.
  local maxOmega=0.2*nativeAero.GAME_TIMESTEP_PER_SECOND
  local omegaSq=dot(av,av)
  if omegaSq>maxOmega*maxOmega then
    local scale=maxOmega/sqrt(omegaSq)
    av.x=av.x*scale; av.y=av.y*scale; av.z=av.z*scale
  end
  s.angVel=worldV(s,av)
  local right,forward=rotationPair(s.right,s.forward,s.angVel,dt)
  s.right=unit(right)
  s.forward=unit(sub(forward,mul(s.right,dot(forward,s.right))))
  s.up=unit(cross(s.right,s.forward))
  s.forward=unit(cross(s.up,s.right))
end

-- Do not apply GTA SA's absolute-world-height flight correction in BeamNG.
-- It produces an artificial high-altitude resistance unrelated to the
-- helicopter's rotor power, mass, or the current terrain elevation.

local OFF_INPUT={pitch=0,roll=0,yaw=0,collectiveUp=0,collectiveDown=0}
local TAIL_BOOM_POWER=0.45
local function updatePowerRamp(s,dt,power)
  local off=s.disabled or s.waterDisabled or s.tailBoomGroundShutdown
  if off then
    s.powerRampElapsed=0;s.powerFactor=0
    if s.damageTailRotorLost then s.tailSpinRearm=true;s.tailSpinFullSeconds=0 end
    return
  end
  local duration=power.heliPowerRampSeconds
  s.powerRampElapsed=s.powerRampElapsed+dt
  s.powerFactor=duration==0 and 1 or math.min(1,s.powerRampElapsed/duration)
  if s.rotorObstructed then s.powerFactor=0;s.powerRampElapsed=0 end
  if s.tailSpinRearm and s.powerFactor>=1 then
    s.tailSpinFullSeconds=s.tailSpinFullSeconds+dt
    if s.tailSpinFullSeconds>=power.heliTailSpinDelay then s.tailSpinRearm=false end
  end
end
-- The powered RPM remains exclusively an engine/flight input. Free shaft
-- speed is independent and is integrated only after the powered rundown.
function M.rotorFree(s)
  return s.rotorRPM==0 and (s.disabled or s.waterDisabled or s.mainRotorDetached or s.tailBoomGroundShutdown)
end
function M.rotorSpeed(s,kind)
  if M.rotorFree(s) then return s.rotary[kind].omega end
  return (kind=='main' and 30 or 125)*s.rotorRPM
end
function M.applyRotorImpulse(joint,delta)
  local before=joint.omega
  joint.omega=clamp(before+delta,-joint.maxSpeed,joint.maxSpeed)
  return joint.omega-before
end
local function coast(joint,dt,friction,drag)
  local omega=joint.omega
  if omega==0 then return 0 end
  local speed=abs(omega)
  local nextSpeed=max(0,speed-dt*(friction+drag*speed+.015*speed*speed))
  joint.omega=omega<0 and -nextSpeed or nextSpeed
  return (omega+joint.omega)*.5*dt
end
local function advanceRotors(s,dt)
  local main,tail=s.rotary.main,s.rotary.tail
  if M.rotorFree(s) then
    s.rotorAngle=(s.rotorAngle+coast(main,dt,.18,.35))%(2*PI)
    s.tailAngle=(s.tailAngle+coast(tail,dt,.45,.5))%(2*PI)
  else
    main.omega,tail.omega=0,0
    s.rotorAngle=(s.rotorAngle+dt*30*s.rotorRPM)%(2*PI)
    s.tailAngle=(s.tailAngle+dt*125*s.rotorRPM)%(2*PI)
  end
end
-- One FK convention for renderer, physical grab geometry and fragment handoff.
function M.rotorFrame(s,hub,kind)
  local r,f,u=mul(s.right,-1),mul(s.forward,-1),s.up
  local pivot=add(s.pos,add(add(mul(r,hub.x),mul(f,hub.y)),mul(u,hub.z)))
  local angle=kind=='main' and s.rotorAngle or s.tailAngle
  local c,si=cos(angle),-sin(angle)
  if kind=='main' then
    return pivot,add(mul(r,c),mul(f,si)),add(mul(r,-si),mul(f,c)),u,mul(u,-1)
  end
  return pivot,r,add(mul(f,c),mul(u,si)),add(mul(f,-si),mul(u,c)),s.right
end
local function stepCore(s,dt,gravityAlreadyApplied)
  dt=clamp(dt,0,3/50)
  if dt<=0 then return end
  local settings=powerSettings.getPower()
  updatePowerRamp(s,dt,settings)
  local h=s.handling
  local i=(s.disabled or s.tailBoomGroundShutdown) and OFF_INPUT or s.inputs
  s.prevPos=copy(s.pos)
  -- Native ProcessControlInputs +0x990/+0x994/+0x98C/+0x998; these receive
  -- normalized controls from the BeamNG input adapter, not raw GTA pad axes.
  local nc=s.nativeControls
  local attitudeEnabled=not s.damageTailRotorLost
  nc.steeringUpDown=attitudeEnabled and clamp(i.pitch,-1,1) or 0
  nc.steeringLeftRight=attitudeEnabled and clamp(i.roll,-1,1) or 0
  nc.leftRightSkid=attitudeEnabled and clamp(i.yaw,-1,1) or 0
  nc.accelerateBrake=clamp(i.collectiveUp-i.collectiveDown,-1,1)
  if s.disabled or s.tailBoomGroundShutdown then s.collective=0
  elseif s.collectiveSource~='ai' then
    local pedal=nc.accelerateBrake
    s.collective=clamp(0.52+max(0,pedal)*0.45-max(0,-pedal)*0.52,0,1)
  end

  -- Rotor graphics run at operating speed, with an engine start ramp only.
  local off=s.disabled or s.waterDisabled or s.mainRotorDetached or s.tailBoomGroundShutdown
  local structuralPower=s.damageTailBoomLost and TAIL_BOOM_POWER or 1
  local speed=length(s.vel)
  local windmill=off and not s.mainRotorDetached and speed>20/3.6 and clamp((speed-20/3.6)/28,0,0.48) or 0
  local obstructed=not off and s.rotorObstructed
  local availableRPM=s.damageEngineRpmFactor*sqrt(structuralPower)
  local target=off and windmill or (obstructed and math.min(.20,availableRPM) or availableRPM)
  -- A rotor obstruction is not an engine startup/shutdown. Decelerate quickly
  -- and independently of the user's normal spin timing configuration.
  local spinSeconds=off and settings.heliSpinDownSeconds
    or (obstructed and .35 or settings.heliSpinUpSeconds)
  local delta=target-s.rotorRPM
  s.rotorRPM=s.rotorRPM+(spinSeconds==0 and delta or clamp(delta,-dt/spinSeconds,dt/spinSeconds))
  if off and target==0 and s.rotorRPM<.001 then s.rotorRPM=0 end
  advanceRotors(s,dt)
  if s.mainRotorDetached then
    ballistic.step(s,dt)
    s.liftAcceleration=0
    s.moveRetention=1
    s.turnRetention.x,s.turnRetention.y,s.turnRetention.z=1,1,1
    return
  end

  -- Flight receives gravity before the flight-control force block.
  -- The isolated replay starts at that boundary. The full step uses 0.008 native gravity.
  if not gravityAlreadyApplied then
    local hz=nativeAero.GAME_TIMESTEP_PER_SECOND
    applyMoveDelta(s,UP,-0.008*hz*hz*dt)
  end
  local entryVelocity=s.vel
  -- Native movement retention is applied before the flight forces.
  local retention=nativeAero.moveFactor(h,dt)
  s.vel=mul(s.vel,retention)
  s.moveRetention=retention

  local localVel=localV(s,entryVelocity)
  local verticalFlow=localVel.z
  local availablePower=s.powerFactor*structuralPower
  local liftAccel
  -- A waterborne helicopter needs vertical lift, not horizontal thrust from
  -- a small resting pitch/roll error. Blend the rotor axis toward world up as
  -- submerged contact increases; free-flight behavior stays unchanged.
  local immersion=clamp(s.waterImmersion or 0,0,1)
  local waterborne=clamp((immersion-.025)/.28,0,1)
  local liftDirection=s.up
  if waterborne>0 and s.up.z>0 then
    local x,y,z=s.up.x*(1-waterborne),s.up.y*(1-waterborne),s.up.z*(1-waterborne)+waterborne
    local mag=sqrt(x*x+y*y+z*z)
    if mag>1e-6 then liftDirection=v(x/mag,y/mag,z/mag) end
  end
  -- The additional fluid restraint opposes intentional rotor thrust while
  -- deeply immersed, so rotor lift cannot simply overpower the water drag.
  local rotorWaterFactor
  if s.waterAmphibious==false then
    -- Non-amphibious rotorcraft must lose lifting authority at the first
    -- meaningful water contact; the old factor stayed at 1 until 12% wet,
    -- allowing strong helicopters to hover against the buoyant hull.
    rotorWaterFactor=1-clamp(immersion/.12,0,1)
  else
    rotorWaterFactor=1-0.80*clamp((immersion-.12)/.80,0,1)
  end
  do
    -- Shared flight, flag +0x42B bit 0x10 clear.
    -- Shared coefficients reconstructed against R10, native velocity = SI / 50.
    local hz=nativeAero.GAME_TIMESTEP_PER_SECOND
    local vertical=verticalFlow/hz
    local p=-localVel.x/hz
    local power=off and 0 or availablePower*s.damageEngineThrustFactor*rotorWaterFactor
    local throttle=nc.accelerateBrake
    if s.collectiveSource=='ai' then
      throttle=s.collective>=0.52 and (s.collective-0.52)/0.45 or (s.collective-0.52)/0.52
      throttle=clamp(throttle,-1,1)
    end
    local verticalAssist=0.008*(0.5-s.vel.z/hz)*hz*hz*power
    liftAccel=0.008*(0.45+throttle*h.thrust-h.thrustFallOff*(vertical+max(0,vertical)))*hz*hz*power
    local side=abs(p)*p*h.sideSlip*hz*hz
    local extra=0
    if s._envTowLoad then extra=towAssist.acceleration(s,liftDirection,liftAccel,'lift')-liftAccel end
    applyMoveDelta(s,UP,verticalAssist*dt)
    applyMoveDelta(s,liftDirection,(liftAccel+extra)*dt)
    applyMoveDelta(s,s.right,side*dt)

  end
  do
    if not off then applyNativeStabilization(s,dt) end
    local hz=nativeAero.GAME_TIMESTEP_PER_SECOND
    local impulseScale=dt*hz*hz
    local lateral=-localVel.x/hz
    -- Direct cyclic impulses and two independent yaw impulses.
    applyTurnDelta(s,s.up,-nc.steeringUpDown*h.pitch*impulseScale,s.forward)
    applyTurnDelta(s,s.up,-nc.steeringLeftRight*h.roll*impulseScale,s.right)
    if s.damageTailRotorLost and not (s.disabled or s.waterDisabled or s.tailBoomGroundShutdown or s.tailSpinRearm) and settings.heliTailSpinEnabled then
      local tailAudio=settings
      local reaction=clamp(s.rotorRPM,0,1)
      local yawAccel=reaction*(tailAudio.heliTailSpinBaseTorque*tailAudio.heliTailSpinRotorGain+tailAudio.heliTailSpinCollectiveGain*clamp(s.collective,0,1))
      applyTurnDelta(s,s.forward,yawAccel*dt,s.right)
    else
      local yaw=h.yaw*nc.leftRightSkid
      applyTurnDelta(s,s.right,-(yaw+h.yawStab*abs(lateral)*lateral)*impulseScale,s.forward)
      applyTurnDelta(s,s.forward,yaw*impulseScale,s.right)
    end
  end
  -- V1579: FlyingControl 0x6DADBA..0x6DAE49 caps linear magnitude
  -- at 1.5 native units. Use the existing native-to-SI convention.
  local maxSpeed=1.5*nativeAero.GAME_TIMESTEP_PER_SECOND
  local speed=length(s.vel)
  integrateOrientation(s,dt,speed)
  if speed>maxSpeed then s.vel=mul(s.vel,maxSpeed/speed); speed=maxSpeed end
  s.pos=add(s.pos,mul(s.vel,dt))
  s.steps=s.steps+1
  s.liftAcceleration=liftAccel
end
-- Preserve stable state identities for callers that cache position/axis
-- references. The arithmetic intermediates are recycled on the next tick.
-- The scratch tables grow only until this vehicle's maximum live vector count.
local function preserveVec(dest, src)
  if dest ~= src then dest.x=src.x;dest.y=src.y;dest.z=src.z end
  return dest
end
function M.step(s,dt,gravityAlreadyApplied)
  local pos,prevPos,vel,angVel=s.pos,s.prevPos,s.vel,s.angVel
  local right,forward,up=s.right,s.forward,s.up
  local pool=s._physicsVectorScratch
  if not pool then
    pool={}
    s._physicsVectorScratch=pool
  end
  activeVectorPool=pool
  activeVectorIndex=0
  stepCore(s,dt,gravityAlreadyApplied)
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
-- Caller-owned presentation storage; scratch vectors never escape into the pose.
function M.newPrediction()
  return {pos=v(),right=v(),forward=v(),up=v()},{}
end
function M.predict(s,dt,pose,pool)
  local previousPool,previousIndex=activeVectorPool,activeVectorIndex
  if pool then activeVectorPool=pool;activeVectorIndex=0 end
  dt=clamp(dt,0,1/30)
  local r,f=rotationPair(s.right,s.forward,s.angVel,dt)
  r=unit(r)
  f=unit(sub(f,mul(r,dot(f,r))))
  local u=unit(cross(r,f))
  f=unit(cross(u,r))
  local pos=add(s.pos,mul(s.vel,dt))
  activeVectorPool,activeVectorIndex=previousPool,previousIndex
  if pose then
    preserveVec(pose.pos,pos)
    preserveVec(pose.right,r)
    preserveVec(pose.forward,f)
    preserveVec(pose.up,u)
  else
    pose={pos=pos,right=r,forward=f,up=u}
  end
  pose.vel=s.vel;pose.grounded=s.grounded;pose.inputs=s.inputs
  pose.rotorAngle=s.rotorAngle+M.rotorSpeed(s,'main')*dt
  pose.tailAngle=s.tailAngle+M.rotorSpeed(s,'tail')*dt
  pose.rotorRPM=s.rotorRPM;pose.disabled=s.disabled;pose.waterDisabled=s.waterDisabled
  return pose
end
function M.snapshot(s)
  if not s then return {active=false} end
  local pitch,roll=getAngles(s)
  return {active=true,pos=copy(s.pos),vel=copy(s.vel),speedKmh=length(s.vel)*3.6,
    mass=s.mass,turnMass=s.turnMass,baseDrag=s.baseHandling.dragMult,
    centreOfMass=copy(s.centreOfMass),baseSource=s.baseHandling.source,
    nativeControls=s.nativeControls,
    verticalMps=s.vel.z,collective=s.collective,rotorRPM=s.rotorRPM,
    liftMps2=s.liftAcceleration,angVel=localV(s,s.angVel),pitchDeg=pitch*180/PI,rollDeg=roll*180/PI,
    turnRetention=copy(s.turnRetention),moveRetention=s.moveRetention,
    rcAgility=s.rcAgility,
    grounded=s.grounded,
    collisions=s.collisions,lastCollision=s.lastCollision,steps=s.steps}
end
M.v=v;M.add=add;M.sub=sub;M.mul=mul;M.dot=dot;M.cross=cross;M.unit=unit;M.length=length
return M
