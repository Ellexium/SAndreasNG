-- Persisted collision audio tuning, independent of the ImGui lifecycle.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='collision_audio.json'
local specs={
  enabled={'boolean',true},
  scrapeEnabled={'boolean',true},
  scrapeMetalOnTerrain={'boolean',true},
  scrapeSmokeEnabled={'boolean',true},
  scrapeSmokeDensity={'number',0.65,0,2.5},
  scrapeSmokeDistance={'number',100,10,350},
  scrapeThresholdMps={'number',0.65,.1,12},
  scrapeFullMps={'number',19.8999996,2,45},
  scrapeGain={'number',3,0,3},
  scrapeMinVolume={'number',0.018,0,1},
  scrapeMaxVolume={'number',0.8,.02,3},
  scrapeFadeIn={'number',0.18,.01,2},
  scrapeFadeOut={'number',0.35,.02,3},
  scrapePitchMin={'number',0.819999993,.35,2},
  scrapePitchMax={'number',1.18,.35,2},
  scrapeRefDistance={'number',4,.5,30},
  scrapeMaxDistance={'number',110,10,350},
  skidEnabled={'boolean',true},
  skidSampleNative={'boolean',true},
  skidSampleGta25={'boolean',false},
  skidSampleGta26={'boolean',false},
  skidTriggerLockup={'boolean',true},
  skidTriggerLateral={'boolean',true},
  skidTriggerWheelspin={'boolean',false},
  skidThresholdMps={'number',1.84000003,0.2,10},
  skidFullMps={'number',9,2,30},
  skidGain={'number',2.72000003,0,3},
  skidMinVolume={'number',0.04,0,1},
  skidMaxVolume={'number',0.78,0.02,3},
  skidFadeIn={'number',0.16,0.01,1.5},
  skidFadeOut={'number',0.28,0.02,2},
  skidPitchMin={'number',0.9,0.35,2},
  skidPitchMax={'number',1.12,0.35,2},
  skidRefDistance={'number',4,0.5,30},
  skidMaxDistance={'number',100,10,350},
  burningFadeIn={'number',0.3,0,5},
  burningVolume={'number',0.49000001,0,3},
  burningFadeOut={'number',0.8,0,8},
  masterGain={'number',0.810000002,0,3},
  minImpulseNs={'number',12,8,600},
  minClosingSpeed={'number',0.16,0.12,5},
  fullImpulseNs={'number',3305,100,12000},
  volumeFloor={'number',0.0250000004,0,1},
  volumeCeiling={'number',1.35,0.02,3},
  impactPitchLow={'number',0.81,0.35,2},
  impactPitchHigh={'number',1.1,0.35,2},
  attack={'number',0.00200000009,0,0.30},
  hold={'number',0.192000002,0.01,1.2},
  holdSeverity={'number',0.26699999,0,1.5},
  release={'number',0.354999989,0.01,1.8},
  undersideVolumeFloor={'number',0.008,0,1},
  undersideVolumeCeiling={'number',0.62,0.02,3},
  undersideAttack={'number',0.003,0,0.30},
  undersideHold={'number',0.101999998,0.01,1.2},
  undersideHoldSeverity={'number',0.085,0,1.5},
  undersideRelease={'number',0.224000007,0.01,1.8},
  undersideLayered={'boolean',true},
  refDistance={'number',4,0.5,30},
  maxDistance={'number',155,15,350},
  cooldown={'number',0.287999988,0.01,0.5},
  positionCooldown={'number',0.0839999989,0,0.3},
  maxEventsPerSecond={'number',42,4,100},
  layered={'boolean',true},
  layerThresholdNs={'number',440,0,8000},
  layerGain={'number',0.32,0,2},
  layerPitch={'number',0.76,0.35,2},
  layerDelay={'number',0.025,0,0.25},
  layerHold={'number',0.075,0.01,0.6},
  layerRelease={'number',0.19,0.01,1.5},
  glassGain={'number',0.85,0,3},
  glassVolumeFloor={'number',0.1,0,1},
  glassVolumeCeiling={'number',1.25,0.02,3},
  glassPitchLow={'number',0.9,0.35,2},
  glassPitchHigh={'number',1.13,0.35,2},
  glassAttack={'number',0.003,0,0.3},
  glassHold={'number',0.324000001,0.01,1.2},
  glassRelease={'number',0.469999999,0.01,1.8},
  glassRefDistance={'number',3,0.5,30},
  glassMaxDistance={'number',115,15,350},
}
local state={}
local loaded=false
local dirty=false
local clock=0
local saveAt=0
local lastError=nil
local function valid(key,value)
  local spec=specs[key]
  if not spec then return nil end
  if spec[1]=='boolean' then
    if type(value)~='boolean' then return nil end
    return value
  end
  if type(value)~='number' or value~=value or value==math.huge or value==-math.huge then return nil end
  return math.max(spec[3],math.min(spec[4],value))
end
function M.load()
  if loaded then return state end
  loaded=true
  local saved=storage.readSetting(FILE)
  for key,spec in pairs(specs) do
    local input=saved and saved[key]
    local v=valid(key,input)
    if v==nil then v=spec[2] end
    state[key]=v
  end
  return state
end
function M.get()
  return M.load()
end
function M.snapshot()
  M.load()
  local copy={}
  for k,v in pairs(state) do copy[k]=v end
  copy.savePending=dirty
  copy.saveError=lastError
  return copy
end
function M.set(key,value)
  M.load()
  local v=valid(key,value)
  if v==nil then return false,'Invalid audio setting' end
  if state[key]==v then return true end
  state[key]=v
  dirty=true
  saveAt=clock+0.45
  return true
end
function M.flush()
  if not dirty then return true end
  local ok,err=storage.writeSetting(FILE,state)
  if ok then dirty=false;lastError=nil;return true end
  lastError=tostring(err)
  return false,lastError
end
function M.tick(dt)
  clock=clock+math.max(0,math.min(tonumber(dt) or 0,0.2))
  if dirty and clock>=saveAt then M.flush() end
end
function M.resetDefaults()
  M.load()
  for k,spec in pairs(specs) do state[k]=spec[2] end
  dirty=true
  return M.flush()
end
return M
