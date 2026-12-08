-- Shared COL-water presentation settings for boats, cars and aircraft.
-- Intentionally independent of helicopter rotor-wash settings and resources.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_water_splashes.json'
local defaults={enabled=true,emitterCount=35,particleSize=1,innerParticleSize=0.5,outerParticleSize=1.98000002,trailLength=0.600000024,travelSpeed=7}
local ranges={particleSize={.2,5},innerParticleSize={.05,10},outerParticleSize={.05,10},trailLength={0,30},travelSpeed={0,40}}
local cfg=nil
function M.get()
  if cfg then return cfg end
  local saved=storage.readSetting(FILE,FILE)
  cfg={}
  for key,default in pairs(defaults) do
    local n=saved and saved[key]
    if key=='enabled' then cfg[key]=(type(n)=='boolean' and n==true) or (type(n)~='boolean' and default)
    elseif key=='emitterCount' then
      n=tonumber(n)
      cfg[key]=(n and n>=0 and n%1==0 and n<math.huge) and n or default
    else
      n=tonumber(n)
      cfg[key]=(n and n>=ranges[key][1] and n<=ranges[key][2]) and n or default
    end
  end
  return cfg
end
function M.set(key,value)
  if defaults[key]==nil then return false,'Unknown water splash setting' end
  if key=='enabled' then value=value==true
  elseif key=='emitterCount' then
    value=tonumber(value)
    if not value or value~=value or value<0 or value%1~=0 or value==math.huge then
      return false,'Emitter count must be a nonnegative whole number'
    end
  else
    value=tonumber(value)
    local range=ranges[key]
    if not value or value~=value or value<range[1] or value>range[2] then return false,'Value out of range' end
  end
  local c=M.get()
  local old=c[key];c[key]=value
  local ok,err=storage.writeSetting(FILE,{version=1,enabled=c.enabled,emitterCount=c.emitterCount,
    particleSize=c.particleSize,innerParticleSize=c.innerParticleSize,outerParticleSize=c.outerParticleSize,
    trailLength=c.trailLength,travelSpeed=c.travelSpeed})
  if not ok then c[key]=old end
  return ok,err
end
return M
