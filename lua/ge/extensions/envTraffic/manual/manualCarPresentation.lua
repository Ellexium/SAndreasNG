-- Live transforms and visual reveal state for one manual GELua car.
local core=require('envTraffic/physics/geRuntime')
local V=core.V
local DISTANCE_SHELL_ENABLED=false -- Keep the optional GELua shell path, disabled globally.
local presentationLod=DISTANCE_SHELL_ENABLED and require('envTraffic/presentation/lod')
local hybridNative=require('envTraffic/presentation/hybridNative')
local rearRigidAxle=require('envTraffic/presentation/rearRigidAxle')
local tankTurret=require('envTraffic/presentation/tankTurret')
local steeringWheel=require('envTraffic/manual/manualCarSteeringWheel')
local closureProcedural=require('envTraffic/presentation/closureProcedural')
local M={}
local PHYSICS_DT=1/30
local TWO_PI=math.pi*2
local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end
local function basisQuaternionAxes(r,f,u)
  -- Rotation matrix columns are local X, Y, Z axes.
  local m00,m01,m02=r.x,f.x,u.x
  local m10,m11,m12=r.y,f.y,u.y
  local m20,m21,m22=r.z,f.z,u.z
  local x,y,z,w
  local tr=m00+m11+m22
  if tr>0 then
    local q=math.sqrt(tr+1)*2
    w=0.25*q
    x=(m21-m12)/q
    y=(m02-m20)/q
    z=(m10-m01)/q
  elseif m00>m11 and m00>m22 then
    local q=math.sqrt(1+m00-m11-m22)*2
    w=(m21-m12)/q
    x=0.25*q
    y=(m01+m10)/q
    z=(m02+m20)/q
  elseif m11>m22 then
    local q=math.sqrt(1+m11-m00-m22)*2
    w=(m02-m20)/q
    x=(m01+m10)/q
    y=0.25*q
    z=(m12+m21)/q
  else
    local q=math.sqrt(1+m22-m00-m11)*2
    w=(m10-m01)/q
    x=(m02+m20)/q
    y=(m12+m21)/q
    z=0.25*q
  end
  local l=math.sqrt(x*x+y*y+z*z+w*w)
  if l<1e-10 then return 0,0,0,1 end
  return x/l,y/l,z/l,w/l
end

local function setObjectBasis(obj,pos,xAxis,yAxis,zAxis)
  if not obj then return end
  local qx,qy,qz,qw=basisQuaternionAxes(xAxis,yAxis,zAxis)
  -- Match the quaternion convention used by the standalone GTA vehicle renderer.
  obj:setPosRot(pos.x,pos.y,pos.z,-qx,-qy,-qz,qw)
end

local function newPose()
  return {pos=V.new(),right=V.new(),forward=V.new(),up=V.new(),
    moveSpeed=V.new(),turnSpeed=V.new(),centreOfMass=V.new()}
end
local function copyInto(out,v)
  out.x,out.y,out.z=v.x,v.y,v.z
