-- EnvTraffic helicopter physics V448: GTA SA force-at-offset reconstruction.
-- Single solver, no approximate-solver toggle or duplicate fallback.
-- Exact recovered operations: CPhysical force application, GTA resistance,
-- rotor-related state arithmetic and altitude scalar. Helicopter force gains
-- and SI/Game unit mapping remain calibrated, NOT a byte-identical port.
local M={}
local towAssist=require("envTraffic/physics/towAssist")
local powerSettings=require('envTraffic/config/vehicleRuntimeSettings')
local nativeAero=require('envTraffic/physics/heliNativeAero')
local controlForces=require('envTraffic/config/helicopterControlForces')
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
-- Calibrated, handling-derived RC agility. This is deliberately not a GTA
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
local function rotate(a,omega,dt)
  local angle=length(omega)*dt
  if angle<1e-10 then return add(a,mul(cross(omega,a),dt)) end
  local axis=mul(omega,1/length(omega))
  return add(add(mul(a,cos(angle)),mul(cross(axis,a),sin(angle))),mul(axis,dot(axis,a)*(1-cos(angle))))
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
  -- Preserve the base turn-mass magnitude and use the aircraft's body proportions
  -- only for relative axes until an exact GTA CPhysical port is ready.
  local turn=base.turnMass
  return {pos=copy(position),prevPos=copy(position),vel=v(),angVel=v(),right=r,forward=f,up=u,
    handling=handling,baseHandling=base,collective=0.38,collectiveSource='pedal',rotorRPM=0,rotorAngle=0,tailAngle=0,
    rotary={main={omega=0,maxSpeed=30},tail={omega=0,maxSpeed=125}},
    mass=base.mass,turnMass=turn,centreOfMass=copy(base.centreOfMass),powerRampElapsed=0,powerFactor=0,damageEngineRpmFactor=1,damageEngineThrustFactor=1,tailSpinRearm=false,tailSpinFullSeconds=0,
    rcAgility=rcAgilityFor(handling,base),
    grounded=false,lastCollision='none',collisions=0,steps=0,
    inputs={pitch=0,roll=0,yaw=0,collectiveUp=0,collectiveDown=0},
    nativeControls={steeringUpDown=0,steeringLeftRight=0,leftRightSkid=0,accelerateBrake=0},
    -- GTA stores one turn mass, not an inferred three-axis inertia tensor.
    rotorState=0.22,flightStateObject=false,
    debug={lift=0,verticalSpeed=0,drag=0}}
end
function M.setInput(s,key,value)
  if not s or not s.inputs or s.inputs[key]==nil then return false end
  s.inputs[key]=clamp(tonumber(value) or 0,-1,1)
  return true
end
-- GTA CPhysical::ApplyMoveForce (0x5429F0): world impulse divided by mass.
-- Force vectors in the native caller already contain the game timestep.
local function applyMoveImpulse(s,impulse)
  s.vel=add(s.vel,mul(impulse,1/s.mass))
end

-- GTA CPhysical::ApplyTurnForce (0x542A50): torque is r cross F, divided
-- by the original scalar turnMass. Offsets and impulses are WORLD vectors.
-- GTA angular velocity uses native game-step units; our angular velocity is
-- rad/s, so the caller supplies impulses normalized to the SI step duration.
local function applyTurnImpulse(s,impulse,offset)
  s.angVel=add(s.angVel,mul(cross(offset,impulse),1/s.turnMass))
end

local function integrateOrientation(s,dt)
  local av=localV(s,s.angVel)
  local factor=nativeAero.angularFactors(s.handling,av,dt,s.debug.turnRetention)
  local agility=s.rcAgility or 0
  -- The native resistance transfer is over-damped for very small flight
  -- models in this SI integrator. Use a reduced exponent to retain more
  -- angular velocity, never amplify it (retention stays <= 1).
  local retentionExponent=1-0.55*agility
  factor.x=factor.x^retentionExponent
  factor.y=factor.y^retentionExponent
  factor.z=factor.z^retentionExponent
  local maxOmega=2*(1+0.8*agility)
  av.x=clamp(av.x*factor.x,-maxOmega,maxOmega)
  av.y=clamp(av.y*factor.y,-maxOmega,maxOmega)
  av.z=clamp(av.z*factor.z,-maxOmega,maxOmega)
  s.debug.turnRetention=factor
  s.angVel=worldV(s,av)
  s.right=unit(rotate(s.right,s.angVel,dt))
  local forward=rotate(s.forward,s.angVel,dt)
  s.forward=unit(sub(forward,mul(s.right,dot(forward,s.right))))
  s.up=unit(cross(s.right,s.forward))
  s.forward=unit(cross(s.up,s.right))
end

