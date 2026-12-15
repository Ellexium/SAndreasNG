local function render(im,envTraffic)
  local settings=envTraffic.saBodySlidingGetSettings()
  im.Separator()
  im.TextUnformatted('Body sliding resistance')
  im.TextWrapped('V624 contact drag; requires verified hull support. Higher mass reduces braking. Tire traction remains independent.')
  local sliders={
    {'carRoof','Cars: roof',0,2},
    {'carSide','Cars: side',0,2},
    {'carUnderside','Cars: underside (base)',0,2},
    {'carUndersideSoftGround','Cars: extra soft-ground underside drag (GELua)',0,2},
    {'aircraftFactor','Aircraft overall multiplier',0,2},
    {'aircraftGearIntact','Aircraft: belly with intact gear',0,2},
    {'aircraftGearless','Aircraft: belly after all gear lost',0,2},
    {'boatFactor','Boats: hull on land',0,2},
    {'heliSkidSlide','Wheel-less helicopters: skid sliding resistance',0,6},
    {'heliSkidYaw','Wheel-less helicopters: grounded yaw resistance (1/s)',0,12},
    {'massExponent','Mass sensitivity',0,1},
    {'referenceMassKg','Reference mass (kg)',100,20000},
  }
  im.TextWrapped('Extra underside drag is scaled by the verified material under actual hull supports: mud 100%, sand 70%, snow 60%, dirt/grass 35%, gravel 20%, rock 15%. Unknown, asphalt and ice retain base drag.')
  im.TextWrapped('Wheel-less helicopter controls affect rigid-skid ground contacts only. Sliding resistance multiplies the existing aircraft body drag; yaw resistance damps turning while supported. Zero disables either contribution.')
  for _,row in ipairs(sliders) do
    local ptr=im.FloatPtr(settings[row[1]])
    if im.SliderFloat(row[2]..'##bodySlide_'..row[1],ptr,row[3],row[4],row[1]=='referenceMassKg' and '%.0f' or '%.2f') then
      envTraffic.saBodySlidingSetSetting(row[1],ptr[0])
    end
  end
  if im.Button('Reset body sliding defaults') then envTraffic.saBodySlidingReset() end
end

return {render=render}
