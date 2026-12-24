local M={}
local im=ui_imgui
local waterSplashExpanded=true
local waterSplashCountPtr=im.IntPtr(7)
local waterSplashCountInitialized=false
local waterSplashMessage=nil

function M.render()
  if im.Button((waterSplashExpanded and '[-] ' or '[+] ')..'Water Splashes & Wake Emitters (ALL GELua VEHICLES)##waterSplashExpand') then
    waterSplashExpanded=not waterSplashExpanded
  end
  if not waterSplashExpanded then return end
  local c=envTraffic.getWaterSplashSettings()
  im.TextWrapped('Global COL-water splashes, boat bow/propeller spray and moving wakes for boats, cars, helicopters and airplanes. Helicopter rotor wash is separate and unaffected.')
  local enabled=im.BoolPtr(c.enabled)
  if im.Checkbox('Enable ordinary water splash effects##waterSplashesEnabled',enabled) then
    envTraffic.setWaterSplashSetting('enabled',enabled[0])
  end
  local function slider(key,title,low,high,fmt)
    local ptr=im.FloatPtr(c[key])
    if im.SliderFloat(title..'##waterSplash_'..key,ptr,low,high,fmt) then
      local ok,err=envTraffic.setWaterSplashSetting(key,ptr[0])
      if ok then waterSplashMessage=nil else waterSplashMessage=tostring(err) end
    end
  end
  slider('particleSize','Overall particle size multiplier',.2,5,'%.2fx')
  slider('innerParticleSize','Initial splash / wake particle size',.05,10,'%.2fx')
  slider('outerParticleSize','Far trail / mature splash particle size',.05,10,'%.2fx')
  slider('trailLength','Water wake travel distance (m)',0,30,'%.1f m')
  slider('travelSpeed','Emitter movement speed (m/s)',0,40,'%.1f')
  if not waterSplashCountInitialized then
    waterSplashCountPtr[0]=c.emitterCount or 7
    waterSplashCountInitialized=true
  end
  im.TextUnformatted('Continuous water spray nodes per vehicle (rebuild on slider release)')
  im.SliderInt('Spray emitter density##waterSplashCount',waterSplashCountPtr,0,200)
  if im.IsItemDeactivatedAfterEdit() then
    local ok,err=envTraffic.rebuildWaterSplashEmitters(waterSplashCountPtr[0])
    waterSplashMessage=ok and ('Rebuilt water spray nodes: '..tostring(waterSplashCountPtr[0])..' per vehicle') or tostring(err)
  end
  local vehicles,pooled,active=envTraffic.getWaterSplashEmitterCounts()
  im.TextUnformatted(string.format('Runtime: %d water-effect vehicles | %d pooled nodes | %d active nodes',vehicles,pooled,active))
  im.TextWrapped('COL impact bursts retain a separate 20-node pool per vehicle. Particle size grows through each brief impact pulse. Rotor wash uses its own particle definitions and controls.')
  if waterSplashMessage then im.TextWrapped(waterSplashMessage) end
end

return M
