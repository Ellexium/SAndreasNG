local M={}
local im=ui_imgui
local spotlightRange=im.IntPtr(48)
local spotlightKinds={
  {'headlights','Headlights'}, {'foglights','Fog lights'}, {'taillights','Red running/taillights'},
  {'licensePlate','Rear license plate'},
  {'brakes','Brake lights'}, {'reverse','Reverse lights'},
  {'indicatorsFront','Front indicators'}, {'indicatorsRear','Rear indicators'},
}
local spotlightLengths={}
local spotlightIntensities={}
for _,item in ipairs(spotlightKinds) do
  spotlightLengths[item[1]]=im.FloatPtr(1.0)
  spotlightIntensities[item[1]]=im.IntPtr(0)
end
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

function M.render()
  section('Lights')
  local sp=envTraffic.getSpotlightSnapshot() or {}
  if sp.settingsError then im.TextWrapped('Spotlight settings save failed: '..tostring(sp.settingsError)) end
  if im.Button(sp.enabled and '[X] Projected SpotLights' or '[ ] Projected SpotLights') then
    envTraffic.setSpotlightEnabled(not sp.enabled)
  end
  spotlightRange[0]=math.floor((sp.rangeMeters or 48)+0.5)
  if im.SliderInt('Base spotlight range (m)',spotlightRange,8,1000) then
    envTraffic.setSpotlightRangeMeters(spotlightRange[0])
  end
  section('Spotlight beam length and intensity')
  im.TextWrapped('Each length is the actual spotlight reach in metres. Intensity is in candela (cd). '
    ..'These settings apply to both traffic and manual-car spotlights, including already spawned lights.')
  im.TextWrapped('Base range affects only base-linked types. Reset type restores its default beam length and intensity.')
  local controls=sp.groupControls or {}
  for _,item in ipairs(spotlightKinds) do
    local group,label=item[1],item[2]
    local cfg=controls[group]
    if cfg then
      im.TextUnformatted(label..(cfg.customRange and '  [custom length]' or '  [base-linked length]'))
      local length=spotlightLengths[group]
      length[0]=cfg.rangeMeters
      local minLength,maxLength,format=1.0,1000.0,'%.1f'
      if group=='licensePlate' then minLength,maxLength,format=0.1,2.0,'%.2f' end
      if im.SliderFloat('Beam length (m)##'..group,length,minLength,maxLength,format) then
        envTraffic.setSpotlightGroupRangeMeters(group,length[0])
      end
      local strength=spotlightIntensities[group]
      strength[0]=cfg.intensityCd
      if im.SliderInt('Intensity (cd)##'..group,strength,0,cfg.intensityMax) then
        envTraffic.setSpotlightGroupIntensity(group,strength[0])
      end
      if im.Button('Reset type##'..group) then envTraffic.resetSpotlightGroupSettings(group) end
      im.Separator()
    end
  end
  im.TextUnformatted('Projected lights illuminate the environment. Material glow remains independent.')
  local kinds={{'headlights','Headlights'},{'foglights','Fog lights'},{'taillights','Running/taillights'},
    {'licensePlate','Rear license plate'},{'brakes','Brake lights'},
    {'reverse','Reverse lights'},{'indicators','Indicators'}}
  for _,source in ipairs({'traffic','manual'}) do
    section(source=='traffic' and 'Traffic spotlights' or 'Manual car spotlights')
    local flags=sp[source] or {}
    for _,item in ipairs(kinds) do
      local typ,label=item[1],item[2]
      local on=flags[typ]~=false
      if im.Button((on and '[X] ' or '[ ] ')..label..'##spot_'..source..'_'..typ) then
        envTraffic.setSpotlightTypeEnabled(source,typ,not on)
      end
    end
  end
  local test=sp.trafficIndicatorTest or 'off'
  im.TextUnformatted('Traffic indicator test (AI does not yet request indicators):')
  for _,state in ipairs({'off','left','right','hazards'}) do
    if state~='off' then im.SameLine() end
    if im.Button((test==state and '[X] ' or '[ ] ')..state..'##traffic_signal_test') then
      envTraffic.setTrafficIndicatorSpotlightTest(state)
    end
  end
  im.Text(string.format('Active projected lights: %d traffic + %d manual   Objects allocated: %d   Creation failures: %d',
    sp.fleetActive or 0,sp.manualActive or 0,sp.objects or 0,sp.failed or 0))
  im.TextWrapped('Lamp activation follows its signal. Manual fog lights are independent of night mode and AI never requests them. '
    ..'Shadows are disabled for all projected lights.')
end

return M
