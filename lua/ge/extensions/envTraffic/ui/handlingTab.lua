local M={}
local im=ui_imgui
local ffi=require('ffi')
local surfaces=require('envTraffic/physics/surfaceTypes')

local handlingModelInput=im.ArrayChar(90)
local handlingEditMode='global'
local handlingSections={gta=true,interpretation=true,ground=false,surfaces=true,sinking=true,telemetry=true}
local handlingError=nil
local handlingSpecs={
  {id='springMultiplier',label='Spring force multiplier',group='gta',default=1,fmt='%.4f',hint='Applied to the GTA suspensionForce field (does not modify handling.cfg)'},
  {id='dampingMultiplier',label='Suspension damping multiplier',group='gta',default=1,fmt='%.4f',hint='Applied to authored suspensionDamping'},
  {id='tractionSuspensionMultiplier',label='Suspension-to-grip coupling multiplier',group='interpretation',default=1,fmt='%.4f',hint='Controls the existing coupling of compression/spring force to tire adhesion'},
  {id='antiDiveMultiplier',label='Anti-dive interpretation multiplier',group='interpretation',default=1,fmt='%.4f',hint='Multiplier for authored suspensionAntiDive'},
  {id='springConversion',label='Spring-force conversion constant',group='interpretation',default=0.016,fmt='%.5f',hint='Original solver literal: 0.016'},
  {id='dampingFrameLimit',label='Per-frame damping limit',group='interpretation',default=0.25,fmt='%.4f',hint='Original clamp: 0.25'},
  {id='dampingSpringCap',label='Damping vs spring-force cap',group='interpretation',default=2.0,fmt='%.4f',hint='Original cap multiplier: 2.0'},
  {id='surfaceAsphaltGrip',label='Asphalt/concrete grip',group='surfaces',default=1,fmt='%.3f'},
  {id='surfaceGravelGrip',label='Gravel grip',group='surfaces',default=0.68,fmt='%.3f'},
  {id='surfaceDirtGrip',label='Dirt grip',group='surfaces',default=0.72,fmt='%.3f'},
  {id='surfaceSandGrip',label='Sand grip',group='surfaces',default=0.42,fmt='%.3f'},
  {id='surfaceGrassGrip',label='Grass grip',group='surfaces',default=0.73,fmt='%.3f'},
  {id='surfaceMudGrip',label='Mud grip',group='surfaces',default=0.38,fmt='%.3f'},
  {id='surfaceRockGrip',label='Rock grip',group='surfaces',default=0.88,fmt='%.3f'},
  {id='surfaceSnowGrip',label='Snow grip',group='surfaces',default=0.40,fmt='%.3f'},
  {id='surfaceIceGrip',label='Ice grip',group='surfaces',default=0.16,fmt='%.3f'},
  {id='surfaceAsphaltSinkM',label='Asphalt/concrete sinking (m)',group='sinking',default=0,fmt='%.4f'},
  {id='surfaceGravelSinkM',label='Gravel sinking (m)',group='sinking',default=0.017,fmt='%.4f'},
  {id='surfaceDirtSinkM',label='Dirt sinking (m)',group='sinking',default=0.027,fmt='%.4f'},
  {id='surfaceSandSinkM',label='Sand sinking (m)',group='sinking',default=0.042,fmt='%.4f'},
  {id='surfaceGrassSinkM',label='Grass sinking (m)',group='sinking',default=0.022,fmt='%.4f'},
  {id='surfaceMudSinkM',label='Mud sinking (m)',group='sinking',default=0.055,fmt='%.4f'},
  {id='surfaceRockSinkM',label='Rock sinking (m)',group='sinking',default=0.010,fmt='%.4f'},
  {id='surfaceSnowSinkM',label='Snow sinking (m)',group='sinking',default=0.034,fmt='%.4f'},
  {id='surfaceIceSinkM',label='Ice sinking (m)',group='sinking',default=0,fmt='%.4f'},
  {id='surfaceSinkSpacingM',label='Unevenness spacing (m)',group='sinking',default=1.8,fmt='%.3f',hint='Positive spatial length scale, without a tuning maximum; smaller means quicker fluctuations while moving'},
  {id='tireGroundSlopM',label='Ground contact slop (m)',group='ground',default=0.003,fmt='%.5f',hint='Hard tire/terrain boundary tolerance; experimental'},
  {id='tireGroundMaxShiftM',label='Ground positional recovery maximum (m)',group='ground',default=0.14,fmt='%.4f',hint='Max split correction of deep tire penetration; experimental'},
}
local handlingPointers={}
for _,item in ipairs(handlingSpecs) do handlingPointers[item.id]=im.FloatPtr(item.default) end
function M.render()
  local snapshot=envTraffic.getHandlingTuning()
  local rawId=ffi.string(handlingModelInput):lower():match('^%s*(.-)%s*$')
  local validId=rawId~='' and rawId:match('^[%w_%-]+$') and #rawId<=80
  im.TextUnformatted('Wheel dimensions (GELua + VLua)')
  local wheelMode=envTraffic.getWheelSizingMode()
  for _,choice in ipairs({
    {'geometry','Geometry'}, {'ide_ratio','IDE ratio (default)'}, {'ide_absolute','IDE absolute'},
  }) do
    if im.Button((wheelMode==choice[1] and '[X] ' or '[ ] ')..choice[2]..'##wheelMode_'..choice[1]) then
      local ok,reason=envTraffic.setWheelSizingMode(choice[1])
      if ok then handlingError=nil else handlingError=reason end
      if ok then wheelMode=choice[1] end
    end
    im.SameLine()
  end
  im.NewLine()
  im.TextWrapped('Geometry: converter wheel radius unchanged. IDE ratio: keep its front radius, scale the rear using the original GTA IDE ratio. IDE absolute: original IDE front/rear diameters x 0.8 / 2. Existing spawned cars retain their previous dimensions until respawned.')
  im.TextWrapped('The PM wheel meshes are resized at creation without changing the DAE files. The distant native 50 m shell retains its authored geometry.')
  local wheelError=envTraffic.getWheelSizingError()
  if wheelError then im.TextWrapped('Wheel sizing settings error: '..tostring(wheelError)) end
  im.TextUnformatted('Saved in settings/envtraffic/envtraffic_wheel_sizing.json')
  im.Separator()
  im.TextUnformatted('Live handling interpretation (GELua + VLUA)')
  im.TextWrapped('Suspension retains the original defaults. Verified non-paved terrain now applies the surface multipliers below. Original GTA handling data remains unchanged. Changes save automatically.')
  if im.Button(handlingEditMode=='global' and '[X] All vehicles##handlingScopeGlobal' or '[ ] All vehicles##handlingScopeGlobal') then
    handlingEditMode='global'
  end
  im.SameLine()
  if im.Button(handlingEditMode=='model' and '[X] By handling ID##handlingScopeModel' or '[ ] By handling ID##handlingScopeModel') then
    handlingEditMode='model'
  end
  if handlingEditMode=='model' then
    im.InputText('GTA handling ID##handlingModelId',handlingModelInput,90)
    im.TextWrapped('Enter the first ID in the vehicle handling.cfg line (e.g. MONSTER), not its display name. This override applies to every car using that handling ID.')
    if not validId then im.TextUnformatted('Enter a valid handling ID to edit model overrides.') end
    if validId then
      local current=snapshot.models[rawId]
      im.TextUnformatted(current and 'Overrides exist for this handling ID.' or 'No override yet: effective values inherit global tuning.')
      if current and im.Button('Remove all overrides for this ID##handlingClearModel') then
        local ok,err=envTraffic.clearHandlingTuningModel(rawId)
        if ok then handlingError=nil else handlingError=err end
      end
    end
  end
  local groupNames={
    {'gta','Suspension — GTA multipliers'},
    {'interpretation','Suspension interpretation'},
    {'ground','Ground contact constraints (experimental)'},
    {'surfaces','Per-surface tire adhesion (GELua + VLua)'},
    {'sinking','Uneven terrain / wheel sinking (GELua + VLua)'},
  }
  for _,group in ipairs(groupNames) do
    local key=group[1]
    local expanded=handlingSections[key]==true
    im.Separator()
    if im.Button((expanded and '[-] ' or '[+] ')..group[2]..'##handling_'..key) then
      expanded=not expanded;handlingSections[key]=expanded
    end
    if expanded then
      if key=='surfaces' then
        im.TextWrapped('Multiply baseline rubber adhesion by nonnegative values without a tuning maximum. Unknown/unverified geometry keeps multiplier 1. A material is accepted only when native terrain height agrees with the actual suspension contact; mesh identity cannot be proven by the current Terra API.')
      elseif key=='sinking' then
        im.TextWrapped('Requested per-wheel extra suspension sinking in metres, without a tuning maximum (physical suspension travel can still saturate). Each tire samples smooth world-anchored variation while moving. Terrain contact and collision heights remain unchanged. Zero disables sinking; unknown/unverified meshes never inherit terrain sinking.')
      end
      for _,item in ipairs(handlingSpecs) do
        if item.group==key then
          local override=handlingEditMode=='model' and validId and snapshot.models[rawId]
          local modelValue=override and override[item.id]
          local val=(modelValue~=nil and modelValue) or snapshot.global[item.id] or item.default
          local ptr=handlingPointers[item.id]
          ptr[0]=val
          if im.InputFloat(item.label..'##handling_'..item.id,ptr,0,0,item.fmt) then
            local ok,err
            if handlingEditMode=='global' then
              ok,err=envTraffic.setHandlingTuningGlobal(item.id,ptr[0])
            elseif validId then
              ok,err=envTraffic.setHandlingTuningModel(rawId,item.id,ptr[0])
            else
              ok=false;err='Please enter a valid GTA handling ID first'
            end
            if ok then handlingError=nil else handlingError=err end
          end
          if item.hint and im.IsItemHovered and im.IsItemHovered() and im.SetTooltip then
            im.SetTooltip(item.hint)
          end
          if handlingEditMode=='model' and validId then
            im.SameLine()
            if modelValue~=nil then
              if im.Button('Inherit##handlingInherit_'..item.id) then
                local ok,err=envTraffic.clearHandlingTuningModel(rawId,item.id)
                if ok then handlingError=nil else handlingError=err end
              end
            else
              im.TextUnformatted('(global)')
            end
          end
        end
      end
    end
  end
  im.Separator()
  if im.Button((handlingSections.telemetry and '[-] ' or '[+] ')..'Live manual suspension telemetry##handlingTelemetry') then
    handlingSections.telemetry=not handlingSections.telemetry
  end
  if handlingSections.telemetry then
    local t=envTraffic.getHandlingTelemetry()
    if not t then
      im.TextWrapped('Spawn a manual GELua test car to inspect its authored handling and four wheel contact values.')
    else
      local g=snapshot.global
      local specific=snapshot.models[tostring(t.handlingId):lower()] or {}
      local function effective(key)
        return specific[key] or g[key] or 1
      end
      im.TextUnformatted('Original handling ID: '..tostring(t.handlingId))
      im.TextUnformatted(string.format('Spring GTA %.4f | effective %.4f',t.springForce or 0,
        (t.springForce or 0)*effective('springMultiplier')))
      im.TextUnformatted(string.format('Damping GTA %.4f | effective %.4f',t.suspensionDamping or 0,
        (t.suspensionDamping or 0)*effective('dampingMultiplier')))
      im.TextUnformatted(string.format('Front spring bias %.3f | anti-dive %.3f | mass %.0f | turn mass %.0f',
        t.suspensionBias or 0,t.suspensionAntiDive or 0,t.mass or 0,t.turnMass or 0))
      im.TextUnformatted(string.format('Authored suspension travel: upper %.3f, lower %.3f m',
        t.upperLimit or 0,t.lowerLimit or 0))
      for _,wheel in ipairs(t.wheels or {}) do
        local id=wheel.surfaceId or 0
        local key=surfaces.gripKeys[id]
        local grip=key and effective(key) or 1
        im.TextUnformatted(string.format('%s: %s | compression %.3f | spring %.4f | surface %s | grip x%.3f | road skid FX %s',
          wheel.wheel,wheel.grounded and 'grounded' or 'air',wheel.compression or 0,
          wheel.springLimit or 0,surfaces.names[id],grip,
          surfaces.allowRoadEffects(id) and 'ON' or 'OFF'))
        im.TextUnformatted(string.format('  Suspension sinking %.1f mm | raw compression %.3f | effective %.3f',
          (wheel.surfaceSinkM or 0)*1000,wheel.rawCompression or 0,wheel.compression or 0))
        im.TextUnformatted('  Painted: '..tostring(wheel.material or 'none')..' ['..tostring(wheel.layer or '?')..'] | '..tostring(wheel.reason or 'unknown'))
        if wheel.contactZ and wheel.terrainHeight then
          im.TextUnformatted(string.format('  Contact Z %.3f | terrain Z %.3f | difference %.3f m | source %s',
            wheel.contactZ,wheel.terrainHeight,wheel.heightDifference or 0,tostring(wheel.source)))
        end
        if wheel.rayZ then
          im.TextUnformatted(string.format('  Competing ray Z %.4f | contact delta %+.4f m | class %s | id %s',
            wheel.rayZ,wheel.rayDelta,tostring(wheel.rayObjectClass or 'not returned'),tostring(wheel.rayObjectId or 'not returned')))
        end
      end
      im.TextWrapped('Telemetry is read-only and samples the manually spawned GELua vehicle. VLUA traffic uses the same tuned solver but is not sampled here.')
    end
  end
  im.Separator()
  if handlingEditMode=='global' then
    if im.Button('Reset all global handling interpretation to V266.6 defaults') then
      local ok,err=envTraffic.resetHandlingTuningGlobal()
      if ok then handlingError=nil else handlingError=err end
    end
  end
  if handlingError then im.TextUnformatted('Handling save error: '..tostring(handlingError)) end
  local err=envTraffic.getHandlingTuningError()
  if err then im.TextUnformatted('Settings file: '..tostring(err)) end
  im.TextUnformatted('Saved in settings/envtraffic/envtraffic_handling_tuning.json')
end

return M
