local M={}
local im=ui_imgui
local gunConfigure=require('envTraffic/ui/gunConfigureTab')
local gunImpactEffects=require('envTraffic/ui/gunImpactEffectsTab')
local configureExpanded=false
local effectsExpanded=false
local specs={
 {'shellSpeed','Projectile velocity','m/s',10,1200},
 {'shellMass','Projectile mass','kg',0.01,250},
 {'shellReload','Automatic firing interval','s',0.025,5},
 {'shellGravity','Projectile gravity','m/s2',0,30},
 {'shellMaxDistance','Maximum range','m',25,5000},
 {'shellRestitution','Projectile bounce','ratio',0,0.95},
 {'shellAngularDamping','Angular damping','1/s',0,25},
 {'shellGroundFriction','Ground friction','coefficient',0,2},
 {'shellRollingResistance','Rolling resistance','1/s',0,20},
 {'shellInertiaMultiplier','Inertia multiplier','x',0.25,30},
 {'shellMaxAngularSpeed','Maximum angular speed','deg/s',0,3600},
 {'shellCubeLength','Collision cube length','m',0.5,15},
 {'shellCubeWidth','Collision cube width','m',0.3,6},
 {'shellCubeHeight','Collision cube height','m',0.3,6},
 {'shellSphereRadius','Collision sphere radius','m',0.01,2},
 {'projectileSize','Visible black projectile size','m',0.01,2},
 {'cylinderLength','Cylinder length','m',0.05,15},
 {'cylinderRadius','Cylinder radius','m',0.01,2},
 {'minSpeed','Expiry: minimum speed','m/s',0,1000},
 {'maxDeflection','Expiry: maximum direction change','deg',0,180},
 {'maxLifetime','Expiry: maximum lifetime','s',0.05,20},
}
local dynamics={shellSpeed=true,shellMass=true,shellReload=true,shellGravity=true,shellMaxDistance=true,
 shellRestitution=true,shellAngularDamping=true,shellGroundFriction=true,shellRollingResistance=true,
 shellInertiaMultiplier=true,shellMaxAngularSpeed=true}
local expiration={minSpeed=true,maxDeflection=true,maxLifetime=true}
local ptrs={}
local collisionPtr=im.BoolPtr(false)
local bodyPtr=im.BoolPtr(true)
local function controls(cfg,filter)
 for _,item in ipairs(specs) do
  local key,label,unit,lo,hi=item[1],item[2],item[3],item[4],item[5]
  if filter[key] then
   if not ptrs[key] then ptrs[key]=im.FloatPtr(cfg[key]) end
   local ptr=ptrs[key];ptr[0]=cfg[key]
   if im.SliderFloat(label..' ('..unit..')##aircraftGun_'..key,ptr,lo,hi,'%.3f') then
    envTraffic.saAircraftMachineGunSetSetting(key,ptr[0])
   end
  end
 end
end
function M.getConfigureExpanded() return configureExpanded end
function M.setConfigureExpanded(value) configureExpanded=value==true end
function M.render(saveLayout)
 local cfg=envTraffic.saAircraftMachineGunGetSettings()
 im.TextWrapped('Hold Z for machine guns on missile-equipped aircraft. Aircraft with machine guns but no missiles fire using Left Mouse Button. Initial settings duplicate the tank projectile profile on first use.')
 im.TextUnformatted('Projectile dynamics (independent copy of tank projectile parameters)')
 controls(cfg,dynamics)
 im.Separator()
 im.TextUnformatted('Projectile geometry')
 if im.Button((cfg.shape=='cube' and '[x] ' or '[ ] ')..'Tank cube (27 spheres)##gunCube') then envTraffic.saAircraftMachineGunSetSetting('shape','cube') end
 im.SameLine()
 if im.Button((cfg.shape=='cylinder' and '[x] ' or '[ ] ')..'Cylinder##gunCylinder') then envTraffic.saAircraftMachineGunSetSetting('shape','cylinder') end
 controls(cfg,{projectileSize=true})
 if cfg.shape=='cube' then
  controls(cfg,{shellCubeLength=true,shellCubeWidth=true,shellCubeHeight=true,shellSphereRadius=true})
 else
  controls(cfg,{cylinderLength=true,cylinderRadius=true})
 end
 im.TextWrapped('Tank cube uses the original 27-sphere lattice and its compact ground-contact sphere. The optional cylinder uses axial collision spheres. Projectile size controls the visible debug ball independently of collision dimensions.')
 im.Separator()
 im.TextUnformatted('Projectile expiry')
 controls(cfg,expiration)
 im.TextWrapped('Bullets expire when speed falls too low, flight changes beyond the maximum angle from launch, maximum lifetime is reached, or range expires. Static-world glancing contacts use the tank solver; vehicle contacts end the projectile.')
 im.Separator()
 collisionPtr[0]=cfg.debugShellCollision
 if im.Checkbox('Show projectile collision spheres##gunDebugCOL',collisionPtr) then envTraffic.saAircraftMachineGunSetSetting('debugShellCollision',collisionPtr[0]) end
 bodyPtr[0]=cfg.debugProjectileBody
 if im.Checkbox('Show solid gun projectile##gunDebugBody',bodyPtr) then envTraffic.saAircraftMachineGunSetSetting('debugProjectileBody',bodyPtr[0]) end
 if im.Button('Reset machine-gun settings##gunReset') then envTraffic.saAircraftMachineGunResetSettings() end
 im.Separator()
 if im.Button((configureExpanded and '[-] ' or '[+] ')..'Configure Gun Projectile##aircraftGunAppearanceSection') then
  configureExpanded=not configureExpanded
  if saveLayout then saveLayout() end
 end
 if configureExpanded then gunConfigure.render() end
 im.Separator()
 if im.Button((effectsExpanded and '[-] ' or '[+] ')..'Configure Gun Projectile Effects##aircraftGunImpactSection') then
  effectsExpanded=not effectsExpanded
  if saveLayout then saveLayout() end
 end
 if effectsExpanded then gunImpactEffects.render() end
end
return M
