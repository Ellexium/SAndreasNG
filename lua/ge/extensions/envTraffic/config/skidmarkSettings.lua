local M={}
local storage=require('envTraffic/config/storage')
local FILE='skidmarks.json'
local specs={
  enabled={'boolean',true},
  lockup={'boolean',true},
  lateral={'boolean',true},
  wheelspin={'boolean',false},
  minSlipMps={'number',1.19000006,0.2,15},
  fullSlipMps={'number',8,1,40},
  opacity={'number',0.75,0,1},
  widthScale={'number',1,0.3,2.5},
  projectionDepthM={'number',0.119999997,0.02,2},
  spacingM={'number',0.18,0.08,0.75},
  maxGapM={'number',0.5,0.5,8},
  maxSegments={'number',700,50,3000},
  drawDistanceM={'number',110,20,400},
  lifetimeS={'number',90,5,600},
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
  local n=math.max(spec[3],math.min(spec[4],value))
  if key=='maxSegments' then n=math.floor(n) end
  return n
end
function M.load()
  if loaded then return values end
  loaded=true
  local saved=storage.readSetting(FILE)
  for key,spec in pairs(specs) do
    local v=saved and valid(key,saved[key])
    if v==nil then v=spec[2] end
    values[key]=v
  end
  return values
end
function M.get() return M.load() end
function M.snapshot()
  M.load()
  local o={}
  for k,v in pairs(values) do o[k]=v end
  o.savePending=dirty;o.saveError=lastError
  return o
end
function M.set(key,value)
  M.load()
  local v=valid(key,value)
  if v==nil then return false,'Invalid skidmark setting' end
  if v==values[key] then return true end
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
