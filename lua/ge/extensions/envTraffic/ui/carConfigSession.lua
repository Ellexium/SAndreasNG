-- Lifetime of the Vue configuration editor, not its presentation snapshots.
local M={}
local gizmo=require('envTraffic/ui/cosmeticsGizmo')
local targetActor,targetNative,targetPlayer,targetSplit,targetHost
local framed

function M.setSoloPlayer(player)
  local previous=M.soloPlayer
  if previous==player then return end
  M.soloPlayer=nil
  local renderer=render_splitScreen
  -- Photo Mode can acquire its own native solo view before the Vue page unmounts.
  -- Its beginSoloView already replaces ours; do not end the new native session.
  if ui_pause_photomode and ui_pause_photomode.isPhotomodeSessionActive and ui_pause_photomode.isPhotomodeSessionActive() then return end
  if previous~=nil and renderer and renderer.endSoloView then
    local ok,restored=pcall(renderer.endSoloView)
    if not ok then
      log('E','EnvTraffic.CarConfig','SOLO_END_FAILED player='..previous..' reason='..tostring(restored))
      return
    end
    log('I','EnvTraffic.CarConfig','SOLO_END player='..previous)
  end
  if player==nil then return end
  if not renderer or not renderer.beginSoloView or not renderer.endSoloView or
      not renderer.getCurrentConfiguration or not renderer.getCurrentConfiguration() then return end
  local nativeTarget=extensions.core_vehicle_configTarget
  if nativeTarget and nativeTarget.isActive and nativeTarget.isActive() then return end
  local ok,started=pcall(renderer.beginSoloView,player)
  if ok and started==true then
    M.soloPlayer=player
    log('I','EnvTraffic.CarConfig','SOLO_BEGIN player='..player)
  else
    -- A native exception may have occurred partway through the layout change.
    if not ok then
      local restored,why=pcall(renderer.endSoloView)
      if not restored then log('E','EnvTraffic.CarConfig','SOLO_RECOVERY_FAILED '..tostring(why)) end
    end
    log('W','EnvTraffic.CarConfig','SOLO_FAILED player='..player..' reason='..tostring(started))
  end
end
-- Frame once per editing target, not on every configuration refresh.
-- Keep the original orbit pose and latch manual camera changes for this editing session.
function M.observeCamera()
  local r=M.cameraRestore
  if not r or r.touched then return end
  local cam=r.cam
  if core_camera.timeSinceLastRotation and
      (core_camera.timeSinceLastRotation(r.player)<Engine.Platform.getSystemTimeMS()-r.started or
       (r.solo and core_camera.timeSinceLastRotation(0)<Engine.Platform.getSystemTimeMS()-r.started)) then
    r.touched=true
  elseif r.distance~=nil and cam.camDist~=r.framedDistance then
    r.touched=true
  end
end
local function finishCamera()
  local r=M.cameraRestore
  if not r then return end
  M.observeCamera()
  M.cameraRestore=nil
  if be:getPlayerVehicleID(r.player)~=r.host then return end
  -- Native endSoloView restores its own snapshot; preserve the edited pose afterwards.
  local rotation=r.touched and r.cam.camRot or r.rotation
  if not rotation then return end
  return {player=r.player,host=r.host,rotation=vec3(rotation),distance=r.touched and r.cam.camDist or r.distance,touched=r.touched,solo=r.solo,
    visibleRotation=r.cam.camLastRot and vec3(r.cam.camLastRot),visibleDistance=r.cam.camLastDist}
