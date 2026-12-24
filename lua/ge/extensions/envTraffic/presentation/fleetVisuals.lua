-- Render-only PM ownership, pose interpolation, LOD and transform delivery.
-- Does not own traffic AI, collisions, spawn routing or native workers.
local M={}
local startup=require("envTraffic/diagnostics/ambientStartup")
local core=require("envTraffic/physics/geRuntime")
local V=core.V
local resources=require("envTraffic/fleet/vehicleResources")
local ambientDamage=require("envTraffic/fleet/ambientDamage")
local vehicleMaterials=require("envTraffic/presentation/materials")
local lampVisuals=require("envTraffic/presentation/lamps")
local hybridNative=require("envTraffic/presentation/hybridNative")
local carLicensePlates=require("envTraffic/presentation/carLicensePlates")
local customCarSkin=require("envTraffic/presentation/customCarSkin")
local rearRigidAxle=require("envTraffic/presentation/rearRigidAxle")
local sceneFolders=require("envTraffic/presentation/sceneFolders")
local pmMaterialFirst=require("envTraffic/presentation/pmMaterialFirst")
local nightLighting=require("envTraffic/presentation/timeOfDay")
local spotlights=require("envTraffic/presentation/spotlights")
local spotlightCameraRadius=require("envTraffic/config/vluaSpotlightCameraRadius")
local spotlightFrustumMargin=require("envTraffic/config/vluaSpotlightFrustumMargin")
local source2DFX=require("envTraffic/presentation/source2DFXLights")
local tankTurret=require("envTraffic/presentation/tankTurret")
local glow=require("envTraffic/presentation/vehicleLighting")
local lod=require("envTraffic/presentation/lod")
local rateTiers=require("envTraffic/presentation/rateTiers")
local stationaryGate=require("envTraffic/presentation/stationaryGate")
local transformGate=require("envTraffic/presentation/transformGate")
local finalPresentationFilter=require("envTraffic/presentation/finalFilter")
local handoffTimeline=require("envTraffic/presentation/handoffTimeline")
local profiler=require("envTraffic/diagnostics/profiler")
local poseTrace=require("envTraffic/diagnostics/poseTrace")
local TAG="EnvTrafficSAFleet"
local PHYSICS_DT=1/30
local function safeDelete(obj)
  if obj then pmMaterialFirst.forget(obj);pcall(function() obj:delete() end) end
end
local function clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end
local cars={}
local backendMode="vlua"
local backendClock=0
local rawWorkerPhysicsPresentation=false -- independent render-only A/B switch
local accumulator=0
local visualRevealFrames=0
-- Short initial camera-visible render sequence. Stage geometry only;
-- physics/car positions, collision and navigation are NEVER teleported.
-- Phase 1 draws PM detail + damage; phase 2 draws the native distance
-- shell; phase 3 draws VLO-only meshes for three frames before restoring PMs.
local fleetWarmupState='idle' -- idle | pending | visible | done
local fleetWarmupPhase='none'  -- none | detail | shell | vlo | returned
local fleetWarmupPhaseFrames=0
local fleetWarmupCars=0
local fleetWarmupObjects=0
local fleetWarmupFrames=0
local fleetWarmupHasVlo=false
local FLEET_WARMUP_SHELL_FRAMES=3
local FLEET_WARMUP_VLO_FRAMES=3
local visualExperimentMode="hybrid" -- strict: missing hybrid assets abort; no silent legacy PMs
local TRAFFIC_LOD_RADIUS=100.0
local NATIVE_SHELL_SQ=50*50
local FAR_SIM_DT=1/20
local WHEEL_DETAIL_RADIUS=TRAFFIC_LOD_RADIUS
local presentationClock=0
local presentationResumePending=false
-- A paused camera can cross a car's frustum boundary even though simulation and
-- ordinary presentation clocks are frozen. Refresh only on actual transitions.
local pausedFrustumEntries=0
local pausedFrustumExits=0
local lightingAdmitted=0
local lightingCulled=0
local lightingResumed=0
local pausedCameraState=nil -- scalars, not engine-owned mutable vectors
local presentationCameras={count=0,complete=false}
local lodBodyWrites=0
local lodLampWrites=0
local lodWheelWrites=0
local lodSkippedBodyWrites=0
local lodSkippedWheelWrites=0
local lodUnchangedBodyWrites=0
local lodUnchangedWheelWrites=0
local transformGateEnabled=true -- toggle to A/B-test the cost of redundant engine transform submissions
local lodFrozenCars=0
local lodFarVisibleCars=0
local lodFarCars=0
local lod25HzCars=0
local lod10HzCars=0
local cameraUncappedCars=0
local lodDistanceSource="none"
local stationarySampleStride=0
local visualTraceActive=false -- capture-only per-car probes; no timer calls while off
local wheelDetailReference="camera" -- camera, with player fallback
local function basisQuaternionAxes(r,f,u)
  local m00,m01,m02=r.x,f.x,u.x
  local m10,m11,m12=r.y,f.y,u.y
  local m20,m21,m22=r.z,f.z,u.z
  local x,y,z,w
  local tr=m00+m11+m22
  if tr>0 then
    local q=math.sqrt(tr+1)*2; w=0.25*q; x=(m21-m12)/q; y=(m02-m20)/q; z=(m10-m01)/q
  elseif m00>m11 and m00>m22 then
    local q=math.sqrt(1+m00-m11-m22)*2; w=(m21-m12)/q; x=0.25*q; y=(m01+m10)/q; z=(m02+m20)/q
  elseif m11>m22 then
    local q=math.sqrt(1+m11-m00-m22)*2; w=(m02-m20)/q; x=(m01+m10)/q; y=0.25*q; z=(m12+m21)/q
  else
    local q=math.sqrt(1+m22-m00-m11)*2; w=(m10-m01)/q; x=(m02+m20)/q; y=(m12+m21)/q; z=0.25*q
  end
  local l=math.sqrt(x*x+y*y+z*z+w*w)
  if l<1e-10 then return 0,0,0,1 end
  return x/l,y/l,z/l,w/l
end

local function setObjectBasis(obj,pos,xAxis,yAxis,zAxis)
  if not obj then return end
  local qx,qy,qz,qw=basisQuaternionAxes(xAxis,yAxis,zAxis)
  obj:setPosRot(pos.x,pos.y,pos.z,-qx,-qy,-qz,qw)
end

-- A cache records only transforms that actually reached the engine, never the
-- most recent computed pose. Thus sub-threshold motion accumulates until visible.
local function publishObjectBasis(obj,previous,pos,xAxis,yAxis,zAxis,force)
  if transformGateEnabled and not transformGate.changed(previous,pos,xAxis,yAxis,force) then
    return previous,false
  end
  setObjectBasis(obj,pos,xAxis,yAxis,zAxis)
  return transformGate.capture(previous,pos,xAxis,yAxis),true
end


local function publishFleetLamp(lamp,pos,x,y,z,force)
  local previous,written=publishObjectBasis(lamp.obj,lamp.last,pos,x,y,z,force)
  lamp.last=previous
  if written then lodLampWrites=lodLampWrites+1 end
end

local function newProceduralObject(name,submeshes,owner,kind,detail)
  local old=scenetree.findObject(name)
  if old then safeDelete(old) end
  local obj=createObject("ProceduralMesh")
  if not obj then error("createObject(ProceduralMesh) failed for "..name) end
  obj:registerObject(name)
  obj.canSave=false
  sceneFolders.add(owner,kind or 'Body',obj,detail)
  obj:setHidden(true)
  pmMaterialFirst.create(obj,name,submeshes)
  obj:setScale(vec3(1,1,1))
  return obj
end

local function visualModeTransformsActive()
  return visualExperimentMode=="hybrid"
end