-- Do not apply GTA SA's absolute-world-height flight correction in BeamNG.
-- It produces an artificial high-altitude resistance unrelated to the
-- helicopter's rotor power, mass, or the current terrain elevation.

local function updateRotorState(s,dt,axisFlow)
  -- Recovered 0x6D9A80..0x6D9AFE: the native +0x84C bounded flight state.
  -- +0x590 nonzero takes the constant 0.22 branch, bypassing state updates.
  -- Do not confuse this field with the visible rotor angular speed.
  if s.flightStateObject then return 0.22 end
  local ts=dt*nativeAero.GAME_TIMESTEP_PER_SECOND
  local u=clamp(axisFlow,-0.25,0)
  local value=(s.rotorState-u*ts*0.006)*(0.997^ts)
  s.rotorState=clamp(value,0.08,0.4)
  return s.rotorState
end

-- Apply a world-axis torque as two equal-and-opposite forces at the ends of
-- a rotor-arm lever. This preserves the same r x F / turnMass integration
-- that GTA uses, without a desired-angle/PD attitude controller.
local function applyAxisCouple(s,axis,lever,angularAcceleration,dt)
  local point=mul(lever,1)
  local tangent=cross(axis,point)
  local tangentLength=length(tangent)
  if tangentLength<1e-6 then return end
  -- Both impulses produce the requested turn-mass-normalized angular change.
  local force=mul(tangent,(angularAcceleration*dt*s.turnMass)/(2*tangentLength*tangentLength))
  applyTurnImpulse(s,force,point)
  applyTurnImpulse(s,mul(force,-1),mul(point,-1))
end

