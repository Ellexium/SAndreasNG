--
-- This extension owns only GTA SA procedural traffic and the manual GTA SA car.
-- It does not enumerate, classify, hide, move, clone, collide with, or otherwise
-- modify level scenery. Environment/world-prop ownership belongs elsewhere.

local M = {}
M.dependencies={"core_input_actionFilter"}
local TAG = "EnvTraffic"
M.hasOrbitSupport=require("envTraffic/manual/cameraAttachment").hasOrbitSupport

local pmMaterialFirst=require("envTraffic/presentation/pmMaterialFirst")
M.pmCollision=require("envTraffic/presentation/pmCollision")
local cosmeticsGizmo=require('envTraffic/ui/cosmeticsGizmo')
M._pauseHighlight=require('envTraffic/ui/pauseVehicleHighlight')
M._carConfigLauncher=require('envTraffic/ui/carConfigLauncher')
M._carConfigSession=require('envTraffic/ui/carConfigSession')
local saBrick = require("envTraffic/manual/manualVehicle")
M.setGeometryExpansionAngle=require("envTraffic/manual/manualCarVisualBuilder").setGeometryExpansionAngle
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
-- Optional GE-only pull interface. Actor IDs are local to this registry.
function M.eachSpinBlurWheel(emit,playerOnly)
  if not M._mapActive or M.pmCollision.active then return end
  if playerOnly then
    local e=controlCarrier.controlledEntry(geLua)
    if e and e.kind=='car' then e.instance.eachSpinBlurWheel(e.id,emit) end
  else
    geLua.eachSpinBlurWheel(emit)
  end
end
M._splitGround=require('envTraffic/manual/splitGroundControl')
M._carrierCamera=require('envTraffic/manual/carrierCameraLifecycle')
M._actionMasks=require('envTraffic/manual/playerActionMasks')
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
local ambientAudio = require("envTraffic/audio/ambientEngineSfx")
M._splitAudioRecovery=require("envTraffic/manual/splitAudioRecovery")
M._nativeConfig=require("envTraffic/catalog/nativeConfig")
M._nativeConfigSpawn=require("envTraffic/manual/nativeConfigSpawn")
M._nativeClone=require("envTraffic/manual/nativeClone")
M._nativeDelete=require("envTraffic/manual/nativeDelete")
function M.nativeConfigProbe(id)
  return M._nativeConfig.trace("MANUAL",id or be:getPlayerVehicleID(0))
end
local ambientStart={frames=0}
local ambientStartup=require('envTraffic/diagnostics/ambientStartup')
local collisionSfx=require("envTraffic/audio/collisionSfx")
local skidSfx=require("envTraffic/audio/skidSfx")
local terrainSfx=require("envTraffic/audio/terrainSfx")
local terrainSfxSettings=require("envTraffic/audio/terrainSfxSettings")
local scrapeSfx=require("envTraffic/audio/scrapeSfx")
local customSfx=require("envTraffic/audio/customVehicleSfx")
local vehicleRuntimeSettings=require("envTraffic/config/vehicleRuntimeSettings")
local ambientHonkTimer=0
-- Reset All is authorized only by the native gameplay command, not reset timing.
local resetAllPending=false
local resetAllHost=nil
local initialControlResets={}
-- Native Reset uses one shared sequence for every GELua type.
local carrierSwitchPending=nil
local carrierSpawnProbe=nil
local CARRIER_SWITCH_TIMEOUT=4
local function requestCarrierSwitch(id,targetId)
  if missionVehicle.active() or M._nativeClone.handles(id) or M._nativeConfigSpawn.handles(id) then return end
  if settings.getValue('multiseat') and not targetId and M._nativeConfig.isSelector(id) then
    M._splitGround.request();return
  end
  local owner=controlCarrier.byNativeId(id)
  if owner and owner~=controlCarrier then M._splitGround.request();return end
  if controlCarrier.isEntering() or geLua.count()==0 then return end
  if carrierSwitchPending and carrierSwitchPending.id==id and not targetId then targetId=carrierSwitchPending.targetId end
  carrierSwitchPending={id=id,age=0,targetId=targetId}
end
local function considerCarrierSpawn(id)
  if M._nativeClone.handles(id) or M._nativeConfigSpawn.handles(id) or (not missionVehicle.active() and settings.getValue('multiseat') and M._nativeConfig.isSelector(id)) then return end
  local v=be:getObjectByID(id)
  if v and v:getJBeamFilename()=='envtrafficcontrol' then
    if missionVehicle.active() then missionVehicle.requestRebind(id)
    else carrierSpawnProbe={id=id,age=0} end
  end
end
local function clearRecoveryState()
  resetAllPending=false
  resetAllHost=nil
  table.clear(initialControlResets)
end
local weaponHeld={}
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
    cameraAttached,controlCarrier.isSelected(),weaponHeld[0] and weaponHeld[0].primary~=nil or false,tostring(detail or '')))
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

local tankAimHeld={}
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
local function getOwnedDriverFocus(veh,host)
  local carrier=controlCarrier.byNativeId(host)
  if carrier then
    if not carrier.isSelected() then return end
    local _,kind,id=carrier.binding()
    if kind=='gelua' then
      local entry=geLua.get(id)
      if not entry then return end
      local p,f,vx,vy,vz=entry.instance.getManagedMotion()
      return kind,id,p,f,vx,vy,vz
    elseif kind=='traffic' then
      local body=saFleet.getControlledDriverFocus(id)
      if not body then return end
      local s=body.state
      local v=s.moveSpeed
      return kind,id,s.pos,s.forward,v.x*50,v.y*50,v.z*50
    end
    return
  end
  local model=veh:getJBeamFilename()
  if model=='envtrafficcontrol' or model=='envtrafficcarrier' or model=='envtrafficaudio' or trafficWorkers.isCarrierVehicle(host) then return end
  local v=veh:getVelocity()
  return 'native',host,veh:getPosition(),veh:getDirectionVector(),v.x,v.y,v.z
end
driverFocus.setProvider(getProceduralDriverFocus,getOwnedDriverFocus)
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
  if remoteView and not commands.isFreeCamera() and core_camera.getActiveCamName()=='envTrafficOrbit' then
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
      local e=controlCarrier.controlledEntry(geLua)
      local target=e and (e==viewedEntry and viewedTarget or e.instance.getCameraTarget(true))
      if target then
        local p,u,h=target.pos,target.up,target.centerHeight or 0
        return {x=p.x+u.x*h,y=p.y+u.y*h,z=p.z+u.z*h}
      end
    end
  end
  _G.envTrafficGetProceduralCameraTarget = function(player,vehicleId)
    if not vehicleId or vehicleId~=be:getPlayerVehicleID(player) then return nil end
    if settings.getValue('multiseat') then return M._splitGround.cameraTarget(player,vehicleId) end
    if player~=controlCarrier.playerIndex() then return nil end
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
    local carrierId,kind,targetId=controlCarrier.binding()
    if vehicleId~=carrierId or kind~='gelua' then return nil end
    local entry=geLua.get(targetId)
    if entry then return entry.instance.getCameraTarget() end
  end
end

local function removeCameraTargetHook()
  _G.envTrafficGetProceduralCameraTarget = nil
end

function M.saTriangleDebugSetEnabled(v) return M.liveTriangleDebug.setEnabled(v) end
function M.saTriangleCollisionSetEnabled(v) return M.liveTriangleDebug.setCollisionEnabled(v) end
function M.saTriangleDebugSetReference(v) return M.liveTriangleDebug.setReference(v) end
function M.saTriangleDebugSetVectors(v) return M.liveTriangleDebug.setVectors(v) end
function M.saTriangleDebugSetNodes(v) return M.liveTriangleDebug.setNodes(v) end
function M.saTriangleDebugSetNodeDotRadius(v) return M.liveTriangleDebug.setNodeDotRadius(v) end
function M.saTriangleDebugSetThreshold(v) return M.liveTriangleDebug.setThreshold(v) end
function M.getAircraftWaterTuning() return aircraftWaterTuning.snapshot() end
function M.setHelicopterBuoyancyScale(value) return aircraftWaterTuning.set('helicopterBuoyancyScale',value) end
function M.setAircraftWaterTuning(key,value) return aircraftWaterTuning.set(key,value) end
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
function M.getWaterWaveSettings() return terraEnvironment.getWaveSettings() end
function M.setWaterWaveSetting(key,value) return terraEnvironment.setWaveSetting(key,value) end
function M.getWaterSnapshot() return terraEnvironment.waterSnapshot() end
function M.reloadWaterIndex() return terraEnvironment.reload('water') end
function M.getWaterAt(x,y,z) return terraEnvironment.waterAt(x,y,z) end
function M.getManualWaterProbe() return saBrick.getWaterProbe() end
function M.reloadTerrainIndex() return terraEnvironment.reload('terrain') end

M._worldEditor=require("envTraffic/presentation/worldEditor")
function M.onEditorActivated()
  if not M._mapActive then return end
  terraEnvironment.reload('terrain')
  terraEnvironment.reload('water')
  M._worldEditor.open(geLua,trafficWorkers,saFleet)
end
function M.onEditorObjectSelectionTransformChanged()
  M._worldEditor.restoreScales()
end
function M.onEditorInspectorFieldChanged(ids,fieldName)
  if fieldName=="scale" then M._worldEditor.restoreScales(ids) end
end
function M.onEditorDeactivated()
  M._worldEditor.close(true)
  if not M._mapActive then return end
  terraEnvironment.reload('terrain')
  terraEnvironment.reload('water')
end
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
-- Explicit lab sample of the traffic reference owners.
function M.sampleTrafficReferences(players,cameras)
  if not M._mapActive then
    players.count,players.complete=0,false
    cameras.count,cameras.complete=0,false
    return
  end
  driverFocus.collect(players)
  require('envTraffic/presentation/lod').collectCameras(cameras)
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
    version="V1572",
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
      atlasDetailedSurfaceEnabled=saFleet.isAtlasDetailedSurfaceEnabled(),
      atlasComponentSurfacesEnabled=saFleet.isAtlasComponentSurfacesEnabled(),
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
    profiler=(full or fields.profiler) and profiler.getSnapshot() or nil,
    radiusDebug=(full or fields.radiusDebug) and radiusDebug.getSnapshot() or nil,
    nativeAudio=(full or fields.nativeAudio) and nativeAudio.snapshot() or nil,
    ambientAudio=(full or fields.ambientAudio) and ambientAudio.snapshot() or nil,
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
    tostring(brick.cameraMode or "envTrafficOrbit")
  )
  logI(msg)
  return msg
end

function M.onClientPostStartMission()
  M._mapActive=true
  M._splitAudioRecovery.start()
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

function M.onWorldReadyState(state)
  if state==2 then M._mapActive=true end
end

function M.onClientPreEndMission()
  M._worldEditor.close(false)
  M._dedicatedVehicleOrder=nil
  M.closeCarConfigView()
  M._mapActive=false;M._nativeDelete.clear();vehicleCycler.cancelNativeHandoff()
  M._nativeClone.clear("map_pre_end")
  M._pauseHighlight.clear()
end

function M.onClientEndMission()
  M._worldEditor.close(false)
  require('envTraffic/presentation/lod').invalidateCameraLayout()
  M._dedicatedVehicleOrder=nil
  M._carConfigLauncher.clear()
  M._pauseHighlight.clear()
  M._nativeDelete.clear()
  M._nativeClone.clear("lifecycle")
  M._nativeConfigSpawn.clear()
  M._mapActive=false
  carrierSwitchPending=nil;carrierSpawnProbe=nil
  M._carrierCamera.clear()
  M._splitGround.stop("map_end",true)
  M._splitAudioRecovery.stop()
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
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
  clearRecoveryState()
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
  M._clearWeaponInput()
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

-- Primary player transition boundary. Actor inventory selection does not enter a
-- native carrier or own a camera. Keep the V1313 transition ordering here.
function M._selectGeLuaActor(id,deferCamera,wasFree)
  local target=geLua.get(id)
  if not target then return false,'unknown GELua vehicle ID '..tostring(id) end
  if not target.playerSelectable then return false,'Pursuit Manager helicopter is not player-selectable' end
  local _,oldKind,oldId=controlCarrier.binding()
  local oldControl=oldKind=='gelua' and geLua.get(oldId)
  if oldId~=id or oldKind~='gelua' then M._clearWeaponInput(0) end
  remoteView=nil
  local ok,why=controlCarrier.enter(target,missionVehicle.active())
  if not ok then
    log('W','EnvTraffic.OwnershipTrace','ENTER_FAILED requested='..target.id..' reason='..tostring(why))
    return false,why
  end
  -- While the legacy inspector retains its last selection, it can leave a
  -- detached actor behind. Prefer the actual previous binding whenever present.
  local previous=oldControl or geLua.selected()
  if previous and previous~=target then
    previous.instance.releaseControls()
    -- A vehicle handoff is not a camera-toggle operation. Never restore the
    -- outgoing actor's pre-entry camera into the incoming actor's context.
    previous.instance.onPlayerVehicleSwitched(true)
  end
  geLua.select(target.id)
  if not deferCamera then
    ok,why=target.instance.setCameraEnabled(true)
    if ok and not missionVehicle.active() then M._carrierCamera.enter(controlCarrier.playerIndex(),wasFree) end
  end
  log(ok and 'I' or 'W','EnvTraffic.OwnershipTrace',string.format(
    'ENTER_END player=0 oldControl=%s selected=%d cameraAttached=%s deferred=%s ok=%s reason=%s',
    tostring(oldId),target.id,tostring(target.instance.isCameraAttached()),tostring(deferCamera),tostring(ok),tostring(why)))
  return ok,why
end
function M._deselectGeLuaActor(nativeOwnsCamera,leaving)
  M._carrierCamera.forget(controlCarrier.playerIndex())
  local _,kind,id=controlCarrier.binding()
  local current=leaving or (kind=='gelua' and geLua.get(id)) or geLua.selected()
  if current then
    current.instance.releaseControls()
    if nativeOwnsCamera then current.instance.onPlayerVehicleSwitched(true)
    else current.instance.setCameraEnabled(false) end
    log('I','EnvTraffic.OwnershipTrace','LEAVE player=0 actor='..current.id..' nativeOwnsCamera='..tostring(nativeOwnsCamera))
  end
  return geLua.deselect()
end

-- Native router commits this hook after the menu input maps are updated.
function M.onUiChangedState(state)
  M._nativeDelete.route(M,state)
  local launch=M._carConfigLauncher.pending
  if launch and launch.phase=='navigate' and state=='pause.vehicle' and M.selectorSplitActive() then
    M.selectorSetCustomizePlayer(launch.player)
  end
  M._carConfigLauncher.routeChanged(state)
  if state~='pause' and (not state or state:sub(1,6)~='pause.') then M.closeCarConfigView() end
  if M._actionMasks.setUiRoute(state) then M._clearWeaponInput() end
end

function M.onVehicleSelectorOpen() M._nativeDelete.selectorOpen(M) end
function M.onVehicleSelectorClosed() M._nativeDelete.selectorClose() end
function M.onBeforeRadialOpened() M._nativeDelete.radialOpen(M) end
function M.onQuickAccessOpened() M._nativeDelete.radialOpen(M) end
function M.onHideRadialMenu() M._nativeDelete.radialClose() end
function M.onQuickAccessItemSelected(item) M._nativeDelete.item(M,item) end
function M.trackNewVeh() M._nativeDelete.confirm('radial') end

