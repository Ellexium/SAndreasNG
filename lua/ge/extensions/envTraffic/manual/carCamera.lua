-- SAndreas Orbit camera ownership for one standalone GELua car.
local M={}
M.hasOrbitSupport=require("envTraffic/manual/cameraAttachment").hasOrbitSupport
function M.new()
  return {enabled=false,mode='envTrafficOrbit',externalModeName='envTrafficOrbit',
    savedWasFree=nil,savedCamName=nil,error=nil}
end
local function remember(camera)
  camera.savedWasFree=commands.isFreeCamera()
  camera.savedCamName=core_camera.getActiveCamName()
end
local function restore(camera)
  if camera.savedWasFree then
    commands.setFreeCamera()
  else
    commands.setGameCamera()
    if camera.savedCamName then core_camera.setByName(0,camera.savedCamName,true) end
  end
  camera.savedWasFree=nil
  camera.savedCamName=nil
end
function M.setEnabled(camera,value,hasState)
  local want=value==true
  if want==camera.enabled then return camera.enabled end
  if want then
    if not hasState then
      camera.error='spawn the SA car before attaching the camera'
      return false,camera.error
    end
    remember(camera)
    local ok,err=pcall(function()
      local ctor=require('core/cameraModes/envTrafficOrbit')
      if type(ctor)~='function' then
        error('SAndreas Orbit camera extension must return its constructor')
      end
      commands.setGameCamera()
      core_camera.setByName(0,camera.externalModeName,true)
    end)
    if not ok then
      camera.error=tostring(err)
      restore(camera)
      return false,camera.error
    end
    camera.enabled=true
    camera.error=nil
    return true
  end
  camera.enabled=false
  camera.error=nil
  restore(camera)
  return false
end
function M.onPlayerSwitched(camera)
  if camera.enabled and camera.mode=='envTrafficOrbit' then
    camera.enabled=false
    camera.error=nil
    camera.savedWasFree=nil
    camera.savedCamName=nil
    return true
  end
  return false
end
function M.target(camera,pose,chassis,instanceId,viewOnly)
  if (not viewOnly and not camera.enabled) or camera.mode~='envTrafficOrbit' or not pose then return nil end
  local move=pose.moveSpeed
  local vx,vy,vz=move.x*50,move.y*50,move.z*50
  return {
    active=true,instanceId=instanceId or 0,kind='envTrafficProceduralCar',
    pos={x=pose.pos.x,y=pose.pos.y,z=pose.pos.z},
    vel={x=vx,y=vy,z=vz},speed=math.sqrt(vx*vx+vy*vy+vz*vz),
    forward={x=pose.forward.x,y=pose.forward.y,z=pose.forward.z},
    right={x=pose.right.x,y=pose.right.y,z=pose.right.z},
    up={x=pose.up.x,y=pose.up.y,z=pose.up.z},
    width=chassis and chassis.halfWidth*2 or 0,
    length=chassis and (chassis.frontExtent+chassis.rearExtent) or 0,
    height=chassis and chassis.halfHeight*2 or 0,
    centerHeight=0.35,jbeam='envTrafficProceduralManual',
  }
end
function M.getPlacement(currentForward,position,cameraForward)
  local p=position or core_camera.getPosition()
  local f=cameraForward or core_camera.getForward()
  if not p or not f then return nil,nil,'BeamNG camera has no current pose' end
  local length=math.sqrt(f.x*f.x+f.y*f.y)
  if length<0.01 then
    local x,y=currentForward.x,currentForward.y
    local currentLength=math.sqrt(x*x+y*y)
    if currentLength<0.01 then return nil,nil,'Vehicle and camera have no horizontal heading' end
    return p,{x=x/currentLength,y=y/currentLength,z=0}
  end
  return p,{x=f.x/length,y=f.y/length,z=0}
end
return M
