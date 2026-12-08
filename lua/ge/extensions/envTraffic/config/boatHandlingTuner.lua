-- V497: per-model editable boat physics adjustments; persisted separately from converter data.
local storage=require('envTraffic/config/storage')
local M={}
local FILE='boat_handling_tuner.json'
local specs={
  steeringRoll={default=1,min=0,max=2},
  flotation={default=1,min=.5,max=1.4},
  steering={default=1,min=.25,max=2.5},
  propulsion={default=1,min=.25,max=2},
  waterResistance={default=1,min=.25,max=2},
  planing={default=1,min=0,max=2},
}
local models,loaded={},false
local function key(model)
  local k=tostring(model or ''):lower()
  if not k:match('^[%w_%-]+$') then return nil end
  return k
end
local function clean(name,value)
  local spec=specs[name]
  if not spec then return nil end
  value=tonumber(value)
  if not value or value~=value or value==math.huge or value==-math.huge then return spec.default end
  return math.max(spec.min,math.min(spec.max,value))
end
local function defaults()
  local t={}
  for name,spec in pairs(specs) do t[name]=spec.default end
  return t
end
local function load()
  if loaded then return end
  loaded=true
  local data=storage.readSetting(FILE)
  for name,values in pairs((data and data.models) or {}) do
    local k=key(name)
    if k and type(values)=='table' then
      local row=defaults()
      for field in pairs(specs) do row[field]=clean(field,values[field]) end
      models[k]=row
    end
  end
end
function M.get(model)
  load()
  local k=key(model)
  local row=k and models[k]
  local result=defaults()
  if row then for field in pairs(specs) do result[field]=row[field] end end
  return result
end
function M.getLive(model)
  load()
  local k=key(model)
  return k and models[k]
end
function M.set(model,field,value)
  load()
  local k=key(model)
  if not k then return false,'Invalid boat model' end
  if not specs[field] then return false,'Unknown boat tuner parameter' end
  local n=tonumber(value)
  if not n or n~=n or n==math.huge or n==-math.huge then return false,'Invalid value' end
  if n<specs[field].min or n>specs[field].max then return false,'Value outside slider range' end
  local row=models[k]
  if not row then row=defaults();models[k]=row end
  row[field]=n
  return true
end
function M.reset(model)
  load()
  local k=key(model)
  if not k then return false,'Invalid boat model' end
  models[k]=nil
  return true
end
function M.save()
  load()
  local outgoing={}
  for model,values in pairs(models) do
    local changed=false
    for field,spec in pairs(specs) do
      if math.abs(values[field]-spec.default)>0.00001 then changed=true;break end
    end
    if changed then
      outgoing[model]={}
      for field in pairs(specs) do outgoing[model][field]=values[field] end
    end
  end
  return storage.writeSetting(FILE,{version=1,models=outgoing})
end
function M.reload()
  models={};loaded=false;load()
  return true
end
return M
