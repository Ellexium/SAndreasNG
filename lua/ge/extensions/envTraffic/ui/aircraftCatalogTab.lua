local M={}
local im=ui_imgui
local ffi=require('ffi')
local collisionAudioTab=require('envTraffic/ui/audioTab')
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end
local airplaneSearch = im.ArrayChar(96)
local gearPlacementForward=im.FloatPtr(0)
local gearPlacementUp=im.FloatPtr(0)
local gearPlacementRotation=im.FloatPtr(0)
local gearPlacementBForward=im.FloatPtr(0)
local gearPlacementBUp=im.FloatPtr(0)
local gearPlacementBRotation=im.FloatPtr(0)
local gearPlacementModel=nil
local gearPlacementMessage=nil
local engineRegionModel=nil
local engineRegionSelected=1
local engineRegionForward=im.FloatPtr(0)
local engineRegionSide=im.FloatPtr(0)
local engineRegionUp=im.FloatPtr(0)
local engineRegionSize=im.FloatPtr(1)
local engineRegionEnabled=im.BoolPtr(true)
local engineRegionDebug=im.BoolPtr(false)
local engineRegionMessage=nil
local function engineRegionPick(row)
  local a=row and row.adjustment or {}
  engineRegionForward[0]=a.forward or 0
  engineRegionSide[0]=a.side or 0
  engineRegionUp[0]=a.up or 0
  engineRegionSize[0]=a.size or 1
  engineRegionEnabled[0]=a.enabled~=false
end

local hovercraftSearch = im.ArrayChar(96)

