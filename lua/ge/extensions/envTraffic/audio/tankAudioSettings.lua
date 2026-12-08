-- Independent tank sound settings. WAVs are provided by the separate optional asset pack.
local M={}
local storage=require('envTraffic/config/storage')
local filename='envtraffic_tank_audio.json'
local ranges={
 yawGain={0.8,0,3},yawPitch={1,0.4,2},yawFadeIn={0.2,0.01,3},yawFadeOut={0.35,0.01,4},
 pitchGain={0.5,0,3},pitchPitch={0.889999986,0.4,2},pitchFadeIn={0.15,0.01,3},pitchFadeOut={0.3,0.01,4},
 fireGain={1,0,3},firePitch={1,0.4,2},fireDuration={2,0.2,5},
}
local cache
function M.get()
 if not cache then
  local saved=storage.readSetting(filename)
  cache={}
  for key,r in pairs(ranges) do
   local n=type(saved)=='table' and tonumber(saved[key]) or nil
   cache[key]=math.max(r[2],math.min(r[3],n or r[1]))
  end
 end
 return cache
end
function M.set(key,value)
 local r=ranges[key];local n=tonumber(value)
 if not r or not n then return false,'Invalid tank audio setting' end
 local cfg=M.get();local old=cfg[key]
 cfg[key]=math.max(r[2],math.min(r[3],n))
 local ok,err=storage.writeSetting(filename,cfg)
 if not ok then cfg[key]=old end
 return ok,err
end
return M