function M.onExtensionLoaded()
  require('envTraffic/presentation/lod').invalidateCameraLayout()
  M._mapActive=worldReadyState==2
  M._actionMasks.apply(controlCarrier.playerIndex())
  local route=ui_router and ui_router.getCurrent and ui_router.getCurrent()
  M.onUiChangedState(route and route.request.name)
  setExtensionUnloadMode("envTrafficShaderAtlas", "manual")
  extensions.load("envTrafficShaderAtlas")
  vehicleCycler.configure({
    native=function(id,wasFree) return M.nativeVehicleControl(id,wasFree) end,
    gelua=function(id,wasFree) return M.geLuaSelect(id,nil,wasFree) end,
    split=function(player,kind,id) return M._selectSplitVehicle(player,kind,id) end,
  })
  geLua.setLifecycleHooks({
    afterSpawn=function(e,skipPrimaryCarrier)
      local ok,why=true,nil
      if not skipPrimaryCarrier then ok,why=controlCarrier.ensure() end
      if ok then customSfx.windInit(e.kind,e.id) end
      return ok,why
    end,
    beforeRemove=function(e,wasSelected)
      local player=controlCarrier.ownerOfActor(e.id)
      if player~=nil then M._clearWeaponInput(player) end
      M._splitGround.removedActor(e.id)
      local _,kind,targetId=controlCarrier.binding()
      if wasSelected or (kind=='gelua' and targetId==e.id) then e.instance.setCameraEnabled(false) end
      M._pursuitRemoved('gelua',e.id)
      if remoteView and remoteView.kind=='gelua' and remoteView.id==e.id then remoteView=nil end
      managedAI.removed('gelua',e.id)
      customSfx.windRelease(e.kind,e.id)
      for _,c in controlCarrier.each() do c.forget(e.id) end
      destructionVfx.extinguishVehicle('gelua',e.id)
      destructionVfx.extinguishCarSmoke(e.id)
    end,
    onDormant=function(e)
      missionVehicle.holdActorHost(nativeAudio.carrierId(e.id))
      registeredDebris.setMissionDormant(e.instance,true)
      customSfx.windRelease(e.kind,e.id)
      if e.kind=='helicopter' then customSfx.releaseHelicopter(e.id)
      elseif e.kind=='plane' or e.kind=='hovercraft' then customSfx.releaseAirplane(e.id) end
      destructionVfx.extinguishVehicle('gelua',e.id)
      destructionVfx.extinguishCarSmoke(e.id)
      e.aircraftSmoking=false
    end,
    onWake=function(e)
      registeredDebris.setMissionDormant(e.instance,false)
      customSfx.windInit(e.kind,e.id)
      e.nextCarSmokeAt=0;e.nextAircraftSmokeAt=0
    end,
    onReset=function(e)
      local player=controlCarrier.ownerOfActor(e.id)
      if player~=nil then M._clearWeaponInput(player) end
      destructionVfx.extinguishVehicle('gelua',e.id);destructionVfx.extinguishCarSmoke(e.id)
    end,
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
  vehicleRuntimeSettings.load()
  local savedAmbientAudio=configStorage.readSetting('ambient_audio.json')
  ambientAudio.setEnabled(not savedAmbientAudio or savedAmbientAudio.enabled~=false)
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
  do
    local saved=configStorage.readSetting('traffic_stall_watch.json')
    saFleet.setStallWatchEnabled(saved~=nil and saved.enabled==true)
  end
  local deleted,failed=hybridNative.cleanupActorScripts()
  if deleted>0 or failed>0 then
    logI(string.format('Cleaned %d stale hybrid actor scripts from /temp (%d failed)',deleted,failed))
  end
  if skinDeleted>0 or skinFailed>0 then
    logI(string.format('Cleaned %d stale custom skin materials from /temp (%d failed)',skinDeleted,skinFailed))
  end
  driverFocus.setProvider(getProceduralDriverFocus,getOwnedDriverFocus)
  installCameraTargetHook()
  if geLua.count()>0 then
    local ok,why=controlCarrier.ensure()
    if not ok then log('E',TAG,'Control carrier reconciliation failed: '..tostring(why)) end
  end
  nativeAudio.reconcile(geLua) -- attach any surviving cars during extension reload
  syncManualAudio()
  M._splitAudioRecovery.start()
  guihooks.trigger('EnvTrafficSplitScreenChanged',M.selectorSplitActive()==true)
  logI("EnvTraffic V1572 loaded")
end

local function processCarrierSwitch(dt)
  if core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return end
  local probe=carrierSpawnProbe
  if probe and (M._nativeClone.handles(probe.id) or M._nativeConfigSpawn.handles(probe.id)) then carrierSpawnProbe=nil;probe=nil end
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
  if pending and (M._nativeClone.handles(pending.id) or M._nativeConfigSpawn.handles(pending.id)) then carrierSwitchPending=nil;pending=nil end
  if pending then
    pending.age=pending.age+dt
    local active=be:getPlayerVehicle(0)
    if active and active:getID()==pending.id and active:getJBeamFilename()=='envtrafficcontrol' then
      if settings.getValue('multiseat') then
        local assigned=nativeVehicles.assignedVehicles()[0]
        if not assigned or assigned:getID()~=pending.id or
          (not pending.targetId and M._nativeConfig.isSelector(pending.id)) then carrierSwitchPending=nil;return end
      end
      local owner=controlCarrier.byNativeId(pending.id)
      if owner and owner~=controlCarrier then
        carrierSwitchPending=nil
        M._splitGround.request()
        return
      end
      local nearest
      local launch=M._carConfigLauncher.pending
      -- A parts Apply respawns the same host; restore the requesting actor, not a nearby one.
      local targetId=pending.targetId or (launch and launch.phase~='navigate' and launch.host==pending.id
        and M._carConfigEnabled() and launch.actor)
      if targetId then nearest=geLua.get(targetId)
      else nearest=geLua.nearestTo(active:getPosition()) end
      carrierSwitchPending=nil
      if nearest then
        controlCarrier.adoptSelected(active)
        -- Selecting the same GELua target again must reattach its camera too.
        if geLua.selectedId()==nearest.id then M._deselectGeLuaActor(true) end
        local ok,reason
        if settings.getValue('multiseat') then
          ok,reason=M._selectGeLuaActor(nearest.id)
          if ok then M._syncPrimarySplitPresence(true) end
        else ok,reason=M.geLuaSelect(nearest.id) end
        if ok then
          log('I',TAG,'Native carrier switch: restored GELua '..nearest.id)
          if settings.getValue('multiseat') then M._splitGround.request() end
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
end

-- Explicit split-screen adoption must complete before the next reconciliation.
-- Reuse the existing switch transaction; never infer a nearby actor for it.
local function splitPrimaryHandoff(id,targetId)
  requestCarrierSwitch(id,targetId)
  if targetId and M._nativeConfig.isSelector(id) then processCarrierSwitch(0) end
end

local function updateManualAudio(e,dt)
    if e.kind=='car' then
      local car=e.instance.getTrafficDebugCar()
      customSfx.windStep(e.kind,e.id,car and car.state,dt)
    elseif e.kind=='helicopter' then
      local heliState,heliDescriptor,rx,ry,rz=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,heliState,dt)
      customSfx.helitick(heliState,heliDescriptor,e.id,dt,e.health,rx,ry,rz)
    elseif e.kind=='plane' then
      local planeState,planeDescriptor,propRate=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,planeState,dt)
      customSfx.planeTick(planeState,planeDescriptor,e.id,dt,e.health,propRate)
    elseif e.kind=='hovercraft' then
      local state,fanRate=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,state,dt)
      customSfx.hovercraftTick(state,fanRate,e.id,dt,controlCarrier.ownerOfActor(e.id)~=nil)
    elseif e.kind=='boat' then
      local boatState=e.instance.getSoundState()
      customSfx.windStep(e.kind,e.id,boatState,dt)
    end
end

function M._stashMissionActors(transition,first,changed,resumed)
  local retained=transition.retainedId
  if changed then
    local _,kind,id=controlCarrier.binding()
    if kind=='gelua' and id~=retained and (first or id==transition.id) then
      local leaving=geLua.get(id)
      if leaving then M._deselectGeLuaActor(true,leaving) end
      controlCarrier.release(true)
      groundControls.destroy()
      nativeAudio.select(nil)
      M._clearWeaponInput(0)
    end
    geLua.cancelGrab()
    remoteView=nil
    cosmeticsGizmo.disable()
    local count=geLua.stashForMission(retained,not first and transition.id or nil)
    log('I','EnvTraffic.MissionTransition',string.format('ACTORS_STASHED mission=%s count=%d retained=%s original=%s pending=%s',transition.missionId,count,tostring(retained),tostring(transition.id),tostring(transition.pendingActorId)))
  end
  if retained and not transition.pendingActorId then
    -- A late native keepPlayer decision can reactivate the original host
    -- without emitting a player switch. Restore its exact logical binding.
    if geLua.restoreMissionActor(retained) then
      missionVehicle.releaseActorHost(nativeAudio.carrierId(retained))
    end
    local active=be:getPlayerVehicle(0)
    if active and active:getActive() and active:getID()==transition.carrierId then
      if controlCarrier.matchesSelectedTarget(transition.carrierId,'gelua',retained) and geLua.selectedId()==retained then
        if resumed then controlCarrier.controllerReady(transition.carrierId) end
      else
        M._restoreMissionTarget(transition,true)
        missionVehicle.requestRebind(transition.carrierId)
      end
    end
    if resumed then log('I','EnvTraffic.MissionTransition','ACTOR_RETENTION_CONFIRMED mission='..transition.missionId..' id='..retained) end
  end
end

function M._resolveMissionActors(started,missionId)
  local transition,first,changed,resumed=missionVehicle.resolveActors(started,missionId)
  if transition then M._stashMissionActors(transition,first,changed,resumed) end
end

function M.onMissionStartWithFade(mission,userSettings)
  if mission.background then return end
  local transition=missionVehicle.begin(mission,userSettings,controlCarrier.status())
  if not transition then return end
  M.closeCarConfigView()
  M._nativeClone.clear("mission")
  M._carrierCamera.clear()
  M._clearWeaponInput()
  M._splitGround.stop("native_mission",false)
  local inspectorId=saFleet.getManualControlId()
  if inspectorId then M.saTrafficSetManualControl(inspectorId,false) end
  M._releasePursuitCamera(true)
  carrierSwitchPending=nil;carrierSpawnProbe=nil
  clearRecoveryState()
  vehicleCycler.stop()
  if transition.keepTraffic and transition.previousKeepTraffic==false then saFleet.restoreMissionTraffic() end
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
    carrierSwitchPending=nil;carrierSpawnProbe=nil
    M._clearWeaponInput()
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
    if state=='started' and not mission.background then
      M._resolveMissionActors(true,mission.id)
      missionStarted(mission.id)
    end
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
  M._resolveMissionActors(false)
  if data.context~='activity' or data.dragType~='headsUpRace' then return end
  local carrierId=be:getPlayerVehicleID(0)
  if not missionVehicle.ownsCarrier(carrierId) then return end
  local kind,id=controlCarrier.getDrivingTarget(carrierId)
  if kind~='gelua' then return end
  local entry=geLua.get(id)
  if not entry then return end
  local missionId=gameplay_missions_missionManager.getForegroundMissionId()
  if not missionId then return end
  local mission=gameplay_missions_missions.getMissionById(missionId)
  if mission and mission.missionType=='dragStripRace' and mission.mgr and mission.mgr.runningState=='running' then
    M.dragOpponentDial.apply(mission.mgr,entry.instance,missionVehicle.getLogging())
  end
end

-- Native placement is consumed by the existing logical placement owner.
local function applyNativeTeleport(onlyPending,force,explicitOnly,c)
  c=c or controlCarrier
  local launch=M._carConfigLauncher.pending
  if launch and launch.phase=='reset' and c.contains(launch.host) then return end
  if c==controlCarrier then
    M._resolveMissionActors(false)
    if missionVehicle.pendingActorId() then return end
  end
  local kind,id,pose,repair,source=c.takeNativeTeleport(onlyPending,force,explicitOnly)
  if not id or missionVehicle.discardsPlacement(id) then return end
  local ok,why=geLua.teleport(id,pose,repair)
  if not ok then
    log('W',TAG,'Could not teleport EnvTraffic vehicle '..id..': '..tostring(why))
  else
    c.commitNativeResetAnchor(id)
    if missionVehicle.getLogging() then
      missionVehicle.trace('placement.applied','source=%s target=%s:%d repair=%s',source,kind,id,tostring(repair))
    end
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
    local count=geLua.restoreMissionActors()
    if transition.actorsResolved then
      log('I','EnvTraffic.MissionTransition',string.format('ACTORS_RESTORED mission=%s count=%d original=%s',transition.missionId,count,tostring(transition.id)))
    end
    if transition.id and missionVehicle.discardsPlacement(transition.id) and geLua.get(transition.id) then
      -- Native missions may opt out of restoring startingInfo. The suspended
      -- logical actor still owns the requested freeroam return destination.
      local original=be:getObjectByID(transition.carrierId)
      if original and original:getJBeamFilename()=='envtrafficcontrol' then
        if not original:getActive() then original:setActive(1) end
        if be:getPlayerVehicleID(0)~=transition.carrierId then be:enterVehicle(0,original) end
      end
      transition.restored=M._restoreMissionTarget(transition,true)
      if not transition.restored then
        transition.restored=M.geLuaSelect(transition.id,true)
        if transition.restored then
          transition.carrierId=controlCarrier.binding()
          be:getObjectByID(transition.carrierId).playerUsable=true
        end
      end
      -- Consume the native mission's return placement without applying it to
      -- the unchanged dormant physics state, including repair teleports.
      if transition.restored then controlCarrier.takeNativeTeleport(false,true) end
    else
      transition.restored=M._restoreMissionTarget(transition,true)
    end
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
    if restored and missionVehicle.discardsPlacement(transition.id) then controlCarrier.takeNativeTeleport(false,true) end
    missionVehicle.clear()
    M._carrierCamera.layout('mission_finished')
    if carrierSelected then
      local entry=geLua.selected()
      if entry and controlCarrier.targetType()=='gelua' then
        controlCarrier.syncHome(entry)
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


function M.onUpdate(realDt,simDt)
  if M._worldEditor.active() then return end
  if not M._mapActive then return end
  M.pmCollision.onUpdate(realDt)
  if M.pmCollision.active then
    if ambientStart.frames>0 then M._advanceAmbientStart() end
    M._releasePursuitCamera(false)
    return
  end
  if M._nativeDelete.pending() then M._nativeDelete.advance(M) end
  if vehicleCycler.pendingNativeHandoff() then
    vehicleCycler.advanceNativeHandoff(missionVehicle.active() or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive())
  end
  if not missionVehicle.active() then
    M._splitGround.advance(M._splitSpawnReady,splitPrimaryHandoff,M._retirePrimaryCarrier,M._syncPrimarySplitPresence,M.geLuaDelete,M._registerSpawnedGeLua)
    M._splitAudioRecovery.advance()
  end
  if ambientStart.frames>0 then M._advanceAmbientStart() end
  if M._nativeClone.active() then
    local fallback=M._nativeClone.advance(M,realDt or simDt or 0)
    if fallback then considerCarrierSpawn(fallback) end
  end
  M._nativeConfigSpawn.advance(realDt or simDt or 0,M._splitSpawnReady,M._registerSpawnedGeLua,M.geLuaSelect,M.geLuaDelete)
  -- Explicit native placements remain valid during cinematic ownership.
  applyNativeTeleport(true)
  if not missionVehicle.active() then
    for _,c in controlCarrier.each() do if c~=controlCarrier then applyNativeTeleport(true,nil,nil,c) end end
  end
  M._advanceMissionTransition(realDt or simDt or 0)
  local outro=missionVehicle.outro()
  local pendingActorId=missionVehicle.pendingActorId()
  if not outro then
    processCarrierSwitch(realDt or simDt or 0)
    local launch=M._carConfigLauncher.pending
    if launch then
      local owner=controlCarrier.forPlayer(launch.player)
      local host,kind,actor
      if owner then host,kind,actor=owner.binding() end
      M._carConfigLauncher.advance(realDt or 0,M._carConfigEnabled(),host,kind,actor,
        owner and owner.isSelected(),be:getPlayerVehicleID(launch.player),geLua.get(launch.actor)~=nil)
    end
    if not missionVehicle.active() then
      if not carrierSwitchPending then M._splitGround.cleanupEndedSession(M.geLuaDelete,M._retirePrimaryCarrier,M._restoreBaseCarrier,realDt or simDt or 0) end
      -- Native solo view redirects camera-context lookups to its editing player.
      -- During solo view repair only the editing player.
      M._carrierCamera.advance(realDt or simDt or 0,M._carConfigSession.soloPlayer)
      if M._carConfigSession.cameraRestore then M._carConfigSession.observeCamera() end
    end
    materialMotionBlur.update(realDt or simDt or 0,geLua.count()>0 or (controlCarrier.targetType()=='traffic' and controlCarrier.isSelected()),controlCarrier)
  end
  if resetAllPending then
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
    log('I',TAG,'Explicit Reset All; restored '..restored..' GELua vehicle(s)')
  end
  local walkingAllowed=not outro and not missionVehicle.active() and not core_multiseat.isApplyingConfiguration() and not core_multiseat.isConfigurationEditActive()
  walkingEntry.update(M._enterClosestWalkGELua,walkingAllowed)
  walkingEntry.updatePrompt(realDt or simDt or 0,walkingAllowed)
  particleTime.update(realDt or 0,simDt or 0)
  if not missionVehicle.active() then vehicleCycler.start() end
  manualCapture.poll(realDt or simDt)
  worldCapture.tick(simDt or realDt,realDt)
  nightLighting.update()
  local dt=simDt or realDt or 0
  terraEnvironment.advanceWaves(dt)
  boatParticles.setPaused(dt<=0)
  heliRotorWash.setPaused(dt<=0)
  local selected=controlCarrier.controlledEntry(geLua)
  local carrierTraffic=controlCarrier.targetType()=='traffic' and controlCarrier.isSelected()
  local cameraGround=not carrierTraffic and selected and selected.kind=='car' and selected.instance.isCameraAttached()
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
    M._splitGround.update(dt,realDt or dt,saFleet)
  end
  tankShell.update(dt,geLua)
  if not outro then M._tickPlayerWeapons(dt) end
  destructionVfxSettings.tick(dt)
  destructionVfx.update(dt)
  local grabs=vehicleGrabber.constraints(dt)
  registeredDebris.update(dt,grabs)
  M._tickTankAudio(realDt or dt)
  local soundStart=profiler.begin(false)
  collisionSfx.tick(dt,realDt)
  skidSfx.tick(dt,realDt)
  terrainSfx.tick(dt,realDt)
  terrainSfxSettings.tick(realDt or dt)
  scrapeSfx.tick(dt,realDt)
  vehicleRuntimeSettings.tick(realDt or dt)
  customSfx.tick(dt,realDt)
  profiler.finish('audio.sfxTick',soundStart,nil,1)
  local geluaStart=profiler.begin(false)
  skidmarks.tick(dt)
  damagedPartsSettings.tick(realDt or dt)
  require('envTraffic/config/healthSettings').tick(realDt or dt)
  managedAI.update(dt,missionVehicle.active())
  M._pursuitCameraTick(dt)
  M._pursuitRespawnTick(dt)
  local frozenId=outro and outro.id or pendingActorId or controlCarrier.frozenGELuaId()
  geLua.update(dt,grabs,frozenId,M._splitGround.frozenIds())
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
  if not outro and not pendingActorId and not missionVehicle.hostsParked() then nativeAudio.update(dt,missionVehicle.active() and geLua or nil) end
  if not outro and not pendingActorId and not missionVehicle.hostsParked() then controlCarrier.follow(realDt or dt,geLua,saFleet) end
  local heliAudioStart=profiler.begin(false)
  customSfx.beginAircraftAudioFrame()
  geLua.each(updateManualAudio,dt)
  profiler.finish('audio.helicopterRotors',heliAudioStart,nil,geLua.count())
  -- Follow completed worker physics steps, not merely requested acceleration.
  local managedSpeed=trafficSimulationSpeed<=1 and 1 or math.min(trafficSimulationSpeed,saFleet.getAchievedSimulationSpeed())
  local manualBodies=geLua.collisionBodies(pendingActorId)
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
  local poolStart=profiler.begin(false)
  if workerActive then ambientAudio.update(dt,saFleet.forEachAudioCar) end
  profiler.finish('audio.poolUpdate',poolStart,nil,1)
  ambientHonkTimer=ambientHonkTimer+(tonumber(realDt) or dt)
  if ambientHonkTimer>=0.24 then
    local hornStart=profiler.begin(false)
    customSfx.ambient(saFleet.forEachAudioCar,ambientHonkTimer)
    profiler.finish('audio.ambientHornEval',hornStart,nil,1)
    ambientHonkTimer=0
  end
  if trafficCamera.carId and not saFleet.hasCarId(trafficCamera.carId) then detachTrafficCamera(true) end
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
    local state=windPose
    customSfx.planePresentation(state,e.id)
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
  if M._worldEditor.active() then return end
  if not M._mapActive then return end
  if M.pmCollision.active then return end
  local outro=missionVehicle.outro()
  applyNativeTeleport(false,nil,outro~=nil)
  if not missionVehicle.active() then
    for _,c in controlCarrier.each() do if c~=controlCarrier then applyNativeTeleport(false,nil,nil,c) end end
  end
  local pendingActorId=missionVehicle.pendingActorId()
  pmMaterialFirst.onPreRender()
  if carrierCapture.active() then carrierCapture.tick(dtReal,dtSim) end
  spotlights.beginManualFrame()
  heliGroundWash.beginFrame()
  local geluaStart=profiler.begin(false)
  local frozenId=outro and outro.id or pendingActorId or controlCarrier.frozenGELuaId()
  geLua.render(dtReal,dtSim,saFleet.isDebugEnabled(),saFleet.isPoseComparisonOverlayEnabled(),saFleet.isDebugDummiesEnabled(),frozenId,M._splitGround.frozenIds())
  if M._pauseHighlight.active then
    if M._pauseHighlight.routeActive() and M._pauseManageEnabled() then
      M._pauseHighlight.draw(geLua)
    else M._pauseHighlight.clear() end
  end
  cosmeticsGizmo.draw()
  registeredDebris.render(dtSim)
  explosionBody.draw()
  local componentSelection=geLua.selected()
  if componentSelection then
    aircraftComponents.draw(componentSelection.instance,componentSelection.kind)
  end
  local dropPos,dropForward
  if not outro and not pendingActorId and not missionVehicle.hostsParked() and (not missionVehicle.active() or controlCarrier.isSelected()) then
    dropPos,dropForward=controlCarrier.followPresentation(geLua,saFleet)
  end
  if not outro and not missionVehicle.hostsParked() then M._splitGround.present(saFleet) end
  if dropPos then
    local selected=controlCarrier.controlledEntry(geLua)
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
  if not outro and not pendingActorId and not missionVehicle.hostsParked() then nativeAudio.updatePresentation(dtSim,missionVehicle.active() and geLua or nil) end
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
  if not missionVehicle.hostsParked() and (not outro or missionVehicle.keepsTraffic()) then
    ambientAudio.updatePresentation()
  end
  radiusDebug.onPreRender(dtReal,dtSim)
  roadWidthViewer.onPreRender()
  if profiler.isEnabled() then profiler.recordFrame(dtReal,saFleet.getHitchCounters()) end
