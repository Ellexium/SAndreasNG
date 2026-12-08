local M = {}
M.dependencies={"core_nodegrabberGamepad"}
local im = ui_imgui
local vehicleSelector=require('envTraffic/ui/vehicleSelector')
local cosmeticsGizmo=require('envTraffic/ui/cosmeticsGizmo')
local grabRegistry=require('envTraffic/manual/geLuaRegistry')
local grabFleet=require('envTraffic/fleet/core')
local trafficCatalog=require('envTraffic/catalog/catalog')
local missionVehicle=require('envTraffic/manual/missionVehicle')
local vehicleGrabber=require('envTraffic/ui/vehicleGrabber')
local grabFragments=require('envTraffic/physics/generalFragmentManager')
local collisionAudioTab=require('envTraffic/ui/audioTab')
local damagedPartsTab=require('envTraffic/ui/damagedPartsTab')
local skidmarksTab=require('envTraffic/ui/skidmarksTab')
local tireSmokeTab=require('envTraffic/ui/tireSmokeTab')
local surfaceDustTab=require('envTraffic/ui/surfaceDustTab')
tireSmokeTab.destructionVfxTab=require('envTraffic/ui/destructionVfxTab')
local inputLimiterTab=require('envTraffic/ui/inputLimiterTab')
local tankTurretTab=require('envTraffic/ui/tankTurretTab')
local licensePlateSwingTab=require('envTraffic/ui/licensePlateSwingTab')
tankTurretTab.missileTab=require('envTraffic/ui/aircraftMissileTab')
tankTurretTab.gunTab=require('envTraffic/ui/aircraftMachineGunTab')
local aircraftCatalogTab=require('envTraffic/ui/aircraftCatalogTab')
local boatTab=require('envTraffic/ui/boatTab')
local waterEffectsTab=require('envTraffic/ui/waterEffectsTab')
local trafficInspectorTab=require('envTraffic/ui/trafficInspectorTab')
local roadWidthsTab=require('envTraffic/ui/roadWidthsTab')
local profilerTab=require('envTraffic/ui/profilerTab')
local aircraftStructuresTab=require('envTraffic/ui/aircraftStructuresTab')
local collisionTab=require('envTraffic/ui/collisionTab')
local visualDiagnosticsTab=require('envTraffic/ui/visualDiagnosticsTab')
local ambientTrafficTab=require('envTraffic/ui/ambientTrafficTab')
local distanceRangesTab=require('envTraffic/ui/distanceRangesTab')
local trafficCatalogTab=require('envTraffic/ui/trafficCatalogTab')
local manualVehicleTab=require('envTraffic/ui/manualVehicleTab')
local helicopterTab=require('envTraffic/ui/helicopterTab')
local lightingTab=require('envTraffic/ui/lightingTab')
local terrainTab=require('envTraffic/ui/terrainTab')
local handlingTab=require('envTraffic/ui/handlingTab')
local currentCarHandlingTab=require('envTraffic/ui/currentCarHandlingTab')
local vehicleManagerTab=require('envTraffic/ui/vehicleManagerTab')
local specialVehicleExpanded={tank=true,missiles=false,machineGuns=false,plates=false}

-- The Lab remains accessible through its existing input action.
local visible = im.BoolPtr(false)
local trafficCount = im.IntPtr(4)


local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

-- Controls-tab layout state is deliberately separate from vehicle/physics settings.
-- The user changes this only by explicitly clicking a section header.
local storage=require('envTraffic/config/storage')
local controlsLayoutPath='/settings/envtraffic/envtraffic_controls_layout.json'
local controlsLayoutLoaded=false
local controlsLayout={traffic=true,collision=false,presentation=false,debug=false,triangles=false,
  lights=false,trafficMetrics=false,
  manual=false,carInfo=false,closures=false,audio=false,gt4=false,dffDummies=false,handlingFlags=false}
