--
-- This extension owns only GTA SA procedural traffic and the manual GTA SA car.
-- It does not enumerate, classify, hide, move, clone, collide with, or otherwise
-- modify level scenery. Environment/world-prop ownership belongs elsewhere.

local M = {}
local TAG = "EnvTraffic"
M.hasEllexiumSupport=require("envTraffic/manual/cameraAttachment").hasEllexiumSupport

local pmMaterialFirst=require("envTraffic/presentation/pmMaterialFirst")
M.pmCollision=require("envTraffic/presentation/pmCollision")
local cosmeticsGizmo=require('envTraffic/ui/cosmeticsGizmo')
local saBrick = require("envTraffic/manual/manualVehicle")
local manualCapture=require("envTraffic/diagnostics/manualCollisionCapture")
local worldCapture=require("envTraffic/diagnostics/worldCollisionCapture")
local carrierCapture=require('envTraffic/diagnostics/carrierCapture')
local aircraftCaptureTimer=0
local saHeli = require("envTraffic/manual/manualHelicopter")
local saPlane = require("envTraffic/manual/manualAirplane")
local saHover = require("envTraffic/manual/manualHovercraft")
local saBoat = require("envTraffic/manual/manualBoat")
local boatAssets=require("envTraffic/catalog/boatAssets")
local aircraftAssets=require("envTraffic/catalog/aircraftAssets")
local geLua=require("envTraffic/manual/geLuaRegistry")
local materialMotionBlur=require("envTraffic/presentation/materialMotionBlur")
M.onMaterialMotionBlurAcquire=materialMotionBlur.onMaterialMotionBlurAcquire
local controlCarrier=require('envTraffic/manual/controlCarrier')
local missionVehicle=require('envTraffic/manual/missionVehicle')
M.dragOpponentDial=require('envTraffic/manual/dragOpponentDial')
local walkingEntry=require('envTraffic/manual/walkingEntry')
local inputLimiterSettings=require('envTraffic/config/inputLimiterSettings')
local rolloverSettings=require('envTraffic/config/rolloverSettings')
local helicopterControlForces=require('envTraffic/config/helicopterControlForces')
local groundControls=require('envTraffic/manual/groundControls')
local nativeVehicles=require("envTraffic/manual/nativeVehicles")
local managedAI=require("envTraffic/ai/managedVehicles")
local vehicleCycler=require("envTraffic/manual/vehicleCycler")
local heliSpawnModel=nil
local planeSpawnModel=nil
local hoverSpawnModel=nil
local boatSpawnModel=nil
local saFleet = require("envTraffic/fleet/core")
local trafficWorkers=require('envTraffic/bridge/workerBridge')
local playerAtlasCollision=require('envTraffic/bridge/playerAtlasCollision')
M.liveTriangleDebug=require('envTraffic/diagnostics/liveTriangleDebug') -- opt-in, GE-only
local crashSnapshot=require('envTraffic/diagnostics/crashSnapshot')
local predictionSettings=require('envTraffic/config/predictionSettings')
local configStorage=require('envTraffic/config/storage')
local bodySlidingSettings=require('envTraffic/physics/bodySlidingSettings')
local gearPlacementSettings=require('envTraffic/config/gearPlacementSettings')
local aircraftEngineRegions=require('envTraffic/physics/aircraftEngineRegions')
local handlingTuning=require('envTraffic/config/handlingTuning')
local wheelSizing=require('envTraffic/config/wheelSizing')
local boatHandlingTuning=require('envTraffic/config/boatHandlingTuning')
local aircraftWaterTuning=require('envTraffic/config/aircraftWaterTuning')
local manualPhysics=require('envTraffic/physics/geRuntime')
local hybridNative = require("envTraffic/presentation/hybridNative")
local licensePlates=require("envTraffic/presentation/carLicensePlates")
local nightLighting = require("envTraffic/presentation/timeOfDay")
-- Water particle definitions are native scene/mission resources, not persistent
-- Lua singletons. Keep both presentation systems under one mission lifetime.
local boatParticles=require('envTraffic/presentation/boatParticles')
local particleTime=require('envTraffic/presentation/particleTime')
local waterVehicleEffects=require('envTraffic/presentation/waterVehicleEffects')
local heliRotorWash=require('envTraffic/presentation/heliRotorWash')
local heliGroundWash=require('envTraffic/presentation/heliGroundWash')
local heliGroundSettings=require('envTraffic/config/heliGroundWashSettings')

local spotlights = require("envTraffic/presentation/spotlights")
local vluaSpotlightCameraRadius=require("envTraffic/config/vluaSpotlightCameraRadius")
local vluaSpotlightFrustumMargin=require("envTraffic/config/vluaSpotlightFrustumMargin")
local profiler = require("envTraffic/diagnostics/profiler")
local radiusDebug = require("envTraffic/diagnostics/radiusDebug")
local aircraftComponents=require("envTraffic/diagnostics/aircraftComponents")
local tankSettings=require("envTraffic/config/tankTurretSettings")
local missileSettings=require("envTraffic/config/aircraftMissileSettings")
local gunSettings=require("envTraffic/config/aircraftMachineGunSettings")
local missileDiscovery=require("envTraffic/catalog/discovery")
local missileAppearance=require("envTraffic/config/aircraftMissileAppearance")
local missileVisuals=require("envTraffic/presentation/missileVisuals")
local gunAppearance=require("envTraffic/config/aircraftGunAppearance")
local gunImpactEffects=require("envTraffic/config/aircraftGunImpactEffects")
local gunImpactParticles=require("envTraffic/presentation/gunImpactParticles")
local gunVisuals=require("envTraffic/presentation/gunVisuals")
local missileSfx=require("envTraffic/audio/missileSfx")
local gunSfx=require("envTraffic/audio/gunSfx")
local gunAudioSettings=require("envTraffic/audio/gunAudioSettings")
local tankAudioSettings=require("envTraffic/audio/tankAudioSettings")
local tankShell=require('envTraffic/physics/tankShell')
local explosionBody=require('envTraffic/physics/explosionBody')
explosionBody.setVluaContact(saFleet.explosionContact)
local destructionVfxSettings=require('envTraffic/config/destructionVfxSettings')
local destructionVfx=require('envTraffic/presentation/destructionVfx')
local registeredDebris=require('envTraffic/physics/generalFragmentManager')
local vehicleGrabber=require('envTraffic/ui/vehicleGrabber')
local roadWidthViewer = require("envTraffic/diagnostics/roadWidthViewer")
local terraEnvironment=require("envTraffic/bridge/terraEnvironment")
local nativeAudio = require("envTraffic/audio/geLuaCarriers")
local ambientAudio = require("envTraffic/audio/ambientCarrierPool")
local ambientStart={frames=0}
local ambientStartup=require('envTraffic/diagnostics/ambientStartup')
local collisionSfx=require("envTraffic/audio/collisionSfx")
local skidSfx=require("envTraffic/audio/skidSfx")
local terrainSfx=require("envTraffic/audio/terrainSfx")
local terrainSfxSettings=require("envTraffic/audio/terrainSfxSettings")
local scrapeSfx=require("envTraffic/audio/scrapeSfx")
local customSfx=require("envTraffic/audio/customVehicleSfx")
local customSfxSettings=require("envTraffic/audio/customSfxSettings")
local ambientHonkTimer=0
-- R resets one native carrier; Reset All resets the control and traffic carriers together.
local RESET_ALL_BURST_SECONDS=0.25
local RESET_ALL_COOLDOWN_SECONDS=0.9
local resetAllTimer=hptimer()
local resetCandidateKind=nil
local resetCandidateAt=0
local lastResetAllAt=-math.huge
local resetAllPending=false
-- Native Reset uses one shared sequence for every GELua type.
local carrierSwitchPending=nil
local carrierSpawnProbe=nil
local carrierCameraRebind=nil
local CARRIER_SWITCH_TIMEOUT=4
local CARRIER_CAMERA_REBIND_SECONDS=2.5
local function requestCarrierSwitch(id)
  if missionVehicle.active() then return end
  if controlCarrier.isEntering() or geLua.count()==0 then return end
  carrierSwitchPending={id=id,age=0}
  carrierCameraRebind=nil
end
local function considerCarrierSpawn(id)
  local v=be:getObjectByID(id)
  if v and v:getJBeamFilename()=='envtrafficcontrol' then
    if missionVehicle.active() then missionVehicle.requestRebind(id)
    else carrierSpawnProbe={id=id,age=0} end
  elseif controlCarrier.contains(id) then
    controlCarrier.setRecoveryInputEnabled(false)
  end
end
local recoveryTimer=hptimer()
local recoveryOffer=nil
local RECOVERY_REPEAT_SECONDS=2
local RECOVERY_MESSAGE='Recovered in place. Press Reset again within 2 seconds to return to the last recovery point.'
local RECOVERY_HOME_MESSAGE='Press Reset again within 2 seconds to return home.'
local function clearRecoveryOffer()
  if recoveryOffer then ui_message('',0,'envTrafficRecoveryRepeat') end
  recoveryOffer=nil
end
local function clearResetBurst()
  clearRecoveryOffer()
  resetCandidateKind=nil
  resetCandidateAt=0
  lastResetAllAt=-math.huge
  resetAllPending=false
end
local function observeCarrierReset(id)
  local kind
  if controlCarrier.contains(id) then kind=1
  elseif trafficWorkers.onNativeReset(id) then kind=2
  else return end
  local now=resetAllTimer:stop()/1000
  if resetAllPending or now-lastResetAllAt<RESET_ALL_COOLDOWN_SECONDS then return end
  if resetCandidateKind and resetCandidateKind~=kind
     and now-resetCandidateAt<=RESET_ALL_BURST_SECONDS then
    resetAllPending=true
    lastResetAllAt=now
    resetCandidateKind=nil
  else
    resetCandidateKind=kind
    resetCandidateAt=now
  end
end
local primaryFireHeld=false
local secondaryFireHeld=false
local primaryFireDebug=false
local primaryFireRepeatCount=0
function M.saPrimaryFireDebug(enabled)
  primaryFireDebug=enabled==true
  primaryFireRepeatCount=0
  log('I',TAG,'Primary fire diagnostics '..(primaryFireDebug and 'enabled' or 'disabled'))
  return primaryFireDebug
end
local function primaryTrace(stage,selected,detail)
  if not primaryFireDebug then return end
  local cameraAttached=false
  if selected then
    if selected.kind=='car' then
      cameraAttached=controlCarrier.isSelected()
    else
      cameraAttached=selected.instance.isCameraAttached()
    end
  end
  log('I',TAG,string.format('PRIMARY_%s selected=%s kind=%s camera=%s carrier=%s held=%s %s',
    stage,selected and selected.id or 'nil',selected and selected.kind or 'nil',
    cameraAttached,controlCarrier.isSelected(),primaryFireHeld,tostring(detail or '')))
end
local skidmarks=require("envTraffic/presentation/skidmarks")
local tireSmoke=require("envTraffic/presentation/tireSmoke")
local tireSmokeSettings=require("envTraffic/config/tireSmokeSettings")
local surfaceDust=require("envTraffic/presentation/surfaceDust")
local surfaceDustSettings=require("envTraffic/config/surfaceDustSettings")
local skidmarksSettings=require("envTraffic/config/skidmarkSettings")
local collisionAudioSettings=require("envTraffic/audio/collisionSettings")
local damagedPartsSettings=require("envTraffic/config/damagedPartsSettings")
local driverFocus = require("envTraffic/traffic/driverFocus")
local population = require("envTraffic/traffic/populationManager")
-- Local fleet-only time acceleration. Does NOT alter engine/player physics or
-- profiler's real elapsed time; worker receives the multiplier separately.
local trafficSimulationSpeed=1
local debugShortcutMode=0
local DEBUG_SHORTCUT_MODES={
  'Traffic debug',
  'Collision sphere ownership',
  'Draw aircraft components',
  'Preview Generated Part Spheres',
  'Draw Damage Hulls',
  'Draw DFF Dummy markers and names',
  'Show Entire Navigation Graph',
  'AI Navigation Debug'
}

local function debugShortcutStatus()
  local selected=geLua.selected()
  local aircraft=aircraftComponents.getStatus(selected and selected.instance,selected and selected.kind) or {}
  local manual=saBrick.getSnapshot() or {}
  local sensors=manual.damageSensors or {}
  local roads=roadWidthViewer.getSnapshot() or {}
  return {aircraft=aircraft,sensors=sensors,roads=roads}
end

local function setTrafficDebugEnabled(wanted)
  if saFleet.isDebugEnabled()~=wanted then saFleet.toggleDebug() end
  return saFleet.isDebugEnabled()
end

local function setRoadGraphDebugEnabled(wanted)
  if wanted then
    roadWidthViewer.setEnabled(true)
    roadWidthViewer.setNearby(false)
    roadWidthViewer.setAll(true)
  else
    roadWidthViewer.setAll(false)
    roadWidthViewer.setNearby(false)
    roadWidthViewer.setEnabled(false)
  end
end

local function clearDebugShortcutModes()
  setTrafficDebugEnabled(false)
  aircraftComponents.setOwnership(false)
  aircraftComponents.setEnabled(false)
  aircraftComponents.setGenerated(false)
  saBrick.setDamageSensorDebug(false)
  saFleet.setDebugDummiesEnabled(false)
  setRoadGraphDebugEnabled(false)
  managedAI.setDebug(false)
end

local function debugShortcutNotify(index)
  local total=#DEBUG_SHORTCUT_MODES
  local title='EnvTraffic debug mode'
  local msg
  if index==0 then
    msg='Normal\n'..tostring(total)..' debug modes available'
  else
    local remaining=total-index
    msg=DEBUG_SHORTCUT_MODES[index]..'\n'..tostring(remaining)..' debug mode'..(remaining==1 and '' or 's')..' left before normal'
  end
  if type(ui_message)=='function' then ui_message(title..'\n'..msg,5,'envTrafficDebugMode')
  else log('I',TAG,title..' | '..msg:gsub('\n',' | ')) end
end

-- Selected vehicle only directs the audio UI. Carriers belong to their spawn IDs.
local function syncManualAudio()
  local e=geLua.selected()
  return nativeAudio.select(e and e.kind=='car' and e.id)
end

local function logI(msg)
  log("I", TAG, msg)
end
local function sweepStalePlateMaps()
  local deleted,failed=licensePlates.cleanupStaleFiles()
  if deleted>0 or failed>0 then
    logI(string.format('Cleaned %d stale license plate PNG maps from /temp (%d failed)',deleted,failed))
  end
end

local tankCameraAimHeld=false
local trafficCamera={carId=nil,previousCam=nil,previousFree=false,error=nil}
local remoteView
local previewLineOnlyAttached=false
-- Only a camera-attached AND driver-controlled EnvTraffic vehicle inherits
-- native-player range semantics. Mere inspector camera preview does not.
local function getProceduralDriverFocus()
  if trafficCamera.carId and saFleet.getManualControlId()==trafficCamera.carId then
    local car=saFleet.getControlledDriverFocus(trafficCamera.carId)
    if car then return car,'traffic' end
  end
  local plane=geLua.selected()
  if plane and (plane.kind=='plane' or plane.kind=='hovercraft' or plane.kind=='boat') and plane.instance.isCameraAttached() then
    local focus=plane.instance.getDriverFocus()
    if focus then return focus,plane.kind end
  end
  if saHeli.isCameraAttached() then
    local heli=saHeli.getDriverFocus()
    if heli then return heli,'helicopter' end
  end
  if saBrick.isCameraAttached() then
    local car=saBrick.getDynamicCollisionCar()
    if car then return car,'manual car' end
  end
  return nil
end
driverFocus.setProvider(getProceduralDriverFocus)
local function updatePreviewLineFilter()
  saFleet.setDebugPreviewCarFilter(previewLineOnlyAttached and trafficCamera.carId)
end
local function detachTrafficCamera(restore)
  if not trafficCamera.carId then return false end
  trafficCamera.carId=nil
  saFleet.setPopulationProtectedCar(nil)
  updatePreviewLineFilter()
  if restore then
    pcall(function()
      if trafficCamera.previousFree and commands and commands.setFreeCamera then
        commands.setFreeCamera()
      else
        if commands and commands.setGameCamera then commands.setGameCamera() end
        if trafficCamera.previousCam and core_camera and core_camera.setByName then
          core_camera.setByName(0,trafficCamera.previousCam,true)
        end
      end
    end)
  end
  trafficCamera.previousCam=nil
  trafficCamera.previousFree=false
  return true
end

function M.getRemoteViewAnchor()
  if remoteView and not commands.isFreeCamera() and core_camera.getActiveCamName()=='ellexiumOrbit' then
    return remoteView.kind,remoteView.id
  end
end
function M.getRemoteViewAimLock()
  if remoteView then return remoteView.aimLock==true end
end
function M.toggleRemoteViewAimLock()
  if not remoteView then return false end
  remoteView.aimLock=not remoteView.aimLock
  return remoteView.aimLock
end
local function installCameraTargetHook()
  local function remoteAimPosition(viewedEntry,viewedTarget)
    if not remoteView.aimLock then return nil end
    if remoteView.drivenNativeId then
      local v=be:getObjectByID(remoteView.drivenNativeId)
      if v then return v:getSpawnWorldOOBB():getCenter() end
    elseif remoteView.playerKind=='traffic' then
      local target=saFleet.getCameraTarget(remoteView.playerId)
      if target then
        local p,u,h=target.pos,target.up,target.centerHeight
        return {x=p.x+u.x*h,y=p.y+u.y*h,z=p.z+u.z*h}
      end
    else
      local e=geLua.selected()
      local target=e and (e==viewedEntry and viewedTarget or e.instance.getCameraTarget(true))
      if target then
        local p,u,h=target.pos,target.up,target.centerHeight or 0
        return {x=p.x+u.x*h,y=p.y+u.y*h,z=p.z+u.z*h}
      end
    end
  end
  _G.envTrafficGetProceduralCameraTarget = function()
    if missionVehicle.outro() then
      return nil
    end
    if remoteView then
      local target,viewedEntry
      if remoteView.kind=='gelua' then
        viewedEntry=geLua.get(remoteView.id)
        target=viewedEntry and viewedEntry.instance.getCameraTarget(true)
      else
        local v=be:getObjectByID(remoteView.id)
        if v then
          local f,u=v:getDirectionVector(),v:getDirectionVectorUp()
          local vel,p=v:getVelocity(),v:getPosition()
          target={active=true,instanceId=-remoteView.id,kind='envTrafficRemoteNativeView',
            pos={x=p.x,y=p.y,z=p.z},vel={x=vel.x,y=vel.y,z=vel.z},speed=math.sqrt(vel.x*vel.x+vel.y*vel.y+vel.z*vel.z),
            forward={x=f.x,y=f.y,z=f.z},up={x=u.x,y=u.y,z=u.z},right={x=f.y*u.z-f.z*u.y,y=f.z*u.x-f.x*u.z,z=f.x*u.y-f.y*u.x},
            width=remoteView.width,length=remoteView.length,height=remoteView.height,
            centerHeight=0,jbeam=v:getJBeamFilename()}
        end
      end
      if target then
        target.remoteAimPosition=remoteAimPosition(viewedEntry,target)
        return target
      end
      remoteView=nil
    end
    if trafficCamera.carId then
      return saFleet.getCameraTarget(trafficCamera.carId)
    end
    local selected=geLua.selected()
    if selected then return selected.instance.getCameraTarget() end
    return saHeli.getCameraTarget() or saBrick.getCameraTarget()
  end
end

local function removeCameraTargetHook()
  _G.envTrafficGetProceduralCameraTarget = nil
end

-- One ambient audio policy for the standard population.
local standardAmbientAudioEnabled=true
local standardAmbientAudioRadius=50
local function applyAmbientAudioSettings()
  ambientAudio.setRadius(standardAmbientAudioRadius)
  ambientAudio.setEnabled(standardAmbientAudioEnabled)
end
local function ambientAudioSnapshot()
  local o=ambientAudio.snapshot(false)
  o.standardEnabled=standardAmbientAudioEnabled
  o.standardRadius=standardAmbientAudioRadius
  return o
end
function M.saTriangleDebugSetEnabled(v) return M.liveTriangleDebug.setEnabled(v) end
function M.saTriangleCollisionSetEnabled(v) return M.liveTriangleDebug.setCollisionEnabled(v) end
function M.saTriangleDebugSetReference(v) return M.liveTriangleDebug.setReference(v) end
function M.saTriangleDebugSetVectors(v) return M.liveTriangleDebug.setVectors(v) end
function M.saTriangleDebugSetNodes(v) return M.liveTriangleDebug.setNodes(v) end
function M.saTriangleDebugSetNodeDotRadius(v) return M.liveTriangleDebug.setNodeDotRadius(v) end
function M.saTriangleDebugSetThreshold(v) return M.liveTriangleDebug.setThreshold(v) end
function M.getAircraftWaterTuning() return aircraftWaterTuning.snapshot() end
function M.setHelicopterBuoyancyScale(value) return aircraftWaterTuning.set(value) end
function M.getAircraftWaterTuningError() return aircraftWaterTuning.lastError() end
function M.getBoatHandlingTuning() return boatHandlingTuning.snapshot() end
function M.getBoatHandlingTuningError() return boatHandlingTuning.lastError() end
function M.setBoatHandlingTuning(key,value) return boatHandlingTuning.set(key,value) end
function M.resetBoatHandlingTuning() return boatHandlingTuning.reset() end
function M.getWheelSizingMode() return wheelSizing.get() end
function M.getWheelSizingError() return wheelSizing.error() end
function M.setWheelSizingMode(mode)
  local ok,err=wheelSizing.set(mode)
  if not ok then return false,err end
  -- Future spawns use new immutable definitions. Existing cars retain their
  -- old PM geometry and physical radii until naturally recycled or respawned.
  M.refreshVehicleList()
  return true
end
function M.getHandlingTelemetry() return saBrick.getHandlingTelemetry() end
function M.getHandlingTuning() return handlingTuning.snapshot() end
function M.getHandlingTuningError() return handlingTuning.lastError() end
local function applyHandlingTuning()
  manualPhysics.setTuningConfig(handlingTuning.snapshot())
  return saFleet.syncHandlingTuning()
end
function M.setHandlingTuningGlobal(key,value)
  local ok,err=handlingTuning.setGlobal(key,value)
  if ok then applyHandlingTuning() end
  return ok,err
end
function M.setHandlingTuningModel(model,key,value)
  local ok,err=handlingTuning.setModel(model,key,value)
  if ok then applyHandlingTuning() end
  return ok,err
end
function M.clearHandlingTuningModel(model,key)
  local ok,err=handlingTuning.clearModel(model,key)
  if ok then applyHandlingTuning() end
  return ok,err
end
function M.resetHandlingTuningGlobal()
  local ok,err=handlingTuning.resetGlobal()
  if ok then applyHandlingTuning() end
  return ok,err
end
-- Terrain tab is a consumer-facing presentation, not an environment index.
function M.getTerrainSnapshot() return terraEnvironment.snapshot() end
function M.getTerraStatus() return terraEnvironment.getStatus() end
function M.getWaterSnapshot() return terraEnvironment.waterSnapshot() end
function M.reloadWaterIndex() return terraEnvironment.reload('water') end
function M.getWaterAt(x,y,z) return terraEnvironment.waterAt(x,y,z) end
function M.getManualWaterProbe() return saBrick.getWaterProbe() end
function M.reloadTerrainIndex() return terraEnvironment.reload('terrain') end
function M.setTerrainHoleExclusion(v) return terraEnvironment.setEnabled(v) end
function M.getTerrainAt(x,y) return terraEnvironment.getTerrainAt(x,y) end
-- UI-only: query Terra at existing wheel-ground positions, never perform
-- new physics queries or claim the underlying .ter paint is tyre material.
function M.getManualTerrainContacts()
  local contacts=saBrick.getGroundContactDiagnostics()
  local out={}
  if not contacts then return out end
  for i=1,4 do
    local pt=contacts.points[i]
    if pt and pt.hit then
      out[#out+1]={wheel=i,position={pt.x,pt.y,pt.z},
        status=pt.paintStatus,layer=pt.layer,terrain=pt.terrain,material=pt.material,
        surfaceId=pt.surfaceId,surfaceSinkM=pt.surfaceSinkM,source=pt.source,terrainHeight=pt.terrainHeight,
        heightDifference=pt.heightDifference,reason=pt.reason,
        rayZ=pt.rayZ,rayDelta=pt.rayDelta,
        rayObjectClass=pt.rayObjectClass,
        rayObjectId=pt.rayObjectId}
    end
  end
  return out
end
function M.saAircraftComponentsStatus()
  local selected=geLua.selected()
  return aircraftComponents.getStatus(selected and selected.instance,selected and selected.kind)
end
function M.saAircraftDamageTuning() return aircraftComponents.getDamageTuning() end
function M.saAircraftDamageSet(key,value) return aircraftComponents.setDamageTuning(key,value) end
function M.saAircraftDamageReset() return aircraftComponents.resetDamageTuning() end
function M.saAircraftComponentsSetEnabled(v) return aircraftComponents.setEnabled(v) end
function M.saAircraftComponentsSetBounds(v) return aircraftComponents.setBounds(v) end
function M.saAircraftComponentsSetMesh(v) return aircraftComponents.setMesh(v) end
function M.saAircraftComponentsSetOwnership(v) return aircraftComponents.setOwnership(v) end
function M.saAircraftComponentsSetGenerated(v) return aircraftComponents.setGenerated(v) end
function M.saAircraftComponentsSetSpacing(v) return aircraftComponents.setGenerationSpacing(v) end
function M.saAircraftComponentsSetRadius(v) return aircraftComponents.setGenerationRadius(v) end
function M.saAircraftComponentsSetMaxRadius(v) return aircraftComponents.setGenerationMaxRadius(v) end
function M.saAircraftComponentsSetLimit(v) return aircraftComponents.setGenerationLimit(v) end
function M.saAircraftComponentsSetPreviewLimit(v) return aircraftComponents.setGenerationPreviewLimit(v) end
function M.saAircraftComponentsSetPartSpacing(name,v) return aircraftComponents.setPartSpacing(name,v) end
function M.saAircraftDismantle()
  local selected=geLua.selected()
  return aircraftComponents.dismantle(selected and selected.instance,selected and selected.kind)
end
function M.saAircraftRestoreFragments()
  local selected=geLua.selected()
  if not selected or (selected.kind~='plane' and selected.kind~='helicopter') then return false,'Select a spawned aircraft' end
  return aircraftComponents.resetDebris(selected.instance)
end
function M.saAircraftDismantlePart(name)
  local selected=geLua.selected()
  return aircraftComponents.dismantlePart(selected and selected.instance,selected and selected.kind,name)
end
function M.saAircraftRestorePart(name)
  local selected=geLua.selected()
  return aircraftComponents.restorePart(selected and selected.instance,name)
end

function M.setVehicleDisabled(kind,id,value)
  if kind=='gelua' then return geLua.setDisabled(id,value) end
  if kind=='vlua' then return saFleet.setDisabled(id,value) end
  return false,'Unknown vehicle class'
end
function M.setDamageVehicleHealth(kind,id,value)
  if kind=='gelua' then return geLua.setHealth(id,value) end
  if kind=='vlua' then return saFleet.setHealth(id,value) end
  return false,'Unknown vehicle class'
end
function M.explodeDamageVehicle(kind,id,secondary)
  local pos
  if kind=='gelua' then
    local e=geLua.get(id)
    if e then
      local packet=e.instance.getCollisionBridgeState()
      pos=packet and packet.state.pos
    end
  elseif kind=='vlua' then
    pos=saFleet.getExplosionPosition(id)
  end
  if not pos then return false,'Vehicle has no active collision position' end
  local blastId,reason=explosionBody.spawn(pos,false,secondary and 'Heavy' or 'Vehicle',nil,{kind=kind,id=id})
  local spawned=blastId~=nil
  if spawned then
    if kind=='gelua' then
      local e=geLua.get(id)
      geLua.lockExplosion(e,secondary)
      if not secondary and e.kind=='helicopter' and require('envTraffic/config/healthSettings').get().aircraftRotorDetachExplosion==1 then
        e.instance.detachMainRotor(true)
      end
      geLua.setDisabled(id,true)
      if not secondary and (e.kind=='plane' or e.kind=='helicopter') then
        destructionVfx.igniteAircraftBody(id,2)
      end
    else
      saFleet.lockExplosion(id)
    end
  end
  return spawned,reason