end
local function restoreCamera(r)
  if ui_pause_photomode and ui_pause_photomode.isPhotomodeSessionActive and ui_pause_photomode.isPhotomodeSessionActive() then return end
  if not r or (r.touched and not r.solo) or be:getPlayerVehicleID(r.player)~=r.host then return end
  local ctx=core_camera.getContextIdForPlayer(r.player)
  local cameras=core_camera.getCameraDataById(r.host,ctx)
  local cam=cameras and cameras.envTrafficOrbit
  if not cam or not cam.setRotation then return end
  cam:setRotation(r.rotation)
  -- Preserve the rendered pose so the orbit camera's own smoothing does the return.
  -- Solo teardown may have replaced the smoothing history with its saved snapshot.
  if r.solo and cam.camLastRot and r.visibleRotation then cam.camLastRot:set(r.visibleRotation) end
  if r.solo and r.visibleDistance~=nil then cam.camLastDist=r.visibleDistance end
  if r.distance~=nil then cam.camDist=r.distance end
end
-- Convert the desired vehicle-relative orbit into EnvTrafficOrbit's current
-- chase basis. Its orbit angles are not absolute vehicle-relative angles.
-- The existing motion-frame context exposes the very same basis used by the
-- camera solver, including reverse/heading lag and pitch.
local function relativeRotation(cam,forward)
  local frame=cam._motionFrameContext
  local basis=frame and frame.cameraForwardDir
  if not basis or not forward then return end
  local fx,fy=forward.x,forward.y
  local bx,by,bz=basis.x,basis.y,basis.z
  if not fx or not fy or not bx or not by or not bz then return end
  local noseLen=math.sqrt(fx*fx+fy*fy)
  local horizontalLen=math.sqrt(bx*bx+by*by)
  local basisLen=math.sqrt(horizontalLen*horizontalLen+bz*bz)
  if noseLen<1e-6 or horizontalLen<1e-6 or basisLen<1e-6 then return end
  fx,fy=fx/noseLen,fy/noseLen
  local rx,ry=by/horizontalLen,-bx/horizontalLen
  bx,by,bz=bx/basisLen,by/basisLen,bz/basisLen
  local ux,uy,uz=ry*bz,-rx*bz,rx*by-ry*bx
  local yaw,pitch=math.rad(-135),math.rad(-17)
  local localX,localY,localZ=math.sin(yaw)*math.cos(pitch),-math.cos(yaw)*math.cos(pitch),-math.sin(pitch)
  -- First express the desired boom in world space using the vehicle's nose.
  local wx,wy,wz=fy*localX+fx*localY,-fx*localX+fy*localY,localZ
  -- Then project it into the current camera basis (right, forward, up).
  local x=wx*rx+wy*ry
  local y=wx*bx+wy*by+wz*bz
  local z=wx*ux+wy*uy+wz*uz
  return math.deg(math.atan2(x,-y)),math.max(-85,math.min(85,math.deg(-math.asin(math.max(-1,math.min(1,z))))))
end
local function frameCamera(e,player,host)
  local ctx=core_camera.getContextIdForPlayer(player)
  local cameras=core_camera.getCameraDataById(host,ctx)
  local cam=cameras and cameras.envTrafficOrbit
  if not cam then return end
  core_camera.setContextCamera(ctx,'envTrafficOrbit',false)
  if core_camera.getActiveCamName(player)~='envTrafficOrbit' then return end
  framed=true
  if type(cam.setRotation)=='function' then
    if cam.camRot then
      M.cameraRestore={cam=cam,player=player,host=host,rotation=vec3(cam.camRot),distance=cam.camDist,
        started=Engine.Platform.getSystemTimeMS(),solo=M.soloPlayer~=nil}
    end
    local pose=e.instance.getPauseHighlightGeometry and e.instance.getPauseHighlightGeometry()
    local yaw,pitch=relativeRotation(cam,pose and pose.forward)
    local ok,why
    if yaw~=nil then
      ok,why=pcall(cam.setRotation,cam,vec3(yaw,pitch,0))
    else
      ok,why=false,'Vehicle heading or orbit basis unavailable'
    end
    if ok then
      if type(cam.defaultDistance)=='number' and cam.defaultDistance>0 then
        cam.camDist=cam.defaultDistance
      else
        log('W','EnvTraffic.CarConfig','FRAME_DEFAULT_DISTANCE_UNAVAILABLE')
      end
      if M.cameraRestore then M.cameraRestore.framedDistance=cam.camDist end
    else
      M.cameraRestore=nil
    end
    if not ok then
      framed=nil
      log('W','EnvTraffic.CarConfig','FRAME_FAILED '..tostring(why))
    end
  else
    log('W','EnvTraffic.CarConfig','FRAME_UNAVAILABLE envTrafficOrbit has no setRotation')
  end
