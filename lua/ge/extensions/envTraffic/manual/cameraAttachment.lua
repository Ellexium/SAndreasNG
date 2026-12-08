-- One camera transition implementation shared by manual air, hover and water vehicles.
-- The caller continues to own vehicle-specific input maps and key release.
local M={}

-- New Ellexium releases publish a namespaced capability. Older cameras still
-- advertise the original flag. Do not load a camera just to query availability.
function M.hasEllexiumSupport()
  local api=extensions and extensions.ellexiumOrbitCommands
  if api and type(api.supportsEnvTraffic)=='function' then
    return api.supportsEnvTraffic()==true
  end
  return _G.ellexiumOrbitEnvTrafficSupport==true
end

function M.attach(camera,missingCameraMessage,missingApiMessage)
  local ok,err=pcall(function()
    local loaded,ctor=pcall(require,'core/cameraModes/ellexiumOrbit')
    if not loaded or type(ctor)~='function' then error(missingCameraMessage) end
    if not commands or not commands.setGameCamera or not core_camera or not core_camera.setByName then
      error(missingApiMessage)
    end
    camera.prevFree=commands.isFreeCamera and commands.isFreeCamera() or false
    camera.prevName=core_camera.getActiveCamName and core_camera.getActiveCamName() or nil
    commands.setGameCamera()
    core_camera.setByName(0,'ellexiumOrbit',true)
  end)
  if not ok then camera.error=tostring(err);return false,camera.error end
  camera.enabled=true;camera.error=nil
  return true
end

function M.restore(camera,nativeOwnsCamera)
  if not camera.enabled then return false end
  camera.enabled=false
  if not nativeOwnsCamera then pcall(function()
    if camera.prevFree and commands and commands.setFreeCamera then
      commands.setFreeCamera()
    elseif commands and commands.setGameCamera then
      commands.setGameCamera()
      if camera.prevName and core_camera and core_camera.setByName then
        core_camera.setByName(0,camera.prevName,true)
      end
    end
  end) end
  camera.prevFree=false;camera.prevName=nil
  return true
end

return M
