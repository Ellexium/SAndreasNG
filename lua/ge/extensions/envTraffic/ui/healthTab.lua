local M={}
local im=ui_imgui
local settings=require('envTraffic/config/healthSettings')
local ptr=im.FloatPtr(0)
local expanded={}
local function slider(s,key,label,low,high,fmt)
  ptr[0]=s[key]
  if im.SliderFloat(label..'##health_'..key,ptr,low,high,fmt or '%.1f') then
    settings.set(key,ptr[0])
  end
end
local function group(id,title,render)
  local open=expanded[id]~=false
  if im.Button((open and '[-] ' or '[+] ')..title..'##health_group_'..id) then
    open=not open;expanded[id]=open
  end
  if open then render() end
end
function M.render()
  local s=settings.snapshot()
  im.TextWrapped('Health belongs to each GELua or VLua EnvTraffic vehicle. Explosions are charged once per blast and use their existing damage radius. Reset/respawn restores full health.')
  group('core','Health and disabling',function()
    slider(s,'enabled','Enable health damage',0,1,'%.0f')
    slider(s,'maximum','Spawn/reset HP',10,1000,'%.0f')
    slider(s,'disableAt','Automatically disable at HP',0,100,'%.0f')
    im.TextWrapped('The existing vehicle disable system shuts propulsion down. Reaching zero HP does not automatically create another explosion.')
  end)
  im.Separator()
  group('explosion','Explosion damage',function()
    slider(s,'explosionEnabled','Explosion health damage enabled',0,1,'%.0f')
    slider(s,'explosionDamage','Maximum damage at blast centre (HP)',0,300,'%.0f')
    slider(s,'explosionFalloff','Distance falloff exponent',0.1,4,'%.2f')
    im.TextWrapped('The existing per-explosion damageRadius defines the effective range. Impact strength falls toward zero at that radius.')
  end)
  group('collision','Collision damage',function()
    slider(s,'collisionEnabled','Enable collision HP damage',0,1,'%.0f')
    slider(s,'collisionMinSpeed','Minimum damaging closing speed (m/s)',0,25,'%.1f')
    slider(s,'collisionReferenceSpeed','Reference closing speed (m/s)',5,60,'%.1f')
    slider(s,'collisionReferenceDamage','HP damage at reference speed',0,100,'%.1f')
    slider(s,'collisionMaxDamage','Maximum HP lost per impact',0,300,'%.0f')
    slider(s,'collisionCooldown','Impact repeat suppression (seconds)',0,3,'%.2f')
    im.TextWrapped('Confirmed impacts use squared closing speed above the minimum, with a bounded mass factor. One damaging event per vehicle within the cooldown.')
    for _,entry in ipairs({{'collisionCar','GELua cars'},{'collisionHelicopter','Helicopters'},
      {'collisionPlane','Airplanes'},{'collisionBoat','Boats'},
      {'collisionHovercraft','Hovercraft'},{'collisionTraffic','VLua traffic'}}) do
      slider(s,entry[1],entry[2]..' collision multiplier',0,4,'%.2fx')
    end
  end)
  group('aircraftCrash','Aircraft crash explosions and smoke',function()
    slider(s,'aircraftCrashEnabled','Enable aircraft crash explosions',0,1,'%.0f')
    slider(s,'aircraftCrashMinSpeed','Minimum speed before impact (m/s)',0,100,'%.1f')
    slider(s,'aircraftCrashMinSpeedLoss','Minimum speed lost during impact (m/s)',0,100,'%.1f')
    slider(s,'aircraftRotorDetachExplosion','Detach helicopter main rotor on explosion',0,1,'%.0f')
    slider(s,'aircraftRotorDetachImpact','Detach main rotor on severe blade strike',0,1,'%.0f')
    slider(s,'aircraftRotorDetachHitSpeed','Rotor strike minimum tip speed (m/s)',0,150,'%.1f')
    im.TextWrapped('Planes and helicopters explode after a confirmed collision with sufficient incoming speed and speed loss within a short impact window. HP loss is independent. Existing Vehicle explosions handle the blast.')
    slider(s,'aircraftSmokeEnabled','Enable damaged aircraft smoke',0,1,'%.0f')
    slider(s,'aircraftSmokeBelowHp','Smoke when HP drops below (%)',0,100,'%.0f')
    slider(s,'carSmokeEnabled','Enable GELua car damage smoke',0,1,'%.0f')
    slider(s,'carSmokeBelowHp','Car smoke when HP below (%)',0,100,'%.0f')
    im.TextUnformatted('Power loss when aircraft reaches the smoke HP threshold')
    slider(s,'aircraftHeliRpmLoss','Helicopter rotor RPM reduction (%)',0,100,'%.0f')
    slider(s,'aircraftHeliThrustLoss','Helicopter lift/thrust reduction (%)',0,100,'%.0f')
    slider(s,'aircraftPlaneRpmLoss','Airplane engine/propeller RPM reduction (%)',0,100,'%.0f')
    slider(s,'aircraftPlaneThrustLoss','Airplane engine thrust reduction (%)',0,100,'%.0f')
    im.TextWrapped('Smoke attaches to damaged aircraft using the existing destruction VFX emitter pool. Water extinguishes it; reset removes it.')
  end)
  group('fuel','Fuel capacity and consumption',function()
    slider(s,'fuelEnabled','Enable fuel consumption',0,1,'%.0f')
    slider(s,'fuelStartingPercent','Starting fuel (%)',0,100,'%.0f')
    im.TextWrapped('Each GELua vehicle owns remaining litres across Tab changes. Consumption uses engine load and simulation time. Refuel restores fuel without repairing HP or flood damage.')
    for _,v in ipairs({{'Car','Cars'},{'Tank','Tanks'},
      {'Helicopter','Helicopters'},{'Plane','Airplanes'},
      {'Boat','Boats'},{'Hovercraft','Hovercraft'}}) do
      local k=v[1]
      im.Separator()
      im.TextUnformatted(v[2])
      slider(s,'fuel'..k..'Capacity','Capacity (L)##fuel_'..k,1,k=='Plane' and 10000 or 5000,'%.0f')
      slider(s,'fuel'..k..'Idle','Idle burn (L/h)##fuel_'..k,0,1000,'%.1f')
      slider(s,'fuel'..k..'Max','Maximum burn (L/h)##fuel_'..k,0,4000,'%.1f')
    end
  end)
  group('guns','Machine-gun health and localized damage',function()
    slider(s,'gunEnabled','Enable primary / secondary gun HP damage',0,1,'%.0f')
    slider(s,'gunDamage','HP lost per confirmed round',0,100,'%.2f')
    slider(s,'gunPanelEnabled','Damage GELua / VLua car panels',0,1,'%.0f')
    slider(s,'gunPanelHits','Hits on one panel before detaching',1,60,'%.0f')
    slider(s,'gunPanelRadius','Panel hit localization (m)',0.05,3,'%.2f')
    slider(s,'gunAircraftEnabled','Enable aircraft part shredding',0,1,'%.0f')
    slider(s,'gunAircraftHits','Hits on one aircraft part before detaching',1,100,'%.0f')
    slider(s,'gunAircraftRadius','Aircraft hit localization (m)',0.05,5,'%.2f')
    im.TextWrapped('Hits affect only the confirmed projectile recipient. Damage is cumulative per panel or structural aircraft part. Existing debris systems own detachment.')
  end)
  group('tank','Tank armor resistance',function()
    im.TextWrapped('Applies to vehicles classified as tanks by their converted GTA SA vehicle definition. Each setting multiplies the normal HP loss; 0 means no HP damage from that source.')
    slider(s,'tankGunMultiplier','Machine-gun damage multiplier',0,1,'%.2fx')
    slider(s,'tankExplosionMultiplier','Explosion damage multiplier',0,1,'%.2fx')
    slider(s,'tankCollisionMultiplier','Collision damage multiplier',0,1,'%.2fx')
  end)
  group('multipliers','Explosion vulnerability by vehicle class',function()
    for _,entry in ipairs({{'explosionCar','GELua cars'},{'explosionHelicopter','Helicopters'},
      {'explosionPlane','Airplanes'},{'explosionBoat','Boats'},
      {'explosionHovercraft','Hovercraft'},{'explosionTraffic','VLua traffic'}}) do
      slider(s,entry[1],entry[2]..' damage multiplier',0,4,'%.2fx')
    end
  end)
  im.Separator()
  im.TextUnformatted('Current vehicles')
  local rows=extensions.envTraffic.getDamageVehicleRows()
  for i=1,#rows do
    local v=rows[i]
    if v.kind=='gelua' then
      im.TextUnformatted(string.format('GELua #%d | %s | %.0f HP | %.1f/%.0f L%s',
        v.id,v.model or '?',v.health or s.maximum,v.fuelRemaining or 0,v.fuelCapacity or 0,
        v.disabled and ' | DISABLED' or ''))
      im.SameLine()
      if im.SmallButton('Refuel##fuel_'..v.id) then extensions.envTraffic.refuelDamageVehicle('gelua',v.id) end
    else
      im.TextUnformatted(string.format('VLua #%d | %s | %.0f HP%s',
        v.id,v.model or '?',v.health or s.maximum,v.disabled and ' | DISABLED' or ''))
    end
  end
  if #rows==0 then im.TextUnformatted('No vehicles spawned') end
  im.Separator()
  if im.Button('Reset health settings to defaults') then settings.resetDefaults() end
  if s.saveError then im.TextWrapped('Health save error: '..s.saveError)
  else im.TextUnformatted(s.savePending and 'Health settings: saving' or 'Health settings: saved') end
  im.TextUnformatted('Saved in /settings/envtraffic/health.json')
end
return M