-- These use the same independent [ + ] / [ - ] section model as the Vehicle List.
local helicopterLayout={catalog=true,searchlight=true,policeGun=false,authority=true,rotorWash=true,flight=false,telemetry=false,tailFailure=false,rotorCollision=false}
local distanceLayout={} -- category names populated from the audited range list
-- Bounded per-category pages avoid a single expanded table swallowing the
-- remaining ImGui window height. Category visibility is controlled ONLY by
-- the text search, not by another category's expanded state.
local controlsSections={
  {'traffic','Traffic Operations','Spawning, population and fleet status'},
  {'collision','JBeam Collision & Physics','Directional COL and Atlas box stretching'},
  {'presentation','Presentation & Rendering','Raw physics presentation A/B tests'},
  {'debug','Traffic Debug & Diagnostics','Collision probes and contact statistics'},
  {'dffDummies','DFF Dummy Markers & Names','Independent dummy marker overlay'},
  {'triangles','Live JBeam Triangle Debug','Deformed surface geometry versus Atlas rigid proxy'},
  {'lights','Projected Lighting','Traffic and manual spotlight settings'},
  {'trafficMetrics','Traffic Runtime Metrics','Final pose smoothing and fleet status'},
  {'manual','Manual Test Vehicle','Spawn, control and capture a test car'},
  {'gt4','GT4 Input Limiter','Pedal caps, steering rate and center bias'},
  {'handlingFlags','GELua Handling Flags','Live steering and drivetrain flags for the selected GELua car'},
  {'carInfo','Spawned GELua Car Info','Manual SA car physics and visual diagnostics'},
  {'closures','Manual Vehicle Closures','Hinge motion and physics'},
  {'audio','Manual Vehicle Audio','Independent engine-sound carrier'},
}
local function loadControlsLayout()
  if controlsLayoutLoaded then return end
  controlsLayoutLoaded=true
  if type(jsonReadFile)~='function' then return end
  local ok,result=pcall(storage.readSetting,'envtraffic_controls_layout.json','envtraffic_controls_layout.json')
  if not ok or type(result)~='table' then return end
  local stored=result.sections
  if type(stored)~='table' then return end
  for _,info in ipairs(controlsSections) do
    if type(stored[info[1]])=='boolean' then
      controlsLayout[info[1]]=stored[info[1]]
    end
  end
  if type(result.helicopterSections)=='table' then
    for key in pairs(helicopterLayout) do
      if type(result.helicopterSections[key])=='boolean' then
        helicopterLayout[key]=result.helicopterSections[key]
      end
    end
  end
  if type(result.distanceSections)=='table' then
    for key,value in pairs(result.distanceSections) do
      if type(key)=='string' and type(value)=='boolean' then distanceLayout[key]=value end
    end
  end
  if type(result.specialVehicleSections)=='table' then
    for key in pairs(specialVehicleExpanded) do
      if type(result.specialVehicleSections[key])=='boolean' then
        specialVehicleExpanded[key]=result.specialVehicleSections[key]
      end
    end
    if type(result.specialVehicleSections.configureMissile)=='boolean' then
      tankTurretTab.missileTab.setConfigureExpanded(result.specialVehicleSections.configureMissile)
    end
    if type(result.specialVehicleSections.configureGun)=='boolean' then
      tankTurretTab.gunTab.setConfigureExpanded(result.specialVehicleSections.configureGun)
    end
  end
end
local function saveControlsLayout()
  if type(jsonWriteFile)~='function' then return end
  local saved={}
  for _,info in ipairs(controlsSections) do
    saved[info[1]]=controlsLayout[info[1]]==true
  end
  specialVehicleExpanded.configureMissile=tankTurretTab.missileTab.getConfigureExpanded()
  specialVehicleExpanded.configureGun=tankTurretTab.gunTab.getConfigureExpanded()
  local ok,result=pcall(jsonWriteFile,storage.setting('envtraffic_controls_layout.json'),{version=2,sections=saved,
    helicopterSections=helicopterLayout,distanceSections=distanceLayout,specialVehicleSections=specialVehicleExpanded},true)
  if not ok or result==false then
    log('W','EnvTrafficUI','Could not save controls layout to '..controlsLayoutPath)
  end
end
local function controlsHeader(key,name,summary)
  local opened=controlsLayout[key]==true
  im.Separator()
  if im.Button((opened and '[-] ' or '[+] ')..name..'##controls_'..key) then
    opened=not opened
    controlsLayout[key]=opened
    saveControlsLayout()
  end
  if not opened and summary then
    im.SameLine()
    im.TextUnformatted(summary)
  end
  return opened