end
function M.saCycleDebugShortcut()
  debugShortcutMode=debugShortcutMode+1
  if debugShortcutMode>#DEBUG_SHORTCUT_MODES then debugShortcutMode=0 end
  clearDebugShortcutModes()
  if debugShortcutMode==1 then
    setTrafficDebugEnabled(true)
  elseif debugShortcutMode==2 then
    aircraftComponents.setOwnership(true)
  elseif debugShortcutMode==3 then
    aircraftComponents.setEnabled(true)
  elseif debugShortcutMode==4 then
    aircraftComponents.setGenerated(true)
  elseif debugShortcutMode==5 then
    saBrick.setDamageSensorDebug(true)
  elseif debugShortcutMode==6 then
    saFleet.setDebugDummiesEnabled(true)
  elseif debugShortcutMode==7 then
    setRoadGraphDebugEnabled(true)
  elseif debugShortcutMode==8 then
    managedAI.setDebug(true)
  end
  debugShortcutNotify(debugShortcutMode)
  return debugShortcutMode,debugShortcutMode==0 and 'normal' or DEBUG_SHORTCUT_MODES[debugShortcutMode]
end

function M.getDebugShortcutStatus()
  local s=debugShortcutStatus()
  return {mode=debugShortcutMode,label=debugShortcutMode==0 and 'Normal' or DEBUG_SHORTCUT_MODES[debugShortcutMode],
    trafficDebug=saFleet.isDebugEnabled(),dummies=saFleet.isDebugDummiesEnabled(),aircraft=s.aircraft,sensors=s.sensors,roads=s.roads,navigation=managedAI.isDebug()}
end

function M.toggleControlledVehicleDisabled()
  -- The active driving attachment, not the inspector selection, owns this binding.
  local trafficId=saFleet.getManualControlId()
  if trafficId and trafficCamera.carId==trafficId then
    local rows=saFleet.getAmbientRows()
    for i=1,#rows do
      local row=rows[i]
      if row.id==trafficId then
        return M.setVehicleDisabled('vlua',trafficId,not row.manualDisabled)
      end
    end
  end
  if controlCarrier.isSelected() then
    local selected=geLua.selected()
    if selected then return M.setVehicleDisabled('gelua',selected.id,not selected.disabled) end
  end
  local selected=geLua.selected()
  if selected and selected.instance.isCameraAttached() then
    return M.setVehicleDisabled('gelua',selected.id,not selected.disabled)
  end
  return false,'No controlled EnvTraffic vehicle'
end
function M.refuelDamageVehicle(kind,id)
  if kind=='gelua' then return geLua.refuel(id) end
  return false,'Unknown fuel vehicle kind'
end
function M.getDamageVehicleRows()
  local rows={}
  local manual=geLua.list()
  for i=1,#manual do
    local e=manual[i]
    rows[#rows+1]={kind='gelua',id=e.id,model=e.model or e.kind,
      disabled=e.disabled,manualDisabled=e.manualDisabled,waterDisabled=e.waterDisabled,
      locked=e.locked,health=e.health,fuelRemaining=e.fuelRemaining,fuelCapacity=e.fuelCapacity}
  end
  local traffic=saFleet.getAmbientRows()
  for i=1,#traffic do
    local e=traffic[i]
    rows[#rows+1]={kind='vlua',id=e.id,model=e.model,disabled=e.status=='DISABLED',
      manualDisabled=e.manualDisabled,waterDisabled=e.waterDisabled,
      locked=e.locked,health=e.health}
  end
  return rows
end
function M.getLabTrafficControls()
  local active,count,backend,maximum=saFleet.getLabTrafficControls()
  return active,count,backend,maximum,nightLighting.night
end
function M.getSnapshot(fields)
  local full=fields==nil
  local focusKind,manualSnap
  if full or fields.effectivePlayerSource then local _,kind=driverFocus.active();focusKind=kind end
  if full or fields.saBrick then
    local selectedCar=geLua.selected()
    manualSnap=selectedCar and selectedCar.kind=='car' and selectedCar.instance.getSnapshot()
      or {active=false,headlightsOn=false,foglightsOn=false,indicator='off'}
  end
  return {
    version="V1310",
    trafficSimulationSpeed=trafficSimulationSpeed,
    nativePlayerCollision=(full or fields.nativePlayerCollision) and {atlas=playerAtlasCollision.getStatus(),workers=saFleet.getAtlasCollisionStatus()} or nil,
    triangleDebug=(full or fields.triangleDebug) and M.liveTriangleDebug.status() or nil,
    effectivePlayerSource=(full or fields.effectivePlayerSource) and (focusKind or 'native BeamNG player') or nil,
    spotlights=(full or fields.spotlights) and spotlights.getSnapshot() or nil,
    trafficOnly=true,
    saBrick=manualSnap,
    geLuaVehicles=(full or fields.geLuaVehicles) and geLua.list() or nil,
    geLuaSelectedId=(full or fields.geLuaSelectedId) and geLua.selectedId() or nil,
    geluaControlCarrier=(full or fields.geluaControlCarrier) and controlCarrier.status() or nil,
    vehicleCycler=(full or fields.vehicleCycler) and vehicleCycler.status() or nil,
    heliSpawnModel=heliSpawnModel,
    saPlane=(full or fields.saPlane) and (function()
      local selected=geLua.selected()
      local snap=selected and selected.kind=='plane' and selected.instance.getSnapshot() or
        {active=false,model=planeSpawnModel,cameraEnabled=false}
      snap.catalog=aircraftAssets.catalog('plane')
      snap.nextModel=planeSpawnModel or snap.catalog[1]
      snap.selectedId=selected and selected.kind=='plane' and selected.id
      return snap
    end)() or nil,
    saHover=(full or fields.saHover) and (function()
      local selected=geLua.selected()
      local snap=selected and selected.kind=='hovercraft' and selected.instance.getSnapshot() or
        {active=false,model=hoverSpawnModel,cameraEnabled=false}
      snap.catalog=aircraftAssets.catalog('hovercraft')
      snap.nextModel=hoverSpawnModel or snap.catalog[1]
      snap.selectedId=selected and selected.kind=='hovercraft' and selected.id
      return snap
    end)() or nil,
    saBoat=(full or fields.saBoat) and (function()
      local selected=geLua.selected()
      local snap=selected and selected.kind=='boat' and selected.instance.getSnapshot() or
        {active=false,model=boatSpawnModel,cameraEnabled=false}
      snap.catalog=boatAssets.catalog()
      snap.nextModel=boatSpawnModel or snap.catalog[1]
      snap.selectedId=selected and selected.kind=='boat' and selected.id
      return snap
    end)() or nil,
    terrain=(full or fields.terrain) and terraEnvironment.snapshot() or nil,
    terra=(full or fields.terra) and terraEnvironment.getStatus() or nil,
    worldCapture=(full or fields.worldCapture) and worldCapture.status() or nil,
    presentationAB=(full or fields.presentationAB) and {
      atlasPredictionMs=playerAtlasCollision.getPredictionMs(),
      atlasPredictionMaxDistanceM=playerAtlasCollision.getPredictionMaxDistanceM(),
      atlasGhostShellEnabled=playerAtlasCollision.isGhostShellEnabled(),
      atlasVisualAlignmentEnabled=saFleet.isAtlasVisualAlignmentEnabled(),
      atlasSaSweepEnabled=saFleet.isAtlasSaSweepEnabled(),
      atlasSaSweepScale=saFleet.getAtlasSaSweepScale(),
      atlasSaSweepCurve=saFleet.getAtlasSaSweepCurve(),
      atlasSaSweepSquish=saFleet.getAtlasSaSweepSquish(),
      pairPredictionEnabled=saFleet.isPairPredictionEnabled(),
      atlasGhostShellMarginM=playerAtlasCollision.getGhostShellMarginM(),
      atlasGhostShellHeightChangeM=playerAtlasCollision.getGhostShellHeightChangeM(),
      atlasGhostShellVerticalOffsetM=playerAtlasCollision.getGhostShellVerticalOffsetM(),
      atlasGhostShellGrowthScale=playerAtlasCollision.getGhostGrowthScale(),
      atlasGhostStretchCurve=playerAtlasCollision.getGhostStretchCurve(),
      atlasGhostShellPreviewEnabled=playerAtlasCollision.isGhostPreviewEnabled(),
      atlasGhostShellPreviewSpeedKmh=playerAtlasCollision.getGhostPreviewSpeedKmh(),
      atlasGhostShellPreviewDirection=playerAtlasCollision.getGhostPreviewDirection(),
      atlasGhostShellPreviewDirectionName=playerAtlasCollision.getGhostPreviewDirectionName(),
      atlasGhostShellPreviewInfo=playerAtlasCollision.getGhostPreviewInfo(),
      manualRaw=saBrick.isRawPhysicsPresentation(),
      workerRaw=saFleet.isRawWorkerPhysicsPresentation(),
      poseOverlay=saFleet.isPoseComparisonOverlayEnabled(),
    } or nil,
    saHeli=(full or fields.saHeli) and saHeli.getSnapshot() or nil,
    saFleet=(full or fields.saFleet) and saFleet.getSnapshot() or nil,
    catalogManualCounts=(full or fields.catalogManualCounts) and saFleet.getCatalogManualCounts() or nil,
    profiler=(full or fields.profiler) and profiler.getSnapshot() or nil,
    radiusDebug=(full or fields.radiusDebug) and radiusDebug.getSnapshot() or nil,
    nativeAudio=(full or fields.nativeAudio) and nativeAudio.snapshot() or nil,
    ambientAudio=(full or fields.ambientAudio) and ambientAudioSnapshot() or nil,
  }
end

function M.status()
  local s=M.getSnapshot()
  local fleet=s.saFleet or {}
  local brick=s.saBrick or {}
  local msg=string.format(
    "EnvTraffic V747 traffic-only fleet=%s cars=%d manualCar=%s camera=%s/%s",
    fleet.active and "ACTIVE" or "off",
    fleet.count or 0,
    brick.active and "ACTIVE" or "off",
    brick.cameraEnabled and "attached" or "off",
    tostring(brick.cameraMode or "ellexium")
  )
  logI(msg)
  return msg
end

function M.onClientPostStartMission()
  vehicleCycler.reconcile()
  -- This module can outlive map-owned material registrations. Safe at the
  -- beginning of each new scene; does not enumerate world geometry.
  hybridNative.resetLevelMaterialCache()
  sweepStalePlateMaps()
  terraEnvironment.connect()
  customSfx.prepare()
  collisionSfx.prepare()
  skidSfx.prepare()
  local _,terrainParticleError=surfaceDust.prepare()
  if terrainParticleError then log('W',TAG,'Terrain particle preparation: '..terrainParticleError) end
  scrapeSfx.prepare()
  terrainSfx.prepare()
  skidmarks.clear()
  tireSmoke.prepare()
end

-- Called after every vehicle type has released its scene nodes. A Lua module
-- can remain loaded across mission transitions while native datablocks do not.
-- Reset both particle systems before the next map builds emitters.
local function clearWaterParticleResources(nativeTeardown)
  waterVehicleEffects.reset()
  boatParticles.destroy(nativeTeardown)
  heliRotorWash.destroy()
end

function M.onClientEndMission()
  ambientStart.frames=0;ambientStart.error=nil
  M.dragOpponentDial.clear()
  M.pmCollision.cancel()
  if missionVehicle.getLogging() then missionVehicle.trace('map.end') end
  missionVehicle.clear()
  materialMotionBlur.clear()
  ambientStartup.finish('mission_ended')
  geLua.cancelGrab()
  M._resetPursuit()
  remoteView=nil
  managedAI.clear()
  saFleet.resetParkingSites()
  cosmeticsGizmo.disable()
  clearResetBurst()
  walkingEntry.reset()
  pmMaterialFirst.reset()
  vehicleCycler.reset()
  M.liveTriangleDebug.reset()
  saFleet.finishTrafficReplay('mission_end')
  crashSnapshot.finish('mission_end')
  worldCapture.finish('mission_end')
  if carrierCapture.active() then carrierCapture.stop('mission_end') end
  manualCapture.force('mission_end')
  saFleet.setManualCollisionCapture(false,manualCapture.session())
  detachTrafficCamera(false)
  nativeAudio.destroy()
  ambientAudio.destroy()
  collisionSfx.destroy()
  skidSfx.destroy()
  terrainSfx.destroy()
  scrapeSfx.destroy()
  customSfx.destroy()
  skidmarks.clear()
  aircraftComponents.resetDebris()
  primaryFireHeld=false
  secondaryFireHeld=false
  tankShell.clear()
  -- Native emitters may outlive nodes; server.destroy deletes datablocks after MissionCleanup.
  explosionBody.destroy(true)
  destructionVfx.destroy(true)
  tireSmoke.destroy(true)
  surfaceDust.destroy(true)
  groundControls.destroy()
  geLua.clear()
  controlCarrier.destroy()
  require('envTraffic/manual/controlLegend').reset()
  saBrick.destroy()
  saHeli.destroy()
  saPlane.destroy()
  saHover.destroy()
  saBoat.destroy()
  saFleet.destroy()
  clearWaterParticleResources(true)
  hybridNative.resetLevelMaterialCache()
  hybridNative.cleanupActorScripts()
  sweepStalePlateMaps()
  roadWidthViewer.reset()
  require("envTraffic/traffic/roadPolicy").resetMap()
  terraEnvironment.resetConnection()
end

function M.saExplosionAtCamera(preview)
  local pos=not preview and explosionBody.getPreviewPosition()
  if not pos then
    local p=core_camera.getPosition()
    local forward=core_camera.getForward()
    pos={x=p.x+forward.x*6,y=p.y+forward.y*6,z=p.z+forward.z*6}
  end
  explosionBody.spawn(pos,preview,nil,core_camera.getForward())
  return true
end
function M.saExplosionParticlePreview()
  local pos=explosionBody.getPreviewPosition()
  if not pos then
    local p=core_camera.getPosition()
    local f=core_camera.getForward()
    pos={x=p.x+f.x*6,y=p.y+f.y*6,z=p.z+f.z*6}
  end
  return explosionBody.previewParticles(pos,core_camera.getForward())
end
function M.saExplosionPreviewEnabled() return explosionBody.isPreviewEnabled() end
function M.saExplosionPreviewPlaced() return explosionBody.hasPreview() end
function M.saExplosionPreviewVisible(enabled) explosionBody.setPreviewEnabled(enabled) end
function M.saExplosionClearPreview() explosionBody.clearPreview() end
function M.saExplosionClear() explosionBody.clear() end
function M.saExplosionCount() return explosionBody.count() end

function M.onExtensionLoaded()
  setExtensionUnloadMode("envTrafficShaderAtlas", "manual")
  extensions.load("envTrafficShaderAtlas")
  vehicleCycler.configure({
    native=function(id) return M.nativeVehicleControl(id) end,
    gelua=function(id) return M.geLuaSelect(id) end,
  })
  geLua.setLifecycleHooks({
    afterSpawn=function(e)
      local ok,why=controlCarrier.ensure()
      if ok then customSfx.windInit(e.kind,e.id) end
      return ok,why
    end,
    beforeRemove=function(e)
      M._pursuitRemoved('gelua',e.id)
      if remoteView and remoteView.kind=='gelua' and remoteView.id==e.id then remoteView=nil end
      managedAI.removed('gelua',e.id)
      customSfx.windRelease(e.kind,e.id)
      controlCarrier.forget(e.id)
      destructionVfx.extinguishVehicle('gelua',e.id)
      destructionVfx.extinguishCarSmoke(e.id)
    end,
    onReset=function(e) destructionVfx.extinguishVehicle('gelua',e.id);destructionVfx.extinguishCarSmoke(e.id) end,
    onCarSmoke=function(e) return destructionVfx.carSmoke(e.id) end,
    onCarSmokeStop=function(e) destructionVfx.extinguishCarSmoke(e.id) end,
    onAircraftSmoke=function(e)
      local state=e.instance.getDestructionVfxTarget()
      if state and state.pos then
        return destructionVfx.aircraftSmoke(e.id,state.pos)
      end
    end,
    onAircraftSmokeStop=function(e) destructionVfx.extinguishAircraftSmoke(e.id) end,
    onAircraftCrash=function(e,secondary)
      local ok=M.explodeDamageVehicle('gelua',e.id,secondary)
      if ok then destructionVfx.extinguishAircraftSmoke(e.id) end
    end,
    beforeSelect=function(e)
      remoteView=nil
      return controlCarrier.enter(e,missionVehicle.active())
    end,
    onEmpty=function() controlCarrier.park() end,
  })
  inputLimiterSettings.load()
  rolloverSettings.load()
  helicopterControlForces.load()
  skidmarksSettings.load()
  tireSmokeSettings.load()
  surfaceDustSettings.get()
  collisionAudioSettings.load()
  bodySlidingSettings.setAll(configStorage.readSetting('body_sliding.json') or {})
  customSfxSettings.load()
  local savedAmbientAudio=configStorage.readSetting('ambient_audio.json')
  standardAmbientAudioEnabled=not savedAmbientAudio or savedAmbientAudio.enabled~=false
  applyAmbientAudioSettings()
  population.loadSettings()
  saFleet.refreshVehicleList()
  spotlights.loadSettings()
  local savedDecision=configStorage.readSetting('decision_timing.json')
  if savedDecision and type(savedDecision.percent)=='number' then
    saFleet.setDecisionTimingPercent(savedDecision.percent)
  end
  terraEnvironment.loadSettings()
  local ok,why=terraEnvironment.connect()
  if not ok then log("E",TAG,"Standalone Terra HAL required: "..tostring(why)) end
  handlingTuning.load()
  boatHandlingTuning.load()
  manualPhysics.setTuningConfig(handlingTuning.snapshot())
  saFleet.syncHandlingTuning()
  local settings=predictionSettings.load()
  playerAtlasCollision.setPredictionMs(settings.atlasPredictionMs)
  playerAtlasCollision.setPredictionMaxDistanceM(settings.atlasPredictionMaxDistanceM)
  playerAtlasCollision.setGhostShellEnabled(settings.atlasGhostShellEnabled)
  saFleet.setAtlasVisualAlignmentEnabled(settings.atlasVisualAlignmentEnabled)
  saFleet.setAtlasSaSweepEnabled(settings.atlasSaSweepEnabled)
  saFleet.setAtlasSaSweepScale(settings.atlasSaSweepScale)
  saFleet.setAtlasSaSweepCurve(settings.atlasSaSweepCurve)
  saFleet.setAtlasSaSweepSquish(settings.atlasSaSweepSquish)
  saFleet.setAtlasSaSweepMs(settings.atlasPredictionMs)
  saFleet.setPairPredictionEnabled(settings.pairPredictionEnabled)
  playerAtlasCollision.setGhostShellMarginM(settings.atlasGhostShellMarginM)
  playerAtlasCollision.setGhostShellHeightChangeM(settings.atlasGhostShellHeightChangeM)
  playerAtlasCollision.setGhostShellVerticalOffsetM(settings.atlasGhostShellVerticalOffsetM)
  playerAtlasCollision.setGhostGrowthScale(settings.atlasGhostShellGrowthScale)
  playerAtlasCollision.setGhostStretchCurve(settings.atlasGhostStretchCurve)
  playerAtlasCollision.setGhostPreviewEnabled(false)
  local skinDeleted,skinFailed=hybridNative.resetLevelMaterialCache()
  sweepStalePlateMaps()
  saFleet.setSimulationSpeed(trafficSimulationSpeed)
  local deleted,failed=hybridNative.cleanupActorScripts()
  if deleted>0 or failed>0 then
    logI(string.format('Cleaned %d stale hybrid actor scripts from /temp (%d failed)',deleted,failed))
  end
  if skinDeleted>0 or skinFailed>0 then
    logI(string.format('Cleaned %d stale custom skin materials from /temp (%d failed)',skinDeleted,skinFailed))
  end
  driverFocus.setProvider(getProceduralDriverFocus)
  installCameraTargetHook()
  if geLua.count()>0 then
    local ok,why=controlCarrier.ensure()
    if not ok then log('E',TAG,'Control carrier reconciliation failed: '..tostring(why)) end
  end
  nativeAudio.reconcile(geLua) -- attach any surviving cars during extension reload
  syncManualAudio()
  logI("EnvTraffic V1310 loaded")
end

local function processCarrierSwitch(dt)
  local probe=carrierSpawnProbe
  if probe then
    probe.age=probe.age+dt
    local active=be:getPlayerVehicle(0)
    if active and active:getID()==probe.id and
      active:getJBeamFilename()=='envtrafficcontrol' then
      -- A carrier spawned through our own selection is already assigned.
      local _,kind,targetId=controlCarrier.binding()
      if not (controlCarrier.contains(probe.id) and kind=='gelua' and
        targetId==geLua.selectedId()) then
        requestCarrierSwitch(probe.id)
      end
      carrierSpawnProbe=nil
    elseif probe.age>CARRIER_SWITCH_TIMEOUT then
      carrierSpawnProbe=nil
    end
  end

  local pending=carrierSwitchPending
  if pending then
    pending.age=pending.age+dt
    local active=be:getPlayerVehicle(0)
    if active and active:getID()==pending.id and active:getJBeamFilename()=='envtrafficcontrol' then
      local nearest=geLua.nearestTo(active:getPosition())
      carrierSwitchPending=nil
      if nearest then
        controlCarrier.adoptSelected(active)
        -- Selecting the same GELua target again must reattach its camera too.
        if geLua.selectedId()==nearest.id then geLua.deselect() end
        local ok,reason=M.geLuaSelect(nearest.id)
        if ok then
          carrierCameraRebind={carrierId=active:getID(),targetId=nearest.id,age=0,check=0,
            first=false,late=false}
          log('I',TAG,'Native carrier switch: restored nearest GELua '..nearest.id)
        else
          log('E',TAG,'Native carrier switch: GELua selection failed: '..tostring(reason))
        end
      else
        controlCarrier.adoptSelected(active)
        controlCarrier.park()
      end
    elseif pending.age>CARRIER_SWITCH_TIMEOUT then
      carrierSwitchPending=nil
      log('W',TAG,'Native carrier switch expired without a selected carrier')
    end
  end

  local rebind=carrierCameraRebind
  if not rebind then return end
  rebind.age=rebind.age+dt
  rebind.check=rebind.check+dt
  local active=be:getPlayerVehicle(0)
  if not active or active:getID()~=rebind.carrierId or
    geLua.selectedId()~=rebind.targetId or commands.isFreeCamera() or
    rebind.age>CARRIER_CAMERA_REBIND_SECONDS then
    carrierCameraRebind=nil
    return
  end
  if rebind.check>=0.1 then
    rebind.check=0
    local afterLoad=rebind.age>=1.6 and not rebind.late
    if not rebind.first or afterLoad or core_camera.getActiveCamName()~='ellexiumOrbit' then
      core_camera.setByName(0,'ellexiumOrbit',true)
      log('I',TAG,'Restored ellexiumOrbit after native carrier switch')
    end
    rebind.first=true
    if afterLoad then rebind.late=true end
  end
end

local function updateManualAudio(e,dt)
    if e.kind=='car' then
      local car=e.instance.getTrafficDebugCar()
      customSfx.windStep(e.kind,e.id,car and car.state,dt)
    elseif e.kind=='helicopter' then
      local heliState,heliDescriptor,rx,ry,rz=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,heliState,dt)
      customSfx.helitick(heliState,heliDescriptor,e.id,dt,rx,ry,rz)
    elseif e.kind=='plane' or e.kind=='hovercraft' then
      local planeState,planeDescriptor,anchors=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,planeState,dt)
      customSfx.planeTick(planeState,planeDescriptor,anchors,e.id,dt,e.kind)
    elseif e.kind=='boat' then
      local boatState=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,boatState,dt)
    end
end

function M.onMissionStartWithFade(mission,userSettings)
  if mission.background or missionVehicle.active() then return end
  local inspectorId=saFleet.getManualControlId()
  if inspectorId then M.saTrafficSetManualControl(inspectorId,false) end
  M._releasePursuitCamera(true)
  local transition=missionVehicle.begin(mission,userSettings,controlCarrier.status())
  if not transition then return end
  carrierSwitchPending=nil;carrierSpawnProbe=nil;carrierCameraRebind=nil
  clearResetBurst()
  vehicleCycler.stop()
  controlCarrier.setRecoveryInputEnabled(false)
  if not transition.keepTraffic then
    if missionVehicle.getLogging() then missionVehicle.trace('traffic.stash.before') end
    ambientAudio.releaseAll()
    saFleet.stashForMission()
    if missionVehicle.getLogging() then missionVehicle.trace('traffic.stash.after') end
  end
  missionVehicle.parkHosts()
  if missionVehicle.getLogging() then missionVehicle.trace('entry.complete') end
end

do
  local function yieldForMissionOutro(missionId)
    local transition=missionVehicle.beginOutro(missionId)
    if not transition then return end
    carrierSwitchPending=nil;carrierSpawnProbe=nil;carrierCameraRebind=nil
    primaryFireHeld=false;secondaryFireHeld=false
    M.saTankCameraAimHold(false)
    if missionVehicle.getLogging() then missionVehicle.trace('outro.release.before') end
    groundControls.destroy()
    local entry=transition.id and geLua.get(transition.id)
    if entry then entry.instance.releaseControls() end
    materialMotionBlur.update(0,false)
    if missionVehicle.getLogging() then missionVehicle.trace('outro.release.after') end
  end

  function M.onRaceComplete(result)
    local manager=gameplay_missions_missionManager
    if not manager then return end
    local playerId=be:getPlayerVehicleID(0)
    local state=result.race.states[playerId]
    if state and state.complete then yieldForMissionOutro(manager.getForegroundMissionId()) end
  end

  function M.onMissionAttemptAggregated(attempt,mission)
    if attempt.data and attempt.data.completed==true then yieldForMissionOutro(mission.id) end
  end

  function M.onAnyMissionWillChange(state,mission)
    if state=='stopped' and not mission.background then
      if mission.mgr then M.dragOpponentDial.clear(mission.mgr) end
      yieldForMissionOutro(mission.id)
    end
  end
end

do
  local function missionStarted(missionId)
    local previous,retry=missionVehicle.started(missionId)
    if not retry then return end
    if not previous.keepTraffic then saFleet.stashForMission() end
    local carrierId=be:getPlayerVehicleID(0)
    if missionVehicle.requestRebind(carrierId) then
      -- Outro drops input packets. Renew an existing binding so unchanged
      -- physical axes are republished under a fresh epoch after the retry.
      if controlCarrier.matchesSelectedTarget(carrierId,'gelua',previous.id) then
        controlCarrier.controllerReady(carrierId)
      end
      if missionVehicle.getLogging() then missionVehicle.trace('retry.resumed','target=gelua:%d',previous.id) end
    end
  end
  function M.onAnyMissionChanged(state,mission)
    if state=='started' and not mission.background then missionStarted(mission.id) end
  end
  -- Retry within a flowgraph does not start a new foreground mission.
  -- Its native race-start event is the handback boundary, not a reset event.
  function M.onRaceStarted(result)
    local transition=missionVehicle.outro()
    if not transition or transition.phase~='outro' then return end
    local carrierId=be:getPlayerVehicleID(0)
    if not missionVehicle.ownsCarrier(carrierId) then return end
    local state=result.race.states[carrierId]
    if state and state.active and not state.complete and state.events.raceStarted then
      missionStarted(gameplay_missions_missionManager.getForegroundMissionId())
    end
  end
  function M.onDragRacersSetup(data)
    local transition=missionVehicle.outro()
    if not transition or transition.phase~='outro' or data.context~='activity' then return end
    local carrierId=be:getPlayerVehicleID(0)
    if not missionVehicle.ownsCarrier(carrierId) then return end
    local racer=data.racers[carrierId]
    if not racer or racer.isPlayable~=true or racer.vehicleRemoved or racer.isFinished then return end
    local missionId=gameplay_missions_missionManager.getForegroundMissionId()
    if missionId~=transition.missionId then return end
    local mission=gameplay_missions_missions.getMissionById(missionId)
    if not mission or mission.missionType~='dragStripRace' then return end
    if missionVehicle.getLogging() then missionVehicle.trace('drag.racersSetup','carrier=%d',carrierId) end
    missionStarted(missionId)
  end
