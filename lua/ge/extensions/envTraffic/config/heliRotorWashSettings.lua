-- Persisted, global helicopter rotor-wash presentation settings.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_heli_rotor_wash.json'
local limits={radiusScale={.3,3},strength={0,8},splashStrength={0,3},particleSize={.2,5},innerParticleSize={.05,10},outerParticleSize={.05,10},outerRadiusScale={1.05,4},travelSpeed={0,40}}
local defaults={enabled=true,showSphere=false,waterSplashes=true,terrainMask=true,radiusScale=1.49000001,strength=5.67999983,splashStrength=2.52999997,particleSize=1.52999997,innerParticleSize=0.970000029,outerParticleSize=3.32999992,emitterCount=56,outerRadiusScale=1.05999994,travelSpeed=8}
local cfg
function M.get()
  if cfg then return cfg end
  local saved=storage.readSetting(FILE,FILE)
  cfg={}
  for k,v in pairs(defaults) do
    local n=saved and saved[k]
    if k=='emitterCount' then
      n=tonumber(n)
      cfg[k]=n and n>=0 and n%1==0 and n<math.huge and n or v
    elseif limits[k] then
      n=tonumber(n)
      cfg[k]=n and n>=limits[k][1] and n<=limits[k][2] and n or v
    else cfg[k]=(type(n)=='boolean' and n==true) or (type(n)~='boolean' and v) end
  end
  return cfg
end
function M.set(k,value)
  if defaults[k]==nil then return false,'Unknown rotor-wash setting' end
  if k=='emitterCount' then
    value=tonumber(value)
    if not value or value~=value or value<0 or value%1~=0 or value==math.huge then return false,'Emitter count must be a nonnegative whole number' end
  elseif limits[k] then
    value=tonumber(value)
    if not value or value~=value or value<limits[k][1] or value>limits[k][2] then return false,'Value out of range' end
  else value=value==true end
  local c=M.get()
  local old=c[k];c[k]=value
  local ok,err=storage.writeSetting(FILE,{version=1,enabled=c.enabled,showSphere=c.showSphere,
    waterSplashes=c.waterSplashes,terrainMask=c.terrainMask,radiusScale=c.radiusScale,strength=c.strength,splashStrength=c.splashStrength,particleSize=c.particleSize,innerParticleSize=c.innerParticleSize,outerParticleSize=c.outerParticleSize,emitterCount=c.emitterCount,
    outerRadiusScale=c.outerRadiusScale,travelSpeed=c.travelSpeed})
  if not ok then c[k]=old end
  return ok,err
end
return M