end
-- Shared panel toggle for the Helicopter and Distance Ranges tabs; avoids
-- missing CollapsingHeader functions on older BeamNG ImGui bindings.
local function catalogSection(layout,key,title,summary,defaultOpen)
  loadControlsLayout()
  local opened=layout[key]
  if opened==nil then opened=defaultOpen~=false end
  im.Separator()
  if im.Button((opened and '[-] ' or '[+] ')..title..'##section_'..key) then
    opened=not opened
    layout[key]=opened
    saveControlsLayout()
  end
  if not opened and summary then im.SameLine(); im.TextUnformatted(summary) end
  return opened
end

local function renderTrafficOperations()
  local active,count,backend,maximum,night=envTraffic.getLabTrafficControls()
  if count>0 then trafficCount[0]=count end
  im.Text(string.format('Traffic: %s    cars: %d',active and 'ACTIVE' or 'off',count))
  im.TextUnformatted('Fleet night lighting: '..(night and 'ON' or 'OFF'))
  im.TextUnformatted('Simulation backend: pooled VLUA workers')
  im.TextUnformatted('Intersection AI reset | native traffic light braking retained')
  im.SliderInt('VLUA traffic cars',trafficCount,1,maximum)
  if im.Button((backend=='vlua' and active) and 'Respawn VLUA convoy' or 'Spawn VLUA convoy') then
    envTraffic.saTrafficSpawnVLua(trafficCount[0])
  end
  im.SameLine()
  if im.Button('Delete GTA traffic') then envTraffic.saTrafficDelete() end
end

M.renderDffDummyDebug=collisionTab.renderDffDummyDebug

local scopes={
  presentation={presentationAB=true}, fleet={saFleet=true}, manual={saBrick=true},
  audio={nativeAudio=true,ambientAudio=true}, collision={saFleet=true,presentationAB=true,nativePlayerCollision=true},
  collisionDebug={saFleet=true,saBrick=true,worldCapture=true,triangleDebug=true,nativePlayerCollision=true,presentationAB=true},
  triangles={triangleDebug=true,nativePlayerCollision=true}, terrain={terrain=true,saBrick=true},
  helicopter={saHeli=true,geLuaVehicles=true}, plane={saPlane=true,geLuaVehicles=true},
  hover={saHover=true,geLuaVehicles=true}, boat={saBoat=true,geLuaVehicles=true},
  ambient={saFleet=true,ambientAudio=true,profiler=true},
  distances={effectivePlayerSource=true,saFleet=true,spotlights=true,ambientAudio=true,radiusDebug=true},
  vehicles={geLuaVehicles=true,geLuaSelectedId=true,nativeAudio=true},
  catalog={saFleet=true,catalogManualCounts=true}, profiler={saFleet=true,profiler=true}, radius={radiusDebug=true},
}
local snapshots={}
local snapshotClock,snapshotFrame=0,0
local function snapshotForUI(scope)
  local entry=snapshots[scope]
  if not entry or snapshotClock-entry.at>=0.20 then
    local s=envTraffic.getSnapshot(scope)
    if s.saFleet then
      s.saFleet.presentationAB=s.presentationAB
      s.saFleet.nativePlayerCollision=s.nativePlayerCollision
    end
    entry={data=s,at=snapshotClock}
    snapshots[scope]=entry
  end
  entry.frame=snapshotFrame
  return entry.data,entry.data.saFleet,entry.data.saBrick
end
local function clearSnapshots()
  for scope in pairs(snapshots) do snapshots[scope]=nil end
