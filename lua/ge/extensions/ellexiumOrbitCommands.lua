-- Public GE Lua API for Ellexium Orbit settings, presets and capabilities.
-- The camera mode remains a constructor; this extension owns the console/UI namespace.
local M = {}
local commands = require('ellexiumOrbitModules/commands')

M.refreshSettings = commands.refreshSettings
M.setSetting = commands.setSetting
M.listPresets = commands.listPresets
M.loadPreset = commands.loadPreset
M.savePreset = commands.savePreset
M.deletePreset = commands.deletePreset
M.applyResolvedSettings = commands.applyResolvedSettings
M.describeSetting = commands.describeSetting
M.getSettingDescriptions = commands.getSettingDescriptions
M.getSettingValue = commands.getSettingValue
M.getSettingValues = commands.getSettingValues
M.getSettingDefinition = commands.getSettingDefinition
M.getSettingDefinitions = commands.getSettingDefinitions
M.getSettingMetadata = commands.getSettingMetadata
M.getSettingMetadataAll = commands.getSettingMetadataAll
M.getSettingTitle = commands.getSettingTitle
M.getSettingTitles = commands.getSettingTitles
M.getSettingCategory = commands.getSettingCategory
M.getSettingCategories = commands.getSettingCategories
M.getSettingType = commands.getSettingType
M.getSettingTypes = commands.getSettingTypes
M.getSettingRange = commands.getSettingRange
M.getSettingRanges = commands.getSettingRanges
M.getSettingTags = commands.getSettingTags
M.getSettingTagsAll = commands.getSettingTagsAll
M.showSettingInfo = commands.showSettingInfo
M.supportsEnvTraffic = commands.supportsEnvTraffic

return M
