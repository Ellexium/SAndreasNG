-- ELLEXIUM ORBIT SETTINGS MODULE
-- JSON-backed settings defaults, reads, writes, and typed accessors.
--
-- Main camera usage:
--   local orbitSettings = require('ellexiumOrbitModules/settings')
--   orbitSettings.ensureLoaded(self)
--   self.fov = orbitSettings.getNumber(self, 'ellexiumOrbitFov')
--   orbitSettings.setValue('ellexiumOrbitFov', 70)

local M = {}
local CONSTANTS = require('ellexiumOrbitModules/constants')
M.DISTANCE_MIN = 4.0

local util = require('ellexiumOrbitModules/util')
local safeNumber = util.safeNumber
local safeBool = util.safeBool

local SETTINGS_FILE = 'settings/ellexium/ellexiumOrbitCameraSettings.json'


local SETTING_DEFINITIONS = {
    -- ============================================================
    -- FOV
    -- ============================================================

    ellexiumOrbitFov = {
      default = 65,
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


    ellexiumOrbitDynamicFovMaxAdd = {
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


    ellexiumOrbitDynamicFovDollyZoomFeel = {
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



    ellexiumOrbitRollNudgeEnabled = {
      default = true,
      description = [[Small human-stabilized camera roll.
Base roll lightly follows vehicle roll, while sudden rally roll spikes
briefly kick the camera and then settle back.]],
      title = [[Roll Nudge Enabled]],
      category = [[Framing]],
      settingType = 'switch',
      tags = { 'roll', 'nudge', 'enabled', 'tuning' }
    },
    ellexiumOrbitRollNudgeStrength = {
      default = 1,
      description = [[Overall multiplier. 0 disables motion without disabling the module.]],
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
    -- Aero Feel / speed lift
    -- ============================================================

    ellexiumOrbitSpeedLiftMaxAdd = {
      default = 0.55,
      description = [[Maximum vertical lift in meters at full speed.
Try 0.08, 0.15, 0.25, 0.55.
Very high numbers creates a top-down view]],
      title = [[Max Camera Lift Seed Add]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'lift', 'max', 'add', 'fov', 'shake', 'topdown', 'top-down', 'pitch' }
    },

    ellexiumOrbitSpeedLiftMaxSpeed = {
      default = 33.33,
      description = [[Speed where lift reaches full strength, in m/s.
33.33 m/s = about 120 km/h.]],
      title = [[Speed Lift Max Speed]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'lift', 'max', 'fov', 'shake' }
    },


    ellexiumOrbitSpeedFocusHeightAdd = {
      default = 0,
      description = [[Speed-based add for the vertical focus/aim point.
This acts like Focus Height Offset, but it fades in with speed.
Positive = aim higher as speed increases. Negative = aim lower as speed increases.]],
      title = [[Speed Focus Height Add]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = -4,
        max = 4,
        step = 0.05
      },
      tags = { 'speed', 'focus', 'height', 'add', 'aim', 'composition', 'framing' }
    },

    ellexiumOrbitSpeedFocusHeightMaxSpeed = {
      default = 33.33,
      description = [[Speed where the speed-based focus height add reaches full strength, in m/s.
33.33 m/s = about 120 km/h.]],
      title = [[Speed Focus Height Max Speed]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 1,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'focus', 'height', 'max', 'speed', 'aim', 'composition' }
    },


    ellexiumOrbitDistance = {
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




    ellexiumOrbitPitch = {
      default = -12,
      description = [[Default camera pitch.
Negative looks down from above.]],
      title = [[Pitch]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = -85,
        max = 85,
        step = 1
      },
      tags = { 'pitch', 'camera', 'view' }
    },


    ellexiumOrbitMouseSensitivity = {
      default = 0.5,
      description = [[Mouse/controller orbit sensitivity.]],
      title = [[Mouse Sensitivity]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 0.1,
        max = 2,
        step = 0.01
      },
      tags = { 'mouse', 'sensitivity', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },

    ellexiumOrbitZoomSensitivity = {
      default = 13.14,
      description = [[Zoom input sensitivity.]],
      title = [[Zoom Sensitivity]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 1
      },
      tags = { 'zoom', 'sensitivity', 'camera', 'view', 'distance' }
    },


    ellexiumOrbitMotionFollowEnabled = {
      default = true,
      description = [[Allows the car to fully spin under the camera during 360 turns and drifts]],
      title = [[Allow 360 Turns]],
      category = [[Auto-Centering]],
      settingType = 'switch',
      tags = { 'motion', 'follow', 'enabled', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitMotionFollowMinYawFollowMultiplier = {
      default = 0.08,
      description = [[Lowest yaw-follow multiplier during heavy lateral/spin movement.
Lower = lets the car rotate under the camera more.
0.05 very free, 0.12 safer, 0.25 more chase-like.]],
      title = [[Motion Follow Min Yaw Follow Multiplier]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 2,
        step = 0.01
      },
      tags = { 'motion', 'follow', 'min', 'yaw', 'multiplier', 'auto centering', 'motion follow', 'reverse' }
    },

    ellexiumOrbitAutocenterStrength = {
      default = 0.5,
      description = [[Autocenter master strength. turn this all the way up and turn 360 spin cam off to have chase camera
1 = normal autocenter.
0 = no automatic yaw recentering at all, except manual reset easing.
Try 0.0, 0.25, 0.50, 0.75, 1.0.]],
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

    ellexiumOrbitLowSpeedAutocenterEnabled = {
      default = true,
      description = [[Low-speed autocenter reduction.
This makes the camera less eager to pull itself behind the car while creeping,
parking, reversing slowly, setting up J-turns, or rotating at low speed.]],
      title = [[Low Speed Autocenter Enabled]],
      category = [[Auto-Centering]],
      settingType = 'switch',
      tags = { 'low', 'speed', 'autocenter', 'enabled', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitLowSpeedAutocenterStartSpeed = {
      default = 0,
      description = [[At or below this 2D speed, autocenter uses the minimum multiplier.]],
      title = [[Low Speed Autocenter Start Speed]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'low', 'speed', 'autocenter', 'start', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitLowSpeedAutocenterFullSpeed = {
      default = 2.25,
      description = [[At or above this 2D speed, autocenter is back to full strength.]],
      title = [[Low Speed Autocenter Full Speed]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'low', 'speed', 'autocenter', 'full', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitLowSpeedAutocenterMinMultiplier = {
      default = 0.18,
      description = [[Lowest autocenter multiplier at low speed.
0 = totally free camera at very low speed.
0.15 = still gently recenters.
0.35 = noticeable but soft.]],
      title = [[Low Speed Autocenter Min Multiplier]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 2,
        step = 0.01
      },
      tags = { 'low', 'speed', 'autocenter', 'min', 'multiplier', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitLowSpeedAutocenterCurve = {
      default = 0.65,
      description = [[Curve for the low-speed fade.
Higher = stays loose longer, then ramps in later.]],
      title = [[Low Speed Autocenter Curve]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'low', 'speed', 'autocenter', 'curve', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitVehicleYawFollow = {
      default = 4,
      description = [[Vehicle direction follow intensity.
Lower = looser / more free orbit.
Higher = follows vehicle yaw faster.
Try 0.8, 1.5, 2.5, 5.0.]],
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

    ellexiumOrbitManualResetForwardSmoothing = {
      default = 9,
      description = [[Manual reset easing for the automatic yaw-follow basis.
This covers the case where camRot is already default, but the visible camera
was auto-moved sideways by vehicle turning/drift/yaw follow.
Higher = faster return, lower = heavier/manual-like return.]],
      title = [[Manual Reset Forward Smoothing]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 50,
        step = 0.1
      },
      tags = { 'manual', 'reset', 'forward', 'smoothing', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitVehiclePitchFollow = {
      default = 1.35,
      description = [[Vehicle pitch follow intensity multiplier.
Helps the camera account for hills without fully rolling/pitching with the car.
0 = old horizon-locked behavior.
1 = follows the vehicle pitch contribution normally.
Values above 1 exaggerate pitch follow for stronger hill/crest response.
Try 0.35, 0.70, 1.00, 1.35, 2.00.]],
      title = [[Vehicle Pitch Follow]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 0,
        max = 4,
        step = 0.05
      },
      tags = { 'vehicle', 'pitch', 'follow', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },






    ellexiumOrbitSideOffset = {
      default = -0.45,
      description = [[GTA-style shoulder offset.
Negative = camera/target shifted left.
Positive = shifted right.
0 = no constant/base shoulder offset.
Start subtle: -0.25 to -0.45.]],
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

    ellexiumOrbitTargetSideOffsetFactor = {
      default = 0.45,
      description = [[How much of the side offset affects the look target.
0 = camera shifts left/right but still looks at vehicle center.
1 = camera and target both shift left/right together.
GTA-ish usually feels good around 0.35 to 0.65.]],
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

    ellexiumOrbitFocusForwardOffset = {
      default = 0.35,
      description = [[Moves the camera focus point forward from the raw OOBB/ref-node center.
This helps it feel less tied to the rear of the vehicle during turns.
Positive = toward front of vehicle.
Try 0.25, 0.45, 0.65, 0.85.]],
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

    ellexiumOrbitFocusHeightOffset = {
      default = 0.08,
      description = [[Optional vertical aim lift.
Positive = aim slightly higher.
Try 0.0, 0.1, 0.2.]],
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



    ellexiumOrbitLowSpeedAutomaticRotationFloorSpeed = {
      default = 0,
      description = [[5 km/h = 1.3889 m/s.
At or below this speed, automatic yaw/target rotation reaches the floor.]],
      title = [[Low Speed Automatic Rotation Floor Speed]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'low', 'speed', 'automatic', 'rotation', 'floor', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },

    ellexiumOrbitLowSpeedAutomaticRotationClearSpeed = {
      default = 0,
      description = [[At or above this speed, automatic rotation is fully restored.
Keep this above the floor speed so it eases back in instead of popping.]],
      title = [[Low Speed Automatic Rotation Clear Speed]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'low', 'speed', 'automatic', 'rotation', 'clear', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },


    ellexiumOrbitLowSpeedAutomaticRotationCurve = {
      default = 1,
      description = [[Higher = stays near the floor longer, then smoothly ramps in near clear speed.]],
      title = [[Low Speed Automatic Rotation Curve]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'low', 'speed', 'automatic', 'rotation', 'curve', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },


    ellexiumOrbitTargetAuthorityEnabled = {
      default = true,
      description = [[New target-level authority layer.
This changes what autocenter chases instead of only reducing follow strength.]],
      title = [[Target Authority Enabled]],
      category = [[Auto-Centering]],
      settingType = 'switch',
      tags = { 'target', 'authority', 'enabled', 'auto centering', 'motion follow', 'yaw', 'reverse' }
    },









    ellexiumOrbitAutocenterYawFollowMultiplierSmoothing = {
      default = 5,
      description = [[Smooths sudden changes in motion yaw follow authority, especially handbrake/slow transitions.
Higher = snappier. Lower = softer.]],
      title = [[Autocenter Yaw Follow Multiplier Smoothing]],
      category = [[Auto-Centering]],
      settingType = 'number',
      range = {
        min = 0,
        max = 50,
        step = 0.1
      },
      tags = { 'autocenter', 'yaw', 'follow', 'multiplier', 'smoothing', 'auto centering', 'motion follow', 'reverse' }
    },

























    -- ============================================================
    -- Speed-based camera shake
    -- ============================================================

    ellexiumOrbitSpeedShakeCurvePower = {
      default = 4.45,
      description = [[1.0 = straight / linear
2.0 = current parabolic curve
3.0 = more high-speed biased
4.0+ = barely shakes until very high speed]],
      title = [[Speed Shake Curve Power]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'shake', 'curve', 'power', 'fov', 'lift' }
    },

    ellexiumOrbitSpeedShakeStrength = {
      default = 0.014,
      description = [[Turn down to 0 to turn it off.
Try 0.02, 0.035, 0.05.]],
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

    ellexiumOrbitSpeedShakeStartSpeed = {
      default = 16,
      description = [[Speed where handheld shake begins, in m/s.
5 m/s is about 11 mph / 18 km/h.]],
      title = [[Speed Shake Start Speed]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'shake', 'start', 'fov', 'lift' }
    },

    ellexiumOrbitSpeedShakeMaxSpeed = {
      default = 55,
      description = [[Speed where sway reaches full strength, in m/s.
40 m/s is about 89 mph / 144 km/h.]],
      title = [[Speed Shake Max Speed]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'shake', 'max', 'fov', 'lift' }
    },

    ellexiumOrbitSpeedShakeFrequency = {
      default = 5.2,
      description = [[Low frequency = heavy camera operator movement.
Try 0.8, 1.2, 1.6, 2.2.]],
      title = [[Speed Shake Frequency]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 100,
        step = 0.5
      },
      tags = { 'speed', 'shake', 'frequency', 'fov', 'lift' }
    },

    ellexiumOrbitSpeedShakeSmoothing = {
      default = 13,
      description = [[How quickly the handheld offset catches up.
Lower = heavier/slower. Higher = tighter.
Try 2.0, 3.0, 4.5.]],
      title = [[Speed Shake Smoothing]],
      category = [[Speed Effects]],
      settingType = 'number',
      range = {
        min = 0,
        max = 20,
        step = 0.1
      },
      tags = { 'speed', 'shake', 'smoothing', 'fov', 'lift' }
    },

    ellexiumOrbitRotationSmoothing = {
      default = true,
      description = [[Smooth mouse/controller orbit rotation.]],
      title = [[Rotation Smoothing]],
      category = [[View Adjustment]],
      settingType = 'switch',
      tags = { 'rotation', 'smoothing', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },

    ellexiumOrbitRotationSmoothingSpeed = {
      default = 24,
      description = [[How quickly mouse/controller orbit rotation catches up.
Higher = snappier, lower = floatier.
Try 4, 6, 8, 12, 18, 24.]],
      title = [[Rotation Smoothing Speed]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 0,
        max = 24,
        step = 0.1
      },
      tags = { 'rotation', 'smoothing', 'speed', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },

    ellexiumOrbitPositionSmoothing = {
      default = false,
      description = [[Smooth final camera position after rotation/target movement.]],
      title = [[Position Smoothing]],
      category = [[View Adjustment]],
      settingType = 'switch',
      tags = { 'position', 'smoothing', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },

    ellexiumOrbitPositionSmoothingSpeed = {
      default = 18,
      description = [[How quickly the camera position catches up after rotation/target movement.
Higher = tighter, lower = more delayed/eased.
Try 6, 10, 12, 18.]],
      title = [[Position Smoothing Speed]],
      category = [[View Adjustment]],
      settingType = 'number',
      range = {
        min = 0,
        max = 20,
        step = 0.1
      },
      tags = { 'position', 'smoothing', 'speed', 'camera', 'view', 'zoom', 'fov', 'distance' }
    },


}

local DEFAULTS = {}
local DESCRIPTIONS = {}
local TITLES = {}
local CATEGORIES = {}
local SETTING_TYPES = {}
local RANGES = {}
local TAGS = {}

for key, definition in pairs(SETTING_DEFINITIONS) do
  if type(definition) == 'table' then
    DEFAULTS[key] = definition.default

    if definition.description ~= nil then
      DESCRIPTIONS[key] = definition.description
    end

    if definition.title ~= nil then
      TITLES[key] = definition.title
    end

    if definition.category ~= nil then
      CATEGORIES[key] = definition.category
    end

    if definition.settingType ~= nil then
      SETTING_TYPES[key] = definition.settingType
    end

    if definition.range ~= nil then
      RANGES[key] = definition.range
    end

    if definition.tags ~= nil then
      TAGS[key] = definition.tags
    end
  end
end

M.FILE = SETTINGS_FILE
M.DEFAULTS = DEFAULTS
M.DESCRIPTIONS = DESCRIPTIONS
M.TITLES = TITLES
M.CATEGORIES = CATEGORIES
M.SETTING_TYPES = SETTING_TYPES
M.RANGES = RANGES
M.TAGS = TAGS
M.SETTING_DEFINITIONS = SETTING_DEFINITIONS

local function shallowCopyTable(src)
  local out = {}

  for k, v in pairs(src or {}) do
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
  log('E', 'ellexiumOrbitSettings',
    'Settings persistence failed [' .. stage .. '] at ' .. SETTINGS_FILE .. ': ' .. tostring(detail))
  return false
end

local function settingsWriteFailure(stage, detail)
  log('E', 'ellexiumOrbitSettings',
    'Settings persistence failed [' .. stage .. '] at ' .. SETTINGS_FILE .. ': ' .. tostring(detail))
  return false
end

local function settingsWriteFailure(stage, detail)
  log('E', 'ellexiumOrbitSettings',
    'Settings persistence failed [' .. stage .. '] at ' .. SETTINGS_FILE .. ': ' .. tostring(detail))
  return false
end

local function settingsWriteFailure(stage, detail)
  log('E', 'ellexiumOrbitSettings',
    'Settings persistence failed [' .. stage .. '] at ' .. SETTINGS_FILE .. ': ' .. tostring(detail))
  return false
end

local function settingsWriteFailure(stage, detail)
  log('E', 'ellexiumOrbitSettings',
    'Settings persistence failed [' .. stage .. '] at ' .. SETTINGS_FILE .. ': ' .. tostring(detail))
  return false
end

function M.writeFile(settingsTable)
  if type(settingsTable) ~= 'table' then
    return settingsWriteFailure('input', 'expected settings table')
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

function M.readFile()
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


local function ensureDefaultsPresent(loaded)
  if type(loaded) ~= 'table' then
    return shallowCopyTable(DEFAULTS), true
  end

  local normalized = {}
  local needsWrite = false
  for key, value in pairs(DEFAULTS) do
    if loaded[key] == nil then
      normalized[key] = value
      needsWrite = true
    else
      normalized[key] = loaded[key]
    end
  end
  for key in pairs(loaded) do
    if DEFAULTS[key] == nil then
      needsWrite = true
      break
    end
  end
  return normalized, needsWrite
end

function M.ensureLoaded(self)
  if self and self._ellexiumSettingsLoaded == true and type(self._ellexiumSettings) == 'table' then
    return self._ellexiumSettings
  end


  local loaded, needsWrite = ensureDefaultsPresent(M.readFile())

  if needsWrite then
    M.writeFile(loaded)
  end

  if self then
    self._ellexiumSettings = loaded
    self._ellexiumSettingsLoaded = true
  end

  return loaded
end

function M.forceReload(self)
  if self then
    self._ellexiumSettingsLoaded = false
  end

  return M.ensureLoaded(self)
end

function M.get(self, key, fallback)
  local settingsTable = M.ensureLoaded(self)

  if type(settingsTable) == 'table' and settingsTable[key] ~= nil then
    return settingsTable[key]
  end

  -- Fallback to BeamNG settings if present, then Lua fallback.
  local ok, value = pcall(function()
    if settings and settings.getValue then
      return settings.getValue(key)
    end

    return nil
  end)

  if ok and value ~= nil then
    return value
  end

  return fallback
end

function M.getDefault(key, fallback)
  if DEFAULTS[key] ~= nil then
    return DEFAULTS[key]
  end

  return fallback
end

function M.getNumber(self, key, fallback)
  local defaultValue = M.getDefault(key, fallback)
  return safeNumber(M.get(self, key, defaultValue), defaultValue)
end

function M.getBool(self, key, fallback)
  local defaultValue = M.getDefault(key, fallback)
  return safeBool(M.get(self, key, defaultValue), defaultValue)
end

function M.setValue(key, value)
  if DEFAULTS[key] == nil then
    log('W', 'ellexiumOrbit', 'Refusing unknown setting key: ' .. tostring(key))
    return false
  end

  local loaded, needsWrite = ensureDefaultsPresent(M.readFile())

  loaded[key] = value
  needsWrite = true

  if needsWrite then
    local ok = M.writeFile(loaded)

    if ok ~= true then
      log('W', 'ellexiumOrbit', 'Failed to write setting: ' .. tostring(key))
      return false
    end
  end

  return true
end

function M.shallowCopyDefaults()
  return shallowCopyTable(DEFAULTS)
end

function M.getDescription(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if DESCRIPTIONS[key] ~= nil then
    return DESCRIPTIONS[key]
  end

  return fallback
end

function M.shallowCopyDescriptions()
  return shallowCopyTable(DESCRIPTIONS)
end

function M.getTitle(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if TITLES[key] ~= nil then
    return TITLES[key]
  end

  return fallback
end

function M.shallowCopyTitles()
  return shallowCopyTable(TITLES)
end

function M.getCategory(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if CATEGORIES[key] ~= nil then
    return CATEGORIES[key]
  end

  return fallback
end

function M.shallowCopyCategories()
  return shallowCopyTable(CATEGORIES)
end

function M.getSettingType(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if SETTING_TYPES[key] ~= nil then
    return SETTING_TYPES[key]
  end

  return fallback
end

function M.shallowCopySettingTypes()
  return shallowCopyTable(SETTING_TYPES)
end

function M.getRange(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if RANGES[key] ~= nil then
    return deepCopyTable(RANGES[key])
  end

  return fallback
end

function M.shallowCopyRanges()
  return deepCopyTable(RANGES)
end

function M.getTags(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if TAGS[key] ~= nil then
    return deepCopyTable(TAGS[key])
  end

  return fallback
end

function M.shallowCopyTags()
  return deepCopyTable(TAGS)
end

function M.getMetadata(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  local definition = SETTING_DEFINITIONS[key]

  if type(definition) ~= 'table' then
    return fallback
  end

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

  for key, _ in pairs(SETTING_DEFINITIONS or {}) do
    out[key] = M.getMetadata(key, {})
  end

  return out
end

function M.shallowCopyDefinitions()
  return deepCopyTable(SETTING_DEFINITIONS)
end

function M.getDefinition(key, fallback)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  if SETTING_DEFINITIONS[key] ~= nil then
    return SETTING_DEFINITIONS[key]
  end

  return fallback
end

function M.getValue(key, fallback, self)
  key = tostring(key or '')

  if key == '' then
    return fallback
  end

  local defaultValue = M.getDefault(key, fallback)
  return M.get(self, key, defaultValue)
end

function M.shallowCopyValues(self)
  local loaded = M.ensureLoaded(self)
  local out = {}

  for key, defaultValue in pairs(DEFAULTS or {}) do
    if type(loaded) == 'table' and loaded[key] ~= nil then
      out[key] = loaded[key]
    else
      out[key] = defaultValue
    end
  end

  return out
end

function M.applyToCamera(self, ctx)
    ctx = ctx or {}

    if ctx.ensureAirspeedBridgeLoaded then
        ctx.ensureAirspeedBridgeLoaded(self)
    end

    if ctx.ensureAttachmentBridgeLoaded then
        ctx.ensureAttachmentBridgeLoaded(self)
    end

    -- Force the JSON-backed settings layer to re-read the file.
    M.forceReload(self)

    local getNumber = M.getNumber
    local getBool = M.getBool

    -- FOV
    self.fov = getNumber(self, 'ellexiumOrbitFov')
    self.dynamicFovEnabled = CONSTANTS.ellexiumOrbitDynamicFovEnabled
    self.dynamicFovMaxAdd = getNumber(self, 'ellexiumOrbitDynamicFovMaxAdd')
    self.dynamicFovMaxSpeed = CONSTANTS.ellexiumOrbitDynamicFovMaxSpeed
    self.dynamicFovDollyZoomFeel = getNumber(self, 'ellexiumOrbitDynamicFovDollyZoomFeel')
    self.dynamicFovSmoothing = CONSTANTS.ellexiumOrbitDynamicFovSmoothing
    self.visualSpeedRiseSmoothing = CONSTANTS.ellexiumOrbitVisualSpeedRiseSmoothing
    self.visualSpeedFallSmoothing = CONSTANTS.ellexiumOrbitVisualSpeedFallSmoothing

    -- Roll Nudge
    self.rollNudgeEnabled = getBool(self, 'ellexiumOrbitRollNudgeEnabled')
    self.rollNudgeStrength = getNumber(self, 'ellexiumOrbitRollNudgeStrength')
    self.rollNudgeDirection = CONSTANTS.ellexiumOrbitRollNudgeDirection
    self.rollNudgeViewDirectionAware = CONSTANTS.ellexiumOrbitRollNudgeViewDirectionAware
    self.rollNudgeViewDirectionSmoothing = CONSTANTS.ellexiumOrbitRollNudgeViewDirectionSmoothing
    self.rollNudgeViewDirectionDeadzone = CONSTANTS.ellexiumOrbitRollNudgeViewDirectionDeadzone
    self.rollNudgeBaseStrength = CONSTANTS.ellexiumOrbitRollNudgeBaseStrength
    self.rollNudgeBaseMaxAngle = CONSTANTS.ellexiumOrbitRollNudgeBaseMaxAngle
    self.rollNudgeBaseSmoothing = CONSTANTS.ellexiumOrbitRollNudgeBaseSmoothing
    self.rollNudgeDeadzoneAngle = CONSTANTS.ellexiumOrbitRollNudgeDeadzoneAngle
    self.rollNudgeMaxTotalAngle = CONSTANTS.ellexiumOrbitRollNudgeMaxTotalAngle

    -- Aero Feel / speed lift
    self.speedLiftMaxAdd = getNumber(self, 'ellexiumOrbitSpeedLiftMaxAdd')
    self.speedLiftMaxSpeed = getNumber(self, 'ellexiumOrbitSpeedLiftMaxSpeed')
    self.speedLiftSmoothing = CONSTANTS.ellexiumOrbitSpeedLiftSmoothing
    self.speedFocusHeightAdd = getNumber(self, 'ellexiumOrbitSpeedFocusHeightAdd')
    self.speedFocusHeightMaxSpeed = getNumber(self, 'ellexiumOrbitSpeedFocusHeightMaxSpeed')
    self.speedFocusHeightSmoothing = CONSTANTS.ellexiumOrbitSpeedFocusHeightSmoothing


    -- Distance
    self.defaultDistance = getNumber(self, 'ellexiumOrbitDistance')
    self.camDist = self.camDist or self.defaultDistance
    self.camMinDist = M.DISTANCE_MIN

    -- Size-aware distance guard
    self.sizeAwareEnabled = CONSTANTS.ellexiumOrbitSizeAwareEnabled
    self.sizeAwareMinDistanceMultiplier = CONSTANTS.ellexiumOrbitSizeAwareMinDistanceMultiplier
    self.sizeAwareDefaultDistanceMultiplier = CONSTANTS.ellexiumOrbitSizeAwareDefaultDistanceMultiplier
    self.sizeAwareTrainClearanceDistance = CONSTANTS.ellexiumOrbitSizeAwareTrainClearanceDistance
    self.sizeAwareTrainMinClearanceDistance = CONSTANTS.ellexiumOrbitSizeAwareTrainMinClearanceDistance
    self.sizeAwareHeightAimFactor = CONSTANTS.ellexiumOrbitSizeAwareHeightAimFactor
    self.sizeAwareHeightAimMax = CONSTANTS.ellexiumOrbitSizeAwareHeightAimMax

    self.sizeAwareRearBasedEnabled = CONSTANTS.ellexiumOrbitSizeAwareRearBasedEnabled
    self.sizeAwareRearReferenceDistance = CONSTANTS.ellexiumOrbitSizeAwareRearReferenceDistance
    self.sizeAwareRearDistanceMultiplier = CONSTANTS.ellexiumOrbitSizeAwareRearDistanceMultiplier
    self.sizeAwareRearTopFactor = CONSTANTS.ellexiumOrbitSizeAwareRearTopFactor
    self.sizeAwareRearTargetTopFactor = CONSTANTS.ellexiumOrbitSizeAwareRearTargetTopFactor
    self.sizeAwareRearHeightAimMax = CONSTANTS.ellexiumOrbitSizeAwareRearHeightAimMax


    -- Trailer distance behavior
    self.trailerFrontDistanceEnabled = CONSTANTS.ellexiumOrbitTrailerFrontDistanceEnabled
    self.trailerFrontDistanceStrength = CONSTANTS.ellexiumOrbitTrailerFrontDistanceStrength
    self.trailerFrontDistanceMaxReduction = CONSTANTS.ellexiumOrbitTrailerFrontDistanceMaxReduction
    self.trailerFrontDistanceLengthAwareEnabled = CONSTANTS.ellexiumOrbitTrailerFrontDistanceLengthAwareEnabled
    self.trailerFrontDistanceLengthReference = CONSTANTS.ellexiumOrbitTrailerFrontDistanceLengthReference
    self.trailerFrontDistanceLengthBoostMax = CONSTANTS.ellexiumOrbitTrailerFrontDistanceLengthBoostMax
    self.trailerFrontDistanceLengthBoostExponent = CONSTANTS.ellexiumOrbitTrailerFrontDistanceLengthBoostExponent
    self.trailerFrontDistanceLengthCapPerMeter = CONSTANTS.ellexiumOrbitTrailerFrontDistanceLengthCapPerMeter
    self.trailerFrontDistanceSmoothing = CONSTANTS.ellexiumOrbitTrailerFrontDistanceSmoothing


    self.trailerEnvelopeAimEnabled = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimEnabled
    self.trailerEnvelopeAimStrength = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimStrength
    self.trailerEnvelopeAimMaxSide = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimMaxSide
    self.trailerEnvelopeAimDeadzone = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimDeadzone
    self.trailerEnvelopeAimJackknifeStart = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimJackknifeStart
    self.trailerEnvelopeAimJackknifeFull = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimJackknifeFull
    self.trailerEnvelopeAimDeadzoneBlend = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimDeadzoneBlend
    self.trailerEnvelopeAimSpring = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimSpring
    self.trailerEnvelopeAimDamping = CONSTANTS.ellexiumOrbitTrailerEnvelopeAimDamping

    -- Notifications

    -- Default rotation / controls
    local pitch = getNumber(self, 'ellexiumOrbitPitch')
    local yaw = CONSTANTS.ellexiumOrbitYaw

    self.defaultRotation = vec3(yaw, pitch, 0)
    if not self.camRot then
        self.camRot = vec3(self.defaultRotation)
    end

    self.mouseSensitivity = getNumber(self, 'ellexiumOrbitMouseSensitivity')
    self.zoomSensitivity = getNumber(self, 'ellexiumOrbitZoomSensitivity')

    -- Follow / composition

    self.autocenterStrength = getNumber(self, 'ellexiumOrbitAutocenterStrength')
    self.autocenterSuppressDuringManualInput = CONSTANTS.ellexiumOrbitAutocenterSuppressDuringManualInput
    self.autocenterManualReleaseHoldTime = CONSTANTS.ellexiumOrbitAutocenterManualReleaseHoldTime
    self.autocenterManualReleaseSmoothing = CONSTANTS.ellexiumOrbitAutocenterManualReleaseSmoothing

    self.lowSpeedAutocenterEnabled = getBool(self, 'ellexiumOrbitLowSpeedAutocenterEnabled')
    self.lowSpeedAutocenterStartSpeed = getNumber(self, 'ellexiumOrbitLowSpeedAutocenterStartSpeed')
    self.lowSpeedAutocenterFullSpeed = getNumber(self, 'ellexiumOrbitLowSpeedAutocenterFullSpeed')
    self.lowSpeedAutocenterMinMultiplier = getNumber(self, 'ellexiumOrbitLowSpeedAutocenterMinMultiplier')
    self.lowSpeedAutocenterCurve = getNumber(self, 'ellexiumOrbitLowSpeedAutocenterCurve')

    self.vehicleYawFollow = getNumber(self, 'ellexiumOrbitVehicleYawFollow')
    self.vehicleYawFollowSpeedBasedEnabled = CONSTANTS.ellexiumOrbitVehicleYawFollowSpeedBasedEnabled
    self.vehicleYawFollowMinMultiplier = CONSTANTS.ellexiumOrbitVehicleYawFollowMinMultiplier
    self.vehicleYawFollowFullSpeed = CONSTANTS.ellexiumOrbitVehicleYawFollowFullSpeed
    self.vehicleYawFollowSpeedCurve = CONSTANTS.ellexiumOrbitVehicleYawFollowSpeedCurve
    self.manualResetForwardSmoothing = getNumber(self, 'ellexiumOrbitManualResetForwardSmoothing')
    self.vehiclePitchFollow = getNumber(self, 'ellexiumOrbitVehiclePitchFollow')
    self.vehiclePitchMaxZ = CONSTANTS.ellexiumOrbitVehiclePitchMaxZ
    self.reversePitchFlipStrength = CONSTANTS.ellexiumOrbitReversePitchFlipStrength
    self.reversePitchFlipStartSpeed = CONSTANTS.ellexiumOrbitReversePitchFlipStartSpeed
    self.reversePitchFlipFullSpeed = CONSTANTS.ellexiumOrbitReversePitchFlipFullSpeed
    self.reversePitchFlipSmoothing = CONSTANTS.ellexiumOrbitReversePitchFlipSmoothing
    self.sideOffset = getNumber(self, 'ellexiumOrbitSideOffset')
    self.targetSideOffsetFactor = getNumber(self, 'ellexiumOrbitTargetSideOffsetFactor')
    self.focusForwardOffset = getNumber(self, 'ellexiumOrbitFocusForwardOffset')
    self.focusHeightOffset = getNumber(self, 'ellexiumOrbitFocusHeightOffset')

    -- Low-speed automatic rotation cap
    self.lowSpeedAutomaticRotationCapEnabled = CONSTANTS.ellexiumOrbitLowSpeedAutomaticRotationCapEnabled
    self.lowSpeedAutomaticRotationFloorSpeed = getNumber(self, 'ellexiumOrbitLowSpeedAutomaticRotationFloorSpeed')
    self.lowSpeedAutomaticRotationClearSpeed = getNumber(self, 'ellexiumOrbitLowSpeedAutomaticRotationClearSpeed')
    self.lowSpeedAutomaticRotationMinMultiplier = CONSTANTS.ellexiumOrbitLowSpeedAutomaticRotationMinMultiplier
    self.lowSpeedAutomaticRotationCurve = getNumber(self, 'ellexiumOrbitLowSpeedAutomaticRotationCurve')


    -- Target authority
    self.targetAuthorityEnabled = getBool(self, 'ellexiumOrbitTargetAuthorityEnabled')
    self.targetAuthorityLowSpeedCameraBlendEnabled = CONSTANTS.ellexiumOrbitTargetAuthorityLowSpeedCameraBlendEnabled
    self.targetAuthorityLowSpeedCameraBlendFullSpeed = CONSTANTS.ellexiumOrbitTargetAuthorityLowSpeedCameraBlendFullSpeed
    self.targetAuthorityLowSpeedCameraBlendClearSpeed = CONSTANTS.ellexiumOrbitTargetAuthorityLowSpeedCameraBlendClearSpeed
    self.targetAuthorityLowSpeedCameraBlendCurve = CONSTANTS.ellexiumOrbitTargetAuthorityLowSpeedCameraBlendCurve
    self.targetAuthorityCameraBlendSmoothing = CONSTANTS.ellexiumOrbitTargetAuthorityCameraBlendSmoothing
    self.targetAuthorityParkCameraHoldSpeed = CONSTANTS.ellexiumOrbitTargetAuthorityParkCameraHoldSpeed
    self.targetAuthorityParkCameraHoldMinBlend = CONSTANTS.ellexiumOrbitTargetAuthorityParkCameraHoldMinBlend
    self.targetAuthorityLowSpeedMinMeaningfulBlend = CONSTANTS.ellexiumOrbitTargetAuthorityLowSpeedMinMeaningfulBlend
    self.autocenterYawFollowMultiplierSmoothing = getNumber(self, 'ellexiumOrbitAutocenterYawFollowMultiplierSmoothing')
    
    -- New motion follow autcentering system 

    self.motionFollowEnabled = M.getBool(camera, 'ellexiumOrbitMotionFollowEnabled')
    self.motionFollowMinSpeed = CONSTANTS.ellexiumOrbitMotionFollowMinSpeed

    self.motionFollowPhysicalReverseEnabled = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseEnabled
    self.motionFollowPhysicalReverseInMeters = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseInMeters
    self.motionFollowPhysicalReverseOutMeters = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseOutMeters
    self.motionFollowPhysicalReverseDeadMeters = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseDeadMeters
    self.motionFollowPhysicalReverseMaxTravelPerFrame = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseMaxTravelPerFrame
    self.motionFollowPhysicalReverseCurve = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseCurve
    self.motionFollowPhysicalReverseMinActiveProgress = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseMinActiveProgress
    self.motionFollowPhysicalReverseStopHoldSpeed = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseStopHoldSpeed
    self.motionFollowPhysicalReverseHoldYawWhenStopped = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseHoldYawWhenStopped
    self.motionFollowPhysicalReverseHoldTargetWhenStopped = CONSTANTS.ellexiumOrbitMotionFollowPhysicalReverseHoldTargetWhenStopped

    self.motionFollowManualSuppressEnabled = CONSTANTS.ellexiumOrbitMotionFollowManualSuppressEnabled
    self.motionFollowManualSuppressYawDeg = CONSTANTS.ellexiumOrbitMotionFollowManualSuppressYawDeg
    self.motionFollowManualSuppressActiveInput = CONSTANTS.ellexiumOrbitMotionFollowManualSuppressActiveInput
    self.motionFollowManualSuppressHoldTime = CONSTANTS.ellexiumOrbitMotionFollowManualSuppressHoldTime
    self.motionFollowManualSuppressAwayFromDefault = CONSTANTS.ellexiumOrbitMotionFollowManualSuppressAwayFromDefault

    self.motionFollowRiseSmoothing = CONSTANTS.ellexiumOrbitMotionFollowRiseSmoothing
    self.motionFollowFallSmoothing = CONSTANTS.ellexiumOrbitMotionFollowFallSmoothing

    self.motionFollowReverseStartRatio = CONSTANTS.ellexiumOrbitMotionFollowReverseStartRatio
    self.motionFollowReverseFullRatio = CONSTANTS.ellexiumOrbitMotionFollowReverseFullRatio
    self.motionFollowReverseBias = CONSTANTS.ellexiumOrbitMotionFollowReverseBias
    self.motionFollowReverseYawFollowMultiplier = CONSTANTS.ellexiumOrbitMotionFollowReverseYawFollowMultiplier

    self.motionFollowLateralStartRatio = CONSTANTS.ellexiumOrbitMotionFollowLateralStartRatio
    self.motionFollowLateralFullRatio = CONSTANTS.ellexiumOrbitMotionFollowLateralFullRatio

    self.motionFollowSlipStartAngle = CONSTANTS.ellexiumOrbitMotionFollowSlipStartAngle
    self.motionFollowSlipFullAngle = CONSTANTS.ellexiumOrbitMotionFollowSlipFullAngle
    self.motionFollowSlideMinSpeed = CONSTANTS.ellexiumOrbitMotionFollowSlideMinSpeed
    self.motionFollowSlideFullSpeed = CONSTANTS.ellexiumOrbitMotionFollowSlideFullSpeed
    self.motionFollowSlideSpeedCurve = CONSTANTS.ellexiumOrbitMotionFollowSlideSpeedCurve

    self.motionFollowVelocityBias = CONSTANTS.ellexiumOrbitMotionFollowVelocityBias

    self.motionFollowSpinMinSpeed = CONSTANTS.ellexiumOrbitMotionFollowSpinMinSpeed
    self.motionFollowSpinStartAngle = CONSTANTS.ellexiumOrbitMotionFollowSpinStartAngle
    self.motionFollowSpinFullAngle = CONSTANTS.ellexiumOrbitMotionFollowSpinFullAngle
    self.motionFollowSpinHoldStrength = CONSTANTS.ellexiumOrbitMotionFollowSpinHoldStrength

    self.motionFollowMinYawFollowMultiplier = M.getNumber(camera, 'ellexiumOrbitMotionFollowMinYawFollowMultiplier')

    self.motionFollowReverseFullLockThreshold = CONSTANTS.ellexiumOrbitMotionFollowReverseFullLockThreshold

    -- Speed-based camera shake
    self.speedShakeCurvePower = getNumber(self, 'ellexiumOrbitSpeedShakeCurvePower')
    self.speedShakeStrength = getNumber(self, 'ellexiumOrbitSpeedShakeStrength')
    self.speedShakeStartSpeed = getNumber(self, 'ellexiumOrbitSpeedShakeStartSpeed')
    self.speedShakeMaxSpeed = getNumber(self, 'ellexiumOrbitSpeedShakeMaxSpeed')
    self.speedShakeFrequency = getNumber(self, 'ellexiumOrbitSpeedShakeFrequency')
    self.speedShakeSmoothing = getNumber(self, 'ellexiumOrbitSpeedShakeSmoothing')

    -- Camera smoothing
    self.rotationSmoothing = getBool(self, 'ellexiumOrbitRotationSmoothing')
    self.rotationSmoothingSpeed = getNumber(self, 'ellexiumOrbitRotationSmoothingSpeed')
    self.positionSmoothing = getBool(self, 'ellexiumOrbitPositionSmoothing')
    self.positionSmoothingSpeed = getNumber(self, 'ellexiumOrbitPositionSmoothingSpeed')

end

return M