end
function M.new(closureSwing,closureRenderer,closureHeld)
  local P={wheelVisuals={},wheelInnerParents={},tankWheelRenderScratch={},wheelRenderScratch={},wheelSpin={0,0,0,0},
    closurePresentation={},renderPose=nil,visualRevealFrames=0,wheelAV={},
    manualDamageWarmupFrame=false,visualMode='none',upgradeBasis={},
    axleFlags=-1,frontAxleMode='upright',rearAxleMode='upright',
    frontAxleReverse=false,rearAxleReverse=false}
  P.renderScratch=newPose()
  local queryPose=newPose()
  local bodyPos,xAxis,yAxis=V.new(),V.new(),V.new()
  local steerScratch={V.new(),V.new(),V.new(),V.new()}
  local activeVehicle,wheelLocals,wheelRadii,activeVisualOffset
  function P.bindDescriptor(vehicle,locals,radii)
    activeVehicle,wheelLocals,wheelRadii,activeVisualOffset=vehicle,locals,radii,vehicle.originDrop
  end
  function P.clearVisual()
    P.wheelVisuals={}
    P.wheelInnerParents={}
    P.tankWheelRenderScratch={}
    P.wheelRenderScratch={}
    P.wheelVisualMounts=nil
    P.wheelSlots=nil
    P.wheelBlurVisible=false
    P.articulatedTurret=nil
    P.turretMeshes=nil
    P.steeringVisual=nil
    P.steeringPivot=nil
    P.steeringAxis=nil
    P.closurePresentation={}
    P.visualRevealFrames=0
    P.manualDamageWarmupFrame=false
    P.renderPose=nil
    P.upgradeBasis.origin=nil
    P.visualMode='none'
    P.axleFlags=-1
  end
  function P.setVisual(result)
    P.articulatedTurret=result.articulatedTurret
    P.turretMeshes=result.turretMeshes
    P.steeringVisual=result.steeringVisual
    P.steeringPivot=result.steeringPivot
    P.steeringAxis=result.steeringAxis
    P.wheelVisualMounts=result.wheelVisualMounts
    P.wheelVisuals=result.wheelVisuals
    P.wheelSlots=result.wheelSlots
    P.wheelBlurVisible=false
    P.wheelInnerParents=result.wheelInnerParents or {}
    P.visualRevealFrames=2
    P.visualMode=result.visualMode
  end
  function P.rebindMeshes(replacements)
    for id,obj in pairs(P.wheelVisuals) do P.wheelVisuals[id]=replacements[obj] or obj end
    if P.steeringVisual then P.steeringVisual=replacements[P.steeringVisual] or P.steeringVisual end
    if P.turretMeshes then
      for id,obj in pairs(P.turretMeshes) do P.turretMeshes[id]=replacements[obj] or obj end
    end
  end
  function P.resetMotion()
    P.wheelSpin={0,0,0,0}
    P.wheelAV={}
    P.renderPose=nil
  end
  function P.clearDescriptor()
    activeVehicle,wheelLocals,wheelRadii,activeVisualOffset=nil,nil,nil,nil
  end
  function P.advance(dt,state,contacts,inputs)
    tankTurret.step(P.articulatedTurret,dt)
    local tread=state.wheelTreadSpeeds
    local moving=state.moveSpeed
    local turning=state.turnSpeed
    -- GTA velocities are expressed per 1/50 second. A sleeping or stationary
    -- chassis can retain downhill tread-slip from the last physics step.
    local resting=state._envStableRestAsleep or (
      moving and turning and
      moving.x*moving.x+moving.y*moving.y+moving.z*moving.z <= (0.06/50)^2 and
      turning.x*turning.x+turning.y*turning.y+turning.z*turning.z <= (0.05/50)^2)
    local noDrive=inputs and (inputs.throttle or 0)<=0.025 and (inputs.reverse or 0)<=0.025
    local frontSteering=math.abs(state.effectiveSteerAngle or state.steerAngle or 0)>0.005
    local rearSteering=math.abs(state.rearSteerVisualAngle or 0)>0.005
    for i=1,(state._envWheelCount or 4) do
      local front=i==1 or i==3
      local steering=(front and frontSteering) or (not front and rearSteering)
      local contact=contacts and contacts[i]
      local av=0
      if not (resting and noDrive and contact and contact.hit and not steering) then
        local radius=(wheelRadii and wheelRadii[i]) or activeVehicle.radius
        local speed=tread and tread[i] or 0
        av=speed/math.max(radius,0.1)
        P.wheelSpin[i]=((P.wheelSpin[i] or 0)+av*dt)%TWO_PI
      end
      P.wheelAV[i]=av
    end
  end
  function P.preRenderStart(visual,manualHybridCar)
    if P.manualDamageWarmupFrame and manualHybridCar then
      hybridNative.endRenderWarmup(manualHybridCar)
      P.manualDamageWarmupFrame=false
    end
    if visual and P.visualRevealFrames>0 then
      P.visualRevealFrames=P.visualRevealFrames-1
      if P.visualRevealFrames<=0 then
        local shell=manualHybridCar and manualHybridCar._hybridDistanceShell
        visual:setHidden(shell==true)
        if P.steeringVisual then P.steeringVisual:setHidden(shell==true) end
        for _,obj in pairs(P.wheelVisuals) do if obj then obj:setHidden(shell==true) end end
        if P.turretMeshes then
          P.turretMeshes.a:setHidden(false);P.turretMeshes.b:setHidden(false)
          P.articulatedTurret.hidden=false
        end
        if manualHybridCar then
          hybridNative.show(manualHybridCar,true)
          hybridNative.beginRenderWarmup(manualHybridCar)
          P.manualDamageWarmupFrame=true
        end
      end
    end
  end
