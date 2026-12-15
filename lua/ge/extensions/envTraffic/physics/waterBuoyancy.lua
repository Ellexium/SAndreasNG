-- Terra is the only owner of GE-side water queries.
local M={}
local terra=require('envTraffic/bridge/terraEnvironment')
local buoyancy=require('envTraffic/physics/waterBuoyancyCore')
local forces=require('envTraffic/physics/geRuntime')
local max=math.max
local function finite(v) return type(v)=='number' and v==v and v~=math.huge and v~=-math.huge end
local function waterHeight(x,y,z)
  return terra.waterWaveSurfaceAt(x,y,z)
end
function M.apply(state,vehicle,gtaDt)
  return buoyancy.apply(state,vehicle,gtaDt,waterHeight,forces)
end
function M.sample(state,vehicle)
  return buoyancy.sample(state,vehicle,waterHeight)
end
return M
