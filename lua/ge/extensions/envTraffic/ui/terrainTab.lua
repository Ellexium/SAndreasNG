local M={}
local im=ui_imgui
local surfaces=require('envTraffic/physics/surfaceTypes')

-- V293 Terrain tab: read-only material inventory and explicit hole mask state.
-- Expandable sections match Vehicle List/Controls; no speculative tyre tuning.
local terrainExpanded={blocks=true,materials=true,water=true,waterObjects=false}
local terrainScanMessage=nil
local waterScanMessage=nil
local terrainWaterPoll=0
local terrainWaterObservation=nil
local terrainWaterProbe=nil
local terrainHoleEnabledPtr=im.BoolPtr(true)
local function terrainSection(id,label)
  local opened=terrainExpanded[id]==true
  if im.Button((opened and '[-] ' or '[+] ')..label..'##terrain_'..id) then
    terrainExpanded[id]=not opened
  end
  return terrainExpanded[id]==true
end
-- Display only: river flow does not enter simulation, nor does a missing
-- spline imply zero current. Velocity is a Catmull-Rom tangent estimate.
local function drawRiverFlow(w)
  if w.class~='River' then return end
  local f=w.flow or {status='unavailable',reason='flow_not_sampled'}
  if f.speedMps~=nil then
    im.TextUnformatted(string.format('  River physical flow magnitude: %.3f m/s (%.2f km/h)',
      f.speedMps,f.speedMps*3.6))
  else
    im.TextUnformatted('  River physical flow magnitude: unavailable')
  end
  if f.status=='estimated' and f.vectorMps then
    im.TextUnformatted(string.format('  Estimated local downstream: %s | compass bearing %.1f deg (clockwise from N)',
      f.compass,f.bearingDeg))
    im.TextUnformatted(string.format('  Estimated current velocity XYZ: (%.3f, %.3f, %.3f) m/s',
      f.vectorMps[1],f.vectorMps[2],f.vectorMps[3]))
    im.TextUnformatted(string.format('  Horizontal speed %.3f m/s | spline segment %d | centreline distance %.2f m',
      f.horizontalSpeedMps,f.segment,f.distanceFromCenterM))
    im.TextUnformatted('  Source: FlowMagnitudePhysics + ordered nodes / local Catmull-Rom tangent (ESTIMATE)')
  elseif f.status=='calm' then
    im.TextUnformatted('  River current: 0 m/s (no direction; FlowMagnitudePhysics = 0)')
  else
    im.TextUnformatted('  River flow direction: UNVERIFIED ('..tostring(f.reason)..')')
    im.TextUnformatted('  Physical magnitude is independent of the unavailable direction.')
  end
