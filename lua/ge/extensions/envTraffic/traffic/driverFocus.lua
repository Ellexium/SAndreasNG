-- V183.6 single source of truth for player-relative EnvTraffic ranges.
-- Camera position remains separate for visual LOD, lighting and native audio.
-- No scene scans, raycasts, or table allocations in the hot focus path.
local M={}
local provider=nil
function M.setProvider(fn)
  provider=(type(fn)=='function') and fn
end
function M.active()
  if not provider then return nil end
  local ok,body,kind=pcall(provider)
  if ok and body and body.state and body.state.pos and body.state.forward then
    return body,kind
  end
  return nil
end
function M.position()
  local active,kind=M.active()
  if active then return active.state.pos,kind end
  local veh=be and be:getPlayerVehicle(0)
  if veh then
    local ok,p=pcall(function() return veh:getPosition() end)
    if ok and p then return p,'native player' end
  end
  return nil,'none'
end
return M
