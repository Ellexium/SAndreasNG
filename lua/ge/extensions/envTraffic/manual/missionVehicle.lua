local M={}
local helpers={envtrafficcarrier=true,envtrafficaudio=true,envtrafficcontrol=true}
local session
local serial=0
local logging=false
local TAG='EnvTraffic.MissionTransition'

function M.setLogging(value) logging=value==true end
function M.getLogging() return logging end
function M.trace(event,fmt,...)
  if not logging then return end
  local prefix=session and ('session='..session.serial..' mission='..session.missionId..' phase='..session.phase) or 'no session'
  log('I',TAG,prefix..' '..event..(fmt and (' '..string.format(fmt,...)) or ''))
end

function M.begin(mission,settings,control)
  if mission.background or (session and session.phase~='outro' and session.phase~='exit') then return end
  local traffic=mission.setupModules and mission.setupModules.traffic
  local useTraffic=settings and settings.setupModuleTraffic
  if useTraffic==nil and traffic then useTraffic=traffic.useTraffic end
  serial=serial+1
  local keepTraffic=not not (traffic and traffic.usePrevTraffic and useTraffic)
  if session then
    session.previousKeepTraffic=session.keepTraffic
    session.serial=serial;session.missionId=mission.id;session.mission=mission
    session.phase='starting';session.keepTraffic=keepTraffic
    session.startCarrierId=session.carrierId
    session.actorsResolved=nil;session.retainedId=nil;session.rebind=nil
    session.actorSetupKnown=nil;session.cleanupModule=nil;session.actorsFinal=nil;session.pendingActorId=nil
    session.activationIssued=nil;session.warned=nil
    for _,host in pairs(session.hosts) do host.sent=nil;host.ack=nil end
    return session
  end
  session={serial=serial,missionId=mission.id,mission=mission,hosts={},heldHosts={},phase='starting',keepTraffic=keepTraffic}
  guihooks.trigger('EnvTrafficTrafficChanged')
  if control.selected and control.targetKind=='gelua' and control.targetId then
    session.carrierId=control.id
    session.startCarrierId=control.id
    session.id=control.targetId
    session.initialFree=commands.isFreeCamera()
    session.initialCamera=not session.initialFree and core_camera.getActiveCamName() or nil
    local carrier=be:getObjectByID(control.id)
    if carrier then
      session.playerUsable=carrier.playerUsable
      carrier.playerUsable=true
    end
  end
  if logging then M.trace('begin','carrier=%s target=gelua:%s keepTraffic=%s',tostring(session.carrierId),tostring(session.id),tostring(session.keepTraffic)) end
  return session
end

-- A flowgraph Mission Cleanup node may override the manager's initial stash
-- after onAnyMissionChanged. Discover it once, then observe its own completion.
function M.resolveActors(started,missionId)
  if not session or session.actorsFinal or (session.phase~='starting' and session.phase~='running') or (missionId and missionId~=session.missionId) then return end
  local mission=session.mission
  local setup=mission.setupData
  local starting=mission._startingInfo
  if not starting or not setup or not setup._hasStashedVehicles or setup._stashVehicleIds then return end
  if not session.actorSetupKnown and (started or session.phase=='running') then
    session.actorSetupKnown=true
    if session.id and mission.mgr then
      for node in mission.mgr:allNodes() do
        if node.nodeType=='mission/preClean' then
          session.cleanupModule=mission.mgr.modules.mission
          break
        end
      end
    end
  end
  local waiting=not session.actorSetupKnown or (session.cleanupModule and not session.cleanupModule.processed)
  local retained,pending
  local id=session.startCarrierId
  if session.id and id and starting.vehId==id then
    local stashed=setup.stashedVehicles[id]
    if stashed~=true then
      retained=session.id
    elseif waiting and be:getPlayerVehicleID(0)==id then
      -- A temporary native deactivation is not permission to release the actor.
      retained=session.id
      pending=session.id
    elseif not waiting and not session.cleanupModule and not mission.setupModules.vehicles.enabled then
      local v=be:getObjectByID(id)
      if v and v:getActive() and be:getPlayerVehicleID(0)==id then retained=session.id end
    end
  end
  local first=not session.actorsResolved
  local changed=first or session.retainedId~=retained
  local resumed=session.pendingActorId~=nil and pending==nil and retained~=nil
  session.retainedId=retained
  session.pendingActorId=pending
  session.actorsResolved=true
  session.actorsFinal=not waiting or not session.id
  if changed or resumed then return session,first,changed,resumed end
