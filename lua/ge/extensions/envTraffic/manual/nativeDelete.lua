-- Native menu notifications are evidence, never a deletion command by themselves.
-- Match the actual destroyed host and explicit completion within one GE turn.
local M={}
local TAG='EnvTraffic.NativeDelete'
local carrier=require('envTraffic/manual/controlCarrier')
local registry=require('envTraffic/manual/geLuaRegistry')
local selector,radial=false,false
local intent,outgoing,candidate,confirmed,selectorSnapshot
local ambiguous=false
local bulkContext,bulkPending
local function captureBulk()
  local player=be:getPlayerVehicleID(0)
  local host,kind,actor=carrier.binding()
  return {player=player,host=host,kind=host==player and kind or nil,actor=host==player and actor or nil}
end
local function trace(event,route,host,actor)
  log('I',TAG,event..' route='..tostring(route)..' host='..tostring(host)..' actor='..tostring(actor))
end
local function current()
  local host,kind,actor=carrier.binding()
  if host and kind=='gelua' and not carrier.isEntering() and be:getPlayerVehicleID(0)==host then
    local entry=registry.get(actor)
    if entry and entry.playerSelectable then
      return {host=host,actor=actor,wasFree=commands.isFreeCamera()}
    end
  end
end
function M.clear()
  selector,radial,ambiguous=false,false,false
  intent,outgoing,candidate,confirmed,selectorSnapshot=nil,nil,nil,nil,nil
  bulkContext,bulkPending=nil,nil
end
function M.selectorOpen(owner)
  if selector or not owner._pauseManageEnabled() then return end
  selector=true
  selectorSnapshot=current()
  bulkContext=captureBulk()
end
function M.selectorClose()
  if not selector then return end
  selector=false
  selectorSnapshot=nil
  -- Native navigate(play) or close can precede the explicit completion hook.
end
function M.route(owner,state)
  local isSelector=type(state)=='string' and (state=='menu.vehiclesnew' or
    state:match('^pause%.vehicleSelector$') or state:match('^pause%.vehicleSelector%.') or
    state:match('^pause%.vehicle%.vehicleSelector$') or state:match('^pause%.vehicle%.vehicleSelector%.') or
    state:match('^pause%.manageVehicles%.vehicleSelector$') or state:match('^pause%.manageVehicles%.vehicleSelector%.'))
  if isSelector then M.selectorOpen(owner) else M.selectorClose() end
end
function M.radialOpen(owner)
  if radial or not owner._pauseManageEnabled() then return end
  radial=true
end
function M.radialClose()
  if not radial then return end
  radial=false
end
function M.item(owner,item)
  if not radial or not owner._pauseManageEnabled() then return end
  intent=nil
  if not item or item.uniqueID~='removeVehicle' or item.enabled~=true or item.objID then return end
  -- The hook does not distinguish press from release. Only actual deletion and
  -- the native trackNewVeh completion can consume this short-lived intent.
  intent=current()
end
function M.switched(owner,oldId,newId,playerId)
  if not (selector or intent) or playerId~=0 or oldId==newId or not owner._pauseManageEnabled() then return end
  local host,kind,actor=carrier.binding()
  if selector then selectorSnapshot=nil end
  if host==oldId and kind=='gelua' and registry.get(actor) then
    outgoing={host=host,actor=actor,wasFree=commands.isFreeCamera()}
  end
end
function M.destroyed(owner,id)
  if not owner._mapActive or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return end
  -- Preserve the pre-existing post-destruction pause-tab hook even outside
  -- these two menus. For our new paths require primary single-player scope.
  local c=carrier.byNativeId(id)
  if not c and not (outgoing and outgoing.host==id) and not (intent and intent.host==id) then return end
  local _,kind,actor
  if c then _,kind,actor=c.binding() end
  local observed
  if owner._pauseManageEnabled() then
    if intent and intent.host==id then
      observed=intent
      observed.route='radial'
      intent=nil
    elseif selector then
      if outgoing and outgoing.host==id then observed=outgoing
      elseif c==carrier and kind=='gelua' and (be:getPlayerVehicleID(0)==id or (selectorSnapshot and selectorSnapshot.host==id)) then
        observed={host=id,actor=actor,wasFree=commands.isFreeCamera()}
        if selectorSnapshot and selectorSnapshot.host==id then observed.wasFree=selectorSnapshot.wasFree end
      end
      if observed then observed.route='selector' end
    end
  end
  if not observed and c and kind=='gelua' and registry.get(actor) then
    observed={host=id,actor=actor,route='vehicle_tab',wasFree=commands.isFreeCamera(),current=c==carrier and be:getPlayerVehicleID(0)==id}
  end
  if not observed or not registry.get(observed.actor) then
    return
  end
  if ambiguous then return end
  if candidate or confirmed then
    local previous=candidate or confirmed
    trace('AMBIGUOUS',previous.route,previous.host,previous.actor)
    candidate,confirmed=nil,nil
    ambiguous=true
    return
  end
  candidate=observed
  if selectorSnapshot and selectorSnapshot.host==id then selectorSnapshot=nil end
end
function M.confirm(route,id)
  local c=candidate
  if not c or c.route~=route or (id and c.host~=id) then
    return
  end
  candidate=nil
  if confirmed then
    trace('AMBIGUOUS_COMPLETION',route,c.host,c.actor)
    confirmed=nil
    return
  end
  confirmed=c
end
function M.bulk(route,owner)
  candidate,intent,outgoing,confirmed=nil,nil,nil,nil
  ambiguous=true
  if (route=='selector_others' or route=='selector_all') and owner and owner._pauseManageEnabled() and bulkContext then
    bulkPending=bulkContext
    bulkPending.route=route
    bulkContext=nil
    return
  end
  bulkContext=nil
  log('W',TAG,'BULK_UNSUPPORTED route='..route..' logicalActorsRemaining='..registry.count())
  if registry.count()>0 then
    ui_message('This native bulk deletion route could not be matched to a SAndreasNG session. Use Vehicles under SAndreasNG for bulk management.',8,'envTrafficNativeDeleteBulk')
  end
end
function M.invalidate(id)
  if candidate and candidate.host==id then candidate=nil end
  if confirmed and confirmed.host==id then confirmed=nil end
  if outgoing and outgoing.host==id then outgoing=nil end
  if intent and intent.host==id then intent=nil end
  if selectorSnapshot and selectorSnapshot.host==id then selectorSnapshot=nil end
end
function M.pending() return bulkPending~=nil or (not selector and bulkContext~=nil) or ambiguous or candidate~=nil or confirmed~=nil or outgoing~=nil or intent~=nil end
function M.advance(owner)
  local c=confirmed
  if candidate then trace('UNCONFIRMED',candidate.route,candidate.host,candidate.actor) end
  outgoing,intent,candidate,confirmed=nil,nil,nil,nil
  ambiguous=false
  local bulk=bulkPending
  bulkPending=nil
  if not selector then bulkContext=nil end
  if bulk then owner._completeNativeBulkDelete(bulk);return end
  if not c then return end
  owner._completeNativeDelete(c)
end
return M
