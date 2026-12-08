local M={}
local storage=require('envTraffic/config/storage')
local FILE='tire_smoke.json'
local specs={
  enabled={'boolean',true},
  lockup={'boolean',true},
  lateral={'boolean',true},
  wheelspin={'boolean',false},
  minSlipMps={'number',6.71000004,0.2,15},
  fullSlipMps={'number',8,1,40},
  density={'number',1,0,2.5},
  puffSizeScale={'number',2.32999992,0.25,4},
  tintR={'number',1,0,1},
  tintG={'number',1,0,1},
  tintB={'number',1,0,1},
  drawDistanceM={'number',100,20,350},
}
local values={}
local loaded,dirty=false,false
local now,saveAt=0,0
local lastError
local function valid(key,value)
  local spec=specs[key]
  if not spec then return nil end
  if spec[1]=='boolean' then if type(value)=='boolean' then return value end;return nil end
  if type(value)~='number' or value~=value or value==math.huge or value==-math.huge then return nil end
  return math.max(spec[3],math.min(spec[4],value))
end
function M.load()
  if loaded then return values end
  loaded=true
  local saved=storage.readSetting(FILE)
  for key,spec in pairs(specs) do
    local value=saved and valid(key,saved[key])
    if value==nil then value=spec[2] end
    values[key]=value
  end
  return values
end
function M.get() return M.load() end
function M.snapshot()
  M.load()
  local out={}
  for k,v in pairs(values) do out[k]=v end
  out.savePending=dirty;out.saveError=lastError
  return out
end
function M.set(key,value)
  M.load()
  local v=valid(key,value)
  if v==nil then return false,'Invalid tire smoke setting' end
  if values[key]==v then return true end
  values[key]=v;dirty=true;saveAt=now+0.45
  return true
end
function M.flush()
  if not dirty then return true end
  local ok,err=storage.writeSetting(FILE,values)
  if not ok then lastError=tostring(err);return false,lastError end
  dirty=false;lastError=nil
  return true
end
function M.tick(dt)
  now=now+math.max(0,math.min(tonumber(dt) or 0,0.2))
  if dirty and now>=saveAt then M.flush() end
end
function M.resetDefaults()
  M.load()
  for k,spec in pairs(specs) do values[k]=spec[2] end
  dirty=true
  return M.flush()
end
return M
