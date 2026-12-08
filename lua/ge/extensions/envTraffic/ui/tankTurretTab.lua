-- Special Vehicle Handling / Tank: runtime-adjustable persistent turret tuning.
local M={}
local im=ui_imgui
local cfgSpecs={
 {'yawSpeed','Yaw maximum speed','deg/s',5,180},
 {'yawAcceleration','Yaw acceleration','deg/s2',5,720},
 {'yawDeceleration','Yaw deceleration','deg/s2',5,900},
 {'pitchSpeed','Elevation maximum speed','deg/s',5,120},
 {'pitchAcceleration','Elevation acceleration','deg/s2',5,540},
 {'pitchDeceleration','Elevation deceleration','deg/s2',5,720},
 {'pitchUpper','Maximum elevation','degrees',0,85},
 {'pitchLowerFront','Front minimum elevation','degrees',-35,15},
 {'pitchLowerRear','Rear minimum elevation','degrees',-20,45},
 {'rearTransitionDegrees','Front-to-rear transition angle','degrees',15,180},
 {'shellSpeed','Cannon shell velocity','m/s',50,550},
 {'shellMass','Projectile mass','kg',1,250},
 {'shellCubeLength','Collision cube length','m',0.5,15},
 {'shellCubeWidth','Collision cube width','m',0.3,6},
 {'shellCubeHeight','Collision cube height','m',0.3,6},
 {'shellSphereRadius','Collision sphere radius','m',0.08,0.6},
 {'shellRestitution','Projectile bounce','ratio',0,0.95},
 {'shellAngularDamping','Angular damping','1/s',0,25},
 {'shellGroundFriction','Ground contact friction','coefficient',0,2},
 {'shellRollingResistance','Ground rolling resistance','1/s',0,20},
 {'shellInertiaMultiplier','Rotational inertia multiplier','x',0.25,30},
 {'shellMaxAngularSpeed','Maximum angular speed','deg/s',0,3600},
 {'shellReload','Cannon reload time','s',0.3,10},
 {'shellGravity','Cannon gravity','m/s2',0,20},
 {'shellMaxDistance','Cannon maximum range','m',50,2000},
 {'recoilImpulse','Firing recoil impulse','N*s',0,12000},
 {'recoilVerticalBias','Recoil vertical bias','ratio',-1,1},
 {'recoilLeverHeight','Recoil lever height','m',0,4},
}
local categories={
  {title='Turret rotation',keys={yawSpeed=true,yawAcceleration=true,yawDeceleration=true}},
  {title='Cannon elevation',keys={pitchSpeed=true,pitchAcceleration=true,pitchDeceleration=true,pitchUpper=true,pitchLowerFront=true,pitchLowerRear=true,rearTransitionDegrees=true}},
  {title='Projectile dynamics',keys={shellSpeed=true,shellMass=true,shellRestitution=true,shellAngularDamping=true,shellGroundFriction=true,shellRollingResistance=true,shellInertiaMultiplier=true,shellMaxAngularSpeed=true,shellGravity=true,shellMaxDistance=true,shellReload=true}},
  {title='Projectile collision geometry',keys={shellCubeLength=true,shellCubeWidth=true,shellCubeHeight=true,shellSphereRadius=true}},
  {title='Firing recoil',keys={recoilImpulse=true,recoilVerticalBias=true,recoilLeverHeight=true}},
}
local expanded={}
for _,group in ipairs(categories) do expanded[group.title]=true end
local ptrs,debugPtr,debugCubePtr={},im.BoolPtr(false),im.BoolPtr(false)
function M.render()
  local cfg=envTraffic.saTankGetSettings()
  im.TextWrapped('Hold Left Ctrl to aim toward the camera. Release to decelerate smoothly and hold the turret where it comes to rest. These settings apply to all IDE tank / twelve-roadwheel vehicles.')
  im.TextWrapped('The lower elevation limit rises smoothly as the turret turns toward the rear, preventing the cannon from intersecting the chassis.')
  for _,group in ipairs(categories) do
    local open=expanded[group.title]
    if im.Button((open and '[-] ' or '[+] ')..group.title..'##tankGroup_'..group.title) then
      open=not open;expanded[group.title]=open
    end
    if open then
      for _,item in ipairs(cfgSpecs) do
        local key,label,unit,lo,hi=item[1],item[2],item[3],item[4],item[5]
        if group.keys[key] then
          if not ptrs[key] then ptrs[key]=im.FloatPtr(cfg[key]) end
          local p=ptrs[key];p[0]=cfg[key]
          if im.SliderFloat(label..' ('..unit..')##tank_'..key,p,lo,hi,'%.1f') then
            envTraffic.saTankSetSetting(key,p[0])
          end
        end
      end
    end
  end
  im.TextWrapped('Cannon experiment: Left Mouse Button launches one GELua spherical-contact body. Cube length, width and height set the invisible collision volume centered on the visible ball. Contacts use the shared static-world COL sampler and physical sphere overlap against GELua bodies. Native BeamNG impact handling uses the registered Atlas collision worker.')
  im.Separator()
  im.TextUnformatted('Debug visualization')
  debugPtr[0]=cfg.debugAimLine
  if im.Checkbox('Show current cannon aiming line##tankAimDebug',debugPtr) then
    envTraffic.saTankSetSetting('debugAimLine',debugPtr[0])
  end
  im.TextWrapped('Debug: cyan line shows actual cannon direction and does not depend on holding Ctrl.')
  debugCubePtr[0]=cfg.debugShellCollision
  if im.Checkbox('Show projectile collision spheres##tankShellCOL',debugCubePtr) then
    envTraffic.saTankSetSetting('debugShellCollision',debugCubePtr[0])
  end
  im.TextWrapped('Cyan spheres: full airborne anti-tunneling hull. Green sphere: compact floor-contact hull. The visible ball remains at the center. Ground rolling resistance only applies while supported by the shared contact solver.')
  if im.Button('Reset tank handling defaults##tankReset') then envTraffic.saTankResetSettings() end
end
return M
