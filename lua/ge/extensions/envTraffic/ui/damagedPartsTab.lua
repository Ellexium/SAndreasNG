-- Persisted physical window damage tuning, kept outside sound settings.
local M={}
local im=ui_imgui
local settings=require('envTraffic/config/damagedPartsSettings')
local healthSettings=require('envTraffic/config/healthSettings')
local pointers={}
local function slider(current,key,label,minimum,maximum,format)
  local ptr=pointers[key]
  if not ptr then ptr=im.FloatPtr(current[key] or 0);pointers[key]=ptr end
  ptr[0]=tonumber(current[key]) or 0
  if im.SliderFloat(label..'##damaged_parts_'..key,ptr,minimum,maximum,format or '%.2f') then
    settings.set(key,ptr[0])
  end
end
local chancePtr=im.FloatPtr(0)
local function percentSlider(s,key,label)
  chancePtr[0]=(tonumber(s[key]) or 0)*100
  if im.SliderFloat(label..'##damaged_parts_'..key,chancePtr,0,100,'%.0f%%') then
    settings.set(key,chancePtr[0]/100)
  end
end
local expandedKinds={}
local kinds={{'door','Doors'},{'hood','Hoods / bonnets'},{'trunk','Trunks / tailgates'},
  {'bumper','Bumpers'},{'fender','Fenders'},{'spoiler','Spoilers'},{'other','Other removable panels'}}
local function typeSettings(s,id,label)
  local prefix='closure_'..id..'_'
  -- BeamNG's ui_imgui does not expose TreeNode on supported builds.
  -- Use persistent buttons, as the main EnvTraffic UI already does.
  local expanded=expandedKinds[id]==true
  if im.Button((expanded and '[-] ' or '[+] ')..label..'##closure_damage_'..id) then
    expanded=not expanded
    expandedKinds[id]=expanded
  end
  if expanded then
    slider(s,prefix..'enabled','Allow impact detachment',0,1,'%.0f')
    im.TextWrapped('Qualification mode: 0 = impulse, 1 = speed, 2 = both, 3 = either')
    slider(s,prefix..'mode','Qualifying hit mode',0,3,'%.0f')
    slider(s,prefix..'impulse','Minimum impact impulse (N*s)',100,30000,'%.0f')
    slider(s,prefix..'speed','Minimum approach speed (m/s)',0.5,45,'%.1f')
    slider(s,prefix..'hits','Number of qualifying hits to detach',1,12,'%.0f')
    percentSlider(s,prefix..'damageDetachChance','Damaging hit instant-detach probability')
    im.TextUnformatted('Eligible hit sources (0 = off, 1 = on)')
    slider(s,prefix..'world','Terrain / static-world impacts',0,1,'%.0f')
    slider(s,prefix..'native','Native JBeam vehicle impacts',0,1,'%.0f')
    slider(s,prefix..'gelua','Other GELua vehicle impacts',0,1,'%.0f')
    slider(s,prefix..'ambient','Ambient traffic impacts',0,1,'%.0f')
    slider(s,prefix..'tank','Tank shells can detach this type',0,1,'%.0f')
    slider(s,prefix..'hinge','Allow physical hinge overload',0,1,'%.0f')
    slider(s,prefix..'hingeStrain','Hinge failure strain threshold',1,12,'%.1f')
  end
