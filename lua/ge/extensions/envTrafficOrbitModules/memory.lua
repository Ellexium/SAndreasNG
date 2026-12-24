-- ENVTRAFFIC ORBIT MEMORY MODULE
-- Non-settings camera memory/storage.
--
-- Main camera usage:
--   local memory = require('envTrafficOrbitModules/memory')
--   memory.initState(self)
--   memory.resetForCameraConfigChanged(self)
--   memory.resetForVehicleSwitched(self)
--   memory.resetForManualReset(self)
--   memory.updateCombination(self, data)
--   memory.saveCurrent(self, data, 'manual-zoom')
--   memory.updateSaveTimer(self, data)
--   memory.applyResetFrame(self, data)

local FIXED = require('envTrafficOrbitModules/constants')
local SIZE_AWARE_ENABLED = FIXED.envTrafficOrbitSizeAwareEnabled

local M = {}

local util = require('envTrafficOrbitModules/util')
local safeNumber = util.safeNumber
local safeFileToken = util.safeFileToken
local getPathFileNameWithoutExtension = util.getPathFileNameWithoutExtension
local makeAttachedIdsToken = util.makeAttachedIdsToken
local copyVec3ToPlain = util.copyVec3ToPlain
local plainToVec3 = util.plainToVec3

local function makeCameraMemoryKey(mainVehicleId, attachedIds)
  local mainToken = tostring(tonumber(mainVehicleId) or 'unknown')
  local attachedToken = makeAttachedIdsToken(attachedIds)

  return mainToken .. '__attached__' .. attachedToken
end

local function attachedIdsEqual(a, b)
  return makeAttachedIdsToken(a) == makeAttachedIdsToken(b)
end

function M.initState(self)
  if not self then return end

  self._cameraMemory = {}
  self._cameraMemoryKey = nil
  self._cameraMemoryMainVehicleId = nil
  self._cameraMemoryAttachedIds = {}
  self._cameraMemorySaveTimer = 0
  self._cameraMemoryRestoreCooldown = 0
  self._cameraMemoryPendingReason = nil
  self._cameraResetWantsDefaults = false
  self._cameraResetSuppressMemoryRestore = false
  self._cameraResetCommitDefaults = false
  self._cameraResetCommitTimer = 0

  -- Manual reset should ease the visible automatic camera basis too.
  -- camRot can already be default while cameraForwardDir is offset by vehicle yaw follow.
  self._manualResetEaseActive = false
end

function M.resetForCameraConfigChanged(self)
  if not self then return end

  self._cameraMemoryKey = nil
  self._cameraResetWantsDefaults = false
  self._cameraResetSuppressMemoryRestore = false
  self._cameraResetCommitDefaults = false
  self._cameraResetCommitTimer = 0
  self._manualResetEaseActive = false
end

function M.resetForVehicleSwitched(self)
  if not self then return end

  self._cameraMemoryKey = nil
  self._cameraMemoryAttachedIds = {}
  self._cameraMemoryMainVehicleId = nil
  self._cameraMemorySaveTimer = 0
  self._cameraMemoryPendingReason = nil
  self._cameraResetWantsDefaults = false
  self._cameraResetSuppressMemoryRestore = false
  self._cameraResetCommitDefaults = false
  self._cameraResetCommitTimer = 0
  self._manualResetEaseActive = false
end

function M.resetForManualReset(self)
  if not self then return end

  self._cameraMemoryKey = nil
  self._cameraMemorySaveTimer = 0
  self._cameraMemoryPendingReason = nil
  self._cameraResetWantsDefaults = true
  self._cameraResetSuppressMemoryRestore = true
  self._cameraResetCommitDefaults = true
  self._cameraResetCommitTimer = 0.12

  -- Tell envTrafficOrbit.lua not to snap cameraForwardDir during reset.
  -- This lets automatic yaw-follow offsets ease back like manual orbit rotation.
  self._manualResetEaseActive = true
end

function M.getCurrentMainVehicleId(self, data)
  local vehId = nil

  pcall(function()
    if data and data.veh then
      vehId = data.veh:getID()
    end
  end)

  if vehId == nil then
    pcall(function()
      vehId = be:getPlayerVehicleID(0)
    end)
  end

  return tonumber(vehId)
end