end
local function drawTerrainTab(snapshot,manualCar)
  local t=snapshot or envTraffic.getTerrainSnapshot()
  im.TextUnformatted('Physical Environment — Terrain, Water & River Flow (Terra HAL)')
  im.TextWrapped('The active .ter layer map identifies missing terrain (255) and material indices. ' ..
    'This is an index of TerrainBlocks, not a catalogue of roads or static meshes.')
  im.Separator()
  if im.Button('Rescan active terrain files') then
    local ok,msg=envTraffic.reloadTerrainIndex()
    terrainScanMessage=(ok and 'Indexed: ' or 'Unable to index: ')..tostring(msg)
    t=envTraffic.getTerrainSnapshot()
  end
  if terrainScanMessage then im.TextWrapped(terrainScanMessage) end
  im.TextUnformatted('Provider: standalone Terra | '..tostring(t.status or 'unknown'))
  im.TextUnformatted('Index status: '..tostring(t.status or 'unknown')..' | '..tostring(t.message or ''))
  if t.status=='unavailable' then im.TextWrapped('Terra is a REQUIRED separate mod. Install/enable Terra V001, then reconnect using Rescan. No EnvTraffic-owned terrain or water index remains.') end
  im.TextUnformatted(string.format('TerrainBlocks %d | indexed %d | hole cells %d | indexed material cells %d',
    t.blocks or 0,t.loaded or 0,t.holes or 0,t.materialCells or 0))
  im.TextUnformatted('Terrain-hole exclusions this session: '..tostring(t.holesExcluded or 0))
  local car=manualCar or {}
  if car.active and car.position then
    local x,y,z=car.position[1],car.position[2],car.position[3]
    local location=envTraffic.getTerrainAt(x,y)
    im.TextUnformatted(string.format('Manual test car terrain: %.1f, %.1f (z %.1f)',x,y,z))
    im.TextUnformatted(location.status=='hole' and '[HOLE] No terrain ground at this XY' or
      location.status=='material' and ('Painted terrain: ['..tostring(location.layer)..'] '..tostring(location.material)) or
      'Terrain status: '..tostring(location.status)..' ('..tostring(location.reason or 'no indexed terrain')..')')
    if location.terrain then im.TextUnformatted('TerrainBlock: '..tostring(location.terrain)) end
    im.TextWrapped('This is the .ter layer beneath the manual car XY, NOT verified tyre-contact material. ' ..
      'A TSStatic, DecalRoad, bridge, or other mesh can cover that terrain.')
    local contacts=envTraffic.getManualTerrainContacts()
    im.TextUnformatted('Wheel contact: painted terrain candidate vs applied handling surface:')
    if #contacts==0 then im.TextUnformatted('  No current wheel-ground contacts.') end
    for _,c in ipairs(contacts) do
      local desc=c.status=='material' and ('['..tostring(c.layer)..'] '..tostring(c.material)) or
        c.status=='hole' and '[HOLE] no painted terrain' or (tostring(c.status)..' / '..tostring(c.reason or 'not indexed'))
      im.TextUnformatted('  Wheel '..c.wheel..': paint '..desc..' | applied '..
        surfaces.names[c.surfaceId or 0]..' | '..tostring(c.reason or 'unknown'))
      im.TextUnformatted(string.format('    Extra suspension sinking %.1f mm',
        (c.surfaceSinkM or 0)*1000))
      if c.terrainHeight then
        im.TextUnformatted(string.format('    contact Z %.3f | terrain Z %.3f | delta %+0.3f m | query %s',
          c.position[3],c.terrainHeight,c.heightDifference or 0,tostring(c.source or 'unknown')))
      end
      if c.rayZ then
        im.TextUnformatted(string.format('    Competing ray Z %.4f | delta %+.4f m | class %s | id %s',
          c.rayZ,c.rayDelta,tostring(c.rayObjectClass or 'not returned'),tostring(c.rayObjectId or 'not returned')))
      end
    end
  end
  im.Separator()
  if terrainSection('water','Live water at manual GELua car') then
    local inventory=envTraffic.getWaterSnapshot()
    im.TextUnformatted(string.format('Water scene index: %s | Plane %d | Block %d | River %d',
      tostring(inventory.status), (inventory.counts or {}).WaterPlane or 0,
      (inventory.counts or {}).WaterBlock or 0,(inventory.counts or {}).River or 0))
    if im.Button('Rescan water objects##terrainWaterRescan') then
      local ok=envTraffic.reloadWaterIndex()
      waterScanMessage=ok and 'Water scene inventory refreshed.' or 'Partial/failed water inventory scan.'
      terrainWaterPoll=100
    end
    if waterScanMessage then im.TextWrapped(waterScanMessage) end
    if inventory.status=='unavailable' then im.TextWrapped('Standalone Terra water provider unavailable: '..tostring(inventory.reason)) end
    if car.active and car.position then
      local obs=terrainWaterObservation
      local probe=terrainWaterProbe
      if not obs and not probe then
        probe=envTraffic.getManualWaterProbe()
        terrainWaterProbe=probe
        if probe then
          local pos=probe.position
          obs=envTraffic.getWaterAt(pos[1],pos[2],pos[3])
          terrainWaterObservation=obs
        end
      end
      if probe then
        im.TextUnformatted(string.format('Water probe: lowest physical point (%s)',probe.source))
        im.TextUnformatted(string.format('World XYZ: %.3f, %.3f, %.3f | %.3f m below chassis origin',
          probe.position[1],probe.position[2],probe.position[3],probe.belowChassisOriginM))
      else
        im.TextUnformatted('Water probe: no physical vehicle geometry available.')
      end
      if not obs then obs={matches={},unknown={},status='unavailable'} end
      if #(obs.matches or {})==0 then im.TextUnformatted('No confirmed water volume at the lowest-point probe.') end
      for _,w in ipairs(obs.matches or {}) do
        im.TextUnformatted(string.format('%s | %s | %s',w.class,w.name,w.status))
        if w.material then im.TextUnformatted('  Water material: '..tostring(w.material)) end
        if w.surfaceZ then im.TextUnformatted(string.format('  Surface Z %.2f | depth below surface %.2f m',
          w.surfaceZ,w.depthM or 0)) end
        im.TextUnformatted('  Evidence: '..tostring(w.evidence))
        drawRiverFlow(w)
      end
      for _,w in ipairs(obs.unknown or {}) do
        im.TextUnformatted(string.format('[UNVERIFIED] %s | %s | %s',w.class,w.name,w.status))
        im.TextUnformatted('  Reason: '..tostring(w.evidence))
        drawRiverFlow(w)
      end
    else
      im.TextUnformatted('Spawn a manual GELua car to show live water containment.')
    end
    im.TextWrapped('River flow uses the physical FlowMagnitudePhysics property and a local ordered-node ' ..
      'Catmull-Rom direction estimate. Exact native per-slice current vectors are not claimed; ' ..
      'missing River geometry is shown as UNVERIFIED, not still water. Nothing here changes buoyancy or drag.')
    im.TextWrapped('Native water containment is used when exposed by the engine. WaterPlane uses its infinite ' ..
      'surface; WaterBlock geometry and River node projections are identified as estimates where applicable. ' ..
      'An unverified river must not be interpreted as dry.')
    if terrainSection('waterObjects','Active water objects and properties') then
      for _,w in ipairs(inventory.objects or {}) do
        im.Separator()
        im.TextUnformatted(w.class..' | '..w.name)
        if w.position then im.TextUnformatted(string.format('Position %.2f, %.2f, %.2f',
          w.position[1],w.position[2],w.position[3])) end
        if w.scale then im.TextUnformatted(string.format('Scale %.2f, %.2f, %.2f',
          w.scale[1],w.scale[2],w.scale[3])) end
        if w.riverNodes then im.TextUnformatted('Readable river nodes: '..tostring(w.riverNodes)) end
        if w.class=='River' then
          im.TextUnformatted('Spline-flow direction estimation: '..(w.flowDirectionReadable and 'available' or 'unavailable'))
        end
        if w.waveStatus then
          im.TextUnformatted(string.format('Displacement waves: %s | authored maximum offset %.3f m',w.waveStatus,w.waveAmplitudeBoundM))
          local coeff=w.waveCoefficients
          for i=1,#coeff,4 do
            im.TextUnformatted(string.format('  Wave: amplitude %.3f m | speed %.3f rad/s | direction %.3f %.3f',coeff[i],coeff[i+1],-coeff[i+2],-coeff[i+3]))
          end
        end
        local keys={}
        for key in pairs(w.properties or {}) do keys[#keys+1]=key end
        table.sort(keys)
        for _,key in ipairs(keys) do
          im.TextUnformatted('  '..key..': '..tostring(w.properties[key]))
        end
      end
      if #(inventory.objects or {})==0 then im.TextUnformatted('No water scene objects indexed.') end
    end
  end
  im.Separator()
  terrainHoleEnabledPtr[0]=t.enabled~=false
  if im.Checkbox('Exclude .ter holes from ground-height physics##terrainHoleToggle',terrainHoleEnabledPtr) then
    envTraffic.setTerrainHoleExclusion(terrainHoleEnabledPtr[0])
  end
  im.TextWrapped('When enabled, wheel and chassis height queries inside a known .ter hole cannot use ' ..
    'the raw terrain height as support. Real road/bridge meshes can still be used via the static-ray fallback.')
  im.TextWrapped('Terra owns detection and scene rescans; EnvTraffic owns this checkbox and physics response. ' ..
    'The exclusion toggle saves under /settings/envtraffic/terrain_settings.json. ' ..
    'Terrain and water are rescanned on World Editor open and close; save terrain edits before closing. ' ..
    'Unknown .ter versions and unavailable transforms are not guessed.')
  if terrainSection('blocks','Active TerrainBlocks') then
    for i,b in ipairs(t.terrains or {}) do
      im.Separator()
      im.TextUnformatted(tostring(b.name or 'TerrainBlock')..' | '..tostring(b.status))
      if b.path then im.TextWrapped('File: '..b.path) end
      if b.error then im.TextWrapped('Index error: '..b.error) end
      if b.size then
        im.TextUnformatted(string.format('%d x %d | %.3f m/cell | %d hole cells',
          b.size,b.size,b.squareSize or 1,b.holes or 0))
      end
      if b.origin then im.TextUnformatted(string.format('Origin: %.2f, %.2f, %.2f',
        b.origin[1],b.origin[2],b.origin[3])) end
      if terrainSection('materials_'..i,'Indexed terrain materials') then
        local items=b.materials or {}
        if #items==0 then im.TextUnformatted('No material labels available in this terrain index.') end
        for _,mat in ipairs(items) do
          im.TextUnformatted(string.format('[%d] %s | %d cells',mat.index,tostring(mat.name),mat.cells))
        end
      end
    end
  end
end

function M.render(snapshot,manualCar,dtReal)
  if manualCar.active and manualCar.position then
    terrainWaterPoll=terrainWaterPoll+(type(dtReal)=='number' and dtReal or 1/60)
    if terrainWaterPoll>=0.20 or not terrainWaterObservation then
      terrainWaterProbe=envTraffic.getManualWaterProbe()
      if terrainWaterProbe then
        local point=terrainWaterProbe.position
        terrainWaterObservation=envTraffic.getWaterAt(point[1],point[2],point[3])
      else
        terrainWaterObservation=nil
      end
      terrainWaterPoll=0
    end
  else
    terrainWaterProbe=nil
    terrainWaterObservation=nil
    terrainWaterPoll=0
  end
  drawTerrainTab(snapshot,manualCar)
end

return M
