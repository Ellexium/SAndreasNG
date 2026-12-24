-- Resolve the actual camera at native lifecycle/selection notifications and
-- once at the end of a pending native-Orbit dwell.
-- The carrier owns the actor; native camera instances own their view state.
local M={}
local control=require('envTraffic/manual/controlCarrier')
local registry=require('envTraffic/manual/geLuaRegistry')
local observed,pending,waiting,redirects={},{},{},{}
local handoffPose
local releaseSharedCamera=false
local ORBIT_DWELL=1.0
local TAG='EnvTraffic.CarrierCamera'
local function binding(player)
  local c=control.byNativeId(be:getPlayerVehicleID(player))
  if not c or c.playerIndex()~=player then return end
  local host,kind,actor=c.binding()
  if host~=be:getPlayerVehicleID(player) then return end
  local e=kind=='gelua' and registry.get(actor)
  if not e or (not settings.getValue('multiseat') and c==control and not e.instance.isCameraAttached()) then return end
  local v=be:getObjectByID(host)
  if v and v:getJBeamFilename()=='envtrafficcontrol' then return host,actor end
end
local function trace(event,player,host,actor,ctx,detail)
  log('I',TAG,string.format('%s player=%d carrier=%s actor=%s context=%s %s',event,player,tostring(host),tostring(actor),ctx or 'main',detail))
end
function M.forget(player)
  if player==control.playerIndex() then handoffPose=nil end
  observed[player]=nil;pending[player]=nil;waiting[player]=nil;redirects[player]=nil
end
function M.clear()
  handoffPose=nil
  releaseSharedCamera=false
  for player in pairs(observed) do observed[player]=nil end
  for player in pairs(pending) do pending[player]=nil end
  for player in pairs(waiting) do waiting[player]=nil end
  for player in pairs(redirects) do redirects[player]=nil end
end
local function request(player,reason,explicit,wasFree)
  local host,actor=binding(player)
  if not host then M.forget(player);return end
  local redirect=redirects[player]
  if redirect and (redirect.host~=host or redirect.actor~=actor) then redirects[player]=nil end
  local deferred=waiting[player]
  if deferred and deferred.host==host and deferred.actor==actor then
    explicit=explicit or deferred.explicit
    if wasFree==nil then wasFree=deferred.wasFree end
  end
  waiting[player]=nil
  local p=pending[player]
  if p and p.host==host and p.actor==actor and not explicit then
    if p.explicit or reason=='camera_changed' then return end
  end
  pending[player]={host=host,actor=actor,reason=reason,explicit=explicit,wasFree=wasFree}
end
-- Capture before the renderer destroys a split context or the carrier owner
-- replaces its native host. Only the retained logical actor may receive it.
function M.capturePrimaryOrbit()
  local player=control.playerIndex()
  local host,actor=binding(player)
  if not host then return end
  -- A base handoff can complete before the first main-context observation.
  if handoffPose and handoffPose.host==host and handoffPose.actor==actor then return handoffPose end
  if core_camera.getActiveCamName(player)~='envTrafficOrbit' then return end
  local ctx=core_camera.getContextIdForPlayer(player)
  local cameras=core_camera.getCameraDataById(host,ctx)
  local cam=cameras and cameras.envTrafficOrbit
  if cam and not cam.getProceduralHandoffPose then
    trace('CAMERA_HANDOFF_POSE_UNAVAILABLE',player,host,actor,ctx,'requires_EnvTrafficOrbit_V020')
    return
  end
  local distance,rotation
  if cam then distance,rotation=cam:getProceduralHandoffPose(player,host,actor,ctx) end
  if type(distance)~='number' or distance<=0 then
    trace('CAMERA_HANDOFF_POSE_UNAVAILABLE',player,host,actor,ctx,'distance_not_ready')
    return
  end
  trace('CAMERA_HANDOFF_CAPTURE',player,host,actor,ctx,'distance='..tostring(distance))
  return {host=host,actor=actor,distance=distance,rotation=rotation and vec3(rotation)}
end
function M.restorePrimaryOrbit(pose)
  handoffPose=nil
  if not pose then return end
  local player=control.playerIndex()
  local host,actor=binding(player)
  if not host or actor~=pose.actor then return end
  pose.host=host
  handoffPose=pose
  request(player,'split_handoff',false)