function M.getCurrentCameraMemoryKey(self, data)
  local mainVehicleId = M.getCurrentMainVehicleId(self, data)
  local attachedIds = self and self.attachedTrailerIds or {}

  return makeCameraMemoryKey(mainVehicleId, attachedIds), mainVehicleId, attachedIds
end

function M.saveRecordForKey(self, key, mainVehicleId, attachedIds, reason)
  if not self or not key then
    return false
  end

  self._cameraMemory = self._cameraMemory or {}

  self._cameraMemory[key] = {
    version = 1,
    reason = tostring(reason or 'manual'),
    userSet = true,

    mainVehicleId = mainVehicleId,
    attachedIds = attachedIds or {},

    camDist = safeNumber(self.camDist, self.defaultDistance or 5.8),
    camLastDist = safeNumber(self.camLastDist, self.camDist or self.defaultDistance or 5.8),

    camRot = copyVec3ToPlain(self.camRot),
    camLastRot = copyVec3ToPlain(self.camLastRot),

    sizeAwareDefaultDist = self.sizeAwareDefaultDist,
    sizeAwareMinDist = self.sizeAwareMinDist
  }

  return true
end

function M.saveCurrent(self, data, reason)
  if not self then return false end

  local key, mainVehicleId, attachedIds = M.getCurrentCameraMemoryKey(self, data)

  local ok = M.saveRecordForKey(
    self,
    key,
    mainVehicleId,
    attachedIds,
    reason
  )

  if ok == true then
    self._cameraMemoryKey = key
    self._cameraMemoryMainVehicleId = mainVehicleId
    self._cameraMemoryAttachedIds = attachedIds or {}
  end

  return ok
end