end

-- V028M handoff behavior retained: switching the real BeamNG player vehicle
-- releases only the external SAndreas Orbit target attachment. Traffic keeps running.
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
  M._nativeDelete.switched(M,oldId,newId,playerId)
  guihooks.trigger('EnvTrafficManageRosterChanged','switch')
  if playerId and playerId>=0 then
    M._clearWeaponInput(playerId)
    walkingEntry.vehicleSwitched(playerId,newId)
  end
  if playerId==0 and M._nativeClone.switched(oldId,newId) then
    playerAtlasCollision.onVehicleSwitched()
    return -- temporary native clone is never a logical carrier owner
  end
  if settings.getValue("multiseat") then
    M._splitGround.request()
    if not missionVehicle.active() then
      if playerId and playerId>=0 then
        if controlCarrier.byNativeId(newId) then M._carrierCamera.enter(playerId)
        else M._carrierCamera.forget(playerId) end
      end
      if playerId==0 then
        remoteView=nil
        playerAtlasCollision.onVehicleSwitched()
        if not controlCarrier.isEntering() and not controlCarrier.byNativeId(newId) then
          local switched=newId and be:getObjectByID(newId)
          if switched and switched:getJBeamFilename()=='envtrafficcontrol' then requestCarrierSwitch(newId) end
        end
      end
      return
    end
  end
  if playerId~=0 then return end
  local owner=controlCarrier.byNativeId(newId)
  if owner and owner~=controlCarrier then
    M._splitGround.request()
    log('W',TAG,'Primary assigned secondary carrier; waiting for native ownership reconciliation')
    playerAtlasCollision.onVehicleSwitched()
    return
  end
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.switch','old=%s new=%s',tostring(oldId),tostring(newId)) end
  if newId and not controlCarrier.isEntering() then
    local switched=be:getObjectByID(newId)
    if switched and switched:getJBeamFilename()=='envtrafficcontrol' and not M._nativeConfigSpawn.handles(newId) then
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
  if controlCarrier.isSelected() or controlCarrier.isEntering() then
    playerAtlasCollision.onVehicleSwitched()
    return -- Entering our anchor must not detach the procedural camera.
  end
  local keepView=newId and remoteView and remoteView.drivenNativeId==newId
  if not keepView then remoteView=nil end
  local _,leavingKind,leavingId=controlCarrier.binding()
  local leaving=leavingKind=='gelua' and geLua.get(leavingId)
  -- BeamNG has already transferred the player and owns the new camera.
  -- Do not restore a previous actor's historical FreeCam/orbit state.
  if leavingKind then controlCarrier.release(missionVehicle.ownsCarrier(oldId) or missionVehicle.hostsParked()) end
  M._deselectGeLuaActor(true,leaving)
  log('I','EnvTraffic.CameraHandoff',string.format('NATIVE_SWITCH old=%s new=%s actual=%s free=%s',
    tostring(oldId),tostring(newId),tostring((core_camera.getActiveCamName(0))),tostring((commands.isFreeCamera()))))
  local native=be:getPlayerVehicle(0)
  if native and not missionVehicle.active() then
    local host=controlCarrier.binding()
    if host and nativeVehicles.occupiedByOther(host,controlCarrier.playerIndex()) then controlCarrier.clearParkedEntry()
    else controlCarrier.parkNear(geLua,native:getPosition()) end
  end
  vehicleCycler.notePlayer()
  nativeAudio.select(nil)
  groundControls.destroy()
  playerAtlasCollision.onVehicleSwitched()
  local nativeOwnsCamera=missionVehicle.active()
  saHeli.onPlayerVehicleSwitched(true)
  saPlane.onPlayerVehicleSwitched(true)
  saHover.onPlayerVehicleSwitched(true)
  saBoat.onPlayerVehicleSwitched(true)
  detachTrafficCamera(false)
  if saBrick and saBrick.onPlayerVehicleSwitched then
    pcall(saBrick.onPlayerVehicleSwitched)
  end
  if keepView and not nativeOwnsCamera then core_camera.setByName(0,'envTrafficOrbit',true) end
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
function M._flightEntry(player)
  if missionVehicle.outro() then return end
  local c=controlCarrier.forPlayer(player or controlCarrier.playerIndex())
  if not c then return end
  local e=c.controlledEntry(geLua)
  if not e or e.instance.managedControl then return end
  if settings.getValue('multiseat') then
    if core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return end
    if gameplay_seatOccupants.getDriverPlayer(c.binding())~=c.playerIndex() then return end
  end
  return e
end
function M.saHeliSetKey(name,down,player)
  local e=M._flightEntry(player)
  return e and e.kind=='helicopter' and e.instance.setKey(name,down) or false
end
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
  local enabled=ambientAudio.setEnabled(v)
  local ok,err=configStorage.writeSetting('ambient_audio.json',{version=3,enabled=enabled})
  if not ok then log('W',TAG,'Standard engine audio save failed: '..tostring(err)) end
  if enabled and saFleet.getSnapshot().count>0 then ambientAudio.prewarm(saFleet.forEachEngineAudioCar) end
  guihooks.trigger("EnvTrafficTrafficChanged")
  return enabled
end
function M.saAudioAmbientSetGain(v) return ambientAudio.setGain(v) end
function M.saAudioAmbientSetCapacity(v) return ambientAudio.setCapacity(v) end
function M.saAudioAmbientSetRadius(v) return ambientAudio.setRadius(math.floor(tonumber(v) or 50)) end
function M.saAudioAmbientReset() return ambientAudio.reset(saFleet.forEachEngineAudioCar) end

local function requireTerraGround()
  if missionVehicle.active() then return false,'EnvTraffic spawning is unavailable during a mission' end
  local ready,why=terraEnvironment.checkGroundReadiness()
  if ready then return true end
  why='terra_environment_unavailable:'..tostring(why)
  log('E',TAG,'Cannot start traffic physics: '..why)
  return false,why
end
local function requireSpawnReady()
  if not extensions.envTrafficShaderAtlas.spawnReady() then
    return false,'Shader atlas preparation in progress; retry after ATLAS_COMPLETE in the log'
  end
  return requireTerraGround()
end
function M._retirePrimaryCarrier(retainHost,skipNativeCommands)
  local host,kind,id=controlCarrier.binding()
  local actor=kind~='traffic' and (id or controlCarrier.replacementTargetId()) or nil
  local entry=kind=='gelua' and geLua.get(id)
  M._carrierCamera.forget(controlCarrier.playerIndex())
  if entry then M._deselectGeLuaActor(true,entry) end
  if kind=='traffic' then saFleet.setManualControl(id,false) end
  M._releasePursuitCamera(false)
  remoteView=nil
  detachTrafficCamera(false)
  M._clearWeaponInput(0)
  groundControls.destroy()
  nativeAudio.select(nil)
  local v=host and be:getObjectByID(host)
  local valid=v and v:getJBeamFilename()=='envtrafficcontrol'
  controlCarrier.release(skipNativeCommands or not valid)
  controlCarrier.destroy(true,retainHost or not valid)
  M._refreshControlLegend(true)
  log('I','EnvTraffic.OwnershipTrace','PRIMARY_RETIRED carrier='..tostring(host)..' actor='..tostring(actor)..' retainHost='..tostring(retainHost))
  return actor
end
M._splitSpawnReady=requireSpawnReady
function M._refreshControlLegend(announce)
  local entry,trafficTank
  if controlCarrier.isSelected() then
    local kind=controlCarrier.targetType()
    if kind=='gelua' then
      local selected=controlCarrier.controlledEntry(geLua)
      if selected and selected.instance.isCameraAttached() then entry=selected end
    elseif kind=='traffic' and saFleet.hasManualControl() then
      trafficTank=saFleet.getManualTankFiringTransform()~=nil
    end
  end
  require('envTraffic/manual/controlLegend').refresh(entry,trafficTank,announce)
end
function M.onMultiseatSettingsApplied(changes,result)
  if result.success and settings.getValue('multiseat') then
    for player,v in pairs(nativeVehicles.assignedVehicles()) do
      M._nativeConfig.trace("ROSTER_APPLIED",v:getID(),player)
    end
  end
  if M._splitGround.settingsApplied(changes,result) then
    M._nativeClone.clear("multiseat")
    M._nativeConfigSpawn.clear()
    carrierSwitchPending=nil
    carrierSpawnProbe=nil
  end
end
function M.onSplitScreenChanged(enabled,count,layout,mode)
  require('envTraffic/presentation/lod').invalidateCameraLayout()
  if not enabled and not missionVehicle.active() and M._carConfigSession.soloPlayer==nil then
    M._carrierCamera.restorePrimaryOrbit(M._carrierCamera.capturePrimaryOrbit())
  end
  guihooks.trigger('EnvTrafficSplitScreenChanged',enabled==true)
  if enabled then
    M._nativeClone.clear("split_screen");M._nativeConfigSpawn.clear();require('envTraffic/ui/cosmeticsAdjustmentTab').setVueShortcutActive(false);cosmeticsGizmo.disable()
  else
    M._customizePlayer=nil
    -- Native disable owns restoration and clears its solo state itself.
    M._carConfigSession.soloPlayer=nil
  end
  if M._carConfigSession.active then guihooks.trigger('EnvTrafficCarConfigChanged') end
  M._actionMasks.setLegacyActive('EnvTrafficCosmeticsGizmo',not enabled)
  M._actionMasks.syncCycling()
  M._splitAudioRecovery.splitChanged(enabled,count)
  M._splitGround.request()
  M._actionMasks.trace("SPLIT_CHANGED")
  if not missionVehicle.active() then M._carrierCamera.layout(enabled and 'split_changed' or 'split_exit') end
end
function M.onSplitScreenLayoutChanged()
  require('envTraffic/presentation/lod').invalidateCameraLayout()
  if not missionVehicle.active() then M._carrierCamera.layout('layout_changed') end
end
function M.onLocalParticipantsChanged(revision)
  M._splitAudioRecovery.participantsChanged()
  M._actionMasks.syncCycling()
  M._splitGround.request()
  if M._carConfigSession.active then
    local player=M._carConfigSession.soloPlayer
    if player~=nil and not M._carConfigPlayerJoined(player) then M._carConfigSession.setSoloPlayer(nil) end
    guihooks.trigger('EnvTrafficCarConfigChanged')
  end
end
function M.onPlayerVehiclePresenceChanged(player,old,new)
  if not new or new.permissionMode=='passenger' or (old and old.vehicleId~=new.vehicleId) then
    M._clearWeaponInput(player)
  end
  M._splitGround.request()
end
function M.onCameraChanged(player,name,id)
  if not missionVehicle.active() then M._carrierCamera.changed(player,name,id) end
end
function M.onSettingsChanged()
  M._splitGround.settingsChanged()
end
function M.onInputBindingsChanged()
  walkingEntry.bindingsChanged()
  M._actionMasks.syncCycling()
  M._actionMasks.trace("BINDINGS_CHANGED")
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
function M._restoreBaseCarrier(v)
  local pose=M._carrierCamera.capturePrimaryOrbit()
  local ok,why=controlCarrier.transferBaseHost(v)
  if not ok then return false,why end
  if carrierSpawnProbe and carrierSpawnProbe.id==v:getID() then carrierSpawnProbe=nil end
  local e=controlCarrier.controlledEntry(geLua)
  if e then
    M._syncPrimarySplitPresence(true)
    vehicleCycler.noteFocus('gelua',e.id)
    M._carrierCamera.restorePrimaryOrbit(pose)
  end
  return true
end
function M._syncPrimarySplitPresence(active)
  if not active then
    M._deselectGeLuaActor(true)
    M._clearWeaponInput(0)
    nativeAudio.select(nil)
    M._carrierCamera.enter(controlCarrier.playerIndex())
  else
    local e=controlCarrier.controlledEntry(geLua)
    if e then
      geLua.select(e.id)
      e.instance.setCameraEnabled(true)
      bindSelectedGeLua()
      M._carrierCamera.enter(controlCarrier.playerIndex())
    end
  end
  M._refreshControlLegend(true)
end
function M.geLuaGetVehicles() return geLua.list() end
-- Dedicated vehicle management and native lifecycle scope. Actor identity comes from
-- actual carrier ownership, not the inspector's last selected actor.
function M._pauseManageEnabled()
  return M._mapActive and not missionVehicle.active() and not settings.getValue('multiseat') and
    not core_multiseat.isMultiseatActive() and not core_multiseat.isApplyingConfiguration() and
    not core_multiseat.isConfigurationEditActive() and not multiplayer_permissions and
    core_gamestate.state.state=='freeroam'
end
-- Configuration and vehicle management have different multiseat contracts.
function M._carConfigEnabled()
  return M._mapActive and not missionVehicle.active() and not multiplayer_permissions and
    not core_multiseat.isApplyingConfiguration() and not core_multiseat.isConfigurationEditActive() and
    (M.selectorSplitActive() or (not settings.getValue('multiseat') and not core_multiseat.isMultiseatActive() and core_gamestate.state.state=='freeroam'))
end
function M.onPartsTreeConfigChanged(tree,respawn)
  if not M._carConfigEnabled() then return end
  local target=extensions.core_vehicle_configTarget.resolveVehicleId()
  local owner=target and controlCarrier.byNativeId(target)
  if not owner or owner.isEntering() or (not M.selectorSplitActive() and owner~=controlCarrier) then return end
  local entry=owner.controlledEntry(geLua)
  if entry then
    M._carConfigLauncher.begin(tree,respawn,target,entry.id,owner.playerIndex())
  end
end
-- Both editors use the same player selection and actual carrier ownership.
function M._carConfigViewEntry()
  if not M._carConfigEnabled() then return end
  local owner=controlCarrier
  if M.selectorSplitActive() then owner=controlCarrier.forPlayer(M._customizePlayer or controlCarrier.playerIndex()) end
  local e=owner and owner.controlledEntry(geLua)
  if e and e==M._customizeEntry() then return e end
