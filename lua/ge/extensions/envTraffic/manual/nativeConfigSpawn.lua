-- One-shot native selector construction requests. Ownership stays with the
-- existing registry and primary base carrier, never with these temporary hosts.
local M={}
local resolver=require('envTraffic/catalog/nativeConfig')
local registry=require('envTraffic/manual/geLuaRegistry')
local carrier=require('envTraffic/manual/controlCarrier')
local cycler=require('envTraffic/manual/vehicleCycler')
local mission=require('envTraffic/manual/missionVehicle')
local pending={}
local replacement={}
local bareCandidate
local TAG='EnvTraffic.NativeConfigSpawn'
local function singlePlayer()
  return not settings.getValue('multiseat') and not mission.active()
    and not core_multiseat.isApplyingConfiguration() and not core_multiseat.isConfigurationEditActive()
end
local function report(event,id,detail,level)
  log(level or 'I',TAG,event..' host='..id..' '..detail)
end
local function reject(id,reason)
  report('FAILED',id,tostring(reason),'W')
  ui_message('EnvTraffic native selection: '..tostring(reason),5,'envTrafficNativeConfig')
end
function M.handles(id)
  return singlePlayer() and (pending[id]~=nil or (not carrier.contains(id) and resolver.isSelector(id)))
end
function M.beforeReplace(id)
  replacement[id]=nil
  if not singlePlayer() or not carrier.contains(id) then return end
  local e=carrier.controlledEntry(registry)
  local pose=e and e.instance.getResetPose()
  if pose then replacement[id]={actor=e.id,pose=pose} end
end
function M.spawned(id,result,retire,remove)
  bareCandidate=nil
  local previous=replacement[id]
  replacement[id]=nil
  pending[id]=nil
  if not singlePlayer() then return false end
  -- A native replacement reuses the old object ID and playerUsable field.
  -- A nil resolver result identifies a non-control JBeam, not a selector.
  if not result then
    local v=carrier.contains(id) and be:getObjectByID(id)
    if v then
      retire(true,true)
      v.playerUsable=true
      if previous and registry.get(previous.actor) then
        local ok,why=remove(previous.actor)
        if not ok then reject(id,why);return false end
        report('REPLACED_WITH_NATIVE',id,'actor='..previous.actor)
      end
    end
    return false
  end
  if not result.selector then
    -- Only a completed native selector action may authorize this candidate.
    -- Internal base creation and ordinary host restoration must stay base.pc.
    if result.status=='base' and not multiplayer_permissions and not core_multiseat.isMultiseatActive()
      and core_gamestate.state.state=='freeroam' then
      bareCandidate={id=id,previous=previous}
    end
    return false
  end
  local request={config=result,previous=previous}
  pending[id]=request
  if carrier.contains(id) then
    -- Same-ID replacement has already displaced base.pc. Retire the obsolete
    -- binding without deleting or sending commands to the new native object.
    retire(true,true)
    be:getObjectByID(id).playerUsable=true
  end
  report('QUEUED',id,'model='..tostring(result.model)..' oldActor='..tostring(previous and previous.actor))
  return true
end
-- Native selector emits this synchronously after the spawn/replace call.
-- Require the same fresh spawn, explicit base/default request and freeroam
-- single-player scope. No proximity inference and no global spawn intercept.
function M.selectorCompleted(model,config,retire)
  local candidate=bareCandidate
  bareCandidate=nil
  if not candidate or model~='envtrafficcontrol' or not singlePlayer()
    or multiplayer_permissions or core_multiseat.isMultiseatActive()
    or core_gamestate.state.state~='freeroam' then return false end
  if config~=nil and config~='' and config~='base' and config~='base.pc'
    and config~='vehicles/envtrafficcontrol/base.pc' and config~='/vehicles/envtrafficcontrol/base.pc' then return false end
  local id=candidate.id
  local result=resolver.resolve(id)
  if not result or result.status~='base' or (carrier.contains(id) and not candidate.previous) then return false end
  local catalog=require('envTraffic/catalog/catalog')
  local path,why=catalog.nativeConfigPath('car','admiral','vanilla')
  if not path then reject(id,'Default Admiral unavailable: '..tostring(why));return false end
  pending[id]={config={kind='car',model='admiral',packId='vanilla',descriptorPath=path,status='resolved'},
    previous=candidate.previous,ready=candidate.ready}
  if carrier.contains(id) then
    retire(true,true)
    be:getObjectByID(id).playerUsable=true
  end
  report('BARE_SELECTOR_FALLBACK',id,'model=admiral')
  return true
