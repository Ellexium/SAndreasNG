local M={}
local im=ui_imgui
local ptrs={}
local function toggle(s,key,label)
  if im.Button((s[key] and '[X] ' or '[ ] ')..label..'##skidmarks_'..key) then
    envTraffic.saSkidmarksSetSetting(key,not s[key])
  end
end
local function slider(s,key,label,lo,hi,format)
  local ptr=ptrs[key]
  if not ptr then ptr=im.FloatPtr(s[key] or 0);ptrs[key]=ptr end
  ptr[0]=tonumber(s[key]) or 0
  if im.SliderFloat(label..'##skidmarks_'..key,ptr,lo,hi,format or '%.2f') then
    envTraffic.saSkidmarksSetSetting(key,ptr[0])
  end
end
function M.render()
  local s=envTraffic.saSkidmarksGetSettings() or {}
  local stat=envTraffic.saSkidmarksSnapshot() or {}
  im.TextWrapped('GELua cars only. Dynamic projected tire marks; ambient VLua traffic and native vehicle skidmarks are untouched.')
  toggle(s,'enabled','Enable manual skidmarks')
  im.Separator()
  im.TextUnformatted('Trigger conditions')
  toggle(s,'lockup','Wheel lockup')
  toggle(s,'lateral','Sideways sliding')
  toggle(s,'wheelspin','Driven wheelspin')
  im.Separator()
  im.TextUnformatted('Appearance and sensitivity')
  slider(s,'minSlipMps','Minimum slip speed (m/s)',0.2,15,'%.2f')
  slider(s,'fullSlipMps','Slip speed for darkest marks (m/s)',1,40,'%.1f')
  slider(s,'opacity','Mark opacity',0,1,'%.2f')
  slider(s,'widthScale','Tire-width multiplier',0.3,2.5,'%.2f')
  im.Separator()
  im.TextUnformatted('Segment storage and rendering')
  slider(s,'spacingM','Segment spacing (m)',0.08,0.75,'%.2f')
  slider(s,'maxGapM','Maximum trail gap (m)',0.5,8,'%.2f')
  slider(s,'drawDistanceM','Draw distance (m)',20,400,'%.0f')
  slider(s,'maxSegments','Maximum retained marks',50,3000,'%.0f')
  slider(s,'lifetimeS','Mark lifetime (s)',5,600,'%.0f')
  if im.Button('Test strip at manual wheel##skidmarks') then envTraffic.saSkidmarksPreview() end
  im.SameLine()
  if im.Button('Clear skidmarks##skidmarks') then envTraffic.saSkidmarksClear() end
  im.SameLine()
  if im.Button('Reset skidmark settings##skidmarks') then envTraffic.saSkidmarksResetDefaults() end
  im.Text(string.format('Stored %d | submitted %d | created %d | disconnected trails %d',
    stat.segments or 0,stat.visible or 0,stat.created or 0,stat.dropped or 0))
  im.TextUnformatted(stat.renderer and (stat.validated and 'DynamicDecalMgr: submitted successfully' or 'DynamicDecalMgr: present, not yet verified') or 'DynamicDecalMgr: not detected')
  if stat.lastError then im.TextWrapped('Decal submission error: '..stat.lastError) end
  if s.saveError then im.TextWrapped('Settings save error: '..tostring(s.saveError)) end
  im.TextUnformatted(s.savePending and 'Settings: save pending' or 'Settings: saved')
  im.TextWrapped('Skidmarks are held in a bounded pool and submitted within the selected draw distance of any active camera. Submitted counts are not proof of native viewport visibility. First-pass projection uses physical ground contacts and a tarmac rubber texture.')
end
return M
