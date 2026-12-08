local M={}
local storage=require('envTraffic/config/storage')
local filename='envtraffic_explosions.json'
local presets={Missile={breakRadius=7.63000011,cogBias=0.550000012,damageRadius=10.3000002,emitterOuterSize=1.37,emitterStartDensity=0.779999971,emitterTravelDuration=0.550000012,emitterTravelSpeed=9.10000038,explosionLightDuration=0.55,explosionLightEnabled=1,explosionLightFade=0.75,explosionLightIntensity=2200,explosionLightRadius=28.2999992,explosionSoundVolume=1,falloff=1.5,fireCount=14,fireEaseOut=1,fireRadius=1.57000005,fireSize=6,fireUpBias=0.610000014,fragmentStrength=0.0299999993,impulse=36875,maxRadius=10.3000002,nativeDebrisPatterns='door_*,*door*,*wheel*,*exhaust*,*hood*,*trunk*,*tailgate*,*bumper*,*fender*',nativeStrength=1,nativeSustainDecay=0.7,nativeSustainDuration=0.180000007,nativeSustainStrength=1,particleDensity=5,particleForwardBias=0,particleSpread=13.0699997,particleTimeScale=1,particleVisualScale=1,particlesEnabled=1,popRadius=9.03999996,showDamageRadii=0,showDetonationDebug=0,smokeCenterBias=0.620000005,smokeCount=5,smokeLifetime=1.75,smokeRadius=2.75,smokeRiseHeight=10.3000002,smokeSize=4.5,smokeUpBias=0.419999987,sparkCount=7,sparkSize=2.5,speed=48.2000008,startRadius=1,thickness=0.810000002,upBias=0.289999992},Vehicle={breakRadius=6.82999992,cogBias=0.550000012,damageRadius=9.63000011,emitterOuterSize=1.37,emitterStartDensity=0.779999971,emitterTravelDuration=0.550000012,emitterTravelSpeed=9.10000038,explosionLightDuration=0.55,explosionLightEnabled=1,explosionLightFade=0.75,explosionLightIntensity=2200,explosionLightRadius=12,explosionSoundVolume=1,falloff=1.5,fireCount=14,fireEaseOut=1,fireRadius=0.899999976,fireSize=6,fireUpBias=0.610000014,fragmentStrength=0.0299999993,impulse=36875,maxRadius=11.0900002,nativeDebrisPatterns='door_*,*door*,*wheel*,*exhaust*,*hood*,*trunk*,*tailgate*,*bumper*,*fender*',nativeStrength=1,nativeSustainDecay=0.7,nativeSustainDuration=0.180000007,nativeSustainStrength=1,particleDensity=5,particleForwardBias=0,particleSpread=13.0699997,particleTimeScale=1.5,particleVisualScale=1.4,particlesEnabled=1,popRadius=8.48999977,showDamageRadii=0,showDetonationDebug=0,smokeCenterBias=0.589999974,smokeCount=11,smokeLifetime=1.75,smokeRadius=2.75,smokeRiseHeight=10.3000002,smokeSize=4.5,smokeUpBias=0.419999987,sparkCount=7,sparkSize=2,speed=48.2000008,startRadius=0.2,thickness=0.810000002,upBias=0.289999992},Heavy={breakRadius=9.85999966,cogBias=0.550000012,damageRadius=13.8599997,emitterOuterSize=1.37,emitterStartDensity=0.779999971,emitterTravelDuration=0.550000012,emitterTravelSpeed=9.10000038,explosionLightDuration=0.55,explosionLightEnabled=1,explosionLightFade=0.75,explosionLightIntensity=2200,explosionLightRadius=12,explosionSoundVolume=1,falloff=1.5,fireCount=18,fireEaseOut=1,fireRadius=6,fireSize=6,fireUpBias=0.610000014,fragmentStrength=0.0299999993,impulse=36875,maxRadius=17.4500008,nativeDebrisPatterns='door_*,*door*,*wheel*,*exhaust*,*hood*,*trunk*,*tailgate*,*bumper*,*fender*',nativeStrength=5,nativeSustainDecay=0.7,nativeSustainDuration=0.349999994,nativeSustainStrength=1,particleDensity=5,particleForwardBias=0,particleSpread=13.0699997,particleTimeScale=1.5,particleVisualScale=1.75,particlesEnabled=1,popRadius=11,showDamageRadii=0,showDetonationDebug=0,smokeCenterBias=0.620000005,smokeCount=13,smokeLifetime=1.75,smokeRadius=2.75,smokeRiseHeight=10.3000002,smokeSize=4.5,smokeUpBias=0.419999987,sparkCount=7,sparkSize=5.5,speed=48.2000008,startRadius=0.2,thickness=0.810000002,upBias=0.289999992}}
-- Muzzle Flash uses the particle/light pool only; explosionBody skips physical and audio effects.
presets['Muzzle Flash']={breakRadius=7.63000011,cogBias=0.550000012,damageRadius=10.3000002,emitterOuterSize=0.439999998,emitterStartDensity=0,emitterTravelDuration=0.360000014,emitterTravelSpeed=3.4000001,explosionLightDuration=0.55,explosionLightEnabled=1,explosionLightFade=0.75,explosionLightIntensity=2200,explosionLightRadius=1.29999995,explosionSoundVolume=1,falloff=1.5,fireCount=1,fireEaseOut=1,fireRadius=1.57000005,fireSize=0.5,fireUpBias=0,fragmentStrength=0.0299999993,impulse=36875,maxRadius=10.3000002,nativeDebrisPatterns='door_*,*door*,*wheel*,*exhaust*,*hood*,*trunk*,*tailgate*,*bumper*,*fender*',nativeStrength=1,nativeSustainDecay=0.7,nativeSustainDuration=0.180000007,nativeSustainStrength=1,particleDensity=3,particleForwardBias=1,particleSpread=0,particleTimeScale=3.5,particleVisualScale=0.25,particlesEnabled=1,popRadius=9.03999996,showDamageRadii=0,showDetonationDebug=0,smokeCenterBias=0.620000005,smokeCount=1,smokeLifetime=0.5,smokeRadius=1.66999996,smokeRiseHeight=5.5,smokeSize=1,smokeUpBias=0.419999987,sparkCount=7,sparkSize=0.5,speed=48.2000008,startRadius=1,thickness=0.810000002,upBias=0.289999992}
local limits={explosionSoundVolume={0,2},startRadius={0,8},maxRadius={0.5,80},speed={1,500},impulse={0,50000},falloff={0,4},upBias={0,2},cogBias={0,3},thickness={0.05,5},fireRadius={0,80},breakRadius={0,80},popRadius={0,80},damageRadius={0,80},showDamageRadii={0,1},showDetonationDebug={0,1},fragmentStrength={0,5},sourceChassisStrength={0,1},nativeStrength={0,100},nativeSustainDuration={0,2},nativeSustainStrength={0,10},nativeSustainDecay={0,1},particlesEnabled={0,1},fireCount={0,64},smokeCount={0,64},sparkCount={0,64},particleSpread={0,30},particleForwardBias={0,1},particleDensity={1,8},emitterStartDensity={0,1},emitterTravelSpeed={0,60},emitterTravelDuration={0.1,4},emitterOuterSize={0.1,2},fireSize={0.5,6},smokeSize={0.5,6},sparkSize={0.5,6},particleTimeScale={0.25,4},particleVisualScale={0.25,4},smokeUpBias={0,1},smokeLifetime={0.25,4},smokeRiseHeight={0,40},smokeRadius={0.25,4},fireEaseOut={0,1},fireUpBias={0,1},smokeCenterBias={0,1},explosionLightEnabled={0,1},explosionLightRadius={0,80},explosionLightIntensity={0,20000},explosionLightDuration={0.05,5},explosionLightFade={0,1}}
local defaultProfiles=presets
local selected='Vehicle'
local current
local function clone(t)
  local out={}
  for k,v in pairs(t) do out[k]=v end
  return out
