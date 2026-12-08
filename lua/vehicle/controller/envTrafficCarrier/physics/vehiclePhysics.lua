local physics=require("envTraffic/physics/landVehicle")("vehicle")
physics.resolveAtlasOverlapYaw=require("controller/envTrafficCarrier/physics/atlasYaw").resolveAtlasOverlapYaw
return physics
