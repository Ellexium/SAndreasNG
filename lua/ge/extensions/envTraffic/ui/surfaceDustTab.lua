local M={}
local im=ui_imgui
local surfaces=require('envTraffic/physics/surfaceTypes')
local selected=3
local ptrs={}
local function slider(id,s,key,title,lo,hi,fmt,settingKey)
  local name=tostring(id)..'_'..(settingKey or key)
  local ptr=ptrs[name]
  if not ptr then ptr=im.FloatPtr(s[key]);ptrs[name]=ptr end
  ptr[0]=s[key]
  if im.SliderFloat(title..'##terrainDust_'..name,ptr,lo,hi,fmt or '%.2f') then
    envTraffic.saSurfaceDustSetSetting(id,settingKey or key,ptr[0])
  end
end
function M.render()
  local cfg=envTraffic.saSurfaceDustGetSettings() or {}
  local status=envTraffic.saSurfaceDustSnapshot() or {}
  im.TextWrapped('Dust clouds and flying debris share the verified supporting material at each GELua wheel. Their emitters and settings are independent. Existing asphalt tire smoke, scrape smoke and skidmarks are unchanged.')
  if im.Button((cfg.enabled and '[X] ' or '[ ] ')..'Enable terrain particles##terrainDustMaster') then
    envTraffic.saSurfaceDustSetSetting(0,'enabled',not cfg.enabled)
  end
  if im.Button((cfg.debrisEnabled and '[X] ' or '[ ] ')..'Enable flying debris##terrainDebrisMaster') then
    envTraffic.saSurfaceDustSetSetting(0,'debrisEnabled',not cfg.debrisEnabled)
  end
  if im.Button((cfg.scrapeEnabled and '[X] ' or '[ ] ')..'Terrain dust and debris on body/landing-gear scraping##terrainScrapeMaster') then
    envTraffic.saSurfaceDustSetSetting(0,'scrapeEnabled',not cfg.scrapeEnabled)
  end
  im.TextWrapped('Scrape contacts reuse the chosen material’s sliding/wheelspin contribution, including its dust and debris appearance. Applies to skids, landing gear, belly, roof and other real body contacts. Unsupported mesh/road geometry keeps the original grey scrape smoke.')
  slider(0,cfg,'drawDistanceM','Maximum terrain FX draw distance (m)',5,350,'%.0f')
  slider(0,cfg,'slipThresholdMps','Dust sliding / wheelspin threshold (m/s)',0,20,'%.2f')
  slider(0,cfg,'debrisSlipThresholdMps','Debris sliding / wheelspin threshold (m/s)',0,20,'%.2f')
  im.Separator()
  im.TextUnformatted('Material profile')
  for id=1,9 do
    if id>1 and id~=4 and id~=7 then im.SameLine() end
    if im.Button((selected==id and '[*] ' or '')..surfaces.names[id]..'##terrainDustMat'..id) then selected=id end
  end
  local s=cfg[selected]
  if s then
    im.Separator()
    im.TextUnformatted('Selected surface: '..surfaces.names[selected])
    im.TextUnformatted('Dust clouds')
    if im.Button((s.enabled and '[X] ' or '[ ] ')..'Enable particles for this surface##terrainDustEnabled') then
      envTraffic.saSurfaceDustSetSetting(selected,'enabled',not s.enabled)
    end
    im.TextUnformatted('Particle RGB color (0 to 1)')
    slider(selected,s,'r','Red',0,1,'%.2f')
    slider(selected,s,'g','Green',0,1,'%.2f')
    slider(selected,s,'b','Blue',0,1,'%.2f')
    slider(selected,s,'size','Particle size multiplier',0,50,'%.2fx')
    slider(selected,s,'lifetimeS','Particle lifetime (seconds)',.05,8,'%.2f')
    slider(selected,s,'density','Emission density multiplier',0,6,'%.2fx')
    slider(selected,s,'minSpeedMps','Minimum rolling speed (m/s)',0,25,'%.2f')
    slider(selected,s,'rolling','Rolling contribution',0,1,'%.2fx')
    slider(selected,s,'slip','Sliding / wheelspin contribution',0,6,'%.2fx')
    im.TextWrapped('Rolling contributes particles even when the wheel has full traction. Sliding and driven wheelspin increase emission. Set either contribution to zero to disable that trigger. Unknown surfaces never emit terrain particles.')
    if im.Button('Preview dust at grounded wheel##terrainDustPreview') then
      envTraffic.saSurfaceDustPreview(selected)
    end
    im.Separator()
    im.TextUnformatted('Flying debris / grass clippings / dirt fragments')
    local d=s.debris
    if im.Button((d.enabled and '[X] ' or '[ ] ')..'Enable debris for this surface##terrainDebrisEnabled') then
      envTraffic.saSurfaceDustSetSetting(selected,'debris.enabled',not d.enabled)
    end
    if im.Button((d.textureMode==1 and '[*] ' or '')..'Dirt/stone fragments##terrainDebrisTexture1') then
      envTraffic.saSurfaceDustSetSetting(selected,'debris.textureMode',1)
    end
    im.SameLine()
    if im.Button((d.textureMode==2 and '[*] ' or '')..'Grass/hay flecks##terrainDebrisTexture2') then
      envTraffic.saSurfaceDustSetSetting(selected,'debris.textureMode',2)
    end
    im.TextWrapped("Fragments use EnvTraffic's included debris texture. Grass flecks use EnvTraffic's bundled grass-fragment texture. Both can be independently recolored per surface.")
    if selected==5 and d.textureMode~=2 then
      im.TextWrapped('Grass is currently configured to use dirt/stone fragments. Select Grass/hay flecks above to restore grass clippings.')
    end
    slider(selected,d,'r','Debris red',0,1,'%.2f','debris.r')
    slider(selected,d,'g','Debris green',0,1,'%.2f','debris.g')
    slider(selected,d,'b','Debris blue',0,1,'%.2f','debris.b')
    slider(selected,d,'size','Debris size multiplier',0,50,'%.2fx','debris.size')
    slider(selected,d,'density','Debris emission density',0,10,'%.2fx','debris.density')
    slider(selected,d,'lifetimeS','Debris lifetime (seconds)',.05,20,'%.2f','debris.lifetimeS')
    slider(selected,d,'minSpeedMps','Debris minimum rolling speed (m/s)',0,30,'%.2f','debris.minSpeedMps')
    slider(selected,d,'rolling','Debris rolling contribution',0,1,'%.2fx','debris.rolling')
    slider(selected,d,'slip','Debris sliding / wheelspin contribution',0,10,'%.2fx','debris.slip')
    slider(selected,d,'ejectionVelocity','Debris launch speed (m/s)',0,50,'%.2f','debris.ejectionVelocity')
    slider(selected,d,'velocityVariance','Launch speed randomness (m/s)',0,30,'%.2f','debris.velocityVariance')
    slider(selected,d,'gravity','Debris gravity',0,10,'%.2f','debris.gravity')
    slider(selected,d,'drag','Debris aerodynamic drag',0,15,'%.2f','debris.drag')
    slider(selected,d,'spin','Debris tumbling multiplier',0,15,'%.2f','debris.spin')
    if im.Button('Preview debris at grounded wheel##terrainDebrisPreview') then
      envTraffic.saSurfaceDebrisPreview(selected)
    end
    im.TextWrapped('Debris has independent triggers, size, tint and ballistic motion. It ejects in an upward cone and falls under gravity, while dust stays a drifting cloud.')
  end
  im.SameLine()
  if im.Button('Reset dust and debris settings##terrainDustReset') then
    envTraffic.saSurfaceDustResetDefaults()
  end
  im.Separator()
  im.Text(string.format('Dust emitters %d / peak %d / profiles %d | Debris emitters %d / peak %d / profiles %d',
    status.active or 0,status.peak or 0,status.materialsPrepared or 0,
    status.debrisActive or 0,status.debrisPeak or 0,status.debrisPrepared or 0))
  if status.liveWheels and #status.liveWheels>0 then
    local function textureName(mode)
      if mode==2 then return 'Grass flecks' end
      if mode==1 then return 'Stone fragments' end
      return 'None'
    end
    im.Separator()
    im.TextUnformatted('Live wheel materials and native debris emitters (selected GELua vehicle)')
    for _,w in ipairs(status.liveWheels) do
      local groundName=surfaces.names[w.surfaceId] or 'Unknown'
      local emittedName=surfaces.names[w.emitterSurfaceId] or 'Unknown'
      im.Text(string.format('Wheel %d: %s%s | configured %s | emitter %s / %s%s',
        w.wheel,groundName,w.paint and (' ['..w.paint..']') or '',
        textureName(w.configuredTexture),emittedName,textureName(w.emitterTexture),
        w.emitterActive and ' ACTIVE' or ' OFF'))
    end
    if status.debrisPreviewActive then
      im.TextWrapped('Preview forces the selected material profile; driving uses the detected wheel material above.')
    end
  end
  if status.lastError then im.TextWrapped('Particle error: '..tostring(status.lastError)) end
  if cfg.saveError then im.TextWrapped('Save error: '..tostring(cfg.saveError)) end
  im.TextUnformatted(cfg.savePending and 'Settings: save pending' or 'Settings: saved')
  im.TextWrapped('Both layers use mod-owned datablocks, sharing existing verified contact and camera/water checks. The debris fragment texture ships with this mod; grass flecks use a mod-owned texture. Manual GELua cars only; ambient VLua terrain particles remain unsupported.')
end
return M