end
function M.pendingActorId() return session and session.pendingActorId end
function M.holdActorHost(id)
  local host=id and session.hosts[id]
  if host then session.heldHosts[id]=host;session.hosts[id]=nil end
end
function M.releaseActorHost(id)
  local host=id and session.heldHosts[id]
  if host then
    session.heldHosts[id]=nil;session.hosts[id]=host
    session.hostsParked=true;session.activationIssued=nil
  end
end
function M.discardsPlacement(id)
  return session and id~=nil and session.actorsResolved and session.id==id and (session.retainedId~=id or session.pendingActorId==id)
end
function M.parkHosts()
  local player=be:getPlayerVehicle(0)
  local playerId=player and player:getID()
  for i=0,be:getObjectCount()-1 do
    local vehicle=be:getObject(i)
    if vehicle and vehicle:getID()~=playerId and vehicle:getActive() then
      local model=vehicle:getJBeamFilename()
      if helpers[model] then session.hosts[vehicle:getID()]={model=model} end
    end
  end
  session.hostsParked=next(session.hosts)~=nil
  for id,host in pairs(session.hosts) do
    local vehicle=be:getObjectByID(id)
    if vehicle then
      if logging then M.trace('park.before','id=%d model=%s',id,host.model) end
      vehicle:setActive(0)
      if logging then M.trace('park.after','id=%d',id) end
    end
  end
end

-- Activation and the VM barrier deliberately occur on different updates.
local function advanceHosts(dt)
  if not session.hostsParked then return true end
  if not session.activationIssued then
    session.activationIssued=true
    session.wait=0
    for id,host in pairs(session.hosts) do
      local vehicle=be:getObjectByID(id)
      if vehicle and vehicle:getJBeamFilename()==host.model then
        if logging then M.trace('activate.before','id=%d model=%s',id,host.model) end
        if not vehicle:getActive() then vehicle:setActive(1) end
        if logging then M.trace('activate.after','id=%d',id) end
      end
    end
    return false
  end
  local waiting=false
  for id,host in pairs(session.hosts) do
    local vehicle=be:getObjectByID(id)
    if not vehicle or vehicle:getJBeamFilename()~=host.model then
      if logging then M.trace('host.removed','id=%d model=%s',id,host.model) end
      session.hosts[id]=nil
    elseif not host.ack or not vehicle:getActive() then
      waiting=true
      if vehicle:getActive() and not host.sent then
        host.sent=true
        if logging then M.trace('host.barrier.sent','id=%d',id) end
        vehicle:queueLuaCommand(string.format("obj:queueGameEngineLua('if envTraffic then envTraffic._missionHostReady(%d,%d) end')",session.serial,id))
      end
    end
  end
  if waiting then
    session.wait=session.wait+dt
    if session.wait>=5 and not session.warned then
      session.warned=true
      log('W',TAG,'Waiting for native helper VLua acknowledgement; helper updates remain suspended')
      if logging then
        for id,host in pairs(session.hosts) do
          if not host.ack then M.trace('host.waiting','id=%d model=%s',id,host.model) end
        end
      end
    end
    return false
  end
  session.hosts={}
  session.hostsParked=false
  if logging then M.trace('hosts.ready') end
  return true
end

function M.hostReady(token,id)
  local host=session and session.serial==token and session.hosts[id]
  if not host or not host.sent or host.ack then return end
  host.ack=true
  if logging then M.trace('host.barrier.ack','id=%d model=%s',id,host.model) end
end

