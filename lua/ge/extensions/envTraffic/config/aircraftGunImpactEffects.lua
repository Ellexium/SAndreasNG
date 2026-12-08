local M={}
local storage=require('envTraffic/config/storage')
local FILE='aircraft_gun_impact_effects.json'
local defaults={sparkCount=12,sparkSize=.18,smokeCount=7,smokeSize=.55}
local bounds={sparkCount={0,60},sparkSize={.02,3},smokeCount={0,60},smokeSize={.02,4}}
local models
local function modelId(model)
  model=tostring(model or ''):lower()
  return model:match('^[%w_%-]+$') and model or nil
end
local function normalize(source)
  local result={}
  for key,default in pairs(defaults) do
    local value=type(source)=='table' and tonumber(source[key]) or nil
    local range=bounds[key]
    value=math.max(range[1],math.min(range[2],value or default))
    result[key]=key:find('Count') and math.floor(value+.5) or value
  end
  return result
end
local function loaded()
  if not models then
    local saved=storage.readSetting(FILE)
    models={}
    for key,entry in pairs(type(saved)=='table' and (saved.models or {}) or {}) do
      local id=modelId(key)
      if id then models[id]=normalize(entry) end
    end
  end
  return models
end
function M.get(model)
  local id=modelId(model)
  return normalize(id and loaded()[id])
end
function M.getLive(model)
  local id=modelId(model)
  return id and loaded()[id] or defaults
end
function M.defaults() return normalize(nil) end
function M.apply(model,entry)
  local id=modelId(model)
  if not id then return false,'Invalid aircraft model' end
  local all=loaded()
  local old=all[id]
  all[id]=normalize(entry)
  local ok,reason=storage.writeSetting(FILE,{version=1,models=all})
  if not ok then all[id]=old end
  return ok,reason
end
return M
