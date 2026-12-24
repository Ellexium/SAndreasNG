local M={}
local im=ui_imgui
local aircraftFragmentError=nil
function M.render(match,searching)
  local function section(label)
    if not searching then im.Separator();im.TextUnformatted(label) end
  end
  section('Aircraft structural components (converted DAE)')
  local v=envTraffic.saAircraftComponentsStatus()
  if match('Draw aircraft components','aircraft overlay') and im.Button(v.enabled and '[X] Draw aircraft components' or '[ ] Draw aircraft components') then
    envTraffic.saAircraftComponentsSetEnabled(not v.enabled)
  end
  if match('Component bounds','aircraft overlay') and im.Button(v.showBounds and '[X] Component bounds' or '[ ] Component bounds') then
    envTraffic.saAircraftComponentsSetBounds(not v.showBounds)
  end
  if match('Triangle outlines','aircraft overlay') and im.Button(v.showMesh and '[X] Triangle outlines' or '[ ] Triangle outlines') then
    envTraffic.saAircraftComponentsSetMesh(not v.showMesh)
  end
  if match('Collision sphere ownership','aircraft overlay') and im.Button(v.showOwnership and '[X] Collision sphere ownership' or '[ ] Collision sphere ownership') then
    envTraffic.saAircraftComponentsSetOwnership(not v.showOwnership)
  end
  section('Aircraft structural damage and detachable parts')
  if match('Dismantle selected aircraft') and im.Button('Dismantle selected aircraft##aircraftFragments') then
    local ok,result=envTraffic.saAircraftDismantle()
    if not ok then
      aircraftFragmentError=tostring(result)
    else aircraftFragmentError=nil end
  end
  if match('Restore aircraft') and im.Button('Restore aircraft##aircraftFragments') then
    envTraffic.saAircraftRestoreFragments()
    aircraftFragmentError=nil
  end
  if aircraftFragmentError then im.TextWrapped('Dismantle: '..aircraftFragmentError) end
  local damage=v.impactDamage or {}
  if match('Impact damage statistics','detachments broken landing gear') then
    im.TextUnformatted(string.format('Impact detachments %d | broken landing gear %d',
      damage.automaticDetachments or 0,damage.brokenGear or 0))
    if damage.lastPart then
      im.TextUnformatted(string.format('Last damaged: %s | %.0f Ns | %.1f m/s',
        tostring(damage.lastPart),damage.lastImpulse or 0,damage.lastSpeed or 0))
    end
  end
  section('Individual structural parts:')
  for _,part in ipairs(v.parts or {}) do
    if (part.detachable or part.detached) and match('Detach Restore '..part.name,'individual structural parts') then
      local label=(part.detached and 'Restore: ' or 'Detach: ')..part.name..'##aircraftPart_'..part.name
      if im.Button(label) then
        local ok,reason
        if part.detached then ok,reason=envTraffic.saAircraftRestorePart(part.name)
        else ok,reason=envTraffic.saAircraftDismantlePart(part.name) end
        aircraftFragmentError=not ok and tostring(reason) or nil
      end
      im.TextUnformatted(string.format('%d COL spheres | %d COL faces | %d generated',part.spheres or 0,part.colFaces or 0,part.generated or 0))
      im.TextUnformatted(string.format('Registry: %s (%s)',tostring(part.registryRole or 'unknown'),tostring(part.registrySource or 'fallback')))
    end
  end
  if v.debris and v.debris.active and match('Active debris','detached parts') then
    im.TextUnformatted(string.format('Active debris: %d parts | %.1f seconds (persistent until restored)',v.debris.count or 0,v.debris.elapsed or 0))
  end
  section('Damage tuning (planes and helicopters)')
  do
    local tuning=envTraffic.saAircraftDamageTuning() or {}
    local function toggle(key,title)
      if not match(title,'aircraft damage tuning '..key) then return end
      local checked=tuning[key]==true
      if im.Button((checked and '[X] ' or '[ ] ')..title..'##damage_'..key) then
        envTraffic.saAircraftDamageSet(key,not checked)
      end
    end
    local function slide(key,title,lo,hi,fmt)
      if not match(title,'aircraft damage tuning '..key) then return end
      local ptr=im.FloatPtr(tonumber(tuning[key]) or lo)
      if im.SliderFloat(title..'##damage_'..key,ptr,lo,hi,fmt or '%.2f') then
        envTraffic.saAircraftDamageSet(key,ptr[0])
      end
    end
    toggle('impactEnabled','Automatic collision detachment')
    toggle('gearEnabled','Hard-landing landing-gear breakage')
    toggle('cascadeEnabled','Cascade connected structural parts')
    slide('impactSpeed','Impact minimum speed (m/s)',1,45,'%.1f')
    slide('impactImpulse','Impact minimum impulse (Ns)',100,6000,'%.0f')
    slide('impactMassFactor','Mass-relative impulse factor',0,1,'%.2f')
    slide('impactRadius','Impact-to-part range (m)',.25,10,'%.2f')
    slide('impactCooldown','Impact cooldown (seconds)',0,2,'%.2f')
    slide('gearBreakSpeed','Wheel gear break speed (m/s)',2,35,'%.1f')
    slide('skidBreakSpeed','Rigid rail/skid break speed (m/s)',2,35,'%.1f')
    slide('asymmetryBuildSeconds','Wing lift imbalance buildup (seconds)',.1,6,'%.2f')
    slide('asymmetryTorque','Wing imbalance torque strength',0,8,'%.2f')
    slide('tailPitchBuildSeconds','Tail-loss pitch buildup (seconds)',.1,6,'%.2f')
    slide('tailPitchImbalanceStrength','Tail-loss nose-down imbalance',0,8,'%.2f')
    slide('tailPitchStabilityRemaining','Pitch stability remaining without tail',0,1,'%.2f')
    slide('aileronSingleAuthority','One aileron remaining roll authority',0,1,'%.2f')
    slide('rudderRollCoupling','Rudder-to-roll coupling without ailerons',0,1.5,'%.2f')
    if match('Reset all aircraft damage tuning') and im.Button('Reset all aircraft damage tuning##v617') then envTraffic.saAircraftDamageReset() end
  end
  section('Detached-part collision spheres (preview only)')
  if match('Preview generated part spheres','aircraft overlay') and im.Button(v.showGenerated and '[X] Preview generated part spheres' or '[ ] Preview generated part spheres') then
    envTraffic.saAircraftComponentsSetGenerated(not v.showGenerated)
  end
  local spacing=im.FloatPtr(v.generationSpacing or .42)
  if match('Default part sphere spacing (m)') and im.SliderFloat('Default part sphere spacing (m)##aircraftGen',spacing,.15,2.5,'%.2f') then
    envTraffic.saAircraftComponentsSetSpacing(spacing[0])
  end
  local pad=im.FloatPtr(v.generationRadius or .10)
  if match('Sphere radius allowance (m)') and im.SliderFloat('Sphere radius allowance (m)##aircraftGen',pad,.04,.6,'%.2f') then
    envTraffic.saAircraftComponentsSetRadius(pad[0])
  end
  local maxRadius=im.FloatPtr(v.generationMaxRadius or 1.25)
  if match('Maximum sphere radius (m)') and im.SliderFloat('Maximum sphere radius (m)##aircraftGen',maxRadius,.25,5,'%.2f') then
    envTraffic.saAircraftComponentsSetMaxRadius(maxRadius[0])
  end
  local cap=im.IntPtr(v.generationLimit or 1500)
  if match('Total sphere budget') and im.SliderInt('Total sphere budget##aircraftGen',cap,32,5000) then
    envTraffic.saAircraftComponentsSetLimit(cap[0])
  end
  local previewCap=im.IntPtr(v.generationPreviewLimit or 12000)
  if match('Maximum preview draw spheres') and im.SliderInt('Maximum preview draw spheres##aircraftGen',previewCap,250,25000) then
    envTraffic.saAircraftComponentsSetPreviewLimit(previewCap[0])
  end
  if v.showGenerated and match('Generated sphere statistics','rotor disc candidate samples pitch') then
    im.TextUnformatted(string.format('Physics silhouette: %d spheres | rotor disc: %d spheres | %d candidate samples | per-part target spacing %.3f m',
      v.generatedCount or 0,v.generatedRotorCount or 0,v.generatedSamples or 0,v.generatedPitch or 0))
    if v.generatedError then im.TextWrapped(tostring(v.generatedError)) end
  end
  section('Individual structural part spacing / priority')
  for _,part in ipairs(v.parts or {}) do
    if part.eligible and match(part.name..' spacing priority','individual structural part sphere') then
      local value=im.FloatPtr(part.spacing or v.generationSpacing or .42)
      if im.SliderFloat(tostring(part.name)..'##aircraftPartSpacing',value,.15,2.5,'%.2f m') then
        envTraffic.saAircraftComponentsSetPartSpacing(part.name,value[0])
      end
      if v.showGenerated then
        im.SameLine(); im.TextUnformatted(string.format('%d spheres',part.generated or 0))
      end
    end
  end
  if match('Aircraft component statistics','Rockstar COL spheres ambiguous distinct DAE components') then
    im.TextUnformatted(string.format('Rockstar COL spheres: %d | ambiguous: %d | components: %d',v.sphereCount or 0,v.ambiguousCount or 0,v.count or 0))
  end
  if v.error then im.TextWrapped(v.error) end
  for _,part in ipairs(v.parts or {}) do
    if match(part.name..' geometry counts','triangles spheres component statistics') then
      im.TextUnformatted(string.format('%s (%d triangles, %d spheres)',part.name,part.triangles or 0,part.spheres or 0))
    end
  end
end

return M
