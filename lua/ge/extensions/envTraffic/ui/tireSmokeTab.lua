local M={}
local im=ui_imgui
local ptrs={}
local function toggle(s,key,label)
  if im.Button((s[key] and '[X] ' or '[ ] ')..label..'##tiresmoke_'..key) then
    envTraffic.saTireSmokeSetSetting(key,not s[key])
  end
end
local function slider(s,key,label,lo,hi,fmt)
  local ptr=ptrs[key]
  if not ptr then ptr=im.FloatPtr(s[key] or 0);ptrs[key]=ptr end
  ptr[0]=tonumber(s[key]) or 0
  if im.SliderFloat(label..'##tiresmoke_'..key,ptr,lo,hi,fmt or '%.2f') then
    envTraffic.saTireSmokeSetSetting(key,ptr[0])
  end
end
function M.render()
  local s=envTraffic.saTireSmokeGetSettings() or {}
  local stat=envTraffic.saTireSmokeSnapshot() or {}
  im.TextWrapped('Manual GELua vehicle only. Per-wheel smoke density follows physically grounded tire slip. Dually rear tires also emit at their inner tire positions.')
  toggle(s,'enabled','Enable manual tire smoke')
  im.Separator()
  im.TextUnformatted('Smoke-producing slip')
  toggle(s,'lockup','Wheel lockup')
  toggle(s,'lateral','Sideways sliding')
  toggle(s,'wheelspin','Driven wheelspin')
  im.Separator()
  im.TextUnformatted('Intensity')
  slider(s,'minSlipMps','Slip speed to begin smoke (m/s)',0.2,15,'%.2f')
  slider(s,'fullSlipMps','Slip speed for full smoke (m/s)',1,40,'%.1f')
  slider(s,'density','Smoke density multiplier',0,2.5,'%.2f')
  slider(s,'puffSizeScale','Smoke puff size multiplier',0.25,4,'%.2fx')
  im.Separator()
  im.TextUnformatted('Mod-owned tire smoke color (RGB multipliers)')
  slider(s,'tintR','Red intensity',0,1,'%.2f')
  slider(s,'tintG','Green intensity',0,1,'%.2f')
  slider(s,'tintB','Blue intensity',0,1,'%.2f')
  if im.Button('Brown smoke preset##tiresmoke_brown') then
    envTraffic.saTireSmokeSetSetting('tintR',1)
    envTraffic.saTireSmokeSetSetting('tintG',0.68)
    envTraffic.saTireSmokeSetSetting('tintB',0.39)
  end
  im.SameLine()
  if im.Button('Original grey##tiresmoke_grey') then
    envTraffic.saTireSmokeSetSetting('tintR',1)
    envTraffic.saTireSmokeSetSetting('tintG',1)
    envTraffic.saTireSmokeSetSetting('tintB',1)
  end
  im.TextWrapped('Color changes affect tire smoke only. Scrape smoke stays grey. Surface filtering is unchanged: dirt, grass, sand and other non-road surfaces do not currently emit this skid smoke.')
  slider(s,'drawDistanceM','Maximum smoke distance (m)',20,350,'%.0f')
  if im.Button('Test smoke at manual wheel##tiresmoke') then envTraffic.saTireSmokePreview() end
  im.SameLine()
  if im.Button('Reset tire smoke settings##tiresmoke') then envTraffic.saTireSmokeResetDefaults() end
  im.Text(string.format('Emitter nodes %d/6 | active %d | peak %d | position updates %d',
    stat.created or 0,stat.active or 0,stat.peak or 0,stat.moves or 0))
  im.TextWrapped('Particle texture: '..tostring(stat.texture or 'unknown'))
  if stat.sizeError then im.TextWrapped('Puff size update: '..tostring(stat.sizeError)) end
  if stat.tintError then im.TextWrapped('Smoke tint update: '..tostring(stat.tintError)) end
  im.TextWrapped('Size and RGB tint modify the four mod-owned ParticleData keyframes and reload the datablock. Existing particles are not individually recolored.')
  im.Text(string.format('Smoke initialization: %s | attempts %d | retry %.1fs',
    tostring(stat.prepareStage or 'unknown'),stat.prepareAttempts or 0,stat.retryInS or 0))
  if stat.lastError then im.TextWrapped('Smoke emitter error: '..tostring(stat.lastError)) end
  if stat.previewError then im.TextWrapped('Test smoke: '..tostring(stat.previewError)) end
  if s.saveError then im.TextWrapped('Settings save error: '..tostring(s.saveError)) end
  im.TextUnformatted(s.savePending and 'Settings: save pending' or 'Settings: saved')
  im.TextWrapped('Intensity is measured per tire and converted into ten particle-density levels. Smoke fades by particle lifetime after slipping ends. It does not change tire forces, surface friction, or native JBeam particles.')
end
return M
