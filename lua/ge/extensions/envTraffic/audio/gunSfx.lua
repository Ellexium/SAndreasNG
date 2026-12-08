-- Four independently pooled, positional aircraft-gun one-shots.
-- Prepared on aircraft spawn, never allocated on firing or contact.
local M={}
local settings=require('envTraffic/audio/gunAudioSettings')
local samples={
  gunfire='gunfire.wav',
  metal='bullet-hit_metal.wav',
  static='bullet-hit_static-objects.wav',
  water='bullet-hit_water.wav',
}
local CAPACITY={gunfire=16,metal=12,static=12,water=8}
local roots={'/art/sounds/envtraffic/impactsfx/','/sounds/envtraffic/impactsfx/'}
local pools={}
local nextVoice={}
local initialized=false
local function fileFor(name)
  for i=1,#roots do
    local file=roots[i]..name
    if FS:fileExists(file) then return file end
  end
end
function M.prepare()
  if initialized then return end
  initialized=true
  local config=settings.get()
  for kind,file in pairs(samples) do
    local path=fileFor(file)
    if path then
      local voices={}
      for i=1,CAPACITY[kind] do
        local obj=assert(createObject('SFXEmitter'),'Gun SFXEmitter unavailable')
        obj.canSave=false
        obj:setField('fileName',0,path)
        obj:setField('playOnAdd',0,'0')
        obj:setField('isLooping',0,'0')
        obj:setField('is3D',0,'1')
        obj:setField('isStreaming',0,'0')
        obj:setField('referenceDistance',0,tostring(config.referenceDistance))
        obj:setField('maxDistance',0,tostring(config.maximumDistance))
        obj:registerObject('EnvTrafficGunSfx_'..kind..'_'..i)
        voices[i]=obj
      end
      pools[kind]=voices
      nextVoice[kind]=1
    else
      log('W','EnvTrafficGunSfx','Missing optional gun sample: '..file)
    end
  end
end
function M.play(kind,pos,aiControlled,model)
  local config=settings.get()
  if not config.enabled then return end
  local voices=pools[kind]
  if not voices then return end
  local i=nextVoice[kind]
  nextVoice[kind]=i%#voices+1
  local voice=voices[i]
  voice:stop()
  voice:setPosition(vec3(pos.x,pos.y,pos.z))
  voice:setField('referenceDistance',0,tostring(config.referenceDistance))
  voice:setField('maxDistance',0,tostring(config.maximumDistance))
  local gain=kind=='static' and aiControlled and config.aiStaticVolume or config[kind..'Volume']
  local pitch=config[kind..'Pitch']
  if kind=='gunfire' and model=='polmav' then pitch=pitch*config.polmavGunfirePitchMultiplier end
  if voice.setVolumePitchCT then voice:setVolumePitchCT(gain,pitch,0,0)
  else
    voice:setField('volume',0,tostring(gain))
    voice:setField('pitch',0,tostring(pitch))
  end
  if gain>0 then voice:play() end
end
function M.clear()
  for _,voices in pairs(pools) do
    for _,voice in ipairs(voices) do voice:stop();voice:delete() end
  end
  pools={};nextVoice={};initialized=false
end
return M
