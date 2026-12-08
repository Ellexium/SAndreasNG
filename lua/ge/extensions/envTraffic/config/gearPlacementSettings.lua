-- Per-model landing-gear cover editor settings.
-- Keep misc_a in the original flat fields for compatibility with already
-- saved user settings. Optional misc_b is a separate nested adjustment.
local storage=require('envTraffic/config/storage')
local M={}
local FILE='aircraft_gear_placement.json'
local builtInModels={at400={forward=0.270000011,rotation=-3.20000005,up=-0.294},hydra={forward=-0.0900000036,misc_b={forward=0,rotation=25.3999996,up=-0.101999998},rotation=-1.60000002,up=-0.126000002},shamal={forward=-0.294,rotation=20.5,up=-0.216000006}}
local live={}
local loaded=false
local function key(model)
  local s=tostring(model or ''):lower()
  if not s:match('^[%w_%-]+$') then return nil end
  return s
end
local function clean(v)
  v=tonumber(v) or 0
  if v~=v or v==math.huge or v==-math.huge then return 0 end
  return math.max(-2,math.min(2,v))
end
local function cleanRotation(v)
  v=tonumber(v) or 0
  if v~=v or v==math.huge or v==-math.huge then return 0 end
  return math.max(-180,math.min(180,v))
end
local function cleanEntry(entry)
  entry=type(entry)=='table' and entry or {}
  return {forward=clean(entry.forward),up=clean(entry.up),rotation=cleanRotation(entry.rotation)}
end
local function nonzero(e)
  return e and (e.forward~=0 or e.up~=0 or (e.rotation or 0)~=0)
end
local function load()
  if loaded then return end
  loaded=true
  for name,entry in pairs(builtInModels) do
    local e=cleanEntry(entry)
    if name=='hydra' and entry.misc_b then e.misc_b=cleanEntry(entry.misc_b) end
    live[name]=e
  end
  local source=storage.readSetting(FILE) or {}
  local models=source.models or {}
  for name,entry in pairs(models) do
    local model=key(name)
    if model and type(entry)=='table' then
      local e=cleanEntry(entry) -- original flat misc_a fields stay unchanged
      if model=='hydra' then
        if type(entry.misc_b)=='table' then e.misc_b=cleanEntry(entry.misc_b)
        else e.misc_b=cleanEntry(builtInModels.hydra.misc_b) end
      end
      live[model]=e
    end
  end
end
-- Optional 'misc_b' argument targets Hydra's independent second assembly.
-- Calls without it retain the exact original misc_a API.
function M.get(model,part)
  load()
  local k=key(model)
  local e=k and live[k]
  local selected=(part=='misc_b') and (k=='hydra' and e and e.misc_b) or (part~='misc_b' and e)
  return selected and cleanEntry(selected) or cleanEntry(nil)
end
function M.getLive(model)
  load()
  return live[key(model)] -- renderer read only; no per-attachment allocation
end
function M.set(model,forward,up,rotation,part)
  load()
  local k=key(model)
  if not k then return false,'Invalid aircraft model' end
  if part~=nil and part~='misc_a' and part~='misc_b' then return false,'Invalid gear part' end
  if part=='misc_b' and k~='hydra' then return false,'misc_b editor is only available for Hydra' end
  local e=live[k]
  if not e then e=cleanEntry(nil);live[k]=e end
  local target=e
  if part=='misc_b' then
    if not e.misc_b then e.misc_b=cleanEntry(nil) end
    target=e.misc_b
  end
  target.forward=clean(forward)
  target.up=clean(up)
  if rotation~=nil then target.rotation=cleanRotation(rotation) end
  return true
end
function M.reset(model)
  load()
  local k=key(model)
  if not k then return false,'Invalid aircraft model' end
  local base=builtInModels[k]
  if base then
    local e=cleanEntry(base)
    if k=='hydra' and base.misc_b then e.misc_b=cleanEntry(base.misc_b) end
    live[k]=e
  else live[k]=nil end
  return true
end
function M.save()
  load()
  local models={}
  for name,e in pairs(live) do
    local base=builtInModels[name]
    local same=base and e.forward==clean(base.forward) and e.up==clean(base.up)
      and e.rotation==cleanRotation(base.rotation)
      and ((not e.misc_b and not base.misc_b) or (e.misc_b and base.misc_b
        and e.misc_b.forward==clean(base.misc_b.forward)
        and e.misc_b.up==clean(base.misc_b.up)
        and e.misc_b.rotation==cleanRotation(base.misc_b.rotation)))
    if not same and (base or nonzero(e) or nonzero(e.misc_b)) then
      local record=cleanEntry(e)
      if name=='hydra' and e.misc_b and (not base or not base.misc_b
        or e.misc_b.forward~=clean(base.misc_b.forward)
        or e.misc_b.up~=clean(base.misc_b.up)
        or e.misc_b.rotation~=cleanRotation(base.misc_b.rotation)) then
        record.misc_b=cleanEntry(e.misc_b)
      end
      models[name]=record
    end
  end
  -- Version 2 adds an optional misc_b field without changing existing
  -- flat misc_a fields. Previously saved JSON is read without migration.
  return storage.writeSetting(FILE,{version=2,models=models})
end
function M.reload()
  live={};loaded=false;load()
  return true
end
return M
