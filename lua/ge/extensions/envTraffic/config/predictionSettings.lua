-- User-owned EnvTraffic tuning saved in BeamNG's profile settings directory.
-- Store only the settings EnvTraffic currently owns here. JSON schema can grow.
local M={}
local storage=require('envTraffic/config/storage')
local PATH='/settings/envtraffic/envtraffic_settings.json'
local defaults={atlasPredictionMs=60,atlasPredictionMaxDistanceM=0.0549999997,atlasGhostShellEnabled=false,atlasGhostShellMarginM=0,atlasGhostShellHeightChangeM=1,atlasGhostShellVerticalOffsetM=0,atlasGhostShellGrowthScale=0.289000005,atlasGhostStretchCurve=0.109999999,atlasVisualAlignmentEnabled=false,atlasSaSweepEnabled=true,atlasSaSweepScale=2.19099998,atlasSaSweepCurve=0.419999987,atlasSaSweepSquish=0.170000002,pairPredictionEnabled=true}
local lastError=nil

local function valid(value)
  local n=tonumber(value)
  if not n or n~=n or n==math.huge or n==-math.huge or n<0 then return nil end
  return n
end

local function signedFinite(value)
  local n=tonumber(value)
  if not n or n~=n or n==math.huge or n==-math.huge then return nil end
  return n
end

function M.path() return PATH end
function M.lastError() return lastError end
function M.save(ms,distance,ghost,margin,heightChange,verticalOffset,growthScale,visualAlignment,saSweepEnabled,saSweepScale,stretchCurve,saSweepCurve,saSweepSquish,pairPredictionEnabled)
  local data={version=1,atlasPredictionMs=valid(ms) or defaults.atlasPredictionMs,
    atlasPredictionMaxDistanceM=valid(distance) or defaults.atlasPredictionMaxDistanceM,
    atlasGhostShellEnabled=ghost==true,
    atlasGhostShellMarginM=valid(margin) or defaults.atlasGhostShellMarginM,
    atlasGhostShellHeightChangeM=signedFinite(heightChange) or defaults.atlasGhostShellHeightChangeM,
    atlasGhostShellVerticalOffsetM=signedFinite(verticalOffset) or defaults.atlasGhostShellVerticalOffsetM,
    atlasGhostShellGrowthScale=valid(growthScale) or defaults.atlasGhostShellGrowthScale,
    atlasGhostStretchCurve=math.min(3,valid(stretchCurve) or defaults.atlasGhostStretchCurve),
    atlasVisualAlignmentEnabled=visualAlignment==true,
    atlasSaSweepEnabled=saSweepEnabled~=false,
    atlasSaSweepScale=valid(saSweepScale) or defaults.atlasSaSweepScale,
    atlasSaSweepCurve=math.min(3,valid(saSweepCurve) or defaults.atlasSaSweepCurve),
    atlasSaSweepSquish=math.min(1,valid(saSweepSquish) or defaults.atlasSaSweepSquish),
    pairPredictionEnabled=pairPredictionEnabled~=false}
  local ok,result=pcall(jsonWriteFile,storage.setting('envtraffic_settings.json'),data,true)
  if not ok or result==false then
    lastError=ok and 'jsonWriteFile returned false' or tostring(result)
    return false,lastError
  end
  lastError=nil
  return true
end

function M.load()
  local data
  local ok,result=pcall(storage.readSetting,'envtraffic_settings.json','envtraffic_settings.json')
  if ok and type(result)=='table' then data=result end
  local ms=data and valid(data.atlasPredictionMs) or defaults.atlasPredictionMs
  local distance=data and valid(data.atlasPredictionMaxDistanceM) or defaults.atlasPredictionMaxDistanceM
  local ghost=defaults.atlasGhostShellEnabled
  if data and type(data.atlasGhostShellEnabled)=='boolean' then ghost=data.atlasGhostShellEnabled end
  local margin=data and valid(data.atlasGhostShellMarginM) or defaults.atlasGhostShellMarginM
  local heightChange=data and signedFinite(data.atlasGhostShellHeightChangeM) or defaults.atlasGhostShellHeightChangeM
  local verticalOffset=data and signedFinite(data.atlasGhostShellVerticalOffsetM) or defaults.atlasGhostShellVerticalOffsetM
  -- One-time migration: V301's m per m/s rate -> body lengths per 10 m/s,
  -- based on an approximate 4.5m historical vehicle. New setting wins.
  local priorRate=data and valid(data.atlasGhostShellSpeedExtensionRate)
  local growth=data and valid(data.atlasGhostShellGrowthScale) or
    (priorRate and priorRate*(10/4.5)) or defaults.atlasGhostShellGrowthScale
  local stretchCurve=math.min(3,data and valid(data.atlasGhostStretchCurve) or defaults.atlasGhostStretchCurve)
  local visualAlignment=defaults.atlasVisualAlignmentEnabled
  if data and type(data.atlasVisualAlignmentEnabled)=='boolean' then visualAlignment=data.atlasVisualAlignmentEnabled end
  local saSweepEnabled=not data or data.atlasSaSweepEnabled~=false
  local saSweepScale=data and valid(data.atlasSaSweepScale) or defaults.atlasSaSweepScale
  local saSweepCurve=math.min(3,data and valid(data.atlasSaSweepCurve) or defaults.atlasSaSweepCurve)
  local saSweepSquish=math.min(1,data and valid(data.atlasSaSweepSquish) or defaults.atlasSaSweepSquish)
  local pairPredictionEnabled=not data or data.pairPredictionEnabled~=false
  return {atlasPredictionMs=ms,atlasPredictionMaxDistanceM=distance,
    atlasGhostShellEnabled=ghost,atlasGhostShellMarginM=margin,
    atlasGhostShellHeightChangeM=heightChange,atlasGhostShellVerticalOffsetM=verticalOffset,
    atlasGhostShellGrowthScale=growth,atlasGhostStretchCurve=stretchCurve,atlasVisualAlignmentEnabled=visualAlignment,
    atlasSaSweepEnabled=saSweepEnabled,atlasSaSweepScale=saSweepScale,atlasSaSweepCurve=saSweepCurve,
    atlasSaSweepSquish=saSweepSquish,pairPredictionEnabled=pairPredictionEnabled}
end
return M