end
-- Direct configuration entry must explicitly choose a joined player. The launcher supplies
-- the exact actor and player instead; both routes validate live ownership here.
function M.selectCarConfigViewPlayer(player,actor)
  if not M._carConfigEnabled() or not M.selectorSplitActive() then return {ok=false,reason='Split-screen customization unavailable'} end
  for _,p in ipairs(M.selectorSplitPlayers()) do
    if p==player then
      local owner=controlCarrier.forPlayer(p)
      local e=owner and owner.controlledEntry(geLua)
      local nativeId=M._nativeCarConfigTarget(p)
      if (e and e.id==actor) or (nativeId and actor=='native:'..nativeId) then
        M.selectorSetCustomizePlayer(p)
        M._carConfigSession.confirmedActor=actor
        return {ok=true}
      end
      break
    end
  end
  return {ok=false,reason='Player vehicle changed'}
end
function M._carConfigPlayerJoined(player)
  if not M.selectorSplitActive() then return false end
  for _,p in ipairs(M.selectorSplitPlayers()) do if p==player then return true end end
  return false
end
-- Native vehicle configuration announces its target before acquiring solo view.
function M.onVehicleConfigTargetChanged(current,previous,reason)
  if current and reason=='begin' and M._carConfigSession.soloPlayer~=nil then M.closeCarConfigView() end
end
-- Native paint editor is deliberately separate from logical actor ownership.
function M._nativeCarConfigTarget(player)
  if not M._carConfigEnabled() then return end
  if M.selectorSplitActive() then
    player=player or M._customizePlayer
    if player==nil or not M._carConfigPlayerJoined(player) then return end
  else player=0 end
  local id=be:getPlayerVehicleID(player)
  local v=id and id>=0 and be:getObjectByID(id)
  if v and not M._pauseInternal(id,v:getJBeamFilename()) and M._pauseNativeEligible(v,v:getJBeamFilename()) then return id,v,player end
end
-- Resolve live ownership for both editor transitions and read-only snapshots.
function M._resolveCarConfigTarget(confirmed)
  local split=M.selectorSplitActive()
  local e,nativeId,nativeVehicle,player
  if not split or confirmed==true then
    e=M._carConfigViewEntry()
    if not e then nativeId,nativeVehicle=M._nativeCarConfigTarget() end
    if split then
      local actor=M._carConfigSession.confirmedActor
      if e and e.id~=actor then e=nil end
      if nativeId and actor~='native:'..nativeId then nativeId=nil;nativeVehicle=nil end
      if e or nativeId then
        player=M._customizePlayer or controlCarrier.playerIndex()
        if not M._carConfigPlayerJoined(player) then e=nil;nativeId=nil;nativeVehicle=nil;player=nil end
      end
    elseif e or nativeId then player=controlCarrier.playerIndex() end
  end
  local host=player~=nil and be:getPlayerVehicleID(player) or nil
  return e,nativeId,nativeVehicle,player,split,host
