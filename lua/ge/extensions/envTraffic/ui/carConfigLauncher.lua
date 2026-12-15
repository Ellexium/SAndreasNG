-- Native parts-application hook consumes a geometry-free command slot before merge.
-- Only a pending, user-triggered transaction survives between engine callbacks.
local M={}
local SLOT='envtraffic_customize_car'
local PART='envtraffic_customize_car_open'
local CONFIG_ROUTE='pause.vehicle.configurationcombined'
local DESTINATION='pause.vehicle'
local TAG='EnvTraffic.CarConfig'
local function route()
  local entry=ui_router.getCurrent()
  return entry and entry.request.name
end
local function fail(reason)
  M.pending=nil
  log('W',TAG,'OPEN_FAILED '..reason)
  ui_message('Vehicle Config: '..reason..'. Open it manually under SAndreasNG.',5,'sangCarConfig')
end
function M.begin(tree,respawn,host,actor,player)
  if not host or respawn==false or route()~=CONFIG_ROUTE then return false end
  local slot=type(tree)=='table' and type(tree.children)=='table' and tree.children[SLOT]
  if type(slot)~='table' or slot.chosenPartName~=PART then return false end
  -- Native PartsBranch uses the empty string for None. This table is passed
  -- directly into mergeConfig after the hook; the command is never installed.
  slot.chosenPartName=''
  slot.children=nil
  if M.pending and M.pending.host==host and M.pending.actor==actor then return true end
  M.pending={host=host,actor=actor,player=player,phase='reset',age=0}
  log('I',TAG,'TRIGGER host='..host..' actor='..actor..' player='..player)
  return true
end
function M.reset(id,kind,actor,initial)
  local pending=M.pending
  if not pending or pending.phase~='reset' or pending.host~=id then return false end
  -- Native Apply can release the logical binding before the base host's initial reset.
  if not ((kind=='gelua' and actor==pending.actor) or (kind==nil and initial)) then return false end
  pending.phase='ready'
  log('I',TAG,'CARRIER_RESET host='..id..' actor='..pending.actor)
  return true
end
function M.advance(dt,enabled,host,kind,actor,selected,activeId,actorExists)
  local pending=M.pending
  if not pending then return end
  pending.age=pending.age+dt
  if not enabled or not actorExists or host~=pending.host or
    (activeId and activeId>=0 and activeId~=pending.host) or
    (kind and (kind~='gelua' or actor~=pending.actor)) then fail('Vehicle changed');return end
  if pending.age>10 then fail('Native configuration transition timed out');return end
  if pending.phase=='ready' and kind=='gelua' and selected and activeId==pending.host then
    if route()~=CONFIG_ROUTE then M.clear();return end
    pending.phase='navigate'
    local result=ui_router.navigate(DESTINATION)
    if not result or result.success~=true then fail('Native navigation declined') end
  end
end
function M.routeChanged(state)
  local pending=M.pending
  if not pending then return end
  if pending.phase=='navigate' and state==DESTINATION then
    local actor=pending.actor
    M.pending=nil
    guihooks.trigger('EnvTrafficOpenCarConfig',{actor=actor,player=pending.player})
    log('I',TAG,'OPEN_REQUEST actor='..actor)
  elseif state~=CONFIG_ROUTE then M.clear() end
end
function M.clear() M.pending=nil end
return M
