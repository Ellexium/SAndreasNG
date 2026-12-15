-- EnvTraffic-scoped tuning interface. Atlas owns persistence and live state.
local M={}
local im=ui_imgui
local atlas=require('atlasShared/vehicleAtlas')
local visible=im.BoolPtr(false)
local defaults=atlas.getReactionDefaults()
local keys={
  'impulseScale','pulseDuration','patchNodes','weightFloor','weightPower',
  'maxImpulse','nodeForceLimit','solverMassScale','turnMassFactor','strictRotation',
  'interiorShield','surfaceDepth','minReceiverMass','massBias',
  'damageScale','pushScale','rotationScale','impactBudget','impactBudgetWindow',
  'heavyCarryStrength','heavyCarryStartKg','heavyCarryFullKg','heavyCarrySpeedMS',
  'heavyDirectionalStrength','heavyDirectionalYawScale','heavyDirectionalSpeedMS',
  'propRestitution','propSpeed','propUpSpeed'
}
local sliders={}
local shieldPtr=im.BoolPtr(defaults.interiorShield>=0.5)
local strictPtr=im.BoolPtr(defaults.strictRotation>=0.5)
for _,key in ipairs(keys) do
  local value=defaults[key]
  sliders[key]=(key=='patchNodes' or key=='interiorShield') and im.IntPtr(value) or im.FloatPtr(value)
end
local lastVehicle=nil
local lastForceLimit=nil
local lastMonitorState=false
local function readTuning()
  local tune=atlas.getReactionTuning('envTraffic')
  for _,key in ipairs(keys) do sliders[key][0]=tune[key] end
  shieldPtr[0]=tune.interiorShield>=0.5
  strictPtr[0]=tune.strictRotation>=0.5
end
local function updateValue(key,value)
  if atlas.setReactionTuning('envTraffic',key,value) then
    sliders[key][0]=atlas.getReactionTuning('envTraffic')[key]
    if key=='interiorShield' then shieldPtr[0]=sliders[key][0]>=0.5 end
    if key=='strictRotation' then strictPtr[0]=sliders[key][0]>=0.5 end
  end
end
local function syncVehicleMonitor(isOpen)
  local v=be and be:getPlayerVehicle(0)
  local id=v and v:getID() or nil
  if lastVehicle and lastVehicle~=id and lastMonitorState then
    local old=be and be:getObjectByID(lastVehicle)
    if old then old:queueLuaCommand('if extensions.atlasSharedVehicle then extensions.atlasSharedVehicle.setReactionMonitor(false) end') end
  end
  if v and isOpen then
    local t=atlas.getReactionTuning('envTraffic')
    if lastVehicle~=id then
      atlas.ensureVehicle(v)
      v:queueLuaCommand('extensions.load("atlasSharedVehicle")')
    end
    if lastVehicle~=id or not lastMonitorState then
      v:queueLuaCommand('if extensions.atlasSharedVehicle then extensions.atlasSharedVehicle.setReactionMonitor(true) end')
    end
    if lastVehicle~=id or lastForceLimit~=t.nodeForceLimit then
      v:queueLuaCommand(string.format('if extensions.atlasSharedVehicle then extensions.atlasSharedVehicle.setActuatorForceLimit(%.12g) end',t.nodeForceLimit))
      lastForceLimit=t.nodeForceLimit
    end
  elseif lastVehicle and lastMonitorState then
    local old=be and be:getObjectByID(lastVehicle)
    if old then old:queueLuaCommand('if extensions.atlasSharedVehicle then extensions.atlasSharedVehicle.setReactionMonitor(false) end') end
  end
  lastVehicle=id
  lastMonitorState=isOpen
end
local function sliderFloat(key,label,minval,maxval,format,help)
  if im.SliderFloat(label,sliders[key],minval,maxval,format) then
    updateValue(key,sliders[key][0])
  end
  if help then im.TextWrapped(help) end
end
local function sliderInt(key,label,minval,maxval,help)
  if im.SliderInt(label,sliders[key],minval,maxval) then
    updateValue(key,sliders[key][0])
  end
  if help then im.TextWrapped(help) end
end
local function getVehicleId()
  local v=be and be:getPlayerVehicle(0)
  return v and v:getID() or nil
end
function M.onExtensionLoaded()
  readTuning()
