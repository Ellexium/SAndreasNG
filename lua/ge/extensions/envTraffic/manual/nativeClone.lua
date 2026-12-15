-- Hook-only native clone conversion. No menu callbacks replaced.
local M={}
local carrier=require('envTraffic/manual/controlCarrier')
local registry=require('envTraffic/manual/geLuaRegistry')
local resolver=require('envTraffic/catalog/nativeConfig')
local cycler=require('envTraffic/manual/vehicleCycler')
local TAG='EnvTraffic.NativeClone'
local pending
local serial=0
local function report(p,event,detail,level)
  log(level or 'I',TAG,string.format('%s request=%d sourceHost=%s sourceActor=%s temporary=%s %s',
    event,p.serial,tostring(p.host),tostring(p.actor),tostring(p.candidate),detail or ''))
end
local function abort(p,reason)
  if pending==p then pending=nil end
  report(p,'ABORT',reason,'W')
  ui_message('SAndreasNG native clone not converted: '..reason,5,'envTrafficNativeClone')
end
function M.active() return pending~=nil end
function M.handles(id)
  return pending~=nil and id~=nil and (pending.candidate==id or pending.switchId==id or pending.loaderId==id)
end
function M.clear(reason)
  if pending then report(pending,'CANCEL',reason,'W');pending=nil end
end
local function exactBase(id)
  local cfg=resolver.resolve(id)
  return cfg and cfg.status=='base' and not cfg.selector
end
function M.begin(owner)
  if pending then
    -- An overlapping native clone has no correlation token. Do not guess.
    abort(pending,'overlapping clone request')
    return
  end
  if not owner._pauseManageEnabled() or not owner._pauseManageReady() then return end
  local host,kind,actor=carrier.binding()
  local entry=carrier.controlledEntry(registry)
  if kind~='gelua' or not entry or entry.id~=actor or not entry.playerSelectable then return end
  if not host or be:getPlayerVehicleID(0)~=host or not exactBase(host) then
    log('W',TAG,'SKIPPED source is not the owned active base.pc carrier')
    return
  end
  serial=serial+1
  local p={serial=serial,host=host,actor=actor,entry=entry,existing={},age=0}
  -- Snapshot native IDs once, only on a genuine logical cloning request.
  for i=0,be:getObjectCount()-1 do
    local v=be:getObject(i)
    if v then p.existing[v:getID()]=true end
  end
  local called,plan,why=xpcall(function() return owner._captureLogicalClone(entry) end,debug.traceback)
  if not called or not plan then
    abort(p,'capture failed: '..tostring(called and why or plan))
    return
  end
  p.plan=plan
  pending=p
  report(p,'REQUEST','native onPlayerVehicleCloned kind='..entry.kind)
end
-- Loader callback precedes vehicleSpawned and auto-entry on both 0.40 builds.
-- Correlate the fresh ID before the completed spawn is published.
function M.loading(id)
  local p=pending
  if not p or p.candidate then return end
  if p.loaderId==id then return end
  if p.loaderId or p.existing[id] or (p.switchId and p.switchId~=id) then
    abort(p,'unexpected loader id='..tostring(id))
    return
  end
  local v=be:getObjectByID(id)
  local model=v and v:getJBeamFilename()
  if model and model~='' and model~='envtrafficcontrol' then
    abort(p,'unrelated loader id='..tostring(id))
    return
  end
  p.loaderId=id
end
-- Accept only the first fresh matching spawn from the native request.
-- The native clone hook supplies no new ID; never infer by spatial proximity.
function M.spawned(id,cfg)
  local p=pending
  if not p then return false end
  if p.candidate then return p.candidate==id end
  if p.existing[id] or p.loaderId~=id or (p.switchId and p.switchId~=id) or not cfg or cfg.selector
    or (cfg.status~='base' and cfg.status~='bundle_unavailable' and cfg.status~='no_selector_metadata') then
    abort(p,'unexpected first spawn id='..tostring(id)..' config='..tostring(cfg and cfg.status))
    return false
  end
  p.candidate=id
  -- Native loader checks the autoEnterVehicle field *after* vehicleSpawned.
  -- Suppress only this confirmed base clone, preserving the original owner.
  if cfg.status=='base' and be:getPlayerVehicleID(0)==p.host then
    local v=be:getObjectByID(id)
    if v and v:getJBeamFilename()=='envtrafficcontrol' then
      local ok,err=pcall(function() v:setDynDataFieldbyName('autoEnterVehicle',0,'false') end)
      p.suppressed=ok and v.autoEnterVehicle=='false'
      if not p.suppressed then report(p,'AUTO_ENTRY_NOT_SUPPRESSED',tostring(err),'W') end
    end
  end
  return true