function P.buildRenderPose(state,accumulator,rawPhysicsPresentation,into)
  if not state then return nil end
  local pose=into or queryPose
  copyInto(pose.pos,state.pos)
  copyInto(pose.right,state.right)
  copyInto(pose.forward,state.forward)
  copyInto(pose.up,state.up)
  copyInto(pose.moveSpeed,state.moveSpeed)
  copyInto(pose.turnSpeed,state.turnSpeed)
  if state.centreOfMass then copyInto(pose.centreOfMass,state.centreOfMass)
  else pose.centreOfMass.x,pose.centreOfMass.y,pose.centreOfMass.z=0,0,0 end

  -- state.moveSpeed/turnSpeed use GTA's 1/50-second internal units. Predict only
  -- through the sub-tick remainder, never farther than one 30 Hz physics tick.
  local aheadSeconds=rawPhysicsPresentation and 0 or clamp(accumulator,0,PHYSICS_DT)
  local gtaAhead=aheadSeconds*50
  if gtaAhead>1e-8 then
    core.applyMoveSpeed(pose,gtaAhead)
    core.applyTurnSpeed(pose,gtaAhead)
  end
  return pose
end

-- GTA SA handling.cfg modelFlags: 0x10000-0x80000 front axle,
-- 0x100000-0x800000 rear axle. Only presentation uses these flags.
local function axleMode(flags,shift)
  local nibble=math.floor(flags/shift)%16
  local notilt=nibble%2==1
  local solid=math.floor(nibble/2)%2==1
  local mcpherson=math.floor(nibble/4)%2==1
  local reverse=math.floor(nibble/8)%2==1
  return notilt and 'upright' or (solid and 'solid' or (mcpherson and 'mcpherson' or 'upright')),reverse
end

local function refreshAxleModes(state)
  local flags=state.handling.modelFlags or 0
  if P.axleFlags==flags then return end
  P.axleFlags=flags
  P.frontAxleMode,P.frontAxleReverse=axleMode(flags,0x10000)
  P.rearAxleMode,P.rearAxleReverse=axleMode(flags,0x100000)
end

local function wheelCenterWorld(wheelId,pose,state,contacts,out)
  local wp=wheelLocals[wheelId]

  -- Do not use the previous tick's absolute world contact point for rendering.
  -- Preserve only suspension compression and rebuild the wheel center relative
  -- to the current predicted chassis pose. This removes the ~33 ms trailing-wheel
  -- artifact while leaving the actual 30 Hz physics contacts untouched.
  local h=state and state.handling
  local lower=(h and h.suspensionLowerLimit) or -0.14
  local radius=(wheelRadii and wheelRadii[wheelId]) or (activeVehicle and activeVehicle.radius)
  local centerZ=wp.z+lower
  local c=contacts[wheelId]
  if c and c.hit and c.compression~=nil and h then
    local t=clamp(c.compression,0,1)
    local contactStartZ=wp.z+h.suspensionUpperLimit
    local contactEndZ=wp.z+h.suspensionLowerLimit-radius
    local contactZ=contactStartZ+(contactEndZ-contactStartZ)*t
    centerZ=contactZ+radius
  end
  local mount=P.wheelVisualMounts[wheelId] or wp
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  out.x=p.x+r.x*mount.x+f.x*mount.y+u.x*centerZ
  out.y=p.y+r.y*mount.x+f.y*mount.y+u.y*centerZ
  out.z=p.z+r.z*mount.x+f.z*mount.y+u.z*centerZ
  return out
end