local OFF_INPUT={pitch=0,roll=0,yaw=0,collectiveUp=0,collectiveDown=0}
local TAIL_BOOM_POWER=0.45
local function updatePowerRamp(s,dt)
  local off=s.disabled or s.waterDisabled or s.tailBoomGroundShutdown
  if off then
    s.powerRampElapsed=0;s.powerFactor=0
    if s.damageTailRotorLost then s.tailSpinRearm=true;s.tailSpinFullSeconds=0 end
    return
  end
  local duration=powerSettings.getPower().heliPowerRampSeconds
  s.powerRampElapsed=(s.powerRampElapsed or 0)+dt
  s.powerFactor=duration==0 and 1 or math.min(1,s.powerRampElapsed/duration)
  if s.rotorObstructed then s.powerFactor=0;s.powerRampElapsed=0 end
  if s.tailSpinRearm and s.powerFactor>=1 then
    s.tailSpinFullSeconds=s.tailSpinFullSeconds+dt
    if s.tailSpinFullSeconds>=powerSettings.getPower().heliTailSpinDelay then s.tailSpinRearm=false end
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
local function stepCore(s,dt)
  dt=clamp(dt,0,1/20)
  if dt<=0 then return end
  updatePowerRamp(s,dt)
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

  -- The recovered +0x84C state is separate from the visible rotor animation.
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
  local spinSeconds=off and powerSettings.getPower().heliSpinDownSeconds
    or (obstructed and .35 or powerSettings.getPower().heliSpinUpSeconds)
  local delta=target-s.rotorRPM
  s.rotorRPM=s.rotorRPM+(spinSeconds==0 and delta or clamp(delta,-dt/spinSeconds,dt/spinSeconds))
  if off and target==0 and s.rotorRPM<.001 then s.rotorRPM=0 end
  advanceRotors(s,dt)
  if s.mainRotorDetached then
    ballistic.step(s,dt)
    s.debug.verticalSpeed=s.vel.z
    return
  end

  -- Native 0x6D986E-0x6D98A1 applies movement retention BEFORE new forces.
  local retention=nativeAero.moveFactor(h,dt)
  s.vel=mul(s.vel,retention)
  s.debug.moveRetention=retention

  local localVel=localV(s,s.vel)
  local localOmega=localV(s,s.angVel)
  local upAlignment=dot(s.up,UP)
  local currentSpeed=length(s.vel)
  local flow=currentSpeed>1e-6 and dot(mul(s.vel,1/currentSpeed),s.up) or 0
  updateRotorState(s,dt,flow)

  -- Native flight forces are handling/mass/timestep-dependent and delivered
  -- through ApplyMoveForce. The scaling from GTA game units to BeamNG metres
  -- per second is calibrated because a complete native integrator is absent.
  -- Form/attack lift are separate from GTA turn-speed resistance parameters.
  local verticalFlow=localVel.z
  local falloff=clamp(1-abs(verticalFlow)*max(0,h.thrustFallOff)*0.015,0.6,1)
  -- The GTA thrust value is not an SI lift coefficient. Preserve the V451
  -- conversion exactly at thrust >= 0.40 (existing helicopters), but compress
  -- the low-thrust range so valid RC flying handling can overcome gravity.
  -- This is a calibrated conversion, not a recovered Rockstar lift equation.
  -- The curve is continuous at 0.40 and gives zero lift when thrust is zero.
  local thrustScale
  if h.thrust < 0.40 then
    thrustScale=(0.40/0.60)*((max(0,h.thrust)/0.40)^0.15)
  else
    thrustScale=h.thrust/0.60
  end
  local availablePower=s.powerFactor*structuralPower
  local liftAccel=(s.waterDisabled or s.disabled or s.mainRotorDetached) and 0 or 9.81*(s.collective/0.54)*thrustScale*falloff*availablePower*s.damageEngineThrustFactor
  -- +0x84C does not modulate lift here: that causal link is unverified.
  local forwardSpeed=localVel.y
  local form=((s.waterDisabled or s.disabled) and 0 or 1)*availablePower*clamp(h.formLift,0,2)*forwardSpeed*abs(forwardSpeed)*0.0005
  local attack=((s.waterDisabled or s.disabled) and 0 or 1)*availablePower*clamp(h.attackLift,0,2)*max(0,-verticalFlow)*0.025
  local side= -localVel.x*clamp(abs(h.sideSlip),0,4)*0.22
  -- GTA airborne force sequence; use impulses and original vehicle mass.
  applyMoveImpulse(s,mul(UP,-9.81*s.mass*dt))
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
  local extra=0
  if s._envTowLoad then
    local rotorAccel=liftAccel*rotorWaterFactor
    extra=towAssist.acceleration(s,liftDirection,rotorAccel,'lift')-rotorAccel
  end
  applyMoveImpulse(s,mul(liftDirection,((liftAccel+form+attack)*rotorWaterFactor+extra)*s.mass*dt))
  applyMoveImpulse(s,mul(s.right,side*s.mass*dt))

  -- Recovered GTA native turning mechanics use turn mass and force offsets.
  -- Steering and orientation corrections are independent rotational forces,
  -- not a target pitch/roll. Gains below map GTA handling to SI unit scales.
  local pitchAngle,rollAngle=getAngles(s)
  -- V449/V450: restore useful cyclic authority for pitch, roll and yaw at hover. V448 capped
  -- pitch's low-speed input to just 0.25 * 0.25 = 0.0625 rad/s^2, before
  -- resistance and attitude restoration. GTA helicopters must be able to
  -- pitch and turn at low translational speed; input is not rotor airspeed.
  -- Preserve per-vehicle handling variation, but do not allow small native
  -- handling coefficients to become nearly zero after SI conversion.
  local pitchAuthority=clamp(abs(h.pitch)*240,2.4,5.5)
  local rollAuthority=clamp(abs(h.roll)*240,2.4,5.5)
  local yawAuthority=clamp(abs(h.yaw)*180,2.2,5.0)
  local pitchRestore=clamp(abs(h.pitchStab)*28,0.15,3)
  local rollRestore=clamp(abs(h.rollStab)*28,0.15,3)
  local yawDamp=clamp(abs(h.yawStab)*24,0.06,1.5)
  local cyclicAirspeed=clamp(0.85+length(s.vel)/35,0.85,1.6)
  local gains=controlForces.factors()
  local agility=s.rcAgility or 0
  -- RC-like light handling increases direct control response, but leaves
  -- autonomous bank-to-yaw coupling, lift and the user's sliders untouched.
  local cyclicGain=1+1.5*agility
  local yawGain=1+agility
  local pitchAccel=-nc.steeringUpDown*pitchAuthority*cyclicAirspeed*gains.pitch*cyclicGain-pitchAngle*pitchRestore-localOmega.x*0.5
  local rollAccel=nc.steeringLeftRight*rollAuthority*cyclicAirspeed*gains.roll*cyclicGain-rollAngle*rollRestore-localOmega.y*0.5
  local yawAccel=-nc.leftRightSkid*yawAuthority*gains.yaw*yawGain-localOmega.z*yawDamp
  -- Native 0x6D9F10..0x6DA26F adds velocity/orientation-dependent moments.
  -- Side slip and forward acceleration contribute independent turn moments.
  yawAccel=yawAccel-clamp(localVel.x*abs(h.sideSlip)*0.015,-0.4,0.4)
  -- V451: sustained bank produces a gradual heading turn in GTA SA helicopters.
  -- The recovered FlyingControl 0x6DA4AE..0x6DA674 uses separate handling-
  -- driven ApplyTurnForce moments, but does not expose a verified isolated
  -- bank-to-yaw coefficient. This term is an intentional calibrated coupling,
  -- NOT a claimed exact Rockstar equation. It uses ACTUAL bank, not roll input:
  -- yaw develops as the aircraft banks and fades as it levels out.
  -- With right-bank-positive getAngles, negative local up-axis acceleration
  -- turns the nose right (right x forward = up in our coordinate convention).
  local rollHandling=clamp(abs(h.roll)*100,0.5,1.8)
  local yawHandling=clamp(abs(h.yaw)*100,0.5,1.8)
  local handlingTurnGain=clamp(sqrt(rollHandling*yawHandling),0.6,1.6)
  local turnRadius=sqrt(max(0.01,s.turnMass/s.mass))
  local inertiaTurnGain=clamp(2.8/turnRadius,0.65,1.35)
  local forwardFlowGain=clamp(0.85+abs(forwardSpeed)/90,0.85,1.20)
  local bankTurnAuthority=clamp(1.05*handlingTurnGain*inertiaTurnGain*forwardFlowGain,0.35,1.65)
  -- Roll force at 0% cannot induce additional bank-to-yaw authority.
  local bankTurnAccel=-sin(clamp(rollAngle,-PI/2,PI/2))*bankTurnAuthority*clamp(gains.roll,0,3)
  bankTurnAccel=clamp(bankTurnAccel,-1.35,1.35)
  yawAccel=yawAccel+bankTurnAccel
  if s.damageTailRotorLost and not (s.disabled or s.waterDisabled or s.tailBoomGroundShutdown or s.tailSpinRearm) and powerSettings.getPower().heliTailSpinEnabled then
    -- Tail anti-torque is no longer available. Main rotor reaction torque
    -- remains; yaw pedal and tail-rotor damping cannot arrest the spin.
    -- It grows with rotor RPM / collective rather than current airspeed.
    local reaction=clamp((s.rotorRPM or 0),0,1)
    local tailAudio=powerSettings.getPower()
    yawAccel=reaction*(tailAudio.heliTailSpinBaseTorque*tailAudio.heliTailSpinRotorGain+tailAudio.heliTailSpinCollectiveGain*clamp(s.collective or 0,0,1))
  end
  s.debug.bankTurnAccel=bankTurnAccel
  pitchAccel=pitchAccel-clamp(verticalFlow*forwardSpeed*0.0008,-0.25,0.25)
  local arm=max(1,math.sqrt(max(1,s.turnMass/s.mass))*0.20)
  applyAxisCouple(s,s.right,mul(s.up,arm),clamp(pitchAccel,-6*(1+0.5*agility),6*(1+0.5*agility)),dt)
  applyAxisCouple(s,s.forward,mul(s.right,arm),clamp(rollAccel,-6*(1+0.5*agility),6*(1+0.5*agility)),dt)
  applyAxisCouple(s,s.up,mul(s.forward,arm),clamp(yawAccel,-4*(1+0.5*agility),4*(1+0.5*agility)),dt)
  integrateOrientation(s,dt)

  local speed=length(s.vel)
  if speed>120 then s.vel=mul(s.vel,120/speed) end
  s.pos=add(s.pos,mul(s.vel,dt))
  s.steps=s.steps+1
  s.debug.lift=liftAccel
  s.debug.verticalSpeed=s.vel.z
  s.debug.drag=speed*(1-retention)/max(dt,1e-6)
