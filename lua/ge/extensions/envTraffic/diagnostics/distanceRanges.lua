-- V173 read-only audit of operational metre ranges in EnvTraffic.
-- Mutable settings come from the UI snapshot, not from duplicated defaults.
-- Source column names point to modules owning the actual tests/constants.
local M={}
local function fmt(n)
  n=tonumber(n) or 0
  if math.abs(n-math.floor(n))<.001 then return string.format('%d',n) end
  return string.format('%.2f',n)
end
local function add(rows,category,name,metres,ref,meaning,source)
  rows[#rows+1]={category=category,name=name,metres=tostring(metres),reference=ref,
    meaning=meaning,source=source}
end
function M.rows(s)
  s=s or {}
  local tf=s.saFleet or {}
  local a=tf.ambient or {}
  local lights=s.spotlights or {}
  local audio=s.ambientAudio or {}
  local audioRadius=tonumber(audio.radius) or 50
  local group=lights.groupControls or {}
  local r=tonumber(a.range) or 500
  local rows={}
  local function row(cat,name,metres,ref,meaning,src) add(rows,cat,name,metres,ref,meaning,src) end
  row('Audio','Ambient engine audio selection radius',fmt(audioRadius)..' (adjustable 10-200)','Camera XYZ (player fallback)','Assign up to '..fmt(tonumber(audio.familyCount) or 0)..' preloaded metadata-defined sound carriers; all distances 3D','audio/ambientCarrierPool.lua')
  row('Audio','Ambient engine fade band',fmt(audioRadius*.70)..'-'..fmt(audioRadius),'Camera XYZ (player fallback)','Native sound gain ramps down over outer 30% of sphere; gain support is experimental','audio/ambientCarrierPool.lua')
  row('Audio','Ambient owned-car grace edge',fmt(audioRadius)..'-'..fmt(audioRadius+3),'Camera XYZ (player fallback)','Existing assignments can remain for 3m beyond selection edge to avoid thrashing','audio/ambientCarrierPool.lua')
  row('Audio','Carrier follow minimum movement','0.005','Render-predicted car position','Skip native cluster repositioning below 5mm between frames','audio/ambientCarrierPool.lua')
  row('Audio','Carrier abrupt-jump guard','>5','Carrier delta XYZ per frame','Unassign carrier rather than produce a large teleport-induced Doppler spike','audio/ambientCarrierPool.lua')
  row('Population','Active population radius',fmt(r)..' (adjustable 150-600)','Effective player XY','Desired distribution region; manager refills its active-car deficit','traffic/populationManager.lua')
  row('Population','Normal radius recycling',fmt(r+75),'Effective player XY','Ordinary off-camera retirement starts 75m outside the chosen radius','traffic/populationManager.lua')
  row('Population','Forced radius recycling','>'..fmt(r+175),'Effective player XYZ','Reclaim unprotected cars outside radius + 175m, even when visible; otherwise dormant','traffic/populationManager.lua')
  row('Population','Initial placement distance','38-'..fmt(r-16),'Effective player XY','Spawned on start, subject to safe slot and road checks','traffic/populationManager.lua')
  row('Population','Normal placement distance',fmt(math.min(85,math.max(50,r*.32)))..'-'..fmt(r-16),'Effective player XY','Newly activated or repositioned traffic','traffic/populationManager.lua')
  row('Population','Initial road cache window','radius + 200 = '..fmt(r+200),'Effective player XY','Navigation road-candidate cache search extent','traffic/populationManager.lua')
  row('Population','Road-cache movement trigger','30','Effective player XY','Rebuild nearby-road shortlist after 30m movement','traffic/populationManager.lua')
  row('Population','Road segment lengths','7+; spawn spans <=80','Navigation edge','Long edges split virtually for spawn discovery; original graph unchanged','traffic/populationManager.lua')
  row('Population','Minimum road width','3.6','Navigation edge','Reject insufficient road width','traffic/populationManager.lua')
  row('Population','Current-road recognition','<80','Effective player to road XY','Use connected road corridor instead of broad nearby roads','traffic/populationManager.lua')
  row('Population','Forward active corridor','28-'..fmt(math.min(178,r-12)),'Effective driver heading XY','Count aligned same-direction/oncoming traffic; side streets excluded (vertical diff <16m)','traffic/populationManager.lua')
  row('Population','Forward protected corridor','28-'..fmt(r-12),'Effective driver heading XY','Existing forward traffic retained; forward placement activates above 40 km/h','traffic/populationManager.lua')
  row('Population','Forward placement target',fmt(tonumber(a.forwardSpawnWindow) or 166)..'-'..fmt(r),'Player forward XY, >40 km/h','Fixed minimum; maximum is population radius','traffic/populationManager.lua')
  row('Population','Compulsory rear donor','>100','Player backward XY, >30 km/h','Rear wedge donor after expanded frustum test; one per management cycle','traffic/populationManager.lua')
  row('Population','Visible fallback admission',fmt(math.max((tonumber(a.forwardSpawnWindow) or 166),math.min(138,math.max(112,r-28))))..'+','Effective player XY','Fallback still respects minimum forward spawn distance','traffic/populationManager.lua')
  row('Population','Forward traffic vertical tolerance','<16','Effective driver Z','Prevent bridge/tunnel traffic counted in same corridor','traffic/populationManager.lua')
  row('Population','Road spawn vertical separation','>4.5','Spawn vs car Z','Ignore other car on another road level','traffic/populationManager.lua')
  row('Population','Same-lane spawn gap',fmt(13.5-2.5*math.pow((tonumber(a.forwardPressure) or 100)/100,1.4)),'Along lane','Longitudinal spawn spacing; depends on forward pressure','traffic/populationManager.lua')
  row('Population','Normal retirement minimum',fmt(r),'Effective player XY','Can recycle unseen non-protected traffic past population radius','traffic/populationManager.lua')
  row('Population','Forward donor minimum','110','Effective player XY','Lower bound for off-camera forward replenishment donors','traffic/populationManager.lua')
  row('Population','Manual force-recycle minimum','100','Effective player XY','Force button still protects visible cars and forward corridor','traffic/populationManager.lua')
  row('Population','Population road refresh cell','100','Nav index XY','Road buckets for finding nearby road candidates','traffic/populationManager.lua')
  row('Population','Road route construction','900','Nav route length','Build route for each new/relocated ambient car','traffic/populationManager.lua')
  row('Presentation','Initial fleet PM warm-up','1 visible frame','Camera frustum','Stage all active and dormant body, wheel and lamp PMs in front of camera once, then restore normal presentation','presentation/fleetVisuals.lua')
  row('Presentation','Full PM body updates','0-100','Camera XYZ (player fallback)','No distance-rate cap on visible body transforms','presentation/rateTiers.lua')
  row('Presentation','PM 25 Hz tier','>100-<500','Camera XYZ (player fallback)','Visible body PM transforms capped at 25 Hz','presentation/rateTiers.lua')
  row('Presentation','PM 10 Hz tier','500+','Camera XYZ (player fallback)','Visible body PM transforms capped at 10 Hz','presentation/rateTiers.lua')
  row('Presentation','Off-frustum freeze','>100','Camera frustum','Skip PM body transforms and hide distant visuals','presentation/fleetVisuals.lua')
  row('Presentation','Wheel and lamp PM detail','<=100','Camera XYZ (player fallback)','Hide wheels/lamp PMs and stop detailed writes beyond 100m','presentation/fleetVisuals.lua')
  row('Presentation','Pose teleport reset','>6','Pose delta XYZ','Reset handoff interpolation after a large position jump','presentation/handoffTimeline.lua')
  row('Simulation','Near worker physics','<=100','Camera XYZ (player fallback)','30 Hz simulation (workers)','bridge/workerBridge.lua')
  row('Simulation','Far worker physics','>100','Camera XYZ (player fallback)','20 Hz simulation (workers)','bridge/workerBridge.lua')
  row('Simulation','Emergency overall recycle','>=300 km/h','World speed vector','Quarantine any awake ambient car, independent of contact, camera or control','traffic/emergencyRecycle.lua')
  row('Simulation','Free-flow activation','>140','Effective player XYZ','Ordinary ambient cars enter simplified physics/AI','fleet/core.lua')
  row('Simulation','Free-flow release','<=120','Effective player XYZ','Return to interactive physics/AI; 20m hysteresis','fleet/core.lua')
  row('AI & routing','Intelligence focus radius',fmt(tf.intelligenceRadiusMeters or 75)..' (1-1000)','Configured focus XYZ','Native traffic signal compliance','traffic/intelligenceZone.lua')
  row('AI & routing','Route generation default','900','Road graph metres','Default AI route length','ai/driver.lua')
  row('AI & routing','AI path end tolerance','5','Current path target','Minimum base reached-distance heuristic','ai/driver.lua')
  row('AI & routing','GELua AI grid cell','24','World XY','AI driver spatial grid buckets','ai/driver.lua')
  row('AI & routing','Deadlock reverse target','2.2','Car reverse along heading','Physically backed short escape; rear occupancy veto','flow/coordinator.lua')
  row('AI & routing','Local head-on bypass candidate span','8-24','Road centerline ahead','Only stopped opposing pairs with navigable clearance in the existing 26m neighbor region','flow/coordinator.lua')
  row('AI & routing','Local detour target points','3','Road-relative coordinates','Detour around actual blocker footprint and rejoin authored lane; event-generated, not a graph search','flow/coordinator.lua')
  row('Lighting','Base spotlight length',fmt(lights.rangeMeters or 48)..' (8-1000)','Per light emitter','Base beam reach; per-type overrides may apply','presentation/spotlights.lua')
  for _,g in ipairs({'headlights','foglights','brakes','taillights','reverse','indicatorsFront','indicatorsRear'}) do
    local entry=group[g]
    if entry then
      row('Lighting',g..' spotlight length',fmt(entry.rangeMeters),'Emitter','Live actual reach for '..g,'presentation/spotlights.lua')
    end
  end
  row('Debug','Debug overlay radius',fmt((s.radiusDebug or {}).radiusMeters or 150),'Camera/player XYZ','Configurable debug sphere/cylinder','diagnostics/radiusDebug.lua')
  row('Debug','Debug nearby traffic drawing','95','Effective player XY','Nearby debug-car labels/markers','presentation/fleetDebug.lua')
  row('Debug','Debug projected direction drawing','135','Effective player XY','Outer debug car direction drawing','presentation/fleetDebug.lua')
  return rows
end
return M