end

-- Drag data is initialized synchronously before the mission enters opponent generation.
M.setDragOpponentDial=M.dragOpponentDial.set
function M.onDragDataSet(data)
  if data.context~='activity' or data.dragType~='headsUpRace' then return end
  local carrierId=be:getPlayerVehicleID(0)
  if not missionVehicle.ownsCarrier(carrierId) then return end
  local kind,id=controlCarrier.getDrivingTarget(carrierId)
  if kind~='gelua' then return end
  local entry=geLua.get(id)
  if not entry or entry.kind~='car' then return end
  local missionId=gameplay_missions_missionManager.getForegroundMissionId()
  if not missionId then return end
  local mission=gameplay_missions_missions.getMissionById(missionId)
  if mission and mission.missionType=='dragStripRace' and mission.mgr and mission.mgr.runningState=='running' then
    M.dragOpponentDial.apply(mission.mgr,entry.instance,missionVehicle.getLogging())
  end
end

-- Native placement is consumed by the existing logical placement owner.
local function applyNativeTeleport(onlyPending,force,explicitOnly)
  local kind,id,pose,repair,source=controlCarrier.takeNativeTeleport(onlyPending,force,explicitOnly)
  if not id then return end
  clearRecoveryOffer()
  local ok,why=geLua.teleport(id,pose,repair)
  if not ok then
    log('W',TAG,'Could not teleport EnvTraffic vehicle '..id..': '..tostring(why))
  elseif missionVehicle.getLogging() then
    missionVehicle.trace('placement.applied','source=%s target=%s:%d repair=%s',source,kind,id,tostring(repair))
  end
  return ok,why
end

-- The mission keeps native player selection authoritative. Only restore the exact
-- logical target when BeamNG has selected an EnvTraffic control carrier.
function M._restoreMissionTarget(transition,deferCamera)
  if not transition.id then return false end
  local active=be:getPlayerVehicle(0)
  if not active or active:getJBeamFilename()~='envtrafficcontrol' then return false end
  local activeId=active:getID()
  if activeId~=transition.carrierId and not missionVehicle.requestRebind(activeId) then return false end
  local carrierId,kind,targetId=controlCarrier.binding()
  local sameCarrier=carrierId==activeId
  if not sameCarrier then controlCarrier.adoptSelected(active) end
  local id=transition.id
  local bound=sameCarrier and kind=='gelua' and targetId==id and geLua.selectedId()==id
  if bound then
    if not deferCamera then
      local entry=geLua.get(id)
      if not entry.instance.isCameraAttached() then return entry.instance.setCameraEnabled(true) end
    end
    return true
  end
  if missionVehicle.getLogging() then missionVehicle.trace('target.rebind.before','kind=gelua id=%d oldKind=%s oldId=%s',id,tostring(kind),tostring(targetId)) end
  local ok,why=M.geLuaSelect(id,deferCamera)
  active.playerUsable=true
  if missionVehicle.getLogging() then missionVehicle.trace('target.rebind.after','ok=%s reason=%s',tostring(ok),tostring(why)) end
  if not ok then log('W',TAG,'Mission target restoration failed: '..tostring(why)) end
  return ok
end

function M._advanceMissionTransition(dt)
  local transition,step=missionVehicle.poll(dt,controlCarrier)
  if not transition then return end
  if step=='rebind' then
    if M._restoreMissionTarget(transition) then missionVehicle.resumeCamera(transition) end
    return
  end
  if missionVehicle.getLogging() then missionVehicle.trace(step..'.before') end
  if step=='traffic' then
    saFleet.restoreMissionTraffic()
  elseif step=='target' then
    transition.restored=M._restoreMissionTarget(transition,true)
  elseif step=='teleport' then
    if transition.restored and controlCarrier.matchesSelectedTarget(transition.carrierId,'gelua',transition.id) then
      applyNativeTeleport(false,true)
      local token=missionVehicle.beginFreezeRelease()
      if not controlCarrier.releaseMissionFreeze(token) then missionVehicle.freezeReleased(token,transition.carrierId,false) end
    else transition.restored=false end
  elseif step=='camera' then
    if transition.restored and controlCarrier.matchesSelectedTarget(transition.carrierId,'gelua',transition.id) then
      local entry=geLua.get(transition.id)
      if entry then
        missionVehicle.resumeCamera(transition,entry.instance)
        M._refreshControlLegend(true)
      else
        transition.restored=false
        if missionVehicle.getLogging() then missionVehicle.trace('camera.target.removed') end
      end
    else transition.restored=false end
  elseif step=='finish' then
    local carrierSelected=controlCarrier.isSelected()
    local restored=transition.restored
    if missionVehicle.getLogging() then missionVehicle.trace('finish.after','restored=%s carrierSelected=%s',tostring(restored),tostring(carrierSelected)) end
    missionVehicle.clear()
    if carrierSelected then
      local entry=geLua.selected()
      if entry and controlCarrier.targetType()=='gelua' then
        controlCarrier.syncHome(entry)
        controlCarrier.setRecoveryInputEnabled(true)
      end
    end
    if carrierSelected and not restored then
      local carrierId,_,targetId=controlCarrier.binding()
      if not targetId and carrierId then requestCarrierSwitch(carrierId) end
    end
    return
  end
  if missionVehicle.getLogging() then missionVehicle.trace(step..'.after') end
end

function M._rebindCollisionMeshes(replacements)
  geLua.each(function(e) e.instance.rebindCollisionMeshes(replacements) end)
  saBrick.rebindCollisionMeshes(replacements)
  saHeli.rebindCollisionMeshes(replacements)
  saPlane.rebindCollisionMeshes(replacements)
  saHover.rebindCollisionMeshes(replacements)
  saBoat.rebindCollisionMeshes(replacements)
  require('envTraffic/presentation/fleetVisuals').rebindCollisionMeshes(replacements)
  registeredDebris.rebindCollisionMeshes(replacements)
end