end
function M._readCarConfigSnapshot(e,nativeId,nativeVehicle,player,split,section,part)
  if split and not e and not nativeId then
    local players={}
    if M._carConfigEnabled() then
      for _,p in ipairs(M.selectorSplitPlayers()) do
        local owner=controlCarrier.forPlayer(p)
        local entry=owner and owner.controlledEntry(geLua)
        local id=M._nativeCarConfigTarget(p)
        players[#players+1]={id=p,actor=entry and entry.id or (id and 'native:'..id or 'unavailable'),label=M.selectorPlayerLabel(p)}
      end
    end
    return {available=false,split=true,players=players}
  end
  local result
  if nativeId then result=require('envTraffic/ui/nativePaintView').read(nativeId,nativeVehicle,section)
  else result=require('envTraffic/ui/carConfigView').read(M,e,section,part) end
  if split then result.split=true;result.player=player end
  return result
end
-- Explicit lifecycle transition: entry, section/part navigation or ownership invalidation.
function M.updateCarConfigSession(section,part,confirmed)
  local e,id,v,player,split,host=M._resolveCarConfigTarget(confirmed)
  local session=M._carConfigSession
  local changed=session.reconcileTarget(e,v,player,split,host)
  local result=M._readCarConfigSnapshot(e,id,v,player,split,section,part)
  local gizmoChanged=session.reconcileGizmo(M,result,e,split)
  if changed or gizmoChanged then result.inputReset=true end
  session.projectGizmo(result,e,split)
  return result
end
-- Ordinary parameter/history reads never acquire or release camera, solo or gizmo ownership.
function M.getCarConfigView(section,part,confirmed)
  local e,id,v,player,split,host=M._resolveCarConfigTarget(confirmed)
  local session=M._carConfigSession
  if not session.matches(e and e.id,v,player,split,host) then return {available=false,sessionChanged=true} end
  local result=M._readCarConfigSnapshot(e,id,v,player,split,section,part)
  session.projectGizmo(result,e,split)
  return result
end
function M.setCarConfigHistoryKeyboard(active)
  M._carConfigSession.setHistory(active==true and M._carConfigSession.active==true and M._carConfigViewEntry()~=nil)
end
function M.carConfigHistoryShortcut(action)
  if M._carConfigSession.historyActive and M._carConfigSession.active and M._carConfigViewEntry() then
    guihooks.trigger('EnvTrafficCarConfigHistoryShortcut',action)
  end
end
function M.setCarConfigGizmoKeyboard(blocked)
  if M._carConfigSession.active then require('envTraffic/ui/cosmeticsAdjustmentTab').setVueKeyboardBlocked(blocked==true) end
end
function M.setCarConfigGizmoMode(actor,part,mode)
  if not cosmeticsGizmo.isActive(actor,part,'vue') then return false,'Gizmo unavailable' end
  cosmeticsGizmo.setMode(mode,'vue')
  return true
end
function M.setCarConfigGizmoPointer(blocked)
  if M._carConfigSession.active then cosmeticsGizmo.setViewPointerBlocked(blocked==true) end
end
function M.carConfigViewSettled()
  local current=ui_router.getCurrent()
  local route=current and current.request.name
  if M._carConfigSession.active and M._carConfigEnabled() and route and (route=='pause' or route:sub(1,6)=='pause.') and simTimeAuthority.getPause() then
    simTimeAuthority.pause(false)
  end
end
function M.closeCarConfigView()
  M._carConfigSession.close()
end
function M._notifyCarConfigChanged(id)
  if M._carConfigSession.active and not cosmeticsGizmo.isViewDragging(id) then guihooks.trigger('EnvTrafficCarConfigChanged',id) end
end
function M.getCarConfigChoices(actor,kind,key)
  if not M._carConfigSession.active or (M.selectorSplitActive() and M._carConfigSession.confirmedActor~=actor) then return end
  local e=M._carConfigViewEntry()
  if e and e.kind=='car' and e.id==actor then return require('envTraffic/ui/carConfigView').choices(M,kind,key) end
end
function M.carConfigViewAction(actor,action,payload)
  if not M._carConfigSession.active then return {ok=false,reason='Configuration session closed'} end
  if type(actor)=='string' and actor:sub(1,7)=='native:' then
    local id,v,player=M._nativeCarConfigTarget()
    if M.selectorSplitActive() and M._carConfigSession.confirmedActor~=actor then return {ok=false,reason='Player vehicle changed'} end
    if not id or actor~='native:'..id then return {ok=false,reason='Current vehicle changed'} end
    if action=='openNativeConfig' and M.selectorSplitActive() then
      local api=extensions.ui_multiseat_multiseatVehicles
      local ok=api and api.configurePlayerVehicle(v,player)
      return {ok=ok==true,reason=not ok and 'Native configuration navigation declined' or nil}
    end
    return require('envTraffic/ui/nativePaintView').action(id,v,action,payload)
  end
  if M.selectorSplitActive() and M._carConfigSession.confirmedActor~=actor then return {ok=false,reason='Player vehicle changed'} end
  return require('envTraffic/ui/carConfigView').action(M,M._carConfigViewEntry(),actor,action,payload)
end
function M._pauseManageReady()
  return not M._nativeClone.active() and not controlCarrier.isEntering() and
    not core_input_actionFilter.isActionBlocked('switch_next_vehicle') and
    not core_input_actionFilter.isActionBlocked('switch_previous_vehicle')
end
function M._pauseInternal(id,model)
  return model=='envtrafficcontrol' or model=='envtrafficcarrier' or model=='envtrafficaudio' or trafficWorkers.isCarrierVehicle(id)
end
-- Destruction may arrive after the SimObject is gone. Unknown IDs must still invalidate.
function M._notifyNativeRosterChanged(reason,id)
  local v=be:getObjectByID(id)
  local model=v and v:getJBeamFilename()
  if model~='envtrafficcontrol' and M._pauseInternal(id,model) then return end
  guihooks.trigger('EnvTrafficManageRosterChanged',reason)
end
function M._pauseNativeEligible(v,model)
  return model~='unicycle' and v:getActive()==true and v.playerUsable==true
end
function M._pauseCurrentKey(current)
  if current then return 'gelua:'..current.id end
  local id=be:getPlayerVehicleID(0)
  if id and id>=0 then
    local v=be:getObjectByID(id)
    if v and not M._pauseInternal(id,v:getJBeamFilename()) then return 'native:'..id end
  end
end
function M._pauseNativeIds()
  local nativeIds={}
  nativeVehicles.scan(function(v,id,model,hidden,eligible)
    if not hidden and eligible and M._pauseNativeEligible(v,model) then
      nativeIds[#nativeIds+1]=id
    end
  end,M._pauseInternal)
  table.sort(nativeIds)
  return nativeIds
end
-- Hover is a presentation request, not a vehicle selection or control action.
function M.setDedicatedVehicleHighlight(key)
  if key==nil or key=='' then M._pauseHighlight.clear();return true end
  if not M._pauseManageEnabled() or not M._pauseHighlight.routeActive() or type(key)~='string' then
    M._pauseHighlight.clear();return false
  end
  local nativeId=tonumber(key:match('^native:(%d+)$'))
  if nativeId then
    local v=be:getObjectByID(nativeId)
    if v then
      local model=v:getJBeamFilename()
      if not M._pauseInternal(nativeId,model) and M._pauseNativeEligible(v,model) then
        return M._pauseHighlight.setNative(nativeId,v)==true
      end
    end
  else
    local id=tonumber(key:match('^gelua:(%d+)$'))
    local actor=id and geLua.get(id)
    if actor and (actor.playerSelectable or M._isPursuitActor(id) or actor==controlCarrier.controlledEntry(geLua)) then
      return M._pauseHighlight.set(actor)==true
    end
  end
  M._pauseHighlight.clear();return false
end
-- Dedicated vehicle manager snapshot; no native roster projection.
function M.getDedicatedVehicleRoster()
  if not M._pauseManageEnabled() then return {enabled=false} end
  local current=controlCarrier.controlledEntry(geLua)
  local data={enabled=true,actors={},nativeRows={},
    currentKey=M._pauseCurrentKey(current),manageable=M._pauseManageReady()}
  local catalog=require('envTraffic/catalog/catalog')
  geLua.each(function(e)
    local model=e.instance.getModel()
    local _,name=catalog.getVehicleMetadata(e.kind,model)
    data.actors[#data.actors+1]={id=e.id,kind=e.kind,name=name~='' and name or model,
      selectable=e.playerSelectable==true,pursuit=M._isPursuitActor(e.id)}
  end)
  nativeVehicles.scan(function(v,id,model,hidden,eligible)
    if not hidden and eligible and M._pauseNativeEligible(v,model) then
      local name=core_quickAccess and core_quickAccess.getVehicleName and core_quickAccess.getVehicleName(v)
      data.nativeRows[#data.nativeRows+1]={id=id,name=name and name~='' and name or model,selectable=true}
    end
  end,M._pauseInternal)
  table.sort(data.nativeRows,function(a,b) return a.id<b.id end)
  -- Keep presentation order separate from the vehicle cycling registry.
  if M._dedicatedVehicleOrder then
    local live,order={},{}
    for _,row in ipairs(data.nativeRows) do live['native:'..row.id]=true end
    for _,row in ipairs(data.actors) do live['gelua:'..row.id]=true end
    for _,key in ipairs(M._dedicatedVehicleOrder) do
      if live[key] then order[#order+1]=key;live[key]=nil end
    end
    for _,row in ipairs(data.nativeRows) do
      local key='native:'..row.id
      if live[key] then order[#order+1]=key end
    end
    for _,row in ipairs(data.actors) do
      local key='gelua:'..row.id
      if live[key] then order[#order+1]=key end
    end
    M._dedicatedVehicleOrder=order
    data.order=order
  end
  return data
end
function M.setDedicatedVehicleOrder(keys)
  if not M._pauseManageEnabled() or not M._pauseManageReady() or type(keys)~='table' then return false end
  local order,seen={},{}
  for _,key in ipairs(keys) do
    if type(key)~='string' or not (key:match('^gelua:%d+$') or key:match('^native:%d+$')) or seen[key] then return false end
    order[#order+1]=key;seen[key]=true
  end
  M._dedicatedVehicleOrder=order
  return true
end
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
  local c=controlCarrier.byNativeId(carrierId)
  return c and c.axes(carrierId,id,epoch,sequence,throttle,brake,steering,parking,geLua,saFleet) or false
end
function M._vluaControlCarrierAction(carrierId,id,epoch,sequence,name,value)
  if missionVehicle.outro() then return false end
  local c=controlCarrier.byNativeId(carrierId)
  return c and c.action(carrierId,id,epoch,sequence,name,value,geLua,saFleet) or false
end
function M._vluaControlCarrierTargetAck(carrierId,id,epoch)
  local c=controlCarrier.byNativeId(carrierId)
  if not c then return false end
  local accepted=c.targetAck(carrierId,id,epoch)
  if missionVehicle.getLogging() and accepted and missionVehicle.active() then missionVehicle.trace('target.ack','carrier=%d target=%d epoch=%d',carrierId,id,epoch) end
  return accepted
end
-- The actor owns the checkpoint, independent of the native host lifetime.
function M._vluaControlCarrierRecoveryHistory(carrierId,id,epoch,drop,keep,rows)
  local e=geLua.get(id)
  if not e or e.recoveryCarrier~=carrierId or e.recoveryEpoch~=epoch then return false end
  local h=e.recoveryHistory
  local count=h.last-h.first+1
  if drop<0 or keep<0 or drop+keep>count then
    log('E','EnvTraffic.ControlCarrier','Recovery checkpoint rejected actor='..id..' epoch='..epoch..' count='..count..' drop='..drop..' keep='..keep)
    return false
  end
  local start=h.first+drop
  local finish=start+keep-1
  for i=h.first,start-1 do h[i]=nil end
  for i=finish+1,h.last do h[i]=nil end
  for i=1,#rows do h[finish+i]=rows[i] end
  h.first,h.last=start,finish+#rows
  return true
end
function M._vluaControlCarrierRecoveryAck(carrierId,id,epoch)
  local c=controlCarrier.byNativeId(carrierId)
  return c and c.recoveryAck(carrierId,id,epoch) or false
end
function M._vluaControlCarrierFreeze(carrierId,id,epoch,frozen)
  local c=controlCarrier.byNativeId(carrierId)
  if not c then return end
  local kind,targetId=c.setNativeFreeze(carrierId,id,epoch,frozen)
  if c~=controlCarrier then return end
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
  if M._nativeClone.controllerReady(carrierId) or M._nativeConfigSpawn.controllerReady(carrierId) then return false end
  local c=controlCarrier.byNativeId(carrierId)
  if not missionVehicle.active() and settings.getValue('multiseat') then
    if c and M._splitGround.configurationChanged(carrierId,c) then M._splitGround.request();return false end
    if not c and M._nativeConfig.isSelector(carrierId) then M._splitGround.nativeChanged(carrierId);return false end
  end
  local ok=c and c.controllerReady(carrierId) or false
  if missionVehicle.active() and (not c or c==controlCarrier) then missionVehicle.requestRebind(carrierId) end
  return ok
end
function M._vluaControlCarrierHomeSaved(carrierId,id,epoch,sequence)
  if missionVehicle.active() then return false end
  local c=controlCarrier.byNativeId(carrierId)
  if not c then return false end
  return c.nativeHomeSaved(carrierId,id,epoch,sequence,geLua)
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

local function applyCameraIntent(wasFree,kind,id)
  -- Capture intent before any ownership/camera changes, not after teardown.
  local before=commands.isFreeCamera()
  if wasFree and not before then commands.setFreeCamera()
  elseif wasFree==false and before then
    commands.setGameCamera()
    if kind=='gelua' then core_camera.setByName(0,'envTrafficOrbit',true) end
  end
  log('I','EnvTraffic.CameraHandoff',string.format('SELECT kind=%s id=%s desiredFree=%s beforeFree=%s actual=%s free=%s',
    kind,tostring(id),tostring(wasFree),tostring(before),tostring((core_camera.getActiveCamName(0))),tostring((commands.isFreeCamera()))))
end
function M.nativeVehicleControl(id,wasFree)
  if settings.getValue('multiseat') and not missionVehicle.active() then return M._selectSplitVehicle(0,'native',id) end
  if nativeVehicles.occupiedByOther(tonumber(id),0) then return false,'Vehicle is occupied by another local player' end
  -- Preflight the target before releasing GELua camera ownership.
  local vehicle,err=nativeVehicles.find(id)
  if not vehicle then return false,err end
  if wasFree==nil then wasFree=commands.isFreeCamera() end
  local released,why=releaseVLuaManualControl()
  if not released then return false,why end
  M._clearWeaponInput(0)
  remoteView=nil
  detachTrafficCamera(false)
  -- The native player-switch notification is the sole carrier release
  -- boundary. Pre-releasing here duplicates the synchronous callback.
  local ok,reason=nativeVehicles.control(id)
  if ok then
    vehicleCycler.noteFocus('native',id)
    applyCameraIntent(wasFree,'native',id)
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
  if settings.getValue('multiseat') then
    for _,v in pairs(nativeVehicles.assignedVehicles()) do
      if v:getID()==vehicle:getID() then return false,'Assigned split-screen vehicles must be changed using Replace Current' end
    end
    for _,player in ipairs(core_multiseat.getJoinedPlayers()) do
      if be:getPlayerVehicleID(player)==vehicle:getID() then return false,'Vehicle is being viewed by a local player' end
    end
  end
  local selected=be:getPlayerVehicle(0)
  local wasSelected=selected and selected:getID()==vehicle:getID()
  if wasSelected then vehicleCycler.reconcile() end
  local fallback=wasSelected and vehicleCycler.fallback('native',id) or nil
  -- Enter the replacement before deleting the native player: no freecam gap.
  if fallback then
    local entered,reason=vehicleCycler.activate(fallback)
    if not entered then return false,'Cannot hand off before deletion: '..tostring(reason) end
  end
  vehicleCycler.beginNativeDelete(id)
  local executed,ok,reason=pcall(nativeVehicles.remove,id)
  vehicleCycler.finishNativeDelete(id)
  if not executed then error(ok) end
  if not ok then return false,reason end
  if wasSelected and not fallback then be:exitVehicle(0) end
  return true
end

function M.walkingEnterKey(player) walkingEntry.keyDown(player) end
function M.walkingEnterKeyUp(player) walkingEntry.keyUp(player) end

-- Commit the native presence and persona to the same host as our binding.
function M._adoptSplitCarrier(player,c)
  local host=be:getPlayerVehicle(player)
  return host and c.contains(host:getID()) and
    gameplay_seatOccupants.requestUnseatedPresence(player,host:getID(),'unrestricted') and
    extensions.ui_multiseat_multiseatVehicles.adoptFreeroamVehicle(player,host)
end
function M._selectSplitVehicle(player,kind,id)
  if missionVehicle.active() or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return false,'Native configuration or mission owns selection' end
  local joined=false
  for _,p in ipairs(core_multiseat.getJoinedPlayers()) do if p==player then joined=true;break end end
  if not joined then return false,'Player is no longer joined' end
  if kind=='native' then return nativeVehicles.cyclePresence(player,id) end
  local entry=geLua.get(id)
  if not entry then return false,'Unknown GELua vehicle' end
  local owner,c=controlCarrier.ownerOfActor(id)
  if not c then
    local own=controlCarrier.forPlayer(player)
    if own then
      local _,boundKind,boundId=own.binding()
      if boundKind=='gelua' and boundId then return false,'Player already has an assigned GELua vehicle' end
    end
    return M._enterClosestWalkGELua(player,entry,true)
  end
  local host=c.binding()
  local v=be:getObjectByID(host)
  if not v then return false,'Assigned control carrier is unavailable' end
  local mode=owner==player and 'unrestricted' or 'passenger'
  local ok,why=nativeVehicles.enterPresence(player,v,mode)
  if ok then
    M._splitGround.request()
    M._carrierCamera.enter(player)
    log('I','EnvTraffic.OwnershipTrace','PRESENCE_ENTRY player='..player..' owner='..owner..' actor='..id..' carrier='..host..' mode='..mode)
  end
  return ok,why
end
function M._enterClosestWalkGELua(player,entry,claimUnassigned)
  if settings.getValue('multiseat') and not claimUnassigned then return M._selectSplitVehicle(player,'gelua',entry.id) end
  if controlCarrier.ownerOfActor(entry.id) or not entry.playerSelectable then return false,'Vehicle already occupied or unavailable' end
  local primary=player==controlCarrier.playerIndex()
  local multi=settings.getValue('multiseat')==true
  if multi then
    local joined=false
    for _,p in ipairs(core_multiseat.getJoinedPlayers()) do if p==player then joined=true;break end end
    if not joined then return false,'Player is no longer joined' end
    local owner=extensions.ui_multiseat_multiseatVehicles
    if not owner or not owner.adoptFreeroamVehicle then return false,'Native multiseat vehicle adoption API unavailable' end
  elseif not primary then return false,'Player is no longer joined' end
  local c=controlCarrier.forPlayer(player)
  if multi and c and M._nativeConfig.isSelector(c.binding()) then return false,'Use the native vehicle selector to change your assigned vehicle' end
  if c and c.binding() and nativeVehicles.occupiedByOther(c.binding(),player) then return false,'Carrier is assigned to another player' end
  local walkPos,walkRot=gameplay_walk.getPosRot(player)
  local previous=be:getPlayerVehicle(player)
  local created=not c
  if created then c=controlCarrier.create(player) end
  local function restoreWalking()
    -- Roll back the transaction even if native walking is currently blocked.
    local restored
    if walkPos then restored=gameplay_walk.setWalkingMode(true,walkPos,walkRot,true,player)
    elseif previous then be:enterVehicle(player,previous);restored=be:getPlayerVehicleID(player)==previous:getID() end
    if not restored then log('W',TAG,'Walking entry rollback failed for player '..player) end
    if multi then M._splitGround.request() end
  end
  local ok,reason
  if primary then
    if multi then
      ok,reason=M._selectGeLuaActor(entry.id)
      if ok then bindSelectedGeLua() end
    else ok,reason=M.geLuaSelect(entry.id) end
  else ok,reason=c.enter(entry,false) end
  -- Entry can fail after native selection; never destroy an occupied host.
  if not ok then
    if c.isSelected() then
      restoreWalking()
    elseif created then controlCarrier.remove(player,true,false) end
    return false,reason
  end
  if not primary then
    entry.playerSelectable=false
    M._splitGround.syncGround(c,entry)
    M._carrierCamera.enter(player)
  end
  if multi then
    if not M._adoptSplitCarrier(player,c) then
      -- Native walking owns the transition back to the character. Let roster
      -- reconciliation retire an unoccupied host, never delete it here.
      restoreWalking()
      return false,'Native roster rejected walking entry'
    end
    M._splitGround.request()
  end
  return true
end

function M.geLuaSelect(id,deferCamera,wasFree)
  if settings.getValue('multiseat') and not missionVehicle.active() then return M._selectSplitVehicle(0,'gelua',id) end
  local target=geLua.get(id)
  if not target then return false,'unknown GELua vehicle ID '..tostring(id) end
  if not target.playerSelectable then return false,'Pursuit Manager helicopter is not player-selectable' end
  if wasFree==nil then wasFree=commands.isFreeCamera() end
  M._clearWeaponInput(0)
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  local ok,why=M._selectGeLuaActor(id,deferCamera,wasFree)
  if ok then
    bindSelectedGeLua()
    vehicleCycler.noteFocus('gelua',id)
    if not deferCamera then applyCameraIntent(wasFree,'gelua',id) end
  end
  return ok,why
end
-- Control ownership still belongs to the normal carrier/registry. Only the
-- orbit camera target is overridden; viewed rigs do not retain action maps.
function M.selectKeepView(kind,id)
  if settings.getValue('multiseat') then return M._selectSplitVehicle(0,kind,id) end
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
    core_camera.setByName(0,'envTrafficOrbit',true)
  end
  return true
end
function M.geLuaSelectKeepView(id) return M.selectKeepView('gelua',id) end
function M.geLuaDelete(id,preferGeLua)
  if settings.getValue('multiseat') and controlCarrier.ownerOfActor(tonumber(id)) then
    return false,'Assigned split-screen vehicles must be changed using Replace Current'
  end
  if M._splitGround.ownsActor(tonumber(id)) then return false,'Vehicle is controlled by another local player' end
  local e=geLua.get(id)
  if not e then return false,'unknown GELua ID '..tostring(id) end
  local kind=e.kind
  local wasSelected=geLua.selectedId()==e.id
  local _,boundKind,boundId=controlCarrier.binding()
  local wasControlled=boundKind=='gelua' and boundId==e.id
  local fallback=wasControlled and ((preferGeLua and vehicleCycler.fallback('gelua',id,'gelua')) or vehicleCycler.fallback('gelua',id)) or nil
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
    if wasControlled and not fallback and geLua.count()>0 then controlCarrier.park() end
    bindSelectedGeLua(not (wasControlled or wasSelected) or fallback~=nil)
  end
  return ok,reason
end

function M.geLuaReset(id)
  local e=geLua.get(id)
  if not e then return false,'unknown GELua ID '..tostring(id) end
  if e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat' then customSfx.releaseAirplane(e.id) end
  local ok,why=geLua.reset(e.id)
  local _,boundKind,boundId=controlCarrier.binding()
  if ok and boundKind=='gelua' and boundId==e.id and controlCarrier.isSelected() then
    M._selectGeLuaActor(e.id)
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
    M._notifyCarConfigChanged(e.id)
  end
  return ok,why
end
M.geLuaRepairAtCurrentPosition=M.geLuaRecoverInPlace
function M.geLuaSaveHome(id)
  local e=geLua.get(id)
  if not e then return false,'Save Home requires a spawned GELua vehicle' end
  local ok,why=geLua.saveHome(e.id)
  if ok then
    local _,c=controlCarrier.ownerOfActor(e.id)
    if c then c.syncHome(e) end
  end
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
function M.groundSaveHome(player)
  local c=player~=nil and controlCarrier.forPlayer(player)
  local e=player==nil and geLua.selected() or c and c.controlledEntry(geLua)
  if not e then return false,'Select a GELua vehicle to save Home' end
  return M.geLuaSaveHome(e.id)
end
function M.groundRespawn(player)
  local c=player~=nil and controlCarrier.forPlayer(player)
  local e=player==nil and geLua.selected() or c and c.controlledEntry(geLua)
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
  local def,name=require('envTraffic/catalog/catalog').getVehicleMetadata(e.kind,model)
  local spec=e.instance.getPaintSelection()
  return {id=e.id,kind=e.kind,model=model,name=name,colors=spec.colors,
    paintSlots=(def and def.paintSlots) or {1,2},finish=spec.finish,
    paintJob=spec.paintJob,paintJobs=spec.paintJobs}
end
local customizeHistory=require('envTraffic/manual/customizeHistory')
local carConfigState=require('envTraffic/manual/carConfigState')
local carConfigs=require('envTraffic/config/carConfigs')
M._customizePlayer=nil
function M.selectorSplitActive()
  return settings.getValue('multiseat') and core_multiseat.isMultiseatActive()
end
function M.selectorGetCustomizePlayer() return M._customizePlayer end
function M.selectorSplitPlayers()
  if not M.selectorSplitActive() then return nil end
  return core_multiseat.getJoinedPlayers()
end
function M._selectorPlayerEntry(player)
  local c=controlCarrier.forPlayer(player)
  if not c then return end
  local _,kind,id=c.binding()
  return kind=='gelua' and geLua.get(id) or nil
end
function M._customizeEntry()
  if not M.selectorSplitActive() then return geLua.selected() end
  return M._selectorPlayerEntry(M._customizePlayer or controlCarrier.playerIndex())
end
function M.selectorSetCustomizePlayer(player)
  if M._customizePlayer==player then return end
  local previous=M._customizeEntry()
  if previous and previous.kind=='car' then
    previous.instance.endCosmeticAdjustmentGesture()
    customizeHistory.finish(previous.id)
  end
  M._customizePlayer=player
  if M._carConfigSession.active then guihooks.trigger('EnvTrafficCarConfigChanged') end
end
function M.selectorPlayerLabel(player)
  local v=be:getPlayerVehicle(player)
  local name='No vehicle'
  if v then
    local c=controlCarrier.byNativeId(v:getID())
    local e
    if c then
      local _,kind,id=c.binding()
      if kind=='gelua' then e=geLua.get(id) end
    end
    if e then
      local _,displayName=require('envTraffic/catalog/catalog').getVehicleMetadata(e.kind,e.instance.getManagerStatus().model)
      name=displayName
    else
      name=nativeVehicles.displayName(v:getJBeamFilename())
    end
  end
  return 'Player '..(player+1)..' - '..name
end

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
  if customizeHistory.record(e.id,entry,gesture) then
    M._notifyCarConfigChanged(e.id)
  end
end
local function paintState(instance)
  local p=instance.getPaintSelection()
  return {colors=copyCustom(p.colors),finish=copyCustom(p.finish),id=p.paintJob}
end
local function upgradeState(instance,category)
  return {part=instance.getInstalledUpgrades()[category],
    installMode=instance.getUpgradeInstallMode(category),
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
  local e=M._customizeEntry()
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
local function applyCurrentCarConfig(e,data,repairBeforeLoad)
  local valid,reason=carConfigState.validate(data,e.instance.getManagerStatus().model)
  if not valid then return false,reason end
  -- Explicit saved-config loads repair in place before touching detached parts.
  -- History replay does not implicitly repair the vehicle.
  if repairBeforeLoad then
    local repaired,why=e.instance.repair()
    if not repaired then return false,'Repair before loading configuration: '..tostring(why) end
    geLua.restoreHealth(e)
    destructionVfx.extinguishVehicle('gelua',e.id)
    destructionVfx.extinguishCarSmoke(e.id)
  end
  local before=carConfigState.capture(e.instance,'Undo state')
  local ok,err=carConfigState.apply(e.instance,data)
  if not ok then
    local reverted,why=carConfigState.apply(e.instance,before)
    return false,err..(reverted and ' (previous customization restored)' or
      ' (rollback failed: '..tostring(why)..')')
  end
  return true,before
end
function M.selectorLoadCurrentGELuaConfig(name)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local data,reason=carConfigs.get(e.instance.getManagerStatus().model,name)
  if not data then return false,reason end
  e.instance.endCosmeticAdjustmentGesture()
  customizeHistory.finish(e.id)
  local ok,before=applyCurrentCarConfig(e,data,true)
  if not ok then return false,before end
  recordCustom(e,'configLoad',name,before,carConfigState.capture(e.instance,name))
  return true
end
function M.selectorCurrentGELuaPaint()
  local e=M._customizeEntry()
  return e and M.selectorGetGELuaPaint(e.id) or nil
end
function M.selectorApplyGELuaPaint(id,paint)
  local current=geLua.get(id)
  if not current then return false,'SAndreasNG vehicle no longer exists' end
  return current.instance.applyPaintSelection(paint.customColors,paint.customFinish)
end

function M.selectorApplyCurrentGELuaPaintjob(id)
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
  return e and e.kind=='car' and e.instance.getLicensePlate() or nil
end
function M.selectorSetCurrentGELuaLicensePlate(text,design)
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
  return e and e.kind=='car' and e.instance.getExtraChoices() or nil
end
function M.selectorApplyCurrentGELuaExtras(key)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getExtraChoices().selected
  local ok,reason=e.instance.setExtraChoice(key)
  if ok then recordCustom(e,'extras','extras',before,e.instance.getExtraChoices().selected) end
  return ok,reason
end
function M.selectorCurrentGELuaUpgrades()
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return nil end
  local groups,count,assets,errors=e.instance.getUpgradeChoices()
  return {id=e.id,model=e.instance.getManagerStatus().model,groups=groups,
    optionCount=count,assetCount=assets,errors=errors,installed=e.instance.getInstalledUpgrades(),
    allowAll=e.instance.getAllowAllUpgrades()}
end
function M.selectorSetCurrentGELuaAllowAllUpgrades(value)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getAllowAllUpgrades()
  local ok,reason=e.instance.setAllowAllUpgrades(value)
  if ok then recordCustom(e,'allowAll','allowAll',before,e.instance.getAllowAllUpgrades()) end
  return ok,reason
end
function M.selectorApplyCurrentGELuaUpgrade(category,part)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=upgradeState(e.instance,category)
  local ok,reason=e.instance.setUpgrade(category,part)
  if ok then recordCustom(e,'upgrade',category,before,upgradeState(e.instance,category)) end
  return ok,reason
end
function M.selectorCurrentGELuaOtherCosmetics()
  local e=M._customizeEntry()
  return e and e.kind=='car' and e.instance.getOtherCosmetics() or nil
end
function M.selectorAddCurrentGELuaOtherCosmetic(model,part,duplicateId)
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return nil end
  local custom,body=e.instance.getCosmeticAdjustmentChoices()
  return {id=e.id,parts=custom,bodyParts=body}
end
function M.selectorCurrentGELuaCosmeticGizmo(id,vehicleId)
  if M.selectorSplitActive() or multiplayer_permissions then return nil end
  local e=M._customizeEntry()
  if not e or e.kind~='car' or e.id~=vehicleId then return nil end
  return e.instance.getCosmeticGizmoPose(id)
end
function M.selectorCurrentGELuaCosmeticAdjustment(id)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return nil end
  return e.instance.getCosmeticAdjustmentState(id)
end
function M.selectorSetCurrentGELuaCosmeticAdjustment(id,field,value,gesture,partName)
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  return e.instance.undoCosmeticAdjustment()
end
function M.selectorRedoCurrentGELuaCosmeticAdjustment()
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  return e.instance.redoCosmeticAdjustment()
end
function M.selectorEndCurrentGELuaCosmeticAdjustmentGesture(actor)
  local e=actor and geLua.get(actor) or not actor and M._customizeEntry()
  if e and e.kind=='car' then
    e.instance.endCosmeticAdjustmentGesture()
    customizeHistory.finish(e.id)
  end
end
function M.selectorCurrentGELuaHandling()
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return nil end
  return e.instance.getHandlingEditSnapshot()
end
function M.selectorSetCurrentGELuaHandling(id,value,gesture)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getHandlingEditSnapshot()
  local ok,reason=e.instance.setHandlingEdit(id,value)
  if ok then recordCustom(e,'handling',id,before,e.instance.getHandlingEditSnapshot(),gesture) end
  return ok,reason
end
function M.selectorResetCurrentGELuaHandlingField(id)
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getHandlingEditSnapshot()
  local ok,reason=e.instance.resetHandlingEditField(id)
  if ok then recordCustom(e,'handling',id,before,e.instance.getHandlingEditSnapshot()) end
  return ok,reason
end
function M.selectorResetCurrentGELuaHandling()
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return false,'Select a GELua car' end
  local before=e.instance.getHandlingEditSnapshot()
  local ok,reason=e.instance.resetHandlingEdits()
  if ok then recordCustom(e,'handling','reset',before,e.instance.getHandlingEditSnapshot()) end
  return ok,reason
end
function M.selectorCurrentGELuaWheels()
  local e=M._customizeEntry()
  if not e or e.kind~='car' then return nil end
  local slots,options,installed,categories=e.instance.getWheelChoices()
  return {slots=slots,options=options,installed=installed,categories=categories}
end
function M.selectorApplyCurrentGELuaWheel(id,part)
  local e=M._customizeEntry()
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
  local e=M._customizeEntry()
  if not e then return false,'No SAndreasNG vehicle focused' end
  local before=paintState(e.instance)
  local ok,reason=M.selectorApplyGELuaPaint(e.id,paint)
  if ok then recordCustom(e,'paint','paint',before,paintState(e.instance)) end
  return ok,reason
end
function M.selectorCurrentGELuaCustomizeHistory()
  local e=M._customizeEntry()
  return e and customizeHistory.status(e.id) or nil
end
function M.selectorEndCurrentGELuaCustomizeHistoryGesture()
  local e=M._customizeEntry()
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
    local ok,reason=instance.setUpgrade(entry.target,values.part,values.installMode)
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
  local e=M._customizeEntry()
  if not e then return false,'Select a SAndreasNG vehicle' end
  if e.instance.endCosmeticAdjustmentGesture then e.instance.endCosmeticAdjustmentGesture() end
  local ok,reason=customizeHistory.step(e.id,true,function(entry,values)
    return replayCustomization(e,entry,values)
  end)
  if ok then M._notifyCarConfigChanged(e.id) end
  return ok,reason
end
function M.selectorRedoCurrentGELuaCustomization()
  local e=M._customizeEntry()
  if not e then return false,'Select a SAndreasNG vehicle' end
  if e.instance.endCosmeticAdjustmentGesture then e.instance.endCosmeticAdjustmentGesture() end
  local ok,reason=customizeHistory.step(e.id,false,function(entry,values)
    return replayCustomization(e,entry,values)
  end)
  if ok then M._notifyCarConfigChanged(e.id) end
  return ok,reason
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
  if settings.getValue('multiseat') then return false,'Use the native vehicle selector during split-screen' end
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
      local loaded,before=applyCurrentCarConfig(current,saved,true)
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
    removed,why=nativeVehicles.remove(previousId)
    vehicleCycler.finishNativeDelete(previousId)
  else removed,why=saFleet.deleteSelectorReplacedTraffic(previousId) end
  if not removed then
    return false,'Replacement positioned, but previous vehicle could not be deleted: '..tostring(why)
  end
  return true,id,reason
end

function M._registerSpawnedGeLua(id)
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

-- The dedicated manager and native clone event share one capture/spawn implementation.
function M._captureLogicalClone(entry)
  local ready,why=requireSpawnReady()
  if not ready then return nil,why end
  local rig=entry.instance
  local model=rig.getModel()
  local def=require('envTraffic/catalog/catalog').getVehicleMetadata(entry.kind,model)
  if not def then return nil,'Clone descriptor is unavailable' end
  local config,selection,extent
  if entry.kind=='car' then
    config=carConfigState.capture(rig,'Pause clone')
    config.licensePlate=nil
    selection={path=config.vehicle.path,variant=config.vehicle.variant,extras=config.extras,
      customColors=config.paint.colors,customFinish=config.paint.finish}
    extent=math.max(def.lineupHalfDepth,def.halfWidth)
  else
    local paint=rig.getPaintSelection()
    selection={model=model,customColors=paint.colors,customFinish=paint.finish}
    local bounds=def.geometry and (def.geometry.bounds or def.geometry.chassisBounds)
    local lo,hi=bounds and bounds.minimum,bounds and bounds.maximum
    if not lo or not hi or not tonumber(lo[1]) or not tonumber(lo[2]) or
      not tonumber(hi[1]) or not tonumber(hi[2]) then return nil,'Clone geometry bounds are unavailable' end
    extent=math.max(math.abs(lo[1]),math.abs(lo[2]),math.abs(hi[1]),math.abs(hi[2]))
  end
  local pose=rig.getResetPose()
  if not pose then return nil,'Clone source has no active pose' end
  local f=pose.forward
  local length=math.sqrt(f.x*f.x+f.y*f.y)
  if length<1e-6 then return nil,'Clone requires a horizontal source heading' end
  local forward={x=f.x/length,y=f.y/length,z=0}
  local distance=2*extent+3
  local placement={pos={x=pose.pos.x+forward.x*distance,y=pose.pos.y+forward.y*distance,z=pose.pos.z},forward=forward}
  return {kind=entry.kind,selection=selection,placement=placement,config=config,audioEnabled=not entry.audioCarrierDisabled}
end
function M._createLogicalClone(plan)
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local ok,newId=geLua.spawn(plan.kind,plan.selection,plan.placement,plan.audioEnabled)
  if not ok then return false,newId end
  if plan.config then
    local fresh=geLua.get(newId).instance
    local applied,err=carConfigState.applyToFresh(fresh,plan.config)
    if applied then applied,err=geLua.placeAt(newId,fresh.getResetPose()) end
    if not applied then geLua.remove(newId);return false,err end
  end
  M._registerSpawnedGeLua(newId)
  return true,newId
end

-- Pause UI action boundary: re-resolve the logical target at execution time.
-- No synthetic UI identity reaches the native vehicle provider.
function M.pauseManageAction(action,key)
  local function run()
    if not M._pauseManageEnabled() or not M._pauseManageReady() then
      return false,'Vehicle management is unavailable in this context'
    end
    local kind,id
    if type(key)=='string' then
      kind,id=key:match('^(%a+):(%d+)$')
      id=tonumber(id)
    end
    if not id or (kind~='gelua' and kind~='native') then return false,'Invalid vehicle identity' end
    local entry,vehicle,pursuit
    if kind=='gelua' then
      entry=geLua.get(id)
      pursuit=entry and M._isPursuitActor(id)
      if not entry or (not entry.playerSelectable and not (pursuit and (action=='repair' or action=='delete'))) then
        return false,'GELua vehicle is no longer selectable'
      end
    else
      vehicle=nativeVehicles.find(id)
      if not vehicle or trafficWorkers.isCarrierVehicle(id) or not M._pauseNativeEligible(vehicle,vehicle:getJBeamFilename()) then
        return false,'Native vehicle is no longer manageable'
      end
    end
    if action=='select' then
      if kind=='gelua' then return M.geLuaSelect(id) end
      return M.nativeVehicleControl(id)
    elseif action=='configure' then
      if not M._carConfigEnabled() then return false,'Vehicle configuration is unavailable' end
      if key~=M._pauseCurrentKey(controlCarrier.controlledEntry(geLua)) then
        local ok,why
        if kind=='gelua' then ok,why=M.geLuaSelect(id) else ok,why=M.nativeVehicleControl(id) end
        if not ok then return false,why end
      end
      if key~=M._pauseCurrentKey(controlCarrier.controlledEntry(geLua)) then
        return false,'Configuration target selection not confirmed'
      end
      if kind=='gelua' then
        if M._carConfigViewEntry()~=entry then return false,'Logical configuration target changed' end
        guihooks.trigger('EnvTrafficOpenCarConfig',{actor=id,player=0})
        return true
      end
      if be:getPlayerVehicleID(0)~=id then return false,'Native configuration target changed' end
      local result=ui_router.navigate('pause.vehicle.configurationcombined:pause-tab-combined-parts')
      if not result or result.success~=true then return false,'Native configuration navigation declined' end
      return true
    elseif action=='repair' then
      if kind=='gelua' then return M.selectorRepairGELua(id) end
      return M.nativeVehicleRepair(id)
    elseif action=='respawn' then
      if kind=='gelua' then return M.geLuaReset(id) end
      return M.nativeVehicleReset(id)
    elseif action=='delete' then
      if kind=='gelua' then return M.geLuaDelete(id,true) end
      return M.nativeVehicleDelete(id)
    end
    local current=controlCarrier.controlledEntry(geLua)
    if action=='others' then
      if key~=M._pauseCurrentKey(current) then return false,'Current vehicle changed; reopen the action' end
      -- Snapshot only user-selectable actors and ordinary playable native vehicles.
      -- Their respective deletion owners handle cleanup; never enumerate raw hosts for deletion.
      local actorIds={}
      geLua.each(function(e) if e.playerSelectable or e==current then actorIds[#actorIds+1]=e.id end end)
      local nativeIds=M._pauseNativeIds()
      for _,actorId in ipairs(actorIds) do
        if kind~='gelua' or actorId~=id then
          local ok,why=M.geLuaDelete(actorId)
          if not ok then return false,why end
        end
      end
      for _,nativeId in ipairs(nativeIds) do
        if kind~='native' or nativeId~=id then
          if trafficWorkers.isCarrierVehicle(nativeId) then return false,'Native roster changed during deletion' end
          local ok,why=M.nativeVehicleDelete(nativeId)
          if not ok then return false,why end
        end
      end
      return true
    elseif action=='clone' then
      if kind=='native' then
        if key~=M._pauseCurrentKey(current) then
          local selected,why=M.nativeVehicleControl(id)
          if not selected then return false,why end
          if be:getPlayerVehicleID(0)~=id then return false,'Native clone target selection not confirmed' end
        end
        if type(core_vehicles.cloneCurrent)~='function' then return false,'Native clone API unavailable' end
        local clone=core_vehicles.cloneCurrent()
        if not clone then return false,'Native clone did not complete' end
        return true
      end
      local plan,why=M._captureLogicalClone(entry)
      if not plan then return false,why end
      local ok,newId=M._createLogicalClone(plan)
      if not ok then return false,newId end
      local entered,err=M.geLuaSelect(newId)
      if not entered then return false,'Clone spawned, but selection failed: '..tostring(err) end
      return true
    end
    return false,'Unknown pause management action'
  end
  local function execute()
    if extensions.envTraffic~=M then return {ok=false,reason='EnvTraffic no longer owns this action'} end
    -- External UI callback must return an acknowledgement even if a changed engine API throws.
    local called,ok,why=xpcall(run,debug.traceback)
    if not called then why=ok;ok=false end
    log(ok and 'I' or 'W','EnvTraffic.VehicleManager','ACTION '..tostring(action)..' '..tostring(key)..' result='..tostring(ok)..' reason='..tostring(why))
    if ok then
      extensions.hook('trackNewVeh')
    elseif why then ui_message(called and why or 'Vehicle management failed; see log.',5,'envTrafficPauseManage') end
    guihooks.trigger('EnvTrafficManageRosterChanged')
    return {ok=ok==true,reason=not ok and why or nil}
  end
  if action=='clone' and gameplay_lowPerformance and type(gameplay_lowPerformance.confirmSpawn)=='function' then
    -- The stock warning may invoke the closure later; run() rechecks the current key.
    return gameplay_lowPerformance.confirmSpawn(execute) or {ok=false,reason='Spawn confirmation pending'}
  end
  return execute()
end

-- Dedicated public pursuit helicopter; the managed AI registry owns its assignment.
;(function()
  local pursuitId,autoView,activationRange=nil,false,100
  function M._isPursuitActor(id) return pursuitId~=nil and id==pursuitId end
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
      if restore and not commands.isFreeCamera() and core_camera.getActiveCamName()=='envTrafficOrbit' then
        remoteView=previousView
        if previousCam then core_camera.setByName(0,previousCam,true) end
      end
    end
    view,previousView,previousCam=nil,nil,nil
  end
  local function viewActive()
    return view~=nil and remoteView==view and not commands.isFreeCamera()
      and core_camera.getActiveCamName()=='envTrafficOrbit' and view.aimLock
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
      guihooks.trigger('EnvTrafficTrafficChanged')
    end
    releaseView(false)
    return false
  end
  function M.cycleVehicle(direction,player)
    if missionVehicle.active() then return false,'Vehicle switching is managed by the mission' end
    if settings.getValue('multiseat') then return vehicleCycler.cycle(direction,true,player or 0) end
    if player and player~=0 then return false,'Only the primary player is active' end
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
    local loaded,ctor=pcall(require,'core/cameraModes/envTrafficOrbit')
    if not loaded or type(ctor)~='function' then cameraUnavailable=true;return end
    previousCam=core_camera.getActiveCamName()
    previousView=remoteView
    view={kind='gelua',id=pursuitId,aimLock=true,playerKind=kind,playerId=id,drivenNativeId=kind=='native' and id or nil}
    remoteView=view
    commands.setGameCamera()
    core_camera.setByName(0,'envTrafficOrbit',true)
  end
  function M._releasePursuitCamera(restore) releaseView(restore) end
  function M._pursuitRemoved(kind,id)
    if previousView and ((previousView.kind==kind and previousView.id==id) or (kind=='native' and previousView.drivenNativeId==id)) then previousView=nil end
    if kind=='gelua' and id==pursuitId then
      releaseView(true);pursuitId=nil;cameraUnavailable=false;elapsed=0;clearRespawn()
      guihooks.trigger('EnvTrafficManageRosterChanged','pursuit_removed')
      guihooks.trigger('EnvTrafficTrafficChanged')
    elseif view and kind==view.playerKind and id==view.playerId then
      releaseView(false)
    end
  end
  function M._resetPursuit()
    releaseView(false);pursuitId=nil;autoView=false;activationRange=100;cameraUnavailable=false;elapsed=0
    autoRespawn=true;respawnDelay=15;clearRespawn()
    guihooks.trigger('EnvTrafficTrafficChanged')
  end
  function M.getPursuitState(liveOnly)
    local e=pursuitId and geLua.get(pursuitId)
    local mode=pursuitId and managedAI.assignment('gelua',pursuitId)
    local disabled=e and crashed(e)
    local state={id=pursuitId,model=e and e.instance.getModel(),mode=mode,autoCamera=autoView,
      cameraActive=viewActive(),disabled=disabled,
      respawnRemaining=disabled and mode and respawnAge and math.max(0,math.ceil(respawnDelay-respawnAge))}
    if not liveOnly then
      state.range,state.autoRespawn,state.respawnDelay=activationRange,autoRespawn,respawnDelay
      state.cameraAvailable=M.hasOrbitSupport()
    end
    return state
  end
  function M.setPursuitCamera(enabled)
    if type(enabled)~='boolean' then return false,'Invalid camera option' end
    autoView=enabled;cameraUnavailable=false;elapsed=.1
    sightSamples,sightKind,sightId=0,nil,nil
    if not enabled then releaseView(true) end
    guihooks.trigger('EnvTrafficTrafficChanged')
    return true
  end
  function M.setPursuitRange(value)
    if type(value)~='number' or value~=value then return false,'Invalid camera distance' end
    activationRange=math.max(50,math.min(150,math.floor(value+.5)))
    guihooks.trigger('EnvTrafficTrafficChanged')
    return true
  end
  function M.setPursuitRespawn(enabled)
    if type(enabled)~='boolean' then return false,'Invalid respawn option' end
    autoRespawn=enabled
    if not enabled then clearRespawn() end
    guihooks.trigger('EnvTrafficTrafficChanged')
    return true
  end
  function M.setPursuitRespawnDelay(value)
    if type(value)~='number' or value~=value then return false,'Invalid respawn delay' end
    respawnDelay=math.max(5,math.min(120,math.floor(value+.5)))
    retryIn=0
    guihooks.trigger('EnvTrafficTrafficChanged')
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
    -- Pursuit deployments share the original Hunter flying handling; base handling stays model-owned.
    local placement={pos=p,forward=forward,pursuitFlyingHandling='$ HUNTER 0.55 0.50 -0.0005 0.005 0.01 0.001 1.0 0.001 1.0 0.5 0.001 0.2 1.0 0.2 0.9985 0.992 0.992 0.992 2.0 2.0 7.0'}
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
    M._registerSpawnedGeLua(actor)
    local assigned,reason=managedAI.command('gelua',actor,mode,'player',0)
    if not assigned then M.geLuaDelete(actor);return false,reason end
    -- The old actor stays until the replacement has a valid AI assignment.
    if wreck then
      local removed,why=M.geLuaDelete(wreck.id)
      if not removed then M.geLuaDelete(actor);return false,why end
    end
    pursuitId=actor;cameraUnavailable=false;elapsed=.1;clearRespawn()
    guihooks.trigger('EnvTrafficManageRosterChanged','pursuit_deployed')
    guihooks.trigger('EnvTrafficTrafficChanged')
    return true
  end
  function M.deployPursuit(model,mode)
    if pursuitId then return false,'Delete the deployed helicopter first' end
    if not models[model] or (mode~='follow' and mode~='pursue') then return false,'Invalid helicopter or behavior' end
    if missionVehicle.active() or M.pmCollision.active then return false,'Pursuit is unavailable during missions or PM collision recovery' end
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
    local ok,why=managedAI.command('gelua',pursuitId,mode,'player',0)
    if ok then guihooks.trigger('EnvTrafficTrafficChanged') end
    return ok,why
  end
  function M.deletePursuit()
    if not pursuitId then return true end
    return M.geLuaDelete(pursuitId)
  end
end)()

-- Player-facing spawns explicitly request control after the actor exists.
function M._spawnAndSelectGeLua(kind,selection)
  local ok,id=geLua.spawn(kind,selection)
  if not ok then return false,id end
  local entered,why=M._selectGeLuaActor(id)
  return true,id,not entered and why or nil
end

function M.geLuaSpawnCar(path)
  if settings.getValue('multiseat') then return false,'Use the native vehicle selector during split-screen' end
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
  local ok,id,cameraReason=M._spawnAndSelectGeLua('car',path)
  if ok and saved then
    local entry=geLua.get(id)
    local loaded,loadError=carConfigState.apply(entry.instance,saved)
    if not loaded then
      geLua.remove(id)
      if previous and geLua.get(previous) then
        M._selectGeLuaActor(previous)
        bindSelectedGeLua()
      end
      return false,'Saved car config failed: '..tostring(loadError)
    end
  end
  if ok then
    M._registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end
function M.geLuaSpawnHelicopter(model)
  if settings.getValue('multiseat') then return false,'Use the native vehicle selector during split-screen' end
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  local ok,id,cameraReason=M._spawnAndSelectGeLua('helicopter',model)
  if ok then
    M._registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end


-- Airplane catalog: the model and its original GTA base/$ handling travel
-- together through vehicle.json, as they do in the helicopter catalog.
function M.geLuaSpawnPlane(model)
  if settings.getValue('multiseat') then return false,'Use the native vehicle selector during split-screen' end
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  model=model or planeSpawnModel or aircraftAssets.catalog('plane')[1]
  if not model then return false,'No airplane models found under /EnvTraffic_Airplanes/' end
  local ok,id,cameraReason=M._spawnAndSelectGeLua('plane',model)
  if ok then
    M._registerSpawnedGeLua(id)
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
function M.saPlaneSetKey(name,value,player)
  local e=M._flightEntry(player)
  return e and (e.kind=='plane' or e.kind=='hovercraft' or e.kind=='boat') and e.instance.setKey(name,value) or false
end
function M.saPlaneGearOrVector(down,player)
  local e=M._flightEntry(player)
  return e and e.kind=='plane' and e.instance.gearOrVector(down) or false
end
function M.saPlaneToggleGear(player)
  local e=M._flightEntry(player)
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
  if settings.getValue('multiseat') then return false,'Use the native vehicle selector during split-screen' end
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  model=model or hoverSpawnModel or aircraftAssets.catalog('hovercraft')[1]
  if not model then return false,'No hovercraft models found under /EnvTraffic_Hovercraft/' end
  local ok,id,cameraReason=M._spawnAndSelectGeLua('hovercraft',model)
  if ok then
    M._registerSpawnedGeLua(id)
    bindSelectedGeLua()
  end
  return ok,ok and id or id,cameraReason
end
-- Dedicated GELua boats. All model and handling data are converter-authored.
function M.geLuaSpawnBoat(model)
  if settings.getValue('multiseat') then return false,'Use the native vehicle selector during split-screen' end
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  local released,reason=releaseVLuaManualControl()
  if not released then return false,reason end
  detachTrafficCamera(false)
  model=model or boatSpawnModel or boatAssets.catalog()[1]
  if not model then return false,'No boat models found under /EnvTraffic_Boats/' end
  local ok,id,cameraReason=M._spawnAndSelectGeLua('boat',model)
  if ok then
    M._registerSpawnedGeLua(id)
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
        M._registerSpawnedGeLua(id)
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
-- Resolve control ownership independently of the primary camera or registry selection.
local function controlledWeaponVehicle(player)
  local c=controlCarrier.forPlayer(player)
  return c and c.controlledEntry(geLua)
end
local function weaponOwner(player)
  if M._actionMasks.pauseMenuOpen or missionVehicle.outro() or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return end
  local e=controlledWeaponVehicle(player)
  if e then
    if e.disabled or e.instance.managedControl or e.instance.isWaterDisabled() then return end
    return e.instance,e
  end
  if player==controlCarrier.playerIndex() and controlCarrier.isSelected() and
      controlCarrier.targetType()=='traffic' and saFleet.hasManualControl() and not saFleet.isManualDisabled() then
    return saFleet
  end
end
local function stopTankAim(player)
  local owner=tankAimHeld[player]
  if not owner then return end
  tankAimHeld[player]=nil
  if owner==saFleet then saFleet.stopManualTankAim() else owner.stopTurretAim() end
end
function M._clearWeaponInput(player)
  if player~=nil then
    weaponHeld[player]=nil
    stopTankAim(player)
  else
    for p in pairs(weaponHeld) do weaponHeld[p]=nil end
    for p in pairs(tankAimHeld) do stopTankAim(p) end
  end
end
function M.saTankCameraAimHold(value,player)
  player=player or controlCarrier.playerIndex()
  if not (value==true or (tonumber(value) or 0)>0) then stopTankAim(player);return true end
  local owner,e=weaponOwner(player)
  if not owner or (e and e.kind~='car') then return false end
  if player~=0 and not core_camera.getContextIdForPlayer(player) then return false,'No independent player camera' end
  local muzzle
  if owner==saFleet then muzzle=saFleet.getManualTankFiringTransform()
  else muzzle=owner.getTankFiringTransform() end
  if not muzzle then return false end
  tankAimHeld[player]=owner
  return true
end
local function fireTankWeapon(owner)
  local pos,dir,projectileOwner,reloadOwner
  if owner==saFleet then
    pos,dir=saFleet.getManualTankFiringTransform()
    reloadOwner=saFleet.getControlledDriverFocus(saFleet.getManualControlId())
  else
    pos,dir=owner.getTankFiringTransform()
    projectileOwner=owner
  end
  local ok,err=tankShell.fire(pos,dir,projectileOwner,reloadOwner)
  if ok then
    local cfg=tankSettings.get()
    customSfx.tankFire(pos)
    local dirx,diry,dirz=-(dir.x or 0),-(dir.y or 0),-(dir.z or 0)+(cfg.recoilVerticalBias or 0)
    local unit=math.sqrt(dirx*dirx+diry*diry+dirz*dirz)
    if unit>1e-8 and cfg.recoilImpulse>0 then
      local recoil={x=dirx/unit,y=diry/unit,z=dirz/unit}
      if owner==saFleet then
        saFleet.applyManualTankRecoil(pos,recoil,cfg.recoilImpulse,cfg.recoilLeverHeight)
      else
        owner.applyTankShellImpact({x=pos.x,y=pos.y,z=pos.z+(cfg.recoilLeverHeight or 0)},recoil,cfg.recoilImpulse)
      end
    end
  end
  return ok,err
end
local function releaseWeapon(player,weapon)
  local held=weaponHeld[player]
  if held then
    held[weapon]=nil
    if not next(held) then weaponHeld[player]=nil end
  end
  return true
end
local function fireWeapon(player,weapon,repeated)
  local owner,e=weaponOwner(player)
  local held=weaponHeld[player]
  if not owner or (player==0 and weapon=='primary' and geLua.grabOwnsMouse()) or
      (repeated and (not held or held[weapon]~=owner)) then
    releaseWeapon(player,weapon)
    return false,'No controllable weapon owner'
  end
  local aircraft=e and (e.kind=='plane' or e.kind=='helicopter')
  local missile=aircraft and owner.hasMissileWeapon()
  local gun=aircraft and owner.hasMachineGunWeapon()
  if aircraft then
    if (weapon=='primary' and not missile and not gun) or (weapon=='secondary' and not (missile and gun)) then return false end
    if not repeated then
      if not held then held={};weaponHeld[player]=held end
      held[weapon]=owner
    end
  elseif weapon~='primary' or (e and e.kind~='car') then return false
  elseif repeated then releaseWeapon(player,weapon);return false end
  local debugPrimary=primaryFireDebug and player==0 and weapon=='primary'
  if debugPrimary then
    if not repeated then primaryFireRepeatCount=0;primaryTrace('INPUT',e,'pressed')
    else
      primaryFireRepeatCount=primaryFireRepeatCount+1
      if primaryFireRepeatCount%120==0 then primaryTrace('INPUT',e,'repeat '..primaryFireRepeatCount) end
    end
  end
  local useMissile=aircraft and missile and weapon=='primary'
  local name=aircraft and (useMissile and 'missile' or 'machinegun') or 'tank'
  if debugPrimary and not repeated then primaryTrace('DISPATCH',e,name) end
  local ok,reason
  if aircraft then ok,reason=tankShell.fireAircraftWeapon(owner,useMissile)
  else ok,reason=fireTankWeapon(owner) end
  if debugPrimary and not repeated then primaryTrace('RESULT',e,(ok and 'success' or 'failed')..' weapon='..name..' reason='..tostring(reason)) end
  if not repeated and not ok and reason and reason~='Missile reloading' and reason~='Machine gun reloading' and reason~='Cannon reloading' then
    log('W',TAG,'Player '..(player+1)..' '..weapon..' weapon: '..reason)
  end
  return ok,reason
end
function M.saPrimaryFire(repeated,player) return fireWeapon(player or controlCarrier.playerIndex(),'primary',repeated) end
function M.saPrimaryFireRelease(player) return releaseWeapon(player or controlCarrier.playerIndex(),'primary') end
function M.saSecondaryFire(repeated,player) return fireWeapon(player or controlCarrier.playerIndex(),'secondary',repeated) end
function M.saSecondaryFireRelease(player) return releaseWeapon(player or controlCarrier.playerIndex(),'secondary') end
function M.saAircraftWeaponButton(weapon,pressed,player)
  player=player or controlCarrier.playerIndex()
  if not pressed then return releaseWeapon(player,weapon) end
  local e=controlledWeaponVehicle(player)
  if not e or (e.kind~='plane' and e.kind~='helicopter') then return false end
  return fireWeapon(player,weapon,false)
end
function M._tickPlayerWeapons(dt)
  for player,held in pairs(weaponHeld) do
    if held.primary then fireWeapon(player,'primary',true) end
    if held.secondary then fireWeapon(player,'secondary',true) end
  end
  for player,owner in pairs(tankAimHeld) do
    if weaponOwner(player)~=owner then stopTankAim(player)
    elseif dt>0 then
      local ctx=core_camera.getContextIdForPlayer(player)
      if player~=0 and not ctx then stopTankAim(player)
      else
        local forward=core_camera.getForward(ctx)
        if owner==saFleet then saFleet.aimManualTankAtCamera(forward,dt)
        else owner.aimTurretAtCamera(forward,dt) end
      end
    end
  end
end
function M._tickTankAudio(dt)
  customSfx.beginTankMotorFrame()
  local limits=tankSettings.get()
  for _,c in controlCarrier.each() do
    local e=c.controlledEntry(geLua)
    if e and e.kind=='car' then
      local rig=e.instance
      local motor=rig.getTurretState()
      if motor then customSfx.tankMotorTick(rig,motor,rig.getTankFiringTransform(),dt,limits) end
    end
  end
  if controlCarrier.targetType()=='traffic' and controlCarrier.isSelected() and saFleet.hasManualControl() then
    local motor=saFleet.getManualTankMotorState()
    if motor then customSfx.tankMotorTick(saFleet,motor,saFleet.getManualTankFiringTransform(),dt,limits) end
  end
  customSfx.endTankMotorFrame()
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
    if type(active)=='string' and active~='envTrafficOrbit' then return nil end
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

function M.saTrafficSpawnVLua(count)
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
  ambientStartup.finish('convoy_start')
  local ready,why=requireSpawnReady()
  if not ready then return false,why end
  detachTrafficCamera(true);ambientAudio.releaseAll()
  return saFleet.spawnVlua(count)
end
local function spawnAmbientRequest(pool,onlyPath,startDisabled)
  local ready,why=ambientStartup.call('GE.terraGround',requireSpawnReady)
  if not ready then return false,why end
  local ok,err
  if onlyPath then
    ok,err=saFleet.addCatalogueVehicle(onlyPath)
  else
    ambientStartup.call('GE.detachCamera',detachTrafficCamera,true);ambientAudio.releaseAll()
    ok,err=saFleet.spawnAmbient(pool,nil,startDisabled)
  end
  if ok then
    local warm,warmErr=ambientAudio.prewarm(saFleet.forEachEngineAudioCar)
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
function M.saTrafficSpawnAmbient(pool,onlyPath,startDisabled)
  local queuedMs=ambientStart.frames==0 and ambientStart.queuedTimer and ambientStart.queuedTimer:stop() or nil
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  local ok,why
  if ambientStartup.enabled then
    if onlyPath or startDisabled then
      ok,why=ambientStartup.run(function(n) return spawnAmbientRequest(n,onlyPath,startDisabled) end,pool,ambientNativeBenchmark,queuedMs)
    else ok,why=ambientStartup.run(spawnAmbientRequest,pool,ambientNativeBenchmark,queuedMs) end
  else ok,why=spawnAmbientRequest(pool,onlyPath,startDisabled) end
  guihooks.trigger('EnvTrafficTrafficChanged')
  return ok,why
end
-- UI requests defer heavy synchronous fleet creation until the status has
-- had five GE updates to reach the mounted menu.
function M.saTrafficQueueAmbient(pool,onlyPath,startDisabled)
  if ambientStart.frames>0 then return false,'Traffic startup is already queued' end
  if missionVehicle.active() or M.pmCollision.active then return false,'Traffic controls are unavailable during missions or PM collision recovery' end
  ambientStart.queuedTimer=ambientStartup.enabled and hptimer() or nil
  ambientStart.frames=5;ambientStart.pool=pool;ambientStart.error=nil
  ambientStart.onlyPath=onlyPath;ambientStart.startDisabled=startDisabled
  guihooks.trigger('EnvTrafficTrafficChanged')
  if simTimeAuthority.getPause() then simTimeAuthority.pause(false) end
  return true
end
function M._advanceAmbientStart()
  if missionVehicle.active() or M.pmCollision.active then
    ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error='Traffic startup cancelled by mission or PM collision recovery'
    guihooks.trigger('EnvTrafficTrafficChanged')
    return
  end
  ambientStart.frames=ambientStart.frames-1
  if ambientStart.frames==0 then
    local pool,onlyPath,startDisabled=ambientStart.pool,ambientStart.onlyPath,ambientStart.startDisabled
    ambientStart.onlyPath=nil;ambientStart.startDisabled=nil
    local ok,why=M.saTrafficSpawnAmbient(pool,onlyPath,startDisabled)
    if not ok then
      ambientStart.error=why or 'Traffic startup failed'
      log('E',TAG,ambientStart.error)
      guihooks.trigger('EnvTrafficTrafficChanged')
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
function M._ambientStartupWorkerEntered(token,attempt) ambientStartup.workerEntered(token,attempt) end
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
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
  ambientStartup.finish('traffic_reset')
  detachTrafficCamera(true)
  ambientAudio.releaseAll()
  return saFleet.reset()
end
function M.saTrafficDelete()
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  ambientStartup.finish('traffic_deleted');detachTrafficCamera(true);ambientAudio.releaseAll()
  saFleet.destroy(geLua.count()>0)
  guihooks.trigger('EnvTrafficTrafficChanged')
end
function M.saTrafficSetCount(count)
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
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
function M.saTrafficGetContactResponse() return playerAtlasCollision.getContactResponse() end
function M.saTrafficSetContactResponse(key,value) return playerAtlasCollision.setContactResponse(key,value) end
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
function M.saTrafficSetAtlasComponentSurfacesEnabled(value)
  return saFleet.setAtlasComponentSurfacesEnabled(value)
end
function M.saTrafficSetAtlasDetailedSurfaceEnabled(value)
  return saFleet.setAtlasDetailedSurfaceEnabled(value==true)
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
function M.saTrafficDeleteCatalogueVehicle(id)
  local controlled=saFleet.getManualControlId()==id
  local ok,why=saFleet.deleteCatalogueVehicle(id)
  if ok then
    if controlled then controlCarrier.releaseTraffic();M._refreshControlLegend(true) end
    if trafficCamera.carId==id then detachTrafficCamera(true) end
    guihooks.trigger('EnvTrafficTrafficChanged')
  end
  return ok,why
end
function M.saTrafficSetManualControl(id,value)
  if not value then
    local ok,why=saFleet.setManualControl(id,false)
    if ok then controlCarrier.releaseTraffic();M._refreshControlLegend(true) end
    return ok,why
  end
  if missionVehicle.active() then return false,'AI Inspector control is unavailable during missions' end
  M._clearWeaponInput(0)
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
    orbitAvailable=M.hasOrbitSupport()}
end
function M.saTrafficSetAttachedLineOnly(value)
  if value and not trafficCamera.carId then return false,'Attach SAndreas Orbit to a traffic car first' end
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
  M._clearWeaponInput(0)
  local selected=geLua.selected()
  if selected then selected.instance.setCameraEnabled(false);M._refreshControlLegend(true) end
  if trafficCamera.carId==id then return true end
  if trafficCamera.carId then
    -- Already in SAndreas Orbit: switching targets does not restart the camera.
    trafficCamera.carId=id
    saFleet.setPopulationProtectedCar(id)
    updatePreviewLineFilter()
    return true
  end
  if saBrick.isCameraAttached() then saBrick.setCameraEnabled(false) end
  local ok,err=pcall(function()
    local loaded,ctor=pcall(require,'core/cameraModes/envTrafficOrbit')
    if not loaded or type(ctor)~='function' then error('SAndreas Orbit camera is unavailable: '..tostring(ctor)) end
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
    core_camera.setByName(0,'envTrafficOrbit',true)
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
    tostring(a.serial),tostring(a.contactRowsReceived))}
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
function M.saTrafficGetStallWatchEnabled() return saFleet.getStallWatchEnabled() end
function M.saTrafficSetStallWatchEnabled(value)
  local enabled=value==true
  if enabled==saFleet.getStallWatchEnabled() then return enabled end
  saFleet.setStallWatchEnabled(enabled)
  local ok,err=configStorage.writeSetting('traffic_stall_watch.json',{version=1,enabled=enabled})
  if not ok then log('W',TAG,'Traffic stall watch save failed: '..tostring(err)) end
  return enabled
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
  if missionVehicle.pendingActorId()==id then return false end
  return geLua.response(id,generation,serial,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
end
function M.saTrafficGetAmbientDamageSnapshot() return saFleet.getAmbientDamageSnapshot() end
function M._vluaAmbientDamageContacts(carrierId,rows,soundRows)
  return saFleet.onVluaDamageContacts(carrierId,rows,soundRows)
end
function M.vehiclePowerGetSettings() return vehicleRuntimeSettings.powerSnapshot() end
function M.vehiclePowerSetSetting(key,value) return vehicleRuntimeSettings.setPower(key,value) end
function M.vehiclePowerResetDefaults() return vehicleRuntimeSettings.resetPowerDefaults() end
function M.saCustomSfxGetSettings() return vehicleRuntimeSettings.snapshot() end
function M.saCustomSfxSetSetting(key,value)
  local ok,err=vehicleRuntimeSettings.setAudio(key,value)
  if ok and (key=='referenceDistance' or key=='maxDistance') then customSfx.refreshDistance() end
  return ok,err
end
function M.saCustomSfxResetDefaults() return vehicleRuntimeSettings.resetAudioDefaults() end
function M.saCustomSfxHornFiles(refresh) return customSfx.hornFiles(refresh) end
function M.saCustomSfxHornDuration(path) return vehicleRuntimeSettings.hornDuration(path) end
function M.saCustomSfxSetHornDuration(path,length)
  return vehicleRuntimeSettings.setHornDuration(path,length)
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
function M.saCollisionSfxPreview(kind,player) return collisionSfx.preview(kind,player) end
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
  if key~='carUndersideSoftGround' then saFleet.syncBodySlidingTuning() end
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
-- /lua/ge/main.lua: resetGameplay(-1) broadcasts the actual global reset request.
-- Match native freeroam's permission/flowgraph gates; do not intercept mission reset.
function M.onResetGameplay(playerID)
  if playerID~=-1 or not M._mapActive or missionVehicle.active() or settings.getValue('multiseat')
    or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive()
    or core_gamestate.state.state~='freeroam' or multiplayer_permissions
    or (multiplayer_sessionManager and multiplayer_sessionManager.getCurrentSession())
    or (scenario_scenarios and scenario_scenarios.getScenario())
    or (campaign_campaigns and campaign_campaigns.getCampaign()) or core_recoveryPrompt.isActive()
    or geLua.count()==0 then return end
  for _,mgr in ipairs(core_flowgraphManager.getAllManagers()) do
    if mgr:blocksOnResetGameplay() then return end
  end
  resetAllHost=controlCarrier.binding()
  resetAllPending=true
  log('I',TAG,'RESET_ALL_REQUEST host='..tostring(resetAllHost))
end
-- A new native user reset action supersedes any unacknowledged global host reset.
function M.trackVehReset()
  resetAllHost=nil
end
function M.onVehicleResetted(id)
  local initial=initialControlResets[id]
  initialControlResets[id]=nil
  local globalReset=resetAllHost==id
  if globalReset then resetAllHost=nil end
  M._resolveMissionActors(false)
  local c=controlCarrier.byNativeId(id)
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.resetted','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  clearNativeVehicleFire(id)
  if M._nativeClone.handles(id) or M._splitGround.baseHostReset(id) or M._nativeConfigSpawn.handles(id) then return end
  if c and settings.getValue('multiseat') then
    local v=be:getObjectByID(id)
    if v and (v:getJBeamFilename()~='envtrafficcontrol' or (not missionVehicle.active() and M._splitGround.configurationChanged(id,c))) then
      -- Replacement reset must not recover the old actor.
      M._clearWeaponInput(c.playerIndex())
      M._splitGround.request()
      return
    end
  end
  if c then
    local _,kind,actor=c.binding()
    local launchReset=M._carConfigLauncher.reset(id,kind,actor,initial)
    if launchReset and kind=='gelua' then
      -- This native respawn is a UI command, not a logical R/recovery request.
      c.finishCarConfigReset(id)
      M._clearWeaponInput(c.playerIndex())
      c.controllerReady(id)
      return
    end
  end
  local consumed=c and c.noteNativeReset(id)
  if missionVehicle.active() then
    if missionVehicle.ownsCarrier(id) and not missionVehicle.outro() then
      local entry=geLua.selected()
      if not entry or not entry.instance.isCameraAttached() then missionVehicle.requestRebind(id) end
    end
    return
  end
  if c then
    -- Native controller reset restarts its input sequence. Renew only this binding.
    M._clearWeaponInput(c.playerIndex())
    c.controllerReady(id)
  end
  if consumed then return end
  -- Worker reset is a controller lifetime event, not a gameplay reset request.
  if not c then trafficWorkers.onNativeReset(id) end
  if initial or globalReset then
    log('I',TAG,'CONTROL_RESET_NO_RECOVERY host='..id..' reason='..(initial and 'initialization' or 'reset_all'))
    return
  end
  local e=c and c.controlledEntry(geLua)
  if not e then return end
  if core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return end
  -- Native resets with no explicit placement still repair the logical body.
  local ok,why=M.geLuaRecoverInPlace(e.id)
  if not ok then log('E',TAG,'Native in-place recovery failed: '..tostring(why)) end
end
function M.onSpawnCCallback(id)
  missionVehicle.preventDragOpponentEntry(id)
  M._nativeClone.loading(id)
end
M.onPreVehicleSpawned=nativeVehicles.preventMultiseatAutoEntry

function M.onVehicleReplaced(id)
  M._notifyNativeRosterChanged('replace',id)
  M._splitGround.nativeChanged(id)
  if not missionVehicle.active() then M._carrierCamera.hostChanged(id) end
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.replaced','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  clearNativeVehicleFire(id)
  considerCarrierSpawn(id)
  vehicleCycler.nativeChanged(id)
end
function M.onBeforeVehicleReplaced(id)
  M._nativeClone.replaced(id)
  initialControlResets[id]=nil
  if resetAllHost==id then resetAllHost=nil end
  M._nativeDelete.invalidate(id)
  M._nativeConfigSpawn.beforeReplace(id)
end

-- Native selector completion is the explicit authorization for bare-host
-- fallback; ordinary internal base spawns never emit these hooks.
function M.onVehicleSelectorSpawnNew(model,config)
  M._nativeConfigSpawn.selectorCompleted(model,config,M._retirePrimaryCarrier)
end
M.onVehicleSelectorReplaceCurrent=M.onVehicleSelectorSpawnNew

-- Native cloneCurrent emits this immediately before its normal spawn call.
function M.onPlayerVehicleCloned()
  M._nativeClone.begin(M)
end
function M.onVehicleSpawned(id)
  M._notifyNativeRosterChanged('spawn',id)
  local config=M._nativeConfig.trace("SPAWNED",id)
  -- Native base hosts complete their initial reset after GE spawn/selection.
  initialControlResets[id]=config and config.status=='base' or nil
  if M._nativeClone.spawned(id,config) then
    if carrierSpawnProbe and carrierSpawnProbe.id==id then carrierSpawnProbe=nil end
    if carrierSwitchPending and carrierSwitchPending.id==id then carrierSwitchPending=nil end
  else
    M._nativeConfigSpawn.spawned(id,config,M._retirePrimaryCarrier,M.geLuaDelete)
  end
  M._splitGround.nativeChanged(id)
  if not missionVehicle.active() then M._carrierCamera.hostChanged(id) end
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.spawned','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  clearNativeVehicleFire(id)
  considerCarrierSpawn(id)
  vehicleCycler.registerNative(id)
  playerAtlasCollision.onVehicleLifecycle(id)
  saFleet.onVehicleSpawned(id)
end

-- The native callback has now finished its own free-camera and ownership
-- transitions. Reconcile once, outside native vehicle:delete() dispatch.
function M._completeNativeDelete(candidate)
  local route,host,actor=candidate.route,candidate.host,candidate.actor
  local entry=geLua.get(actor)
  local tag='EnvTraffic.NativeDelete'
  local function abort(reason)
    log('W',tag,'ABORT route='..route..' host='..host..' actor='..actor..' reason='..reason)
  end
  if not M._mapActive or missionVehicle.active() or core_multiseat.isApplyingConfiguration()
    or core_multiseat.isConfigurationEditActive() or (route~='vehicle_tab' and not M._pauseManageEnabled()) then
    return abort('scope_changed')
  end
  if be:getObjectByID(host) or not entry then return abort('host_still_exists_or_actor_gone') end
  local _,owner=controlCarrier.ownerOfActor(actor)
  if owner and (owner~=controlCarrier or not owner.contains(host)) then return abort('actor_rehomed') end
  local liveHost,kind,boundActor=controlCarrier.binding()
  if liveHost==host and kind and (kind~='gelua' or boundActor~=actor) then return abort('binding_changed') end
  if route~='vehicle_tab' and liveHost~=host and liveHost and kind then return abort('another_actor_already_controlled') end
  local fallback
  if route~='vehicle_tab' then
    if not entry.playerSelectable or M._splitGround.ownsActor(actor) then return abort('actor_not_selectable') end
    fallback=vehicleCycler.fallback('gelua',actor,'gelua') or vehicleCycler.fallback('gelua',actor)
  end
  if liveHost==host then
    if kind=='gelua' then M._retirePrimaryCarrier(true,true)
    else controlCarrier.destroy(true,true) end
  end
  local ok,why=M.geLuaDelete(actor)
  log(ok and 'I' or 'W',tag,string.format('LOGICAL_DELETE route=%s host=%d actor=%d result=%s reason=%s',
    route,host,actor,tostring(ok),tostring(why)))
  if not ok then
    ui_message('SAndreasNG native deletion failed: '..tostring(why),5,'envTrafficNativeDelete')
    return
  end
  if fallback then
    local entered,err=vehicleCycler.activate(fallback,candidate.wasFree)
    log(entered and 'I' or 'W',tag,'HANDOFF kind='..fallback.kind..' id='..fallback.id..
      ' host='..tostring(controlCarrier.binding())..' result='..tostring(entered)..' reason='..tostring(err))
    if not entered then ui_message('SAndreasNG vehicle handoff failed: '..tostring(err),5,'envTrafficNativeDelete') end
  elseif route~='vehicle_tab' and geLua.count()>0 and not controlCarrier.binding() then
    local restored,err=controlCarrier.ensure()
    log(restored and 'I' or 'W',tag,'HOST_RESTORE result='..tostring(restored)..' reason='..tostring(err))
  end
  log('I',tag,'COMPLETE route='..route..' actor='..actor..' remaining='..geLua.count())
end
-- Native bulk deletion has completed. Never create or enter a host inside its
-- native destruction loop. Preserve the actual player, not a parked binding.
function M._completeNativeBulkDelete(context)
  local tag='EnvTraffic.NativeDelete'
  local all=context.route=='selector_all'
  local label=all and 'Delete All' or 'Delete Others'
  local function abort(reason)
    log('W',tag,'BULK_ABORT route='..context.route..' reason='..reason)
    ui_message('SAndreasNG '..label..': '..reason,5,'envTrafficNativeDeleteBulk')
  end
  if not M._pauseManageEnabled() then return abort('scope_changed') end
  local player=be:getPlayerVehicleID(0)
  if not all and (not player or player<0 or player~=context.player or not be:getObjectByID(player)) then
    return abort('player_changed_or_missing')
  end
  local host,kind,actor=controlCarrier.binding()
  local keep
  if all then
    -- Native permissions may leave a vehicle alive; never delete that native survivor.
    if player and player>=0 and be:getObjectByID(player) and player~=host then
      return abort('native_player_survived')
    end
  elseif context.host==player then
    if context.kind~='gelua' or host~=player or kind~='gelua' or actor~=context.actor or not geLua.get(actor) then
      return abort('unsupported_or_changed_carrier_binding')
    end
    keep=actor
  elseif host==player then
    return abort('player_binding_changed')
  end
  vehicleCycler.cancelNativeHandoff()
  -- A stale parked host must not cause geLuaDelete to select a replacement.
  if all then
    M._nativeClone.clear("bulk_delete_all")
    M._nativeConfigSpawn.clear()
    carrierSpawnProbe=nil;carrierSwitchPending=nil
    M._retirePrimaryCarrier(false,true)
  elseif not keep and host and not be:getObjectByID(host) then
    M._retirePrimaryCarrier(true,true)
  elseif not keep and kind=='gelua' then
    M._deselectGeLuaActor(true)
    controlCarrier.release()
  end
  local ids={}
  geLua.each(function(e) if e.id~=keep then ids[#ids+1]=e.id end end)
  local removed,failed=0,0
  for _,id in ipairs(ids) do
    local ok,why=M.geLuaDelete(id)
    if ok then removed=removed+1 else
      failed=failed+1
      log('E',tag,'BULK_ACTOR_FAILED actor='..id..' reason='..tostring(why))
    end
  end
  -- Stop population admission as well as removing existing traffic. Do not
  -- restore a historical traffic camera over the surviving player camera.
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
  ambientStartup.finish('traffic_deleted')
  detachTrafficCamera(false)
  ambientAudio.destroy()
  saFleet.destroy(geLua.count()>0)
  local restored=0
  if all then
    nativeAudio.destroy()
    if not be:getPlayerVehicle(0) then commands.setFreeCamera() end
  else
    restored=nativeAudio.recoverLostCarriers()
  end
  vehicleCycler.cancelNativeHandoff()
  guihooks.trigger('EnvTrafficManageRosterChanged','bulk_delete')
  log(failed==0 and 'I' or 'W',tag,string.format('BULK_COMPLETE route=%s player=%s keep=%s removed=%d failed=%d remaining=%d audioRestored=%d',
    context.route,tostring(player),tostring(keep),removed,failed,geLua.count(),restored))
  if failed>0 then ui_message('SAndreasNG '..label..': '..failed..' logical deletion(s) failed; see log.',5,'envTrafficNativeDeleteBulk') end
end
function M.onVehicleSelectorRemoveCurrent() M._nativeDelete.confirm('selector') end
function M.onVehicleTabInteractionRemoveVehicle(id)
  if id then M._nativeDelete.confirm('vehicle_tab',id) end
end
function M.onVehicleSelectorRemoveAll() M._nativeDelete.bulk('selector_all',M) end
function M.onVehicleSelectorRemoveOthers() M._nativeDelete.bulk('selector_others',M) end

function M.onVehicleDestroyed(id)
  M._nativeClone.destroyed(id)
  M._notifyNativeRosterChanged('destroy',id)
  initialControlResets[id]=nil
  if resetAllHost==id then resetAllHost=nil end
  M._nativeDelete.destroyed(M,id)
  M._nativeConfigSpawn.destroyed(id)
  local c=controlCarrier.byNativeId(id)
  if c then M._clearWeaponInput(c.playerIndex()) end
  M._splitGround.destroyedHost(id)
  if controlCarrier.contains(id) then
    M._actionMasks.setVehicle(controlCarrier.playerIndex(),nil)
  end
  if missionVehicle.getLogging() and missionVehicle.active() then missionVehicle.trace('vehicle.destroyed','id=%s',tostring(id)) end
  vehicleGrabber.cancelNative(id)
  M._pursuitRemoved('native',id)
  if remoteView and ((remoteView.kind=='native' and remoteView.id==id) or remoteView.drivenNativeId==id) then remoteView=nil end
  managedAI.removed('native',id)
  clearNativeVehicleFire(id)
  if carrierSpawnProbe and carrierSpawnProbe.id==id then carrierSpawnProbe=nil end
  if carrierSwitchPending and carrierSwitchPending.id==id then carrierSwitchPending=nil end
  vehicleCycler.nativeDestroyed(id,missionVehicle.active() or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive())
  playerAtlasCollision.onVehicleLifecycle(id)
  saFleet.onVehicleDestroyed(id)
end

function M.onExtensionUnloaded()
  M._worldEditor.close(false)
  vehicleRuntimeSettings.flush()
  M.closeCarConfigView()
  M._carConfigLauncher.clear()
  M._pauseHighlight.clear()
  M._nativeDelete.clear()
  M._nativeClone.clear("lifecycle")
  M._nativeConfigSpawn.clear()
  M._mapActive=false
  M._carrierCamera.clear()
  M._splitGround.stop("extension_unload",true)
  M._splitAudioRecovery.stop()
  M._releasePursuitCamera(true)
  ambientStart.queuedTimer=nil;ambientStart.frames=0;ambientStart.onlyPath=nil;ambientStart.startDisabled=nil;ambientStart.error=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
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
  carrierSwitchPending=nil;carrierSpawnProbe=nil
  clearRecoveryState()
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
  M._clearWeaponInput()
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
  M._actionMasks.clear()
  logI("EnvTraffic V1572 unloaded")
end

-- Stable engine hooks: additional timing only during explicit startup captures.
do
  for _,key in ipairs({'onUpdate','onPreRender','_vluaTrafficPoseFlatBatch','_vluaTrafficPose'}) do
    local original=M[key]
    M[key]=function(...)
      if ambientStartup.active then return ambientStartup.observe(key,original,...) end
      return original(...)
    end
  end
end

return M