end
-- A target change is the only reason to restore/reframe an existing session.
-- Native roster events may also retry an initially unavailable camera.
function M.matches(actor,native,player,split,host)
  return M.active and targetActor==actor and targetNative==native and targetPlayer==player and targetSplit==split and targetHost==host
end
function M.reconcileTarget(e,native,player,split,host)
  local actor=e and e.id
  local changed=not M.matches(actor,native,player,split,host)
  M.active=true
  if changed then
    local restore=finishCamera()
    M.setSoloPlayer(nil)
    restoreCamera(restore)
    framed=nil
    if targetNative~=native then require('envTraffic/ui/nativePaintView').clear() end
    targetActor,targetNative,targetPlayer,targetSplit,targetHost=actor,native,player,split,host
    gizmo.disable('vue')
    require('envTraffic/ui/cosmeticsAdjustmentTab').setVueShortcutActive(false)
    if not e then M.setHistory(false) end
  end
  if split and M.soloPlayer~=player then M.setSoloPlayer(player) end
  if e and (not split or M.soloPlayer==player) and not framed then frameCamera(e,player,host) end
  return changed
end
local function adjustable(result)
  local a=result.adjustment
  return a and not a.detached and not a.glassTint and not a.hidden
end
function M.reconcileGizmo(ext,result,e,split)
  local active=adjustable(result) and not split and not multiplayer_permissions
  local same=active and gizmo.isActive(e.id,result.part,'vue')
  if same and not gizmo.isPoseUnavailable() then return false end
  if active and ext.selectorCurrentGELuaCosmeticGizmo(result.part,e.id) then
    if not gizmo.isViewOwned() then gizmo.setMode('Move','vue') end
    gizmo.enable(e.id,result.part,'vue')
    require('envTraffic/ui/cosmeticsAdjustmentTab').setVueShortcutActive(true)
    return true
  end
  gizmo.disable('vue')
  -- Renderer can release the gizmo before reporting the invalidation.
  require('envTraffic/ui/cosmeticsAdjustmentTab').setVueShortcutActive(false)
  return false
end
-- Read-only projection. Geometry availability is owned by the existing gizmo renderer.
function M.projectGizmo(result,e,split)
  if not adjustable(result) then return end
  if split or multiplayer_permissions then result.numericTransforms=true
  elseif gizmo.isActive(e.id,result.part,'vue') then result.gizmoMode=gizmo.getMode() end
end
function M.setHistory(active)
  if (M.historyActive==true)==active then return end
  local map=scenetree.findObject('EnvTrafficCarConfigHistoryActionMap')
  if not map then
    if active then log('E','EnvTraffic.CarConfig','Missing history action map') end
    return
  end
  if active then map:push() else map:pop() end
  M.historyActive=active
end
function M.close()
  M.confirmedActor=nil
  if not M.active then return end
  M.active=nil
  targetActor,targetNative,targetPlayer,targetSplit,targetHost=nil,nil,nil,nil,nil
  require('envTraffic/ui/nativePaintView').clear()
  require('envTraffic/ui/cosmeticsAdjustmentTab').setVueShortcutActive(false)
  local restore=finishCamera()
  framed=nil
  M.setSoloPlayer(nil)
  restoreCamera(restore)
  M.setHistory(false)
  gizmo.disable('vue')
end
return M
