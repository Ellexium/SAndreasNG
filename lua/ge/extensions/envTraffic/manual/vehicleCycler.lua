-- One selection history for native JBeam and manually spawned GELua vehicles.
-- The VLua fleet and all internal carriers are never cycling candidates.
local M={}
local native=require('envTraffic/manual/nativeVehicles')
local registry=require('envTraffic/manual/geLuaRegistry')
local carrier=require('envTraffic/manual/controlCarrier')
local entries={}
local positions={}
local revision=0
local activateNative=nil
local activateGeLua=nil
local focused=nil
local activeMap=false
local mapError=nil
local startAttempted=false
local explicitDelete=nil
local lastError=nil
local MAP='EnvTrafficVehicleCycleActionMap'

local function token(kind,id)
  return kind..':'..tostring(id)
end
local function valid(kind,id)
  if kind=='gelua' then return registry.get(id)~=nil end
  return be~=nil and native.find(id)~=nil
end
local function eligible(item)
  return item.kind~='gelua' or registry.get(item.id).playerSelectable
end
local function add(kind,id)
  id=tonumber(id)
  if not id or not valid(kind,id) then return false end
  local key=token(kind,id)
  if positions[key] then return true end
  entries[#entries+1]={kind=kind,id=id,key=key}
  positions[key]=#entries
  revision=revision+1
  return true
end
local function remove(kind,id)
  local key=token(kind,id)
  local at=positions[key]
  if not at then return end
  table.remove(entries,at)
  positions[key]=nil
  revision=revision+1
  if focused==key then focused=nil end
  for i=at,#entries do positions[entries[i].key]=i end
end
local function reconcile()
  -- Vehicle hooks record new spawns. A reconciliation also covers native cars
  -- that existed before EnvTraffic loaded or lacked an early spawn callback.
  if be and be.getObjectCount and be.getPlayerVehicle then
    for _,row in ipairs(native.list()) do add('native',row.id) end
  end
  for _,row in ipairs(registry.list()) do add('gelua',row.id) end
  for i=#entries,1,-1 do
    local item=entries[i]
    if not valid(item.kind,item.id) then remove(item.kind,item.id) end
  end
end
local function current()
  if carrier.isSelected() then
    local selected=registry.selected()
    if selected then return token('gelua',selected.id) end
  end
  local v=be and be:getPlayerVehicle(0)
  if v and native.find(v:getID()) then return token('native',v:getID()) end
  return nil
end
local function focus(kind,id)
  if valid(kind,id) then focused=token(kind,id) end
end
function M.configure(callbacks)
  assert(type(callbacks)=='table' and type(callbacks.native)=='function' and
    type(callbacks.gelua)=='function','Vehicle cycler needs two selection callbacks')
  activateNative=callbacks.native
  activateGeLua=callbacks.gelua
  reconcile()
  local now=current()
  if now then focused=now end
end
function M.reconcile() reconcile() end
function M.revision() return revision end
-- Public Vehicle Manager inventory in spawn order; gameplay actors remain in the registry.
function M.list()
  local result={}
  for i=1,#entries do
    local e=entries[i]
    if e.kind=='gelua' then
      local owned=registry.get(e.id)
      if owned.playerSelectable then
        result[#result+1]={kind=e.kind,id=e.id,vehicleClass=owned.kind,
          playerSelectable=owned.playerSelectable,model=owned.instance.getManagerStatus().model}
      end
    else
      result[#result+1]={kind=e.kind,id=e.id}
    end
  end
  return result
end
function M.registerNative(id) return add('native',id) end
function M.nativeChanged(id)
  add('native',id)
  revision=revision+1
end
function M.registerGeLua(id) return add('gelua',id) end
function M.noteFocus(kind,id) focus(kind,id) end
function M.notePlayer()
  local now=current()
  if focused and focused:match('^native:') and focused~=now then
    local oldId=tonumber(focused:match('^native:(%d+)$'))
    -- BeamNG may switch to another car before dispatching onVehicleDestroyed.
    -- Hold the outgoing identity until deletion can choose our spawn-order fallback.
    if oldId and not native.find(oldId) then return end
  end
  if now then focused=now end
end
local function use(item)
  if not item then return false,'no eligible vehicle available' end
  local ok,reason
  if item.kind=='native' then ok,reason=activateNative(item.id)
  else ok,reason=activateGeLua(item.id) end
  if ok then focus(item.kind,item.id);lastError=nil
  else lastError=tostring(reason);log('E','EnvTraffic.VehicleCycler',lastError) end
  return ok,reason
end
function M.cycle(direction,skipCurrent)
  reconcile()
  if #entries==0 then return false,'no playable BeamNG or GELua vehicles' end
  local key=current() or focused
  local index=positions[key] or (direction and direction<0 and 1 or 0)
  local step=direction and direction<0 and -1 or 1
  for _=1,#entries do
    index=(index-1+step+#entries)%#entries+1
    local candidate=entries[index]
    if eligible(candidate) and (not skipCurrent or candidate.key~=key) then return use(candidate) end
  end
  return false,skipCurrent and 'no other playable vehicle available' or 'no playable BeamNG or GELua vehicles'
end
function M.fallback(kind,id)
  local at=positions[token(kind,id)]
  if not at then return nil end
  -- Prefer the most recently spawned surviving vehicle BEFORE this one.
  for i=at-1,1,-1 do
    local candidate=entries[i]
    if valid(candidate.kind,candidate.id) and eligible(candidate) then return {kind=candidate.kind,id=candidate.id} end
  end
  -- If the earliest vehicle was deleted, wrap to the latest surviving one.
  for i=#entries,at+1,-1 do
    local candidate=entries[i]
    if valid(candidate.kind,candidate.id) and eligible(candidate) then return {kind=candidate.kind,id=candidate.id} end
  end
end
function M.activate(item)
  if not item then return false,'no previously spawned playable vehicle remains' end
  return use(item)
end
function M.beginNativeDelete(id)
  assert(not explicitDelete,'Nested native deletion is unsupported')
  explicitDelete=tonumber(id)
end
function M.finishNativeDelete(id)
  assert(explicitDelete==tonumber(id),'Native deletion completion ID mismatch')
  explicitDelete=nil
  remove('native',id)
end
function M.nativeDestroyed(id,suppressFallback)
  id=tonumber(id)
  local key=token('native',id)
  local wasFocused=focused==key
  local fallback=wasFocused and not suppressFallback and M.fallback('native',id) or nil
  remove('native',id)
  if not wasFocused or explicitDelete==id then return end
  -- Override the game's automatic freecam/first-native fallback, if any.
  if fallback then use(fallback) end
end
function M.geluaRemoved(id)
  remove('gelua',id)
end
function M.start()
  if activeMap then return true end
  local actionMap=scenetree and scenetree.findObject and scenetree.findObject(MAP)
  if not actionMap then
    if not startAttempted then
      mapError=MAP..' missing. Check EnvTraffic input bindings and restart BeamNG.'
      log('E','EnvTraffic.VehicleCycler',mapError)
    end
    startAttempted=true
    return false,mapError
  end
  actionMap:push()
  activeMap=true
  startAttempted=true
  mapError=nil
  return true
end
function M.stop()
  if activeMap then
    local actionMap=scenetree and scenetree.findObject and scenetree.findObject(MAP)
    if not actionMap then error(MAP..' disappeared before deactivation') end
    actionMap:pop()
  end
  activeMap=false
end
function M.reset()
  M.stop()
  entries={};positions={};focused=nil;revision=revision+1
  explicitDelete=nil;startAttempted=false;mapError=nil;lastError=nil
end
function M.status()
  return {active=activeMap,count=#entries,focused=focused,error=mapError or lastError}
end
return M
