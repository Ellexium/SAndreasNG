-- Editable physics interpretation, not GTA handling.cfg mutation.
-- The identity defaults reproduce the V266.6 solver exactly.
local M={}
local storage=require('envTraffic/config/storage')
local NAME='envtraffic_handling_tuning.json'
local specs={
  springMultiplier={1.49000001,0,8}, dampingMultiplier={1,0,8},
  springConversion={0.016,0,0.5}, dampingFrameLimit={0.25,0,4},
  dampingSpringCap={2,0,12}, tractionSuspensionMultiplier={1,0,5},
  antiDiveMultiplier={1,0,5}, tireGroundSlopM={0.003,0,0.5},
  tireGroundMaxShiftM={0.14,0,1},
  surfaceAsphaltGrip={1,0}, surfaceGravelGrip={0.68,0},
  surfaceDirtGrip={0.720000029,0}, surfaceSandGrip={0.42,0},
  surfaceGrassGrip={0.73,0}, surfaceMudGrip={0.38,0},
  surfaceRockGrip={0.88,0}, surfaceSnowGrip={0.4,0},
  surfaceIceGrip={0.16,0},
  surfaceAsphaltSinkM={0,0},surfaceGravelSinkM={0.017,0},
  surfaceDirtSinkM={0.057,0},surfaceSandSinkM={0.291999996,0},
  surfaceGrassSinkM={0.022,0},surfaceMudSinkM={0.455000013,0},
  surfaceRockSinkM={0.01,0},surfaceSnowSinkM={0.034,0},
  surfaceIceSinkM={0,0},surfaceSinkSpacingM={1.8},
}
local fields={'springMultiplier','dampingMultiplier','springConversion','dampingFrameLimit',
  'dampingSpringCap','tractionSuspensionMultiplier','antiDiveMultiplier',
  'tireGroundSlopM','tireGroundMaxShiftM',
  'surfaceAsphaltGrip','surfaceGravelGrip','surfaceDirtGrip','surfaceSandGrip',
  'surfaceGrassGrip','surfaceMudGrip','surfaceRockGrip','surfaceSnowGrip','surfaceIceGrip',
  'surfaceAsphaltSinkM','surfaceGravelSinkM','surfaceDirtSinkM','surfaceSandSinkM',
  'surfaceGrassSinkM','surfaceMudSinkM','surfaceRockSinkM','surfaceSnowSinkM',
  'surfaceIceSinkM','surfaceSinkSpacingM'}
local global={}
local models={}
local errorMessage=nil
local loaded=false
local function validModel(s)
  if type(s)~='string' then return nil end
  s=s:lower():match('^%s*(.-)%s*$')
  return #s>0 and #s<=80 and s:match('^[%w_%-]+$') and s
end
local function numeric(key,x)
  local spec=specs[key]
  local n=tonumber(x)
  if not spec or not n or n~=n or n==math.huge or n==-math.huge then return nil end
  if (spec[2]~=nil and n<spec[2]) or (spec[3]~=nil and n>spec[3]) then return nil end
  if key=='surfaceSinkSpacingM' and n<=0 then return nil end
  return n
end
local function sanitized(values,partial)
  local out={}
  for _,k in ipairs(fields) do
    local value=type(values)=='table' and numeric(k,values[k]) or nil
    if value~=nil then out[k]=value
    elseif not partial then out[k]=specs[k][1] end
  end
  return out
end
function M.defaults() return sanitized(nil,false) end
function M.specifications() return specs,fields end
function M.load()
  if loaded then return true end
  loaded=true
  local data=storage.readSetting(NAME,NAME)
  global=sanitized(data and data.global,false)
  models={}
  if data and type(data.models)=='table' then
    for model,values in pairs(data.models) do
      local id=validModel(model)
      if id and type(values)=='table' then models[id]=sanitized(values,true) end
    end
  end
  return true
end
function M.snapshot()
  M.load()
  local result={global=sanitized(global,false),models={}}
  for model,values in pairs(models) do result.models[model]=sanitized(values,true) end
  return result
end
function M.save()
  -- no silent loss of in-memory changes on failed writes
  local ok,err=storage.writeSetting(NAME,{version=1,global=global,models=models})
  if ok then errorMessage=nil else errorMessage=err end
  return ok,err
end
function M.lastError() return errorMessage end
function M.setGlobal(key,value)
  M.load()
  local n=numeric(key,value)
  if n==nil then return false,'Invalid value for '..tostring(key) end
  local old=global[key];global[key]=n
  local ok,err=M.save()
  if not ok then global[key]=old end
  return ok,err
end
function M.setModel(id,key,value)
  M.load()
  id=validModel(id)
  local n=numeric(key,value)
  if not id or n==nil then return false,'Invalid model or numeric value' end
  local old=models[id] and sanitized(models[id],true) or nil
  local v=models[id] or {};models[id]=v
  v[key]=n
  local ok,err=M.save()
  if not ok then models[id]=old end
  return ok,err
end
function M.clearModel(id,key)
  M.load();id=validModel(id)
  if not id then return false,'Invalid model' end
  local old=models[id] and sanitized(models[id],true) or nil
  if key and not specs[key] then return false,'Invalid field' end
  if not key then models[id]=nil
  elseif models[id] then
    models[id][key]=nil
    if not next(models[id]) then models[id]=nil end
  end
  local ok,err=M.save()
  if not ok then models[id]=old end
  return ok,err
end
function M.resetGlobal()
  M.load();local old=global;global=sanitized(nil,false)
  local ok,err=M.save()
  if not ok then global=old end
  return ok,err
end
-- The ambient VLua worker only owns these nine terrain-independent solver
-- knobs. Do not serialize any of the manual GELua terrain settings into VLua.
local workerFields={'springMultiplier','dampingMultiplier','springConversion',
  'dampingFrameLimit','dampingSpringCap','tractionSuspensionMultiplier',
  'antiDiveMultiplier','tireGroundSlopM','tireGroundMaxShiftM'}
-- Only a controlled Lua literal sent to the existing worker; never user source.
function M.workerLiteral()
  M.load()
  local function serialize(values)
    local entries={}
    for _,k in ipairs(workerFields) do
      local value=values[k]
      if value~=nil then entries[#entries+1]=k..'='..string.format('%.12g',value) end
    end
    return '{'..table.concat(entries,',')..'}'
  end
  local entries={}
  local keys={}
  for id in pairs(models) do keys[#keys+1]=id end
  table.sort(keys)
  for _,id in ipairs(keys) do
    entries[#entries+1]='['..string.format('%q',id)..']='..serialize(models[id])
  end
  return '{global='..serialize(global)..',models={'..table.concat(entries,',')..'}}'

end
return M
