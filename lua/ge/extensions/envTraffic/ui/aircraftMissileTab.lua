-- Special Vehicle Handling / Aircraft: Missiles.
local M={}
local im=ui_imgui
local missileConfigure=require('envTraffic/ui/missileConfigureTab')
local configureExpanded=false
local specs={
  {'missileSpeed','Projectile velocity','m/s',10,550},
  {'missileMass','Projectile mass (weight)','kg',1,250},
  {'missileLength','Missile body length','m',0.5,8},
  {'missileRadius','Missile body radius','m',0.05,1},
  {'missileGravity','Projectile gravity','m/s2',0,20},
  {'missileMaxDistance','Maximum travel distance','m',50,5000},
  {'missileReload','Reload time','s',0.1,10},
}
local ptrs={}
local bodyPtr=im.BoolPtr(true)
local aimPtr=im.BoolPtr(false)
local collisionPtr=im.BoolPtr(false)
function M.getConfigureExpanded() return configureExpanded end
function M.setConfigureExpanded(value) configureExpanded=value==true end
function M.render(saveLayout)
  local cfg=envTraffic.saAircraftMissileGetSettings()
  im.TextWrapped('Left click launches from the next aircraft missile dummy. The solid missile model follows the projectile body. Configure per-aircraft geometry and color below. Missile impacts detonate on first contact.')
  im.TextUnformatted('Projectile dynamics')
  for _,item in ipairs(specs) do
    local key,label,unit,lo,hi=item[1],item[2],item[3],item[4],item[5]
    if not ptrs[key] then ptrs[key]=im.FloatPtr(cfg[key]) end
    local ptr=ptrs[key];ptr[0]=cfg[key]
    if im.SliderFloat(label..' ('..unit..')##missile_'..key,ptr,lo,hi,'%.2f') then
      envTraffic.saAircraftMissileSetSetting(key,ptr[0])
    end
  end
  im.Separator()
  im.TextUnformatted('Debug visualization')
  bodyPtr[0]=cfg.debugProjectileBody
  if im.Checkbox('Show solid missile body##missileBody',bodyPtr) then
    envTraffic.saAircraftMissileSetSetting('debugProjectileBody',bodyPtr[0])
  end
  aimPtr[0]=cfg.debugAimLine
  if im.Checkbox('Show missile aiming line##missileAim',aimPtr) then
    envTraffic.saAircraftMissileSetSetting('debugAimLine',aimPtr[0])
  end
  collisionPtr[0]=cfg.debugProjectileCollision
  if im.Checkbox('Show projectile collision spheres##missileCOL',collisionPtr) then
    envTraffic.saAircraftMissileSetSetting('debugProjectileCollision',collisionPtr[0])
  end
  if im.Button('Reset missile handling defaults##missileReset') then envTraffic.saAircraftMissileResetSettings() end
  im.Separator()
  if im.Button((configureExpanded and '[-] ' or '[+] ')..'Configure Missile##aircraftMissileAppearanceSection') then
    configureExpanded=not configureExpanded
    saveLayout()
  end
  if configureExpanded then missileConfigure.render() end
end
return M
