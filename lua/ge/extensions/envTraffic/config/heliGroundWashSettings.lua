-- Independent terrain rotor-wash settings: dirt, dusty dirt, sand.
-- Persisted separately from the existing vegetation wind and water-spray ring.
local M={}
local storage=require('envTraffic/config/storage')
local FILE='envtraffic_heli_ground_wash.json'
local defaults={enabled=true,count=16,distanceM=130,radiusScale=1.51999998,heightScale=1.92999995,strength=1,
  profiles={
    dirt={enabled=true,r=0.6,g=0.43,b=0.3,size=2,density=1,lifetimeS=1.6,launchSpeed=2.5,gravity=0.15,drag=1.25},
    dust={enabled=true,r=0.73,g=0.64,b=0.51,size=2.6,density=1.4,lifetimeS=2.1,launchSpeed=2.8,gravity=0.1,drag=1.45},
    sand={enabled=true,r=0.89,g=0.79,b=0.58,size=2.4,density=1.2,lifetimeS=1.8,launchSpeed=2.7,gravity=0.22,drag=1.35},
  }}
local ranges={distanceM={10,500},radiusScale={.2,4},heightScale={.1,5},strength={0,10},
  r={0,1},g={0,1},b={0,1},size={0,50},density={0,10},lifetimeS={.05,20},
  launchSpeed={0,30},gravity={0,10},drag={0,15}}
local cfg,revision= nil,0
local function normalize(k,value)
  if k=='enabled' then if type(value)=='boolean' then return value end;return nil end
  if type(value)~='number' or value~=value or value==math.huge or value==-math.huge then return nil end
  if k=='count' then
    if value>=0 and value%1==0 and value<=200 then return value end
    return nil
  end
  local r=ranges[k]
  if not r then return nil end
  if value<r[1] or value>r[2] then return nil end
  return value
end
local function copyDefaults()
  local out={}
  for k,v in pairs(defaults) do
    if k~='profiles' then out[k]=v end
  end
  out.profiles={}
  for kind,profile in pairs(defaults.profiles) do
    local row={}
    for k,v in pairs(profile) do row[k]=v end
    out.profiles[kind]=row
  end
  return out
end
function M.get()
  if cfg then return cfg end
  cfg=copyDefaults()
  local saved=storage.readSetting(FILE)
  if type(saved)=='table' then
    for k in pairs(cfg) do
      if k~='profiles' then
        local n=normalize(k,saved[k])
        if n~=nil then cfg[k]=n end
      end
    end
    if type(saved.profiles)=='table' then
      for kind,row in pairs(cfg.profiles) do
        local src=saved.profiles[kind]
        if type(src)=='table' then
          for k in pairs(row) do
            local n=normalize(k,src[k])
            if n~=nil then row[k]=n end
          end
        end
      end
    end
  end
  return cfg
end
function M.revision() M.get();return revision end
function M.set(kind,k,value)
  local c=M.get()
  local target
  if kind=='global' then
    if defaults[k]==nil or k=='profiles' then return false,'Unknown ground rotor setting' end
    target=c
  else
    target=c.profiles[kind]
    if not target or defaults.profiles[kind][k]==nil then return false,'Unknown ground rotor material setting' end
  end
  local n=normalize(k,value)
  if n==nil then return false,'Ground rotor value out of range' end
  if target[k]==n then return true end
  local old=target[k]
  target[k]=n
  local ok,err=storage.writeSetting(FILE,c)
  if not ok then target[k]=old;return false,err end
  revision=revision+1
  return true
end
return M