end
-- Presentation-only sub-tick prediction, never writes physics state.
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
  local u=unit(cross(r,f))
  f=unit(cross(u,r))
  return {pos=add(s.pos,mul(s.vel,dt)),vel=s.vel,
    grounded=s.grounded,inputs=s.inputs,
    right=r,forward=f,up=u,
    rotorAngle=s.rotorAngle+M.rotorSpeed(s,'main')*dt,
    tailAngle=s.tailAngle+M.rotorSpeed(s,'tail')*dt,
    rotorRPM=s.rotorRPM,disabled=s.disabled,waterDisabled=s.waterDisabled}
end
function M.snapshot(s)
  if not s then return {active=false} end
  local pitch,roll=getAngles(s)
  return {active=true,pos=copy(s.pos),vel=copy(s.vel),speedKmh=length(s.vel)*3.6,
    mass=s.mass,turnMass=s.turnMass,baseDrag=s.baseHandling.dragMult,
    centreOfMass=copy(s.centreOfMass),baseSource=s.baseHandling.source,
    nativeControls=s.nativeControls,
    verticalMps=s.vel.z,collective=s.collective,rotorRPM=s.rotorRPM,
    liftMps2=s.debug.lift,angVel=localV(s,s.angVel),pitchDeg=pitch*180/PI,rollDeg=roll*180/PI,
    turnRetention=s.debug.turnRetention,moveRetention=s.debug.moveRetention,
    rcAgility=s.rcAgility or 0,
    grounded=s.grounded,
    collisions=s.collisions,lastCollision=s.lastCollision,steps=s.steps}
end
M.v=v;M.add=add;M.sub=sub;M.mul=mul;M.dot=dot;M.cross=cross;M.unit=unit;M.length=length
return M
