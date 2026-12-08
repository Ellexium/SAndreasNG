-- Saved missile visual profiles; independent of projectile collision handling.
local storage=require('envTraffic/config/storage')
local M={}
local FILE='aircraft_missile_appearance.json'
local defaults={rearLength=.34,bodyLength=.72,noseLength=.49,
  rearRadius=.22,rearFrontRadius=.16,bodyRadius=.16,noseBaseRadius=.16,tipRadius=0,
  rearX=0,rearY=0,rearZ=0,bodyX=0,bodyY=0,bodyZ=0,noseX=0,noseY=0,noseZ=0,
  rearR=.035,rearG=.035,rearB=.035,
  bodyR=.035,bodyG=.035,bodyB=.035,
  noseR=.035,noseG=.035,noseB=.035}
local bounds={rearLength={.05,3},bodyLength={.1,5},noseLength={.05,3},
  rearRadius={.03,1.5},rearFrontRadius={0,1.5},bodyRadius={.03,1.5},noseBaseRadius={.03,1.5},tipRadius={0,1.5},
  rearX={-3,3},rearY={-3,3},rearZ={-3,3},bodyX={-3,3},bodyY={-3,3},bodyZ={-3,3},noseX={-3,3},noseY={-3,3},noseZ={-3,3}}
local builtInModels={hydra={bodyB=0.852999985,bodyG=0.852999985,bodyLength=0.910000026,bodyR=0.850000024,bodyRadius=0.107000001,bodyX=0,bodyY=0,bodyZ=0,noseB=0.852999985,noseBaseRadius=0.108000003,noseG=0.852999985,noseLength=0.694000006,noseR=0.848999977,noseX=0,noseY=0,noseZ=0,rearB=0.763000011,rearFrontRadius=0.0949999988,rearG=0.787,rearLength=0.521000028,rearR=0.75999999,rearRadius=0.131999999,rearX=0,rearY=0.216000006,rearZ=0,tipRadius=0.0280000009},hunter={bodyB=0.035,bodyG=0.0869999975,bodyLength=0.910000026,bodyR=0.0439999998,bodyRadius=0.107000001,bodyX=0,bodyY=0,bodyZ=0,noseB=0.035,noseBaseRadius=0.108000003,noseG=0.0670000017,noseLength=0.694000006,noseR=0.035,noseX=0,noseY=0,noseZ=0,rearB=0.035,rearFrontRadius=0.0949999988,rearG=0.112000003,rearLength=0.521000028,rearR=0.0170000009,rearRadius=0.131999999,rearX=0,rearY=0.216000006,rearZ=0,tipRadius=0.0280000009}}
local data
local function id(model)
  model=tostring(model or ''):lower()
  return model:match('^[%w_%-]+$') and model or nil
end
local function copy(entry)
  local out={}
  for k,default in pairs(defaults) do
    local n=type(entry)=='table' and tonumber(entry[k]) or nil
    n=n and n==n and n or default
    local limit=bounds[k]
    out[k]=math.max(limit and limit[1] or 0,math.min(limit and limit[2] or 1,n))
  end
  if type(entry)=='table' then
    if entry.rearFrontRadius==nil then out.rearFrontRadius=out.bodyRadius end
    if entry.noseBaseRadius==nil then out.noseBaseRadius=out.bodyRadius end
  end
  return out
end
local function loaded()
  if not data then
    local saved=storage.readSetting(FILE)
    data={}
    for model,entry in pairs(type(saved)=='table' and (saved.models or {}) or {}) do
      local key=id(model)
      if key then data[key]=copy(entry) end
    end
  end
  return data
end
function M.get(model)
  local key=id(model)
  return copy(key and (loaded()[key] or builtInModels[key]))
end
function M.getLive(model)
  local key=id(model)
  return key and (loaded()[key] or builtInModels[key]) or defaults
end
function M.apply(model,entry)
  local key=id(model)
  if not key then return false,'Invalid model ID' end
  local nextValue=copy(entry)
  local models=loaded()
  local old=models[key]
  models[key]=nextValue
  local ok,err=storage.writeSetting(FILE,{version=1,models=models})
  if not ok then models[key]=old;return false,err end
  return true
end
function M.defaults(model) return copy(builtInModels[id(model)]) end
return M
