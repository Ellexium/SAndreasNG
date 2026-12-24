local function render(im,envTraffic,match)
  local settings=envTraffic.saBodySlidingGetSettings()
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
  for _,row in ipairs(sliders) do
    if match(row[2],'body sliding resistance '..row[1]) then
      local ptr=im.FloatPtr(settings[row[1]])
      if im.SliderFloat(row[2]..'##bodySlide_'..row[1],ptr,row[3],row[4],row[1]=='referenceMassKg' and '%.0f' or '%.2f') then
        envTraffic.saBodySlidingSetSetting(row[1],ptr[0])
      end
    end
  end
  if match('Reset body sliding defaults') and im.Button('Reset body sliding defaults') then envTraffic.saBodySlidingReset() end
end

return {render=render}
