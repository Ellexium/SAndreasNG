-- User tunables for the two independent plate pendulums.
local storage=require('envTraffic/config/storage')
local M={}
local file='envtraffic_license_plate_pendulum.json'
local fields={
  gravity={1,0,3},
  mass={0.35,0.05,3},
  inertia={3,0.5,12},
  damping={0.025,0,0.25},
  friction={0.0015,0,0.04},
  aerodynamicDrag={1.2,0,3},
  windExposure={0.18,0,1},
  pivotAcceleration={1,0,3},
  maxAngle={145,45,179},
  maxSpeed={12,1,30},
}
local cfg
local function init()
  if cfg then return cfg end
  local saved=storage.readSetting(file) or {}
  cfg={front={},rear={}}
  for _,side in ipairs({'front','rear'}) do
    local values=type(saved[side])=='table' and saved[side] or {}
    for name,spec in pairs(fields) do
      local v=values[name]
      if type(v)~='number' or v~=v or v==math.huge or v==-math.huge then
        v=(name=='windExposure' and side=='front' and 0.35) or (name=='maxAngle' and (side=='front' and 50.2164001 or 56.7728996)) or spec[1]
      end
      cfg[side][name]=math.max(spec[2],math.min(spec[3],v))
    end
  end
  return cfg
end
function M.get() return init() end
function M.set(side,name,value)
  local spec=fields[name]
  if not spec or (side~='front' and side~='rear') or type(value)~='number' or
    value~=value or value==math.huge or value==-math.huge then
    return false,'Invalid plate physics parameter'
  end
  local values=init()[side]
  local old=values[name]
  values[name]=math.max(spec[2],math.min(spec[3],value))
  local ok,err=storage.writeSetting(file,cfg)
  if not ok then values[name]=old end
  return ok,err
end
function M.reset(side)
  if side~='front' and side~='rear' then return false,'Invalid plate side' end
  local old=init()[side]
  local values={}
  for key,spec in pairs(fields) do values[key]=spec[1] end
  if side=='front' then values.windExposure=0.35 end
  values.maxAngle=side=='front' and 50.2164001 or 56.7728996
  cfg[side]=values
  local ok,err=storage.writeSetting(file,cfg)
  if not ok then cfg[side]=old end
  return ok,err
end
return M
