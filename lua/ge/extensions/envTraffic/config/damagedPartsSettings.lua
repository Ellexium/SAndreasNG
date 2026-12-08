-- Physical damage thresholds. Independent from collision audio tuning.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='damaged_parts.json'
local specs={
  windshieldImpulseNs={'number',1300,100,12000},
  windshieldSpeed={'number',4.2,0.5,30},
  windshieldFrontalChance={'number',0.45,0,1},
  windshieldFrontalImpulseNs={'number',7000,7000,120000},
  windshieldFrontalSpeed={'number',3.0,0.5,30},
}
local categories={'door','hood','trunk','bumper','fender','spoiler','other'}
for _,kind in ipairs(categories) do
  local prefix='closure_'..kind..'_'
  specs[prefix..'enabled']={'number',1,0,1}
  specs[prefix..'mode']={'number',2,0,3} -- 0 impulse, 1 speed, 2 both, 3 either
  specs[prefix..'impulse']={'number',kind=='door' and 1800 or (kind=='bumper' and 314 or 2300),100,30000}
  specs[prefix..'speed']={'number',kind=='door' and 5.5 or 7,0.5,45}
  specs[prefix..'hits']={'number',kind=='bumper' and 2 or 3,1,12}
  specs[prefix..'damageDetachChance']={'number',0,0,1} -- chance per visual-damage-level contact episode
  specs[prefix..'tank']={'number',1,0,1}
  for _,source in ipairs({'world','native','gelua','ambient'}) do
    specs[prefix..source]={'number',1,0,1}
  end
  specs[prefix..'hinge']={'number',1,0,1}
  specs[prefix..'hingeStrain']={'number',3.5,1,12}
end
specs.closure_tankRadius={'number',1.2,0.15,4}
specs.closure_tankMaxParts={'number',2,1,8}
specs.closure_tankInstant={'number',1,0,1}
specs.closure_tankKick={'number',7,0,25}
local values={}
local loaded,dirty=false,false
local clock,saveAt=0,0
local lastError=nil
local function valid(key,value)
  local spec=specs[key]
  if not spec or type(value)~='number' or value~=value or value==math.huge or value==-math.huge then return nil end
  return math.max(spec[3],math.min(spec[4],value))
end
function M.load()
  if loaded then return values end
  loaded=true
  local saved=storage.readSetting(FILE)
  local old=not saved and storage.readSetting('collision_audio.json') or nil
  for key,spec in pairs(specs) do
    local value=saved and saved[key]
    if value==nil and old then value=old[key] end
    local v=valid(key,value)
    if v==nil then v=spec[2] end
    values[key]=v
  end
  if old then dirty=true;saveAt=clock+0.45 end
  return values
end
function M.get() return M.load() end
function M.closureType(id)
  local v=tostring(id or ''):lower()
  if v:find('door',1,true) then return 'door' end
  if v:find('bonnet',1,true) or v:find('hood',1,true) then return 'hood' end
  if v:find('boot',1,true) or v:find('trunk',1,true) or v:find('tailgate',1,true) then return 'trunk' end
  if v:find('bumper',1,true) or v:find('bump',1,true) then return 'bumper' end
  if v:find('fender',1,true) or v:find('wing',1,true) then return 'fender' end
  if v:find('spoiler',1,true) then return 'spoiler' end
  return 'other'
end
function M.qualifies(kind,impulse,speed)
  local cfg=M.get();local prefix='closure_'..kind..'_'
  if cfg[prefix..'enabled']<0.5 then return false end
  local imp=(tonumber(impulse) or 0)>=cfg[prefix..'impulse']
  local vel=(tonumber(speed) or 0)>=cfg[prefix..'speed']
  local mode=math.floor(cfg[prefix..'mode']+0.5)
  return mode==0 and imp or mode==1 and vel or mode==2 and imp and vel or mode==3 and (imp or vel)
end
function M.snapshot()
  M.load()
  local t={}
  for k,v in pairs(values) do t[k]=v end
  t.savePending=dirty;t.saveError=lastError
  return t
end
function M.set(key,value)
  M.load()
  local v=valid(key,value)
  if v==nil then return false,'Invalid damage setting' end
  if values[key]==v then return true end
  values[key]=v;dirty=true;saveAt=clock+0.45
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
  clock=clock+math.max(0,math.min(tonumber(dt) or 0,0.2))
  if dirty and clock>=saveAt then M.flush() end
end
function M.resetDefaults()
  M.load()
  for k,spec in pairs(specs) do values[k]=spec[2] end
  dirty=true
  return M.flush()
end
return M