local function createCarVisual(car,assets)
  local priorYaw=car._tankTurret and car._tankTurret.yaw
  local priorPitch=car._tankTurret and car._tankTurret.pitch
  car._twoDFXKey=car._twoDFXKey or ('fleet_'..tostring(car.id))
  car.visuals={}
  car._ambientClosureVisuals={}
  car.body=nil
  car.wheelVisuals={}
  if visualExperimentMode=="simulation" then return end
  car.sceneFolder=car.sceneFolder or sceneFolders.createVehicle(car.vehicleModel)

  local hybrid=assets.hybrid
  if not hybrid then
    error('STRICT HYBRID: '..tostring(car.vehicleModel)..' missing compiled hybrid geometry; reconvert vehicle')
  end
  car._hybridEnabled=true
  -- Ambient map/model textures survive fleet destruction; nonambient cars
  -- retain their individually owned plate lifecycle.
  if not car._plateGenerationAttempted then
    car._plateGenerationAttempted=true
    if customCarSkin.hasPlate(hybrid) then
      local owner,plate,err
      if car._ambientPlateCache then
        plate,err=carLicensePlates.prepareAmbient(car.vehicleModel,car.id)
      else
        owner=carLicensePlates.new(car.id)
        plate,err=owner.prepare(car.vehicleModel)
      end
      if plate then
        car._licensePlateOwner=owner
        car.licensePlate=plate
      else
        if owner then owner.release() end
        log('W',TAG,'VLua '..tostring(car.id)..' license plate render failed: '..tostring(err))
      end
    end
  end
  if not car.paintColors then car.paintColors=vehicleMaterials.randomColors(car.vehicleDef) end
  if not car.paintColors then
    local rgb=hybrid.fixedPaintRGB
    car.paintColors={rgb,rgb}
  end
  for _,slot in ipairs(hybrid.nativePaintSlots or {}) do
    if not car.paintColors[slot] then car.paintColors[slot]=hybrid.fixedPaintRGB end
  end
  local plain=assets.body
  car.lamps={}
  if #plain==0 then error('no non-lamp body geometry for '..tostring(car.vehicleModel)) end
  local colored=nil
  for i=1,#plain do
    local section=plain[i]
    local material=resources.createColorMaterial(car,section.source)
    if material then
      if not colored then colored={};for j=1,#plain do colored[j]=plain[j] end end
      colored[i]={verts=section.verts,normals=section.normals,uvs=section.uvs,
        faces=section.faces,material=material}
    end
  end
  car.body=newProceduralObject("envTraffic_saFleet_"..car.id.."_body",colored or plain,car.sceneFolder,'Body')
  car._bodyVisible=false
  car._bodyPmVisible=false
  car._hybridDistanceShell=false
  car._hybridVloOnly=false
  car._lastNativeSubmitted=nil
  car._offscreenFrozen=nil; car._lastPresentationFar=nil; car._lastPresentationTier=nil; car._nextPresentationAt=nil
  car._lastBodySubmitted=nil; car._lastWheelsSubmitted={}
  car._lastGeometryPresentedAt=nil;car._presentationMeasuredHz=nil
  stationaryGate.reset(car)
  car.visuals[#car.visuals+1]=car.body
  if assets.tankArticulated then
    car._tankTurret=tankTurret.new(assets.tankArticulated.pivots)
    car._tankTurret.yaw=priorYaw or 0
    car._tankTurret.pitch=priorPitch or 0
    local function colorize(sections)
      local result=nil
      for i,section in ipairs(sections) do
        local material=resources.createColorMaterial(car,section.source)
        if material then
          if not result then result={};for j=1,#sections do result[j]=sections[j] end end
          result[i]={verts=section.verts,normals=section.normals,uvs=section.uvs,
            faces=section.faces,material=material,source=section.source}
        end
      end
      return result or sections
    end
    car._tankMeshes={
      a=newProceduralObject('envTraffic_saFleet_'..car.id..'_tank_turret',
        colorize(assets.tankArticulated.a),car.sceneFolder,'Body','TankTurret'),
      b=newProceduralObject('envTraffic_saFleet_'..car.id..'_tank_cannon',
        colorize(assets.tankArticulated.b),car.sceneFolder,'Body','TankCannon')}
    car.visuals[#car.visuals+1]=car._tankMeshes.a
    car.visuals[#car.visuals+1]=car._tankMeshes.b
    car._hybridArticulatedMeshes={lod50_misc_a=true,lod50_misc_b=true}
  end

  for i=1,3,2 do
    local wheelSections=assets.wheels[i]
    local colored=nil
    for j,section in ipairs(wheelSections) do
      local material=resources.createColorMaterial(car,section.source)
      if material then
        if not colored then colored={};for k=1,#wheelSections do colored[k]=wheelSections[k] end end
        colored[j]={verts=section.verts,normals=section.normals,uvs=section.uvs,faces=section.faces,material=material}
      end
    end
    local obj=newProceduralObject("envTraffic_saFleet_"..car.id.."_wheel_"..i,colored or wheelSections,car.sceneFolder,'Wheels')
    car.wheelVisuals[i]=obj
    car.visuals[#car.visuals+1]=obj
  end
  local rearObj=newProceduralObject('envTraffic_saFleet_'..car.id..'_rear_axle',
    assets.rearAxle,car.sceneFolder,'Wheels','RearRigidAxle')
  car.wheelVisuals[2]=rearObj
  car.visuals[#car.visuals+1]=rearObj
  if assets.middleAxle then
    local middleObj=newProceduralObject('envTraffic_saFleet_'..car.id..'_middle_axle',
      assets.middleAxle,car.sceneFolder,'Wheels','MiddleRigidAxle')
    car.wheelVisuals[5]=middleObj
    car.visuals[#car.visuals+1]=middleObj
  end
  local obj,err=hybridNative.create(car,assets,sceneFolders)
  if not obj then error('Native hybrid actor failed '..car.vehicleModel..': '..tostring(err)) end
  car.visuals[#car.visuals+1]=obj
  local wanted=(assets.middleAxle and 6 or 5)+(car._tankMeshes and 2 or 0)
  if #car.visuals~=wanted then error('STRICT HYBRID: expected '..wanted..' scene objects, got '..#car.visuals) end
  -- Pre-create intact, damaged and all lamp-state meshes for EVERY fleet actor.
  -- Creation is shared by ordinary, reserve, catalog and visual-rebuild paths.
  local ok,reason=ambientDamage.prepare(car,M.createClosureObject,setObjectBasis)
  if not ok then
    log('W',TAG,'Ambient closure PM prewarm failed for '..tostring(car.vehicleModel)..': '..tostring(reason))
  end
  spotlights.prepareFleetCar(car)
  source2DFX.prepare(car._twoDFXKey,car.vehicleDef,car.sceneFolder)
end

local function deleteCarVisual(car,final)
  source2DFX.release(car._twoDFXKey)
  ambientDamage.clear(car)
  if car.nativeComponents then hybridNative.release(car) end
  for i=#(car.visuals or {}),1,-1 do safeDelete(car.visuals[i]); car.visuals[i]=nil end
  car._ambientClosureVisuals=nil
  car._closureWarmupOrigin=nil
  car.body=nil; car.wheelVisuals={}; car.wheelDetailActive=nil;car.lamps=nil;car._lampDetailActive=nil
  car._tankTurret=nil;car._tankMeshes=nil;car._tankVisible=nil;car._hybridArticulatedMeshes=nil
  car._tankLastA=nil;car._tankLastB=nil
  car.nativeComponents=nil;car._hybridEnabled=nil;car._nativeVisible=nil;car._hybridLampState=nil;car._hybridDamage=nil
  car._hybridAxlePos=nil;car._hybridAxleScratch=nil;car._hybridMiddleScratch=nil
  resources.releaseCarMaterials(car)
  if final then
    if car._licensePlateOwner then car._licensePlateOwner.release() end
    car._licensePlateOwner=nil
    car.licensePlate=nil
    car._plateGenerationAttempted=nil
  end
  -- The color belongs to the vehicle, not to a temporary visual object.
  -- Retain it when the fleet recycles or rebuilds visual objects.
  car._bodyVisible=nil; car._lightingEligible=nil; car._presentationSignalNear=nil; car._spotlightBodyPublished=nil; car._offscreenFrozen=nil; car._nextPresentationAt=nil; car._lastPresentationFar=nil; car._lastPresentationTier=nil
  car._lastBodySubmitted=nil; car._lastNativeSubmitted=nil; car._lastWheelsSubmitted=nil
  car._bodyPmVisible=nil;car._hybridDistanceShell=nil;car._hybridVloOnly=nil
  car._lastGeometryPresentedAt=nil;car._presentationMeasuredHz=nil
  stationaryGate.reset(car)
end


local function visualObjectsPerCar()
  if #cars==0 then return 0 end
  local total=0
  for _,car in ipairs(cars) do total=total+#(car.visuals or {}) end
  return total/#cars
end

function M.setVisualExperimentMode(mode)
  mode=tostring(mode or 'hybrid')
  if mode~='hybrid' and mode~='simulation' then
    return false,'STRICT HYBRID: legacy renderer modes disabled in this experiment; use hybrid or simulation'
  end
  if visualExperimentMode==mode then return true,mode end
  visualExperimentMode=mode
  lodBodyWrites=0; lodLampWrites=0; lodWheelWrites=0; lodSkippedBodyWrites=0; lodSkippedWheelWrites=0
  lodUnchangedBodyWrites=0; lodUnchangedWheelWrites=0
  stationaryGate.resetCounters()
  spotlights.clearFleet()
  for _,car in ipairs(cars) do source2DFX.release(car._twoDFXKey) end
  fleetWarmupState='idle';fleetWarmupPhase='none';fleetWarmupPhaseFrames=0
  fleetWarmupCars=0;fleetWarmupObjects=0;fleetWarmupFrames=0;fleetWarmupHasVlo=false
  local ok,err=pcall(function()
    for _,car in ipairs(cars) do
      deleteCarVisual(car)
      if car.assets then createCarVisual(car,car.assets) end
    end
  end)
  hybridNative.sweepCustomSkins()
  if not ok then error(err) end
  visualRevealFrames=visualModeTransformsActive() and 2 or 0
  if visualModeTransformsActive() then M.queueFleetWarmup(cars) end
  log("I",TAG,string.format("visual experiment mode=%s objects/car=%.1f total=%.0f transforms=%s",
    visualExperimentMode,visualObjectsPerCar(),visualObjectsPerCar()*#cars,tostring(visualModeTransformsActive())))
  return true,visualExperimentMode
end

function M.getVisualExperimentMode()
  return visualExperimentMode
end

function M.setTransformGateEnabled(enabled)
  local nextEnabled=(not not enabled)
  if transformGateEnabled==nextEnabled then return true,transformGateEnabled end
  transformGateEnabled=nextEnabled
  lodBodyWrites=0; lodLampWrites=0; lodWheelWrites=0; lodSkippedBodyWrites=0; lodSkippedWheelWrites=0
  lodUnchangedBodyWrites=0; lodUnchangedWheelWrites=0
  for _,car in ipairs(cars) do
    -- Reset published-pose history, but don't disturb physics, AI, visibility,
    -- or model lifetime. First eligible publication after switching is forced.
    car._lastBodySubmitted=nil
    car._tankLastA=nil;car._tankLastB=nil
    car._lastWheelsSubmitted={}
    stationaryGate.reset(car)
    car._lastGeometryPresentedAt=nil;car._presentationMeasuredHz=nil
  end
  return true,transformGateEnabled
end
function M.setRawWorkerPhysicsPresentation(enabled)
  enabled=enabled==true
  if rawWorkerPhysicsPresentation==enabled then return rawWorkerPhysicsPresentation end
  rawWorkerPhysicsPresentation=enabled
  for i=1,#cars do
    local car=cars[i]
    car._finalPresentationFilter=nil
    car._rawPresentationPacketAgeMs=nil
    car._lastBodySubmitted=nil
    car._lastNativeSubmitted=nil
    car._lastWheelsSubmitted={}
    car._nextPresentationAt=0
    handoffTimeline.clearRenderHistory(car)
    stationaryGate.reset(car)
  end
  return rawWorkerPhysicsPresentation
end
function M.isRawWorkerPhysicsPresentation() return rawWorkerPhysicsPresentation end
function M.setStationaryThrottleEnabled(value) return stationaryGate.setEnabled(value) end
function M.setStationaryThrottleThreshold(cm) return stationaryGate.setThreshold(cm) end
function M.setStationaryThrottleThresholdFtS(ft) return stationaryGate.setThresholdFtS(ft) end
function M.setStationaryThrottleHz(hz) return stationaryGate.setRate(hz) end
function M.resetStationaryThrottleCounters() stationaryGate.resetCounters() end

local function renderPoseScratch(car)
  local p=car._renderPoseScratch
  if not p then
    p={pos=V.new(),right=V.new(),forward=V.new(),up=V.new(),
      moveSpeed=V.new(),turnSpeed=V.new(),centreOfMass=V.new(),
      wheelCompression={1,1,1,1},steerAngle=0}
    car._renderPoseScratch=p
  end
  return p
end

local function assignVector(dst,src)
  dst.x,dst.y,dst.z=src.x,src.y,src.z
end


local function buildRenderPose(car)
  local state=car.state
  local pose=renderPoseScratch(car)
  -- Latest completed worker packet, not a projected/reconciled render timeline.
  -- Copying into scratch keeps car.state and worker packet history immutable.
  if rawWorkerPhysicsPresentation and backendMode=='vlua' then
    local packetTime=handoffTimeline.latest(car,pose)
    if packetTime then
      car._rawPresentationPacketAgeMs=math.max(0,backendClock-packetTime)*1000
      if car._poseTraceFocus then poseTrace.meta(car,'worker-raw',nil,packetTime,0) end
      return pose
    end
  end
  -- All VLUA traffic uses ONE presentation
  -- clock and ONE chronological worker history. This avoids switching the render
  -- position between 100 ms delayed worker samples and live GELua state.
  if backendMode=="vlua" and not car.paused then
    local source,alpha,target,ahead=handoffTimeline.render(car,pose,backendClock,car._renderPresentationDt or 0)
    if source then
      -- Continue the existing bounded angular prediction when the next
      -- packet is late; translational prediction already belongs to timeline.
      if ahead and ahead>0 then core.applyTurnSpeed(pose,ahead*50) end
      handoffTimeline.reconcile(car,pose,backendClock,car._renderPresentationDt or 0)
      if car._poseTraceFocus then poseTrace.meta(car,source,alpha,target,ahead) end
      return pose
    end
  end
  assignVector(pose.pos,state.pos);assignVector(pose.right,state.right)
  assignVector(pose.forward,state.forward);assignVector(pose.up,state.up)
  assignVector(pose.moveSpeed,state.moveSpeed);assignVector(pose.turnSpeed,state.turnSpeed)
  assignVector(pose.centreOfMass,state.centreOfMass)
  pose.wheelCompression=nil -- GELua simulation reads physical suspension contacts
  pose.steerAngle=state.effectiveSteerAngle or state.steerAngle or 0
  local aheadSeconds=clamp(accumulator,0,PHYSICS_DT)
  local gtaAhead=aheadSeconds*50
  if gtaAhead>1e-8 and not car.paused and not (rawWorkerPhysicsPresentation and backendMode=='vlua') then
    core.applyMoveSpeed(pose,gtaAhead);core.applyTurnSpeed(pose,gtaAhead)
  end
  if car._poseTraceFocus then poseTrace.meta(car,"gelua",nil,nil,aheadSeconds) end
  return pose
end

local function wheelCenterWorld(car,wheelId,pose)
  local wp=assert(car.wheelLocals and car.wheelLocals[wheelId],'Missing converter wheel position')
  local h=car.state.handling
  local centerZ=wp.z+h.suspensionLowerLimit
  local renderCompression=pose.wheelCompression and pose.wheelCompression[wheelId]
  local c=car.contacts and car.contacts[wheelId]
  if renderCompression~=nil or (c and c.hit and c.compression~=nil) then
    local t=clamp(renderCompression~=nil and renderCompression or c.compression,0,1)
    local contactStartZ=wp.z+h.suspensionUpperLimit
    local contactEndZ=wp.z+h.suspensionLowerLimit-((car.wheelRadii and car.wheelRadii[wheelId]) or assert(car.wheelRadius,'Missing converter wheel radius'))
    centerZ=contactStartZ+(contactEndZ-contactStartZ)*t+((car.wheelRadii and car.wheelRadii[wheelId]) or assert(car.wheelRadius,'Missing converter wheel radius'))
  end
  local out=car._wheelCenterScratch
  if not out then out={{},{},{},{}};car._wheelCenterScratch=out end
  local pt=out[wheelId]
  -- The physical suspension supplies vertical travel; the shared asset
  -- resolver supplies the static visual X/Y mount where the DAE authors it.
  local mount=car.assets and car.assets.visualMounts and car.assets.visualMounts[wheelId] or wp
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  pt.x=p.x+(r.x*mount.x+f.x*mount.y)+u.x*centerZ
  pt.y=p.y+(r.y*mount.x+f.y*mount.y)+u.y*centerZ
  pt.z=p.z+(r.z*mount.x+f.z*mount.y)+u.z*centerZ
  return pt
end

local function setWheelDetailActive(car,active)
  active=(not not active)
  if car.wheelDetailActive==active then return end
  car.wheelDetailActive=active
  if active then car._lastWheelsSubmitted={} end -- force a fresh pose on wheel reappearance
  for i=1,4 do
    local obj=car.wheelVisuals and car.wheelVisuals[i]
    if obj then obj:setHidden(not active) end
  end
  local middle=car.wheelVisuals and car.wheelVisuals[5]
  if middle then middle:setHidden(not active) end
end

local function updateWheelVisual(car,wheelId,pose)
  local obj=car.wheelVisuals and car.wheelVisuals[wheelId]
  if not obj then return end
  local steer=0
  if wheelId==core.WHEEL_FL or wheelId==core.WHEEL_FR then steer=pose.steerAngle or car.state.effectiveSteerAngle or car.state.steerAngle or 0 end
  local cs,ss=math.cos(steer),math.sin(steer)
  local spin=car.wheelSpin[wheelId==5 and 2 or wheelId] or 0
  local c,s=math.cos(spin),math.sin(spin)
  local axes=car._wheelAxesScratch
  if not axes then axes={};car._wheelAxesScratch=axes end
  local out=axes[wheelId]
  if not out then out={{},{},{}};axes[wheelId]=out end
  local xAxis,spunY,spunZ=out[1],out[2],out[3]
  local f,r,u=pose.forward,pose.right,pose.up
  -- Same axis and spin arithmetic as V029X, written into car-owned scratch.
  local wx=-(f.x*cs-r.x*ss);local wy=-(f.y*cs-r.y*ss);local wz=-(f.z*cs-r.z*ss)
  xAxis.x=-(f.x*ss+r.x*cs);xAxis.y=-(f.y*ss+r.y*cs);xAxis.z=-(f.z*ss+r.z*cs)
  spunY.x=wx*c+u.x*s;spunY.y=wy*c+u.y*s;spunY.z=wz*c+u.z*s
  spunZ.x=wx*-s+u.x*c;spunZ.y=wy*-s+u.y*c;spunZ.z=wz*-s+u.z*c
  local previous=car._lastWheelsSubmitted[wheelId]
  local wheelPos=wheelCenterWorld(car,wheelId==5 and 2 or wheelId,pose)
  if car._hybridEnabled and (wheelId==2 or wheelId==5) then
    -- The axle pivots to the unequal rear-wheel suspension heights. V2 only
    -- averaged positions: it discarded the axle's tilt, leaving both wheels
    -- locked parallel to the chassis on uneven ground.
    local other=wheelCenterWorld(car,4,pose)
    local scratch=car._hybridAxleScratch
    if wheelId==5 then
      scratch=car._hybridMiddleScratch
      if not scratch then scratch={{},{},{},{}};car._hybridMiddleScratch=scratch end
    elseif not scratch then scratch={{},{},{},{}};car._hybridAxleScratch=scratch end
    wheelPos,xAxis,spunY,spunZ=rearRigidAxle.basis(wheelPos,other,
      pose.forward,pose.right,spin,scratch)
    if wheelId==5 then
      local offset=tonumber(car.vehicleDef.hybrid.middleAxle.forwardOffsetMeters) or 0
      wheelPos.x=wheelPos.x+pose.forward.x*offset
      wheelPos.y=wheelPos.y+pose.forward.y*offset
      wheelPos.z=wheelPos.z+pose.forward.z*offset
    end
  end
  local stored,written=publishObjectBasis(obj,previous,wheelPos,xAxis,spunY,spunZ,false)
  if written then
    car._lastWheelsSubmitted[wheelId]=stored
    lodWheelWrites=lodWheelWrites+1
  else
    lodUnchangedWheelWrites=lodUnchangedWheelWrites+1
  end
end

local function setBodyVisible(car,visible)
  if not car.body then return end
  -- Logical actor visibility is independent of the PM-to-native 50m switch.
  -- Outside 50m only the existing StaticShape is drawn and transformed.
  local pmVisible=visible and not (car._hybridEnabled and car._hybridDistanceShell)
  if car._bodyPmVisible~=pmVisible then
    car.body:setHidden(not pmVisible)
    car._bodyPmVisible=pmVisible
  end
  local tankVisible=visible and not car._hybridVloOnly
  if car._tankMeshes and car._tankVisible~=tankVisible then
    car._tankMeshes.a:setHidden(not tankVisible)
    car._tankMeshes.b:setHidden(not tankVisible)
    car._tankVisible=tankVisible
  end
  if car._bodyVisible==visible then return end
  car._bodyVisible=visible
  if car._hybridEnabled then hybridNative.show(car,visible) end
  if not visible then lampVisuals.hide(car.lamps) end
end

-- Keep electrical PM visibility responsive even if rigid-pose presentation is
-- throttled. Nothing is touched when the already-visible lamp variant matches
-- its current commanded state; on a transition, use the last published body
-- basis so lamps do not jump ahead of a deliberately held stationary chassis.
local function refreshStationaryLamps(car)
  local lamps=car.lamps
  if not lamps or #lamps==0 or not car._bodyPosScratch or not car._bodyAxesScratch or not car.renderPose then return end
  local needs=false
  local lampDetailVisible=car._bodyVisible==true and car._lampDetailActive==true and not car.disabled
  for i=1,#lamps do
    local l=lamps[i]
    local wanted=(lampDetailVisible and l.state==(l.entry.current or 'off'))
    if l.active~=wanted then needs=true;break end
  end
  if needs then
    local axes=car._bodyAxesScratch
    lampVisuals.present(lamps,lampDetailVisible,car._bodyPosScratch,
      axes[1],axes[2],car.renderPose.up,publishFleetLamp)
    stationaryGate.lampRefresh()
  end
end

-- Every VLua spotlight group uses the camera radius OR its frustum.
-- No player-position or manually-controlled vehicle exceptions.
local function lightingEligible(car,views,distSq,visible)
  if views.count==0 then return false end
  if distSq and distSq<=spotlightCameraRadius.getSquared() then return true end
  local margin=spotlightFrustumMargin.get()
  local s=car.state
  if visible~=nil and margin==0 and car.halfWidth and car.frontExtent and car.rearExtent and car.halfHeight
      and s.right and s.forward and s.up then return visible end
  return lod.lightingVisibleAny(views,car,margin)
end
-- Signal intent is unchanged; presentation uses the nearest camera's 100 ft radius.
local SIGNAL_RANGE_SQ=30.48*30.48
local function updateSignalPresentationRange(car,distSq)
  local near=not (car.parkedStatus and not car.manualControlled)
  if near and not car.manualControlled and distSq then near=distSq<=SIGNAL_RANGE_SQ end
  if car._presentationSignalNear~=near then
    -- Force a material and hybrid state update on the next admitted visit.
    car._hybridSentNight=nil
  end
  car._presentationSignalNear=near
  return near
end
local function setLightingAdmission(car,views,distSq,visible)
  local admitted=lightingEligible(car,views,distSq,visible)
  if admitted and car._lightingEligible==false then
    lightingResumed=lightingResumed+1
    -- Clear the material state cache so the first eligible update cannot
    -- mistakenly assume it already submitted a current brake/blink state.
    car._hybridSentNight=nil
  end
  car._lightingEligible=admitted
  if admitted then lightingAdmitted=lightingAdmitted+1
  else lightingCulled=lightingCulled+1 end
  return admitted
end

-- Public in-game presentation is independent of both AI and the physics tick.
-- No far/offscreen setPosRot, no far wheel transforms, immediate live-pose catch-up.
local function updateCarVisual(car,views,fallback,renderDt,pausedFrustumEntry)
  if visualTraceActive then profiler.visualVisit() end
  local phaseT=visualTraceActive and profiler.timestamp() or nil
  if car._ambientEmergencyPending then
    car._lightingEligible=false
    if car.body then setBodyVisible(car,false) end
    setWheelDetailActive(car,false)
    if car.lamps then lampVisuals.hide(car.lamps) end
    car._offscreenFrozen=true
    stationaryGate.reset(car)
    if phaseT then profiler.visualStage('earlyGate',phaseT) end
    if visualTraceActive then profiler.visualOutcome('emergencyPending') end
    return
  end
  if car.dormant then
    if phaseT then profiler.visualStage('earlyGate',phaseT) end
    if visualTraceActive then profiler.visualOutcome('dormant') end
    return
  end
  if not car.body or not car.state then
    car._lightingEligible=false
    if phaseT then profiler.visualStage('earlyGate',phaseT) end
    if visualTraceActive then profiler.visualOutcome('missingVisualOrState') end
    return
  end
  if phaseT then profiler.visualStage('earlyGate',phaseT);phaseT=profiler.timestamp() end
  local distSq=lod.nearestDistanceSquared(views,car.state.pos,fallback)
  local tier,interval=rateTiers.classify(distSq)
  local far=tier~=0
  if phaseT then profiler.visualStage('lodRules',phaseT);phaseT=profiler.timestamp() end
  local visible
  if far then visible=lod.visibleAny(views,car) end
  if phaseT then profiler.visualStage('visibility',phaseT) end
  local cameraDist=views.complete and distSq or nil
  updateSignalPresentationRange(car,cameraDist)
  local admitted=setLightingAdmission(car,views,cameraDist,visible)
  if admitted then
    local glowT=profiler.begin(false)
    if not car.parkedStatus or car.manualControlled then resources.updateBrakeSignal(car,renderDt) end
    if car._hybridEnabled then hybridNative.update(car,(car._driverHeadlights==nil and nightLighting.night or car._driverHeadlights) and not car.disabled) end
    profiler.finish('fleet.carGlow',glowT,nil,1)
  end
  phaseT=visualTraceActive and profiler.timestamp() or nil
  -- Camera-only radius. Never substitute the player position when camera data
  -- is unavailable. Reuse the tier's squared distance; no extra world query.
  local cameraUncapped=rateTiers.isWithinCameraSphere(cameraDist)
  car._cameraPresentationUncapped=cameraUncapped
  if cameraUncapped then cameraUncappedCars=cameraUncappedCars+1 end
  local distantShell=car._hybridEnabled and distSq~=nil and distSq>=NATIVE_SHELL_SQ
  local shellChanged=car._hybridEnabled and car._hybridDistanceShell~=distantShell and hybridNative.setDistanceShell(car,distantShell)
  local hasVlo=car._hybridEnabled and #car.vehicleDef.hybrid.vloMeshes>0
  local vloOnly=hasVlo and backendMode=='vlua' and lod.vloOnlyAll(views,car,distSq)
  local vloChanged=hasVlo and car._hybridVloOnly~=vloOnly and hybridNative.setVloOnly(car,vloOnly)
  if vloChanged and car._tankMeshes then
    local show=not vloOnly and car._bodyVisible==true
    car._tankMeshes.a:setHidden(not show)
    car._tankMeshes.b:setHidden(not show)
    car._tankVisible=show
  end
  if shellChanged or vloChanged then
    car._hybridDistanceShell=distantShell
    -- Re-entering PM detail MUST publish a fresh body/wheel pose before draw.
    car._lastBodySubmitted=nil
    car._tankLastA=nil;car._tankLastB=nil
    car._lastWheelsSubmitted={}
    car._lastNativeSubmitted=nil
    if distantShell then
      car.body:setHidden(true)
      car._bodyPmVisible=false
    end
  end
  if far then
    lodFarCars=lodFarCars+1
    if tier==1 then lod25HzCars=lod25HzCars+1
    elseif tier==2 then lod10HzCars=lod10HzCars+1 end
  end
  if phaseT then profiler.visualStage('lodRules',phaseT) end
  phaseT=visualTraceActive and profiler.timestamp() or nil
  if car.wheelVisuals and next(car.wheelVisuals)~=nil then
    local detail=not far and not distantShell and visualRevealFrames<=0
    if car.wheelDetailActive~=detail then setWheelDetailActive(car,detail) end
    if far or distantShell then
      lodSkippedWheelWrites=lodSkippedWheelWrites+(car._hybridEnabled and (car.wheelVisuals[5] and 4 or 3) or 4)
    end
  end
  -- All lamp material variants are hidden outside the same 100m camera
  -- sphere as wheels, including the otherwise always-visible OFF variants.
  -- Skipping present() also skips their per-PM setPosRot calls entirely.
  if car._lampDetailActive~=not far then
    car._lampDetailActive=not far
    if far then lampVisuals.hide(car.lamps) end
  end
  if visible==false then
    -- Hiding only on the visibility transition prevents a stale frozen PM from
    -- appearing as a ghost when the camera pans toward its old location.
    if not car._offscreenFrozen or car._bodyVisible~=false or shellChanged or vloChanged then
      setBodyVisible(car,false)
      stationaryGate.reset(car)
      car._offscreenFrozen=true
    end
    lodFrozenCars=lodFrozenCars+1
    lodSkippedBodyWrites=lodSkippedBodyWrites+1
    if car._poseTraceFocus then poseTrace.skip(car,"offscreen") end
    if phaseT then profiler.visualStage('visibility',phaseT) end
    if visualTraceActive then profiler.visualOutcome('offscreenFrozen') end
    return
  end
  if phaseT then profiler.visualStage('visibility',phaseT) end
  phaseT=visualTraceActive and profiler.timestamp() or nil
  if far then lodFarVisibleCars=lodFarVisibleCars+1 end
  local reenter=pausedFrustumEntry or shellChanged or vloChanged or car._offscreenFrozen or car._lastPresentationTier~=tier or car._bodyVisible==false
    or (presentationResumePending and not stationaryGate.isZeroFrozen(car))
  car._offscreenFrozen=false
  -- Check the 2-second displayed-zero timer BEFORE the 25/10 Hz distance
  -- cap, including distant cars. A reveal/tier transition can establish a pose.
  local revealReady=visualRevealFrames<=0 and not reenter
    and not (car.paused and not car._pausePresented)
  stationarySampleStride=stationarySampleStride+1
  local gateT=nil
  if profiler.isEnabled() and stationarySampleStride%16==0 then gateT=profiler.begin(false) end
  local zeroSkip,zeroExited,inZeroTier=false,false,false
  if not pausedFrustumEntry then
    zeroSkip,zeroExited,inZeroTier=stationaryGate.shouldSkipZero(car,revealReady,presentationClock)
  end
  if zeroSkip then
    if gateT then profiler.finish('fleet.stationaryGate.sampled',gateT,nil,1) end
    refreshStationaryLamps(car)
    if car._poseTraceFocus then poseTrace.skip(car,'zero-hz') end
    if phaseT then profiler.visualStage('presentationGate',phaseT) end
    if visualTraceActive then profiler.visualOutcome('zeroHz') end
    return
  end
  -- Publish immediately after 2 seconds at 0 ft/s or when leaving 0 Hz. Normal far
  -- rates and their existing deadlines are otherwise unchanged.
  if far and not pausedFrustumEntry and not reenter and not inZeroTier and not zeroExited
      and presentationClock<(car._nextPresentationAt or 0) then
    if gateT then profiler.finish('fleet.stationaryGate.sampled',gateT,nil,1) end
    lodSkippedBodyWrites=lodSkippedBodyWrites+1
    if car._poseTraceFocus then poseTrace.skip(car,"far-cap") end
    if phaseT then profiler.visualStage('presentationGate',phaseT) end
    if visualTraceActive then profiler.visualOutcome('farRateCap') end
    return
  end
  -- The <=25m camera sphere bypasses ONLY ordinary stationary rate caps.
  -- Zero-speed dwell/freeze was checked ABOVE and still wins universally.
  -- Explicitly clear the stale slow-speed deadline when entering the sphere,
  -- so leaving it can immediately establish a fresh throttled pose.
  local stationarySkip=false
  if not inZeroTier and not pausedFrustumEntry then
    stationarySkip=stationaryGate.shouldSkip(car,presentationClock,
      not cameraUncapped and tier~=2 and revealReady)
  end
  if gateT then profiler.finish('fleet.stationaryGate.sampled',gateT,nil,1) end
  if stationarySkip then
    refreshStationaryLamps(car)
    if car._poseTraceFocus then poseTrace.skip(car,'stationary-cap') end
    if phaseT then profiler.visualStage('presentationGate',phaseT) end
    if visualTraceActive then profiler.visualOutcome('stationaryRateCap') end
    return
  end
  -- Presentation smoothing's dt must reflect *elapsed rendered-pose time*;
  -- otherwise a 10 Hz stationary update is mistakenly smoothed as 60 Hz.
  local effectiveRenderDt=pausedFrustumEntry and 0 or renderDt
  if not pausedFrustumEntry and stationaryGate.isActive(car) and car._lastGeometryPresentedAt then
    effectiveRenderDt=math.max(renderDt,math.min(0.15,presentationClock-car._lastGeometryPresentedAt))
  end
  car._renderPresentationDt=effectiveRenderDt
  if phaseT then profiler.visualStage('presentationGate',phaseT) end
  local poseT=profiler.begin(false)
  local pChild=visualTraceActive and profiler.timestamp() or nil
  local pose=buildRenderPose(car)
  if pChild then profiler.visualStage('poseBuild',pChild) end
  pChild=visualTraceActive and profiler.timestamp() or nil
  if car._poseTraceFocus then poseTrace.before(car,pose,presentationClock,renderDt,backendMode) end
  if pChild then profiler.visualStage('poseTraceBefore',pChild) end
  pChild=visualTraceActive and profiler.timestamp() or nil
  -- One optional final-stage PM filter; all body and wheel writes share this pose.
  -- Never modify the car's authoritative simulation/collision state.
  if not (rawWorkerPhysicsPresentation and backendMode=='vlua') then
    finalPresentationFilter.apply(car,pose,effectiveRenderDt,reenter or (car.paused and not car._pausePresented))
  end
  if pChild then profiler.visualStage('poseFilter',pChild) end
  car._pausePresented=car.paused==true
  profiler.finish('fleet.poseSmoothing',poseT,nil,1)
  phaseT=visualTraceActive and profiler.timestamp() or nil
  car.renderPose=pose
  local bodyPos=car._bodyPosScratch
  if not bodyPos then bodyPos={};car._bodyPosScratch=bodyPos end
  local off=assert(car.bodyVisualZOffset,'Missing converter body visual offset')
  bodyPos.x=pose.pos.x+pose.up.x*off;bodyPos.y=pose.pos.y+pose.up.y*off;bodyPos.z=pose.pos.z+pose.up.z*off
  local axes=car._bodyAxesScratch
  if not axes then axes={{},{}};car._bodyAxesScratch=axes end
  local xAxis,yAxis=axes[1],axes[2]
  xAxis.x=-pose.right.x;xAxis.y=-pose.right.y;xAxis.z=-pose.right.z
  yAxis.x=-pose.forward.x;yAxis.y=-pose.forward.y;yAxis.z=-pose.forward.z
  if phaseT then profiler.visualStage('transformPrep',phaseT) end
  local bodyT=profiler.begin(false)
  local last,written
  if distantShell then
    -- Only the native shape moves in this tier: no PM body/wheel writes.
    last,written=publishObjectBasis(car.nativeComponents,car._lastNativeSubmitted,
      bodyPos,xAxis,yAxis,pose.up,reenter)
    if written then car._lastNativeSubmitted=last;lodBodyWrites=lodBodyWrites+1
    else lodUnchangedBodyWrites=lodUnchangedBodyWrites+1 end
    lodSkippedBodyWrites=lodSkippedBodyWrites+1
  else
    last,written=publishObjectBasis(car.body,car._lastBodySubmitted,bodyPos,
      xAxis,yAxis,pose.up,reenter)
    if written then
      car._lastBodySubmitted=last
      lodBodyWrites=lodBodyWrites+1
      if car._hybridEnabled then
        setObjectBasis(car.nativeComponents,bodyPos,xAxis,yAxis,pose.up)
        car._lastNativeSubmitted=transformGate.capture(car._lastNativeSubmitted,bodyPos,xAxis,yAxis)
      end
    else lodUnchangedBodyWrites=lodUnchangedBodyWrites+1 end
  end
  -- Articulated PMs follow the latest posted vehicle basis at every eligible tier.
  -- Never parent them to the native shell: its baked misc_a/misc_b are hidden.
  if car._tankTurret and car._tankMeshes and not car._hybridVloOnly then
    local ap,ax,ay,az,bp,bx,by,bz,muzzle=tankTurret.pose(
      car._tankTurret,bodyPos,xAxis,yAxis,pose.up)
    local oldA,submittedA=publishObjectBasis(car._tankMeshes.a,
      car._tankLastA,ap,ax,ay,az,reenter)
    local oldB,submittedB=publishObjectBasis(car._tankMeshes.b,
      car._tankLastB,bp,bx,by,bz,reenter)
    car._tankLastA=oldA;car._tankLastB=oldB
    car._tankTurret.muzzleWorld=muzzle
    car._tankTurretPublished=true
  end
  if written then car._spotlightBodyPublished=true end
  profiler.finish('fleet.bodyTransformWrites',bodyT,nil,written and 1 or 0)
  phaseT=visualTraceActive and profiler.timestamp() or nil
  pChild=phaseT
  if car._poseTraceFocus then poseTrace.after(car,pose,bodyPos,last,written,reenter,far,finalPresentationFilter.getMilliseconds(),backendClock) end
  if pChild then profiler.visualStage('poseTraceAfter',pChild) end
  -- 100-500m: 25 Hz, 500m+: 10 Hz. Keep the old
  -- deadline's phase to avoid extra skipped frames at common render cadences.
  -- Entering a different tier, including moving toward the player, publishes
  -- a fresh pose immediately instead of inheriting the old, slower deadline.
  if not pausedFrustumEntry then
    car._nextPresentationAt=rateTiers.nextDeadline(presentationClock,
      car._nextPresentationAt,interval,reenter)
  end
  car._lastPresentationTier=tier
  car._lastPresentationFar=far
  if visualRevealFrames<=0 then setBodyVisible(car,true) end
  if phaseT then profiler.visualStage('postTransform',phaseT) end
  local lampT=profiler.begin(false)
  if not far then
    lampVisuals.present(car.lamps,car._bodyVisible==true and not car.disabled,bodyPos,xAxis,yAxis,pose.up,
      publishFleetLamp)
  end
  profiler.finish('fleet.lampVisualUpdates',lampT,nil,car.lamps and #car.lamps or 0)
  if not far and not distantShell and car.wheelVisuals and next(car.wheelVisuals)~=nil then
    local wheelT=profiler.begin(false)
    if car._hybridEnabled then
      updateWheelVisual(car,1,pose)
      updateWheelVisual(car,3,pose)
      updateWheelVisual(car,2,pose)
      if car.wheelVisuals[5] then updateWheelVisual(car,5,pose) end
    else
      for i=1,4 do updateWheelVisual(car,i,pose) end
    end
    profiler.finish('fleet.wheelVisualUpdates',wheelT,nil,car._hybridEnabled and (car.wheelVisuals[5] and 4 or 3) or 4)
  end
  -- Measured frequency of completed geometric pose updates. The stationary
  -- gate already returned early above, so neither smoothing nor wheel/body
  -- pose writes run on skipped frames. Debug labels expose the realized rate,
  -- while below threshold; no motion/correction override can advance it.
  phaseT=visualTraceActive and profiler.timestamp() or nil
  local lastGeometryAt=car._lastGeometryPresentedAt
  if not pausedFrustumEntry and lastGeometryAt and not reenter then
    local elapsed=presentationClock-lastGeometryAt
    if elapsed>0.0001 then car._presentationMeasuredHz=1/elapsed end
  else
    car._presentationMeasuredHz=nil
  end
  car._lastGeometryPresentedAt=presentationClock
  if phaseT then profiler.visualStage('completion',phaseT) end
  if visualTraceActive then profiler.visualOutcome('presented') end
end
local function appendPresentationSnapshot(s)
  local count=#cars
  local wheelDetailActiveCars=0
  local wheelDetailCars=0
  local lampDetailActiveCars=0
  local lampDetailCars=0
  local bodyTri,wheelTri,estimatedRenderedTriangles=0,0,0
  local visualParts=0
  local farSimulationCars=0
  local closurePrepared,closureReady,closureObjects,closurePreparationMs=0,0,0,0
  for _,car in ipairs(cars) do
    local ac=car._ambientImpactControl
    if ac then
      if ac.prepared then closurePrepared=closurePrepared+1 end
      if ac.renderer.warmup and ac.renderer.warmup.status=='ready' then
        closureReady=closureReady+1
      end
      closureObjects=closureObjects+(ac.renderer.created or 0)
      closurePreparationMs=closurePreparationMs+(ac.renderer.warmup and
        ac.renderer.warmup.preparationMs or 0)
    end
    if car.lamps and #car.lamps>0 then
      lampDetailCars=lampDetailCars+1
      if car._lampDetailActive then lampDetailActiveCars=lampDetailActiveCars+1 end
    end
    if car.wheelVisuals and next(car.wheelVisuals)~=nil then
      wheelDetailCars=wheelDetailCars+1
      if car.wheelDetailActive then wheelDetailActiveCars=wheelDetailActiveCars+1 end
    end
    local a=car.assets or {}
    bodyTri=bodyTri+(a.bodyTriangles or 0)
    wheelTri=wheelTri+(a.wheelTriangles or 0)
    visualParts=visualParts+(a.parts or 0)
    if car.physicsFar then farSimulationCars=farSimulationCars+1 end
    if visualModeTransformsActive() then
      estimatedRenderedTriangles=estimatedRenderedTriangles+(a.bodyTriangles or 0)
        +(car.wheelDetailActive and (a.wheelTriangles or 0) or 0)
    end
  end
  local wheelDetailHiddenCars=wheelDetailCars-wheelDetailActiveCars
  local totalVisualObjects=0
  for _,car in ipairs(cars) do totalVisualObjects=totalVisualObjects+#(car.visuals or {}) end
  local objectsPerCar=count>0 and totalVisualObjects/count or 0
  finalPresentationFilter.snapshot(s)
  handoffTimeline.snapshot(s)
  stationaryGate.snapshot(s)
  s.visualTrianglesPerCar=count>0 and (bodyTri+wheelTri)/count or 0
  s.visualRenderedTrianglesPerCar=visualExperimentMode=="simulation" and 0
    or (count>0 and (bodyTri+wheelTri)/count or 0)
  s.visualParts=count>0 and math.floor(visualParts/count) or 0
  s.visualExperimentMode=visualExperimentMode
  s.visualObjectsPerCar=objectsPerCar
  s.visualObjectCount=totalVisualObjects
  s.fleetWarmupState=fleetWarmupState
  s.fleetWarmupPhase=fleetWarmupPhase
  s.fleetWarmupCars=fleetWarmupCars
  s.fleetWarmupObjects=fleetWarmupObjects
  s.fleetWarmupFrames=fleetWarmupFrames
  s.ambientClosurePrepared=closurePrepared
  s.ambientClosureReady=closureReady
  s.ambientClosureObjects=closureObjects
  s.ambientClosurePreparationMs=closurePreparationMs
  s.lampStateTransitions=glow.getTransitionCount()
  s.lampDetailRadiusMeters=TRAFFIC_LOD_RADIUS
  s.lampDetailCars=lampDetailCars
  s.lampDetailActiveCars=lampDetailActiveCars
  s.lampDetailHiddenCars=lampDetailCars-lampDetailActiveCars
  s.lampSetPosRotCalls=lodLampWrites
  s.runtimeLampMaterialReloads=glow.getRuntimeReloadCount()
  s.visualObjectsHidden=false
  s.visualTransformsActive=visualModeTransformsActive()
  s.wheelDetailRadiusMeters=WHEEL_DETAIL_RADIUS
  s.distanceLodMeters=TRAFFIC_LOD_RADIUS
  s.nativeShellDistanceMeters=50
  s.nativeVloDistanceMeters=150
  s.nativeVloCars=0
  s.nativeShellCars=0
  for _,car in ipairs(cars) do
    if car._hybridDistanceShell then s.nativeShellCars=s.nativeShellCars+1 end
    if car._hybridVloOnly then s.nativeVloCars=s.nativeVloCars+1 end
  end
  s.rawWorkerPhysicsPresentation=rawWorkerPhysicsPresentation
  s.farPhysicsHz=20
  s.nearPhysicsHz=30
  s.farPresentationHz=25
  s.midPresentationHz=10
  s.midPresentationMeters=500
  s.presentation25HzCars=lod25HzCars
  s.presentation10HzCars=lod10HzCars
  s.cameraPresentationExemptionRadiusMeters=25
  s.cameraPresentationUncappedCars=cameraUncappedCars
  s.distanceLodReference=lodDistanceSource
  s.farSimulationCars=farSimulationCars
  s.farPresentationCars=lodFarCars
  s.farVisibleCars=lodFarVisibleCars
  s.frozenPresentationCars=lodFrozenCars
  s.pausedFrustumEntryRefreshes=pausedFrustumEntries
  s.pausedFrustumExitHides=pausedFrustumExits
  s.lightingGateAdmittedVisits=lightingAdmitted
  s.lightingGateCulledVisits=lightingCulled
  s.lightingGateReentries=lightingResumed
  s.bodySetPosRotCalls=lodBodyWrites
  s.wheelSetPosRotCalls=lodWheelWrites
  s.skippedBodySetPosRot=lodSkippedBodyWrites
  s.skippedWheelSetPosRot=lodSkippedWheelWrites
  s.skippedBodySetPosRotUnchanged=lodUnchangedBodyWrites
  s.skippedWheelSetPosRotUnchanged=lodUnchangedWheelWrites
  s.transformGateEnabled=transformGateEnabled
  s.transformPositionEpsilonMeters=transformGate.positionEpsilonMeters
  s.transformRotationEpsilonDegrees=transformGate.rotationEpsilonDegrees
  s.wheelDetailReference=wheelDetailReference
  s.wheelDetailCars=wheelDetailCars
  s.wheelDetailActiveCars=wheelDetailActiveCars
  s.wheelDetailHiddenCars=wheelDetailHiddenCars
  local actualWheelObjects=0
  for _,car in ipairs(cars) do if car.wheelDetailActive then actualWheelObjects=actualWheelObjects+(car._hybridEnabled and (car.wheelVisuals[5] and 4 or 3) or 4) end end
  s.hybridActiveCars=0
  for _,car in ipairs(cars) do if car._hybridEnabled then s.hybridActiveCars=s.hybridActiveCars+1 end end
  s.wheelDetailActiveWheelObjects=actualWheelObjects
  s.wheelDetailHiddenWheelObjects=0
  for _,car in ipairs(cars) do if car.wheelVisuals and not car.wheelDetailActive then s.wheelDetailHiddenWheelObjects=s.wheelDetailHiddenWheelObjects+(car._hybridEnabled and (car.wheelVisuals[5] and 4 or 3) or 4) end end
  s.visualRenderedTrianglesEstimateTotal=estimatedRenderedTriangles
end



-- Editor-only placement uses authoritative state, including frustum-frozen cars.
function M.placeEditorBody(car)
  local s=car.state
  local off=car.bodyVisualZOffset
  setObjectBasis(car.body,
    {x=s.pos.x+s.up.x*off,y=s.pos.y+s.up.y*off,z=s.pos.z+s.up.z*off},
    {x=-s.right.x,y=-s.right.y,z=-s.right.z},
    {x=-s.forward.x,y=-s.forward.y,z=-s.forward.z},s.up)
  car._lastNativeSubmitted=nil
  car._lastBodySubmitted=nil
  car._lastWheelsSubmitted={}
  car._pausePresented=false
  stationaryGate.reset(car)
end

function M.bindCars(ref) cars=ref end
-- Explicit GPU-facing warmup for intact AND damaged closure PMs and lamp states.
-- Do not run physics or call the regular (live) presentation path during staging.
local CLOSURE_WARMUP_FRAMES=4
local function showClosureWarmup(phase,frame)
  for _,car in ipairs(cars) do
    local c=car._ambientImpactControl
    if c and c.prepared and car._closureWarmupOrigin then
      local origin=car._closureWarmupOrigin
      local ids={}
      for id in pairs(c.renderer.parts) do ids[#ids+1]=id end
      table.sort(ids)
      for index,id in ipairs(ids) do
        local part=c.renderer.parts[id]
        local dx=((index-1)%3-1)*2.2
        local dz=(math.floor((index-1)/3)-0.5)*1.8
        local x,y,z=origin.x+dx,origin.y,origin.z+dz
        for variant,obj in pairs(part.objs) do
          if obj then
            obj:setHidden(variant~=phase)
            if variant==phase then obj:setPosRot(x,y,z,0,0,0,1) end
          end
        end
        for _,lamp in ipairs(part.lamps or {}) do
          local states={}
          for state in pairs(lamp.objs) do states[#states+1]=state end
          table.sort(states)
          local wanted=states[((frame-1)%math.max(1,#states))+1]
          for state,obj in pairs(lamp.objs) do
            local visible=lamp.variant==phase and state==wanted
            obj:setHidden(not visible)
            if visible then obj:setPosRot(x,y,z,0,0,0,1) end
          end
        end
      end
    end
  end
end
local function finishClosureWarmup()
  for _,car in ipairs(cars) do
    if car._ambientImpactControl then ambientDamage.markWarm(car) end
    car._closureWarmupOrigin=nil
  end
end
-- Build one visible grid for the complete fleet. The warmup uses existing
-- actors, never allocates replacement meshes or touches their simulation state.
-- In detail frames, PM and native components are separated for damage material
-- visibility. In shell and VLO frames, ALL PMs are fully hidden. Only
-- the existing StaticShape draws, using its actual runtime LOD mesh mask.
local function stageFleetWarmup(camera)
  if startup.active then startup.mark('render.warmup.begin') end
  local count=0
  local maxWidth,maxHeight=0,0
  local hasNativeShell=false
  local hasVlo=false
  for _,car in ipairs(cars) do
    if car.visuals and #car.visuals>0 then
      count=count+1
      if car._hybridEnabled and car.nativeComponents then
        hasNativeShell=true
        if backendMode=='vlua' and #car.vehicleDef.hybrid.vloMeshes>0 then hasVlo=true end
      end
      -- Fleet creation copies these numeric extents from the validated catalog
      -- definition. Recoercing owned dimensions during warmup is redundant.
      local extent=math.max(car.frontExtent,car.rearExtent,car.halfWidth)
      maxWidth=math.max(maxWidth,extent*2)
      maxHeight=math.max(maxHeight,car.halfHeight*2)
    end
  end
  if count==0 then fleetWarmupState='done';if startup.active then startup.warmupDone() end;return end
  local f,r,u=camera.forward,camera.right,camera.up
  local aspect=math.max(0.5,math.min(4,(camera.tanH or 1)/(camera.tanV or 0.6)))
  local cols=math.max(1,math.ceil(math.sqrt(count*aspect)))
  local rows=math.ceil(count/cols)
  local cellW=hasNativeShell and math.max(14,maxWidth*2+6) or math.max(10,maxWidth+3)
  local cellH=math.max(7,maxHeight+3)
  local halfW=(cols*cellW)*0.5+maxWidth*0.5
  local halfH=(rows*cellH)*0.5+maxHeight*0.5
  local depth=math.max(65,halfW/math.max(0.05,(camera.tanH or 1)*0.75),
    halfH/math.max(0.05,(camera.tanV or 0.6)*0.75))
  local n=0
  local objects=0
  for _,car in ipairs(cars) do
    if car.visuals and #car.visuals>0 then
      local col=n%cols
      local row=math.floor(n/cols)
      local cx=(col-(cols-1)*0.5)*cellW
      local cy=((rows-1)*0.5-row)*cellH
      local wx=camera.pos.x+f.x*depth+r.x*cx+u.x*cy
      local wy=camera.pos.y+f.y*depth+r.y*cx+u.y*cy
      local wz=camera.pos.z+f.z*depth+r.z*cx+u.z*cy
      car._closureWarmupOrigin={x=wx,y=wy,z=wz}
      local subcols=math.max(1,math.ceil(math.sqrt(#car.visuals)))
      local hybridSplit=car._hybridEnabled and car.nativeComponents and cellW*0.25 or 0
      -- Preserve an existing shell state when warmup runs after additional
      -- fleet spawns. It is restored exactly after the final render frame.
      if car._hybridEnabled then
        car._warmupSavedDistanceShell=car._hybridDistanceShell==true
        car._warmupSavedVloOnly=car._hybridVloOnly==true
        hybridNative.setVloOnly(car,false)
        hybridNative.beginRenderWarmup(car,false)
        hybridNative.setDistanceShell(car,false) -- real native->PM transition
      end
      for j,obj in ipairs(car.visuals) do
        if obj then
          local sx,sy=0,0
          if obj==car.nativeComponents then
            sx=hybridSplit
          else
            sx=-hybridSplit
            if obj~=car.body then
              local idx=j-1
              sx=sx+((idx%subcols)-(subcols-1)*0.5)*1.8
              sy=(math.floor(idx/subcols)-(math.ceil(#car.visuals/subcols)-1)*0.5)*1.5
            end
          end
          local h,v=cx+sx,cy+sy
          local x=camera.pos.x+f.x*depth+r.x*h+u.x*v
          local y=camera.pos.y+f.y*depth+r.y*h+u.y*v
          local z=camera.pos.z+f.z*depth+r.z*h+u.z*v
          obj:setPosRot(x,y,z,0,0,0,1)
          obj:setHidden(car._ambientClosureVisuals and car._ambientClosureVisuals[obj] or false)
          objects=objects+1
        end
      end
      n=n+1
    end
  end
  fleetWarmupCars=n
  fleetWarmupObjects=objects
  fleetWarmupHasVlo=hasVlo
  fleetWarmupFrames=1
  fleetWarmupPhase='detail'
  fleetWarmupPhaseFrames=1
  fleetWarmupState='visible'
end

-- Return to ordinary detail after either distance-shell or VLO staging.
local function returnFromDistanceWarmup()
  for _,car in ipairs(cars) do
    if car._hybridEnabled and car.nativeComponents then
      if car._hybridVloOnly then hybridNative.setVloOnly(car,false) end
      hybridNative.setDistanceShell(car,false)
      for _,obj in ipairs(car.visuals or {}) do
        if obj then obj:setHidden(car._ambientClosureVisuals and car._ambientClosureVisuals[obj] or false) end
      end
    end
  end
  fleetWarmupPhase='returned'
  fleetWarmupPhaseFrames=1
end

-- Returns true only once the final PM-return frame has been rendered. Every
-- transition happens before that frame's draw, never twice in one render.
local function advanceFleetWarmup()
  if startup.active then startup.mark('render.warmup.frame',{phase=fleetWarmupPhase,frame=fleetWarmupPhaseFrames}) end
  if fleetWarmupPhase=='detail' then
    -- Force the exact distance LOD mechanism: not just setMeshHidden(false)
    -- while normal shell switching is suppressed. All regular PMs are hidden.
    for _,car in ipairs(cars) do
      if car._hybridEnabled and car.nativeComponents then
        hybridNative.setDistanceShell(car,true)
        for _,obj in ipairs(car.visuals or {}) do
          if obj and obj~=car.nativeComponents then obj:setHidden(true) end
        end
        car.nativeComponents:setHidden(false)
      end
    end
    fleetWarmupPhase='shell'
    fleetWarmupPhaseFrames=1
  elseif fleetWarmupPhase=='shell' then
    if fleetWarmupPhaseFrames<FLEET_WARMUP_SHELL_FRAMES then
      fleetWarmupPhaseFrames=fleetWarmupPhaseFrames+1
    elseif fleetWarmupHasVlo then
      -- VLO material first-draw: use the same native actor and mesh mask as
      -- the runtime VLO tier. No object creation, VLua work, or extra shell.
      for _,car in ipairs(cars) do
        if car._hybridEnabled and car.nativeComponents and #car.vehicleDef.hybrid.vloMeshes>0 then
          hybridNative.setVloOnly(car,true)
        end
      end
      fleetWarmupPhase='vlo'
      fleetWarmupPhaseFrames=1
    else
      returnFromDistanceWarmup()
    end
  elseif fleetWarmupPhase=='vlo' then
    if fleetWarmupPhaseFrames<FLEET_WARMUP_VLO_FRAMES then
      fleetWarmupPhaseFrames=fleetWarmupPhaseFrames+1
    else
      returnFromDistanceWarmup()
    end
  elseif fleetWarmupPhase=='returned' then
    -- Four separate visible frames for intact panels, followed by four for
    -- damaged panels, cycling every attached lamp material state.
    for _,car in ipairs(cars) do
      for _,obj in ipairs(car.visuals or {}) do if obj then obj:setHidden(true) end end
    end
    fleetWarmupPhase='closureIntact'
    fleetWarmupPhaseFrames=1
    showClosureWarmup('ok',1)
  elseif fleetWarmupPhase=='closureIntact' then
    if fleetWarmupPhaseFrames<CLOSURE_WARMUP_FRAMES then
      fleetWarmupPhaseFrames=fleetWarmupPhaseFrames+1
      showClosureWarmup('ok',fleetWarmupPhaseFrames)
    else
      fleetWarmupPhase='closureDamaged'
      fleetWarmupPhaseFrames=1
      showClosureWarmup('dam',1)
    end
  elseif fleetWarmupPhase=='closureDamaged' then
    if fleetWarmupPhaseFrames<CLOSURE_WARMUP_FRAMES then
      fleetWarmupPhaseFrames=fleetWarmupPhaseFrames+1
      showClosureWarmup('dam',fleetWarmupPhaseFrames)
    else
      return true
    end
  end
  fleetWarmupFrames=fleetWarmupFrames+1
  return false
end

local function finishFleetWarmup(completed)
  if completed then finishClosureWarmup() end
  for _,car in ipairs(cars) do
    for _,obj in ipairs(car.visuals or {}) do
      if obj then obj:setHidden(true) end
    end
    if car._tankMeshes then car._tankVisible=nil;car._tankLastA=nil;car._tankLastB=nil end
    if car._hybridEnabled then
      if car._warmupSavedDistanceShell~=nil then
        hybridNative.setDistanceShell(car,car._warmupSavedDistanceShell)
      end
      hybridNative.endRenderWarmup(car)
      hybridNative.setVloOnly(car,car._warmupSavedVloOnly)
      car._warmupSavedDistanceShell=nil
      car._warmupSavedVloOnly=nil
    end
    car._bodyVisible=false
    car._bodyPmVisible=false
    car._nativeVisible=false
    car._lightingEligible=false
    car.wheelDetailActive=false
    car._lampDetailActive=false
    car._offscreenFrozen=true
    car._nextPresentationAt=nil
    car._lastBodySubmitted=nil
    car._lastNativeSubmitted=nil
    car._lastWheelsSubmitted={}
    for _,lamp in ipairs(car.lamps or {}) do lamp.active=false;lamp.last=nil end
  end
  fleetWarmupPhase='none'
  fleetWarmupPhaseFrames=0
  fleetWarmupHasVlo=false
  fleetWarmupState='done'
  if completed and startup.active then startup.warmupDone() end
end

function M.queueFleetWarmup(ref)
  -- Initial and rebuilt renderers receive the same complete warmup; recycled
  -- traffic retains its already-warmed mesh objects and does not repeat it.
  if not visualModeTransformsActive() or not ref or #ref==0 then return false end
  -- Restore any interrupted staging before queuing a fresh initial grid.
  if fleetWarmupState=='visible' then finishFleetWarmup(false) end
  fleetWarmupState='pending'
  fleetWarmupPhase='none';fleetWarmupPhaseFrames=0
  fleetWarmupCars=0;fleetWarmupObjects=0;fleetWarmupFrames=0;fleetWarmupHasVlo=false
  return true
end

function M.isFleetWarmupVisible() return fleetWarmupState=='visible' end
function M.fleetWarmupSnapshot()
  return {state=fleetWarmupState,phase=fleetWarmupPhase,
    phaseFrames=fleetWarmupPhaseFrames,cars=fleetWarmupCars,
    objects=fleetWarmupObjects,frames=fleetWarmupFrames}
end

function M.hideEmergency(car)
  if not car then return end
  ambientDamage.hide(car)
  -- A pending owner handoff can take multiple ticks. Immediately hide all
  -- component PMs without modifying the underlying physics ownership.
  for _,obj in ipairs(car.visuals or {}) do if obj then obj:setHidden(true) end end
  car._bodyVisible=false;car.wheelDetailActive=false;car._lampDetailActive=false
  if car.lamps then lampVisuals.hide(car.lamps) end
  car._offscreenFrozen=true
  stationaryGate.reset(car)
end
function M.hideDormant(car)
  ambientDamage.hide(car)
  if car and car.body then setBodyVisible(car,false) end
  if car then
    setWheelDetailActive(car,false)
    if car.lamps then lampVisuals.hide(car.lamps) end
    car._lampDetailActive=false
    car._offscreenFrozen=true
    car._lastBodySubmitted=nil;car._lastWheelsSubmitted={}
    stationaryGate.reset(car)
    car._lightingEligible=false
    if car._nativeVisible then hybridNative.show(car,false) end
    source2DFX.hide(car._twoDFXKey)
  end
end
function M.createClosureObject(car,name,sections,kind,detail)
  local obj=newProceduralObject(name,sections,car.sceneFolder,kind,detail)
  car.visuals[#car.visuals+1]=obj
  car._ambientClosureVisuals=car._ambientClosureVisuals or {}
  car._ambientClosureVisuals[obj]=true
  return obj
end
M.createCarVisual=createCarVisual
M.deleteCarVisual=deleteCarVisual
function M.setHybridDamage(car,id,damaged) return hybridNative.setDamage(car,id,damaged) end
function M.prepareReveal() visualRevealFrames=visualModeTransformsActive() and 2 or 0 end
function M.reset()
  visualRevealFrames=0
  presentationClock=0
  presentationResumePending=false
  stationaryGate.setSimulationPaused(false)
  lodBodyWrites=0;lodLampWrites=0;lodWheelWrites=0;lodSkippedBodyWrites=0;lodSkippedWheelWrites=0
  lodUnchangedBodyWrites=0;lodUnchangedWheelWrites=0
  lodFrozenCars=0;lodFarVisibleCars=0;lodFarCars=0
  lod25HzCars=0;lod10HzCars=0;cameraUncappedCars=0
  pausedFrustumEntries=0;pausedFrustumExits=0;pausedCameraState=nil
  lightingAdmitted=0;lightingCulled=0;lightingResumed=0
  stationaryGate.resetCounters()
  fleetWarmupState='idle';fleetWarmupPhase='none';fleetWarmupPhaseFrames=0
  fleetWarmupCars=0;fleetWarmupObjects=0;fleetWarmupFrames=0;fleetWarmupHasVlo=false
end
function M.bodyWrites() return lodBodyWrites end
function M.wheelWrites() return lodWheelWrites end
function M.appendSnapshot(s) return appendPresentationSnapshot(s) end
-- Frustum entry/exit are the ONLY presentation events allowed during a global
-- simulation pause. No pose construction or transform writes occur on the
-- intervening paused render frames. The movement/clock/AI/LOD pacing is frozen.
local function presentPausedFrustumTransitions()
  if not visualModeTransformsActive() or visualRevealFrames>0
      or fleetWarmupState=='pending' or fleetWarmupState=='visible' then return end
  local views=presentationCameras
  lod.collectCameras(views)
  if views.count==0 then
    if pausedCameraState~=false then
      spotlights.updateFleet(cars,nil,false,false,presentationClock)
      pausedCameraState=false
    end
    return
  end
  -- Compare only the displayed views' scalar projection state while paused.
  -- No fleet traversal until a camera, layout or lighting setting changes.
  local cache=pausedCameraState or {}
  local radius,margin=spotlightCameraRadius.get(),spotlightFrustumMargin.get()
  local changed=cache.count~=views.count or cache.complete~=views.complete
    or cache.radius~=radius or cache.margin~=margin
  cache.count,cache.complete,cache.radius,cache.margin=views.count,views.complete,radius,margin
  for i=1,views.count do
    local cam=views[i]
    local p,f,r,u=cam.pos,cam.forward,cam.right,cam.up
    local j=(i-1)*14
    if cache[j+1]~=p.x or cache[j+2]~=p.y or cache[j+3]~=p.z
      or cache[j+4]~=f.x or cache[j+5]~=f.y or cache[j+6]~=f.z
      or cache[j+7]~=r.x or cache[j+8]~=r.y or cache[j+9]~=r.z
      or cache[j+10]~=u.x or cache[j+11]~=u.y or cache[j+12]~=u.z
      or cache[j+13]~=cam.tanH or cache[j+14]~=cam.tanV then
      changed=true
      cache[j+1],cache[j+2],cache[j+3]=p.x,p.y,p.z
      cache[j+4],cache[j+5],cache[j+6]=f.x,f.y,f.z
      cache[j+7],cache[j+8],cache[j+9]=r.x,r.y,r.z
      cache[j+10],cache[j+11],cache[j+12]=u.x,u.y,u.z
      cache[j+13],cache[j+14]=cam.tanH,cam.tanV
    end
  end
  pausedCameraState=cache
  if not changed then return end
  for i=1,#cars do
    local car=cars[i]
    if car and car.body and car.state and not car.dormant and not car._ambientEmergencyPending then
      local distSq=lod.nearestDistanceSquared(views,car.state.pos)
      local tier=rateTiers.classify(distSq)
      local inFrustum
      if tier~=0 then inFrustum=lod.visibleAny(views,car) end
      local visible=tier==0 or inFrustum
      local previous=car._pausedFrustumVisible
      car._pausedFrustumVisible=visible
      car._spotlightBodyPublished=false
      local hybrid=car._hybridEnabled and not car._hybridParked
      local hasVlo=hybrid and #car.vehicleDef.hybrid.vloMeshes>0
      local shouldVlo=hasVlo and backendMode=='vlua' and lod.vloOnlyAll(views,car,distSq)
      local shell=hybrid and distSq~=nil and distSq>=NATIVE_SHELL_SQ
      if visible and (previous==false or car._offscreenFrozen or car._bodyVisible==false
          or car._lastPresentationTier~=tier
          or (hybrid and car._hybridDistanceShell~=shell)
          or (hasVlo and car._hybridVloOnly~=shouldVlo)) then
        -- One pose publication on admission or detail transition; no clock advance.
        updateCarVisual(car,views,nil,0,true)
        if previous==false then pausedFrustumEntries=pausedFrustumEntries+1 end
      else
        local wasNear,wasLit=car._presentationSignalNear,car._lightingEligible
        updateSignalPresentationRange(car,distSq)
        local admitted=setLightingAdmission(car,views,distSq,inFrustum)
        if visible then
          if admitted and (wasNear~=car._presentationSignalNear or wasLit==false) then
            if not car.parkedStatus or car.manualControlled then resources.updateBrakeSignal(car,0) end
            if car._hybridEnabled then hybridNative.update(car,(car._driverHeadlights==nil and nightLighting.night or car._driverHeadlights) and not car.disabled) end
            refreshStationaryLamps(car)
          end
        elseif previous==true or car._bodyVisible==true then
          setBodyVisible(car,false)
          setWheelDetailActive(car,false)
          if car._lampDetailActive then lampVisuals.hide(car.lamps);car._lampDetailActive=false end
          car._offscreenFrozen=true
          pausedFrustumExits=pausedFrustumExits+1
        end
      end
    end
  end
  -- One non-simulating light refresh on an actual paused camera change:
  -- lights are positioned using cached render poses after visible entrants
  -- publish their one-frame geometry, and offscreen lights are disabled.
  local spotT=profiler.begin(false)
  spotlights.updateFleet(cars,nil,nightLighting.night,true,presentationClock)
  for _,car in ipairs(cars) do
    if not car.dormant then
      source2DFX.update(car._twoDFXKey,car.renderPose,car.bodyVisualZOffset,0,
        car._lightingEligible~=false and car._bodyVisible==true and not car._hybridVloOnly and not car.dormant and not car.disabled,views)
    end
  end
  profiler.finish('fleet.spotlightUpdates',spotT,nil,#cars)
end

function M.present(dtReal,dtSim,mode,clock,simulationCarry)
  backendMode=mode
  backendClock=clock
  accumulator=simulationCarry
  -- BeamNG provides zero simulation delta while the global simulation is
  -- paused, even as render frames and real time continue. Do not build poses,
  -- set PM transforms, reveal, advance dwell/deadlines or update spotlights.
  -- Keep this gate above warmup, per-car LOD and presentation writes.
  local wasPaused=stationaryGate.isSimulationPaused()
  local paused=dtSim<=0
  stationaryGate.setSimulationPaused(paused)
  if paused then
    presentPausedFrustumTransitions()
    return
  end
  if wasPaused then
    pausedCameraState=nil
    -- Discard pause-only visibility tracking, not the existing real-time
    -- presentation deadlines. Next pause observes fresh entry/exit edges.
    for i=1,#cars do cars[i]._pausedFrustumVisible=nil end
  end
  presentationResumePending=wasPaused
  presentationClock=presentationClock+math.max(0,tonumber(dtReal) or tonumber(dtSim) or 0)
  -- New objects are revealed only after their current pose has been published.
  if visualRevealFrames>0 then visualRevealFrames=visualRevealFrames-1 end
  local vt,vg=profiler.begin(true)
  local sampledCameras=false
  if fleetWarmupState=='visible' then
    if not advanceFleetWarmup() then
      profiler.finish('fleet.renderVisuals',vt,vg,#cars)
      return -- retain staged geometry until the next actual render frame
    end
    finishFleetWarmup(true)
  elseif fleetWarmupState=='pending' and visualRevealFrames<=0 and visualModeTransformsActive() then
    lod.collectCameras(presentationCameras)
    sampledCameras=true
    if presentationCameras.complete then
      stageFleetWarmup(presentationCameras[1])
      profiler.finish('fleet.renderVisuals',vt,vg,#cars)
      return -- first detail frame: retain positions until the next render
    end
  end
  -- Hidden experiment modes intentionally do *zero* pose construction and *zero*
  -- setPosRot calls. This isolates the residual cost of merely keeping registered
  -- ProceduralMesh SceneObjects alive while hidden. Simulation mode follows the
  -- same no-transform path but owns no ProceduralMesh objects at all.
  if visualModeTransformsActive() then
    local setupT=profiler.begin(false)
    local views=presentationCameras
    if not sampledCameras then lod.collectCameras(views) end
    local ref,refKind,fallback
    if views.complete then
      ref,refKind=views[1].pos,"camera"
    elseif not views.split and views.count==0 then
      fallback,refKind=lod.distanceReference()
      ref=fallback
    else
      refKind="none"
    end
    wheelDetailReference=refKind
    lodDistanceSource=refKind
    lodFrozenCars=0; lodFarVisibleCars=0; lodFarCars=0
    lod25HzCars=0; lod10HzCars=0;cameraUncappedCars=0
    stationaryGate.startFrame()
    poseTrace.choose(cars,ref,presentationClock)
    profiler.finish('fleet.renderSetup',setupT,nil,#cars)
    visualTraceActive=profiler.visualBeginFrame()
    local carT=profiler.begin(false)
    for _,car in ipairs(cars) do
      car._spotlightBodyPublished=false
      car._tankTurretPublished=false
      if car._tankTurret then tankTurret.step(car._tankTurret,dtSim) end
      updateCarVisual(car,views,fallback,dtReal,false)
      if car._tankTurret and not car._tankTurretPublished and car._tankMeshes and car._tankVisible and car.renderPose
          and car._bodyPosScratch and car._bodyAxesScratch and not car._offscreenFrozen then
        local x,y=car._bodyAxesScratch[1],car._bodyAxesScratch[2]
        local ap,ax,ay,az,bp,bx,by,bz,muzzle=tankTurret.pose(
          car._tankTurret,car._bodyPosScratch,x,y,car.renderPose.up)
        car._tankLastA=select(1,publishObjectBasis(car._tankMeshes.a,car._tankLastA,ap,ax,ay,az,false))
        car._tankLastB=select(1,publishObjectBasis(car._tankMeshes.b,car._tankLastB,bp,bx,by,bz,false))
        car._tankTurret.muzzleWorld=muzzle
      end
      -- Swinging closures are independent of the chassis rate gate.
      local impact=car._ambientImpactControl
      if not car.dormant and impact and car.nativeComponents
          and (impact.swing.count>0 or impact.renderer.active>0 or next(impact.renderer.bouncing)) then
        local pose=car.renderPose or car.state
        local bodyPos=car._bodyPosScratch
        if pose and bodyPos then
          ambientDamage.present(car,impact,pose,bodyPos,setObjectBasis)
        end
      end
    end
    local carDt=profiler.finish('fleet.carVisualUpdates',carT,nil,#cars)
    profiler.visualFinishFrame(carDt)
    local spotT=profiler.begin(false)
    spotlights.updateFleet(cars,nil,nightLighting.night,true,presentationClock)
    for _,car in ipairs(cars) do
      if not car.dormant then
        source2DFX.update(car._twoDFXKey,car.renderPose,car.bodyVisualZOffset,dtSim,
          car._lightingEligible~=false and car._bodyVisible==true and not car._hybridVloOnly and not car.dormant and not car.disabled,views,fallback)
      end
    end
    profiler.finish('fleet.spotlightUpdates',spotT,nil,#cars)
  else
    local spotT=profiler.begin(false)
    spotlights.updateFleet(cars,nil,false,false)
    for _,car in ipairs(cars) do source2DFX.hide(car._twoDFXKey) end
    profiler.finish('fleet.spotlightUpdates',spotT,nil,0)
  end
  profiler.finish("fleet.renderVisuals",vt,vg,#cars)
  presentationResumePending=false
end

function M._installStartupTiming(C)
  C.wrap(M,'createCarVisual','presentation.fleetVisuals.createCarVisual',false)
  C.wrap(M,'present','GE.wait.fleetPresentation',startup.primaryPending)
  C.wrap(M,'deleteCarVisual','presentation.fleetVisuals.deleteCarVisual',false)
  C.wrap(M,'createClosureObject','presentation.fleetVisuals.createClosureObject',false)
  C.wrap(M,'hideDormant','presentation.fleetVisuals.hideDormant',false)
  C.wrap(M,'queueFleetWarmup','presentation.fleetVisuals.queueFleetWarmup',false)
  C.wrap(M,'prepareReveal','presentation.fleetVisuals.prepareReveal',false)
  C.wrap(M,'reset','presentation.fleetVisuals.reset',false)
  C.bind('presentation.fleetVisuals.newProceduralObject',newProceduralObject,function(f) newProceduralObject=f end,false,function(_,_,_,kind,detail) return detail or kind end)
  -- Capture-only phase tracking records the phase actually staged for the next draw.
  local function phaseHook(name,fn,set)
    C.bind(name,fn,function(timed)
      if timed==fn then set(fn);return end
      set(function(...)
        local result=timed(...)
        startup.renderPhase(fleetWarmupState=='visible' and (fleetWarmupPhase..':'..fleetWarmupPhaseFrames) or fleetWarmupState)
        return result
      end)
    end,true)
  end
  phaseHook('presentation.fleetVisuals.stageFleetWarmup',stageFleetWarmup,function(f) stageFleetWarmup=f end)
  phaseHook('presentation.fleetVisuals.advanceFleetWarmup',advanceFleetWarmup,function(f) advanceFleetWarmup=f end)
  phaseHook('presentation.fleetVisuals.finishFleetWarmup',finishFleetWarmup,function(f) finishFleetWarmup=f end)
  C.bind('presentation.fleetVisuals.showClosureWarmup',showClosureWarmup,function(f) showClosureWarmup=f end,false)
  C.bind('presentation.fleetVisuals.finishClosureWarmup',finishClosureWarmup,function(f) finishClosureWarmup=f end,false)
  C.bind('presentation.fleetVisuals.returnFromDistanceWarmup',returnFromDistanceWarmup,function(f) returnFromDistanceWarmup=f end,false)
end
return M