end
presets={Missile=clone(defaultProfiles.Missile),Vehicle=clone(defaultProfiles.Vehicle),Heavy=clone(defaultProfiles.Heavy),['Muzzle Flash']=clone(defaultProfiles['Muzzle Flash'])}
local function save()
  return storage.writeSetting(filename,{selected=selected,profiles=presets})
end
function M.load()
  local saved=storage.readSetting(filename)
  if saved then
    for name,profile in pairs(presets) do
      local source=saved.profiles and saved.profiles[name]
      if type(source)=='table' then
        if type(source.nativeDebrisPatterns)=='string' then
          profile.nativeDebrisPatterns=source.nativeDebrisPatterns:sub(1,240)
        end
        -- V744 stored playback speed globally; migrate only when the profile has no value.
        if source.particleTimeScale==nil and type(saved.particleTimeScale)=='number' and saved.particleTimeScale==saved.particleTimeScale then
          profile.particleTimeScale=math.floor(math.max(0.25,math.min(4,saved.particleTimeScale))*4+0.5)/4
        end
        for key,range in pairs(limits) do
          local value=source[key]
          if type(value)=='number' and value==value then
            profile[key]=math.max(range[1],math.min(range[2],value))
          end
        end
      end
    end
    for _,profile in pairs(presets) do
      profile.popRadius=math.max(profile.popRadius,profile.breakRadius)
      profile.damageRadius=math.max(profile.damageRadius,profile.popRadius)
      profile.maxRadius=math.max(profile.maxRadius,profile.damageRadius,profile.fireRadius,profile.startRadius+0.01)
    end
    if presets[saved.selected] then selected=saved.selected end
  end
  current=presets[selected]
