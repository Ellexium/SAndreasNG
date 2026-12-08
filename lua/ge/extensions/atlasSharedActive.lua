local atlas=require('atlasShared/vehicleAtlas')
local M={}
function M.onVehicleActiveChanged(vehicleId,active)
  atlas.onVehicleActiveChanged(vehicleId,active)
end
return M