function M.restoreForCurrentCombination(self, data, preserveRotation)
  if not self then return false end

  local key, mainVehicleId, attachedIds = M.getCurrentCameraMemoryKey(self, data)

  if not key then
    return false
  end

  self._cameraMemory = self._cameraMemory or {}
  local rec = self._cameraMemory[key]

  self._cameraMemoryKey = key
  self._cameraMemoryMainVehicleId = mainVehicleId
  self._cameraMemoryAttachedIds = attachedIds or {}

  if type(rec) == 'table' then
    local fallbackDist = self.sizeAwareDefaultDist or self.defaultDistance or 5.8

    -- Distance is per vehicle/trailer combo.
    self.camDist = safeNumber(rec.camDist, fallbackDist)
    self.camLastDist = safeNumber(rec.camLastDist, self.camDist)

    -- Rotation is only restored when explicitly allowed.
    -- For solo <-> trailer combo changes on the same main vehicle, keep current rotation.
    if preserveRotation ~= true then
      self.camRot = plainToVec3(rec.camRot, self.defaultRotation or vec3(0, -12, 0))

      local lastRotFallback = vec3(
        math.rad(self.camRot.x or 0),
        math.rad(self.camRot.y or -12),
        0
      )

      self.camLastRot = plainToVec3(rec.camLastRot, lastRotFallback)
    else
      if self.camRot == nil then
        self.camRot = vec3(self.defaultRotation or vec3(0, -12, 0))
      end

      if self.camLastRot == nil then
        self.camLastRot = vec3(math.rad(self.camRot.x or 0), math.rad(self.camRot.y or -12), 0)
      else
        self.camLastRot:set(math.rad(self.camRot.x or 0), math.rad(self.camRot.y or -12), 0)
      end
    end

    return true
  end

  -- First time seeing this exact vehicle + trailer combination this session:
  -- auto-fit distance, but keep the current rotation.
  if SIZE_AWARE_ENABLED == true and self.sizeAwareDefaultDist ~= nil then
    self.camDist = math.max(self.defaultDistance or 0, self.sizeAwareDefaultDist)
  else
    self.camDist = self.defaultDistance or self.camDist or 5.8
  end

  self.camLastDist = self.camDist

  if self.defaultRotation == nil then
    self.defaultRotation = vec3(0, -12, 0)
  end

  if self.camRot == nil then
    self.camRot = vec3(self.defaultRotation)
  end

  if self.camLastRot == nil then
    self.camLastRot = vec3(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
  else
    self.camLastRot:set(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
  end

  -- Do not save auto-fit as memory.
  -- Only user zoom/rotation should become remembered.
  return false
end

function M.updateCombination(self, data)
  if not self then return end

  if self._cameraResetWantsDefaults == true
    or (self._cameraResetSuppressMemoryRestore == true and (self.cameraResetted or 0) > 0) then
    return
  end

  local key, mainVehicleId, attachedIds = M.getCurrentCameraMemoryKey(self, data)

  local oldKey = self._cameraMemoryKey
  local oldMainVehicleId = self._cameraMemoryMainVehicleId
  local oldAttachedIds = self._cameraMemoryAttachedIds or {}

  local sameMainVehicle =
    oldMainVehicleId ~= nil
    and mainVehicleId ~= nil
    and tonumber(mainVehicleId) == tonumber(oldMainVehicleId)

  local changed =
    key ~= oldKey
    or tonumber(mainVehicleId) ~= tonumber(oldMainVehicleId)
    or not attachedIdsEqual(attachedIds, oldAttachedIds)

  if changed == true then
    -- If a manual zoom/rotation save was queued right before the trailer state changed,
    -- save it to the OLD combo, not the new one.
    if oldKey ~= nil and self._cameraMemoryPendingReason ~= nil then
      M.saveRecordForKey(
        self,
        oldKey,
        oldMainVehicleId,
        oldAttachedIds,
        self._cameraMemoryPendingReason .. '-before-combination-change'
      )

      self._cameraMemorySaveTimer = 0
      self._cameraMemoryPendingReason = nil
    end

    -- Same main vehicle means solo <-> trailer combo change.
    -- Restore combo-specific zoom, but keep the current rotation.
    local preserveRotation = sameMainVehicle == true

    M.restoreForCurrentCombination(self, data, preserveRotation)

    self._cameraMemoryRestoreCooldown = 0.25

    if ui_message then
      ui_message(
        'SAndreasNG Orbit camera combo: ' .. makeAttachedIdsToken(attachedIds),
        0.8,
        'photo_camera',
        'photo_camera'
      )
    end
  end
end

function M.queueSave(self, data, reason)
  if not self then return end

  self._cameraMemorySaveTimer = 0.35
  self._cameraMemoryPendingReason = reason or 'manual-input'
end

function M.updateSaveTimer(self, data)
  if not self then return end

  local dt = data and data.dt or 0

  self._cameraMemoryRestoreCooldown = math.max((self._cameraMemoryRestoreCooldown or 0) - dt, 0)
  self._cameraMemorySaveTimer = math.max((self._cameraMemorySaveTimer or 0) - dt, 0)

  if self._cameraMemorySaveTimer <= 0 and self._cameraMemoryPendingReason ~= nil then
    local reason = self._cameraMemoryPendingReason
    self._cameraMemoryPendingReason = nil
    M.saveCurrent(self, data, reason)
  end
end

function M.applyResetFrame(self, data)
  if not self then return end

  if self.defaultRotation == nil then
    self.defaultRotation = vec3(0, -12, 0)
  end

  self.defaultDistance = safeNumber(self.defaultDistance, 5.8)

  local wantsDefaults = self._cameraResetWantsDefaults == true
  local suppressMemoryRestore = self._cameraResetSuppressMemoryRestore == true

  local key, mainVehicleId, attachedIds = M.getCurrentCameraMemoryKey(self, data)
  local storedMemory = self._cameraMemory or {}
  local hasMemoryForCurrentCombo = key ~= nil and type(storedMemory[key]) == 'table'

  if wantsDefaults == true or suppressMemoryRestore == true then
    -- Numpad 5 / explicit reset:
    -- Set the wanted default camera target, but do NOT snap camLastRot/camLastDist.
    --
    -- camRot/camDist are the target.
    -- camLastRot/camLastDist are the smoothed/output state used by normal orbit smoothing.
    --
    -- Leaving camLastRot/camLastDist alone makes reset ease in with the same feel
    -- as manually rotating/zooming around the car.
    if self.camRot == nil then
      self.camRot = vec3(self.defaultRotation)
    else
      self.camRot:set(self.defaultRotation)
    end

    local resetTargetDist = self.defaultDistance

    if SIZE_AWARE_ENABLED == true and self.sizeAwareDefaultDist ~= nil then
      resetTargetDist = math.max(self.defaultDistance, self.sizeAwareDefaultDist)
    end

    self.camDist = resetTargetDist

    -- Only initialize smoothing state if it does not exist.
    -- Never overwrite an existing camLastRot/camLastDist during manual reset,
    -- because that is the snap.
    if self.camLastRot == nil then
      self.camLastRot = vec3(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
    end

    if self.camLastDist == nil then
      self.camLastDist = self.camDist
    end

    -- Important:
    -- sync the current combo key without restoring its memory.
    -- This prevents updateCombination from restoring memory
    -- immediately after the reset frames finish.
    self._cameraMemoryKey = key
    self._cameraMemoryMainVehicleId = mainVehicleId
    self._cameraMemoryAttachedIds = attachedIds or {}

    self._cameraResetWantsDefaults = false
  elseif hasMemoryForCurrentCombo == true then
    -- Non-manual reset, like vehicle switch/config refresh:
    -- memory is allowed here.
    M.restoreForCurrentCombination(self, data, false)
  else
    if self.camRot == nil then
      self.camRot = vec3(self.defaultRotation)
    else
      self.camRot:set(self.defaultRotation)
    end

    if SIZE_AWARE_ENABLED == true and self.sizeAwareDefaultDist ~= nil then
      self.camDist = math.max(self.defaultDistance, self.sizeAwareDefaultDist)
    else
      self.camDist = self.defaultDistance
    end

    if self.camLastRot == nil then
      self.camLastRot = vec3(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
    else
      self.camLastRot:set(math.rad(self.camRot.x), math.rad(self.camRot.y), 0)
    end

    self.camLastDist = self.camDist
  end
end

function M.updateManualResetCommit(self, data)
  if not self or self._cameraResetCommitDefaults ~= true then
    return false
  end

  self._cameraResetCommitTimer = math.max((self._cameraResetCommitTimer or 0) - (data and data.dt or 0), 0)

  if (self.cameraResetted or 0) <= 0 and self._cameraResetCommitTimer <= 0 then
    -- Manual reset has settled. Commit the reset/default view so switching away
    -- and back does not restore the old pre-reset manual camera.
    M.saveCurrent(self, data, 'manual-reset-defaults')

    if ui_message then
      ui_message(
        'SAndreasNG Orbit camera reset saved',
        0.8,
        'photo_camera',
        'photo_camera'
      )
    end

    self._cameraResetCommitDefaults = false
    self._cameraResetCommitTimer = 0
    self._manualResetEaseActive = false
    return true
  end

  return false
end

function M.clearResetSuppressIfSettled(self)
  if self and (self.cameraResetted or 0) <= 0 then
    self._cameraResetSuppressMemoryRestore = false

    if self._cameraResetCommitDefaults ~= true then
      self._manualResetEaseActive = false
    end
  end
end

function M.getCurrentVehicleConfigInfo()
  local out = {
    activePlayer = nil,
    vehicleDirectory = '',
    mainPartName = '',
    mainPartPath = '',
    model = '',
    partConfigFilename = '',
    configName = '',
    fileToken = 'unknown'
  }

  local okData, data = pcall(function()
    if extensions and extensions.core_vehicle_manager and extensions.core_vehicle_manager.getPlayerVehicleData then
      return extensions.core_vehicle_manager.getPlayerVehicleData()
    end

    return nil
  end)

  if okData and type(data) == 'table' then
    out.activePlayer = data.activePlayer
    out.vehicleDirectory = tostring(data.vehicleDirectory or '')

    if type(data.config) == 'table' then
      out.mainPartName = tostring(data.config.mainPartName or '')
      out.mainPartPath = tostring(data.config.mainPartPath or '')
      out.model = tostring(data.config.model or '')
      out.partConfigFilename = tostring(data.config.partConfigFilename or '')

      out.configName =
        getPathFileNameWithoutExtension(out.partConfigFilename)
        or out.model
        or out.mainPartName
        or ''
    end
  end

  if out.configName == '' then
    out.configName = out.model ~= '' and out.model or out.vehicleDirectory
  end

  out.fileToken = safeFileToken(out.configName)

  return out
end

function M.safeFileToken(value)
  return safeFileToken(value)
end

function M.makeAttachedIdsToken(ids)
  return makeAttachedIdsToken(ids)
end

return M
