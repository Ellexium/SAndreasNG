local M={}
local control=require('envTraffic/manual/controlCarrier')
local registry=require('envTraffic/manual/geLuaRegistry')
local catalog=require('envTraffic/catalog/catalog')
local resolver=require('envTraffic/catalog/nativeConfig')
local carConfigState=require('envTraffic/manual/carConfigState')
local native=require('envTraffic/manual/nativeVehicles')
local camera=require('envTraffic/manual/carrierCameraLifecycle')
local cycler=require('envTraffic/manual/vehicleCycler')
local TAG='EnvTraffic.SplitGround'
local lastMultiseat=settings.getValue('multiseat')==true
local pending=lastMultiseat
local ending=false
local baseHandoff
local entryCleanup
local committedReplacement=false
local frozen={}
local function trace(event,player,detail) log('I',TAG,event..' player='..player..' '..(detail or '')) end
function M.request() pending=true end
-- Compare the live native request with the actor, not a second ownership table.
local function matches(cfg,kind,actor)
  if not cfg or not cfg.selector then return true end
  local e=kind=='gelua' and registry.get(actor)
  return cfg.status=='resolved' and e and e.kind==cfg.kind and
    e.instance.getManagerStatus().model==cfg.model and
    (e.kind~='car' or e.instance.getCurrentVehiclePath()==cfg.descriptorPath)
end
function M.configurationChanged(id,c)
  if not settings.getValue('multiseat') then return false end
  local _,kind,actor=c.binding()
  return not matches(resolver.resolve(id),kind,actor)
end