end
function M.controllerReady(id)
  if bareCandidate and bareCandidate.id==id then bareCandidate.ready=true end
  local request=pending[id]
  if request then request.ready=true end
  return M.handles(id)
end
function M.destroyed(id)
  if bareCandidate and bareCandidate.id==id then bareCandidate=nil end
  pending[id]=nil;replacement[id]=nil
end
function M.clear()
  bareCandidate=nil
  table.clear(pending);table.clear(replacement)
end
local function consume(id,request,ready,register,selectActor,remove)
  local v=be:getObjectByID(id)
  if not v or v:getJBeamFilename()~='envtrafficcontrol' then return end
  local cfg=request.config
  if cfg.status~='resolved' then reject(id,cfg.status);return end
  local ok,why=ready()
  if not ok then reject(id,why);return end
  local base=carrier.binding()
  if resolver.isSelector(base) then reject(id,'Retained split-screen host must return to base.pc first');return end
  local old=request.previous
  local p,f
  if old then p,f=old.pose.pos,old.pose.forward
  else p,f=v:getPosition(),v:getDirectionVector() end
  local length=math.sqrt(f.x*f.x+f.y*f.y)
  local forward=length>1e-6 and {x=f.x/length,y=f.y/length,z=0} or {x=0,y=1,z=0}
  local targetPose={pos={x=p.x,y=p.y,z=p.z},forward=forward,up={x=0,y=0,z=1}}
  local entered=be:getPlayerVehicleID(0)==id
  local selection=cfg.kind=='car' and cfg.descriptorPath or cfg.model
  local created,actor=registry.spawn(cfg.kind,selection,targetPose,true,true,true)
  if not created then reject(id,actor);return end
  -- Cars resolve the final placement during construction. Other families
  -- treat placement Z as a ground reference; correct an old actor center only
  -- for replacements, not ordinary native spawn poses.
  if old and cfg.kind~='car' then
    local placed,reason=registry.placeAt(actor,targetPose)
    if not placed then registry.remove(actor);reject(id,reason);return end
  end
  -- A base carrier is necessary even for unentered native Spawn New, so the
  -- resulting actor can be entered later through the normal cycling route.
  local ensured,err=carrier.ensure()
  if not ensured then registry.remove(actor);reject(id,err);return end
  register(actor)
  if entered then
    local selected,selectError=selectActor(actor)
    if not selected then
      -- Selection may have entered the base before camera setup failed. Keep
      -- the fresh actor and original request host for explicit recovery.
      reject(id,selectError);return
    end
    local base,kind,target=carrier.binding()
    if base==id or be:getPlayerVehicleID(0)~=base or kind~='gelua' or target~=actor then
      reject(id,'Base carrier handoff not confirmed');return
    end
  end
  if be:getPlayerVehicleID(0)==id then reject(id,'Temporary carrier still occupied');return end
  -- No native fallback selection on destruction of a consumed request host.
  cycler.beginNativeDelete(id)
  spawn.takeLastSafeTeleportPose(id)
  v=be:getObjectByID(id)
  if v then v:delete() end
  cycler.finishNativeDelete(id)
  if old and registry.get(old.actor) then
    local removed,removeError=remove(old.actor)
    if not removed then reject(id,removeError);return end
  end
  report('CONSUMED',id,'actor='..actor..' model='..cfg.model..' entered='..tostring(entered)..' replaced='..tostring(old and old.actor))
end
function M.advance(dt,ready,register,selectActor,remove)
  bareCandidate=nil -- candidates never survive a GE update
  if not next(pending) then return end
  if not singlePlayer() then M.clear();return end
  for id,request in pairs(pending) do
    if not request.ready then
      request.age=(request.age or 0)+dt
      if request.age>15 then pending[id]=nil;reject(id,'Native controller did not initialize');return end
    elseif extensions.envTrafficShaderAtlas.spawnReady() then
      -- Consume before spawning the base or entering it: native hooks reenter.
      pending[id]=nil
      consume(id,request,ready,register,selectActor,remove)
      return -- Native spawn hooks may mutate the pending table.
    end
  end
end
return M