local function updateWheelVisual(wheelId,pose,state,contacts,manualHybridCar)
  local obj=P.wheelVisuals[wheelId]
  if not obj or not state or not pose then return end

  -- The twelve procedural tank roadwheels have unique PMs and persistent
  -- transform buffers. Normal driving never allocates orientation vectors.
  if activeVehicle.tankRoadwheels then
    local scratch=P.tankWheelRenderScratch[wheelId]
    if not scratch then
      scratch={center=V.new(),x=V.new(),y=V.new(),z=V.new()}
      P.tankWheelRenderScratch[wheelId]=scratch
    end
    local spin=P.wheelSpin[wheelId] or 0
    local c,s=math.cos(spin),math.sin(spin)
    local p=pose
    local r,f,u=p.right,p.forward,p.up
    local x,y,z=scratch.x,scratch.y,scratch.z
    x.x,x.y,x.z=-r.x,-r.y,-r.z
    -- Tanks do not steer roadwheel meshes: track steering acts on differential
    -- left/right traction rather than turning the tire pivots.
    y.x,y.y,y.z=-f.x*c+u.x*s,-f.y*c+u.y*s,-f.z*c+u.z*s
    z.x,z.y,z.z=f.x*s+u.x*c,f.y*s+u.y*c,f.z*s+u.z*c
    setObjectBasis(obj,wheelCenterWorld(wheelId,pose,state,contacts,scratch.center),x,y,z)
    return
  end
  local baseId=P.wheelInnerParents[wheelId] or wheelId
  local physicalId=baseId==5 and 2 or (baseId==6 and 4 or baseId)
  local front=physicalId==1 or physicalId==3
  local left=physicalId==1 or physicalId==2
  local mode=front and P.frontAxleMode or P.rearAxleMode
  local reverse=front and P.frontAxleReverse or P.rearAxleReverse
  local scratch=P.wheelRenderScratch[wheelId]
  if not scratch then
    scratch={center=V.new(),other=V.new(),x=V.new(),y=V.new(),z=V.new()}
    P.wheelRenderScratch[wheelId]=scratch
  end
  local center=wheelCenterWorld(physicalId,pose,state,contacts,scratch.center)
  local test=not front and manualHybridCar._rearAxleTravelTest
  if test then
    local shift=left and test.left or test.right
    local u=pose.up
    center.x,center.y,center.z=center.x+u.x*shift,center.y+u.y*shift,center.z+u.z*shift
  end
  local f,r,u=pose.forward,pose.right,pose.up
  local spin=P.wheelSpin[physicalId] or 0
  if mode=='solid' and not front and
    not (state.handling.flags.steerRearWheels or state.handling.flags.handbrakeRearWheelSteer) then
    -- V952's original rigid rear axle orientation is authoritative. Each
    -- separate PM keeps its own center and spin, but the spindle comes from
    -- the same left/right suspension endpoints used by the old paired PM.
    local other=wheelCenterWorld(left and 4 or 2,pose,state,contacts,scratch.other)
    if test then
      local shift=left and test.right or test.left
      other.x,other.y,other.z=other.x+u.x*shift,other.y+u.y*shift,other.z+u.z*shift
    end
    local pairLeft,pairRight=left and center or other,left and other or center
    if not scratch.axle then scratch.axle={scratch.x,scratch.y,scratch.z,{}} end
    local _,x,y,z=rearRigidAxle.basis(pairLeft,pairRight,f,r,spin,scratch.axle)
    if baseId>=5 then
      local offset=activeVehicle.hybrid.middleAxle.forwardOffsetMeters or 0
      center.x,center.y,center.z=center.x+f.x*offset,center.y+f.y*offset,center.z+f.z*offset
    end
    setObjectBasis(obj,center,x,y,z)
    return
  end
  if baseId>=5 then
    local offset=activeVehicle.hybrid.middleAxle.forwardOffsetMeters or 0
    center.x,center.y,center.z=center.x+f.x*offset,center.y+f.y*offset,center.z+f.z*offset
  end

  -- Non-solid axles retain V953's individual wheel presentation. SOLID front
  -- wheels remain upright as in V952, since its front PMs never shared an axle.
  local camber=0
  if mode=='mcpherson' then
    local c=contacts[physicalId]
    local compression=c and c.hit and c.compression or 1
    camber=(clamp(compression,0,1)-0.5)*0.20*(left and -1 or 1)
    if reverse then camber=-camber end
  end

  local steer=0
  if front then
    steer=state.effectiveSteerAngle or state.steerAngle or 0
  else
    steer=state.rearSteerVisualAngle or 0
  end
  local cs,ss=math.cos(steer),math.sin(steer)
  local cc,sc=math.cos(camber),math.sin(camber)
  local xAxis,spunY,spunZ=scratch.x,scratch.y,scratch.z
  local c,s=math.cos(spin),math.sin(spin)
  -- Camber rotates the spindle around the steered tire's longitudinal axis.
  -- Spin then uses that same tilted axis so rim and tread remain rigid.
  local ax,ay,az=f.x*ss+r.x*cs,f.y*ss+r.y*cs,f.z*ss+r.z*cs
  local bx,by,bz=-f.x*cs+r.x*ss,-f.y*cs+r.y*ss,-f.z*cs+r.z*ss
  local zx,zy,zz=u.x*cc+ax*sc,u.y*cc+ay*sc,u.z*cc+az*sc
  xAxis.x,xAxis.y,xAxis.z=-ax*cc+u.x*sc,-ay*cc+u.y*sc,-az*cc+u.z*sc
  spunY.x,spunY.y,spunY.z=bx*c+zx*s,by*c+zy*s,bz*c+zz*s
  spunZ.x,spunZ.y,spunZ.z=-bx*s+zx*c,-by*s+zy*c,-bz*s+zz*c
  setObjectBasis(obj,center,xAxis,spunY,spunZ)
