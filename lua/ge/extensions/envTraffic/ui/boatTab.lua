local M={}
local im=ui_imgui
local ffi=require('ffi')
local collisionAudioTab=require('envTraffic/ui/audioTab')
local boatSearch=im.ArrayChar(96)
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

local boatMessage=nil
function M.render(p,snapshot)
  p=p or {}
  section('GTA San Andreas Boats')
  im.TextWrapped('Converter-authored /EnvTraffic_Boats/ DAE, materials, Rockstar hull COL, base handling and % boat handling. Standalone GELua physics; no wheel dummy requirement.')
  if im.Button('Refresh boat catalogue##boats') then
    local ok,err=pcall(envTraffic.refreshVehicleList)
    boatMessage=ok and 'Catalog refreshed' or tostring(err)
  end
  im.SameLine()
  im.Text('Installed: '..tostring(#(p.catalog or {})))
  im.InputText('Search boats##boatSearch',boatSearch,96)
  local query=ffi.string(boatSearch):lower()
  local opened=type(im.BeginTable)=='function' and im.BeginTable('envtc_boat_catalog',3)
  if opened and im.TableSetupColumn then
    im.TableSetupColumn('Model');im.TableSetupColumn('Instances');im.TableSetupColumn('Actions');im.TableHeadersRow()
  end
  for _,id in ipairs(p.catalog or {}) do
    if query=='' or id:lower():find(query,1,true) then
      if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
      im.TextUnformatted(id)
      local count,last=0,nil
      for _,row in ipairs((snapshot and snapshot.geLuaVehicles) or {}) do
        if row.kind=='boat' and row.model==id then count=count+1;last=row.id end
      end
      if opened then im.TableSetColumnIndex(1) else im.SameLine() end
      im.Text(tostring(count))
      if opened then im.TableSetColumnIndex(2) else im.SameLine() end
      if im.SmallButton('Spawn##boat_'..id) then
        local ok,why=envTraffic.saBoatSetModel(id)
        if ok then ok,why=envTraffic.saBoatSpawn() end
        boatMessage=ok and ('Spawned boat #'..tostring(why)) or tostring(why)
      end
      if last then
        im.SameLine()
        if im.SmallButton('Delete##boat_'..id) then
          local ok,reason=envTraffic.geLuaDelete(last)
          if not ok then boatMessage=tostring(reason) end
        end
      end
    end
  end
  if opened then im.EndTable() end
  collisionAudioTab.renderAircraftStartup('boat')
  if #(p.catalog or {})==0 then im.TextWrapped('No converted boats detected. Install EnvTraffic_Boats assets and refresh.') end
  if p.selectedId then
    im.Separator()
    im.Text(string.format('Selected GELua boat #%d / %s',p.selectedId,tostring(p.model)))
    if im.Button(p.cameraEnabled and 'Detach camera##boat' or 'Attach camera##boat') then
      local ok,why=envTraffic.saBoatSetCameraEnabled(not p.cameraEnabled)
      if not ok then boatMessage=tostring(why) end
    end
    im.SameLine()
    if im.Button('Respawn##boat') then
      local ok,why=envTraffic.geLuaReset(p.selectedId)
      boatMessage=ok and 'Respawned' or tostring(why)
    end
    im.SameLine()
    if im.Button('Delete selected##boat') then
      local ok,why=envTraffic.geLuaDelete(p.selectedId)
      boatMessage=ok and 'Deleted' or tostring(why)
    end
    im.TextWrapped('W forward / S reverse; Q and E steer. F7 drop at camera. Plane action map is reused for keyboard routing.')
    im.Text('Handling: '..tostring(p.baseHandlingLine or ''))
    im.Text('Boat %: '..tostring(p.boatHandlingLine or ''))
    im.Text(string.format('Speed %.1f km/h | forward %.1f | immersion %.1f%% | grounded %s',
      p.speedKmh or 0,p.forwardKmh or 0,(p.immersion or 0)*100,p.grounded and 'yes' or 'no'))
    im.Text(string.format('Throttle %.2f | lift %.2f | thrust %.2f | planing %.2f | ticks %d',
      p.throttle or 0,p.liftMps2 or 0,p.thrustMps2 or 0,p.planing or 0,p.ticks or 0))
    if p.error then im.TextWrapped('Boat error: '..tostring(p.error)) end
  end
  if boatMessage then im.TextWrapped('Boat action: '..tostring(boatMessage)) end
end

local boatTunerExpanded=false
local boatTunerMessage=nil
local boatRollPtr=im.FloatPtr(1)
local boatFloatPtr=im.FloatPtr(1)
local boatPlaningDepthPtr=im.FloatPtr(0.25)
local boatMaxImmersionPtr=im.FloatPtr(0.75)

function M.renderHandlingTuner()
  im.Separator()
  if im.Button((boatTunerExpanded and '[-] ' or '[+] ')..'Boat Handling Tuner (GLOBAL)##boatHandlingTunerToggle') then
    boatTunerExpanded=not boatTunerExpanded
  end
  if not boatTunerExpanded then return end
  im.TextWrapped('These settings apply live to ALL GELua boats, including already spawned boats. They do not modify the original GTA handling lines or car suspension.')
  local cfg=envTraffic.getBoatHandlingTuning() or {}
  boatRollPtr[0]=cfg.steeringRollMultiplier or 1
  if im.SliderFloat('Propulsion steering roll##boatSteerRoll',boatRollPtr,0,1.5,'%.2fx') then
    local ok,err=envTraffic.setBoatHandlingTuning('steeringRollMultiplier',boatRollPtr[0])
    boatTunerMessage=ok and 'Global boat roll setting saved' or tostring(err)
  end
  if im.IsItemHovered and im.IsItemHovered() and im.SetTooltip then
    im.SetTooltip('Scales ONLY propulsion-generated roll torque. 0x removes it; 1x matches V496. Buoyancy righting and collision roll stay active.')
  end
  boatFloatPtr[0]=cfg.buoyancyMultiplier or 1
  if im.SliderFloat('Buoyancy / floating height##boatBuoyancy',boatFloatPtr,0.55,1.25,'%.2fx') then
    local ok,err=envTraffic.setBoatHandlingTuning('buoyancyMultiplier',boatFloatPtr[0])
    boatTunerMessage=ok and 'Global boat buoyancy setting saved' or tostring(err)
  end
  if im.IsItemHovered and im.IsItemHovered() and im.SetTooltip then
    im.SetTooltip('Scales existing COL-sphere buoyancy force. Lower values make boats sit deeper; 1x matches V496. Does not shift the hull mesh or water level.')
  end
  boatPlaningDepthPtr[0]=cfg.planingPropellerDepthM or 0.25
  if im.SliderFloat('Max planing elevation (min propeller depth)##boatPlaningDepth',boatPlaningDepthPtr,0,1,'%.2f m') then
    local ok,err=envTraffic.setBoatHandlingTuning('planingPropellerDepthM',boatPlaningDepthPtr[0])
    boatTunerMessage=ok and 'Global boat planing limit saved' or tostring(err)
  end
  if im.IsItemHovered and im.IsItemHovered() and im.SetTooltip then
    im.SetTooltip('Minimum propeller depth below the water surface before extra speed-based planing lift is allowed. Lift smoothly fades over the next 0.50 m of depth. Does not change stationary buoyancy or forcibly move the hull.')
  end
  boatMaxImmersionPtr[0]=cfg.maxHullImmersion or 0.75
  if im.SliderFloat('Maximum hull immersion##boatMaxImmersion',boatMaxImmersionPtr,0.5,0.95,'%.2f') then
    local ok,err=envTraffic.setBoatHandlingTuning('maxHullImmersion',boatMaxImmersionPtr[0])
    boatTunerMessage=ok and 'Global boat immersion limit saved' or tostring(err)
  end
  if im.IsItemHovered and im.IsItemHovered() and im.SetTooltip then
    im.SetTooltip('Maximum normalized underwater hull volume during powered steering. Downward propeller thrust fades near this level; additional upward recovery acts above it. Not a hard depth or position clamp.')
  end
  im.TextWrapped('Steering roll and buoyancy default to 1.00x. Planing depth defaults to 0.25 m. Maximum hull immersion defaults to 0.75 (75% submerged volume).')
  if im.Button('Reset global boat tuning##resetGlobalBoatTuning') then
    local ok,err=envTraffic.resetBoatHandlingTuning()
    boatTunerMessage=ok and 'Global boat tuning reset and saved' or tostring(err)
  end
  if boatTunerMessage then im.TextUnformatted(boatTunerMessage) end
  local err=envTraffic.getBoatHandlingTuningError()
  if err then im.TextUnformatted('Boat settings save error: '..tostring(err)) end
  im.TextUnformatted('Saved in settings/envtraffic/envtraffic_boat_handling_tuning.json')
end

return M
