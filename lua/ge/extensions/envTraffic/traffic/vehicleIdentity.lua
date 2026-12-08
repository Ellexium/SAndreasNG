-- Identity of a physical BeamNG vehicle is its immutable instance ID,
-- never whether a camera/player currently owns it. EnvTraffic agents have
-- separate positive fleet IDs, so the compact worker wire uses negative IDs.
local M={}
function M.key(beamngId)
  local id=tonumber(beamngId)
  return id and ('native:'..tostring(id)) or nil
end
function M.wire(beamngId)
  local id=tonumber(beamngId)
  return id and (-100000-id) or nil
end
-- Only used when decoding the old worker/player sentinel into a *physical*
-- obstruction. An unrelated EnvTraffic fleet ID is never converted.
function M.solverId(value)
  if value=='player' then return -1 end
  if type(value)=='string' then
    local native=value:match('^native:(%d+)$')
    if native then return M.wire(native) end
    local number=tonumber(value)
    if number then return number end
  end
  return value
end
function M.canonical(value,playerProxy)
  if value=='player' or value==-1 then
    return playerProxy and playerProxy.nativeId and M.key(playerProxy.nativeId) or value
  end
  if type(value)=='number' and value<=-100000 then
    return M.key(-100000-value) or value
  end
  return value
end
return M