end
function M.recenterPrimaryOrbit()
  local player=control.playerIndex()
  local host,actor=binding(player)
  if not host or settings.getValue('multiseat') then return end
  local name=core_camera.getActiveCamName(player)
  if name~='envTrafficOrbit' and name~='orbit' then return end
  handoffPose={host=host,actor=actor,recenter=true}
  request(player,'split_exit_recenter',false)
end
local function restoreHandoffPose(player,host,actor,ctx,orbit,name)
  if player~=control.playerIndex() or not handoffPose then return end
  local pose=handoffPose
  handoffPose=nil
  if pose.host~=host or pose.actor~=actor or name~='envTrafficOrbit' then return end
  if pose.recenter then
    if orbit.queueProceduralRecenter then
      orbit:queueProceduralRecenter(player,host,actor)
      trace('CAMERA_RECENTER_QUEUED',player,host,actor,ctx,'reason=split_exit')
    else
      trace('CAMERA_RECENTER_UNAVAILABLE',player,host,actor,ctx,'requires_EnvTrafficOrbit_V022')
    end
    return
  end
  if not orbit.queueProceduralHandoff then
    trace('CAMERA_HANDOFF_POSE_UNAVAILABLE',player,host,actor,ctx,'requires_EnvTrafficOrbit_V020')
    return
  end
  orbit:queueProceduralHandoff(player,host,actor,pose.distance,pose.rotation)
  trace('CAMERA_HANDOFF_QUEUED',player,host,actor,ctx,'distance='..tostring(pose.distance))
end
function M.enter(player,wasFree) request(player,'entry',true,wasFree) end
function M.layout(reason)
  if reason=='split_changed' then
    handoffPose=nil
    releaseSharedCamera=false
  elseif reason=='split_exit' then
    releaseSharedCamera=handoffPose~=nil
  end
  for _,player in ipairs(core_multiseat.getPlayers()) do request(player,reason,false) end
end
function M.changed(player,name,host)
  local redirect=redirects[player]
  -- Cancel immediately even if Orbit is reselected between update callbacks.
  if redirect and (name~='orbit' or redirect.host~=host) then redirects[player]=nil end
  if control.byNativeId(host) and be:getPlayerVehicleID(player)==host then
    request(player,'camera_changed',false)
  elseif not binding(player) then
    M.forget(player)
  end
end
function M.hostChanged(host)
  local c=control.byNativeId(host)
  if c then
    for _,player in ipairs(core_multiseat.getPlayers()) do
      if be:getPlayerVehicleID(player)==host then request(player,'host_changed',false) end
    end
  end