function M.onUpdate(realDt,simDt)
  M.pmCollision.onUpdate(realDt,M._rebindCollisionMeshes)
  if ambientStart.frames>0 then M._advanceAmbientStart() end
  if M.pmCollision.active then M._releasePursuitCamera(false);return end
  -- Explicit native placements remain valid during cinematic ownership.
  applyNativeTeleport(true)
  M._advanceMissionTransition(realDt or simDt or 0)
  local outro=missionVehicle.outro()
  if not outro then
    processCarrierSwitch(realDt or simDt or 0)
    materialMotionBlur.update(realDt or simDt or 0,geLua.count()>0)
  end
  if recoveryOffer then
    local selected=geLua.selected()
    if not selected or selected.id~=recoveryOffer.id or not controlCarrier.isSelected()
      or recoveryTimer:stop()/1000-recoveryOffer.at>RECOVERY_REPEAT_SECONDS then
      clearRecoveryOffer()
    end
  end
  if resetAllPending then
    clearRecoveryOffer()
    resetAllPending=false
    local focused=geLua.selectedId()
    local restored=0
    local function resetOne(id)
      local ok,why=M.geLuaReset(id)
      if ok then restored=restored+1
      else log('E',TAG,'GELua Reset All failed for '..id..': '..tostring(why)) end
    end
    geLua.each(function(e)
      if e.id~=focused then resetOne(e.id) end
    end)
    if focused then resetOne(focused) end
    log('I',TAG,'Reset All detected from native carriers; restored '..restored..' GELua vehicle(s)')
  end
  if not outro then
    walkingEntry.update(M._enterClosestWalkGELua,controlCarrier.isSelected())
    walkingEntry.updatePrompt(realDt or simDt or 0,controlCarrier.isSelected(),geLua,controlCarrier)
  end
  particleTime.update(realDt or 0,simDt or 0)
  if not missionVehicle.active() then vehicleCycler.start() end
  manualCapture.poll(realDt or simDt)
  worldCapture.tick(simDt or realDt,realDt)
  nightLighting.update()
  local dt=simDt or realDt or 0
  boatParticles.setPaused(dt<=0)
  heliRotorWash.setPaused(dt<=0)
  local selected=geLua.selected()
  local carrierTraffic=controlCarrier.targetType()=='traffic' and controlCarrier.isSelected()
  local cameraGround=not carrierTraffic and selected and selected.kind=='car' and controlCarrier.isSelected()
    and selected.instance.isCameraAttached()
  local cameraBoat=not carrierTraffic and selected and selected.kind=='boat' and selected.instance.isCameraAttached()
  local focusMode,focusId,focusRig='off',nil,nil
  if cameraGround then
    -- Free camera changes the view, never GELua vehicle control ownership.
    focusMode=selected.instance.managedControl and 'managed' or 'car'
    focusId=selected.id;focusRig=selected.instance
  elseif cameraBoat then
    focusMode='boat'
    focusId=selected.id;focusRig=selected.instance
  elseif carrierTraffic and saFleet.hasManualControl() then
    focusMode='vlua';focusId=saFleet.getManualControlId()
  elseif trafficCamera.carId then
    focusMode=trafficCamera.carId==saFleet.getManualControlId() and 'vlua' or 'other'
    focusId=trafficCamera.carId
  elseif saFleet.hasManualControl() then
    focusMode='vlua';focusId=saFleet.getManualControlId()
  end
  if not carrierTraffic and selected and selected.kind~='car' and
     commands and commands.isFreeCamera and commands.isFreeCamera() then
    focusMode='freecam';focusId=selected.id;focusRig=nil
  end
  if not outro then
    groundControls.sync(focusMode,focusId,focusRig,saFleet)
    groundControls.tick(dt)
  end
  tankShell.update(dt,geLua)
  -- Primary aircraft weapons repeat at their configured reload rate while held.
  -- Tanks retain one cannon shot per click.
  if not outro and selected and (selected.kind=='plane' or selected.kind=='helicopter')
      and selected.instance.isCameraAttached() then
    if primaryFireHeld then M.saPrimaryFire(true) end
    if secondaryFireHeld then M.saSecondaryFire(true) end
  end
  destructionVfxSettings.tick(dt)
  destructionVfx.update(dt)
  local fragmentPlayerId
  if selected and not carrierTraffic then
    if (selected.kind=='car' and cameraGround) or
      (selected.kind~='car' and selected.instance.isCameraAttached()) then
      fragmentPlayerId=selected.id
    end
  end
  local grabs=vehicleGrabber.constraints(dt)
  registeredDebris.update(dt,fragmentPlayerId,grabs)
  -- Camera aiming belongs to the currently controlled tank only. Never drive
  -- other traffic turrets just because they are visible to this camera.
  if not outro and tankCameraAimHeld and dt>0 and core_camera and type(core_camera.getForward)=='function' then
    local ok,f=pcall(core_camera.getForward)
    if ok and f then
      -- Turret motors follow simulation time, including slow motion and pause.
      local aimDt=dt
      if saFleet.hasManualControl() then
        saFleet.aimManualTankAtCamera(f,aimDt)
      elseif selected and selected.kind=='car' and selected.instance
          and selected.instance.aimTurretAtCamera then
        selected.instance.aimTurretAtCamera(f,aimDt)
      else
        saBrick.aimTurretAtCamera(f,aimDt)
      end
    end
  end
  -- Single selected-tank motor mixer; physical yaw/pitch speed controls fades.
  local motor,pos
  if selected and selected.kind=='car' and selected.instance then
    if selected.instance.getTurretState then motor=selected.instance.getTurretState() end
    if motor and selected.instance.getTankFiringTransform then pos=selected.instance.getTankFiringTransform() end
  elseif saFleet.hasManualControl() then
    motor=saFleet.getManualTankMotorState()
    if motor then pos=saFleet.getManualTankFiringTransform() end
  else
    motor=saBrick.getTurretState()
    if motor then pos=saBrick.getTankFiringTransform() end
  end
  customSfx.tankMotorTick(motor,pos,realDt or dt,tankSettings.get())
  local soundStart=profiler.begin(false)
  collisionSfx.tick(dt,realDt)
  skidSfx.tick(dt,realDt)
  terrainSfx.tick(dt,realDt)
  terrainSfxSettings.tick(realDt or dt)
  scrapeSfx.tick(dt,realDt)
  customSfx.tick(dt,realDt)
  profiler.finish('audio.sfxTick',soundStart,nil,1)
  local geluaStart=profiler.begin(false)
  skidmarks.tick(dt)
  damagedPartsSettings.tick(realDt or dt)
  require('envTraffic/config/healthSettings').tick(realDt or dt)
  managedAI.update(dt,missionVehicle.active())
  M._pursuitCameraTick(dt)
  M._pursuitRespawnTick(dt)
  local frozenId=outro and outro.id or controlCarrier.frozenGELuaId()
  geLua.update(dt,grabs,frozenId)
  -- Selected GELua aircraft report GE ground/world contact state to the same
  -- opt-in forensic session used by manual cars. Zero work when disabled.
  if worldCapture.active() then
    local cap=worldCapture.status()
    if cap.kind=='aircraft' then
      local selected=geLua.get(cap.carId)
      if not selected or (selected.kind~='helicopter' and selected.kind~='plane' and selected.kind~='hovercraft' and selected.kind~='boat') then
        worldCapture.finish('aircraft_deleted')
      else
        local rig=selected.instance
        local car=rig.getTrafficDebugCar and rig.getTrafficDebugCar() or nil
        local state=car and car.state
        -- Forensics is opt-in; sample at 30 Hz rather than per render frame.
        aircraftCaptureTimer=aircraftCaptureTimer+(tonumber(dt) or 0)
        if aircraftCaptureTimer>=1/30 then
          aircraftCaptureTimer=aircraftCaptureTimer%(1/30)
          local status=rig.getSnapshot and rig.getSnapshot() or nil
          worldCapture.record('GE','gelua_aircraft_tick',{
          kind=selected.kind,entityId=selected.id,
          model=car and car.vehicleModel or (status and status.model),
          pose=worldCapture.pose(state),
          ground=state and state._worldGroundSupport and {
            x=state._worldGroundSupport.x,y=state._worldGroundSupport.y,
            z=state._worldGroundSupport.z,nx=state._worldGroundSupport.nx,
            ny=state._worldGroundSupport.ny,nz=state._worldGroundSupport.nz} or nil,
          collision=status and status.contactPhysics,
          grounded=status and status.grounded})
        end
      end
    end
  end
  tireSmoke.tick(dt)
  surfaceDust.tick(dt)
  profiler.finish('gelua.instanceUpdate',geluaStart,nil,geLua.count())
  if not outro and not missionVehicle.hostsParked() then nativeAudio.update(dt) end
  if not outro and not missionVehicle.hostsParked() then controlCarrier.follow(realDt or dt,geLua,saFleet) end
  local heliAudioStart=profiler.begin(false)
  geLua.each(updateManualAudio,dt)
  profiler.finish('audio.helicopterRotors',heliAudioStart,nil,geLua.count())
  -- Follow completed worker physics steps, not merely requested acceleration.
  local managedSpeed=trafficSimulationSpeed<=1 and 1 or math.min(trafficSimulationSpeed,saFleet.getAchievedSimulationSpeed())
  local manualBodies=geLua.collisionBodies()
  local trafficBodyCount=#manualBodies -- exclude projectile/debris appended afterward
  tankShell.appendCollisionBodies(manualBodies)
  -- Keep native Atlas sampling/box comparison available with ONLY the new
  -- triangle panel enabled. This does not enable fleet-wide traffic debug.
  local trianglesOn=M.liveTriangleDebug.isEnabled() or M.liveTriangleDebug.isCollisionEnabled()
  -- Triangle visualization must NOT turn on the unrelated Atlas box debugger.
  -- V312 did that, so a failed triangle sample misleadingly displayed green boxes.
  playerAtlasCollision.setDebugEnabled(saFleet.isDebugEnabled())
  local realSeconds=tonumber(realDt) or 0
  local slowmo=(realSeconds>1e-5) and math.max(0,math.min(1,dt/realSeconds)) or 1
  local atlasStart=profiler.begin(false)
  local workerActive=(not outro or missionVehicle.keepsTraffic()) and not missionVehicle.hostsParked()
  local nativeCollision=workerActive and playerAtlasCollision.sample(dt,
    saFleet.isDebugEnabled() or trianglesOn or playerAtlasCollision.isGhostPreviewEnabled() or
    explosionBody.hasPhysical() or
    (managedSpeed==1 and (saFleet.hasActiveTraffic() or
      (#manualBodies>0 or registeredDebris.hasLiveBodies()))),slowmo,trianglesOn)
  profiler.finish('vlua.atlasCollisionSample',atlasStart,nil,#manualBodies)
  explosionBody.update(dt)
  -- Both draw and physics mode consume the exact worker-bound Atlas pose.
  -- Sample BEFORE the fleet sends its worker packets; no extra-frame lag.
  M.liveTriangleDebug.tick(dt,playerAtlasCollision.getLiveTriangleDebugSource)
  local vluaStart=profiler.begin(true)
  if workerActive and not missionVehicle.hostsParked() then
    saFleet.onUpdate(dt*managedSpeed,dt,nativeCollision,manualBodies,trafficBodyCount,geLua.count())
  end
  profiler.finish('vlua.fleetDriverAndWorker',vluaStart,nil,1)
  crashSnapshot.tick(realDt,simDt,saFleet)
  if manualCapture.active() then saBrick.captureFrame(dt) end
  local ta=profiler.begin(false)
  local poolStart=profiler.begin(false)
  if workerActive then ambientAudio.update(dt,saFleet.forEachAudioCar,false,nil) end
  profiler.finish('audio.poolUpdate.fleet',poolStart,nil,1)
  ambientHonkTimer=ambientHonkTimer+(tonumber(realDt) or dt)
  if ambientHonkTimer>=0.24 then
    local hornStart=profiler.begin(false)
    customSfx.ambient(saFleet.forEachAudioCar,ambientHonkTimer)
    profiler.finish('audio.ambientHornEval',hornStart,nil,1)
    ambientHonkTimer=0
  end
  profiler.finish("audio.poolUpdate",ta,nil,1)
  if trafficCamera.carId and not saFleet.hasCarId(trafficCamera.carId) then detachTrafficCamera(true) end
  if ambientStartup.active then ambientStartup.poll() end
end

-- The fleet drawer shares its opt-in labels with all manual GELua vehicles.
local manualDebugScratch={}
local manualDebugCount=0
local function appendManualTrafficDebug(entity)
  local item=entity.instance.getTrafficDebugCar()
  if item and item.state then
    manualDebugCount=manualDebugCount+1
    manualDebugScratch[manualDebugCount]=item
  end
end
local function collectManualTrafficDebug()
  manualDebugCount=0
  -- Legacy helicopter singleton exists independently of registered GELua instances.
  local heli=saHeli.getTrafficDebugCar()
  if heli and heli.state then
    manualDebugCount=manualDebugCount+1
    manualDebugScratch[manualDebugCount]=heli
  end
  geLua.each(appendManualTrafficDebug)
  local brick=saBrick.getTrafficDebugCar()
  if brick and brick.state then
    manualDebugCount=manualDebugCount+1
    manualDebugScratch[manualDebugCount]=brick
  end
  for i=manualDebugCount+1,#manualDebugScratch do manualDebugScratch[i]=nil end
  return manualDebugCount>0 and manualDebugScratch
end

local function presentManualVehicleAudio(e)
  local windPose
  if e.kind=='car' then
    windPose=e.instance.getAudioRenderPosition()
  elseif e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat' then
    windPose=e.instance.getSoundState(true)
  elseif e.kind=='helicopter' then
    local pose,_,rx,ry,rz=e.instance.getSoundState(true)
    windPose=pose
    customSfx.heliPresentation(pose,e.id,rx,ry,rz)
  end
  customSfx.windPresentation(e.kind,e.id,windPose)
  if e.kind=='plane' or e.kind=='hovercraft' then
    local state,_,anchors=e.instance.getSoundState(true)
    customSfx.planePresentation(state,anchors,e.id)
    if e.kind=='plane' then
      local key=e._scrapeKey
      if not key then key='rigid-plane_'..e.id;e._scrapeKey=key end
      scrapeSfx.presentation(key,state)
    end
  elseif e.kind=='helicopter' then
    local key=e._scrapeKey
    if not key then key='rigid-heli_'..e.id;e._scrapeKey=key end
    scrapeSfx.presentation(key,windPose)
  elseif e.kind=='car' then
    local pose=e.instance.getAudioRenderPose and e.instance.getAudioRenderPose()
    if pose then
      local key=e._scrapeKey
      if not key then key='manual-body_'..e.id;e._scrapeKey=key end
      scrapeSfx.presentation(key,pose)
    end
  end
end

function M.onPreRender(dtReal,dtSim)
  if M.pmCollision.active then
    if not M.pmCollision.canSubmitMeshes() then return end
    M.pmCollision.meshesSubmitted(pmMaterialFirst.onPreRender())
    return
  end
  local outro=missionVehicle.outro()
  applyNativeTeleport(false,nil,outro~=nil)
  if ambientStartup.active then ambientStartup.renderFrame(dtReal) end
  pmMaterialFirst.onPreRender()
  if carrierCapture.active() then carrierCapture.tick(dtReal,dtSim) end
  spotlights.beginManualFrame()
  local geluaStart=profiler.begin(false)
  local frozenId=outro and outro.id or controlCarrier.frozenGELuaId()
  geLua.render(dtReal,dtSim,saFleet.isDebugEnabled(),saFleet.isPoseComparisonOverlayEnabled(),saFleet.isDebugDummiesEnabled(),frozenId)
  cosmeticsGizmo.draw()
  registeredDebris.render(dtSim)
  explosionBody.draw()
  local componentSelection=geLua.selected()
  if componentSelection then
    aircraftComponents.draw(componentSelection.instance,componentSelection.kind)
  end
  local dropPos,dropForward
  if not outro and not missionVehicle.hostsParked() and (not missionVehicle.active() or controlCarrier.isSelected()) then
    dropPos,dropForward=controlCarrier.followPresentation(geLua,saFleet)
  end
  if dropPos then
    local selected=geLua.selected()
    if selected then
      local ok,reason=M.geLuaDropAtCamera(selected.id,dropPos,dropForward)
      if ok then
        _G.envTrafficF7OrbitAlignPending=true
        if commands.isFreeCamera() then commands.setGameCamera() end
        log('I',TAG,'Native F7 carrier displacement placed GELua '..selected.id)
      else
        log('E',TAG,'Native carrier F7 placement failed: '..tostring(reason))
      end
    end
  end
  -- Aircraft audio sources follow the final interpolated visual pose on every
  -- render frame, not the less frequent physics/audio update cadence.
  geLua.each(presentManualVehicleAudio)
  local selectedAircraft=geLua.selected()
  if selectedAircraft and selectedAircraft.kind=='plane' and selectedAircraft.instance.getEngineRegionPose then
    aircraftEngineRegions.draw(selectedAircraft.instance.getModel(),selectedAircraft.instance.getEngineRegionPose())
  end
  profiler.finish('gelua.instanceRender',geluaStart,nil,geLua.count())
  skidmarks.onPreRender()
  -- Show projectile collision hull at the achieved muzzle even before firing,
  -- so the Tank sliders can be tuned with an immediate in-world preview.
  local shellPreviewPos,shellPreviewDir
  if tankSettings.get().debugShellCollision then
    local aim=geLua.selected()
    if aim and aim.kind=='car' and aim.instance and aim.instance.getTankFiringTransform then
      shellPreviewPos,shellPreviewDir=aim.instance.getTankFiringTransform()
    elseif saFleet.hasManualControl() and saFleet.getManualTankFiringTransform then
      shellPreviewPos,shellPreviewDir=saFleet.getManualTankFiringTransform()
    else
      shellPreviewPos,shellPreviewDir=saBrick.getTankFiringTransform()
    end
  end
  local missilePreviewPos,missilePreviewDir
  local focusedAircraft=geLua.selected()
  local missileCfg=missileSettings.get()
  if (missileCfg.debugAimLine or missileCfg.debugProjectileCollision)
      and focusedAircraft and (focusedAircraft.kind=='plane' or focusedAircraft.kind=='helicopter')
      and focusedAircraft.instance.getMissileAimTransform then
    missilePreviewPos,missilePreviewDir=focusedAircraft.instance.getMissileAimTransform()
  end
  tankShell.render(shellPreviewPos,shellPreviewDir,missilePreviewPos,missilePreviewDir,saFleet.isDebugEnabled())
  if manualCapture.active() then saBrick.capturePresentation() end
  -- Position only: match the manual car's final render pose each frame.
  -- The native engine target/RPM remains on its independent 20 Hz bridge.
  if not outro and not missionVehicle.hostsParked() then nativeAudio.updatePresentation(dtSim) end
  local vluaRenderStart=profiler.begin(false)
  local nativePairDebugCars=saFleet.onPreRender(dtReal,(dtSim or 0)*math.min(trafficSimulationSpeed,20),
    (saFleet.isDebugEnabled() or saFleet.isDebugDummiesEnabled()) and collectManualTrafficDebug() or nil)
  groundControls.hornRender()
  customSfx.hornTick(saBrick.getActiveVehicleDefinition(),saBrick.getSoundPosition(true))
  customSfx.ambientHornPresentation()
  saFleet.scrapePresentation(scrapeSfx)
  -- Actual muzzle direction, drawn each render frame independently of Ctrl.
  -- Never use the camera target: the motor may still be moving or at a limit.
  if tankSettings.get().debugAimLine then
    -- The selected GELua vehicle takes precedence over any previously
    -- manually controlled traffic car, which otherwise steals the debug line.
    local focused=geLua.selected()
    local drawn=false
    if focused and focused.kind=='car' and focused.instance
        and focused.instance.drawTankAimLine then
      drawn=focused.instance.drawTankAimLine() == true
    end
    if not drawn and saFleet.hasManualControl() then
      drawn=saFleet.drawManualTankAimLine() == true
    end
    if not drawn and saBrick and saBrick.drawTankAimLine then
      drawn=saBrick.drawTankAimLine() == true
    end
    if not drawn then saFleet.drawManualTankAimLine() end
  end
  profiler.finish('vlua.fleetRender',vluaRenderStart,nil,1)
  if saFleet.isDebugEnabled() or playerAtlasCollision.isGhostPreviewEnabled() then
    playerAtlasCollision.drawDebug(dtReal or dtSim,nativePairDebugCars,
      saFleet.isAtlasSaSweepEnabled(),saFleet.getAtlasSaSweepMs(),
      saFleet.getAtlasSaSweepScale(),saFleet.getAtlasSaSweepCurve())
  end
  managedAI.drawDebug(saFleet.eachNavigationDebugCar)
  M.liveTriangleDebug.draw()
  -- Render-predicted PM poses are current after fleet.onPreRender.
  local emittersStart=profiler.begin(false)
  if not missionVehicle.hostsParked() and (not outro or missionVehicle.keepsTraffic()) then
    ambientAudio.updatePresentation(dtReal or dtSim,false,nil)
  end
  profiler.finish('audio.ambientCarrierPresentation',emittersStart,nil,1)
  radiusDebug.onPreRender(dtReal,dtSim)
  roadWidthViewer.onPreRender()
  if profiler.isEnabled() then profiler.recordFrame(dtReal,saFleet.getHitchCounters()) end
end

-- V028M handoff behavior retained: switching the real BeamNG player vehicle
-- releases only the external Ellexium target attachment. Traffic keeps running.
function M._vluaAtlasPlayerImpulse(carrierId,vehicleId,generation,serial,rows)
  local accepted,guardDecisions=playerAtlasCollision.onImpulse(vehicleId,generation,serial,rows,carrierId)
  crashSnapshot.onWorkerImpulse(carrierId,vehicleId,generation,serial,rows,accepted,guardDecisions)
  return accepted
end
function M._crashSnapshotWorkerDepth(carrierId,sessionId,nativeId,poseSerial,sampleSerial,workerTime,rows)
  return crashSnapshot.onWorkerDepth(carrierId,sessionId,nativeId,poseSerial,sampleSerial,workerTime,rows)
end
function M.saCarrierCaptureStart()
  if not controlCarrier.isSelected() or controlCarrier.targetType()~='gelua' then
    return false,'Enter a GELua vehicle using its native carrier first'
  end
  local entry=geLua.selected()
  local status=controlCarrier.status()
  if not entry or status.targetId~=entry.id then return false,'No controlled GELua target' end
  return carrierCapture.begin(entry,status.id)
end
function M.saCarrierCaptureStop() return carrierCapture.stop() end
function M.saCarrierCaptureStatus() return carrierCapture.status() end

function M.saCrashSnapshotStart()
  return crashSnapshot.start({nativeCollision=playerAtlasCollision.getStatus(),
    traffic=saFleet.getAtlasCollisionStatus(),
    ghostEnabled=playerAtlasCollision.isGhostShellEnabled(),
    predictionMs=playerAtlasCollision.getPredictionMs(),
    predictionMaxDistanceM=playerAtlasCollision.getPredictionMaxDistanceM(),
    ghostGrowthScale=playerAtlasCollision.getGhostGrowthScale(),
    ghostStretchCurve=playerAtlasCollision.getGhostStretchCurve(),
    simulationSpeed=trafficSimulationSpeed})
end
function M.saCrashSnapshotStop() return crashSnapshot.stop() end
function M.saCrashSnapshotStatus() return crashSnapshot.status() end
function M._crashSnapshotReceiveNative(sessionId,vid,jsonText)
  return crashSnapshot.receiveNative(sessionId,vid,jsonText)
end
function M.onVehicleSwitched(oldId,newId,playerId)
  if playerId~=0 then return end
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.switch','old=%s new=%s',tostring(oldId),tostring(newId)) end
  if newId and not controlCarrier.isEntering() then
    local switched=be:getObjectByID(newId)
    if switched and switched:getJBeamFilename()=='envtrafficcontrol' then
      if missionVehicle.active() then
        missionVehicle.requestRebind(newId)
      else
        local _,kind,targetId=controlCarrier.binding()
        if not (controlCarrier.contains(newId) and kind=='gelua' and targetId==geLua.selectedId()) then
          requestCarrierSwitch(newId)
        end
      end
      playerAtlasCollision.onVehicleSwitched()
      return
    elseif not switched then
      -- BeamNG can announce the player switch before the new JBeam exists.
      if not missionVehicle.active() then carrierSpawnProbe={id=newId,age=0} end
    end
  end
  local leftCarrier=controlCarrier.contains(oldId)
  if leftCarrier then walkingEntry.carrierExited() end
  if controlCarrier.isSelected() or controlCarrier.isEntering() then
    playerAtlasCollision.onVehicleSwitched()
    return -- Entering our anchor must not detach the procedural camera.
  end
  local keepView=newId and remoteView and remoteView.drivenNativeId==newId
  if not keepView then remoteView=nil end
  controlCarrier.release(missionVehicle.ownsCarrier(oldId) or missionVehicle.hostsParked())
  geLua.deselect(missionVehicle.active())
  local native=be:getPlayerVehicle(0)
  if native and not missionVehicle.active() then controlCarrier.parkNear(geLua,native:getPosition()) end
  vehicleCycler.notePlayer()
  nativeAudio.select(nil)
  groundControls.destroy()
  playerAtlasCollision.onVehicleSwitched()
  local nativeOwnsCamera=missionVehicle.active()
  saHeli.onPlayerVehicleSwitched(nativeOwnsCamera)
  saPlane.onPlayerVehicleSwitched(nativeOwnsCamera)
  saHover.onPlayerVehicleSwitched(nativeOwnsCamera)
  saBoat.onPlayerVehicleSwitched(nativeOwnsCamera)
  detachTrafficCamera(false)
  if saBrick and saBrick.onPlayerVehicleSwitched then
    pcall(saBrick.onPlayerVehicleSwitched)
  end
  if keepView and not nativeOwnsCamera then core_camera.setByName(0,'ellexiumOrbit',true) end
  if leftCarrier then M._refreshControlLegend(true) end
end

-- Separate helicopter test rig; does not enter the road-car worker fleet.
function M.saHeliSpawn()
  detachTrafficCamera(true)
  saBrick.setCameraEnabled(false)
  for _,name in ipairs({'throttle','reverse','left','right'}) do saBrick.setInput(name,0) end
  local model=heliSpawnModel or saHeli.getSnapshot().model
  return M.geLuaSpawnHelicopter(model)
end
function M.saHeliReset()
  local e=geLua.selected()
  if e and e.kind=='helicopter' then return M.geLuaReset(e.id) end
  return false,'select a GELua helicopter to reset'
end
function M.saHeliDestroy()
  local selected=geLua.selected()
  if selected and selected.kind=='helicopter' then return M.geLuaDelete(selected.id) end
  return false,'select a GELua helicopter to delete' 
end
function M.saHeliSetModel(model)
  local definition,why=require('envTraffic/presentation/heliVisual').resolve(model)
  if not definition then return false,why end
  heliSpawnModel=model
  return true
end
function M.saHeliSetHandlingLine(line) return saHeli.setFlyingHandlingLine(line) end
function M.saHeliSetBaseHandlingLine(line) return saHeli.setBaseHandlingLine(line) end
function M.saHeliSetInput(name,value) return saHeli.setInput(name,value) end
function M.saHeliSetKey(name,down) return saHeli.setKey(name,down) end
function M.saHeliSetCollective(value) return saHeli.setCollective(value) end
function M.saHeliSetCameraEnabled(value)
  if value then
    local e=geLua.selected()
    if not e or e.kind~='helicopter' then
      return false,'select a GELua helicopter in the GELua tab first'
    end
    return M.geLuaSelect(e.id)
  end
  local ok,why=saHeli.setCameraEnabled(false)
  M._refreshControlLegend(true)
  return ok,why
end
function M.saHeliSetDebug(value) return saHeli.setDebug(value) end
function M.saHeliFlyAhead() return saHeli.flyAhead() end
function M.saHeliCancelAutopilot() return saHeli.cancelAutopilot() end
-- V186: manual-car-only native JBeam, configured from vehicle.json.
-- Switching this voice may recreate just its dedicated carrier, never an ambient worker.
function M.saAudioSetEnabled(value) return nativeAudio.setEnabled(value) end
function M.saAudioSetSweep(value) return nativeAudio.setSweep(value) end
function M.saAudioSetMode(value) return nativeAudio.setMode(value) end
function M.saAudioReset() return nativeAudio.reset() end
function M.saAudioSetSoundPreset(preset) return nativeAudio.setSoundPreset(preset) end
function M.saAudioSetTracking(value) return nativeAudio.setTracking(value) end
function M.saAudioReceiveDebug(...) return nativeAudio.receiveDebug(...) end
function M.saAudioAuditionPreset(key) return nativeAudio.setSoundPreset(key) end
function M.saAudioAmbientSetEnabled(v)
  standardAmbientAudioEnabled=v==true
  local ok,err=configStorage.writeSetting('ambient_audio.json',{version=1,enabled=standardAmbientAudioEnabled})
  if not ok then log('W',TAG,'Standard engine audio save failed: '..tostring(err)) end
  return ambientAudio.setEnabled(standardAmbientAudioEnabled)
end
function M.saAudioAmbientSetCapacity(v) return ambientAudio.setCapacity(v) end
function M.saAudioAmbientSetRadius(v)
  standardAmbientAudioRadius=math.max(10,math.min(200,math.floor(tonumber(v) or 50)))
  ambientAudio.setRadius(standardAmbientAudioRadius)
  return standardAmbientAudioRadius
end
function M.saAudioAmbientReset() return ambientAudio.reset() end

local function requireTerraGround()
  if missionVehicle.active() then return false,'EnvTraffic spawning is unavailable during a mission' end
  local state=terraEnvironment.getStatus()
  if state.status~='unavailable' and
     state.terrainStatus~='unavailable' and state.terrainStatus~='scene_api_unavailable' then return true end
  local why='terra_environment_unavailable:'..tostring(state.reason or state.terrainStatus or 'scene_not_ready')
  log('E',TAG,'Cannot start traffic physics: '..why)
  return false,why
end
local function requireSpawnReady()
  if not extensions.envTrafficShaderAtlas.spawnReady() then
    return false,'Shader atlas preparation in progress; retry after ATLAS_COMPLETE in the log'
  end
  return requireTerraGround()
end
function M._refreshControlLegend(announce)
  local entry,trafficTank
  if controlCarrier.isSelected() then
    local kind=controlCarrier.targetType()
    if kind=='gelua' then
      local selected=geLua.selected()
      if selected and selected.instance.isCameraAttached() then entry=selected end
    elseif kind=='traffic' and saFleet.hasManualControl() then
      trafficTank=saFleet.getManualTankFiringTransform()~=nil
    end
  end
  require('envTraffic/manual/controlLegend').refresh(entry,trafficTank,announce)
end
function M.onInputBindingsChanged()
  M._refreshControlLegend(controlCarrier.isSelected())
end
local function bindSelectedGeLua(skipLegend)
  local e=geLua.selected()
  if e and e.kind=='car' then saBrick=e.instance end
  if e and e.kind=='helicopter' then saHeli=e.instance end
  if e and e.kind=='plane' then saPlane=e.instance end
  if e and e.kind=='hovercraft' then saHover=e.instance end
  if e and e.kind=='boat' then saBoat=e.instance end
  syncManualAudio()
  if not skipLegend then M._refreshControlLegend(true) end
  return e
end
function M.geLuaGetVehicles() return geLua.list() end
function M.getGeLuaControlCarrierStatus() return controlCarrier.status() end
local rotorWashSettings=require('envTraffic/config/heliRotorWashSettings')
local heliRotorVisualSettings=require('envTraffic/config/heliRotorVisualSettings')
function M.getHelicopterRotorVisualSettings() return heliRotorVisualSettings.get() end
function M.setHelicopterRotorVisualMode(mode) return heliRotorVisualSettings.set(mode) end
function M.getHelicopterGroundWashSettings() return heliGroundSettings.get() end
function M.setHelicopterGroundWashSetting(kind,key,value) return heliGroundSettings.set(kind,key,value) end
function M.rebuildHelicopterGroundWashEmitters(count) return heliGroundWash.rebuildAll(count) end
function M.getHelicopterGroundWashSnapshot() return heliGroundWash.snapshot() end
function M.getHelicopterRotorWashSettings() return rotorWashSettings.get() end
function M.setHelicopterRotorWashSetting(key,value) return rotorWashSettings.set(key,value) end
function M.getHelicopterRotorWashCaptureStatus() return heliRotorWash.getCaptureStatus() end
function M.startHelicopterRotorWashCapture() return heliRotorWash.startCapture() end
function M.stopHelicopterRotorWashCapture() return heliRotorWash.stopCapture('manual') end
function M.getHelicopterRotorWashEmitterCounts()
  return require('envTraffic/presentation/heliRotorWash').counts()
end
function M.rebuildHelicopterRotorWashEmitters(count)
  return require('envTraffic/presentation/heliRotorWash').rebuildAll(count)
end
local waterSplashSettings=require('envTraffic/config/waterSplashSettings')
function M.getWaterSplashSettings() return waterSplashSettings.get() end
function M.setWaterSplashSetting(key,value) return waterSplashSettings.set(key,value) end
function M.rebuildWaterSplashEmitters(count)
  return require('envTraffic/presentation/boatParticles').rebuildAll(count)
end
function M.getWaterSplashEmitterCounts()
  return require('envTraffic/presentation/boatParticles').counts()
end
function M.getHelicopterControlForces() return helicopterControlForces.get() end
function M.setHelicopterControlForce(name,value) return helicopterControlForces.set(name,value) end
function M.setHelicopterControlForceStep(name,value) return helicopterControlForces.step(name,value) end
function M.getSteerToFlipOverVehicle() return rolloverSettings.get() end
function M.setSteerToFlipOverVehicle(value) return rolloverSettings.set(value) end
function M.getGT4LimiterSettings() return inputLimiterSettings.get() end
function M.setGT4LimiterSetting(name,value) return inputLimiterSettings.set(name,value) end
function M.setGT4LimiterStep(name,value) return inputLimiterSettings.step(name,value) end
function M._vluaControlCarrierAxes(carrierId,id,epoch,sequence,throttle,brake,steering,parking)
  if missionVehicle.outro() then return false end
  return controlCarrier.axes(carrierId,id,epoch,sequence,throttle,brake,steering,parking,geLua,saFleet)
end
function M._vluaControlCarrierAction(carrierId,id,epoch,sequence,name,value)
  if missionVehicle.outro() then return false end
  return controlCarrier.action(carrierId,id,epoch,sequence,name,value,geLua,saFleet)
end
function M._vluaControlCarrierTargetAck(carrierId,id,epoch)
  local accepted=controlCarrier.targetAck(carrierId,id,epoch)
  if missionVehicle.getLogging() and accepted and missionVehicle.active() then missionVehicle.trace('target.ack','carrier=%d target=%d epoch=%d',carrierId,id,epoch) end
  return accepted
end
function M._vluaControlCarrierFreeze(carrierId,id,epoch,frozen)
  local kind,targetId=controlCarrier.setNativeFreeze(carrierId,id,epoch,frozen)
  if kind then
    if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('native.freeze','carrier=%d target=%d epoch=%d frozen=%s',carrierId,id,epoch,tostring(frozen)) end
    if not frozen then missionVehicle.nativeThawed(carrierId) end
  end
end
function M._missionHostReady(token,id) missionVehicle.hostReady(token,id) end
function M._missionFreezeReleased(token,carrierId,id,epoch,frozen)
  if not missionVehicle.expectsFreezeRelease(token,carrierId) then return end
  local kind=controlCarrier.setNativeFreeze(carrierId,id,epoch,frozen)
  if kind then missionVehicle.freezeReleased(token,carrierId,frozen) end
end
function M.setMissionTransitionLogging(value) missionVehicle.setLogging(value) end
function M.getMissionTransitionLogging() return missionVehicle.getLogging() end
function M._vluaControlCarrierReady(carrierId)
  local ok=controlCarrier.controllerReady(carrierId)
  if missionVehicle.active() then missionVehicle.requestRebind(carrierId) end
  return ok
end
function M._vluaControlCarrierHomeSaved(carrierId,id,epoch,sequence)
  if missionVehicle.active() then return false end
  local ok=controlCarrier.nativeHomeSaved(carrierId,id,epoch,sequence,geLua)
  if ok then clearRecoveryOffer() end
  return ok
end
function M.geLuaGetTypes() return geLua.getTypes() end
local function releaseVLuaManualControl()
  local id=saFleet.getManualControlId()
  if not id then return true end
  local ok,why=saFleet.setManualControl(id,false)
  if ok then controlCarrier.releaseTraffic() end
  return ok,why
end
function M.getNativeVehicles() return nativeVehicles.list() end
function M.managedVehicleCommand(kind,id,mode)
  local ok,why=managedAI.command(kind,id,mode)
  if kind=='gelua' and geLua.selectedId()==id then M._refreshControlLegend(true) end
  return ok,why
end
function M.managedVehicleStop(kind,id)
  local ok,why=managedAI.stop(kind,id)
  if kind=='gelua' and geLua.selectedId()==id then M._refreshControlLegend(true) end
  return ok,why
end
function M.managedVehicleAIStatus(kind,id) return managedAI.status(kind,id) end
function M.managedNavigationDebug() return managedAI.isDebug() end
function M.setManagedNavigationDebug(value)
  if value then
    clearDebugShortcutModes()
    debugShortcutMode=#DEBUG_SHORTCUT_MODES
    managedAI.setDebug(true)
  else
    managedAI.setDebug(false)
    if debugShortcutMode==#DEBUG_SHORTCUT_MODES then debugShortcutMode=0 end
  end
end
function M.getVehicleCyclerStatus() return vehicleCycler.status() end
function M.selectorManagedRevision() return vehicleCycler.revision() end
function M.selectorManagedList() return vehicleCycler.list() end
function M.selectorManagedReconcile() return vehicleCycler.reconcile() end
-- Native paint changes use the same live PBR material update as BeamNG's
-- vehicle configurator, with no vehicle respawn or config reload.
function M.selectorNativePaint(id,paint)
  local vehicle,reason=nativeVehicles.find(id)
  if not vehicle then return false,reason end
  local vehicleData=core_vehicle_manager.getVehicleData(id)
  if not vehicleData then return false,'Native vehicle configuration is unavailable' end
  local config=vehicleData.config
  config.paints=config.paints or {}
  local finish=paint.customFinish
  for i=1,3 do
    local rgb=paint.customColors[i]
    local created=createVehiclePaint({x=rgb[1]/255,y=rgb[2]/255,z=rgb[3]/255,w=1.2},
      {finish.metallicFactor,finish.roughnessFactor,finish.clearCoatFactor,finish.clearCoatRoughnessFactor})
    config.paints[i]=created
    core_vehicle_manager.liveUpdateVehicleColors(id,vehicle,i,created)
  end
  return true
end

local function preserveFreeCamera(wasFree)
  if wasFree and commands and commands.isFreeCamera and
     not commands.isFreeCamera() then
    if not commands.setFreeCamera then error('Free camera restoration API missing') end
    commands.setFreeCamera()
  end
end
function M.nativeVehicleControl(id)
  -- Preflight the target before releasing GELua camera ownership.
  local vehicle,err=nativeVehicles.find(id)
  if not vehicle then return false,err end
  local released,why=releaseVLuaManualControl()
  if not released then return false,why end
  primaryFireHeld=false;secondaryFireHeld=false
  local wasFree=commands and commands.isFreeCamera and commands.isFreeCamera()
  remoteView=nil
  detachTrafficCamera(false)
  geLua.deselect()
  controlCarrier.release()
  nativeAudio.select(nil)
  groundControls.destroy()
  local ok,reason=nativeVehicles.control(id)
  if ok then
    controlCarrier.parkNear(geLua,vehicle:getPosition())
    vehicleCycler.noteFocus('native',id)
    preserveFreeCamera(wasFree)
  else M._refreshControlLegend(true) end
  return ok,reason
end
function M.nativeVehicleRepair(id)
  return nativeVehicles.repair(id)
end

function M.nativeVehicleReset(id) return nativeVehicles.reset(id) end
function M.nativeVehicleDelete(id)
  local vehicle,why=nativeVehicles.find(id)
  if not vehicle then return false,why end
  vehicleCycler.reconcile()
  local selected=be:getPlayerVehicle(0)
  local wasSelected=selected and selected:getID()==vehicle:getID()
  local fallback=wasSelected and vehicleCycler.fallback('native',id) or nil
  -- Enter the replacement before deleting the native player: no freecam gap.
  if fallback then
    local entered,reason=vehicleCycler.activate(fallback)
    if not entered then return false,'Cannot hand off before deletion: '..tostring(reason) end
  end
  vehicleCycler.beginNativeDelete(id)
  local executed,ok,reason=pcall(nativeVehicles.remove,id,true)
  vehicleCycler.finishNativeDelete(id)
  if not executed then error(ok) end
  if not ok then return false,reason end
  if wasSelected and not fallback then be:exitVehicle(0) end
  return true
end

function M.walkingEnterKey()
  local selected=controlCarrier.isSelected()
  walkingEntry.keyDown(selected)
end
function M.walkingEnterKeyUp() walkingEntry.keyUp(controlCarrier.isSelected()) end

function M._enterClosestWalkGELua(position)
  local nearest=controlCarrier.nearestEntry(geLua,position,12.25)
  if not nearest then return false end
  return M.geLuaSelect(nearest.id)
end

function M.geLuaSelect(id,deferCamera)
  local target=geLua.get(id)
  if not target then return false,'unknown GELua vehicle ID '..tostring(id) end
  if not target.playerSelectable then return false,'Pursuit Manager helicopter is not player-selectable' end
  primaryFireHeld=false;secondaryFireHeld=false
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  local wasFree=commands and commands.isFreeCamera and commands.isFreeCamera()
  detachTrafficCamera(false)
  local ok,why=geLua.select(id,deferCamera)
  if ok then
    bindSelectedGeLua()
    vehicleCycler.noteFocus('gelua',id)
    if not deferCamera then preserveFreeCamera(wasFree) end
  end
  return ok,why
end
-- Control ownership still belongs to the normal carrier/registry. Only the
-- orbit camera target is overridden; viewed rigs do not retain action maps.
function M.selectKeepView(kind,id)
  local selectVehicle=kind=='gelua' and M.geLuaSelect or M.nativeVehicleControl
  local anchor=remoteView
  local wasFree=commands.isFreeCamera()
  if not wasFree and not anchor then
    local selected=geLua.selected()
    if controlCarrier.isSelected() and selected and selected.instance.isCameraAttached() then
      anchor={kind='gelua',id=selected.id}
    else
      local native=be:getPlayerVehicle(0)
      if not native or not nativeVehicles.find(native:getID()) then
        return false,'No supported current camera vehicle; use free camera or a managed vehicle'
      end
      local ext=native:getSpawnWorldOOBB():getHalfExtents()
      anchor={kind='native',id=native:getID(),width=ext.x*2,length=ext.y*2,height=ext.z*2}
    end
  end
  local ok,why=selectVehicle(id)
  if not ok then return false,why end
  if kind=='native' then managedAI.stop(kind,id) end
  if not wasFree and anchor and not (anchor.kind==kind and anchor.id==id) then
    anchor.drivenNativeId=kind=='native' and id or nil
    anchor.aimLock=true
    remoteView=anchor
    commands.setGameCamera()
    core_camera.setByName(0,'ellexiumOrbit',true)
  end
  return true
end
function M.geLuaSelectKeepView(id) return M.selectKeepView('gelua',id) end
function M.geLuaDelete(id)
  local e=geLua.get(id)
  if not e then return false,'unknown GELua ID '..tostring(id) end
  local kind=e.kind
  local wasSelected=geLua.selectedId()==e.id
  local fallback=wasSelected and vehicleCycler.fallback('gelua',id) or nil
  -- Handoff while the old rig and carrier still exist, then tear it down.
  if fallback then
    local entered,why=vehicleCycler.activate(fallback)
    if not entered then return false,'Cannot hand off before deletion: '..tostring(why) end
  end
  if kind=='plane' or kind=='helicopter' then
    missileVisuals.retireOwner(e.instance)
    gunVisuals.retireOwner(e.instance)
  end
  local ok,reason=geLua.remove(id)
  if ok then
    require('envTraffic/manual/customizeHistory').clear(id)
    vehicleCycler.geluaRemoved(id)
    nativeAudio.detach(id)
    if kind=='helicopter' then customSfx.releaseHelicopter(id)
    elseif kind=='plane' or kind=='hovercraft' or kind=='boat' then customSfx.releaseAirplane(id) end
    if wasSelected and not fallback and geLua.count()>0 then controlCarrier.park() end
    bindSelectedGeLua(not wasSelected or fallback~=nil)
  end
  return ok,reason
end

function M.geLuaReset(id,destination)
  local e=geLua.get(id)
  if not e then return false,'unknown GELua ID '..tostring(id) end
  if e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat' then customSfx.releaseAirplane(e.id) end
  local ok,why
  if destination=='recovery' then ok,why=geLua.resetToRecovery(e.id)
  else ok,why=geLua.reset(e.id) end
  if ok and geLua.selectedId()==e.id then
    geLua.select(e.id)
    bindSelectedGeLua()
    -- The camera target keeps its existing orbit across GELua resets. Rebase
    -- EllexCam behind the newly restored checkpoint heading, just as F7 does.
    -- Arm only for the focused GELua vehicle; background resets must not
    -- unexpectedly rotate the player's current camera.
    _G.envTrafficF7OrbitAlignPending=true
  end
  if ok then
    destructionVfx.extinguishVehicle('gelua',e.id)
  end
  return ok,why
end
function M.geLuaRecoverInPlace(id)
  local e=geLua.get(id)
  if not e then return false,'unknown GELua ID '..tostring(id) end
  if e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat' then customSfx.releaseAirplane(e.id) end
  local ok,why=geLua.recoverInPlace(e.id)
  if ok then
    destructionVfx.extinguishVehicle('gelua',e.id)
  end
  return ok,why
end
local function selectedGroundCar()
  local entry=geLua.selected()
  if not entry or entry.kind~='car' then
    return nil,'Select a GELua car to use recovery shortcuts'
  end
  return entry
end
function M.geLuaRepair(id)
  local e=geLua.get(id)
  if not e or e.kind~='car' then return false,'Repair requires a spawned GELua car' end
  local ok,why=e.instance.repair()
  if ok then
    geLua.restoreHealth(e)
  end
  return ok,why
end
M.geLuaRepairAtCurrentPosition=M.geLuaRecoverInPlace
-- Insert is the sole writer of the per-vehicle recovery checkpoint.
function M.groundInsertRecovery()
  if missionVehicle.active() or not controlCarrier.isSelected() or controlCarrier.targetType()~='gelua' then return false end
  local e=geLua.selected()
  if not e then return false end
  clearRecoveryOffer()
  local ok,why=M.geLuaRecoverInPlace(e.id)
  if not ok then return false,why end
  ok,why=geLua.saveRecovery(e.id)
  if ok then ui_message('Recovery point saved.',2,'envTrafficRecoveryRepeat') end
  return ok,why
end
function M.geLuaSaveHome(id)
  local e=geLua.get(id)
  if not e then return false,'Save Home requires a spawned GELua vehicle' end
  local ok,why=geLua.saveHome(e.id)
  if ok then controlCarrier.syncHome(e) end
  return ok,why
end
function M.geLuaDropAtCamera(id,position,forward)
  local e=geLua.get(id)
  if not e then return false,'Drop at Camera requires a spawned GELua vehicle' end
  if e.instance.wakePhysics then e.instance.wakePhysics() end
  if type(e.instance.dropAtCamera)~='function' then
    return false,'Drop at Camera unavailable for GELua '..tostring(e.kind)
  end
  local ok,why=geLua.dropAtCamera(e.id,position,forward)
  return ok,why
end
function M.groundRepair()
  local e,why=selectedGroundCar()
  if not e then return false,why end
  return M.geLuaRepair(e.id)
end
function M.groundSaveHome()
  local e=geLua.selected()
  if not e then return false,'Select a GELua vehicle to save Home' end
  return M.geLuaSaveHome(e.id)
end
function M.groundRespawn()
  local e=geLua.selected()
  if not e then return false,'Select a GELua vehicle to respawn' end
  return M.geLuaReset(e.id)
end
function M.geLuaPutOnWheels(id)
  local e=geLua.get(id)
  if not e or e.kind~='car' then return false,'select a spawned GELua car' end
  return e.instance.putOnWheels()
end
-- Capture the current vehicle before spawning, since spawn changes control.
local function selectorCurrentPose(kind,id)
  if kind=='gelua' then
    return geLua.get(id).instance.getResetPose()
  elseif kind=='vlua' then
    return saFleet.getManualControlPose(id)
  end
  local vehicle=nativeVehicles.find(id)
  if not vehicle then return nil end
  local p=vehicle:getPosition()
  local f=vehicle:getDirectionVector()
  local u=vehicle:getDirectionVectorUp()
  return {pos={x=p.x,y=p.y,z=p.z},
    forward={x=f.x,y=f.y,z=f.z},up={x=u.x,y=u.y,z=u.z}}
end

-- Replacement remains an ordinary GELua spawn followed by an authoritative
-- pose reset. Do not retire the original until the new rig is in place.
function M.selectorGetGELuaPaint(id)
  local e=geLua.get(id)
  if not e then return nil end
  local model=e.instance.getManagerStatus().model
  local def,name
  if e.kind=='car' then
    def=require('envTraffic/catalog/catalog').getDefinition(model)
    name=def and def.name or model
  else
    local discovered=require('envTraffic/catalog/discovery').get()
    local key=({helicopter='helicopters',plane='planes',boat='boats',hovercraft='hovercrafts'})[e.kind]
    for _,item in ipairs(discovered[key]) do
      if item.model==model then
        def=item.descriptor
        break
      end
    end
    name=def and def.displayName or model
  end
  local spec=e.instance.getPaintSelection()
  return {id=e.id,kind=e.kind,model=model,name=name,colors=spec.colors,
    paintSlots=(def and def.paintSlots) or {1,2},finish=spec.finish,
    paintJob=spec.paintJob,paintJobs=spec.paintJobs}
end
local customizeHistory=require('envTraffic/manual/customizeHistory')
local carConfigState=require('envTraffic/manual/carConfigState')
local carConfigs=require('envTraffic/config/carConfigs')
local function copyCustom(value)
  if type(value)~='table' then return value end
  local out={}
  for k,v in pairs(value) do out[k]=copyCustom(v) end
  return out
end
local function recordCustom(e,kind,target,before,after,gesture,detail)
  local entry={kind=kind,target=target,before=copyCustom(before),after=copyCustom(after)}
  if detail then
    entry.field=detail.field
    entry.slot=detail.slot
    entry.finishField=detail.finishField
    entry.partName=detail.partName
    entry.variantChange=detail.variantChange
  end
  customizeHistory.record(e.id,entry,gesture)
end
local function paintState(instance)
  local p=instance.getPaintSelection()
  return {colors=copyCustom(p.colors),finish=copyCustom(p.finish),id=p.paintJob}
end
local function upgradeState(instance,category)
  return {part=instance.getInstalledUpgrades()[category],
    adjustments=instance.captureAllCosmeticAdjustments()}
end
function M.selectorListGELuaConfigs(model)
  return carConfigs.list(model)
end
function M.selectorGetGELuaConfig(model,name)
  return carConfigs.get(model,name)
end
function M.selectorDeleteGELuaConfig(model,name)
  local previous,reason=carConfigs.get(model,name)
  if not previous then return false,reason end
  local ok,error=carConfigs.set(model,name,nil)
  if not ok then return false,error end
  local e=geLua.selected()
  if e and e.kind=='car' and e.instance.getManagerStatus().model==model then
    recordCustom(e,'configSave',name,previous,nil)
  end
  return true
end
function M.selectorSaveCurrentGELuaConfig(name)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local model=e.instance.getManagerStatus().model
  local current,reason=carConfigs.get(model,name)
  if reason and reason~='Saved configuration not found' then return false,reason end
  local payload=carConfigState.capture(e.instance,name)
  local valid,why=carConfigState.validate(payload,model)
  if not valid then return false,why end
  local ok,err=carConfigs.set(model,name,payload)
  if not ok then return false,err end
  recordCustom(e,'configSave',name,current,payload)
  return true
end
local function applyCurrentCarConfig(e,data)
  local before=carConfigState.capture(e.instance,'Undo state')
  local valid,reason=carConfigState.validate(data,e.instance.getManagerStatus().model)
  if not valid then return false,reason end
  local ok,err=carConfigState.apply(e.instance,data)
  if not ok then
    local reverted,why=carConfigState.apply(e.instance,before)
    return false,err..(reverted and ' (previous customization restored)' or
      ' (rollback failed: '..tostring(why)..')')
  end
  return true,before
end
function M.selectorLoadCurrentGELuaConfig(name)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local data,reason=carConfigs.get(e.instance.getManagerStatus().model,name)
  if not data then return false,reason end
  e.instance.endCosmeticAdjustmentGesture()
  customizeHistory.finish(e.id)
  local ok,before=applyCurrentCarConfig(e,data)
  if not ok then return false,before end
  recordCustom(e,'configLoad',name,before,carConfigState.capture(e.instance,name))
  return true
end
function M.selectorCurrentGELuaPaint()
  local e=geLua.selected()
  return e and M.selectorGetGELuaPaint(e.id) or nil
end
function M.selectorApplyGELuaPaint(id,paint)
  local current=geLua.get(id)
  if not current then return false,'SAndreasNG vehicle no longer exists' end
  return current.instance.applyPaintSelection(paint.customColors,paint.customFinish)
end

function M.selectorApplyCurrentGELuaPaintjob(id)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=paintState(e.instance)
  local ok,reason=e.instance.applyPaintJobSelection(id)
  if ok then
    recordCustom(e,'paintjob','paintjob',before,paintState(e.instance))
  end
  return ok,reason
end
function M.selectorGELuaLicensePlateDesigns()
  return licensePlates.listDesigns()
end
function M.selectorCurrentGELuaLicensePlate()
  local e=geLua.selected()
  return e and e.kind=='car' and e.instance.getLicensePlate() or nil
end
function M.selectorSetCurrentGELuaLicensePlate(text,design)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local old=e.instance.getLicensePlate()
  if not old then return false,'License plate is not ready' end
  local before={text=old.text,design=old.design}
  local ok,reason=e.instance.setLicensePlateText(text,design)
  if ok then
    local updated=e.instance.getLicensePlate()
    recordCustom(e,'licensePlate','licensePlate',before,{text=updated.text,design=updated.design})
  end
  return ok,reason
end
function M.selectorCurrentGELuaExtras()
  local e=geLua.selected()
  return e and e.kind=='car' and e.instance.getExtraChoices() or nil
end
function M.selectorApplyCurrentGELuaExtras(key)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getExtraChoices().selected
  local ok,reason=e.instance.setExtraChoice(key)
  if ok then recordCustom(e,'extras','extras',before,e.instance.getExtraChoices().selected) end
  return ok,reason
end
function M.selectorCurrentGELuaUpgrades()
  local e=geLua.selected()
  if not e or e.kind~='car' then return nil end
  local groups,count,assets,errors=e.instance.getUpgradeChoices()
  return {id=e.id,model=e.instance.getManagerStatus().model,groups=groups,
    optionCount=count,assetCount=assets,errors=errors,installed=e.instance.getInstalledUpgrades(),
    allowAll=e.instance.getAllowAllUpgrades()}
end
function M.selectorSetCurrentGELuaAllowAllUpgrades(value)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getAllowAllUpgrades()
  local ok,reason=e.instance.setAllowAllUpgrades(value)
  if ok then recordCustom(e,'allowAll','allowAll',before,e.instance.getAllowAllUpgrades()) end
  return ok,reason
end
function M.selectorApplyCurrentGELuaUpgrade(category,part)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=upgradeState(e.instance,category)
  local ok,reason=e.instance.setUpgrade(category,part)
  if ok then recordCustom(e,'upgrade',category,before,upgradeState(e.instance,category)) end
  return ok,reason
end
function M.selectorCurrentGELuaOtherCosmetics()
  local e=geLua.selected()
  return e and e.kind=='car' and e.instance.getOtherCosmetics() or nil
end
function M.selectorAddCurrentGELuaOtherCosmetic(model,part,duplicateId)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local state=duplicateId and e.instance.captureOtherCosmetic(duplicateId)
  if duplicateId and not state then return false,'Original custom part is unavailable' end
  local ok,id=e.instance.addOtherCosmetic(model,part,nil,state and state.adjustment,
    state and state.variant)
  if ok then
    recordCustom(e,'otherCosmetic',id,nil,e.instance.captureOtherCosmetic(id),nil,
      {partName=require('envTraffic/catalog/bodyCosmetics').source(model,part).label..' ('..model..') #'..id:match('%d+$')})
  end
  return ok,id
end
function M.selectorAddCurrentGELuaOtherUpgrade(category,part,duplicateId)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local state=duplicateId and e.instance.captureOtherCosmetic(duplicateId)
  if duplicateId and (not state or state.source~='upgrade' or
      state.category~=category or state.part~=part) then
    return false,'Original custom upgrade is unavailable'
  end
  local ok,id=e.instance.addOtherUpgrade(category,part,nil,state and state.adjustment)
  if ok then
    local asset=require('envTraffic/catalog/upgrades').cosmeticAsset(category,part)
    recordCustom(e,'otherCosmetic',id,nil,e.instance.captureOtherCosmetic(id),nil,
      {partName=(asset.displayName or asset.name)..' (Upgrade Parts) #'..id:match('%d+$')})
  end
  return ok,id
end
function M.selectorCycleCurrentGELuaOtherCosmetic(id,direction)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.captureOtherCosmetic(id)
  if not before then return false,'Custom part is unavailable' end
  local ok,reason=e.instance.cycleOtherCosmetic(id,direction)
  if ok then
    local after=e.instance.captureOtherCosmetic(id)
    recordCustom(e,'otherCosmetic',id,before,after,nil,
      {partName=before.part..' ('..before.model..')',variantChange=true})
  end
  return ok,reason
end
function M.selectorDeleteCurrentGELuaOtherCosmetic(id)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.captureOtherCosmetic(id)
  if not before then return false,'Custom part is unavailable' end
  local ok,reason=e.instance.removeOtherCosmetic(id)
  if ok then
    local label
    if before.source=='upgrade' then
      local asset=require('envTraffic/catalog/upgrades').cosmeticAsset(before.category,before.part)
      label=(asset.displayName or asset.name)..' (Upgrade Parts)'
    else
      label=require('envTraffic/catalog/bodyCosmetics').source(before.model,before.part).label..
        ' ('..before.model..')'
    end
    recordCustom(e,'otherCosmetic',id,before,nil,nil,
      {partName=label..' #'..id:match('%d+$')})
  end
  return ok,reason
end
function M.selectorCurrentGELuaCosmeticAdjustments()
  local e=geLua.selected()
  if not e or e.kind~='car' then return nil end
  local custom,body=e.instance.getCosmeticAdjustmentChoices()
  return {id=e.id,parts=custom,bodyParts=body}
end
function M.selectorCurrentGELuaCosmeticGizmo(id,vehicleId)
  local e=geLua.selected()
  if not e or e.kind~='car' or e.id~=vehicleId then return nil end
  return e.instance.getCosmeticGizmoPose(id)
end
function M.selectorCurrentGELuaCosmeticAdjustment(id)
  local e=geLua.selected()
  if not e or e.kind~='car' then return nil end
  return e.instance.getCosmeticAdjustmentState(id)
end
function M.selectorSetCurrentGELuaCosmeticAdjustment(id,field,value,gesture,partName)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.captureCosmeticAdjustment(id)
  local ok,reason=e.instance.setCosmeticAdjustment(id,field,value,gesture)
  if ok then
    recordCustom(e,'adjust',id,before,e.instance.captureCosmeticAdjustment(id),gesture,
      {field=field,slot=field=='color' and value.slot or nil,
       finishField=field=='finish' and value.field or nil,partName=partName})
  end
  return ok,reason
end
function M.selectorUndoCurrentGELuaCosmeticAdjustment()
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  return e.instance.undoCosmeticAdjustment()
end
function M.selectorRedoCurrentGELuaCosmeticAdjustment()
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  return e.instance.redoCosmeticAdjustment()
end
function M.selectorEndCurrentGELuaCosmeticAdjustmentGesture()
  local e=geLua.selected()
  if e and e.kind=='car' then
    e.instance.endCosmeticAdjustmentGesture()
    customizeHistory.finish(e.id)
  end
end
function M.selectorCurrentGELuaHandling()
  local e=geLua.selected()
  if not e or e.kind~='car' then return nil end
  return e.instance.getHandlingEditSnapshot()
end
function M.selectorSetCurrentGELuaHandling(id,value,gesture)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getHandlingEditSnapshot()
  local ok,reason=e.instance.setHandlingEdit(id,value)
  if ok then recordCustom(e,'handling',id,before,e.instance.getHandlingEditSnapshot(),gesture) end
  return ok,reason
end
function M.selectorResetCurrentGELuaHandling()
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getHandlingEditSnapshot()
  local ok,reason=e.instance.resetHandlingEdits()
  if ok then recordCustom(e,'handling','reset',before,e.instance.getHandlingEditSnapshot()) end
  return ok,reason
end
function M.selectorCurrentGELuaWheels()
  local e=geLua.selected()
  if not e or e.kind~='car' then return nil end
  local slots,options,installed,categories=e.instance.getWheelChoices()
  return {slots=slots,options=options,installed=installed,categories=categories}
end
function M.selectorApplyCurrentGELuaWheel(id,part)
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local _,_,before=e.instance.getWheelChoices()
  local old=before[id]
  local ok,reason=e.instance.setWheelUpgrade(id,part)
  if ok then
    local _,_,installed=e.instance.getWheelChoices()
    recordCustom(e,'wheel',id,old,installed[id])
  end
  return ok,reason
end
function M.selectorRefreshGELuaUpgrades()
  return require('envTraffic/catalog/upgrades').refresh()
end
function M.selectorApplyCurrentGELuaPaint(paint)
  local e=geLua.selected()
  if not e then return false,'No SAndreasNG vehicle focused' end
  local before=paintState(e.instance)
  local ok,reason=M.selectorApplyGELuaPaint(e.id,paint)
  if ok then recordCustom(e,'paint','paint',before,paintState(e.instance)) end
  return ok,reason
end
function M.selectorCurrentGELuaCustomizeHistory()
  local e=geLua.selected()
  return e and e.kind=='car' and customizeHistory.status(e.id) or nil
end
function M.selectorEndCurrentGELuaCustomizeHistoryGesture()
  local e=geLua.selected()
  if e then customizeHistory.finish(e.id) end
end
local function replayCustomization(e,entry,values)
  local instance=e.instance
  if entry.kind=='adjust' then
    return instance.restoreCosmeticAdjustment(entry.target,values)
  elseif entry.kind=='handling' then
    return instance.restoreHandlingEditSnapshot(values)
  elseif entry.kind=='paint' then
    return instance.applyPaintSelection(values.colors,values.finish)
  elseif entry.kind=='paintjob' then
    local ok,reason=instance.applyPaintJobSelection(values.id)
    if not ok then return ok,reason end
    return instance.applyPaintSelection(values.colors,values.finish)
  elseif entry.kind=='upgrade' then
    local ok,reason=instance.setUpgrade(entry.target,values.part)
    if not ok then return ok,reason end
    return instance.restoreAllCosmeticAdjustments(values.adjustments)
  elseif entry.kind=='wheel' then
    return instance.setWheelUpgrade(entry.target,values)
  elseif entry.kind=='allowAll' then
    return instance.setAllowAllUpgrades(values)
  elseif entry.kind=='otherCosmetic' then
    return instance.restoreOtherCosmetic(entry.target,values)
  elseif entry.kind=='extras' then
    return instance.setExtraChoice(values)
  elseif entry.kind=='licensePlate' then
    return instance.setLicensePlateText(values.text,values.design)
  elseif entry.kind=='configSave' then
    return carConfigs.set(instance.getManagerStatus().model,entry.target,values)
  elseif entry.kind=='configLoad' then
    local ok,reason=applyCurrentCarConfig(e,values)
    return ok,reason
  end
  return false,'Unknown customization operation'
end
function M.selectorUndoCurrentGELuaCustomization()
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  e.instance.endCosmeticAdjustmentGesture()
  return customizeHistory.step(e.id,true,function(entry,values)
    return replayCustomization(e,entry,values)
  end)
end
function M.selectorRedoCurrentGELuaCustomization()
  local e=geLua.selected()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  e.instance.endCosmeticAdjustmentGesture()
  return customizeHistory.step(e.id,false,function(entry,values)
    return replayCustomization(e,entry,values)
  end)
end
function M.selectorRepairGELua(id)
  local e=geLua.get(id)
  if not e then return false,'SAndreasNG vehicle no longer exists' end
  if e.kind=='car' then
    local ok,reason=M.geLuaRepair(id)
    if ok then
      destructionVfx.extinguishVehicle('gelua',id)
      destructionVfx.extinguishCarSmoke(id)
    end
    return ok,reason
  end
  -- Boat and hovercraft rigs have no repair operation; reconstruct their
  -- physics at the live pose without changing the saved respawn checkpoint.
  local ok,reason
  if e.kind=='boat' or e.kind=='hovercraft' then
    ok,reason=e.instance.resetPhysics(e.instance.getResetPose())
  else
    ok,reason=e.instance.repair()
  end
  if ok then
    geLua.restoreHealth(e)
    destructionVfx.extinguishVehicle('gelua',id)
  end
  return ok,reason
end

function M.selectorReplaceCurrent(kind,model,carSelection)
  -- A saved configuration of the car we are currently driving is an edit,
  -- not a new GELua instance. Default and different models retain replacement.
  if kind=='Cars' and carSelection and carSelection.configData then
    local current=geLua.selected()
    if current and current.kind=='car' and
      current.instance.getManagerStatus().model==model and
      (controlCarrier.isSelected() or current.instance.isCameraAttached()) then
      current.instance.endCosmeticAdjustmentGesture()
      customizeHistory.finish(current.id)
      local saved=carSelection.configData
      local ok,reason=carConfigState.validate(saved,model)
      if not ok then return false,reason end
      local loaded,before=applyCurrentCarConfig(current,saved)
      if not loaded then return false,before end
      recordCustom(current,'configLoad',saved.name,before,
        carConfigState.capture(current.instance,saved.name))
      return true,current.id,'loaded-active'
    end
  end
  local previousKind,previousId
  if controlCarrier.isSelected() then
    local e=geLua.selected()
    if e then previousKind='gelua';previousId=e.id end
  else
    local v=be:getPlayerVehicle(0)
    if v then
      local native=nativeVehicles.find(v:getID())
      if native then previousKind='native';previousId=v:getID() end
    end
    if not previousId then
      local e=geLua.selected()
      if e and e.instance.isCameraAttached() then
        previousKind='gelua';previousId=e.id
      elseif saFleet.hasManualControl() then
        previousKind='vlua';previousId=saFleet.getManualControlId()
      end
    end
  end
  local targetPose
  if previousId then
    targetPose=selectorCurrentPose(previousKind,previousId)
    if not targetPose then return false,'Current vehicle has no available physics pose' end
  else
    local p=core_camera.getPosition()
    local f=core_camera.getForward()
    local terra=require('envTraffic/bridge/terraEnvironment')
    local terrain=terra.getSurfaceHeightBelow(p.x,p.y,p.z+1000)
    local road=terra.getStaticGroundHeight(p.x,p.y,p.z+30,100)
    local ground=math.max(terrain or -math.huge,road or -math.huge)
    targetPose={pos={x=p.x,y=p.y,z=math.max(p.z,ground+3)},forward=f}
  end
  -- Preserve position and horizontal heading, but remove pitch and roll.
  local f=targetPose.forward
  local length=math.sqrt(f.x*f.x+f.y*f.y)
  if length<1e-6 then
    f=core_camera.getForward()
    length=math.sqrt(f.x*f.x+f.y*f.y)
  end
  if length<1e-6 then f={x=0,y=1};length=1 end
  targetPose={pos=targetPose.pos,
    forward={x=f.x/length,y=f.y/length,z=0},up={x=0,y=0,z=1}}
  local ok,id,reason
  if kind=='Cars' then ok,id,reason=M.geLuaSpawnCar(carSelection)
  elseif kind=='Helicopters' then ok,id,reason=M.geLuaSpawnHelicopter(carSelection or model)
  elseif kind=='Planes' then ok,id,reason=M.geLuaSpawnPlane(carSelection or model)
  elseif kind=='Boats' then ok,id,reason=M.geLuaSpawnBoat(carSelection or model)
  elseif kind=='Hovercraft' then ok,id,reason=M.geLuaSpawnHovercraft(carSelection or model)
  else return false,'Unknown selector vehicle type' end
  if not ok then return false,id end
  local placed,placeReason=geLua.placeAt(id,targetPose)
  if not placed then
    M.geLuaDelete(id)
    return false,'Replacement could not be positioned: '..tostring(placeReason)
  end
  controlCarrier.syncHome(geLua.get(id))
  if not previousId then return true,id,reason end
  local removed,why
  if previousKind=='gelua' then removed,why=M.geLuaDelete(previousId)
  elseif previousKind=='native' then
    -- The replacement is already selected; do not activate the native
    -- deletion command's unrelated fallback vehicle.
    vehicleCycler.beginNativeDelete(previousId)
    removed,why=nativeVehicles.remove(previousId,true)
    vehicleCycler.finishNativeDelete(previousId)
  else removed,why=saFleet.deleteSelectorReplacedTraffic(previousId) end
  if not removed then
    return false,'Replacement positioned, but previous vehicle could not be deleted: '..tostring(why)
  end
  return true,id,reason
end

local function registerSpawnedGeLua(id)
  local e=geLua.get(id)
  local rig=e.instance
  if e.kind=='helicopter' or e.kind=='plane' then
    if rig.getMissileAimTransform() then
      missileVisuals.prepare(rig,rig.getModel())
      missileSfx.prepare()
    end
    if (e.kind=='helicopter' and rig.getModel()=='polmav') or rig.getMachineGunFiringTransform() then
      gunVisuals.prepare(rig,rig.getModel())
      gunImpactParticles.prepare()
      gunSfx.prepare()
    end
  end
  vehicleCycler.registerGeLua(id)
  if e.kind=='car' and not e.audioCarrierDisabled then nativeAudio.attach(id,rig) end
end

-- Dedicated public pursuit helicopter; the managed AI registry owns its assignment.
;(function()
  local pursuitId,autoView,activationRange=nil,false,100
  local view,previousView,previousCam
  local elapsed,cameraUnavailable=0,false
  local sightSamples,sightKind,sightId=0,nil,nil
  local autoRespawn,respawnDelay=true,15
  local respawnAge,retryIn=nil,0
  local function clearRespawn() respawnAge=nil;retryIn=0 end
  local function crashed(e)
    local s=e.instance.getGrabPhysicsState()
    return e.disabled or e.instance.isWaterDisabled() or s.mainRotorDetached or s.tailBoomGroundShutdown
  end
  local models={hunter=true,polmav=true,maverick=true}
  local function releaseView(restore)
    sightSamples,sightKind,sightId=0,nil,nil
    if not view then return end
    if remoteView==view then
      remoteView=nil
      if restore and not commands.isFreeCamera() and core_camera.getActiveCamName()=='ellexiumOrbit' then
        remoteView=previousView
        if previousCam then core_camera.setByName(0,previousCam,true) end
      end
    end
    view,previousView,previousCam=nil,nil,nil
  end
  local function viewActive()
    return view~=nil and remoteView==view and not commands.isFreeCamera()
      and core_camera.getActiveCamName()=='ellexiumOrbit' and view.aimLock
  end
  local function reconcileView()
    if not view then return false end
    local kind,id=managedAI.playerTarget()
    -- A control handoff is not an explicit camera override. The normal
    -- selection path chooses its camera before we reacquire the tracking view.
    if kind~=view.playerKind or id~=view.playerId then
      releaseView(false);cameraUnavailable=false;elapsed=.1
      return false
    end
    if viewActive() then return true end
    local mode=managedAI.assignment('gelua',pursuitId)
    local e=geLua.get(pursuitId)
    if mode and e and not crashed(e)
        and not missionVehicle.active() and not M.pmCollision.active then
      autoView=false
    end
    releaseView(false)
    return false
  end
  function M.cycleVehicle(direction)
    if missionVehicle.active() then return false,'Vehicle switching is managed by the mission' end
    local tracking=reconcileView()
    local ok,reason=vehicleCycler.cycle(direction,tracking)
    if ok and tracking then
      releaseView(false);cameraUnavailable=false;elapsed=.1
    end
    return ok,reason
  end
  local function clearSight(e,kind,id)
    local heli=e.instance.getCameraTarget(true)
    if not heli then return nil end
    local ox=heli.pos.x+heli.up.x*heli.centerHeight
    local oy=heli.pos.y+heli.up.y*heli.centerHeight
    local oz=heli.pos.z+heli.up.z*heli.centerHeight
    local x,y,z
    if kind=='native' then
      local v=be:getObjectByID(id)
      if not v then return nil end
      local center=v:getSpawnWorldOOBB():getCenter()
      x,y,z=center.x,center.y,center.z
    else
      local target
      if kind=='traffic' then
        target=saFleet.getCameraTarget(id,true)
      else
        local actor=geLua.get(id)
        target=actor and actor.instance.getCameraTarget(true)
      end
      if not target then return nil end
      x=target.pos.x+target.up.x*target.centerHeight
      y=target.pos.y+target.up.y*target.centerHeight
      z=target.pos.z+target.up.z*target.centerHeight
    end
    local dx,dy,dz=x-ox,y-oy,z-oz
    local distance=math.sqrt(dx*dx+dy*dy+dz*dz)
    -- Use the same airframe anchor for release and reacquisition, independent of orbit zoom.
    return distance==0 or not terraEnvironment.castStaticRay(ox,oy,oz,dx/distance,dy/distance,dz/distance,distance)
  end
  function M._pursuitCameraTick(dt)
    if not autoView or not pursuitId then return end
    if missionVehicle.active() or M.pmCollision.active then releaseView(false);return end
    if view then
      reconcileView()
      if not autoView then return end
    end
    elapsed=elapsed+dt
    if elapsed<.1 then return end
    elapsed=elapsed%.1
    local mode=managedAI.assignment('gelua',pursuitId)
    local kind,id=managedAI.playerTarget()
    local e=geLua.get(pursuitId)
    if not mode or not e or crashed(e) or not kind or kind=='walking' then
      releaseView(true);cameraUnavailable=false;return
    end
    local p=managedAI.motion('gelua',pursuitId)
    local target=managedAI.motion(kind,id)
    if not p or not target then releaseView(true);return end
    local d2=(p.x-target.x)^2+(p.y-target.y)^2+(p.z-target.z)^2
    if d2>(activationRange+20)^2 then releaseView(true);cameraUnavailable=false;return end
    if not view and (cameraUnavailable or d2>activationRange^2 or commands.isFreeCamera()) then
      sightSamples,sightKind,sightId=0,nil,nil
      return
    end
    if not terraEnvironment.hasStaticRays() then releaseView(true);return end
    if kind~=sightKind or id~=sightId then
      sightSamples,sightKind,sightId=0,kind,id
    end
    local clear=clearSight(e,kind,id)
    if clear==nil then releaseView(true);return end
    if view then
      sightSamples=clear and 0 or sightSamples+1
      if sightSamples>=15 then releaseView(true) end
      return
    end
    sightSamples=clear and sightSamples+1 or 0
    if sightSamples<15 then return end
    sightSamples=0
    -- Optional external camera extension; do not hijack the native camera when absent.
    local loaded,ctor=pcall(require,'core/cameraModes/ellexiumOrbit')
    if not loaded or type(ctor)~='function' then cameraUnavailable=true;return end
    previousCam=core_camera.getActiveCamName()
    previousView=remoteView
    view={kind='gelua',id=pursuitId,aimLock=true,playerKind=kind,playerId=id,drivenNativeId=kind=='native' and id or nil}
    remoteView=view
    commands.setGameCamera()
    core_camera.setByName(0,'ellexiumOrbit',true)
  end
  function M._releasePursuitCamera(restore) releaseView(restore) end
  function M._pursuitRemoved(kind,id)
    if previousView and ((previousView.kind==kind and previousView.id==id) or (kind=='native' and previousView.drivenNativeId==id)) then previousView=nil end
    if kind=='gelua' and id==pursuitId then
      releaseView(true);pursuitId=nil;cameraUnavailable=false;elapsed=0;clearRespawn()
    elseif view and kind==view.playerKind and id==view.playerId then
      releaseView(false)
    end
  end
  function M._resetPursuit()
    releaseView(false);pursuitId=nil;autoView=false;activationRange=100;cameraUnavailable=false;elapsed=0
    autoRespawn=true;respawnDelay=15;clearRespawn()
  end
  function M.getPursuitState()
    local e=pursuitId and geLua.get(pursuitId)
    local mode=pursuitId and managedAI.assignment('gelua',pursuitId)
    local cameraActive=reconcileView()
    local disabled=e and crashed(e)
    return {id=pursuitId,model=e and e.instance.getModel(),mode=mode,autoCamera=autoView,range=activationRange,
      cameraActive=cameraActive,disabled=disabled,autoRespawn=autoRespawn,respawnDelay=respawnDelay,
      respawnRemaining=disabled and mode and respawnAge and math.max(0,math.ceil(respawnDelay-respawnAge)),
      cameraAvailable=M.hasEllexiumSupport()}
  end
  function M.setPursuitCamera(enabled)
    if type(enabled)~='boolean' then return false,'Invalid camera option' end
    autoView=enabled;cameraUnavailable=false;elapsed=.1
    sightSamples,sightKind,sightId=0,nil,nil
    if not enabled then releaseView(true) end
    return true
  end
  function M.setPursuitRange(value)
    if type(value)~='number' or value~=value then return false,'Invalid camera distance' end
    activationRange=math.max(50,math.min(150,math.floor(value+.5)))
    return true
  end
  function M.setPursuitRespawn(enabled)
    if type(enabled)~='boolean' then return false,'Invalid respawn option' end
    autoRespawn=enabled
    if not enabled then clearRespawn() end
    return true
  end
  function M.setPursuitRespawnDelay(value)
    if type(value)~='number' or value~=value then return false,'Invalid respawn delay' end
    respawnDelay=math.max(5,math.min(120,math.floor(value+.5)))
    retryIn=0
    return true
  end
  local function deploy(model,mode,kind,id,wreck,cam,bounds)
    local ready,why=requireSpawnReady()
    if not ready then return false,why end
    local p,f=managedAI.motion(kind,id)
    if not p then return false,'Target has no active pose' end
    local length=math.sqrt(f.x*f.x+f.y*f.y)
    if length<.01 then return false,'Target heading unavailable' end
    local fx,fy=f.x/length,f.y/length
    if not terraEnvironment.hasStaticRays() then return false,'Helicopter spawn clearance requires Terra static rays' end
    local heliNavigation=require('envTraffic/ai/heliNavigation')
    local carrierRegistry=require('envTraffic/audio/carrierRegistry')
    -- Deployment-only snapshot; ignore invisible worker/audio carriers.
    local bodies={}
    local function near(q)
      return (q.x-p.x)^2+(q.y-p.y)^2<200^2
    end
    local function add(p,r)
      bodies[#bodies+1]={x=p.x,y=p.y,z=p.z,r=r}
    end
    local function addCar(c)
      local p=c.state.pos
      if not near(p) then return end
      local h=c.halfHeight or c.vehicleDef.halfHeight
      local length=math.max(c.frontExtent,c.rearExtent)
      -- A sphere around the body accounts for arbitrary orientation.
      local r=math.sqrt(length^2+c.halfWidth^2+h^2)
      add(p,r)
    end
    geLua.each(function(e)
      local p=e.instance.getManagedMotion()
      if p and near(p) then
        local c=e.instance.getTrafficDebugCar()
        if c then
          addCar(c)
          if e.kind=='helicopter' then
            local rotor=e.instance.getGrabPhysicsState().mainRotorCollision
            if rotor then
              local hub=rotor.pivot
              local radius=rotor.radius+math.sqrt(hub.x^2+hub.y^2+hub.z^2)+rotor.thickness
              add(p,radius)
            end
          end
        end
      end
    end)
    saFleet.eachNavigationDebugCar(function(c)
      if not c._ambientAwaitingPose then addCar(c) end
    end)
    for i=0,be:getObjectCount()-1 do
      local v=be:getObject(i)
      if v and v:getActive() and not carrierRegistry.contains(v:getID()) then
        local model=v:getJBeamFilename()
        if model~='envtrafficcarrier' and model~='envtrafficcontrol' and model~='envtrafficaudio' and near(v:getPosition()) then
          local box=v:getSpawnWorldOOBB()
          local ext=box:getHalfExtents()
          local r=math.sqrt(ext.x^2+ext.y^2+ext.z^2)
          add(box:getCenter(),r)
        end
      end
    end
    local function occupied(x,y,low,top,r)
      for _,b in ipairs(bodies) do
        if b.z+b.r>=low and b.z-b.r<=top and (b.x-x)^2+(b.y-y)^2<=(r+b.r)^2 then return true end
      end
      return false
    end
    local forward={x=fx,y=fy,z=0}
    local placement={pos=p,forward=forward}
    if wreck then
      local lod=require('envTraffic/presentation/lod')
      local pos,reason=heliNavigation.findAirSpawn(bounds,p,forward,occupied,function(q,r)
        return not lod.sphereVisible(cam,q,r)
      end)
      if not pos then return false,reason end
      placement.pos=pos;placement.airborne=true
    else
      placement.resolveGround=function(state,shell,bottom,resolvePose)
        return heliNavigation.findGroundSpawn(state,shell,bottom,p,resolvePose,occupied)
      end
    end
    if not wreck and simTimeAuthority.getPause() then simTimeAuthority.pause(false) end
    local ok,actor=geLua.spawn('helicopter',model,placement,nil,false)
    if not ok then return false,actor end
    registerSpawnedGeLua(actor)
    local assigned,reason=managedAI.command('gelua',actor,mode,'player',0)
    if not assigned then M.geLuaDelete(actor);return false,reason end
    -- The old actor stays until the replacement has a valid AI assignment.
    if wreck then
      local removed,why=M.geLuaDelete(wreck.id)
      if not removed then M.geLuaDelete(actor);return false,why end
    end
    pursuitId=actor;cameraUnavailable=false;elapsed=.1;clearRespawn()
    return true
  end
  function M.deployPursuit(model,mode)
    if pursuitId then return false,'Delete the deployed helicopter first' end
    if not models[model] or (mode~='follow' and mode~='pursue') then return false,'Invalid helicopter or behavior' end
    if missionVehicle.active() or M.pmCollision.active then return false,'Pursuit is unavailable during missions or PM isolation' end
    local kind,id=managedAI.playerTarget()
    if not kind then return false,'Enter a playable vehicle or walking mode first' end
    if (kind=='gelua' or kind=='native') and managedAI.status(kind,id) then return false,'Select a player-controlled vehicle first' end
    return deploy(model,mode,kind,id)
  end
  function M._pursuitRespawnTick(dt)
    if not autoRespawn or not pursuitId or dt<=0 or missionVehicle.active() or M.pmCollision.active then return end
    local e=geLua.get(pursuitId)
    if not e or not crashed(e) then clearRespawn();return end
    local mode=managedAI.assignment('gelua',pursuitId)
    if not mode then clearRespawn();return end
    respawnAge=(respawnAge or 0)+dt
    if respawnAge<respawnDelay then return end
    retryIn=retryIn-dt
    if retryIn>0 then return end
    retryIn=.1
    local kind,id=managedAI.playerTarget()
    if not kind then return end
    local lod=require('envTraffic/presentation/lod')
    local cam=lod.camera()
    if not cam then return end
    local bounds=e.instance.getPursuitSpawnEnvelope()
    local p=e.instance.getGrabPhysicsState().pos
    if lod.sphereVisible(cam,p,bounds.sphereRadius) then return end
    retryIn=1
    deploy(e.instance.getModel(),mode,kind,id,e,cam,bounds)
  end
  function M.setPursuitMode(mode)
    if not pursuitId or (mode~='follow' and mode~='pursue') then return false,'No active pursuit helicopter or invalid mode' end
    local currentMode=managedAI.assignment('gelua',pursuitId)
    if not currentMode then return false,'AI assignment ended; delete and redeploy the helicopter' end
    return managedAI.command('gelua',pursuitId,mode,'player',0)
  end
  function M.deletePursuit()
    if not pursuitId then return true end
    return M.geLuaDelete(pursuitId)
  end
end)()

function M.geLuaSpawnCar(path)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local saved=type(path)=='table' and path.configData
  if saved then
    local valid,validation=carConfigState.validate(saved)
    if not valid then return false,validation end
    if path.path~=saved.vehicle.path then return false,'Config belongs to another car descriptor' end
  end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  local previous=geLua.selectedId()
  detachTrafficCamera(false)
  local ok,id,cameraReason=geLua.spawnCar(path)
  if ok and saved then
    local entry=geLua.get(id)
    local loaded,loadError=carConfigState.apply(entry.instance,saved)
    if not loaded then
      geLua.remove(id)
      if previous and geLua.get(previous) then
        geLua.select(previous)
        bindSelectedGeLua()
      end
      return false,'Saved car config failed: '..tostring(loadError)
    end
  end
  if ok then
    registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end
function M.geLuaSpawnHelicopter(model)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  local ok,id,cameraReason=geLua.spawnHelicopter(model)
  if ok then
    registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end


-- Airplane catalog: the model and its original GTA base/$ handling travel
-- together through vehicle.json, as they do in the helicopter catalog.
function M.geLuaSpawnPlane(model)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  model=model or planeSpawnModel or aircraftAssets.catalog('plane')[1]
  if not model then return false,'No airplane models found under /EnvTraffic_Airplanes/' end
  local ok,id,cameraReason=geLua.spawnPlane(model)
  if ok then
    registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end
function M.saPlaneSetTailwheelContinuousYawResistance(enabled)
  return require('envTraffic/manual/airplaneCollision').setTailwheelContinuousYawResistanceEnabled(enabled)
end
function M.saPlaneGetTailwheelContinuousYawResistance()
  return require('envTraffic/manual/airplaneCollision').getTailwheelContinuousYawResistanceEnabled()
end
function M.saPlaneSpawn() return M.geLuaSpawnPlane(planeSpawnModel) end
function M.saPlaneSetModel(model)
  local asset,why=aircraftAssets.resolve('plane',model)
  if not asset then return false,why end
  planeSpawnModel=asset.model
  return true
end
-- Backwards-compatible API name; now selects a catalog model, not a preset.
M.saPlaneSetHandlingPair=M.saPlaneSetModel
function M.saPlaneSetHandlingLines(baseLine,flightLine)
  local e=geLua.selected()
  if not e or e.kind~='plane' then return false,'select a GELua airplane first' end
  return e.instance.setHandlingLines(baseLine,flightLine)
end
function M.saPlaneSetCameraEnabled(enabled)
  local e=geLua.selected()
  if not e or e.kind~='plane' then return false,'select a GELua airplane first' end
  if enabled then return M.geLuaSelect(e.id) end
  local ok,why=e.instance.setCameraEnabled(false)
  M._refreshControlLegend(true)
  return ok,why
end
function M.saPlaneSetKey(name,value)
  local e=geLua.selected()
  return e and (e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat') and e.instance.setKey(name,value) or false
end
function M.saPlaneToggleGear()
  local e=geLua.selected()
  return e and e.kind=='plane' and e.instance.toggleGear() or false
end
function M.saPlaneSetInput(name,value)
  local e=geLua.selected()
  return e and e.kind=='plane' and e.instance.setInput(name,value) or false
end
-- Console control for the selected GELua aircraft. No new keybinds or
-- GTA pad-structure dependencies are required.
function M.saPlaneSetGearDown(down)
  local e=geLua.selected()
  if not e or e.kind~='plane' then return false,'select a GELua airplane first' end
  return e.instance.setGearDown(down)
end
function M.saPlaneSetGearAutomatic(on)
  local e=geLua.selected()
  if not e or e.kind~='plane' then return false,'select a GELua airplane first' end
  return e.instance.setGearAutomatic(on)
end
function M.saPlaneGetGearStatus()
  local e=geLua.selected()
  return e and e.kind=='plane' and e.instance.getGearStatus() or nil
end
-- Visual-only per-model landing-gear cover placement editor. Live edits
-- are intentionally separate from disk writes; Save is an explicit action.
function M.saPlaneGetGearPlacement(model,part)
  return gearPlacementSettings.get(model,part)
end
function M.saPlaneSetGearPlacement(model,forward,up,rotation,part)
  return gearPlacementSettings.set(model,forward,up,rotation,part)
end
function M.saPlaneSaveGearPlacement()
  return gearPlacementSettings.save()
end
function M.saPlaneResetGearPlacement(model)
  return gearPlacementSettings.reset(model)
end
function M.saPlaneReloadGearPlacement()
  return gearPlacementSettings.reload()
end
-- Read-only inferred regions and independent per-model user adjustments.
function M.saPlaneGetEngineRegions(model) return aircraftEngineRegions.get(model) end
function M.saPlaneSetEngineRegion(model,id,forward,side,up,size,enabled)
  return aircraftEngineRegions.set(model,id,forward,side,up,size,enabled)
end
function M.saPlaneSetEngineRegionsDebug(enabled) return aircraftEngineRegions.setDebug(enabled) end
function M.saPlaneReinferEngineRegions(model) return aircraftEngineRegions.reinfer(model) end
function M.saPlaneResetEngineRegions(model) return aircraftEngineRegions.reset(model) end
function M.saPlaneSaveEngineRegions() return aircraftEngineRegions.save() end
function M.saPlaneReloadEngineRegions() return aircraftEngineRegions.reload() end
function M.saPlaneSetDebug(value)
  local e=geLua.selected()
  if not e or e.kind~='plane' then return false end
  return e.instance.setDebug(value)
end

-- Hovercraft catalog. Its independent frozen VORTEX physics remains in P07;
-- appearance, physical COL and handling are sourced from converted descriptors.
function M.geLuaSpawnHovercraft(model)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  model=model or hoverSpawnModel or aircraftAssets.catalog('hovercraft')[1]
  if not model then return false,'No hovercraft models found under /EnvTraffic_Hovercraft/' end
  local ok,id,cameraReason=geLua.spawnHovercraft(model)
  if ok then
    registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end
-- Dedicated GELua boats. All model and handling data are converter-authored.
function M.geLuaSpawnBoat(model)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  model=model or boatSpawnModel or boatAssets.catalog()[1]
  if not model then return false,'No boat models found under /EnvTraffic_Boats/' end
  local ok,id,cameraReason=geLua.spawnBoat(model)
  if ok then
    registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end
function M.saBoatSpawn() return M.geLuaSpawnBoat(boatSpawnModel) end
function M.spawnLabVehiclePack(rows,spawnAudio)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local origin,direction=core_camera.getPosition(),core_camera.getForward()
  local length=math.sqrt(direction.x^2+direction.y^2)
  if length<1e-6 then return false,'Aim the camera horizontally before spawning a pack' end
  local forward={x=direction.x/length,y=direction.y/length,z=0}
  local catalog=require('envTraffic/catalog/catalog')
  local edge=15
  local spawned,failures=0,{}
  for _,row in ipairs(rows) do
    local extent
    if row.kind=='car' then
      local def=catalog.getDefinitionByPath(row.path)
      if def then extent=def.lineupHalfDepth end
    else
      local geometry=row.descriptor.geometry
      local bounds=geometry.bounds or geometry.chassisBounds
      local lo,hi=type(bounds)=='table' and bounds.minimum,type(bounds)=='table' and bounds.maximum
      local y0,y1=type(lo)=='table' and tonumber(lo[2]),type(hi)=='table' and tonumber(hi[2])
      if y0 and y1 and y1>y0 then
        extent=math.max(math.abs(y0),math.abs(y1))
        if row.kind=='helicopter' then
          extent=math.max(extent,math.abs(tonumber(lo[1]) or 0),math.abs(tonumber(hi[1]) or 0))
        end
      end
    end
    if not extent then
      failures[#failures+1]=row.model..': missing or invalid geometry bounds'
    else
      local distance=edge+extent
      local x,y=origin.x+forward.x*distance,origin.y+forward.y*distance
      local ground=terraEnvironment.getSurfaceHeightBelow(x,y,origin.z+1000)
      local probeZ=math.max(origin.z+30,(ground or origin.z)+3)
      local road=terraEnvironment.getStaticGroundHeight(x,y,probeZ,100)
      local z=math.max(ground or -math.huge,road or -math.huge)
      if z==-math.huge then z=origin.z end
      local placement={pos={x=x,y=y,z=z},forward=forward}
      local ok,id=geLua.spawn(row.kind,row.kind=='car' and row.path or row.model,placement,spawnAudio)
      if ok then
        registerSpawnedGeLua(id)
        spawned=spawned+1
        edge=distance+extent+3
      else failures[#failures+1]=row.model..': '..tostring(id) end
    end
  end
  return true,spawned,failures
end

function M.saBoatSetModel(model)
  local asset,why=boatAssets.resolve(model)
  if not asset then return false,why end
  boatSpawnModel=asset.model
  return true
end
function M.saBoatSetHandlingLines(base,boat)
  local e=geLua.selected()
  if not e or e.kind~='boat' then return false,'Select a boat first' end
  return e.instance.setHandlingLines(base,boat)
end
function M.saBoatSetCameraEnabled(enabled)
  local e=geLua.selected()
  if not e or e.kind~='boat' then return false,'select a GELua boat first' end
  if enabled then return M.geLuaSelect(e.id) end
  local ok,why=e.instance.setCameraEnabled(false)
  M._refreshControlLegend(true)
  return ok,why
end
function M.saBoatSetKey(name,value)
  local e=geLua.selected()
  return e and e.kind=='boat' and e.instance.setKey(name,value) or false
end
function M.saBoatSetInput(name,value)
  local e=geLua.selected()
  return e and e.kind=='boat' and e.instance.setInput(name,value) or false
end
function M.saBoatSetDebug(value)
  local e=geLua.selected()
  return e and e.kind=='boat' and e.instance.setDebug(value) or false
end
function M.saHoverSpawn() return M.geLuaSpawnHovercraft(hoverSpawnModel) end
function M.saHoverSetModel(model)
  local asset,why=aircraftAssets.resolve('hovercraft',model)
  if not asset then return false,why end
  hoverSpawnModel=asset.model
  return true
end
M.saHoverSetHandlingPair=M.saHoverSetModel
function M.saHoverSetCameraEnabled(enabled)
  local e=geLua.selected()
  if not e or e.kind~='hovercraft' then return false,'select a GELua hovercraft first' end
  if enabled then return M.geLuaSelect(e.id) end
  local ok,why=e.instance.setCameraEnabled(false)
  M._refreshControlLegend(true)
  return ok,why
end
function M.saHoverSetKey(name,value)
  local e=geLua.selected()
  return e and e.kind=='hovercraft' and e.instance.setKey(name,value) or false
end
function M.saHoverSetInput(name,value)
  local e=geLua.selected()
  return e and e.kind=='hovercraft' and e.instance.setInput(name,value) or false
end
function M.saHoverSetDebug(value)
  local e=geLua.selected()
  return e and e.kind=='hovercraft' and e.instance.setDebug(value) or false
end

function M.saBrickSpawn()
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  if worldCapture.active() and worldCapture.status().kind=='manual' then worldCapture.finish('manual_respawn') end
  manualCapture.force("manual_respawn")
  saFleet.setManualCollisionCapture(false,manualCapture.session())
  saHeli.setCameraEnabled(false)
  local snap=saBrick.getSnapshot()
  local ok,id= M.geLuaSpawnCar(snap and snap.vehiclePath)
  return ok,id
end
function M.useManualTestVehicle(path)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  if worldCapture.active() and worldCapture.status().kind=='manual' then worldCapture.finish('manual_replaced') end
  manualCapture.force("manual_replaced")
  saFleet.setManualCollisionCapture(false,manualCapture.session())
  return M.geLuaSpawnCar(path)
end
-- Explicit diagnostic PM refresh.
function M.saPMSubmissionStatus() return pmMaterialFirst.snapshot() end

function M.rebuildSelectedPMVisuals()
  local e=geLua.selected()
  if not e then return false,'select a GELua vehicle first' end
  return e.instance.rebuildProceduralVisuals()
end

function M.saBrickReset()
  local ready,why=requireTerraGround()
  if not ready then return false,why end
  if worldCapture.active() and worldCapture.status().kind=='manual' then worldCapture.finish('manual_reset') end
  manualCapture.force("manual_reset")
  saFleet.setManualCollisionCapture(false,manualCapture.session())
  local selected=geLua.selected()
  local ok,reason
  if selected and selected.kind=='car' then ok,reason=M.geLuaReset(selected.id)
  else ok,reason=saBrick.reset() end
  -- Reset preserves the already-created native carrier for this GELua ID.
  return ok,reason
end
function M.saBrickPutOnWheels()
  if manualCapture.active() then manualCapture.event("put_on_wheels",{}) end
  return saBrick.putOnWheels()
end
function M.saBrickDelete()
  if worldCapture.active() and worldCapture.status().kind=='manual' then worldCapture.finish('manual_deleted') end
  manualCapture.force("manual_deleted")
  saFleet.setManualCollisionCapture(false,manualCapture.session())
  local selected=geLua.selected()
  if selected and selected.kind=='car' then return M.geLuaDelete(selected.id) end
  return false,'select a GELua car to delete' 
end
function M.saBrickSetInput(name,value)
  local selectedPlane=geLua.selected()
  if selectedPlane and (selectedPlane.kind=='plane' or selectedPlane.kind=='hovercraft' or selectedPlane.kind=='boat') and selectedPlane.instance.isCameraAttached() then
    local plane=selectedPlane.instance
    if selectedPlane.kind=='boat' then
      if name=='throttle' then return plane.setKey('throttleUp',value) end
      if name=='reverse' then return plane.setKey('throttleDown',value) end
      if name=='left' then return plane.setKey('yawLeft',value) end
      if name=='right' then return plane.setKey('yawRight',value) end
    end
    if name=='throttle' then return plane.setKey('pitchForward',value) end
    if name=='reverse' then return plane.setKey('pitchBack',value) end
    if name=='left' then return plane.setKey('rollLeft',value) end
    if name=='right' then return plane.setKey('rollRight',value) end
    if name=='brake' or name=='handbrake' then return true end
  end
  -- O/L keep their existing manual-car bindings except while the helicopter
  -- camera is attached; then they become forward/backward pitch cyclic.
  -- K/; steer the manual car while detached, but roll the helicopter while attached.
  if saHeli.isCameraAttached() then
    if name=='throttle' then return saHeli.setKey('pitchForward',value) end
    if name=='reverse' then return saHeli.setKey('pitchBack',value) end
    if name=='left' then return saHeli.setKey('rollLeft',value) end
    if name=='right' then return saHeli.setKey('rollRight',value) end
    if name=='brake' or name=='handbrake' then return true end
  end
  -- The existing manual-car bindings control exactly one selected traffic car
  -- while enabled. They fall back to the standalone manual car otherwise.
  if saFleet.hasManualControl() then return saFleet.setManualInput(name,value) end
  return saBrick.setInput(name,value)
end
-- Hold left Ctrl and move the orbit camera to aim the selected tank.
-- Releasing the action preserves the most recent turret yaw and elevation.
function M.saTankCameraAimHold(value)
  if missionVehicle.outro() and (value==true or (tonumber(value) or 0)>0) then return false end
  local wasHeld=tankCameraAimHeld
  tankCameraAimHeld=(value==true or (tonumber(value) or 0)>0)
  if wasHeld and not tankCameraAimHeld then
    -- Stop angular momentum when Ctrl is released, retaining achieved pose.
    saFleet.stopManualTankAim()
    local selected=geLua.selected()
    if selected and selected.kind=='car' and selected.instance and selected.instance.stopTurretAim then
      selected.instance.stopTurretAim()
    end
    saBrick.stopTurretAim()
  end
  return true
end
local function controlledWeaponVehicle()
  local focused=geLua.selected()
  if not focused then return nil end
  if focused.kind=='car' then
    return controlCarrier.isSelected() and focused or nil
  end
  return focused.instance.isCameraAttached() and focused or nil
end
local function weaponBlocked()
  local focused=controlledWeaponVehicle()
  if focused then
    if focused.disabled or focused.instance.getManagerStatus().waterDisabled then
      return true
    end
  elseif saFleet.hasManualControl() and saFleet.isManualDisabled() then
    return true
  elseif saBrick.disabled or saBrick.getManagerStatus().waterDisabled then
    return true
  end
  return false
end
local function fireTankWeapon()
  local focused=controlledWeaponVehicle()
  if focused and focused.kind~='car' then return false,'Selected vehicle is not a tank' end
  local pos,dir,owner
  if focused and focused.kind=='car' and focused.instance
      and focused.instance.getTankFiringTransform then
    pos,dir=focused.instance.getTankFiringTransform()
    owner=focused.instance
  elseif saFleet.hasManualControl() and saFleet.getManualTankFiringTransform then
    pos,dir=saFleet.getManualTankFiringTransform()
  else
    pos,dir=saBrick.getTankFiringTransform()
    owner=saBrick
  end
  local ok,err=tankShell.fire(pos,dir,owner,geLua)
  if ok then
    local cfg=tankSettings.get()
    customSfx.tankFire(pos)
    local dirx,diry,dirz=-(dir.x or 0),-(dir.y or 0),-(dir.z or 0)+(cfg.recoilVerticalBias or 0)
    local unit=math.sqrt(dirx*dirx+diry*diry+dirz*dirz)
    if unit>1e-8 and cfg.recoilImpulse>0 then
      local recoil={x=dirx/unit,y=diry/unit,z=dirz/unit}
      local forceAt={x=pos.x,y=pos.y,z=pos.z+(cfg.recoilLeverHeight or 0)}
      if owner and owner.applyTankShellImpact then
        owner.applyTankShellImpact(forceAt,recoil,cfg.recoilImpulse)
      elseif saFleet.hasManualControl() then
        saFleet.applyManualTankRecoil(pos,recoil,cfg.recoilImpulse,cfg.recoilLeverHeight)
      end
    end
  end
  return ok,err
end
local function fireAircraftMissile()
  local focused=controlledWeaponVehicle()
  if not focused or (focused.kind~='plane' and focused.kind~='helicopter') then
    return false,'Select an airplane or helicopter'
  end
  return tankShell.fireAircraftWeapon(focused.instance,true)
end
local function fireAircraftMachineGun()
  local focused=controlledWeaponVehicle()
  if not focused or (focused.kind~='plane' and focused.kind~='helicopter') then
    return false,'Select an airplane or helicopter'
  end
  return tankShell.fireAircraftWeapon(focused.instance,false)
end
function M.saPrimaryFire(repeated)
  if missionVehicle.outro() then return false end
  local focused=controlledWeaponVehicle()
  if focused and focused.instance.managedControl then primaryFireHeld=false;return false,'Managed AI owns controls' end
  if geLua.grabOwnsMouse() then
    primaryFireHeld=false
    return false,'Vehicle grab owns left mouse input'
  end
  if primaryFireDebug then
    if not repeated then
      primaryFireRepeatCount=0
      primaryTrace('INPUT',geLua.selected(),'pressed')
    else
      primaryFireRepeatCount=primaryFireRepeatCount+1
      if primaryFireRepeatCount%120==0 then
        primaryTrace('INPUT',geLua.selected(),'repeat '..primaryFireRepeatCount)
      end
    end
  end
  if weaponBlocked() then
    primaryFireHeld=false
    if primaryFireDebug and not repeated then primaryTrace('RESULT',geLua.selected(),'blocked disabled/submerged') end
    return false,'Vehicle disabled or submerged'
  end
  if not repeated then primaryFireHeld=true end
  local selected=controlledWeaponVehicle()
  local ok,reason,weapon
  if selected and (selected.kind=='plane' or selected.kind=='helicopter') then
    if selected.instance.hasMissileWeapon() then
      weapon='missile'
      if primaryFireDebug and not repeated then primaryTrace('DISPATCH',selected,weapon) end
      ok,reason=fireAircraftMissile()
    else
      weapon='machinegun'
      if primaryFireDebug and not repeated then primaryTrace('DISPATCH',selected,weapon) end
      ok,reason=fireAircraftMachineGun()
    end
  else
    weapon='tank'
    if primaryFireDebug and not repeated then primaryTrace('DISPATCH',selected,weapon) end
    ok,reason=fireTankWeapon()
  end
  if primaryFireDebug and not repeated then
    primaryTrace('RESULT',selected,(ok and 'success' or 'failed')..' weapon='..weapon..' reason='..tostring(reason))
  end
  if not repeated and not ok and reason~='Missile reloading' and reason~='Machine gun reloading' then
    log('W',TAG,'Primary weapon: '..tostring(reason))
  end
  return ok,reason
end
function M.saPrimaryFireRelease()
  primaryFireHeld=false
  return true
end
function M.saSecondaryFire(repeated)
  if missionVehicle.outro() then return false end
  local focused=controlledWeaponVehicle()
  if focused and focused.instance.managedControl then secondaryFireHeld=false;return false,'Managed AI owns controls' end
  if weaponBlocked() then
    secondaryFireHeld=false
    return false,'Vehicle disabled or submerged'
  end
  if not repeated then secondaryFireHeld=true end
  local selected=controlledWeaponVehicle()
  if not selected or (selected.kind~='plane' and selected.kind~='helicopter') then
    return false,'Select an airplane or helicopter'
  end
  if not selected.instance.hasMissileWeapon() then return false,'Machine gun is primary for this aircraft' end
  local ok,reason=fireAircraftMachineGun()
  if not repeated and not ok and reason~='Machine gun reloading' then
    log('W',TAG,'Secondary weapon: '..tostring(reason))
  end
  return ok,reason
end
function M.saSecondaryFireRelease()
  secondaryFireHeld=false
  return true
end
function M.saAircraftWeaponButton(weapon,pressed)
  if not pressed then
    if weapon=='primary' then return M.saPrimaryFireRelease() end
    return M.saSecondaryFireRelease()
  end
  local e=controlledWeaponVehicle()
  if not e or (e.kind~='plane' and e.kind~='helicopter') or e.instance.managedControl then return false end
  local rig=e.instance
  if weapon=='primary' then
    if rig.hasMissileWeapon() or rig.hasMachineGunWeapon() then return M.saPrimaryFire() end
  elseif rig.hasMissileWeapon() and rig.hasMachineGunWeapon() then
    return M.saSecondaryFire()
  end
  return false
end
function M.saTankShellStatus() return tankShell.status() end
function M.saGunAudioGetSettings() return gunAudioSettings.get() end
function M.saGunAudioSetSetting(key,value) return gunAudioSettings.set(key,value) end
function M.saTankAudioGetSettings() return tankAudioSettings.get() end
function M.saTankAudioSetSetting(key,value) return tankAudioSettings.set(key,value) end
function M.saAircraftMachineGunGetSettings() return gunSettings.get() end
function M.saAircraftMachineGunSetSetting(key,value) return gunSettings.set(key,value) end
function M.saAircraftMachineGunResetSettings() return gunSettings.reset() end
function M.saAircraftMissileGetSettings() return missileSettings.get() end
function M.saAircraftMissileSetSetting(key,value) return missileSettings.set(key,value) end
function M.saAircraftMissileResetSettings() return missileSettings.reset() end
local missileModelRows,missileModelGeneration
function M.saMissileAppearanceModels()
  local snapshot=missileDiscovery.get()
  if missileModelGeneration==snapshot.generation then return missileModelRows end
  local models={}
  for _,group in ipairs({snapshot.planes,snapshot.helicopters}) do
    for _,row in ipairs(group) do
      local descriptor=row.descriptor
      local entries=(descriptor.dummies or {}).entries or {}
      for _,entry in ipairs(entries) do
        if entry.weaponType=='missile' then
          models[#models+1]={model=row.model,label=descriptor.displayName or row.model,kind=descriptor.format}
          break
        end
      end
    end
  end
  table.sort(models,function(a,b) return a.model<b.model end)
  missileModelRows=models
  missileModelGeneration=snapshot.generation
  return models
end
function M.saMissileAppearanceGet(model) return missileAppearance.get(model) end
function M.saMissileAppearanceDefaults(model) return missileAppearance.defaults(model) end
function M.saMissileAppearancePreview(model,settings) return missileVisuals.showPreview(model,settings) end
function M.saMissileAppearanceHidePreview(model) return missileVisuals.hidePreview(model) end
function M.saMissileAppearanceUpdatePreview(model,settings) return missileVisuals.updatePreview(model,settings) end
function M.saMissileAppearanceApply(model,settings)
  local ok,reason=missileAppearance.apply(model,settings)
  if ok then missileVisuals.applyModel(model) end
  return ok,reason
end
local gunModelRows,gunModelGeneration
function M.saGunAppearanceModels()
  local snapshot=missileDiscovery.get()
  if gunModelGeneration==snapshot.generation then return gunModelRows end
  local models={}
  for _,group in ipairs({snapshot.planes,snapshot.helicopters}) do
    for _,row in ipairs(group) do
      local descriptor=row.descriptor
      local entries=(descriptor.dummies or {}).entries or {}
      local armed=row.model=='polmav' and group==snapshot.helicopters
      if not armed then
        for _,entry in ipairs(entries) do
          if entry.weaponType=='machine_gun' then armed=true;break end
        end
      end
      if armed then models[#models+1]={model=row.model,label=descriptor.displayName or row.model,kind=descriptor.format} end
    end
  end
  table.sort(models,function(a,b) return a.model<b.model end)
  gunModelRows=models
  gunModelGeneration=snapshot.generation
  return models
end
function M.saGunImpactEffectsGet(model) return gunImpactEffects.get(model) end
function M.saGunImpactEffectsDefaults() return gunImpactEffects.defaults() end
function M.saGunImpactEffectsApply(model,settings) return gunImpactEffects.apply(model,settings) end
function M.saGunAppearanceGet(model) return gunAppearance.get(model) end
function M.saGunAppearanceDefaults(model) return gunAppearance.defaults(model) end
function M.saGunAppearancePreview(model,settings) return gunVisuals.showPreview(model,settings) end
function M.saGunAppearanceHidePreview(model) return gunVisuals.hidePreview(model) end
function M.saGunAppearanceUpdatePreview(model,settings) return gunVisuals.updatePreview(model,settings) end
function M.saGunAppearanceApply(model,settings)
  local ok,reason=gunAppearance.apply(model,settings)
  if ok then gunVisuals.applyModel(model) end
  return ok,reason
end
function M.saTankGetSettings() return tankSettings.get() end
function M.saTankSetSetting(key,value) return tankSettings.set(key,value) end
function M.saTankResetSettings() return tankSettings.reset() end
function M.saTankSetAngles(yaw,pitch)
  if saFleet.hasManualControl() then return saFleet.setManualTankAngles(yaw,pitch) end
  local selected=geLua.selected()
  if selected and selected.kind=='car' and selected.instance and selected.instance.setTurretAngles then
    return selected.instance.setTurretAngles(yaw,pitch)
  end
  return saBrick.setTurretAngles(yaw,pitch)
end
function M.saBrickSetClosureAngle(part,angle) return saBrick.setClosureAngle(part,angle) end
M.saBrickSetDoorAngle=M.saBrickSetClosureAngle
function M.saBrickReleaseClosures() return saBrick.releaseClosures() end
function M.saBrickDetachClosure(part) return saBrick.detachClosure(part) end
function M.saBrickDamageShakeBumper(part) return saBrick.damageAndShakeBumper(part) end
function M.saBrickSetDamageSensorDebug(value) return saBrick.setDamageSensorDebug(value) end
function M.saBrickSetDamageSensorBounds(value) return saBrick.setDamageSensorBounds(value) end
function M.saBrickSetDamagePart(part,damaged) return saBrick.setDamagePart(part,damaged) end
function M.saBrickClearDamage() return saBrick.clearDamage() end
local function selectedCarForLights()
  local e=geLua.selected()
  return e and e.kind=='car' and e.instance or nil
end
function M.saBrickSetHeadlights(value)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setHeadlights(value)
end
function M.saBrickSetFoglights(value)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setFoglights(value)
end
function M.setSpotlightEnabled(value) return spotlights.setEnabled(value) end
function M.getSpotlightSnapshot() return spotlights.getSnapshot() end
function M.getVLuaSpotlightCameraRadius() return vluaSpotlightCameraRadius.get() end
function M.setVLuaSpotlightCameraRadius(value) return vluaSpotlightCameraRadius.set(value) end
function M.getVLuaSpotlightCameraRadiusSaveError() return vluaSpotlightCameraRadius.getSaveError() end
function M.getVLuaSpotlightFrustumMargin() return vluaSpotlightFrustumMargin.get() end
function M.setVLuaSpotlightFrustumMargin(value) return vluaSpotlightFrustumMargin.set(value) end
function M.getVLuaSpotlightFrustumMarginSaveError() return vluaSpotlightFrustumMargin.getSaveError() end
function M.setSpotlightTypeEnabled(source,typ,value) return spotlights.setTypeEnabled(source,typ,value) end
function M.setSpotlightRangeMeters(value) return spotlights.setRangeMeters(value) end
function M.setSpotlightGroupRangeMeters(group,value) return spotlights.setGroupRangeMeters(group,value) end
function M.setSpotlightGroupIntensity(group,value) return spotlights.setGroupIntensity(group,value) end
function M.resetSpotlightGroupSettings(group) return spotlights.resetGroupSettings(group) end
function M.setLicensePlateSpotlightTuning(field,value) return spotlights.setLicensePlateTuning(field,value) end
function M.resetLicensePlateSpotlightTuning() return spotlights.resetLicensePlateTuning() end
function M.setTrafficIndicatorSpotlightTest(value) return spotlights.setTrafficIndicatorTest(value) end
function M.groundInput(name,value) return groundControls.input(name,value) end
function M.groundParking() return groundControls.toggleParking() end
function M.groundSignal(side) return groundControls.signal(side) end
function M.groundHorn(value) return groundControls.horn(value) end
function M.groundLightbar() return groundControls.lightbar() end
function M.groundHeadlights() return groundControls.headlights() end
function M.saBrickSetIndicator(side)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setIndicator(side)
end
function M.saBrickSetEmergencyLights(value)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setEmergencyLights(value)
end
function M.saBrickSetEmergencyLightConeAngle(angle)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setEmergencyLightConeAngle(angle)
end
function M.saBrickSetEmergencyLightOriginOffset(offset)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setEmergencyLightOriginOffset(offset)
end
function M.saBrickSetEmergencyLightMode(mode)
  local car=selectedCarForLights()
  if not car then return false,'select a GELua car for light controls' end
  return car.setEmergencyLightMode(mode)
end
function M.saBrickSetHandlingLine(line) return saBrick.setHandlingLine(line) end
function M.saBrickToggleDebug() return saBrick.toggleDebug() end
function M.saBrickCaptureStart()
  local s=saBrick.getCaptureState()
  if not s then return false,'Spawn the standalone manual car first' end
  local ok,result=manualCapture.begin(s.state,s.model,s.path,s.generation)
  if ok then
    saFleet.setManualCollisionCapture(true,result)
    if not worldCapture.active() then worldCapture.begin('manual',nil,{model=s.model,path=s.path,
      generation=s.generation,launchedBy='manual_collision_capture'}) end
  end
  return ok,result
end
function M.saBrickCaptureStop()
  if not manualCapture.active() then return false,'No active capture' end
  local hasWorker=saFleet.setManualCollisionCapture(false,manualCapture.session())
  if worldCapture.active() and worldCapture.status().kind=='manual' then worldCapture.requestStop() end
  return manualCapture.stop(hasWorker)
end
function M._vluaManualCollisionCapture(carrierId,captureSession,rows,workerDrops)
  return manualCapture.worker(carrierId,captureSession,rows,workerDrops)
end
function M._vluaManualCollisionCaptureAck(carrierId,captureSession)
  return manualCapture.ack(captureSession)
end

-- Camera-bound world capture: no traffic ID picker, no nearest-car fallback.
-- Checking the active camera mode avoids targeting an abandoned attachment if
-- the user switches to another BeamNG camera without pressing Detach.
function M.saTrafficGetWorldCaptureSelection()
  local id=trafficCamera.carId
  if not id or not saFleet.hasCarId(id) or saFleet.isAmbientDormant(id) then return nil end
  if commands and commands.isFreeCamera and commands.isFreeCamera() then return nil end
  if core_camera and core_camera.getActiveCamName then
    local active=core_camera.getActiveCamName()
    if type(active)=='string' and active~='ellexiumOrbit' then return nil end
  end
  return id
end
function M.saWorldCaptureHasManualTarget()
   local e=geLua.selected()
   if e and (e.kind=='helicopter' or e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat') then
     return e.instance.getManagerStatus().active
   end
   return saBrick.getCaptureState()~=nil
 end
 function M.saWorldCaptureStart(requestedId,requestedKind)
  if worldCapture.active() then return false,'Stop the current world capture first' end
  local manual=saBrick.getCaptureState()
  local kind=requestedKind or (manual and 'manual' or 'traffic')
  if kind=='manual' then
    -- A selected non-car GELua instance is a valid manual world-capture target.
    -- Preserve the original manual-car path for its detailed contact trace.
    local selected=geLua.selected()
    if selected and (selected.kind=='helicopter' or selected.kind=='plane' or selected.kind=='hovercraft' or selected.kind=='boat') then
      local status=selected.instance.getManagerStatus and selected.instance.getManagerStatus() or {}
      if status.active==false then return false,'Selected GELua vehicle is not active' end
      return worldCapture.begin('aircraft',selected.id,{model=status.model,
        geLuaKind=selected.kind,geLuaId=selected.id,launchedBy='world_collision_capture'})
    end
    if not manual then return false,'No standalone GE car is spawned' end
    return worldCapture.begin('manual',nil,{model=manual.model,generation=manual.generation,
      launchedBy='world_collision_capture'})
  end
  -- The camera attachment is the sole source of the capture target.
  -- Legacy numeric requestedId is deliberately ignored, including 0.
  local id=M.saTrafficGetWorldCaptureSelection()
  if not id then return false,'No traffic car selected: attach the camera to a VLUA traffic car' end
  if saFleet.chooseWorldCaptureCar(id,nil)~=id then
    return false,'No traffic car selected: camera-attached VLUA traffic car is not active'
  end
  local ok,token=worldCapture.begin('traffic',id,{cameraAttached=true,
    launchedBy='world_collision_capture'})
  if ok then saFleet.setWorldCapture(id,token,true) end
  return ok,ok and id or token
end
function M.saWorldCaptureStop()
  if not worldCapture.active() then return false,'No active world capture' end
  local kind,id,token=worldCapture.target()
  if kind=='traffic' then saFleet.setWorldCapture(id,token,false) end
  return worldCapture.requestStop()
end
function M._vluaWorldCollisionCapture(carrierId,carId,token,rows)
  worldCapture.worker(carrierId,carId,token,rows)
end

function M.saBrickSetCameraEnabled(value)
  if value then
    local e=geLua.selected()
    if not e or e.kind~='car' then
      return false,'select a GELua car in the GELua tab first'
    end
    return M.geLuaSelect(e.id)
  end
  local ok,why=saBrick.setCameraEnabled(false)
  M._refreshControlLegend(true)
  return ok,why
end
function M.saBrickToggleCamera()
  return M.saBrickSetCameraEnabled(not saBrick.isCameraAttached())
end

function M.getVehicleList() return saFleet.getVehicleList() end
function M.getVehiclePacks() return saFleet.getVehiclePacks() end
function M.setVehiclePackEnabled(id,enabled)
  if ambientStart.frames>0 then return false,'Traffic startup is queued' end
  return saFleet.setVehiclePackEnabled(id,enabled)
end
function M.getVehicleExclusions() return saFleet.getVehicleExclusions() end
function M.addVehicleExclusion(model) return saFleet.addVehicleExclusion(model) end
function M.removeVehicleExclusion(model) return saFleet.removeVehicleExclusion(model) end
function M.getVehicleExclusionError() return saFleet.getVehicleExclusionError() end
function M.probeCatalogModel(model) return saFleet.probeCatalogModel(model) end
function M.refreshVehicleList()
  local ok,why=saFleet.refreshVehicleList()
  -- Refresh aircraft even if there are no conventional road cars.
  require('envTraffic/catalog/discovery').refresh()
  return ok,why
end
function M.setVehicleEnabled(path,enabled) return saFleet.setVehicleEnabled(path,enabled) end
function M.selectAllVehicles(enabled) return saFleet.selectAllVehicles(enabled) end
-- Read-only, debug-only road widths; no route/spawner/traffic rule mutations.
function M.saRoadWidthsLoad() return roadWidthViewer.load() end
function M.saRoadWidthsPickAim() return roadWidthViewer.pickAim() end
function M.saRoadWidthsPickCamera() return roadWidthViewer.pickCamera() end
function M.saRoadWidthsPickPlayer() return roadWidthViewer.pickPlayer() end
function M.saRoadWidthsSetLength(n) return roadWidthViewer.setLength(n) end
function M.saRoadWidthsSetLimit(n) return roadWidthViewer.setLimit(n) end
function M.saRoadWidthsSetEnabled(v) return roadWidthViewer.setEnabled(v) end
function M.saRoadWidthsSetNearby(v) return roadWidthViewer.setNearby(v) end
function M.saRoadWidthsSetAll(v) return roadWidthViewer.setAll(v) end
function M.saRoadWidthsSetSpawnOverlay(v) return roadWidthViewer.setSpawnOverlay(v) end
function M.saRoadWidthsSetAllEligibleOnly(v) return roadWidthViewer.setAllEligibleOnly(v) end
function M.saRoadWidthsSetNearbyRadius(v) return roadWidthViewer.setNearbyRadius(v) end
function M.saRoadWidthsSelect(i) return roadWidthViewer.selectStretchIndex(i) end
function M.saRoadWidthsSnapshot() return roadWidthViewer.getSnapshot() end

function M.saTrafficSpawnCatalogManual(path)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local ok,id=saFleet.spawnCatalogManual(path)
  if ok then
    -- New catalog driver selection owns only this traffic instance.
    for _,name in ipairs({'throttle','reverse','brake','left','right','handbrake'}) do
      saBrick.setInput(name,0)
    end
  end
  if ok then
    local attached,cameraError=M.saTrafficAttachCamera(id)
    -- Spawn and control succeeded even if the optional camera mode is absent.
    -- Preserve the spawned car and surface camera failure in the catalog row.
    if not attached then return true,id,cameraError end
  end
  return ok,id
end
function M.saTrafficDeleteCatalogManualByPath(path)
  local id=saFleet.getManualControlId()
  local ok,reason=saFleet.deleteCatalogManualByPath(path)
  if ok and id and not saFleet.hasCarId(id) and trafficCamera.carId==id then
    detachTrafficCamera(true)
  end
  return ok,reason
end
function M.saTrafficSpawnVLua(count)
  ambientStart.frames=0;ambientStart.error=nil
  ambientStartup.finish('convoy_start')
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  detachTrafficCamera(true);ambientAudio.releaseAll()
  return saFleet.spawnVlua(count)
end
local function spawnAmbientRequest(pool)
  local ready,why=ambientStartup.call('GE.terraGround',requireSpawnReady)
  if not ready then return false,why end
  ambientStartup.call('GE.detachCamera',detachTrafficCamera,true);ambientAudio.releaseAll()
  local ok,err=saFleet.spawnAmbient(pool)
  if ok then
    ambientStartup.call('GE.audioSettings',applyAmbientAudioSettings)
    local warm,warmErr=ambientAudio.prewarm()
    if not warm then log('E',TAG,'Ambient audio preload failed: '..tostring(warmErr)) end
  end
  return ok,err
end
local function ambientNativeBenchmark()
  if geLua.count()>0 or saFleet.getSnapshot().count>0 then
    return {status='skipped',reason='Existing EnvTraffic vehicles; delete them before automatic native benchmark'}
  end
  if saFleet.getVisualExperimentMode()~='hybrid' then
    return {status='skipped',reason='Hybrid visual mode required'}
  end
  local ready,why=requireSpawnReady()
  if not ready then return {status='skipped',reason=why} end
  return require('envTraffic/diagnostics/nativeActorBenchmark').runSelected()
end
function M.saTrafficSpawnAmbient(pool)
  ambientStart.frames=0;ambientStart.error=nil
  if ambientStartup.enabled then return ambientStartup.run(spawnAmbientRequest,pool,ambientNativeBenchmark) end
  return spawnAmbientRequest(pool)
end
-- UI requests defer heavy synchronous fleet creation until the status has
-- had five GE updates to reach the mounted menu.
function M.saTrafficQueueAmbient(pool)
  if ambientStart.frames>0 then return false,'Traffic startup is already queued' end
  if missionVehicle.active() or M.pmCollision.active then return false,'Traffic controls are unavailable during missions or PM isolation' end
  ambientStart.frames=5;ambientStart.pool=pool;ambientStart.error=nil
  if simTimeAuthority.getPause() then simTimeAuthority.pause(false) end
  return true
end
function M._advanceAmbientStart()
  if missionVehicle.active() or M.pmCollision.active then
    ambientStart.frames=0;ambientStart.error='Traffic startup cancelled by mission or PM isolation'
    return
  end
  ambientStart.frames=ambientStart.frames-1
  if ambientStart.frames==0 then
    local ok,why=M.saTrafficSpawnAmbient(ambientStart.pool)
    if not ok then
      ambientStart.error=why or 'Traffic startup failed'
      log('E',TAG,ambientStart.error)
    end
  end
end
function M.saTrafficGetStartupState(running)
  if ambientStart.frames>0 then return 'starting',nil,true end
  if ambientStart.error then return 'failed',ambientStart.error end
  if running then return ambientAudio.prewarmStatus() end
  return 'stopped'
end
function M.setAmbientNativeBenchmark(value) ambientStartup.setAutoNative(value) end
function M.setAmbientStartupProfiling(value) ambientStartup.setEnabled(value) end
function M.getAmbientStartupProfiling() return ambientStartup.status() end
function M.runNativeActorBenchmark(model,split,direct,repeats,firstSkinMode)
  if geLua.count()>0 or saFleet.getSnapshot().count>0 then return false,'Delete all EnvTraffic vehicles before benchmarking' end
  return require('envTraffic/diagnostics/nativeActorBenchmark').run(model,split,direct,repeats,firstSkinMode)
end
function M._ambientStartupWorkerReport(token,attempt,data) ambientStartup.workerReport(token,attempt,data) end
function M.saTrafficSetAmbientSetting(field,value)
  if ambientStart.frames>0 then return false,'Traffic startup is queued' end
  return saFleet.setAmbientSetting(field,value)
end
function M.saTrafficGetAmbientSnapshot() return saFleet.getAmbientSnapshot() end
function M.saTrafficGetAmbientControls() return saFleet.getAmbientControls() end
function M.saTrafficForceAmbientRecycle() return saFleet.forceAmbientRecycle() end
function M.saTrafficReset()
  if missionVehicle.active() then return false,'Traffic is managed by the mission' end
  ambientStart.frames=0;ambientStart.error=nil
  ambientStartup.finish('traffic_reset')
  detachTrafficCamera(true)
  ambientAudio.releaseAll()
  return saFleet.reset()
end
function M.saTrafficDelete() ambientStart.frames=0;ambientStart.error=nil; ambientStartup.finish('traffic_deleted'); detachTrafficCamera(true); ambientAudio.releaseAll(); return saFleet.destroy(geLua.count()>0) end
function M.saTrafficSetCount(count)
  ambientStart.frames=0;ambientStart.error=nil
  ambientStartup.finish('traffic_count_changed')
  if count and count>0 then
    local ready,why=requireSpawnReady()
    if not ready then return false,why end
  end
  detachTrafficCamera(true);ambientAudio.releaseAll()
  return saFleet.setCount(count)
end
function M.saTrafficToggleDebug() return saFleet.toggleDebug() end
function M.saTrafficSetDebugDummiesEnabled(v) return saFleet.setDebugDummiesEnabled(v) end
function M.saTrafficGetDebugDummiesEnabled() return saFleet.isDebugDummiesEnabled() end
function M.saTrafficSetRawPhysicsPresentation(value)
  return saFleet.setRawWorkerPhysicsPresentation(value)
end
function M.saTrafficSetManualRawPhysicsPresentation(value)
  return saBrick.setRawPhysicsPresentation(value)
end
function M.saTrafficSetPoseComparisonOverlay(value)
  return saFleet.setPoseComparisonOverlay(value)
end
local function savePredictionSettings()
  local ok,err=predictionSettings.save(playerAtlasCollision.getPredictionMs(),
    playerAtlasCollision.getPredictionMaxDistanceM(),playerAtlasCollision.isGhostShellEnabled(),
    playerAtlasCollision.getGhostShellMarginM(),
    playerAtlasCollision.getGhostShellHeightChangeM(),playerAtlasCollision.getGhostShellVerticalOffsetM(),
    playerAtlasCollision.getGhostGrowthScale(),saFleet.isAtlasVisualAlignmentEnabled(),
    saFleet.isAtlasSaSweepEnabled(),saFleet.getAtlasSaSweepScale(),
    playerAtlasCollision.getGhostStretchCurve(),saFleet.getAtlasSaSweepCurve(),
    saFleet.getAtlasSaSweepSquish(),saFleet.isPairPredictionEnabled())
  if not ok then log('W',TAG,'Could not save '..predictionSettings.path()..': '..tostring(err)) end
end
function M.saTrafficSetPairPredictionEnabled(value)
  local old=saFleet.isPairPredictionEnabled()
  local new=saFleet.setPairPredictionEnabled(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasSaSweepEnabled(value)
  local old=saFleet.isAtlasSaSweepEnabled()
  local new=saFleet.setAtlasSaSweepEnabled(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasSaSweepScale(value)
  local old=saFleet.getAtlasSaSweepScale()
  local new=saFleet.setAtlasSaSweepScale(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasSaSweepCurve(value)
  local old=saFleet.getAtlasSaSweepCurve()
  local new=saFleet.setAtlasSaSweepCurve(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasSaSweepSquish(value)
  local old=saFleet.getAtlasSaSweepSquish()
  local new=saFleet.setAtlasSaSweepSquish(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasVisualAlignmentEnabled(value)
  local old=saFleet.isAtlasVisualAlignmentEnabled()
  local new=saFleet.setAtlasVisualAlignmentEnabled(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasGhostShellEnabled(value)
  local old=playerAtlasCollision.isGhostShellEnabled()
  local new=playerAtlasCollision.setGhostShellEnabled(value)
  if old~=new then savePredictionSettings() end
  return new
end
function M.saTrafficSetAtlasGhostShellMarginM(value)
  local previous=playerAtlasCollision.getGhostShellMarginM()
  local updated=playerAtlasCollision.setGhostShellMarginM(value)
  if previous~=updated then savePredictionSettings() end
  return updated
end
function M.saTrafficSetAtlasGhostShellHeightChangeM(value)
  local previous=playerAtlasCollision.getGhostShellHeightChangeM()
  local updated=playerAtlasCollision.setGhostShellHeightChangeM(value)
  if previous~=updated then savePredictionSettings() end
  return updated
end
function M.saTrafficSetAtlasGhostShellVerticalOffsetM(value)
  local previous=playerAtlasCollision.getGhostShellVerticalOffsetM()
  local updated=playerAtlasCollision.setGhostShellVerticalOffsetM(value)
  if previous~=updated then savePredictionSettings() end
  return updated
end
function M.saTrafficSetAtlasGhostGrowthScale(value)
  local previous=playerAtlasCollision.getGhostGrowthScale()
  local updated=playerAtlasCollision.setGhostGrowthScale(value)
  if previous~=updated then savePredictionSettings() end
  return updated
end
function M.saTrafficSetAtlasGhostStretchCurve(value)
  local old=playerAtlasCollision.getGhostStretchCurve()
  local updated=playerAtlasCollision.setGhostStretchCurve(value)
  if old~=updated then savePredictionSettings() end
  return updated
end
-- Preview controls are transient: never saved to handling or physics settings.
function M.saTrafficSetAtlasGhostPreviewEnabled(v)
  return playerAtlasCollision.setGhostPreviewEnabled(v)
end
function M.saTrafficSetAtlasGhostPreviewSpeedKmh(v)
  return playerAtlasCollision.setGhostPreviewSpeedKmh(v)
end
function M.saTrafficSetAtlasGhostPreviewDirection(v)
  return playerAtlasCollision.setGhostPreviewDirection(v)
end
function M.saTrafficSetAtlasPredictionMs(value)
  local previous=playerAtlasCollision.getPredictionMs()
  local updated=playerAtlasCollision.setPredictionMs(value)
  saFleet.setAtlasSaSweepMs(updated)
  if previous~=updated then savePredictionSettings() end
  return updated
end
function M.saTrafficSetAtlasPredictionMaxDistanceM(value)
  local previous=playerAtlasCollision.getPredictionMaxDistanceM()
  local updated=playerAtlasCollision.setPredictionMaxDistanceM(value)
  if previous~=updated then savePredictionSettings() end
  return updated
end
function M.saTrafficGetInspectorRows() return saFleet.getInspectorRows() end
function M.saTrafficGetAmbientRows() return saFleet.getAmbientRows() end
function M.saTrafficGetIntelligenceSettings() return saFleet.getIntelligenceSettings() end
function M.saTrafficSetIntelligenceFocusMode(mode) return saFleet.setIntelligenceFocusMode(mode) end
function M.saTrafficSetIntelligenceRadius(meters) return saFleet.setIntelligenceRadius(meters) end
function M.saTrafficSetPaused(id,value) return saFleet.setPaused(id,value) end
function M.saTrafficForcePlayerInteracted(id) return saFleet.forcePlayerInteracted(id) end
function M.saTrafficSetPermanentPlayerInteracted(id,enabled)
  return saFleet.setPermanentPlayerInteracted(id,enabled)
end
function M.saTrafficGetManualControlId() return saFleet.getManualControlId() end
function M.saTrafficRecycleInspectorCar(id) return saFleet.recycleInspectorCar(id) end
function M.saTrafficRespawnInspectorCar(id) return saFleet.respawnInspectorCar(id) end
function M.saTrafficSetManualControl(id,value)
  if not value then
    local ok,why=saFleet.setManualControl(id,false)
    if ok then controlCarrier.releaseTraffic();M._refreshControlLegend(true) end
    return ok,why
  end
  if missionVehicle.active() then return false,'AI Inspector control is unavailable during missions' end
  primaryFireHeld=false;secondaryFireHeld=false
  local ok,why=saFleet.setManualControl(id,true)
  if not ok then return false,why end
  remoteView=nil
  local entered,reason=controlCarrier.enterTraffic(tonumber(id),saFleet)
  if not entered then
    saFleet.setManualControl(id,false)
    return false,reason
  end
  local selected=geLua.selected()
  if selected then selected.instance.setCameraEnabled(false) end
  M._refreshControlLegend(true)
  return true
end
function M.saTrafficGetInspectorCamera()
  return {carId=trafficCamera.carId,error=trafficCamera.error,
    lineOnlyAttached=previewLineOnlyAttached,
    lineFilterCarId=saFleet.getDebugPreviewCarFilter(),
    ellexiumAvailable=M.hasEllexiumSupport()}
end
function M.saTrafficSetAttachedLineOnly(value)
  if value and not trafficCamera.carId then return false,'Attach Ellexium to a traffic car first' end
  previewLineOnlyAttached=(not not value)
  updatePreviewLineFilter()
  return true,previewLineOnlyAttached
end
function M.saTrafficDetachCamera() return detachTrafficCamera(true) end
function M.saTrafficAttachCamera(id)
  id=tonumber(id)
  if not id or not saFleet.hasCarId(id) then
    trafficCamera.error='Traffic vehicle no longer exists'
    return false,trafficCamera.error
  end
  if saFleet.isAmbientDormant(id) then return false,'Dormant traffic cars cannot be followed until active' end
  remoteView=nil
  primaryFireHeld=false;secondaryFireHeld=false
  local selected=geLua.selected()
  if selected then selected.instance.setCameraEnabled(false);M._refreshControlLegend(true) end
  if trafficCamera.carId==id then return true end
  if trafficCamera.carId then
    -- Already in Ellexium: switching targets does not restart the camera.
    trafficCamera.carId=id
    saFleet.setPopulationProtectedCar(id)
    updatePreviewLineFilter()
    return true
  end
  if saBrick.isCameraAttached() then saBrick.setCameraEnabled(false) end
  local ok,err=pcall(function()
    local loaded,ctor=pcall(require,'core/cameraModes/ellexiumOrbit')
    if not loaded or type(ctor)~='function' then error('Ellexium Orbit camera is unavailable: '..tostring(ctor)) end
    if not commands or not commands.setGameCamera or not core_camera or not core_camera.setByName then
      error('BeamNG camera API is unavailable')
    end
    if commands.isFreeCamera then trafficCamera.previousFree=commands.isFreeCamera() and true or false end
    if core_camera.getActiveCamName then trafficCamera.previousCam=core_camera.getActiveCamName() end
    -- Select the procedural target BEFORE activating the camera mode.
    trafficCamera.carId=id
    saFleet.setPopulationProtectedCar(id)
    updatePreviewLineFilter()
    commands.setGameCamera()
    core_camera.setByName(0,'ellexiumOrbit',true)
  end)
  if not ok then
    trafficCamera.error=tostring(err)
    detachTrafficCamera(true)
    trafficCamera.previousCam=nil;trafficCamera.previousFree=false
    return false,trafficCamera.error
  end
  trafficCamera.error=nil
  return true
end

function M.saTrafficSetHandlingLine(line) detachTrafficCamera(true);return saFleet.setHandlingLine(line) end
function M.saTrafficSetVluaWorkerCount(count) return saFleet.setVluaWorkerCount(count) end
-- Visual-only rear suspension test for the manual hybrid car.
function M.saTrafficHybridNativeStatus()
  return saBrick.getHybridNativeStatus()
end
function M.saTrafficHybridParkNative(enabled)
  return saBrick.parkHybridNative(enabled)
end
function M.saTrafficHybridRearTravelTest(left,right)
  return saBrick.setHybridRearTravelTest(left,right)
end
function M.saTrafficSetHybridDamage(carId,part,damaged)
  return saFleet.setHybridDamage(carId,part,damaged)
end
function M.saTrafficSetVisualExperimentMode(mode)
  ambientStartup.finish('visual_mode_changed')
  local ok,res=saFleet.setVisualExperimentMode(mode)
  if ok then
    profiler.reset()
    saFleet.resetProfiler()
  end
  return ok,res
end
function M.saTrafficSetFinalSmoothingMs(ms)
  return require("envTraffic/presentation/finalFilter").setMilliseconds(ms)
end
function M.saTrafficSetTransformGateEnabled(value)
  local ok,res=saFleet.setTransformGateEnabled(value)
  if ok then profiler.reset() end -- compare A/B without resetting physics or spawning
  return ok,res
end
function M.saTrafficSetStationaryPresentationEnabled(v)
  local out=saFleet.setStationaryThrottleEnabled(v)
  profiler.reset()
  saFleet.resetStationaryThrottleCounters()
  return out
end
function M.saTrafficSetStationaryPresentationThresholdCmS(cm)
  local out=saFleet.setStationaryThrottleThreshold(cm)
  profiler.reset()
  saFleet.resetStationaryThrottleCounters()
  return out
end
function M.saTrafficSetStationaryPresentationThresholdFtS(ft)
  local out=saFleet.setStationaryThrottleThresholdFtS(ft)
  profiler.reset()
  saFleet.resetStationaryThrottleCounters()
  return out
end
function M.saTrafficSetStationaryPresentationHz(hz)
  local out=saFleet.setStationaryThrottleHz(hz)
  profiler.reset()
  saFleet.resetStationaryThrottleCounters()
  return out
end
function M.radiusDebugSetMode(mode) return radiusDebug.setMode(mode) end
function M.radiusDebugSetRadius(meters) return radiusDebug.setRadius(meters) end
function M.radiusDebugSetShape(shape) return radiusDebug.setShape(shape) end
function M.radiusDebugSetForwardArrow(enabled) return radiusDebug.setForwardArrow(enabled) end

function M.saTrafficSetDecisionTimingPercent(value)
  local percent=saFleet.setDecisionTimingPercent(value)
  local ok,err=configStorage.writeSetting('decision_timing.json',{version=1,percent=percent})
  if not ok then log('W',TAG,'Decision timing save failed: '..tostring(err)) end
  return percent
end
function M.saTrafficGetDecisionTimingPercent()
  return saFleet.getDecisionTimingPercent()
end
-- Slider changes are event-only. The simulation runs at the normal fixed step;
-- no engine-global timeScale is modified.
function M.saTrafficSetSimulationSpeed(value)
  local n=math.max(1,math.min(20,math.floor((tonumber(value) or 1)+0.5)))
  trafficSimulationSpeed=n
  saFleet.setSimulationSpeed(n)
  return n
end
function M.saTrafficGetSimulationSpeed() return trafficSimulationSpeed end
function M.saTrafficPlayerCollisionStatus()
  local a=playerAtlasCollision.getStatus()
  local ws=saFleet.getAtlasCollisionStatus()
  local report={atlas=a,workers=ws,trafficSpeed=trafficSimulationSpeed,
    activeTraffic=saFleet.hasActiveTraffic()}
  local lines={string.format('Atlas: %s, native JBeams=%s, displayed=%s, boxes=%s, seq=%s, replies=%s',
    tostring(a.reason),tostring(a.vehicleCount),tostring(a.playerId),tostring(a.boxCount),
    tostring(a.serial),tostring(a.impulsesReceived))}
  for id,w in pairs(ws) do
    lines[#lines+1]=string.format('VLUA %s: last native=%s, seq=%s, cars=%s, COL=%s, near=%s, narrow=%s, hit=%s',
      tostring(id),tostring(w.playerId),tostring(w.serial),tostring(w.cars),
      tostring(w.withCOL),tostring(w.near),tostring(w.narrow),tostring(w.hits))
    lines[#lines+1]=string.format('  GELua Spawn vs JBeam: broadphase=%s, hits=%s',
      tostring(w.manualNear or 0),tostring(w.manualHits or 0))
    lines[#lines+1]=string.format('  JBeam lateral normals projected=%s, invalid vertical contacts skipped=%s, predictive hits=%s, manual predictive hits=%s',
      tostring(w.lateralProjected or 0),tostring(w.verticalSkipped or 0),
      tostring(w.predicted or 0),tostring(w.predictedManual or 0))
  end
  if #lines==1 then lines[#lines+1]='No VLUA collision status received (worker absent/not configured)' end
  log('I','EnvTraffic.AtlasCollision',table.concat(lines,' | '))
  return report
end
function M._vluaAtlasCollisionStatus(carrierId,id,gen,serial,cars,withCOL,near,narrow,hits,manualNear,manualHits,lateralProjected,verticalSkipped,predicted,predictedManual,triReady,triCount,triTests,triHits,boxFallbacks)
  return saFleet.onAtlasCollisionStatus(carrierId,id,gen,serial,cars,withCOL,near,narrow,hits,manualNear,manualHits,lateralProjected,verticalSkipped,predicted,predictedManual,triReady,triCount,triTests,triHits,boxFallbacks)
end
function M.saTrafficProfilerSetEnabled(value) profiler.setEnabled(value); saFleet.setProfilerEnabled(value); return profiler.isEnabled() end
function M.saTrafficProfilerSetGC(value) return profiler.setTrackGC(value) end
function M.saTrafficProfilerSetStride(value) return saFleet.setProfilerStride(value) end
function M.saTrafficProfilerReset()
  profiler.reset()
  saFleet.resetProfiler()
  saFleet.resetStationaryThrottleCounters()
  return true
end
function M.saTrafficProfilerLog() return profiler.logSnapshot() end
function M.saTrafficProfilerExport()
  local fleet=saFleet.getSnapshot()
  fleet.physicsCapture=saFleet.getProfilerCapture()
  fleet.trafficSimulationSpeed=trafficSimulationSpeed
  return profiler.export(fleet)
end

function M._vluaTrafficPose(carrierId,carId,seq,ticks,dropped,
                            px,py,pz,rx,ry,rz,fx,fy,fz,ux,uy,uz,
                            mvx,mvy,mvz,tvx,tvy,tvz,steer,speedKmh,allowedMps,proximity,
                            wheelCompFL,wheelCompRL,wheelCompFR,wheelCompRR,
                            threatId,braking,groundMode,needsRoute,pathIndex,simTimeReported,audioGear,audioPedal,ownerEpoch,
                            treadFL,treadRL,treadFR,treadRR,skidSlipMps,skidLockMps,skidLateralMps,skidSpinMps)
  return saFleet.onVluaPose(carrierId,carId,seq,ticks,dropped,
    px,py,pz,rx,ry,rz,fx,fy,fz,ux,uy,uz,
    mvx,mvy,mvz,tvx,tvy,tvz,steer,speedKmh,allowedMps,proximity,
    wheelCompFL,wheelCompRL,wheelCompFR,wheelCompRR,
    threatId,braking,groundMode,needsRoute,pathIndex,simTimeReported,audioGear,audioPedal,ownerEpoch,
    nil,nil,nil,nil,nil,nil,nil,nil,
    treadFL,treadRL,treadFR,treadRR,skidSlipMps,skidLockMps,skidLateralMps,skidSpinMps)
end

function M._vluaTrafficStallDump(...) return saFleet.onVluaStallDump(...) end
-- Worker owns the pair contact; manual GELua owns the actual manual state.
function M._vluaManualTrafficResponseId(carrierId,id,generation,serial,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts)
  if tankShell.applyCollisionResponse(id,generation,serial,
      dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts) then return true end
  if registeredDebris.applyCollisionResponse(id,generation,serial,
      dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts) then return true end
  return geLua.response(id,generation,serial,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
end
function M.saTrafficGetAmbientDamageSnapshot() return saFleet.getAmbientDamageSnapshot() end
function M._vluaAmbientDamageContacts(carrierId,rows,soundRows)
  return saFleet.onVluaDamageContacts(carrierId,rows,soundRows)
end
function M.saCustomSfxGetSettings() return customSfxSettings.snapshot() end
function M.saCustomSfxSetSetting(key,value)
  local ok,err=customSfxSettings.set(key,value)
  if ok and (key=='referenceDistance' or key=='maxDistance') then customSfx.refreshDistance() end
  return ok,err
end
function M.saCustomSfxResetDefaults() return customSfxSettings.resetDefaults() end
function M.saCustomSfxHornFiles(refresh) return customSfx.hornFiles(refresh) end
function M.saCustomSfxHornDuration(path) return customSfxSettings.hornDuration(path) end
function M.saCustomSfxSetHornDuration(path,length)
  return customSfxSettings.setHornDuration(path,length)
end
function M.saCustomSfxPreviewHorn(path) return customSfx.previewHorn(path) end
function M.saCustomSfxHornPreviewing(path) return customSfx.isHornPreviewing(path) end
function M.saCustomSfxSnapshot()
  local car=selectedCarForLights()
  return customSfx.snapshot(car and car.getInstanceId())
end
function M.saBrickHonk() return customSfx.toggleHorn(saBrick.getActiveVehicleDefinition(),saBrick.getSoundPosition()) end
function M.saBrickToggleEmergencySound()
  local car=selectedCarForLights()
  if not car or car.disabled or car.isWaterDisabled() then return false end
  return customSfx.toggleSiren(car.getInstanceId(),car.getActiveVehicleDefinition(),car.getSoundPosition(true))
end
function M.saBrickChangeEmergencyTone()
  local car=selectedCarForLights()
  if not car then return false end
  return customSfx.changeSirenTone(car.getInstanceId(),car.getActiveVehicleDefinition())
end
function M.saTerrainSfxGetSettings() return terrainSfxSettings.snapshot() end
function M.saTerrainSfxSetSetting(id,key,value) return terrainSfxSettings.set(id,key,value) end
function M.saTerrainSfxPreview(mode,source) return terrainSfx.preview(mode,source) end
function M.saTerrainSfxSnapshot() return terrainSfx.snapshot() end
function M.saSkidSfxSnapshot() return skidSfx.snapshot() end
function M.saScrapeSfxSnapshot() return scrapeSfx.snapshot() end
function M.saScrapeSfxPreview() return scrapeSfx.preview() end
function M.saSkidSfxPreview(kind) return skidSfx.preview(kind) end
function M.saCollisionSfxSnapshot() return collisionSfx.snapshot() end
function M.saCollisionSoundDeliverySnapshot() return saFleet.getCollisionSoundDelivery() end
function M.saCollisionSfxPreview(kind) return collisionSfx.preview(kind) end
function M.saSkidmarksGetSettings() return skidmarksSettings.snapshot() end
function M.saSkidmarksSetSetting(key,value)
  local ok,err=skidmarksSettings.set(key,value)
  if ok and key=='maxSegments' then skidmarks.clear() end
  return ok,err
end
function M.saSkidmarksResetDefaults() skidmarks.clear();return skidmarksSettings.resetDefaults() end
function M.saSkidmarksSnapshot() return skidmarks.snapshot() end
function M.saSkidmarksClear() return skidmarks.clear() end
function M.saSkidmarksPreview() return skidmarks.preview() end
function M.saDestructionVfxGetSettings() return destructionVfxSettings.snapshot() end
function M.saDestructionVfxSetSetting(key,value)
  local ok,err=destructionVfxSettings.set(key,value)
  if ok and key~='projectileImpactEnabled' and key~='projectileExpiryEnabled' and key~='impactFollowVehicle' and key~='duration' and key~='drawDistance' and key:sub(1,9)~='fireLight' then
    destructionVfx.changed()
  end
  return ok,err
end
function M.saDestructionVfxSnapshot() return destructionVfx.snapshot() end
function M.saDestructionVfxPreview(aircraftSmoke)
  if type(getCameraPosition)~='function' or not core_camera or not core_camera.getForward then
    return false,'Camera position or direction unavailable'
  end
  local pos=getCameraPosition()
  local f=core_camera.getForward()
  if not pos or not f then return false,'Camera not ready' end
  return destructionVfx.preview({x=pos.x+f.x*7,y=pos.y+f.y*7,z=pos.z+f.z*7},aircraftSmoke)
end
function M.saDestructionVfxStopAll() destructionVfx.stopAll() end
function M.saDestructionVfxReset()
  local ok,err=destructionVfxSettings.reset()
  destructionVfx.changed()
  return ok,err
end
function M.saTireSmokeGetSettings() return tireSmokeSettings.snapshot() end
function M.saTireSmokeSetSetting(key,value) return tireSmokeSettings.set(key,value) end
function M.saTireSmokeResetDefaults() return tireSmokeSettings.resetDefaults() end
function M.saTireSmokeSnapshot() return tireSmoke.snapshot() end
function M.saTireSmokePreview() return tireSmoke.preview() end
function M.saSurfaceDustGetSettings() return surfaceDustSettings.snapshot() end
function M.saSurfaceDustSetSetting(id,key,value) return surfaceDustSettings.set(id,key,value) end
function M.saSurfaceDustResetDefaults() return surfaceDustSettings.reset() end
function M.saSurfaceDustSnapshot() return surfaceDust.snapshot(geLua.selectedId()) end
function M.saSurfaceDustPreview(id) return surfaceDust.preview(id) end
function M.saSurfaceDebrisPreview(id) return surfaceDust.previewDebris(id) end
function M.saCollisionAudioGetSettings() return collisionAudioSettings.snapshot() end
function M.saBodySlidingGetSettings() return bodySlidingSettings.get() end
function M.saBodySlidingSetSetting(key,value)
  local current=bodySlidingSettings.get()
  local previous=current[key]
  if not bodySlidingSettings.set(key,value) then return false end
  local ok,err=configStorage.writeSetting('body_sliding.json',current)
  if not ok then
    bodySlidingSettings.set(key,previous)
    log('E',TAG,'Could not save body sliding settings: '..tostring(err))
    return false
  end
  saFleet.syncBodySlidingTuning()
  return true
end
function M.saBodySlidingReset()
  local current=bodySlidingSettings.get()
  local previous={}
  for key,value in pairs(current) do previous[key]=value end
  bodySlidingSettings.reset()
  local ok,err=configStorage.writeSetting('body_sliding.json',current)
  if not ok then
    bodySlidingSettings.setAll(previous)
    log('E',TAG,'Could not reset saved body sliding settings: '..tostring(err))
    return false
  end
  saFleet.syncBodySlidingTuning()
  return true
end
function M.saCollisionAudioSetSetting(key,value) return collisionAudioSettings.set(key,value) end
function M.saCollisionAudioResetDefaults() return collisionAudioSettings.resetDefaults() end
function M._vluaTrafficCollisionStats(carrierId,tested,contacts,impulses,predicted)
  return saFleet.onVluaCollisionStats(carrierId,tested,contacts,impulses,predicted)
end
function M._vluaTrafficChassisProfile(...) return saFleet.onVluaChassisProfile(...) end
function M._vluaTrafficPhysicsStages(...) return saFleet.onVluaPhysicsStages(...) end
function M._vluaTrafficReplay(...) return saFleet.onVluaTrafficReplay(...) end
function M._vluaTrafficReplayEnd(...) return saFleet.onVluaTrafficReplayEnd(...) end
function M._vluaTrafficSpikeTrace(...) return saFleet.onVluaSpikeTrace(...) end
function M._vluaTrafficPipelineTrace(...) return saFleet.onVluaPipelineTrace(...) end
-- Called before constructing the profiler-on numeric pose array in GELua;
-- no extra helper or code is included in the normal profiler-off IPC.
function M._vluaTrafficPoseBuildStart() return profiler.timestamp() end
function M._vluaTrafficDetourAck(...) return saFleet.onVluaDetourAck(...) end
function M.startTrafficReplay() return saFleet.startTrafficReplay() end
function M.stopTrafficReplay() return saFleet.stopTrafficReplay() end
function M.getTrafficReplayStatus() return saFleet.trafficReplayStatus() end

function M._vluaTrafficAuthorityAck(carrierId,carId,epoch,action,pose)
  return saFleet.onVluaAuthorityAck(carrierId,carId,epoch,action,pose)
end

function M._vluaTrafficPoseFlatBatch(carrierId,rows,tableStart,sourceBytes)
  return saFleet.onVluaPoseFlatBatch(carrierId,rows,tableStart,sourceBytes)
end

function M._vluaTrafficProfile(...)
  return saFleet.onVluaProfile(...)
end

M.nodeLinkReaction=require('envTraffic/bridge/nativeNodeLink').setReaction
M.nodeLinkTowPower=require('envTraffic/bridge/nativeNodeLink').setTowPower
M.nodeLinkTowTraction=require('envTraffic/bridge/nativeNodeLink').setTowTraction
M.nodeLinkLiftPower=require('envTraffic/bridge/nativeNodeLink').setLiftPower
M.nodeLinkStatus=require('envTraffic/bridge/nativeNodeLink').status
M.nodeGrabTearResistance=vehicleGrabber.setTearResistance
M.nodeGrabXray=vehicleGrabber.setXray
function M._nativeDetachedFireNodes(vehicleId,token,nodes)
  return playerAtlasCollision.nativeDetachedFireNodes(vehicleId,token,nodes)
end
local function clearNativeVehicleFire(id)
  destructionVfx.extinguishVehicle('native',id)
  playerAtlasCollision.cancelNativeDebrisFire(id)
end
function M.onVehicleResetted(id)
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.resetted','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  clearNativeVehicleFire(id)
  local consumed=controlCarrier.noteNativeReset(id)
  if missionVehicle.active() then
    if missionVehicle.ownsCarrier(id) and not missionVehicle.outro() then
      local entry=geLua.selected()
      if not entry or not entry.instance.isCameraAttached() then
        missionVehicle.requestRebind(id)
      end
    end
    return
  end
  if consumed then return end
  observeCarrierReset(id)
  if not (controlCarrier.contains(id) and controlCarrier.isSelected()
      and controlCarrier.targetType()=='gelua') then return end
  local e=geLua.selected()
  if not e then return end
  local now=recoveryTimer:stop()/1000
  local offer=recoveryOffer
  if offer and offer.id==e.id and now-offer.at<=RECOVERY_REPEAT_SECONDS then
    if offer.stage==1 then
      -- Only Insert writes the recovery point; R never changes it.
      local hadRecovery=geLua.hasRecovery(e.id)
      local ok,why=M.geLuaReset(e.id,'recovery')
      if ok then
        recoveryOffer={id=e.id,at=now,stage=2}
        ui_message((hadRecovery and 'Returned to last recovery point. ' or
          'No saved recovery point; returned home. ')..RECOVERY_HOME_MESSAGE,
          RECOVERY_REPEAT_SECONDS,'envTrafficRecoveryRepeat')
      else
        clearRecoveryOffer()
        log('E',TAG,'Native last recovery failed: '..tostring(why))
      end
    else
      local ok,why=M.geLuaReset(e.id)
      clearRecoveryOffer()
      if ok then
        ui_message('Returned home.',RECOVERY_REPEAT_SECONDS,'envTrafficRecoveryRepeat')
      else
        log('E',TAG,'Native return home failed: '..tostring(why))
      end
    end
    return
  end
  clearRecoveryOffer()
  local ok,why=M.geLuaRecoverInPlace(e.id)
  if not ok then
    log('E',TAG,'Native in-place recovery failed: '..tostring(why))
    return
  end
  recoveryOffer={id=e.id,at=now,stage=1}
  ui_message(RECOVERY_MESSAGE,RECOVERY_REPEAT_SECONDS,'envTrafficRecoveryRepeat')
end
M.onSpawnCCallback=missionVehicle.preventDragOpponentEntry

function M.onVehicleReplaced(id)
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.replaced','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  clearNativeVehicleFire(id)
  considerCarrierSpawn(id)
  vehicleCycler.nativeChanged(id)
end
function M.onVehicleSpawned(id)
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.spawned','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  clearNativeVehicleFire(id)
  considerCarrierSpawn(id)
  vehicleCycler.registerNative(id)
  playerAtlasCollision.onVehicleLifecycle(id)
  saFleet.onVehicleSpawned(id)
end

function M.onVehicleDestroyed(id)
  if controlCarrier.contains(id) then controlCarrier.setRecoveryInputEnabled(false) end
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.destroyed','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  M._pursuitRemoved('native',id)
  if remoteView and ((remoteView.kind=='native' and remoteView.id==id) or remoteView.drivenNativeId==id) then remoteView=nil end
  managedAI.removed('native',id)
  clearNativeVehicleFire(id)
  if carrierSpawnProbe and carrierSpawnProbe.id==id then carrierSpawnProbe=nil end
  if carrierSwitchPending and carrierSwitchPending.id==id then carrierSwitchPending=nil end
  if carrierCameraRebind and carrierCameraRebind.carrierId==id then carrierCameraRebind=nil end
  vehicleCycler.nativeDestroyed(id,missionVehicle.active())
  playerAtlasCollision.onVehicleLifecycle(id)
  saFleet.onVehicleDestroyed(id)
end

function M.onExtensionUnloaded()
  M._releasePursuitCamera(true)
  ambientStart.frames=0;ambientStart.error=nil
  extensions.unload("envTrafficShaderAtlas")
  M.dragOpponentDial.clear()
  M.pmCollision.cancel()
  if missionVehicle.getLogging() then missionVehicle.trace('extension.unload') end
  missionVehicle.clear()
  materialMotionBlur.clear()
  ambientStartup.finish('extension_unloaded')
  geLua.cancelGrab()
  M._resetPursuit()
  remoteView=nil
  managedAI.clear()
  cosmeticsGizmo.disable()
  carrierSwitchPending=nil;carrierSpawnProbe=nil;carrierCameraRebind=nil
  clearResetBurst()
  walkingEntry.reset()
  pmMaterialFirst.reset()
  vehicleCycler.reset()
  groundControls.destroy()
  M.liveTriangleDebug.reset()
  saFleet.finishTrafficReplay('extension_unloaded')
  crashSnapshot.finish('extension_unloaded')
  worldCapture.finish('extension_unloaded')
  if carrierCapture.active() then carrierCapture.stop('extension_unloaded') end
  manualCapture.force('extension_unloaded')
  saFleet.setManualCollisionCapture(false,manualCapture.session())
  playerAtlasCollision.shutdown()
  detachTrafficCamera(true)
  nativeAudio.destroy()
  ambientAudio.destroy()
  collisionSfx.destroy()
  skidSfx.destroy()
  terrainSfx.destroy()
  scrapeSfx.destroy()
  customSfx.destroy()
  skidmarks.clear()
  aircraftComponents.resetDebris()
  primaryFireHeld=false
  secondaryFireHeld=false
  tankShell.clear()
  explosionBody.destroy()
  destructionVfx.destroy()
  tireSmoke.destroy()
  surfaceDust.destroy()
  geLua.clear()
  controlCarrier.destroy()
  require('envTraffic/manual/controlLegend').reset()
  geLua.setLifecycleHooks(nil)
  saBrick.destroy()
  saHeli.destroy()
  saPlane.destroy()
  saHover.destroy()
  saBoat.destroy()
  saFleet.destroy()
  clearWaterParticleResources()
  hybridNative.resetLevelMaterialCache()
  hybridNative.cleanupActorScripts()
  sweepStalePlateMaps()
  removeCameraTargetHook()
  driverFocus.setProvider(nil)
  roadWidthViewer.reset()
  require("envTraffic/traffic/roadPolicy").resetMap()
  logI("EnvTraffic V258 unloaded")
end

return M
