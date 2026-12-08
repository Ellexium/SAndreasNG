local M={}
local function category(actions,name,show)
  local action=actions[name]
  if not action then return false end -- Action registration may not have completed on extension reload.
  local cat=show and 'vehicle_specific' or 'vehicle'
  if action.cat==cat then return false end
  action.cat=cat
  return true
end
local function classify(primary,secondary,tank,kind,gear)
  local actions=core_input_actions.getActiveActions()
  local changed=category(actions,'envTraffic_saPrimaryFire',primary)
  if category(actions,'envTraffic_saSecondaryFire',secondary) then changed=true end
  if category(actions,'envTraffic_saTankCameraAimHold',tank) then changed=true end
  if category(actions,'envTraffic_saHeliPrimaryFire',kind=='helicopter' and primary) then changed=true end
  if category(actions,'envTraffic_saHeliSecondaryFire',kind=='helicopter' and secondary) then changed=true end
  if category(actions,'envTraffic_saPlanePrimaryFire',kind=='plane' and primary) then changed=true end
  if category(actions,'envTraffic_saPlaneSecondaryFire',kind=='plane' and secondary) then changed=true end
  if category(actions,'envTraffic_saPlaneToggleGear',gear) then changed=true end
  return changed
end
function M.refresh(entry,trafficTank,announce)
  local primary,secondary,tank,gear=false,false,false,false
  local kind
  if entry and not entry.instance.managedControl then
    local rig=entry.instance
    kind=entry.kind
    if entry.kind=='car' then
      tank=rig.getTankFiringTransform()~=nil
      primary=tank
    elseif entry.kind=='plane' or entry.kind=='helicopter' then
      local missile=rig.hasMissileWeapon()
      local gun=rig.hasMachineGunWeapon()
      primary=missile or gun
      secondary=missile and gun
      if kind=='plane' then
        local status=rig.getGearStatus()
        gear=status and status.retractable
      end
    end
  elseif trafficTank then
    primary=true;tank=true
  end
  local changed=classify(primary,secondary,tank,kind,gear)
  if changed then core_input_bindings.notifyUI('EnvTraffic vehicle control capabilities') end
  if (announce or changed) and ui_bindingsLegend then
    local id=be:getPlayerVehicleID(0)
    if id then
      -- Logical carrier handoffs do not emit a native vehicle switch.
      -- Refresh only the legend, not the global vehicle-switch hook.
      ui_bindingsLegend.onVehicleSwitched(-1,id,0)
    else
      ui_bindingsLegend.enableShowVehicleSpecificActions(false)
      ui_bindingsLegend.sendDataToUI()
    end
  end
end
function M.reset()
  classify(false,false,false)
end
return M