end

function P.updateVisual(state,visual,manualHybridCar,contacts,accumulator,rawPhysicsPresentation,pose)
  P.wheelBlurVisible=false
  if not visual or not state then return end
  pose=pose or P.buildRenderPose(state,accumulator,rawPhysicsPresentation,P.renderScratch)
  P.renderPose=pose
  refreshAxleModes(state)

  -- DAE local X/Y are opposite the solver's right/forward axes. The vertical
  -- offset aligns the baked body wheel openings to the live wheel centers.
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local offset=activeVisualOffset
  bodyPos.x,bodyPos.y,bodyPos.z=p.x+u.x*offset,p.y+u.y*offset,p.z+u.z*offset
  xAxis.x,xAxis.y,xAxis.z=-r.x,-r.y,-r.z
  yAxis.x,yAxis.y,yAxis.z=-f.x,-f.y,-f.z
  P.upgradeBasis.origin=bodyPos
  P.upgradeBasis.x,P.upgradeBasis.y,P.upgradeBasis.z=xAxis,yAxis,pose.up
  local cameraPos=DISTANCE_SHELL_ENABLED and presentationLod.distanceReference()
  local shell=false
  if cameraPos then
    local dx,dy,dz=pose.pos.x-cameraPos.x,pose.pos.y-cameraPos.y,pose.pos.z-cameraPos.z
    shell=dx*dx+dy*dy+dz*dz>=50*50
  end
  local changed=hybridNative.setDistanceShell(manualHybridCar,shell)
  if not manualHybridCar._hybridParked then
    setObjectBasis(manualHybridCar.nativeComponents,bodyPos,xAxis,yAxis,pose.up)
  end
  -- Keep the two articulated PMs through the native LOD transition.
  -- Their baked native copies are permanently excluded by hybridNative.
  if P.articulatedTurret and P.turretMeshes then
    local ap,ax,ay,az,bp,bx,by,bz,muzzle=tankTurret.pose(
      P.articulatedTurret,bodyPos,xAxis,yAxis,pose.up)
    setObjectBasis(P.turretMeshes.a,ap,ax,ay,az)
    setObjectBasis(P.turretMeshes.b,bp,bx,by,bz)
    P.articulatedTurret.muzzleWorld=muzzle
    local hide=P.visualRevealFrames>0
    if P.articulatedTurret.hidden~=hide then
      P.turretMeshes.a:setHidden(hide)
      P.turretMeshes.b:setHidden(hide)
      P.articulatedTurret.hidden=hide
    end
  end
  -- Native actor becomes the only visible/transformed *stationary* body at >=50m.
  -- At closer range publish fresh detailed transforms before revealing PMs.
  if not shell then
    P.wheelBlurVisible=P.visualRevealFrames<=0
    setObjectBasis(visual,bodyPos,xAxis,yAxis,pose.up)
    if P.steeringVisual then
      local pos,wx,wy,wz=steeringWheel.pose(bodyPos,xAxis,yAxis,pose.up,
        P.steeringPivot,P.steeringAxis,
        state.handling.flags.steerRearWheels and state.steerAngle or state.effectiveSteerAngle,steerScratch)
      setObjectBasis(P.steeringVisual,pos,wx,wy,wz)
    end
    if activeVehicle.tankRoadwheels then
      for i=1,activeVehicle.tankRoadwheels.count do updateWheelVisual(i,pose,state,contacts,manualHybridCar) end
    else
      updateWheelVisual(1,pose,state,contacts,manualHybridCar)
      updateWheelVisual(3,pose,state,contacts,manualHybridCar)
      updateWheelVisual(2,pose,state,contacts,manualHybridCar)
      updateWheelVisual(4,pose,state,contacts,manualHybridCar)
      local hasMiddle=activeVehicle.hybrid.middleAxle~=nil
      if hasMiddle then
        updateWheelVisual(5,pose,state,contacts,manualHybridCar)
        updateWheelVisual(6,pose,state,contacts,manualHybridCar)
      end
      for wheelId=hasMiddle and 7 or 5,#P.wheelVisuals do
        updateWheelVisual(wheelId,pose,state,contacts,manualHybridCar)
      end
    end
  end
  for id in pairs(P.closurePresentation) do P.closurePresentation[id]=nil end
  for id,part in pairs(closureHeld) do P.closurePresentation[id]=part end
  for id,part in pairs(closureSwing.parts) do P.closurePresentation[id]=part end
  closureProcedural.present(closureRenderer,manualHybridCar,P.closurePresentation,
    pose,bodyPos,accumulator,setObjectBasis,P.visualRevealFrames<=0)
  hybridNative.presentPlateShapes(manualHybridCar,closureRenderer,bodyPos,xAxis,yAxis,pose.up,
    P.visualRevealFrames<=0,setObjectBasis)
  if changed or manualHybridCar._pmShellHidden~=shell then
    manualHybridCar._pmShellHidden=shell
    local hide=shell or P.visualRevealFrames>0
    visual:setHidden(hide)
    if P.steeringVisual then P.steeringVisual:setHidden(hide) end
    for _,wheel in pairs(P.wheelVisuals) do if wheel then wheel:setHidden(hide) end end
  end
