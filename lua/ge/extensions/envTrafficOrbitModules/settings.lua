-- ENVTRAFFIC ORBIT SETTINGS MODULE
-- JSON-backed settings defaults, reads, writes, and typed accessors.
--
local M = {}
local CONSTANTS = require('envTrafficOrbitModules/constants')
M.DISTANCE_MIN = 4.0

local util = require('envTrafficOrbitModules/util')

local SETTINGS_DIR = '/settings/envTraffic'
local SETTINGS_FILE = 'settings/envTraffic/envTrafficOrbitCameraSettings.json'

local SETTING_DEFINITIONS = {
    -- ============================================================
    -- FOV
    -- ============================================================

    envTrafficOrbitFov = {
      default = 64,
      description = [[Base camera FOV.]],
      title = [[Fov]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 45,
        max = 100,
        step = 1
      },
      tags = { 'fov', 'camera', 'view', 'zoom', 'distance' }
    },

    envTrafficOrbitDynamicFovMaxAdd = {
      default = 19,
      description = [[Maximum extra FOV added at high speed.
Try 6, 10, 14, 18.]],
      title = [[Dynamic Fov Max Add]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 35,
        step = 1
      },
      tags = { 'dynamic', 'fov', 'max', 'add', 'speed', 'lift' }
    },

    envTrafficOrbitDynamicFovDollyZoomFeel = {
      default = 0.4,
      description = [[How much dynamic FOV should compensate camera distance for a dolly-zoom feel.
0 makes the car feel like it's going away from the camera. 1 moves the camera closer as FOV widens so the rear of the vehicle stays closer to its original screen size while the front stretches away.]],
      title = [[Dynamic FOV Dolly Zoom Feel]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 1,
        step = 0.05
      },
      tags = { 'dynamic', 'fov', 'dolly', 'zoom', 'vertigo', 'speed', 'distance', 'perspective' }
    },

    envTrafficOrbitCompleteHorizonRoll = {
      default = 0,
      description = [[0: None. 1: Only Aircraft. 2: All. Complete roll follows vehicle orientation through continuous full rolls.]],
      title = [[Complete Horizon Roll]],
      category = [[Framing]],
      settingType = 'number',
      range = { min = 0, max = 2, step = 1 },
      tags = { 'roll', 'horizon', 'aircraft' }
    },
    envTrafficOrbitMaximumCameraRoll = {
      default = 4.5,
      description = [[Maximum limited camera roll in degrees. 0 disables limited roll. Hidden when complete horizon roll applies to all vehicles.]],
      title = [[Maximum Camera Roll]],
      category = [[Framing]],
      settingType = 'number',
      range = { min = 0, max = 45, step = 0.1 },
      tags = { 'roll', 'limit', 'horizon' }
    },
    envTrafficOrbitRollNudgeStrength = {
      default = 1,
      description = [[Limited roll amplitude multiplier. In complete horizon roll mode, controls tracking responsiveness. 0 disables roll.]],
      title = [[Roll Nudge Strength]],
      category = [[Framing]],
      settingType = 'number',
      range = {
        min = 0,
        max = 5,
        step = 0.01
      },
      tags = { 'roll', 'nudge', 'strength', 'tuning' }
    },

    -- ============================================================
-- ============================================================

    envTrafficOrbitDistance = {
      default = 5.8,
      description = [[Base orbit distance.]],
      title = [[Default Distance]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 0,
        max = 60,
        step = 0.1
      },
      tags = { 'distance', 'camera', 'view', 'zoom', 'fov' }
    },

    envTrafficOrbitPitch = {
      default = -12,
      description = [[Default camera pitch.
Negative looks down from above.]],
      title = [[Pitch]],
      category = [[Camera Controls]],
      settingType = 'number',
      range = {
        min = -85,
        max = 85,
        step = 1
      },
      tags = { 'pitch', 'camera', 'view' }
    },

    envTrafficOrbitMouseSensitivity = {
      default = 0.5,
      description = [[Mouse/controller orbit sensitivity.]],
      title = [[Mouse Sensitivity]],
      category = [[Camera Controls]],
      settingType = 'number',
      range = {
        min = 0.1,
        max = 2,
        step = 0.01
      },
      tags = { 'mouse', 'sensitivity', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },

    envTrafficOrbitZoomSensitivity = {
      default = 13.14,
      description = [[Zoom input sensitivity.]],
      title = [[Zoom Sensitivity]],
      category = [[Camera Controls]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 1
      },
      tags = { 'zoom', 'sensitivity', 'camera', 'view', 'distance' }
    },

    envTrafficOrbitMotionFollowEnabled = {
      default = 1,
      description = [[Allows the car to fully spin under the camera during 360 turns and drifts]],
      title = [[Allow 360 Turns]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = { min = 0, max = 1, step = 1 },
      tags = { 'motion', 'follow', 'enabled', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    envTrafficOrbitAutocenterStrength = {
      default = 0.5,
      description = [[Autocenter master strength.]],
      title = [[Autocenter Strength]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 2,
        step = 0.01
      },
      tags = { 'autocenter', 'strength', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    envTrafficOrbitVehicleYawFollow = {
      default = 4,
      description = [[Vehicle direction follow intensity.
Lower = looser / more free orbit.
Higher = follows vehicle yaw faster.]],
      title = [[Vehicle direction follow intensity]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 20,
        step = 0.1
      },
      tags = { 'vehicle', 'yaw', 'follow', 'auto centering', 'motion follow', 'reverse' }
    },

    envTrafficOrbitVehiclePitchFollow = {
      default = 1.35,
      description = [[Vehicle pitch follow intensity multiplier.
Helps the camera account for hills without fully rolling/pitching with the car.]],
      title = [[Vehicle Pitch Follow]],
      category = [[Camera Controls]],
      settingType = 'number',
      range = {
        min = 0,
        max = 4,
        step = 0.05
      },
      tags = { 'vehicle', 'pitch', 'follow', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },

    envTrafficOrbitSideOffset = {
      default = 0,
      description = [[GTA-style shoulder offset.
Negative = camera/target shifted left.
Positive = shifted right.
0 = no constant/base shoulder offset.]],
      title = [[Side Offset]],
      category = [[Framing]],
      settingType = 'number',
      range = {
        min = -5,
        max = 5,
        step = 0.05
      },
      tags = { 'side', 'offset', 'composition', 'framing' }
    },

    envTrafficOrbitTargetSideOffsetFactor = {
      default = 0.55,
      description = [[How much of the side offset affects the look target.
0 = camera shifts left/right but still looks at vehicle center.
1 = camera and target both shift left/right together.]],
      title = [[Target Side Offset Factor]],
      category = [[Framing]],
      settingType = 'number',
      range = {
        min = -5,
        max = 5,
        step = 0.05
      },
      tags = { 'target', 'side', 'offset', 'factor', 'composition', 'framing' }
    },

    envTrafficOrbitFocusForwardOffset = {
      default = 0.55,
      description = [[Moves the camera focus point forward from the vehicle center.
This helps it feel less tied to the rear of the vehicle during turns.
Positive = toward front of vehicle.]],
      title = [[Focus Forward Offset]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = -5,
        max = 5,
        step = 0.05
      },
      tags = { 'focus', 'forward', 'offset', 'composition', 'framing' }
    },

    envTrafficOrbitFocusHeightOffset = {
      default = -0.2,
      description = [[Optional vertical aim lift.
Positive = aim slightly higher.]],
      title = [[Focus Height Offset]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = -4,
        max = 4,
        step = 0.1
      },
      tags = { 'focus', 'height', 'offset', 'composition', 'framing' }
    },

    -- ============================================================
    -- Speed-based camera shake
    -- ============================================================

    envTrafficOrbitSpeedShakeStrength = {
      default = 0.014,
      description = [[Turn down to 0 to turn it off.]],
      title = [[Speed Shake Strength]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 0.2,
        step = 0.005
      },
      tags = { 'speed', 'shake', 'strength', 'lift' }
    },

}

local DEFAULTS = {}
for key, definition in pairs(SETTING_DEFINITIONS) do
  DEFAULTS[key] = definition.default
end

M.FILE = SETTINGS_FILE

local function shallowCopyTable(src)
  local out = {}

  for k, v in pairs(src) do
    out[k] = v
  end

  return out
end

local function deepCopyTable(src)
  if type(src) ~= 'table' then
    return src
  end

  local out = {}

  for k, v in pairs(src) do
    out[k] = deepCopyTable(v)
  end

  return out
end

local function settingsWriteFailure(stage, detail)
  log('E', 'envTrafficOrbitSettings',
    'Settings persistence failed [' .. stage .. '] at ' .. SETTINGS_FILE .. ': ' .. tostring(detail))
  return false
end

local function writeFileChecked(settingsTable)
  if type(settingsTable) ~= 'table' then
    return settingsWriteFailure('input', 'expected settings table')
  end
  if not FS:directoryExists(SETTINGS_DIR) then
    local created, err = pcall(FS.directoryCreate, FS, SETTINGS_DIR, true)
    if not created then return settingsWriteFailure('directory', err) end
  end
  local writer, writerName
  if type(jsonWriteFile) == 'function' then
    writer = function() return jsonWriteFile(SETTINGS_FILE, settingsTable, true) end
    writerName = 'jsonWriteFile'
  elseif type(writeFile) == 'function' and type(jsonEncode) == 'function' then
    writer = function() return writeFile(SETTINGS_FILE, jsonEncode(settingsTable, true)) end
    writerName = 'writeFile/jsonEncode'
  else
    return settingsWriteFailure('write API', 'neither jsonWriteFile nor writeFile/jsonEncode is available')
  end

  local ok, result = pcall(writer)
  if not ok then
    return settingsWriteFailure(writerName, 'exception: ' .. tostring(result))
  end
  if result == false then
    return settingsWriteFailure(writerName, 'returned false; check user-folder mount and filesystem permissions')
  end
  if type(jsonReadFile) ~= 'function' then
    return settingsWriteFailure('readback API', 'jsonReadFile is unavailable after ' .. writerName)
  end
  local readOk, persisted = pcall(jsonReadFile, SETTINGS_FILE)
  if not readOk then
    return settingsWriteFailure('readback', 'exception: ' .. tostring(persisted))
  end
  if type(persisted) ~= 'table' then
    return settingsWriteFailure('readback', 'expected table, received ' .. type(persisted))
  end
  for key, expected in pairs(settingsTable) do
    local actual = persisted[key]
    -- JSON numeric round-trip can differ in the least-significant digits.
    local match = actual == expected
    if not match and type(actual) == 'number' and type(expected) == 'number' then
      match = actual == actual and expected == expected
        and math.abs(actual - expected) <= 1e-8 * math.max(1, math.abs(actual), math.abs(expected))
    end
    if not match then
      return settingsWriteFailure('readback mismatch',
        'key=' .. tostring(key) .. ' expected=' .. tostring(expected) .. ' (' .. type(expected)
        .. ') actual=' .. tostring(actual) .. ' (' .. type(actual) .. ')')
    end
  end
  for key in pairs(persisted) do
    if settingsTable[key] == nil then
      return settingsWriteFailure('readback unexpected key', tostring(key))
    end
  end
  return true
end

local function readFileChecked()
  local ok, data = pcall(function()
    if jsonReadFile then
      return jsonReadFile(SETTINGS_FILE)
    end

    return nil
  end)

  if ok and type(data) == 'table' then
    return data
  end

  return nil
end

-- Normalize disk and UI values at the ownership boundary.
local function normalizeValue(key, value)
  local definition = SETTING_DEFINITIONS[key]
  local number = tonumber(value)
  if not number or number ~= number or math.abs(number) == math.huge then
    number = definition.default
  end
  local range = definition.range
  number = util.clamp(number, range.min, range.max)
  if key == 'envTrafficOrbitCompleteHorizonRoll' or key == 'envTrafficOrbitMotionFollowEnabled' then
    number = math.floor(number + 0.5)
  end
  return number
end

local values

local function loadValues()
  if values then return values end
  local loaded = readFileChecked()
  local normalized = {}
  local needsWrite = not loaded
  for key in pairs(DEFAULTS) do
    local raw = loaded and loaded[key]
    local value = normalizeValue(key, raw)
    normalized[key] = value
    if value ~= raw then needsWrite = true end
  end
  if loaded then
    for key in pairs(loaded) do
      if DEFAULTS[key] == nil then needsWrite = true; break end
    end
  end
  if needsWrite then writeFileChecked(normalized) end
  values = normalized
  return values
end

function M.setValue(key, value)
  if DEFAULTS[key] == nil then
    log('W', 'envTrafficOrbit', 'Refusing unknown setting key: ' .. tostring(key))
    return false
  end
  local nextValues = shallowCopyTable(loadValues())
  nextValues[key] = normalizeValue(key, value)
  if not writeFileChecked(nextValues) then return false end
  values = nextValues
  return true
end

function M.resetDefaults()
  local defaults = shallowCopyTable(DEFAULTS)
  if not writeFileChecked(defaults) then return nil end
  values = defaults
  return shallowCopyTable(values)
end

function M.getCategory(key)
  local definition = SETTING_DEFINITIONS[key]
  return definition and definition.category
end

local function getMetadata(key, definition)

  return {
    key = key,
    default = definition.default,
    description = definition.description,
    title = definition.title,
    category = definition.category,
    settingType = definition.settingType,
    range = deepCopyTable(definition.range),
    tags = deepCopyTable(definition.tags)
  }
end

function M.shallowCopyMetadata()
  local out = {}

  for key, definition in pairs(SETTING_DEFINITIONS) do
    out[key] = getMetadata(key, definition)
  end

  return out
end

function M.shallowCopyValues()
  return shallowCopyTable(loadValues())
end

function M.applyToCamera(self)
    local settings = loadValues()

    -- FOV
    self.fov = settings.envTrafficOrbitFov
    self.dynamicFovMaxAdd = settings.envTrafficOrbitDynamicFovMaxAdd
    self.dynamicFovDollyZoomFeel = settings.envTrafficOrbitDynamicFovDollyZoomFeel

    -- Roll Nudge
    self.completeHorizonRoll = settings.envTrafficOrbitCompleteHorizonRoll
    self.maximumCameraRoll = math.rad(settings.envTrafficOrbitMaximumCameraRoll)
    self.rollNudgeStrength = settings.envTrafficOrbitRollNudgeStrength

-- Distance
    self.defaultDistance = settings.envTrafficOrbitDistance
    self.camDist = self.camDist or self.defaultDistance
    self.camMinDist = M.DISTANCE_MIN

    -- Default rotation / controls
    local pitch = settings.envTrafficOrbitPitch
    local yaw = CONSTANTS.envTrafficOrbitYaw

    self.defaultRotation = vec3(yaw, pitch, 0)
    if not self.camRot then
        self.camRot = vec3(self.defaultRotation)
    end

    self.mouseSensitivity = settings.envTrafficOrbitMouseSensitivity
    self.zoomSensitivity = settings.envTrafficOrbitZoomSensitivity

    -- Follow / composition

    self.autocenterStrength = settings.envTrafficOrbitAutocenterStrength

    self.vehicleYawFollow = settings.envTrafficOrbitVehicleYawFollow
    self.vehiclePitchFollow = settings.envTrafficOrbitVehiclePitchFollow
    self.sideOffset = settings.envTrafficOrbitSideOffset
    self.targetSideOffsetFactor = settings.envTrafficOrbitTargetSideOffsetFactor
    self.focusForwardOffset = settings.envTrafficOrbitFocusForwardOffset
    self.focusHeightOffset = settings.envTrafficOrbitFocusHeightOffset

    self.motionFollowEnabled = settings.envTrafficOrbitMotionFollowEnabled == 1

    -- Speed-based camera shake
    self.speedShakeStrength = settings.envTrafficOrbitSpeedShakeStrength
end

return M