end
function M.advance(dt,soloPlayer)
  if releaseSharedCamera then
    releaseSharedCamera=false
    -- Native split disable briefly enables the shared camera. Its normal
    -- settings notification is delayed; reconcile after the actual session exit
    -- and before resolving the main camera instance or applying our pose.
    if not settings.getValue('multiseat') and core_multiseatCamera then
      core_multiseatCamera.onSettingsChanged()
      log('I',TAG,'CAMERA_SHARED_EXIT_RECONCILED')
    end
  end
  if not next(pending) and not next(redirects) then return end
  -- The native solo configuration view redirects context lookups to its editor
  -- player. Never select a gameplay camera while that transaction owns input.
  if core_multiseat.isApplyingConfiguration() or core_multiseat.isConfigurationEditActive() then
    -- The editor interrupts the dwell. Re-observe only after it releases
    -- ownership; never count time spent in its redirected camera context.
    for player,r in pairs(redirects) do
      redirects[player]=nil
      if not pending[player] then
        pending[player]={host=r.host,actor=r.actor,reason='configuration_finished'}
      end
    end
    return
  end
  for player,p in pairs(pending) do
    if soloPlayer==nil or player==soloPlayer then
    pending[player]=nil
    local host,actor=binding(player)
    if host~=p.host or actor~=p.actor then
      M.forget(player)
    else
      local ctx=core_camera.getContextIdForPlayer(player)
      -- Secondary players in a shared layout have no independent viewport.
      if ctx or player==control.playerIndex() then
        local cameras=core_camera.getCameraDataById(host,ctx)
        local orbit=cameras and cameras.envTrafficOrbit
        if orbit then
          local name=core_camera.getActiveCamName(player)
          local previous=observed[player]
          local same=previous and previous.host==host and previous.actor==actor
          local rebuilt=not same or previous.orbit~=orbit or previous.ctx~=ctx
          -- Preserve the existing immediate entry/context repair. A manually
          -- selected native Orbit instead gets a cancellable dwell.
          local retainedPose=player==control.playerIndex() and handoffPose and handoffPose.host==host and handoffPose.actor==actor
          local restore=name=='orbit' and p.wasFree~=true and (p.explicit or retainedPose or (rebuilt and same and previous.name=='envTrafficOrbit'))
          -- Only a non-FreeCam explicit selection may repair a transient
          -- native FreeCam fallback. Never redirect intentional FreeCam.
          local restoreFree=name=='free' and p.explicit and p.wasFree==false
          if p.explicit and p.wasFree==true and name~='free' then
            redirects[player]=nil
            commands.setFreeCamera()
            name=core_camera.getActiveCamName(player)
            trace('CAMERA_PRESERVE_FREE',player,host,actor,ctx,'reason='..p.reason..' actual='..tostring(name))
          elseif restore or restoreFree then
            redirects[player]=nil
            if restoreFree then commands.setGameCamera() end
            core_camera.setContextCamera(ctx,'envTrafficOrbit',false)
            name=core_camera.getActiveCamName(player)
            trace('CAMERA_RESTORE',player,host,actor,ctx,'reason='..p.reason..' actual='..tostring(name))
          elseif rebuilt or not same or previous.name~=name then
            trace('CAMERA_OBSERVED',player,host,actor,ctx,'reason='..p.reason..' actual='..tostring(name)..' rebuilt='..tostring(rebuilt))
          end
          restoreHandoffPose(player,host,actor,ctx,orbit,name)
          observed[player]={host=host,actor=actor,ctx=ctx,orbit=orbit,name=name}
          if name=='orbit' then
            local r=redirects[player]
            if not r or r.host~=host or r.actor~=actor or r.ctx~=ctx or r.orbit~=orbit then
              redirects[player]={host=host,actor=actor,ctx=ctx,orbit=orbit,remaining=ORBIT_DWELL,fresh=true}
            end
          else
            redirects[player]=nil
          end
        else
          redirects[player]=nil
          -- Native vehicle/camera readiness is signalled by the subsequent
          -- camera-change or vehicle lifecycle hook; no timed retry loop.
          trace('CAMERA_DEFERRED',player,host,actor,ctx,'reason='..p.reason..' mode_not_ready')
          if p.explicit or (player==control.playerIndex() and handoffPose) then waiting[player]=p end
        end
      else
        redirects[player]=nil
        if p.explicit then waiting[player]=p end
      end
    end
    end
  end
  -- Only a pending dwell incurs per-frame work (subtract real time). Recheck
  -- actual ownership, context, readiness and camera name once before switching.
  for player,r in pairs(redirects) do
    if soloPlayer==nil or player==soloPlayer then
    if r.fresh then
      r.fresh=nil
    else
      r.remaining=r.remaining-math.max(0,dt or 0)
      if r.remaining<=0 then
        redirects[player]=nil
        local host,actor=binding(player)
        if host==r.host and actor==r.actor then
          local ctx=core_camera.getContextIdForPlayer(player)
          if ctx==r.ctx and (ctx or player==control.playerIndex()) then
            local cameras=core_camera.getCameraDataById(host,ctx)
            if cameras and cameras.envTrafficOrbit==r.orbit and core_camera.getActiveCamName(player)=='orbit' then
              core_camera.setContextCamera(ctx,'envTrafficOrbit',false)
              local name=core_camera.getActiveCamName(player)
              observed[player]={host=host,actor=actor,ctx=ctx,orbit=r.orbit,name=name}
              trace('CAMERA_AUTO_REDIRECT',player,host,actor,ctx,'dwell=1.0 actual='..tostring(name))
            end
          end
        end
      end
    end
    end
  end
end
return M