end
function M.onPreRender() vehicleGrabber.drawDepthMarkers() end
function M.onUpdate(dtReal)
  local isolating=envTraffic.pmCollision.active
  vehicleSelector.render(isolating)
  if not isolating then
    vehicleGrabber.update(grabRegistry,grabFleet,dtReal,grabFragments)
    cosmeticsGizmo.update()
  end
  if not visible[0] then clearSnapshots();return end
  snapshotClock=snapshotClock+math.max(0,dtReal or 1/60)
  snapshotFrame=snapshotFrame+1

  im.SetNextWindowSize(im.ImVec2(1020,680),im.Cond_FirstUseEver)
  if im.Begin("EnvTraffic Lab",visible) then
    local s,tf,b

    im.TextUnformatted("EnvTraffic Lab — Controls & Diagnostics")

    if isolating then im.BeginDisabled() end
    if im.BeginTabBar("EnvTrafficMainTabs") then
      if im.BeginTabItem("Controls") then
        if im.Button('Open SAndreasNG Vehicle Selector') then vehicleSelector.open() end
        im.Separator()
        loadControlsLayout()
        if controlsHeader('traffic','Traffic Operations','Spawning, population and fleet status') then
          renderTrafficOperations()
        end
        if controlsHeader('presentation','Presentation & Rendering','Raw physics presentation A/B tests') then
          s=snapshotForUI(scopes.presentation)
          visualDiagnosticsTab.renderPresentationModes(s)
        end
        if controlsHeader('lights','Projected Lighting','Traffic and manual spotlights') then
          lightingTab.render()
        end
        if controlsHeader('trafficMetrics','Traffic Runtime Metrics','Fleet status and final smoothing') then
          s,tf=snapshotForUI(scopes.fleet)
          visualDiagnosticsTab.renderTrafficMetrics(tf)
        end
        if controlsHeader('gt4','GT4 Input Limiter','Pedal caps, steering rate and center bias') then
          inputLimiterTab.render(im)
        end
        if controlsHeader('handlingFlags','GELua Handling Flags','Selected vehicle GTA SA handling flags') then
          currentCarHandlingTab.renderDebugFlags()
        end
        if controlsHeader('manual','Manual Test Vehicle','Spawn, control and capture a test car') then
          s,tf,b=snapshotForUI(scopes.manual)
          manualVehicleTab.renderControls(b)
        end
        if controlsHeader('carInfo','Spawned GELua Car Info','Manual car physics, wheels and rendering diagnostics') then
          s,tf,b=snapshotForUI(scopes.manual)
          manualVehicleTab.renderMetrics(b)
        end
        if controlsHeader('closures','Manual Vehicle Closures','Hinge motion and physics') then
          s,tf,b=snapshotForUI(scopes.manual)
          manualVehicleTab.renderClosures(b)
        end
        if controlsHeader('audio','Manual Vehicle Audio','Independent engine-sound carrier') then
          s=snapshotForUI(scopes.audio)
          collisionAudioTab.renderCarrier(s.nativeAudio,s.ambientAudio)
        end
        im.EndTabItem()
      end



      if im.BeginTabItem("Collision") then
        loadControlsLayout()
        if controlsHeader('collision','JBeam Collision & Physics','Directional COL and Atlas box stretching') then
          s,tf=snapshotForUI(scopes.collision)
          collisionTab.renderJBeamCollision(tf)
        end
        require("envTraffic/ui/bodySlidingTab").render(im,envTraffic)
        aircraftStructuresTab.render()
        if controlsHeader('debug','Traffic Debug & Diagnostics','Collision probes and world forensics') then
          s,tf,b=snapshotForUI(scopes.collisionDebug)
          collisionTab.renderTrafficDebug(tf,s.worldCapture,b,s.triangleDebug)
        end
        if controlsHeader('dffDummies','DFF Dummy Markers & Names','Independent dummy marker overlay') then
          collisionTab.renderDffDummyDebug()
        end
        if controlsHeader('triangles','Live JBeam Triangle Debug','Deformed surfaces versus Atlas rigid boxes') then
          s=snapshotForUI(scopes.triangles)
          collisionTab.renderTriangleDebug(s.triangleDebug,s.nativePlayerCollision.workers)
        end
        im.EndTabItem()
      end

      if im.BeginTabItem("Terrain") then
        s,tf,b=snapshotForUI(scopes.terrain)
        terrainTab.render(s.terrain,b,dtReal)
        im.EndTabItem()
      end

      if im.BeginTabItem("Handling") then
        handlingTab.render()
        boatTab.renderHandlingTuner()
        helicopterTab.renderWaterTuner()
        im.EndTabItem()
      end

      if im.BeginTabItem("Explosions") then
        require('envTraffic/ui/explosionsTab').render(envTraffic)
        im.EndTabItem()
      end

      if im.BeginTabItem("Special Vehicle Handling") then
        loadControlsLayout()
        if im.Button((specialVehicleExpanded.tank and '[-] ' or '[+] ')..'Tank##special_vehicle_tank') then
          specialVehicleExpanded.tank=not specialVehicleExpanded.tank
          saveControlsLayout()
        end
        if specialVehicleExpanded.tank then tankTurretTab.render() end
        if im.Button((specialVehicleExpanded.plates and '[-] ' or '[+] ')..'License Plate Swing Physics##special_vehicle_plates') then
          specialVehicleExpanded.plates=not specialVehicleExpanded.plates
          saveControlsLayout()
        end
        if specialVehicleExpanded.plates then licensePlateSwingTab.render() end
        if im.Button((specialVehicleExpanded.missiles and '[-] ' or '[+] ')..'Aircraft: Missiles##special_vehicle_missiles') then
          specialVehicleExpanded.missiles=not specialVehicleExpanded.missiles
          saveControlsLayout()
        end
        if specialVehicleExpanded.missiles then tankTurretTab.missileTab.render(saveControlsLayout) end
        if im.Button((specialVehicleExpanded.machineGuns and '[-] ' or '[+] ')..'Aircraft: Machine Guns##special_vehicle_guns') then
          specialVehicleExpanded.machineGuns=not specialVehicleExpanded.machineGuns
          saveControlsLayout()
        end
        if specialVehicleExpanded.machineGuns then tankTurretTab.gunTab.render(saveControlsLayout) end
        im.EndTabItem()
      end

      if im.BeginTabItem("Damaged Parts") then
        s,tf,b=snapshotForUI(scopes.manual)
        damagedPartsTab.render()
        im.Separator()
        im.TextUnformatted("Manual vehicle damaged parts")
        manualVehicleTab.renderDamage(b)
        im.EndTabItem()
      end

      if im.BeginTabItem("Health") then
        require('envTraffic/ui/healthTab').render()
        im.EndTabItem()
      end

      if im.BeginTabItem("Traction Loss VFX") then
        im.TextUnformatted("Skidmarks")
        skidmarksTab.render()
        section("Tire Smoke")
        tireSmokeTab.render()
        section('Terrain Dust / Flying Debris')
        surfaceDustTab.render()
        im.EndTabItem()
      end

      if im.BeginTabItem("Destruction VFX") then
        tireSmokeTab.destructionVfxTab.render()
        im.EndTabItem()
      end

      if im.BeginTabItem("Audio") then
        s,tf,b=snapshotForUI(scopes.audio)
        collisionAudioTab.render()
        section('Manual engine audio')
        collisionAudioTab.renderCarrier(s.nativeAudio,s.ambientAudio)
        im.TextWrapped('Ambient engine carrier controls remain in Ambient Traffic; V387 gear and throttle transmission is unchanged.')
        im.EndTabItem()
      end

      if im.BeginTabItem("Helicopter") then
        s,tf,b=snapshotForUI(scopes.helicopter)
        helicopterTab.render(s.saHeli,s,helicopterLayout,catalogSection)
        im.EndTabItem()
      end

      if im.BeginTabItem("Airplane") then
        s,tf,b=snapshotForUI(scopes.plane)
        aircraftCatalogTab.renderPlane(s.saPlane,s)
        im.EndTabItem()
      end

      if im.BeginTabItem("Hovercraft") then
        s,tf,b=snapshotForUI(scopes.hover)
        aircraftCatalogTab.renderHovercraft(s.saHover,s)
        im.EndTabItem()
      end

      if im.BeginTabItem("Boats") then
        s,tf,b=snapshotForUI(scopes.boat)
        boatTab.render(s.saBoat,s)
        waterEffectsTab.render()
        im.EndTabItem()
      end

      if im.BeginTabItem("Ambient Traffic") then
        s,tf,b=snapshotForUI(scopes.ambient)
        ambientTrafficTab.render(tf,s)
        im.EndTabItem()
      end

      if im.BeginTabItem("Road Widths") then
        roadWidthsTab.render()
        im.EndTabItem()
      end

      if im.BeginTabItem("Distance Ranges") then
        s,tf,b=snapshotForUI(scopes.distances)
        distanceRangesTab.render(s,distanceLayout,catalogSection)
        im.EndTabItem()
      end

      if im.BeginTabItem("Vehicles") then
        s,tf,b=snapshotForUI(scopes.vehicles)
        vehicleManagerTab.render(s)
        im.EndTabItem()
      end

      if im.BeginTabItem("Vehicle List") then
        s,tf,b=snapshotForUI(scopes.catalog)
        trafficCatalogTab.render(tf,s,trafficCount[0])
        im.EndTabItem()
      end

      if im.BeginTabItem("AI Inspector") then
        trafficInspectorTab.render()
        im.EndTabItem()
      end

      if im.BeginTabItem("Profiler") then
        s,tf,b=snapshotForUI(scopes.profiler)
        profilerTab.render(s,tf)
        im.EndTabItem()
      end

      if im.BeginTabItem("Visual Test") then
        s,tf,b=snapshotForUI(scopes.fleet)
        visualDiagnosticsTab.renderVisualExperiment(tf)
        im.EndTabItem()
      end

      if im.BeginTabItem("Radius Visual") then
        s,tf,b=snapshotForUI(scopes.radius)
        visualDiagnosticsTab.renderRadiusVisual(s.radiusDebug or {})
        im.EndTabItem()
      end

      im.EndTabBar()
    end
    if isolating then im.EndDisabled() end
  end
  im.End()
  for scope,entry in pairs(snapshots) do
    if entry.frame~=snapshotFrame then snapshots[scope]=nil end
  end