function M.settingsApplied(changes,result)
  if not settings.getValue('multiseat') or result.success~=true or result.exitAfterApply then return false end
  if lastMultiseat then
    if not (changes.vehicleChanged or changes.rosterChanged) then return false end
    committedReplacement=true
    M.request()
    return true
  end
  local primary=control.playerIndex()
  local assigned=native.assignedVehicles()
  local vehicle=assigned[primary]
  if not vehicle then
    for _,player in ipairs(core_multiseat.getJoinedPlayers()) do
      if player==primary then
        log('E',TAG,'Initial cleanup skipped: committed primary vehicle is missing')
        return false
      end
    end
  end
  -- Preparation never auto-enters a vehicle; multiseat switch/destroy hooks
  -- leave the original primary binding intact until reconciliation.
  local host,kind,actor=control.binding()
  local keep=vehicle and vehicle:getJBeamFilename()=='envtrafficcontrol' and
    kind=='gelua' and host==vehicle:getID() and
    matches(resolver.resolve(host),kind,actor) and actor or nil
  local remove={}
  registry.each(function(e) if e.id~=keep then remove[#remove+1]=e.id end end)
  entryCleanup={keep=keep,remove=remove}
  M.request()
  return true
end
function M.settingsChanged()
  if (settings.getValue('multiseat')==true)~=lastMultiseat then M.request() end
end
function M.ownsActor(actor)
  local _,c=control.ownerOfActor(actor)
  return c~=nil and c~=control
end
local function stop(player,reason,teardown,keepAssignedHost,alreadyDestroyed,configurationChanged)
  local c=control.forPlayer(player)
  if not c or c==control then return end
  local host,_,actor=c.binding()
  local entry=registry.get(actor)
  local v=not alreadyDestroyed and host and be:getObjectByID(host)
  local replaced=v and v:getJBeamFilename()~='envtrafficcontrol'
  local retain=alreadyDestroyed or replaced or keepAssignedHost or
    (host and be:getPlayerVehicleID(control.playerIndex())==host) or native.occupiedByOther(host,player)
  trace('RELEASE',player,'carrier='..tostring(host)..' actor='..tostring(actor)..' reason='..reason..' retainHost='..tostring(retain))
  if retain and not (alreadyDestroyed or replaced or teardown or configurationChanged) then c.release() end
  if entry then entry.playerSelectable=true end
  control.remove(player,teardown,retain)
  camera.forget(player)
end
local function deleteHost(id)
  local v=be:getObjectByID(id)
  if not v then return end
  cycler.beginNativeDelete(id)
  spawn.takeLastSafeTeleportPose(id)
  v:delete()
  cycler.finishNativeDelete(id)
end
local function cancelBaseHandoff(reason)
  local request=baseHandoff
  if not request then return end
  baseHandoff=nil
  trace('BASE_HANDOFF_CANCELLED',control.playerIndex(),'candidate='..request.id..' reason='..reason)
  -- Never delete an occupied candidate after a failed native entry rollback.
  if be:getPlayerVehicleID(control.playerIndex())~=request.id then deleteHost(request.id) end
end
function M.baseHostReset(id)
  if not baseHandoff or baseHandoff.id~=id then return false end
  baseHandoff.reset=true
  return true
end
function M.stop(reason,teardown)
  if baseHandoff and not teardown then ending=true end
  cancelBaseHandoff(reason)
  pending=false
  entryCleanup=nil
  committedReplacement=false
  if teardown then ending=false;lastMultiseat=false end
  for player,c in control.each() do if c~=control then stop(player,reason,teardown) end end
  pending=false
end
function M.removedActor(id)
  local player,c=control.ownerOfActor(id)
  if c and c~=control then stop(player,'actor_removed',false) end
end
function M.destroyedHost(id)
  if baseHandoff and baseHandoff.id==id then
    baseHandoff=nil
    trace('BASE_HANDOFF_CANCELLED',control.playerIndex(),'candidate='..id..' reason=host_destroyed')
  end
  local c=control.byNativeId(id)
  if c then
    -- Native finalize deletes old hosts before publishing its successful commit.
    -- Keep the binding until reconciliation can distinguish replacement from loss.
    if c~=control and not (settings.getValue('multiseat') and
      (committedReplacement or core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive())) then
      stop(c.playerIndex(),'host_destroyed',true,true,true)
    end
    M.request()
  end
end
function M.nativeChanged(id)
  if not settings.getValue('multiseat') then return end
  for _,player in ipairs(core_multiseat.getJoinedPlayers()) do
    if be:getPlayerVehicleID(player)==id then M.request();return end
  end
  if control.byNativeId(id) then M.request() end
end
local function eligible(player,v)
  if not v or v:getJBeamFilename()~='envtrafficcontrol' then return false,'not_carrier' end
  local id=v:getID()
  local presence=gameplay_seatOccupants.getPlayerPresence(player)
  if not presence or presence.vehicleId~=id or (presence.permissionMode~='driver' and presence.permissionMode~='unrestricted') then
    return false,'no_native_driver_permission'
  end
  return true
end
-- Match the native persona at creation time, using the converter's paint
-- choices and the existing four-slot spawn contract. No live repaint loop.
local function personaColors(player,kind,def)
  local slots=def.paintSlots or {1,2}
  if #slots==0 then return end
  local persona=core_multiseat.getParticipant(player).persona
  local color=persona.color
  local r,g,b=color[1]*255,color[2]*255,color[3]*255
  local choices=kind=='car' and def.colorChoices or ((def.carcols or {}).colorChoices or {})
  local authoredOnly=kind=='car' and def.hybrid and def.hybrid.paintMode~='shared-staticshape-skin-v1'
  local best,bestScore
  local function distance(rgb)
    local dr,dg,db=rgb[1]-r,rgb[2]-g,rgb[3]-b
    return dr*dr+dg*dg+db*db
  end
  for _,choice in ipairs(choices) do
    local colors=kind=='car' and choice or choice.rgb
    if colors and colors[slots[1]] then
      local primary=distance(colors[slots[1]])
      if primary<=51*51 or authoredOnly then
        local score=3*primary
        for i=2,#slots do score=score+distance(colors[slots[i]] or colors[slots[1]]) end
        if not bestScore or score<bestScore then best,bestScore=colors,score end
      end
    end
  end
  if best then
    if authoredOnly then return best end
    local colors={}
    for i=1,4 do colors[i]=best[i] or best[slots[1]] end
    return colors
  end
  if authoredOnly then return end
  local rgb={math.floor(r+.5),math.floor(g+.5),math.floor(b+.5)}
  return {rgb,rgb,rgb,rgb}
end
-- Retained primary actors use the same paint choice as fresh copies.
local function repaintRetained(player,e)
  local instance=e.instance
  local def
  if e.kind=='car' then
    def=catalog.getDefinitionByPath(instance.getCurrentVehiclePath())
  else
    def=catalog.getVehicleMetadata(e.kind,instance.getManagerStatus().model)
  end
  if not def then
    trace('PERSONA_PAINT_FAILED',player,'actor='..e.id..' reason=missing_descriptor')
    return
  end
  local colors=personaColors(player,e.kind,def)
  if not colors then return end
  local ok,why=instance.applyPaintSelection(colors,instance.getPaintSelection().finish,true)
  trace(ok and 'PERSONA_PAINT_APPLIED' or 'PERSONA_PAINT_FAILED',player,
    'actor='..e.id..' reason='..tostring(why))
end
-- A new host receives a fresh actor, never the source actor's runtime state.
local function spawnForHost(player,v,selectable,source,cfg)
  local id=v:getID()
  local kind,model
  if cfg and cfg.selector then kind,model=cfg.kind,cfg.model
  else
    kind=source and source.kind or 'car'
    model=source and source.instance.getManagerStatus().model or 'admiral'
  end
  local config,selection,def
  if cfg and cfg.selector then
    if cfg.status~='resolved' then
      trace('ADOPTION_REJECTED',player,'carrier='..id..' reason='..cfg.status)
      return
    end
    source=nil
    if kind=='car' then
      def=catalog.getDefinitionByPath(cfg.descriptorPath)
      selection={path=cfg.descriptorPath}
    else
      def=catalog.getVehicleMetadata(kind,model)
      selection={model=model}
    end
  elseif source and kind=='car' then
    config=carConfigState.capture(source.instance,'Multiseat copy')
    config.licensePlate=nil -- Keep the fresh actor's own generated plate.
    def=catalog.getDefinitionByPath(config.vehicle.path)
    selection={path=config.vehicle.path,variant=config.vehicle.variant,extras=config.extras,
      customColors=config.paint.colors,customFinish=config.paint.finish}
  elseif source then
    def=catalog.getVehicleMetadata(kind,model)
    local paint=source.instance.getPaintSelection()
    selection={model=model,customColors=paint.colors,customFinish=paint.finish}
  else
    def=catalog.getDefinition(model)
    if def then selection={path=def.path} end
  end
  if not def then trace('ADOPTION_REJECTED',player,'carrier='..id..' reason=missing_descriptor model='..model);return end
  if settings.getValue('multiseatAutomaticColor',true)==true then
    local colors=personaColors(player,kind,def)
    if colors then
      selection.customColors=colors
      if config then config.paint.colors=colors;config.paint.paintjob=nil end
    end
  end
  local p,f=v:getPosition(),v:getDirectionVector()
  trace('ADOPTION_BEGIN',player,string.format('carrier=%d model=%s source=%s pos=%.3f,%.3f,%.3f',id,model,tostring(source and source.id),p.x,p.y,p.z))
  local ok,actor=registry.spawn(kind,selection,{pos=p,forward=f},true,selectable,true)
  if not ok then trace('ADOPTION_FAILED',player,'carrier='..id..' reason='..tostring(actor));return end
  local entry=registry.get(actor)
  if config then
    local applied,why=carConfigState.applyToFresh(entry.instance,config)
    if applied then applied,why=registry.placeAt(actor,entry.instance.getResetPose()) end
    if not applied then
      registry.remove(actor)
      trace('ADOPTION_FAILED',player,'carrier='..id..' source='..source.id..' reason='..tostring(why))
      return
    end
  end
  entry.splitSessionOwned=true
  return entry
end
local function adopt(player,v,ready,retainedActor,source,registerActor,cfg)
  local id=v:getID()
  if be:getPlayerVehicleID(player)~=id then return end
  local ok,why=ready()
  if not ok then trace('ADOPTION_REJECTED',player,'carrier='..id..' reason='..tostring(why));return end
  local actor=retainedActor
  local entry=actor and registry.get(actor)
  if entry and control.ownerOfActor(actor) then entry=nil end
  local created=not entry
  if created then
    entry=spawnForHost(player,v,false,source,cfg)
    if not entry then return end
    actor=entry.id
  else
    entry.playerSelectable=false
    trace('ADOPTION_TRANSFER',player,'carrier='..id..' actor='..actor)
  end
  local c=control.create(player)
  c.adoptSelected(v)
  local bound,reason=c.enter(entry,false)
  if not bound then
    c.release()
    control.remove(player,true,true)
    if created then registry.remove(actor) else entry.playerSelectable=true end
    trace('ADOPTION_FAILED',player,'carrier='..id..' reason='..tostring(reason));return
  end
  M.syncGround(c,entry)
  if created then registerActor(actor) end
  camera.enter(player)
  trace('ADOPTION_END',player,'carrier='..id..' actor='..actor)
  c.traceState('LOCAL_PLAYER_READY')
end
function M.advance(ready,primaryHandoff,retirePrimary,syncPrimary,deleteActor,registerActor)
  if not pending then return end
  if core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then return end
  pending=false
  local primary=control.playerIndex()
  local multiseat=settings.getValue('multiseat')==true
  ending=not multiseat and (ending or lastMultiseat)
  lastMultiseat=multiseat
  local starting=multiseat and entryCleanup
  entryCleanup=nil
  local replacing=multiseat and committedReplacement
  committedReplacement=false
  local roster=multiseat and core_multiseat.getJoinedPlayers() or {}
  local assigned=multiseat and native.assignedVehicles() or {}
  local assignedHosts,retained,joined,configs={},{},{},{}
  for _,player in ipairs(roster) do joined[player]=true end
  local primaryVehicle
  if multiseat then primaryVehicle=assigned[primary] else primaryVehicle=be:getPlayerVehicle(primary) end
  local primaryHost=primaryVehicle and primaryVehicle:getID()
  if primaryHost then assignedHosts[primaryHost]=primaryVehicle end
  for _,player in ipairs(roster) do
    local v=assigned[player]
    if v then
      local id=v:getID()
      assignedHosts[id]=v
      configs[id]=resolver.resolve(id)
    end
  end
  if starting then
    local host,kind,actor=control.binding()
    local keep=starting.keep
    if host and (host~=primaryHost or not matches(configs[host],kind,actor) or
      (kind~='traffic' and (not keep or actor~=keep))) then
      retirePrimary(assignedHosts[host]~=nil,not matches(configs[host],kind,actor))
    end
    trace('SESSION_ENTRY',primary,'carrier='..tostring(primaryHost)..' retainedActor='..tostring(keep)..' remove='..#starting.remove)
    for _,id in ipairs(starting.remove) do
      if registry.get(id) then
        local ok,why=deleteActor(id)
        log(ok and 'I' or 'W',TAG,'ENTRY_CLEANUP actor='..id..' result='..tostring(ok)..' reason='..tostring(why))
      end
    end
    -- A newly selected carrier represents a new vehicle, not an invitation
    -- to bind the nearest surviving freeroam actor.
    if primaryVehicle and primaryVehicle:getJBeamFilename()=='envtrafficcontrol' and not control.byNativeId(primaryHost) and be:getPlayerVehicleID(primary)==primaryHost then
      local ok,why=ready()
      if ok then
        local e=spawnForHost(primary,primaryVehicle,true,nil,configs[primaryHost])
        if e then
          registerActor(e.id)
          primaryHandoff(primaryHost,e.id)
        end
      else trace('ADOPTION_REJECTED',primary,'carrier='..primaryHost..' reason='..tostring(why)) end
    end
  end
  -- Release the primary compatibility object before another player adopts
  -- its native host, or before it adopts a different secondary host.
  local remove={}
  local function assignedCarrier(host)
    local v=assignedHosts[host]
    return v and v:getJBeamFilename()=='envtrafficcontrol'
  end
  local function changedConfig(host,kind,actor)
    return multiseat and not matches(configs[host],kind,actor)
  end
  -- Live Replace Current preserves the native ID and does not emit a staged
  -- settings commit. The assigned object's new model proves replacement.
  local function convertedHost(host)
    return multiseat and assignedHosts[host] and not assignedCarrier(host)
  end
  local function queueReplaced(player,host,kind,actor)
    local changed=changedConfig(host,kind,actor)
    if assignedCarrier(host) and not changed then return end
    local converted=convertedHost(host)
    if converted or changed then
      -- The replacement inherits the control carrier's unusable flag until adoption.
      assignedHosts[host].playerUsable=true
    end
    if kind~='gelua' or not actor then return end
    local v=assigned[player]
    local nextConfig=v and configs[v:getID()]
    if changed or converted or (multiseat and not assignedHosts[host] and nextConfig and nextConfig.selector) or
      (replacing and not assignedHosts[host]) then
      remove[#remove+1]=actor
      return true
    end
  end
  local oldHost,oldKind,oldActor=control.binding()
  local incoming=primaryHost and control.byNativeId(primaryHost)
  local primaryRetiredActor
  local primaryChanged=changedConfig(oldHost,oldKind,oldActor)
  if oldHost and (oldHost~=primaryHost or primaryChanged or convertedHost(oldHost) or (replacing and not assignedCarrier(oldHost))) and
    (multiseat or ending or assignedHosts[oldHost] or (incoming and incoming~=control)) then
    local removeActor=queueReplaced(primary,oldHost,oldKind,oldActor)
    if multiseat and not assignedHosts[oldHost] then native.leaveObsoleteHost(oldHost,assigned,roster) end
    local actor=retirePrimary(assignedHosts[oldHost]~=nil,primaryChanged)
    if not assignedHosts[oldHost] and not removeActor then primaryRetiredActor=actor end
    local e=actor and registry.get(actor)
    if assignedCarrier(oldHost) and not removeActor and e and not control.ownerOfActor(actor) then
      retained[oldHost]=actor
    end
  end
  -- Release every obsolete owner before adopting replacements. Keep a host
  -- assigned to any joined player even when its old owner is no longer seated.
  for player,c in control.each() do
    if c~=control then
      local host,kind,actor=c.binding()
      local v=joined[player] and assigned[player]
      local changed=changedConfig(host,kind,actor)
      if not v or v:getID()~=host or v:getJBeamFilename()~='envtrafficcontrol' or changed then
        local removeActor=queueReplaced(player,host,kind,actor)
        if host and assignedCarrier(host) and actor and not removeActor then retained[host]=actor end
        if multiseat and host and not assignedHosts[host] then native.leaveObsoleteHost(host,assigned,roster) end
        stop(player,'assignment_changed',false,assignedHosts[host]~=nil,false,changed)
      end
    end
  end
  -- All old bindings are released before using the normal actor deletion path.
  -- Ordinary seat changes do not invalidate a carrier. Same-ID model
  -- replacement and committed roster changes are the retirement boundaries.
  -- A surviving player index can belong to a different persona after compaction.
  for _,id in ipairs(remove) do
    if registry.get(id) and not control.ownerOfActor(id) then
      local ok,why=deleteActor(id)
      log(ok and 'I' or 'W',TAG,'CONFIG_REPLACEMENT_CLEANUP actor='..id..' result='..tostring(ok)..' reason='..tostring(why))
    end
  end
  if primaryHost and retained[primaryHost] then
    local actor=retained[primaryHost]
    retained[primaryHost]=nil
    trace('PRIMARY_HANDOFF',primary,'carrier='..primaryHost..' actor='..actor)
    primaryHandoff(primaryHost,actor)
  elseif not starting and multiseat and primaryVehicle and primaryVehicle:getJBeamFilename()=='envtrafficcontrol' and
    be:getPlayerVehicleID(primary)==primaryHost and not control.byNativeId(primaryHost) then
    local cfg=configs[primaryHost]
    if cfg and cfg.selector then
      local ok,why=ready()
      if ok then
        local e=spawnForHost(primary,primaryVehicle,true,nil,cfg)
        if e then registerActor(e.id);primaryHandoff(primaryHost,e.id) end
      else trace('ADOPTION_REJECTED',primary,'carrier='..primaryHost..' reason='..tostring(why)) end
    else
      primaryHandoff(primaryHost,primaryRetiredActor)
    end
  end
  local source
  if starting then
    source=starting.keep and registry.get(starting.keep)
  else
    local host,kind,id=control.binding()
    if kind=='gelua' and host==primaryHost and be:getPlayerVehicleID(primary)==host then
      source=registry.get(id)
    end
  end
  for _,player in ipairs(roster) do
    local v=assigned[player]
    if v and v:getJBeamFilename()=='envtrafficcontrol' and be:getPlayerVehicleID(player)==v:getID() then
      local id=v:getID()
      local c=control.forPlayer(player)
      if player~=primary and not c and not control.byNativeId(id) then
        local presence=gameplay_seatOccupants.getPlayerPresence(player)
        if not presence or presence.vehicleId~=id or presence.permissionMode=='passenger' then
          native.enterPresence(player,v,'unrestricted')
        end
      end
      local ok,why=eligible(player,v)
      if not ok then trace('ADOPTION_REJECTED',player,'carrier='..id..' reason='..why)
      elseif not c and not control.byNativeId(id) then adopt(player,v,ready,retained[id],source,registerActor,configs[id]) end
    end
  end
  if starting and source and settings.getValue('multiseatAutomaticColor',true)==true then
    repaintRetained(primary,source)
  end
  -- Native presence is authoritative. Repair a seatless carrier's default
  -- unrestricted mode if native switching bypassed our explicit entry action.
  if multiseat then
    for _,player in ipairs(roster) do
      local host=be:getPlayerVehicleID(player)
      local c=control.byNativeId(host)
      if c then
        local mode=c.playerIndex()==player and 'unrestricted' or 'passenger'
        local p=gameplay_seatOccupants.getPlayerPresence(player)
        if not p or p.vehicleId~=host or p.permissionMode~=mode then
          local ok,why=native.enterPresence(player,be:getObjectByID(host),mode)
          trace('PRESENCE_RECONCILE',player,'carrier='..host..' mode='..mode..' result='..tostring(ok)..' reason='..tostring(why))
        end
      end
    end
    for player,c in control.each() do
      local active=c.syncDriverPresence()
      if c==control then
        if active~=nil then syncPrimary(active) end
      elseif active then
        M.syncGround(c,c.controlledEntry(registry))
      end
    end
  elseif ending then
    local active=control.syncDriverPresence()
    if active~=nil then syncPrimary(active) end
  end
end
function M.syncGround(c,e)
  local kind=e.kind
  if kind=='car' or kind=='boat' then c.ground().sync(kind,e.id,e.instance,nil)
  else c.ground().sync('off',nil,nil,nil) end
end
-- Only after the native transaction and any primary carrier handoff complete.
function M.cleanupEndedSession(deleteActor,retirePrimary,transferBase,dt)
  if not ending and not baseHandoff then return end
  if settings.getValue('multiseat') then
    cancelBaseHandoff('split_screen_reentered')
    return
  end
  if core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() or pending then return end
  if baseHandoff then
    local request=baseHandoff
    local host=control.binding()
    if host~=request.old or not resolver.isSelector(host) then
      cancelBaseHandoff('source_changed');return
    end
    if not request.reset then
      request.age=request.age+dt
      if request.age>15 then cancelBaseHandoff('initial_reset_timeout') end
      return
    end
    local v=be:getObjectByID(request.id)
    if not v then cancelBaseHandoff('candidate_missing');return end
    baseHandoff=nil
    local ok,why=transferBase(v)
    if not ok then
      baseHandoff=request;cancelBaseHandoff(tostring(why));return
    end
    deleteHost(request.old)
    trace('BASE_HANDOFF_COMPLETE',control.playerIndex(),'old='..request.old..' base='..request.id)
    camera.recenterPrimaryOrbit()
    return
  end
  if not ending then return end
  ending=false
  local remove={}
  registry.each(function(e)
    if e.splitSessionOwned then
      if control.controlledEntry(registry)==e then
        e.splitSessionOwned=nil
        trace('SESSION_PROMOTE',control.playerIndex(),'actor='..e.id)
      else remove[#remove+1]=e.id end
    end
  end)
  for _,id in ipairs(remove) do
    local _,owner=control.ownerOfActor(id)
    if owner==control then retirePrimary(false) end
    local ok,why=deleteActor(id)
    log(ok and 'I' or 'W',TAG,'SESSION_CLEANUP actor='..id..' result='..tostring(ok)..' reason='..tostring(why))
  end
  local host=control.binding()
  if resolver.isSelector(host) then
    local v,why=control.createBaseHost()
    if not v then
      log('E',TAG,'BASE_HANDOFF_FAILED old='..host..' reason='..tostring(why))
      camera.recenterPrimaryOrbit()
      return
    end
    baseHandoff={old=host,id=v:getID(),age=0,reset=false}
    trace('BASE_HANDOFF_WAIT_RESET',control.playerIndex(),'old='..host..' candidate='..baseHandoff.id)
  else
    camera.recenterPrimaryOrbit()
  end
end
function M.update(dt,realDt,fleet)
  for _,c in control.each() do
    if c~=control then
      if c.controlledEntry(registry) then c.ground().tick(dt) end
      c.follow(realDt,registry,fleet)
    end
  end
end
function M.present(fleet)
  for _,c in control.each() do
    if c~=control then c.followPresentation(registry,fleet);c.ground().hornRender() end
  end
end
function M.frozenIds()
  for id in pairs(frozen) do frozen[id]=nil end
  for _,c in control.each() do
    if c~=control then local id=c.frozenGELuaId();if id then frozen[id]=true end end
  end
  return frozen
end
function M.cameraTarget(player,vehicleId)
  if be:getPlayerVehicleID(player)~=vehicleId then return end
  local c=control.byNativeId(vehicleId)
  if not c then return end
  local _,kind,id=c.binding()
  local e=kind=='gelua' and registry.get(id)
  if e then return e.instance.getCameraTarget(true) end
end
return M
