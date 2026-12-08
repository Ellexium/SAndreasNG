-- Independent settings for optional, vehicle.json-backed SFX.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='custom_vehicle_sfx.json'
local specs={
  enabled={'boolean',true},
  hornEnabled={'boolean',true},trafficHornEnabled={'boolean',true},
  hornGain={'number',0.85,0,3},hornWaitSeconds={'number',4,1,30},
  hornCooldownSeconds={'number',12,2,60},
  hornDurationSeconds={'number',1.25,0.2,8},
  doorEnabled={'boolean',true},doorGain={'number',0.8,0,3},
  springEnabled={'boolean',true},springGain={'number',0.560000002,0,3},
  springCompressionRate={'number',1.70000005,0.5,25},springCooldown={'number',0.379999995,0.1,5},
  springRecoveryAudio={'boolean',true},
  springSoftPitch={'number',0.82,0.4,2},springHardPitch={'number',1.3,0.4,2},
  springFullRate={'number',23,0.5,80},springFullTravel={'number',0.25,0.01,1},
  springRecoveryFraction={'number',0.8,0.05,1},
  springDurationScale={'number',1.13999999,0.25,4},
  springMinDuration={'number',0.15,0.02,5},springMaxDuration={'number',2.5,0.1,12},
  springReleaseFade={'number',0.1,0.01,2},
  springMotionRate={'number',0.2,0.01,8},
  springIdleCutoff={'number',0.12,0.02,1.5},
  springPlaybackResponse={'number',0.55,0,1},
  springPlaybackSmoothing={'number',0.09,0.01,1},
  sirenEnabled={'boolean',true},sirenGain={'number',0.75,0,3},
  carStartSeconds={'number',0.439999998,0,15},
  carStopRPMSeconds={'number',1.5,0,15},
  heliEnabled={'boolean',true},heliMainGain={'number',0.310000002,0,3},
  heliLayerGain={'number',0.75,0,3},heliRearGain={'number',0.0599999987,0,3},
  heliExtraGain={'number',0.25,0,3},heliMinPitch={'number',0.85,0.4,2},
  heliMaxPitch={'number',1.15,0.4,2},
  heliStartFadeSeconds={'number',2.69000006,0,12},
  heliStartPitchSeconds={'number',2.69000006,0,12},
  heliStartPitchRatio={'number',0.65,0.35,1},
  heliStopFadeSeconds={'number',2.3900001,0,12},
  heliStopPitchSeconds={'number',2.4000001,0,12},
  heliStopPitchRatio={'number',0.5,0.2,1},
  heliSpinUpSeconds={'number',3.97000003,0,20},
  heliSpinDownSeconds={'number',4.25,0,30},
  heliPowerRampSeconds={'number',3.28999996,0,20},
  heliTailSpinDelay={'number',0.0199999996,0,15},
  heliTailSpinBaseTorque={'number',5.96999979,0,8},
  heliTailSpinRotorGain={'number',0.100000001,0,5},
  heliTailSpinCollectiveGain={'number',2.03999996,0,8},
  heliTailSpinEnabled={'boolean',true},
  heliRotorTipGrid={'number',2,1,4},
  heliRotorTipCubeSize={'number',0.55,0.15,1.5},
  heliRotorRebound={'number',5,0,12},
  heliRotorHitInterval={'number',0.18,0.08,1.0},
  boatStartFadeSeconds={'number',1.5,0,12},
  boatStartPitchSeconds={'number',1.5,0,12},
  boatStartPitchRatio={'number',0.65,0.35,1},
  boatStopFadeSeconds={'number',1.5,0,12},
  boatStopPitchSeconds={'number',1.5,0,12},
  boatStopPitchRatio={'number',0.5,0.2,1},
  waterMotionEnabled={'boolean',true},
  waterMotionGain={'number',1,0,3},
  waterMotionFadeOut={'number',0.85,0.1,4},
  planeEnabled={'boolean',true},
  planePropGain={'number',0.970000029,0,3},
  planePropBoostPercent={'number',14,0,100},
  planePropBoostFadeSeconds={'number',1.55999994,0,5},
  planePropSpeedFullKmh={'number',135,30,500},
  planePropMinPitch={'number',1.05999994,0.4,2},
  planePropMaxPitch={'number',1.16999996,0.4,2},
  planeJetMainGain={'number',0.360000014,0,3},
  planeJetLayerGain={'number',0.560000002,0,3},
  planeThrottleBoostPercent={'number',14,0,100},
  planeThrottleBoostFadeSeconds={'number',1.03999996,0,5},
  planeExhaustGain={'number',0.65,0,3},
  planeRumbleGain={'number',0.959999979,0,3},
  planeWhooshGain={'number',0.7,0,3},
  planeMinPitch={'number',0.8,0.4,2},
  planeMaxPitch={'number',0.939999998,0.4,2},
  planeStartFadeSeconds={'number',1.5,0,12},
  planeStartPitchSeconds={'number',1.5,0,12},
  planeStartPitchRatio={'number',0.65,0.35,1},
  planeStopFadeSeconds={'number',1.5,0,12},
  planeStopPitchSeconds={'number',1.5,0,12},
  planeStopPitchRatio={'number',0.5,0.2,1},
  planeSpinUpSeconds={'number',0.43,0,20},
  planeSpinDownSeconds={'number',3.51999998,0,30},
  planePowerRampSeconds={'number',0,0,20},
  hovercraftStartFadeSeconds={'number',1.5,0,12},
  hovercraftStartPitchSeconds={'number',1.5,0,12},
  hovercraftStartPitchRatio={'number',0.65,0.35,1},
  hovercraftStopFadeSeconds={'number',1.5,0,12},
  hovercraftStopPitchSeconds={'number',1.5,0,12},
  hovercraftStopPitchRatio={'number',0.5,0.2,1},
  hovercraftSpinUpSeconds={'number',0.43,0,20},
  hovercraftSpinDownSeconds={'number',0.43,0,30},
  hovercraftPowerRampSeconds={'number',0,0,20},
  hovercraftMinPitch={'number',0.8,0.4,2},
  hovercraftMaxPitch={'number',1.22,0.4,2},
  windCarEnabled={'boolean',true},
  windCarGain={'number',0.319999993,0,3},
  windCarStartKmh={'number',12,0,200},
  windCarFullKmh={'number',120,1,700},
  windCarFadeIn={'number',0.7,0,8},
  windCarFadeOut={'number',1.2,0,8},
  windCarPitchMin={'number',0.75,0.35,2},
  windCarPitchMax={'number',1.01999998,0.35,2},
  windHeliEnabled={'boolean',true},
  windHeliGain={'number',0.209999993,0,3},
  windHeliStartKmh={'number',12,0,200},
  windHeliFullKmh={'number',120,1,700},
  windHeliFadeIn={'number',0.7,0,8},
  windHeliFadeOut={'number',1.2,0,8},
  windHeliPitchMin={'number',0.75,0.35,2},
  windHeliPitchMax={'number',1,0.35,2},
  windPlaneEnabled={'boolean',true},
  windPlaneGain={'number',0.230000004,0,3},
  windPlaneStartKmh={'number',12,0,200},
  windPlaneFullKmh={'number',120,1,700},
  windPlaneFadeIn={'number',0.7,0,8},
  windPlaneFadeOut={'number',1.2,0,8},
  windPlanePitchMin={'number',0.75,0.35,2},
  windPlanePitchMax={'number',1.10000002,0.35,2},
  windHovercraftEnabled={'boolean',true},
  windHovercraftGain={'number',0.65,0,3},
  windHovercraftStartKmh={'number',12,0,200},
  windHovercraftFullKmh={'number',120,1,700},
  windHovercraftFadeIn={'number',0.7,0,8},
  windHovercraftFadeOut={'number',1.2,0,8},
  windHovercraftPitchMin={'number',0.75,0.35,2},
  windHovercraftPitchMax={'number',1.35,0.35,2},
  windBoatEnabled={'boolean',true},
  windBoatGain={'number',0.65,0,3},
  windBoatStartKmh={'number',12,0,200},
  windBoatFullKmh={'number',120,1,700},
  windBoatFadeIn={'number',0.7,0,8},
  windBoatFadeOut={'number',1.2,0,8},
  windBoatPitchMin={'number',0.75,0.35,2},
  windBoatPitchMax={'number',1.35,0.35,2},
  referenceDistance={'number',7,0.5,50},maxDistance={'number',140,15,400},
}
local data,loaded,dirty,clock,saveAt,errorText={},false,false,0,0,nil
local defaultHornDurations={['art/sounds/envtraffic/horns/bus_largesedan_or_small_truck_vehicle_horn_b068_s005.wav']=1.23699999,['art/sounds/envtraffic/horns/small_vehicle_horn_b068_s007.wav']=1.22899997}
local hornDurations={}
local legacyLoopPointsIgnored=false
local function validHorn(path)
  return type(path)=='string' and #path<240 and
    path:match('^/?art/sounds/envtraffic/horns/[%w_%-%.%/]+%.wav$')~=nil and
    not path:find('..',1,true)
