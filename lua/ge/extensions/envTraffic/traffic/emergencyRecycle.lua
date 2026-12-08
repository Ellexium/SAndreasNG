-- Fail-safe classifier used by the GE population manager for every awake ambient car.
-- GTA solver moveSpeed is world m/s divided by 50.
-- No camera, proximity, collision-owner or player-interaction exemptions.
local M={}
local GTA_TO_MPS=50
local MAX_MPS=300/3.6
local MAX_SPEED_SQ=(MAX_MPS/GTA_TO_MPS)^2
local function finite(n)
  return type(n)=='number' and n==n and n~=math.huge and n~=-math.huge
end
function M.reason(state)
  if not state then return nil end
  local v=state.moveSpeed
  if not v then return nil end -- no velocity sample yet; no false positives at spawn
  local x,y,z=v.x,v.y,v.z
  if not finite(x) or not finite(y) or not finite(z) then return 'invalid_velocity' end
  if x*x+y*y+z*z>=MAX_SPEED_SQ then return 'overspeed' end
  return nil
end
M.maximumSpeedKmh=300
return M
