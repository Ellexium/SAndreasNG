local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_water_explosion.json'
local defaults={enabled=true,emitterCount=16,startRadius=0.4,endRadius=8,travelDuration=0.790000021,emissionDuration=0.819999993,particleSize=2.01999998,innerParticleSize=0.5,outerParticleSize=2.95000005,particleVelocity=3.8,particleDensity=1}
local limits={emitterCount={0,24},startRadius={0,12},endRadius={0.5,40},travelDuration={0.1,4},emissionDuration={0.05,4},particleSize={0.1,8},innerParticleSize={0.1,8},outerParticleSize={0.1,8},particleVelocity={0,20},particleDensity={0.25,4}}
local current
function M.get()
  if current then return current end
  current={}
  local saved=storage.readSetting(FILE)
  for key,default in pairs(defaults) do
    local value=saved and saved[key]
    if key=='enabled' then current[key]=(type(value)=='boolean' and value==true) or (type(value)~='boolean' and default)
    else
      local range=limits[key]
      current[key]=type(value)=='number' and value==value and value>=range[1] and value<=range[2] and value or default
    end
  end
  current.emitterCount=math.floor(current.emitterCount)
  return current
end
function M.set(key,value)
  assert(defaults[key]~=nil,'Unknown water explosion setting')
  local c=M.get()
  local before=c[key]
  if key=='enabled' then value=value==true
  else
    local range=limits[key]
    value=math.max(range[1],math.min(range[2],value))
    if key=='emitterCount' then value=math.floor(value+0.5) end
  end
  c[key]=value
  local ok,err=storage.writeSetting(FILE,c)
  if not ok then c[key]=before end
  return ok,err
end
function M.reset()
  local c=M.get()
  for key,value in pairs(defaults) do c[key]=value end
  return storage.writeSetting(FILE,c)
end
return M