end
local function canonical(path) return path:gsub('^/','') end
local function validate(key,value)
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
  if loaded then return data end
  loaded=true
  local saved=storage.readSetting(FILE)
  for key,spec in pairs(specs) do
    local value=nil
    if saved then value=validate(key,saved[key]) end
    if value==nil then value=spec[2] end
    data[key]=value
  end
  hornDurations={}
  for path,v in pairs(defaultHornDurations) do hornDurations[path]=v end
  if type(saved)=='table' and type(saved.hornLengths)=='table' and next(saved.hornLengths)~=nil then
    legacyLoopPointsIgnored=true
    log('W','EnvTrafficCustomSFX','Obsolete V410-V412 horn loop-point calibration ignored. Use per-horn honk duration instead.')
  end
  if type(saved)=='table' and type(saved.hornDurations)=='table' then
    local count=0
    for path,v in pairs(saved.hornDurations) do
      if validHorn(path) and type(v)=='number' and v==v and v>=.2 and v<=8 and count<256 then
        hornDurations[canonical(path)]=v
        count=count+1
      end
    end
  end
  return data
end
function M.get() return M.load() end
function M.hornDuration(path)
  M.load()
  if not validHorn(path) then return data.hornDurationSeconds end
  return hornDurations[canonical(path)] or data.hornDurationSeconds
