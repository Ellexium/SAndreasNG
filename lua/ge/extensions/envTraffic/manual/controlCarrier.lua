-- Existing primary-player callers retain their interface during migration.
-- All additional hosts use the same constructor and player-keyed collection.
local factory=require('envTraffic/manual/controlCarrierInstance')
local ground=require('envTraffic/manual/groundControls')
local primary=factory.new(0,ground)
local carriers={[primary.playerIndex()]=primary}
function primary.byNativeId(vehicleId)
  for _,c in pairs(carriers) do if c.contains(vehicleId) then return c end end
end
function primary.forPlayer(player) return carriers[player] end
function primary.each() return pairs(carriers) end
function primary.create(player)
  assert(not carriers[player],'Control carrier already exists for player '..player)
  local c=factory.new(player,ground.new(player))
  carriers[player]=c
  return c
end
function primary.remove(player,skipNativeExit,retainHost)
  local c=carriers[player]
  if not c then return end
  assert(c~=primary,'Primary compatibility owner must use its existing teardown')
  carriers[player]=nil
  c.ground().dispose()
  c.destroy(skipNativeExit,retainHost)
end
function primary.ownerOfActor(actor)
  for player,c in pairs(carriers) do
    local _,kind,id=c.binding()
    if kind=='gelua' and id==actor then return player,c end
  end
end
return primary