function M.active() return session~=nil end
function M.hostsParked() return session and session.hostsParked end
function M.ownsCarrier(id) return session and id~=nil and session.carrierId==id end
function M.keepsTraffic() return session and session.keepTraffic end

-- Native construction clears the no-auto-entry flag after each spawn.
-- Preserve the drag mission's non-playable racer designation on reconstruction.
function M.preventDragOpponentEntry(id)
  if not session or not session.carrierId or session.phase=='exit' then return end
  local carrierId=session.carrierId
  if id==carrierId or be:getPlayerVehicleID(0)~=carrierId then return end
  local drag=gameplay_drag_core
  if not drag then return end
  local data=drag.getData()
  if not data or data.context~='activity' or not data.racers then return end
  local racer,player=data.racers[id],data.racers[carrierId]
  if not racer or racer.isPlayable~=false or racer.vehicleRemoved or not player or player.isPlayable~=true or player.vehicleRemoved then return end
  if gameplay_missions_missionManager.getForegroundMissionId()~=session.missionId then return end
  local mission=gameplay_missions_missions.getMissionById(session.missionId)
  if not mission or mission.missionType~='dragStripRace' then return end
  local vehicle=be:getObjectByID(id)
  if not vehicle then return end
  local previous=vehicle.autoEnterVehicle
  if previous=='false' then return end
  vehicle:setDynDataFieldbyName('autoEnterVehicle',0,'false')
  if logging then log('I','EnvTraffic.DragEntryGuard',string.format('suppressed auto-entry mission=%s player=%d opponent=%d playable=false previous=%q',session.missionId,carrierId,id,tostring(previous))) end
end

function M.beginOutro(missionId)
  if not session or session.phase=='outro' or session.phase=='exit' or session.missionId~=missionId then return end
  session.phase='outro'
  if logging then M.trace('outro.begin','player=%s camera=%s free=%s',tostring(be:getPlayerVehicleID(0)),tostring((core_camera.getActiveCamName())),tostring((commands.isFreeCamera()))) end
  return session
end

function M.outro()
  return session and (session.phase=='outro' or session.phase=='exit') and session or nil
end

function M.started(missionId)
  if not session or session.missionId~=missionId then return end
  local wasOutro=session.phase=='outro' or session.phase=='exit'
  session.phase='running'
  session.exitStep=nil
  session.freezePending=nil
  session.freezeAck=nil
  session.restored=nil
  session.targetWait=nil
  session.targetWarned=nil
  if logging then M.trace('mission.started','retry=%s',tostring(wasOutro)) end
  return session,wasOutro
end

function M.requestRebind(id)
  if not session or not session.id or not id or be:getPlayerVehicleID(0)~=id then return false end
  if session.phase~='exit' and (M.discardsPlacement(session.id) or (not session.actorsResolved and id~=session.startCarrierId)) then return false end
  local carrier=be:getObjectByID(id)
  if not carrier or carrier:getJBeamFilename()~='envtrafficcontrol' then return false end
  if session.carrierId~=id then
    local old=be:getObjectByID(session.carrierId)
    if old and old:getJBeamFilename()=='envtrafficcontrol' then old.playerUsable=session.playerUsable end
    session.carrierId=id
    if logging then M.trace('carrier.replaced','id=%d',id) end
  end
  carrier.playerUsable=true
  session.rebind=true
  return true
end

function M.resumeCamera(previous,instance)
  local camera,free=previous.initialCamera,previous.initialFree
  if instance then
    -- Native mission cleanup has finished. Preserve its vehicle camera before
    -- attaching the logical target, not the mission's temporary outro camera.
    local nativeFree=commands.isFreeCamera()
    local nativeCamera=core_camera.getActiveCamName()
    if not nativeFree and nativeCamera and not core_camera.getActiveGlobalCameraName() then
      camera,free=nativeCamera,false
    end
    if logging then M.trace('camera.handback','native=%s free=%s restore=%s restoreFree=%s',tostring(nativeCamera),tostring(nativeFree),tostring(camera),tostring(free)) end
    local ok,why=instance.setCameraEnabled(true)
    if not ok then log('W',TAG,'Mission camera attachment failed: '..tostring(why)) end
  end
  if free then
    if not commands.isFreeCamera() then commands.setFreeCamera() end
    return
  end
  if not camera or camera=='path' then return end
  if commands.isFreeCamera() then commands.setGameCamera() end
  if core_camera.getActiveCamName()~=camera then core_camera.setByName(0,camera,true) end