local aircraftMessages={plane=nil,hovercraft=nil}
local function renderCatalogAircraft(kind,p,snapshot)
  p=p or {}
  local isPlane=kind=='plane'
  local noun=isPlane and 'Airplane' or 'Hovercraft'
  local label=isPlane and 'airplane' or 'hovercraft'
  local catalog=p.catalog or {}
  local nextModel=p.nextModel or p.model or catalog[1]
  local query=isPlane and airplaneSearch or hovercraftSearch
  local selected=p.selectedId
  local methodSpawn=isPlane and envTraffic.saPlaneSpawn or envTraffic.saHoverSpawn
  local methodSelect=isPlane and envTraffic.saPlaneSetModel or envTraffic.saHoverSetModel
  local methodCamera=isPlane and envTraffic.saPlaneSetCameraEnabled or envTraffic.saHoverSetCameraEnabled
  local methodDebug=isPlane and envTraffic.saPlaneSetDebug or envTraffic.saHoverSetDebug
  section('GTA San Andreas '..label..' catalogue')
  im.TextWrapped('Converted DAE model, materials, Rockstar COL, wheel dummies and matching base + $ flying-handling lines from vehicle.json. Each GELua aircraft has independent flight and collision state.')
  if im.Button('Refresh '..label..' catalogue##'..label) then
    local ok,reason=pcall(envTraffic.refreshVehicleList)
    if not ok then aircraftMessages[kind]='Refresh: '..tostring(reason) end
  end
  im.SameLine()
  im.TextUnformatted('Next spawn: '..tostring(nextModel or 'no models installed'))
  im.InputText('Search '..label..'##'..label..'Search',query,96)
  local needle=ffi.string(query):lower()
  local shown={}
  for _,id in ipairs(catalog) do
    if needle=='' or tostring(id):lower():find(needle,1,true) then shown[#shown+1]=id end
  end
  im.Text(string.format('%s: %d shown / %d installed',noun,#shown,#catalog))
  local canTable=type(im.BeginTable)=='function' and type(im.EndTable)=='function'
    and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
  local opened=canTable and im.BeginTable('envtc_'..label..'_catalog',3) or false
  if opened and type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
    for _,name in ipairs({'Model ID','Active GELua instances','Spawn / Delete'}) do im.TableSetupColumn(name) end
    im.TableHeadersRow()
  end
  for _,id in ipairs(shown) do
    if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
    im.TextUnformatted(id..(id==nextModel and ' (next)' or ''))
    local matchingId=nil
    local matchingCount=0
    for _,row in ipairs((snapshot and snapshot.geLuaVehicles) or {}) do
      if row.kind==kind and row.model==id then
        matchingId=row.id;matchingCount=matchingCount+1
      end
    end
    if opened then im.TableSetColumnIndex(1) else im.SameLine() end
    im.TextUnformatted(matchingCount>0 and ('SPAWNED ('..matchingCount..')') or '-')
    if opened then im.TableSetColumnIndex(2) else im.SameLine() end
    if im.SmallButton('Spawn##'..label..'_spawn_'..id) then
      local ok,why=methodSelect(id)
      if ok then
        local spawned,result=methodSpawn()
        aircraftMessages[kind]=spawned and ('Spawned '..noun..' GELua # '..tostring(result)) or tostring(result)
      else aircraftMessages[kind]=tostring(why) end
    end
    if matchingId then
      im.SameLine()
      if im.SmallButton('Delete one##'..label..'_delete_'..id) then
        local ok,why=envTraffic.geLuaDelete(matchingId)
        if not ok then aircraftMessages[kind]=tostring(why) end
      end
    end
  end
  if opened then im.EndTable() end
  collisionAudioTab.renderAircraftStartup(kind)
  if #catalog==0 then im.TextWrapped('No converted '..label..' descriptors found. Install the EnvTraffic_Airplanes or EnvTraffic_Hovercraft asset library in /mods and refresh.')
  elseif #shown==0 then im.TextUnformatted('No matching aircraft models.') end
  if isPlane then
    section('V571 continuous wheeled-airplane yaw resistance (experimental)')
    im.TextWrapped('Applies the original V565 yaw resistance continuously both while steering and after releasing steering. One 0.45s initial ramp, then constant 2.4/s yaw damping. Any wheeled airplane with at least two wheel contacts. Enabled by default. No tire grip, braking or lateral-velocity changes.')
    local continuousYaw=im.BoolPtr(envTraffic.saPlaneGetTailwheelContinuousYawResistance()==true)
    if im.Checkbox('Enable continuous wheeled-airplane yaw resistance##v571',continuousYaw) then
      local ok,why=envTraffic.saPlaneSetTailwheelContinuousYawResistance(continuousYaw[0])
      if not ok then aircraftMessages[kind]=tostring(why) end
    end
    section('Inferred turbine regions (experimental)')
    local turbineModel=(selected and p.model) or nextModel
    if turbineModel then
      local inferred,why=envTraffic.saPlaneGetEngineRegions(turbineModel)
      if engineRegionModel~=turbineModel then
        engineRegionModel=turbineModel;engineRegionSelected=1;engineRegionMessage=nil
        engineRegionPick(inferred and inferred.regions[1])
        engineRegionDebug[0]=inferred and inferred.showDebug==true or false
      end
      im.TextWrapped('Inferred from the original COL spheres. Edits affect visualization and future engine-region consumers only; no damage, thrust, or sound behavior is changed.')
      if inferred then
        local regions=inferred.regions or {}
        if inferred.skippedPropellers then
          im.TextWrapped('Propeller geometry detected: turbine inference skipped.')
        elseif #regions==0 then
          im.TextWrapped('No confident symmetric longitudinal engine clusters found. No turbine region was invented.')
        else
          im.Text(string.format('%s: %d inferred engines (%d candidate chains)',turbineModel,#regions,inferred.candidateCount or 0))
          for i,row in ipairs(regions) do
            if im.SmallButton((engineRegionSelected==i and '[X] ' or '')..row.id..'##turbineChoose'..i) then
              engineRegionSelected=i;engineRegionPick(row)
            end
            if i%3~=0 then im.SameLine() end
          end
          local row=regions[engineRegionSelected]
          if row then
            im.Text(string.format('%s / %s / confidence %.0f%% / COL spheres %d',row.id,row.source or '?',(row.confidence or 0)*100,#(row.sphereIndices or {})))
            local changed=false
            if im.SliderFloat('Forward / Backward##turbineForward',engineRegionForward,-8,8,'%.2f m') then changed=true end
            if im.SliderFloat('Left / Right##turbineSide',engineRegionSide,-8,8,'%.2f m') then changed=true end
            if im.SliderFloat('Up / Down##turbineUp',engineRegionUp,-8,8,'%.2f m') then changed=true end
            if im.SliderFloat('Region size multiplier##turbineSize',engineRegionSize,.25,3,'%.2f x') then changed=true end
            if im.Checkbox('Engine region enabled##turbineEnabled',engineRegionEnabled) then changed=true end
            if changed then
              local ok,err=envTraffic.saPlaneSetEngineRegion(turbineModel,row.id,
                engineRegionForward[0],engineRegionSide[0],engineRegionUp[0],engineRegionSize[0],engineRegionEnabled[0])
              if not ok then engineRegionMessage=tostring(err) end
            end
          end
        end
        if im.Checkbox('Show inferred engine regions and source spheres##turbineDebug',engineRegionDebug) then
          envTraffic.saPlaneSetEngineRegionsDebug(engineRegionDebug[0])
        end
        if im.Button('Save engine regions##turbineSave') then
          local ok,err=envTraffic.saPlaneSaveEngineRegions()
          engineRegionMessage=ok and 'Saved to settings/envtraffic/aircraft_engine_regions.json' or tostring(err)
        end
        im.SameLine()
        if im.Button('Restore inferred##turbineReset') then
          envTraffic.saPlaneResetEngineRegions(turbineModel)
          engineRegionPick(regions[engineRegionSelected] and {adjustment={}})
          engineRegionMessage='Overrides reset in memory. Save to persist.'
        end
        im.SameLine()
        if im.Button('Reload saved##turbineReload') then
          envTraffic.saPlaneReloadEngineRegions()
          local refreshed=envTraffic.saPlaneGetEngineRegions(turbineModel)
          engineRegionPick(refreshed and (refreshed.regions or {})[engineRegionSelected])
          engineRegionDebug[0]=refreshed and refreshed.showDebug==true or false
          engineRegionMessage='Reloaded saved engine regions.'
        end
        im.SameLine()
        if im.Button('Re-run inference##turbineReinfer') then
          local ok,err=envTraffic.saPlaneReinferEngineRegions(turbineModel)
          engineRegionMessage=ok and 'Regenerated inferred regions. Saved adjustments preserved.' or tostring(err)
          local refreshed=envTraffic.saPlaneGetEngineRegions(turbineModel)
          engineRegionSelected=1;engineRegionPick(refreshed and (refreshed.regions or {})[1])
        end
      else
        im.TextWrapped('Engine inference unavailable: '..tostring(why))
      end
      if engineRegionMessage then im.TextWrapped(engineRegionMessage) end
    end
    section('Landing-gear placement editor')
    local editModel=(selected and p.model) or nextModel
    if editModel then
      local isHydra=tostring(editModel):lower()=='hydra'
      if gearPlacementModel~=editModel then
        gearPlacementModel=editModel
        local saved=envTraffic.saPlaneGetGearPlacement(editModel)
        gearPlacementForward[0]=saved.forward or 0
        gearPlacementUp[0]=saved.up or 0
        gearPlacementRotation[0]=saved.rotation or 0
        local savedB=envTraffic.saPlaneGetGearPlacement(editModel,'misc_b')
        gearPlacementBForward[0]=savedB.forward or 0
        gearPlacementBUp[0]=savedB.up or 0
        gearPlacementBRotation[0]=savedB.rotation or 0
        gearPlacementMessage=nil
      end
      im.TextUnformatted('Aircraft: '..tostring(editModel))
      im.TextWrapped('Adjust the final retracted gear positions. The deployed position and wheel contacts are unchanged. Save applies to this aircraft model.')
      im.TextUnformatted('Front gear cover (misc_a)')
      local movedA=false
      if im.SliderFloat('Forward (+) / Backward (-)##gearCoverForward',gearPlacementForward,-2,2,'%.3f m') then movedA=true end
      if im.SliderFloat('Up (+) / Down (-)##gearCoverUp',gearPlacementUp,-2,2,'%.3f m') then movedA=true end
      if im.SliderFloat('Rotation (+/-)##gearCoverRotation',gearPlacementRotation,-180,180,'%.1f deg') then movedA=true end
      if movedA then
        local ok,reason=envTraffic.saPlaneSetGearPlacement(editModel,gearPlacementForward[0],gearPlacementUp[0],gearPlacementRotation[0])
        if not ok then gearPlacementMessage=tostring(reason) end
      end
      if isHydra then
        im.Separator()
        im.TextUnformatted('Hydra secondary gear cover (misc_b)')
        local movedB=false
        if im.SliderFloat('Forward (+) / Backward (-)##gearCoverBForward',gearPlacementBForward,-2,2,'%.3f m') then movedB=true end
        if im.SliderFloat('Up (+) / Down (-)##gearCoverBUp',gearPlacementBUp,-2,2,'%.3f m') then movedB=true end
        if im.SliderFloat('Rotation (+/-)##gearCoverBRotation',gearPlacementBRotation,-180,180,'%.1f deg') then movedB=true end
        if movedB then
          local ok,reason=envTraffic.saPlaneSetGearPlacement(editModel,gearPlacementBForward[0],gearPlacementBUp[0],gearPlacementBRotation[0],'misc_b')
          if not ok then gearPlacementMessage=tostring(reason) end
        end
      end
      if im.Button('Save placement##gearCoverSave') then
        local ok,reason=envTraffic.saPlaneSaveGearPlacement()
        gearPlacementMessage=ok and ('Saved to settings/envtraffic/aircraft_gear_placement.json') or tostring(reason)
      end
      im.SameLine()
      if im.Button('Reset offsets##gearCoverReset') then
        envTraffic.saPlaneResetGearPlacement(editModel)
        gearPlacementForward[0]=0;gearPlacementUp[0]=0;gearPlacementRotation[0]=0
        gearPlacementBForward[0]=0;gearPlacementBUp[0]=0;gearPlacementBRotation[0]=0
        gearPlacementMessage='Both gear placements reset in memory. Click Save placement to persist.'
      end
      im.SameLine()
      if im.Button('Reload saved##gearCoverReload') then
        envTraffic.saPlaneReloadGearPlacement()
        local saved=envTraffic.saPlaneGetGearPlacement(editModel)
        gearPlacementForward[0]=saved.forward or 0
        gearPlacementUp[0]=saved.up or 0
        gearPlacementRotation[0]=saved.rotation or 0
        local savedB=envTraffic.saPlaneGetGearPlacement(editModel,'misc_b')
        gearPlacementBForward[0]=savedB.forward or 0
        gearPlacementBUp[0]=savedB.up or 0
        gearPlacementBRotation[0]=savedB.rotation or 0
        gearPlacementMessage='Restored saved values.'
      end
      if selected then
        if im.Button('Preview gear retracted##gearCoverUpPreview') then
          envTraffic.saPlaneSetGearAutomatic(false)
          envTraffic.saPlaneSetGearDown(false)
        end
        im.SameLine()
        if im.Button('Preview gear deployed##gearCoverDownPreview') then
          envTraffic.saPlaneSetGearAutomatic(false)
          envTraffic.saPlaneSetGearDown(true)
        end
        im.SameLine()
        if im.Button('Restore automatic gear##gearCoverAuto') then
          envTraffic.saPlaneSetGearAutomatic(true)
        end
      else
        im.TextWrapped('Spawn and select an airplane to preview changes immediately.')
      end
      if gearPlacementMessage then im.TextWrapped(tostring(gearPlacementMessage)) end
    else
      im.TextUnformatted('No aircraft model selected.')
    end
  end
  if selected then
    im.Separator()
    im.TextUnformatted('Selected GELua '..noun..': #'..tostring(selected)..' / '..tostring(p.model))
    if im.Button(p.cameraEnabled and 'Detach camera##'..label or 'Attach camera##'..label) then
      local ok,why=methodCamera(not p.cameraEnabled)
      if not ok then aircraftMessages[kind]='Camera: '..tostring(why) end
    end
    im.SameLine()
    if im.Button('Respawn selected##'..label) then
      local ok,why=envTraffic.geLuaReset(selected)
      aircraftMessages[kind]=ok and 'Respawned selected aircraft' or tostring(why)
    end
    im.SameLine()
    if im.Button('Delete selected##'..label) then
      local ok,why=envTraffic.geLuaDelete(selected)
      aircraftMessages[kind]=ok and 'Deleted selected aircraft' or tostring(why)
    end
  end
  im.TextWrapped('Controls while attached: Space increases thrust; Left Shift brakes or reduces throttle. A/D yaw and ground steer; Left/Right arrows roll; W pitches nose down and S pitches nose up.')
  if not isPlane then
    im.TextWrapped('The VORTEX hovercraft retains the independently frozen P07 physics. Its actual converted mesh, wheel frames and COL now replace the former procedural placeholder.')
  end
  if aircraftMessages[kind] then im.TextWrapped('Action: '..tostring(aircraftMessages[kind])) end
  if p.active then
    im.Separator()
    im.Text(string.format('%s | %.1f km/h (forward %.1f) | vertical %.2f m/s | grounded %s',
      tostring(p.model),p.speedKmh or 0,p.forwardKmh or 0,p.verticalMps or 0,p.grounded and 'YES' or 'no'))
    im.Text(string.format('Throttle %.2f | lift %.2f m/s2 | thrust %.2f m/s2 | drag %.2f m/s2',
      p.throttle or 0,p.liftMps2 or 0,p.thrustMps2 or 0,p.dragMps2 or 0))
    im.Text(string.format('Pitch %.1f deg | roll %.1f deg | AoA %.1f deg | stall %.2f',
      p.pitchDeg or 0,p.rollDeg or 0,p.angleOfAttack or 0,p.stallFactor or 0))
    im.Text(string.format('Mass %.0f | turn mass %.1f | physics ticks %d (dropped %d)',
      p.mass or 0,p.turnMass or 0,p.ticks or 0,p.droppedTicks or 0))
    local c=p.contactPhysics or {}
    im.Text(string.format('Ground contacts %d | wheel contacts %d / %d DFF positions | world contacts %d',
      c.groundSupports or 0,c.landingWheelContacts or 0,p.sourceWheelCount or 0,c.worldContacts or 0))
    if (p.sourceWheelCount or 0)>4 then
      im.TextWrapped('This model has more than four gear contacts; the shared four-slot tire solver uses the first four, with extra source locations retained in body collision.')
    end
    if im.Button(p.debug and 'Hide flight vector##'..label or 'Show flight vector##'..label) then
      methodDebug(not p.debug)
    end
  end
  if p.cameraError then im.TextWrapped('Camera: '..tostring(p.cameraError)) end
  if p.error then im.TextWrapped(noun..' error: '..tostring(p.error)) end
end
function M.renderPlane(p,snapshot) return renderCatalogAircraft('plane',p,snapshot) end
function M.renderHovercraft(p,snapshot) return renderCatalogAircraft('hovercraft',p,snapshot) end

return M