end

local MOD_BUTTON='sandreasng.settings'
function M.getVueTrafficState(revision)
  local state=grabFleet.getAmbientMenuState()
  state.startupStatus,state.startupError,state.pendingStart=envTraffic.saTrafficGetStartupState(state.running)
  state.catalogRevision=trafficCatalog.selectionRevision()
  if revision~=state.catalogRevision then
    state.packs=envTraffic.getVehiclePacks()
    state.helicopters=vehicleSelector.getPursuitPreviews()
  end
  state.pursuit=envTraffic.getPursuitState()
  if envTraffic.pmCollision.active then state.blocked='PM collision isolation is active'
  elseif missionVehicle.active() then state.blocked='Traffic is managed by the mission' end
  return state
end

-- All Vue mutations use the same owners as the ImGui controls.
local vueFields={pool=true,activeTarget=true,parkedBudget=true,range=true}
function M.vueTrafficAction(action,key,value,revision)
  local ok,reason
  if action=='manager' then
    vehicleSelector.toggle('Spawn Vehicles')
    ok=true
  elseif action=='configuration' then
    vehicleSelector.open('Traffic Manager')
    ok=true
  elseif action=='pursuitCamera' then ok,reason=envTraffic.setPursuitCamera(value)
  elseif action=='pursuitRange' then ok,reason=envTraffic.setPursuitRange(value)
  elseif action=='pursuitRespawn' then ok,reason=envTraffic.setPursuitRespawn(value)
  elseif action=='pursuitRespawnDelay' then ok,reason=envTraffic.setPursuitRespawnDelay(value)
  elseif envTraffic.pmCollision.active or missionVehicle.active() then
    ok,reason=false,'Controls are unavailable during missions or PM isolation'
  elseif action=='pursuitDeploy' then ok,reason=envTraffic.deployPursuit(key,value)
  elseif action=='pursuitMode' then ok,reason=envTraffic.setPursuitMode(value)
  elseif action=='pursuitDelete' then ok,reason=envTraffic.deletePursuit()
  elseif action=='setting' and vueFields[key] then
    ok,reason=envTraffic.saTrafficSetAmbientSetting(key,value)
  elseif action=='pack' then
    if grabFleet.getAmbientMenuState().running then ok,reason=false,'Stop traffic before changing the mix'
    else ok,reason=envTraffic.setVehiclePackEnabled(key,value) end
  elseif action=='start' then
    local state=grabFleet.getAmbientMenuState()
    ok,reason=envTraffic.saTrafficQueueAmbient(state.pool)
  elseif action=='delete' then
    envTraffic.saTrafficDelete()
    ok=true
  else ok,reason=false,'Unknown traffic action' end
  return {ok=ok==true,message=not ok and (reason or 'Traffic action failed') or nil,state=M.getVueTrafficState(revision)}
end

function M.onExtensionUnloaded()
  if extensions.ui_pause_actions then extensions.ui_pause_actions.unregisterModButton(MOD_BUTTON) end
  vehicleGrabber.uninstall()
  cosmeticsGizmo.disable()
  vehicleSelector.cleanup()
end

function M.onExtensionLoaded()
  vehicleGrabber.install(extensions.core_nodegrabberGamepad)
  clearSnapshots()
  visible[0]=false
  extensions.load('ui_pause_actions')
  extensions.ui_pause_actions.registerModButton({
    id=MOD_BUTTON,tabId='mods',label='SAndreasNG',icon='carTop',
    componentName='/ui/ui-vue/mods/sandreasng/SAndreasNGSettings.vue'
  })
end
function M.toggle() visible[0]=not visible[0]; clearSnapshots() end
function M.show() visible[0]=true; clearSnapshots() end
function M.hide() visible[0]=false; clearSnapshots() end

return M
