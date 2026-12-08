local M={}
local storage=require('envTraffic/config/storage')
local FILE='destruction_vfx.json'
local specs={
  fireEnabled={'boolean',true},smokeEnabled={'boolean',true},
  fireEmissive={'boolean',true},
  projectileImpactEnabled={'boolean',true},projectileExpiryEnabled={'boolean',false},
  impactFollowVehicle={'boolean',true},
  fireLightEnabled={'boolean',true},
  fireLightRadius={'number',7,1,30},fireLightIntensity={'number',1800,100,16000},
  fireLightRed={'number',1,0,1},fireLightGreen={'number',0.61,0,1},
  fireLightBlue={'number',0.17,0,1},
  fireLightFlicker={'number',0.17,0,0.8},
  fireSize={'number',5.44000006,0.2,6},smokeSize={'number',3.53999996,0.2,8},
  fireDensity={'number',1.52999997,0,3},smokeDensity={'number',1.27999997,0,3},
  fireRise={'number',4,0.1,4},smokeRise={'number',1,0.1,4},
  smokeDarkness={'number',0.899999976,0.1,1},smokeOpacity={'number',0.620000005,0.05,1},
  aircraftSmokeEnabled={'boolean',true},
  aircraftSmokeSize={'number',7.71999979,0.2,8},aircraftSmokeDensity={'number',1.86000001,0,3},
  aircraftSmokeRise={'number',1,0.1,4},
  aircraftSmokeDarkness={'number',0.85,0.1,1},aircraftSmokeOpacity={'number',0.959999979,0.05,1},
  aircraftSmokeLifetime={'number',2800,500,8000},
  carSmokeEnabled={'boolean',true},
  carBonnetEmitterCount={'number',4,1,10},
  carBonnetDensity={'number',1,0,3},carBonnetSize={'number',1,0.2,8},
  carBonnetRise={'number',1,0.1,4},carBonnetDarkness={'number',0.85,0.1,1},
  carBonnetOpacity={'number',0.55,0.05,1},carBonnetLifetime={'number',2800,500,8000},
  carBonnetOffsetX={'number',0,-1,1},carBonnetOffsetY={'number',0,-1,1},
  carBonnetOffsetZ={'number',-0.1,-1,1},
  carEngineDensity={'number',1.11000001,0,3},carEngineSize={'number',2.01999998,0.2,8},
  carEngineRise={'number',1,0.1,4},carEngineDarkness={'number',0.85,0.1,1},
  carEngineOpacity={'number',0.680000007,0.05,1},carEngineLifetime={'number',2800,500,8000},
  carEngineOffsetX={'number',0,-1,1},carEngineOffsetY={'number',0,-1,1},
  carEngineOffsetZ={'number',0,-1,1},
  carSmokeEngineAngle={'number',35,5,90},
  duration={'number',30,0.5,30},drawDistance={'number',200,20,600},
}
local values,loaded,dirty={},false,false
local clock,saveAt=0,0
local lastError
local function validate(key,value)
  local s=specs[key]
  if not s then return nil end
  if s[1]=='boolean' then return type(value)=='boolean' and value or (value==false and false) end
  if type(value)~='number' or value~=value or value==math.huge or value==-math.huge then return nil end
  return math.max(s[3],math.min(s[4],value))
end
function M.get()
  if not loaded then
    loaded=true
    local saved=storage.readSetting(FILE)
    for key,s in pairs(specs) do
      local v=saved and validate(key,saved[key])
      if v==nil then v=s[2] end
        values[key]=v
    end
  end
  return values
end
function M.snapshot()
  local copy={}
  for k,v in pairs(M.get()) do copy[k]=v end
  copy.savePending=dirty;copy.saveError=lastError
  return copy
end
function M.set(key,value)
  local v=validate(key,value)
  if v==nil then return false,'Unknown or invalid destruction VFX setting' end
  if M.get()[key]==v then return true end
  values[key]=v;dirty=true;saveAt=clock+0.4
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
  clock=clock+math.max(0,math.min(dt or 0,0.2))
  if dirty and clock>=saveAt then M.flush() end
end
function M.reset()
  for k,s in pairs(specs) do M.get()[k]=s[2] end
  dirty=true
  return M.flush()
end
return M