end
local resourceKeys={particlesEnabled=true,fireCount=true,smokeCount=true,sparkCount=true,fireSize=true,smokeSize=true,sparkSize=true,particleDensity=true,emitterOuterSize=true,particleTimeScale=true,particleVisualScale=true,smokeLifetime=true,smokeCenterBias=true,particleForwardBias=true,explosionLightEnabled=true,explosionLightRadius=true,explosionLightIntensity=true}
local resourceChanged
function M.setResourceChangeCallback(fn) resourceChanged=fn end
function M.types() return {'Missile','Vehicle','Heavy','Muzzle Flash'} end
function M.selected() return selected end
function M.get() if not current then M.load() end;return current end
function M.select(name)
  assert(presets[name],'Unknown explosion profile')
  selected=name;current=presets[name]
  return save()
end
function M.set(key,value)
  local profile=M.get()
  local before=clone(profile)
  if key=='nativeDebrisPatterns' then
    assert(type(value)=='string','Expected JBeam pattern text')
    profile[key]=value:sub(1,240)
    local ok,err=save()
    if not ok then profile[key]=before[key] end
    return ok,err
  end
  local range=assert(limits[key],'Unknown explosion setting')
  profile[key]=math.max(range[1],math.min(range[2],value))
  if key=='fireCount' or key=='smokeCount' or key=='sparkCount' or key=='particleDensity' then
    profile[key]=math.floor(profile[key]+0.5)
  elseif key=='particleTimeScale' then
    profile[key]=math.floor(profile[key]*4+0.5)/4
  elseif key=='smokeLifetime' then
    profile[key]=math.floor(profile[key]*4+0.5)/4
  elseif key=='particleVisualScale' then
    profile[key]=math.floor(profile[key]*20+0.5)/20
  elseif key=='fireSize' or key=='smokeSize' or key=='sparkSize' then
    profile[key]=math.floor(profile[key]*2+0.5)*0.5
  end
  -- Keep ordered thresholds while allowing any one of them to be dragged freely.
  if key=='breakRadius' then
    profile.popRadius=math.max(profile.popRadius,profile.breakRadius)
    profile.damageRadius=math.max(profile.damageRadius,profile.popRadius)
  elseif key=='popRadius' then
    profile.breakRadius=math.min(profile.breakRadius,profile.popRadius)
    profile.damageRadius=math.max(profile.damageRadius,profile.popRadius)
  elseif key=='damageRadius' then
    profile.popRadius=math.min(profile.popRadius,profile.damageRadius)
    profile.breakRadius=math.min(profile.breakRadius,profile.popRadius)
  elseif key=='maxRadius' then
    profile.damageRadius=math.min(profile.damageRadius,profile.maxRadius)
    profile.popRadius=math.min(profile.popRadius,profile.damageRadius)
    profile.breakRadius=math.min(profile.breakRadius,profile.popRadius)
    profile.fireRadius=math.min(profile.fireRadius,profile.maxRadius)
    profile.startRadius=math.min(profile.startRadius,profile.maxRadius-0.01)
  end
  if key~='maxRadius' then
    profile.maxRadius=math.max(profile.maxRadius,profile.damageRadius,profile.fireRadius,profile.startRadius+0.01)
  end
  local ok,err=save()
  if not ok then
    for k,v in pairs(before) do profile[k]=v end
  end
  if ok and resourceChanged and resourceKeys[key] and before[key]~=profile[key] then resourceChanged(profile) end
  return ok,err
end
function M.reset()
  local profile=M.get()
  for key,value in pairs(defaultProfiles[selected]) do profile[key]=value end
  local ok,err=save()
  if resourceChanged then resourceChanged(profile) end
  return ok,err
end
function M.snapshot(name)
  if not current then M.load() end
  local profile=clone(name and assert(presets[name],'Unknown explosion profile') or M.get())
  return profile
end
return M