end
  -- Read the exact already-presented PM basis, including suspension, steering,
  -- camber, stock/upgrade offsets and inner tire offsets. No engine queries.
  -- Global pause leaves wheelAV intact; SpinBlur owns visual timing and its pause latch.
  function P.eachSpinBlurWheel(actorId,emit)
    if not P.wheelBlurVisible or not P.renderPose then return end
    local tank=activeVehicle.tankRoadwheels
    local scratchById=tank and P.tankWheelRenderScratch or P.wheelRenderScratch
    local pose=P.renderPose
    for id,slot in ipairs(P.wheelSlots) do
      local scratch=scratchById[id]
      if scratch and P.wheelVisuals[id] then
        local base=slot.parent or id
        local physical=tank and base or (base==5 and 2 or (base==6 and 4 or base))
        local p,x,y,z,o=scratch.center,scratch.x,scratch.y,scratch.z,slot.offset
        local cx=p.x+x.x*o.x+y.x*o.y+z.x*o.z
        local cy=p.y+x.y*o.x+y.y*o.y+z.y*o.z
        local cz=p.z+x.z*o.x+y.z*o.y+z.z*o.z
        local sign=slot.side=='left' and 1 or -1
        emit(actorId,slot,cx,cy,cz,x.x*sign,x.y*sign,x.z*sign,
          (P.wheelBlurFrozen and 0 or (P.wheelAV[physical] or 0))*sign,pose)
      end
    end
  end
  P.setObjectBasis=setObjectBasis
  return P
end
return M