end
function M.show() visible[0]=true end
function M.hide() visible[0]=false;syncVehicleMonitor(false) end
function M.toggle() visible[0]=not visible[0] end
function M.onUpdate()
  syncVehicleMonitor(visible[0])
  if not visible[0] then return end
  im.SetNextWindowSize(im.ImVec2(670,575),im.Cond_FirstUseEver)
  if im.Begin('Atlas - JBeam Impact Tuner',visible) then
    im.TextUnformatted('Atlas V062 | EnvTraffic JBeam reaction tuning')
    im.TextWrapped('Local body deformation and whole-car recoil can now be tuned independently. Changes are live, and old saved tunings gain the new defaults. Only the solver mass settings alter worker-side collision calculations.')
    im.Separator()
    if im.BeginTabBar('##AtlasImpactTabs') then
      if im.BeginTabItem('Motion & Damage') then
        im.TextUnformatted('Independent collision response')
        sliderFloat('damageScale','Damage strength x',0,2,'%.2f',
          'Scales concentrated exterior JBeam contact forces. Default 1.00x. This is not a guarantee of identical crumpling at different recoil settings.')
        sliderFloat('pushScale','Whole-vehicle push x',0,2,'%.2f',
          'Desired net translation impulse vs. normal. Default 0.35x. Distributed structural support forces cancel part of the rigid-body component.')
        sliderFloat('rotationScale','Whole-vehicle rotation x',0,2,'%.2f',
          'Desired net rotational impulse about the structural support centroid. Default 0.65x. Not the worker solver inertia setting.')
        im.Separator()
        im.TextUnformatted('Heavy traffic carry-through (direct impact relief)')
        sliderFloat('heavyCarryStrength','Heavy carry-through strength',0,1,'%.2f',
          'Reduces actual collision impulse into the contact nodes when a heavy traffic vehicle gains outward speed. 0 = disabled. Prevents rearward compensation forces increasing with carry-through.')
        sliderFloat('heavyCarryStartKg','Start relief above traffic mass (kg)',500,20000,'%.0f',
          'Vehicles at/below this mass receive no extra relief. Default 2200 kg, leaving smaller cars untouched.')
        sliderFloat('heavyCarryFullKg','Full relief mass (kg)',1000,30000,'%.0f',
          'Smooth ramp reaches maximum at this mass. Default 8500 kg. Atlas prevents a zero-length ramp.')
        sliderFloat('heavyCarrySpeedMS','Movement for full credit (m/s)',0.1,5,'%.2f',
          'Worker-measured outgoing translational speed gain needed for full motion credit. A truck not moving away gets none. Default 1 m/s.')
        im.Separator()
        im.TextUnformatted('Directional heavy-vehicle traction')
        sliderFloat('heavyDirectionalStrength','Directional carry-through',0,1,'%.2f',
          'Restores the measured sideways friction component when a heavy moving truck drags the struck car. No new worker impulse is created. 0 preserves V052 carry; default 1.00.')
        sliderFloat('heavyDirectionalYawScale','Directional yaw response x',0,2,'%.2f',
          'Target rotation response for heavy travel-aligned side friction at the actual contact patch. Blends from ordinary rotation strength; default 0.85.')
        sliderFloat('heavyDirectionalSpeedMS','Truck tangential movement for full carry (m/s)',0.1,10,'%.2f',
          'Only the truck velocity component tangent to the contact qualifies. Stationary trucks receive no directional bonus. Default 1 m/s.')
        im.TextWrapped('V049 fix: relief scales the impact at the struck nodes BEFORE recoil separation. Increasing carry no longer adds counterforces at the rear. Heavy-hit deformation is also reduced, rather than being artificially preserved through bending. Damage strength remains independently tunable, but matching the old damage at zero stopping impulse is not physically achievable without an additional local deformation model. Requires EnvTraffic V253.')
        im.Separator()
        sliderFloat('impulseScale','JBeam impulse delivery x' ,0,3,'%.2f',
          'Overall multiplier applied BEFORE the separate damage/push/rotation controls. 1.00x is unchanged input.')
        im.TextWrapped('For example: Damage 1.00, Push 0.35, Rotation 0.65 preserves localized contact forces while reducing the mass-weighted rigid modes. A valid, distributed exterior structural support is required; otherwise Atlas falls back to the lowest requested scale rather than applying an unsafe counterforce.')
        im.TextWrapped('Important: base damage/push/rotation separation still uses a structural projection. Heavy carry-through itself does not increase projection forces. Traffic-side momentum remains unchanged: this is a gameplay relief, not a momentum-conserving two-way solver.')
        im.EndTabItem()
      end
      if im.BeginTabItem('Contact & Damage') then
        if im.Checkbox('Strict rotational safeguard (experimental)',strictPtr) then
          updateValue('strictRotation',strictPtr[0] and 1 or 0)
        end
        im.TextWrapped('Limits Atlas-delivered net torque using live native rotation while preserving total impact force. Does not damp free rotation or change traffic-side stopping. Applies on the next collision batch.')
        im.Separator()
        sliderFloat('pulseDuration','Force pulse (seconds)',0.008,0.3,'%.3f',
          'Same impulse spread over a longer pulse has a lower instantaneous peak force. Default 0.065s.')
        sliderInt('patchNodes','Receiving nodes per contact',1,24,
          'Maximum local contact receivers. More nodes distribute localized forces more broadly.')
        sliderFloat('weightFloor','Node weight softness (m2)',0.002,0.5,'%.3f',
          'Distance-squared weighting base: larger values spread damage more evenly.')
        sliderFloat('weightPower','Node distance exponent',0.2,4,'%.2f',
          'Larger exponent concentrates local force around the collision point.')
        im.EndTabItem()
      end
      if im.BeginTabItem('Interior Shield') then
        im.TextWrapped('Exterior eligibility uses geometry and node mass, never vehicle-specific part names. The motion support set separately samples the exterior shell and rejects thin or singular structural distributions.')
        if im.Checkbox('Protect interior volumes (default ON)',shieldPtr) then
          updateValue('interiorShield',shieldPtr[0] and 1 or 0)
        end
        sliderFloat('surfaceDepth','Exterior skin depth (m)',0.06,0.65,'%.2f',
          'Maximum depth from exterior collision face. 0.20 m default. Very narrow values may skip contacts.')
        sliderFloat('minReceiverMass','Minimum receiver node mass (kg)',0,12,'%.2f',
          'Exclude lightweight node receivers. The motion-support projector uses a minimum of 1.75 kg independently.')
        sliderFloat('massBias','Load-bearing mass preference',0,1.5,'%.2f',
          'Favor heavier eligible contact receivers, keeping total contact impulse unchanged.')
        im.EndTabItem()
      end
      if im.BeginTabItem('Limits & Solver') then
        sliderFloat('maxImpulse','Max delivered impulse / contact (N s)',0,50000,'%.0f',
          '0 = unlimited. Limits EACH contact before the shared rolling budget.')
        sliderFloat('impactBudget','Shared impulse budget (N s)',0,100000,'%.0f',
          'Default 30000. 0 disables. One per-vehicle token bucket across all Atlas boxes prevents nearby/overlapping contacts from bypassing the limit.')
        sliderFloat('impactBudgetWindow','Budget refill interval (s)',0.03,0.5,'%.3f',
          'Default 0.10s. Budget tokens refill by simulation time, allowing sustained impacts without unlimited simultaneous impulses.')
        sliderFloat('nodeForceLimit','Peak force per JBeam node (N)',0,3000000,'%.0f',
          '0 = unlimited. Native hard cap applied AFTER all active pulses are summed. Affects integrated impulse when clipping occurs.')
        im.Separator()
        sliderFloat('solverMassScale','Effective JBeam linear mass x',0.2,5,'%.2f',
          'Mass EnvTraffic assumes in the collision solver, not the true JBeam mass.')
        sliderFloat('turnMassFactor','Solver turn inertia = mass x',0.5,12,'%.2f',
          'Worker-side yaw inertia approximation, default 3x.')
        local nativeMass=atlas.getVehicleMass and atlas.getVehicleMass(getVehicleId()) or nil
        if nativeMass then
          local t=atlas.getReactionTuning('envTraffic')
          im.Text(string.format('JBeam: %.0f kg | Worker: %.0f kg | Turn proxy: %.0f',nativeMass,nativeMass*t.solverMassScale,nativeMass*t.solverMassScale*t.turnMassFactor))
        end
        im.EndTabItem()
      end
      if im.BeginTabItem('Props') then
        im.TextWrapped('Movement-oriented response for native Prop models. Native cars retain their existing settings.')
        sliderFloat('propRestitution','Prop restitution',0,0.5,'%.2f')
        sliderFloat('propSpeed','Prop velocity limit (m/s)',1,40,'%.1f',
          'Limits collision-induced speed and each velocity gain. Existing faster motion is not forcibly stopped.')
        sliderFloat('propUpSpeed','Prop upward velocity limit (m/s)',0,15,'%.1f',
          'Limits collision-induced upward motion, including overlapping blast pulses.')
        im.EndTabItem()
      end
      if im.BeginTabItem('Diagnostics') then
        local stats=atlas.getReactionDelivery('envTraffic')
        im.TextUnformatted('Contact delivery (since last clear)')
        im.Text(string.format('Contacts: %d | Limited contacts: %d | Shared budget hits: %d',stats.contacts or 0,stats.limited or 0,stats.budgetLimited or 0))
        im.Text(string.format('Raw: %.1f N s | Native impact after relief/limits: %.1f N s | Peak: %.1f N s',stats.lastRaw or 0,stats.lastDelivered or 0,stats.peakRaw or 0))
        im.Text(string.format('Cumulative raw: %.1f | Native queued: %.1f',stats.rawTotal or 0,stats.deliveredTotal or 0))
        im.Text(string.format('Last box: %s | Nodes: %d | Pulse: %.0f ms',tostring(stats.lastBox),stats.lastNodes or 0,(stats.lastDuration or 0)*1000))
        im.Text(string.format('Target mass: %.0f kg | Collision-induced outward gain: %.2f m/s',stats.lastTargetMass or 0,stats.lastTargetAwayGain or 0))
        im.Text(string.format('Carry credit: %.1f%% | Contact impact retained: %.1f%% | Effective JBeam push: %.3fx',100*(stats.lastCarryCredit or 0),100*(stats.lastContactCarryFactor or 1),stats.lastEffectivePush or 0))
        im.Text(string.format('Credited contacts: %d | V049 mode: direct contact attenuation',stats.creditedContacts or 0))
        im.Text(string.format('Directed hits: %d | Weight: %.2f | Retained traction: %.0f N s | Yaw response: %.2fx',
          stats.directionalContacts or 0,stats.lastDirectionalWeight or 0,
          stats.lastDirectionalImpulse or 0,stats.lastDirectionalYawScale or 0))
        local st=atlas.getStats()
        im.Text(string.format('Rigid-mode projections: %d | Conservative fallbacks: %d',st.motionProjections or 0,st.motionFallbacks or 0))
        im.Text(string.format('Proxy generation: %d | Build: %s | Model: %s',st.proxyGeneration or 0,tostring(st.proxyBuildReason),tostring(st.modelName)))
        im.Text(string.format('Invalidations: %d identity, %d lifecycle',st.identityInvalidations or 0,st.lifecycleInvalidations or 0))
        im.Text(string.format('Shield rejected: %d interior, %d light | Skipped: %d',st.interiorCandidatesRejected or 0,st.lightCandidatesRejected or 0,st.unsafeReactionsSkipped or 0))
        local vid=getVehicleId()
        local monitor=vid and atlas.getReactionMonitor(vid)
        if monitor then
          im.Text(string.format('Active pulses: %d | Peak concurrent: %d | Queued/0.4s: %d',monitor.active or 0,monitor.maxConcurrent or 0,monitor.queued or 0))
          im.Text(string.format('Peak node force: %.0f N | Clips/0.4s: %d',monitor.peakForce or 0,monitor.forceClips or 0))
        else
          im.TextWrapped('Native JBeam actuator telemetry pending; enter a JBeam vehicle to monitor.')
        end
        if im.Button('Clear contact telemetry') then atlas.clearReactionDelivery('envTraffic') end
        if im.Button('Rebuild Atlas boxes for current vehicle') then
          local current=be and be:getPlayerVehicle(0)
          if current then
            atlas.invalidateVehicle(current:getID(),'manualRebuild')
            atlas.updatePose(current)
          end
        end
        im.TextWrapped('The recorder captures selected local receivers, projection mode, support count, and native aggregate force. All spatial data is in the vehicle geometry generation active at impact.')
        im.EndTabItem()
      end
      im.EndTabBar()
    end
    im.Separator()
    if im.Button('Restore safe defaults') then
      atlas.resetReactionTuning('envTraffic');readTuning();lastForceLimit=nil
    end
    im.SameLine()
    if im.Button('Save tuning') then atlas.saveReactionTuning('envTraffic') end
    im.SameLine()
    if im.Button('Load saved tuning') then atlas.loadSavedReactionTuning('envTraffic');readTuning();lastForceLimit=nil end
  end
  im.End()
end
-- These hooks accelerate refresh when the tuner extension is loaded. Atlas
-- also checks concrete vehicle/vdata identity in its normal pose path, so a
-- closed tuner is NOT required for correct replacement handling.
function M.onVehicleReplaced(vehicleId)
  if type(vehicleId)=='number' then
    atlas.invalidateVehicle(vehicleId,'vehicleReplacedHook')
  end
end
function M.onVehicleSpawned(vehicleId)
  if type(vehicleId)=='number' then atlas.invalidateVehicle(vehicleId,'vehicleSpawnedHook') end
end
function M.onVehicleResetted(vehicleId)
  if type(vehicleId)=='number' then atlas.invalidateVehicle(vehicleId,'vehicleResetHook') end
end
function M.onVehicleDestroyed(vehicleId)
  if type(vehicleId)=='number' then atlas.invalidateVehicle(vehicleId,'vehicleDestroyedHook') end
end
function M.onExtensionUnloaded() syncVehicleMonitor(false) end
return M
