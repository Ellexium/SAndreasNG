-- Independent aircraft gun sound tuning. Persisted outside the editor lifetime.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_gun_audio.json'
local specs={
  enabled={true},
  gunfireVolume={1,0,3},gunfirePitch={1,.4,2},polmavGunfirePitchMultiplier={1.35,.4,2},
  metalVolume={1,0,3},metalPitch={1,.4,2},
  staticVolume={0,0,3},aiStaticVolume={.55,0,3},staticPitch={1,.4,2},
  waterVolume={1,0,3},waterPitch={1,.4,2},
  referenceDistance={8,.5,50},maximumDistance={180,10,500},
}
local values
function M.get()
  if not values then
    local saved=storage.readSetting(FILE)
    values={}
    for key,spec in pairs(specs) do
      if key=='enabled' then
        if type(saved)=='table' and type(saved.enabled)=='boolean' then values[key]=saved.enabled
        else values[key]=spec[1] end
      else
        local n=type(saved)=='table' and tonumber(saved[key]) or nil
        values[key]=math.max(spec[2],math.min(spec[3],n or spec[1]))
      end
    end
  end
  return values
end
function M.set(key,value)
  local spec=specs[key]
  if not spec then return false,'Unknown gun audio setting' end
  if key=='enabled' then
    if type(value)~='boolean' then return false,'Expected boolean' end
  else
    value=tonumber(value)
    if not value then return false,'Expected number' end
    value=math.max(spec[2],math.min(spec[3],value))
  end
  local data=M.get()
  local before=data[key]
  data[key]=value
  local ok,err=storage.writeSetting(FILE,data)
  if not ok then data[key]=before end
  return ok,err
end
return M