end

-- Only one exit operation is admitted per update, after rechecking native task ownership.
function M.poll(dt,control)
  if not session then return end
  local manager=gameplay_missions_missionManager
  local busy=manager.getForegroundMissionId() or manager.getCurrentTaskdataTypeOrNil()
  if busy then
    if session.phase=='running' and not session.pendingActorId and advanceHosts(dt) and session.rebind and core_camera.getActiveCamName()~='path' then
      session.rebind=nil
      return session,'rebind'
    end
    return
  end
  if session.phase~='exit' then
    session.phase='exit'
    session.exitStep=0
    if next(session.heldHosts) then
      for id,host in pairs(session.heldHosts) do session.hosts[id]=host end
      session.heldHosts={}
      session.hostsParked=true;session.activationIssued=nil;session.warned=nil
    end
    if logging then M.trace('exit.idle') end
    return
  end
  if not advanceHosts(dt) then return end
  if session.freezePending then
    if be:getPlayerVehicleID(0)~=session.carrierId then
      session.freezePending=nil
      session.restored=false
      if logging then M.trace('freeze.abandoned','carrier no longer selected') end
    else
      session.freezeWait=(session.freezeWait or 0)+dt
      if session.freezeWait>=5 and not session.freezeWarned then
        session.freezeWarned=true
        log('W',TAG,'Waiting for native control carrier freeze release acknowledgement')
      end
      return
    end
  end
  if session.exitStep==2 and session.restored then
    if not control.matchesSelectedTarget(session.carrierId,'gelua',session.id) then
      session.restored=false
      if logging then M.trace('target.changed','before teleport') end
    elseif not control.targetAcknowledged() then
      session.targetWait=(session.targetWait or 0)+dt
      if session.targetWait>=5 and not session.targetWarned then
        session.targetWarned=true
        log('W',TAG,'Waiting for native control carrier target acknowledgement')
      end
      return
    end
  end
  session.exitStep=session.exitStep+1
  local step=session.exitStep
  if step==1 then return session,'traffic' end
  if step==2 then return session,'target' end
  if step==3 then return session,'teleport' end
  if step==4 then return session,'camera' end
  return session,'finish'
end

function M.beginFreezeRelease()
  serial=serial+1
  session.freezePending=serial
  session.freezeAck=false
  session.freezeWait=0
  session.freezeWarned=false
  if logging then M.trace('freeze.release.sent','id=%d',session.carrierId) end
  return serial
end

function M.expectsFreezeRelease(token,carrierId)
  return M.ownsCarrier(carrierId) and session.freezePending==token
end

function M.freezeReleased(token,carrierId,frozen)
  if not M.expectsFreezeRelease(token,carrierId) then return end
  session.freezeAck=true
  if logging then M.trace('freeze.release.ack','id=%d frozen=%s',carrierId,tostring(frozen)) end
  if not frozen then session.freezePending=nil end
end

function M.nativeThawed(carrierId)
  if M.ownsCarrier(carrierId) and session.freezePending and session.freezeAck then
    session.freezePending=nil
    if logging then M.trace('freeze.thawed','id=%d',carrierId) end
  end
end

function M.clear()
  if not session then return end
  if logging then M.trace('session.clear') end
  local carrier=session.carrierId and be:getObjectByID(session.carrierId)
  if carrier and carrier:getJBeamFilename()=='envtrafficcontrol' then
    carrier.playerUsable=session.playerUsable
  end
  session=nil
  guihooks.trigger('EnvTrafficTrafficChanged')
end

return M
