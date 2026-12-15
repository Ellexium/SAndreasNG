local M={pauseMenuOpen=false}
local owner='envTraffic'
local maps={'EnvTrafficHeli','EnvTrafficPlane','EnvTrafficPlaneController','EnvTrafficHeliWeapons','EnvTrafficPlaneWeapons','EnvTrafficTank','EnvTrafficVehicleCycle','EnvTrafficCosmeticsGizmo'}
local allowed={}
local legacyOwner
local scopedMaps={EnvTrafficTank=true,EnvTrafficHeli=true,EnvTrafficPlane=true,EnvTrafficPlaneController=true,EnvTrafficHeliWeapons=true,EnvTrafficPlaneWeapons=true}
local weaponMaps={EnvTrafficHeliWeapons=true,EnvTrafficPlaneWeapons=true,EnvTrafficTank=true}
local function publish(name)
  local mask=0
  if not (M.pauseMenuOpen and weaponMaps[name]) then
    for player in pairs(allowed[name]) do mask=bit.bor(mask,bit.lshift(1,player)) end
  end
  local ok=core_input_actionFilter.setActionMapPlayerMask(owner,name,mask)
  log(ok and 'I' or 'E','EnvTraffic.OwnershipTrace','ACTION_MAP_MASK map='..name..' playerMask='..mask..' result='..tostring(ok))
end
local function setPushed(name,active)
  local map=scenetree.findObject(name..'ActionMap')
  if map then
    if active then map:push() else map:pop() end
  else log('E','EnvTraffic.OwnershipTrace','Missing scoped action map '..name) end
end
function M.setAllowed(name,player,enabled)
  local users=allowed[name]
  if (users[player]~=nil)==enabled then return end
  local wasActive=next(users)~=nil
  users[player]=enabled and true or nil
  -- Retain live vehicle ownership while the menu owns the physical inputs.
  if M.pauseMenuOpen and weaponMaps[name] then return end
  publish(name)
  local active=next(users)~=nil
  if scopedMaps[name] and wasActive~=active then setPushed(name,active) end
end
function M.setUiRoute(name)
  local paused=name=='pause' or (name~=nil and name:sub(1,6)=='pause.')
  if paused==M.pauseMenuOpen then return false end
  M.pauseMenuOpen=paused
  for map in pairs(weaponMaps) do
    if next(allowed[map]) then
      publish(map)
      setPushed(map,not paused)
    end
  end
  return paused
end
function M.setVehicle(player,entry)
  local kind=entry and entry.kind
  M.setAllowed('EnvTrafficHeli',player,kind=='helicopter')
  M.setAllowed('EnvTrafficPlane',player,kind=='plane' or kind=='hovercraft')
  M.setAllowed('EnvTrafficPlaneController',player,kind=='plane' or kind=='hovercraft')
  M.setAllowed('EnvTrafficHeliWeapons',player,kind=='helicopter')
  M.setAllowed('EnvTrafficPlaneWeapons',player,kind=='plane')
  M.setAllowed('EnvTrafficTank',player,kind=='car' and entry.instance.getTankFiringTransform()~=nil)
end
function M.setLegacyActive(name,enabled) M.setAllowed(name,legacyOwner,enabled) end
function M.apply(player)
  legacyOwner=player
  M.pauseMenuOpen=false
  for _,name in ipairs(maps) do allowed[name]={};publish(name) end
  -- Cycling is roster-scoped; cosmetics remains primary-owned.
  M.syncCycling()
  M.setLegacyActive('EnvTrafficCosmeticsGizmo',true)
end
function M.syncCycling()
  local users=allowed.EnvTrafficVehicleCycle
  local players=settings.getValue('multiseat') and core_multiseat.getJoinedPlayers() or {legacyOwner}
  local nextUsers={}
  for _,player in ipairs(players) do nextUsers[player]=true end
  if #players==0 then nextUsers[legacyOwner]=true end
  local changed=false
  for player in pairs(users) do if not nextUsers[player] then users[player]=nil;changed=true end end
  for player in pairs(nextUsers) do if not users[player] then users[player]=true;changed=true end end
  if changed then publish('EnvTrafficVehicleCycle') end
end
function M.trace(event)
  for _,name in ipairs(maps) do
    local map=scenetree.findObject(name..'ActionMap')
    log('I','EnvTraffic.OwnershipTrace','ACTION_MAP_STATE event='..event..' map='..name..' actual='..tostring(map and map.playerMask))
  end
end
function M.clear()
  for name in pairs(scopedMaps) do
    if allowed[name] and next(allowed[name]) and not (M.pauseMenuOpen and weaponMaps[name]) then
      setPushed(name,false)
    end
  end
  core_input_actionFilter.clearActionMapPlayerMasks(owner)
  M.pauseMenuOpen=false
end
return M