end
function M.switched(oldId,newId)
  local p=pending
  if not p then return false end
  if newId==p.candidate and p.candidate and (oldId==p.host or oldId==newId) then
    p.switchId=newId;return true
  end
  -- BeamNG may announce selection before the spawn callback. Do not claim an
  -- existing or incompatible object. An unknown object is only a hint until
  -- the first matching spawn arrives.
  if not p.candidate and oldId==p.host and newId and newId>0 and not p.existing[newId] and (not p.loaderId or p.loaderId==newId) then
    local v=be:getObjectByID(newId)
    if not v or v:getJBeamFilename()=='envtrafficcontrol' then
      p.switchId=newId
      return v~=nil
    end
  end
  if newId~=p.host then abort(p,'selection changed to '..tostring(newId)) end
  return false
end
function M.controllerReady(id)
  local p=pending
  if p and M.handles(id) then
    p.readyId=id
    return true
  end
  return false
end
function M.destroyed(id)
  local p=pending
  if p and (id==p.host or M.handles(id)) then abort(p,'source or temporary host destroyed: '..id) end
end
function M.replaced(id)
  local p=pending
  if p and (id==p.host or M.handles(id)) then abort(p,'source or temporary host replaced: '..id) end
end
local function retireTemporary(p)
  local id=p.candidate
  if be:getPlayerVehicleID(0)==id or carrier.byNativeId(id) or not exactBase(id) then
    return false,'temporary host is occupied, owned, or no longer base.pc'
  end
  local v=be:getObjectByID(id)
  if not v then return false,'temporary host disappeared' end
  cycler.beginNativeDelete(id)
  local ok,why=xpcall(function()
    spawn.takeLastSafeTeleportPose(id)
    v:delete()
  end,debug.traceback)
  cycler.finishNativeDelete(id)
  if not ok then return false,why end
  return true
end
local function commit(owner,p)
  -- Clear before native hooks can reenter during audio creation or selection.
  pending=nil
  local called,ok,newId=xpcall(function() return owner._createLogicalClone(p.plan) end,debug.traceback)
  if not called or not ok then
    local why=tostring(called and newId or ok)
    report(p,'CREATE_FAILED',why,'E')
    -- A confirmed temporary carrier may be retired only after restoring the
    -- original owner successfully. Never remove the original logical actor.
    local restored,selected=xpcall(function() return owner.geLuaSelect(p.actor) end,debug.traceback)
    if restored and selected and be:getPlayerVehicleID(0)==p.host then
      local retired,err=retireTemporary(p)
      if not retired then report(p,'TEMP_RETAINED',tostring(err),'W') end
    end
    abort(p,'logical spawn failed; see log')
    return
  end
  local entered,selected,why=xpcall(function() return owner.geLuaSelect(newId) end,debug.traceback)
  local host,kind,target=carrier.binding()
  if not entered or not selected or host~=p.host or kind~='gelua' or target~=newId
      or be:getPlayerVehicleID(0)~=p.host then
    report(p,'TEMP_RETAINED','newActor='..newId..' handoff='..tostring(entered and why or selected),'W')
    abort(p,'logical clone created but carrier handoff not confirmed')
    return
  end
  local retired,err=retireTemporary(p)
  if not retired then abort(p,'logical clone created but temporary carrier retained: '..tostring(err));return end
  report(p,'COMPLETE','newActor='..newId..' retainedHost='..host)
  extensions.hook('trackNewVeh')
  guihooks.trigger('EnvTrafficManageRosterChanged','clone')
end
function M.advance(owner,dt)
  local p=pending
  if not p then return end
  if not owner._pauseManageEnabled() then abort(p,'management scope changed');return end
  local host,kind,target=carrier.binding()
  if host~=p.host or (kind~=nil and (kind~='gelua' or target~=p.actor)) or registry.get(p.actor)~=p.entry then
    abort(p,'source ownership changed')
    return p.candidate or p.switchId
  end
  if not p.candidate and not p.loaderId then
    abort(p,'no matching native loader/spawn before next GE update')
    return p.switchId
  end
  p.age=p.age+dt
  if p.age>4 then
    abort(p,'temporary carrier readiness/selection timeout ready='..tostring(p.readyId)..' selected='..tostring(be:getPlayerVehicleID(0)))
    if p.candidate and be:getPlayerVehicleID(0)==p.candidate and exactBase(p.host) and registry.get(p.actor)==p.entry then
      local restored,ok=xpcall(function() return owner.geLuaSelect(p.actor) end,debug.traceback)
      report(p,'TIMEOUT_RESTORE_SOURCE','ok='..tostring(restored and ok),'W')
      if not restored or not ok then return p.candidate end
    end
    return
  end
  if not p.candidate or p.readyId~=p.candidate then return end
  local selected=be:getPlayerVehicleID(0)
  local entered=selected==p.candidate and p.switchId==p.candidate
  local retained=selected==p.host and p.suppressed and kind=='gelua' and target==p.actor
  if not entered and not retained then return end
  if not exactBase(p.candidate) or not exactBase(p.host) or carrier.byNativeId(p.candidate) then
    abort(p,'temporary or original carrier identity changed')
    return p.candidate
  end
  local called,err=xpcall(function() commit(owner,p) end,debug.traceback)
  if not called then abort(p,'conversion error: '..tostring(err)) end
end
return M