end
local healthPtr=im.FloatPtr(0)
local chosenKind,chosenId=nil,nil
local selectorPage=1
local function renderDisabledControls()
  im.TextUnformatted('Vehicle disabling')
  im.TextWrapped('Shut down propulsion, controls, engine audio, lights and VLua traffic decisions. The chassis remains physically simulated. Handbrake remains available.')
  local api=extensions.envTraffic
  local rows=api.getDamageVehicleRows()
  if #rows==0 then im.TextUnformatted('No vehicles spawned');return end
  if not chosenId then chosenKind,chosenId=rows[1].kind,rows[1].id end
  local found=false
  for i=1,#rows do
    local v=rows[i]
    if v.kind==chosenKind and v.id==chosenId then found=true;break end
  end
  if not found then chosenKind,chosenId=rows[1].kind,rows[1].id end
  local pages=math.ceil(#rows/10)
  selectorPage=math.min(selectorPage,pages)
  if im.Button('Previous##disable_page') then selectorPage=math.max(1,selectorPage-1) end
  im.SameLine()
  im.TextUnformatted(string.format('%d / %d',selectorPage,pages))
  im.SameLine()
  if im.Button('Next##disable_page') then selectorPage=math.min(pages,selectorPage+1) end
  for i=(selectorPage-1)*10+1,math.min(#rows,selectorPage*10) do
    local v=rows[i]
    local label=string.format('%s%s #%d %s%s',chosenKind==v.kind and chosenId==v.id and '[*] ' or '',v.kind=='gelua' and 'GELua' or 'VLua',v.id,v.model or '?',v.disabled and (v.waterDisabled and ' [DISABLED: WATER]' or ' [DISABLED]') or '')
    if im.Button(label..'##disable_vehicle_'..v.kind..v.id) then
      chosenKind,chosenId=v.kind,v.id
    end
  end
  local selected
  for i=1,#rows do
    if rows[i].kind==chosenKind and rows[i].id==chosenId then selected=rows[i];break end
  end
  if selected then
    local maximum=healthSettings.get().maximum
    healthPtr[0]=selected.health
    if im.SliderFloat('Vehicle health (HP)##damage_selected_health',healthPtr,0,maximum,'%.0f HP') then
      api.setDamageVehicleHealth(chosenKind,chosenId,healthPtr[0])
    end
    if selected.locked then
      im.TextUnformatted('DISABLED: reset or recycle required')
    elseif im.Button((selected.manualDisabled and 'Enable vehicle' or 'DISABLE vehicle')..'##damage_operational_toggle') then
      api.setVehicleDisabled(chosenKind,chosenId,not selected.manualDisabled)
    end
    im.SameLine()
    if im.Button('EXPLODE vehicle##damage_explode_vehicle') then
      api.explodeDamageVehicle(chosenKind,chosenId)
    end
  end
end
function M.render()
  local s=settings.snapshot()
  renderDisabledControls()
  im.Separator()
  im.TextUnformatted('Windscreen and physical glass damage')
  im.TextWrapped('Damage-authorized frontal impacts meeting the configured threshold can break an authored windscreen OK/DAM mesh without touching the glass box. Each collision episode makes at most one probability roll.')
  slider(s,'windshieldFrontalChance','Frontal windscreen break chance',0,1,'%.2f')
  slider(s,'windshieldFrontalImpulseNs','Frontal break minimum impulse (N*s)',7000,120000,'%.0f')
  slider(s,'windshieldFrontalSpeed','Frontal break minimum speed (m/s)',.5,30,'%.2f')
  im.Separator()
  im.TextUnformatted('Direct windscreen glass contacts')
  slider(s,'windshieldImpulseNs','Direct glass break impulse (N*s)',100,12000,'%.0f')
  slider(s,'windshieldSpeed','Direct glass break speed (m/s)',.5,30,'%.2f')
  im.TextWrapped('Direct glass-box impacts retain their original independent thresholds. Visual breaking requires the converted vehicle to contain an authored windscreen OK/DAM pair. This does not override player-interaction damage authorization.')
  im.Separator()
  im.TextUnformatted('Detachable closures and body panels')
  im.TextWrapped('Qualifying impacts count once per collision episode per panel. Each type also has a probability of detaching immediately on a visual-damage-level collision, even when its normal detachment thresholds are not met. 0.00 disables this extra chance.')
  for _,kind in ipairs(kinds) do typeSettings(s,kind[1],kind[2]) end
  im.Separator()
  im.TextUnformatted('Tank projectile: nearest surviving removable panels')
  slider(s,'closure_tankRadius','Maximum distance to impact (m)',0.15,4,'%.2f')
  slider(s,'closure_tankMaxParts','Maximum nearby panels per impact',1,8,'%.0f')
  slider(s,'closure_tankInstant','Tank shell detaches immediately (0 = count as hit)',0,1,'%.0f')
  slider(s,'closure_tankKick','Detached panel projectile throw (m/s)',0,25,'%.1f')
  if im.Button('Reset damaged-parts tuning to defaults') then settings.resetDefaults() end
  if s.saveError then im.TextWrapped('Damaged-parts save error: '..tostring(s.saveError))
  else im.TextUnformatted(s.savePending and 'Damaged-parts settings: saving' or 'Damaged-parts settings: saved') end
  im.TextUnformatted('Saved in /settings/envtraffic/damaged_parts.json')
end
return M