end
function M.setHornDuration(path,duration)
  M.load()
  if not validHorn(path) or type(duration)~='number' or duration~=duration or duration<.2 or duration>8 then
    return false,'Invalid horn path or honk duration'
  end
  path=canonical(path)
  if hornDurations[path]==duration then return true end
  hornDurations[path]=duration
  dirty=true;saveAt=clock+.35
  return true
end
function M.set(key,value)
  M.load()
  local nextValue=validate(key,value)
  if nextValue==nil then return false,'Invalid custom SFX setting' end
  if data[key]==nextValue then return true end
  data[key]=nextValue;dirty=true;saveAt=clock+0.35
  return true
end
function M.snapshot()
  M.load()
  local out={}
  for k,v in pairs(data) do out[k]=v end
  out.hornDurations={}
  for path,v in pairs(hornDurations) do out.hornDurations[path]=v end
  out.legacyLoopPointsIgnored=legacyLoopPointsIgnored
  out.hornDefault=data.hornDurationSeconds
  out.savePending=dirty;out.saveError=errorText
  return out
end
function M.flush()
  if not dirty then return true end
  local payload={}
  for key,v in pairs(data) do payload[key]=v end
  payload.hornDurations=hornDurations
  local ok,err=storage.writeSetting(FILE,payload)
  if ok then dirty=false;errorText=nil else errorText=tostring(err) end
  return ok,err
end
function M.tick(dt)
  clock=clock+math.max(0,math.min(tonumber(dt) or 0,0.2))
  if dirty and clock>=saveAt then M.flush() end
end
function M.resetDefaults()
  M.load()
  for k,s in pairs(specs) do data[k]=s[2] end
  hornDurations={}
  for path,v in pairs(defaultHornDurations) do hornDurations[path]=v end
  legacyLoopPointsIgnored=false
  dirty=true;return M.flush()
end
return M
