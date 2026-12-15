-- V523: pitch-weighted amphibious plane resistance uses one continuous immersion response.
-- V522: steep amphibious plane entries lose pontoon rebound; water entry retains directional momentum.
-- V521: amphibious plane buoyancy responds to water-entry severity.
-- V520: deep amphibious immersion flooding and non-amphibious rotor water capture.
-- V519: recoverable inverted-water flooding and stronger helicopter water coupling.
-- V518: shared aircraft buoyancy, with recoverable engine flooding for ordinary aircraft.
-- V516: baseline aircraft buoyancy experiment. A single shared contact response
-- for all COL-equipped aircraft; no vehicle-ID flotation exceptions.
-- This uses the boat solver's submerged-sphere volume fraction and handling
-- percentSubmerged, NOT the passenger-car solver's progressive flooding.
local M={}
local terra=require('envTraffic/bridge/terraEnvironment')
local tuning=require('envTraffic/config/aircraftWaterTuning')
local damageTuning=require('envTraffic/config/aircraftDamageTuning')
local min,max,abs,sqrt,exp=math.min,math.max,math.abs,math.sqrt,math.exp
local function clamp(x,a,b) return max(a,min(b,x)) end
local function surfaceAt(x,y,z)
  return terra.waterWaveSurfaceAt(x,y,z)
end
local function dry(s,dt)
  s.waterImmersion=0;s.waterWetSamples=0
  s.waterDeepTrapped=false
  s.waterEntrySeverity=0
  s.waterEntryPitchSeverity=0
  s.waterEntryAge=0
  s.waterPreviousImmersion=0
  -- A genuinely dry aircraft has drained. Do not carry flood damage into
  -- the next water landing after a successful escape.
  s.waterFloodSeconds=0
  s.waterFloodFraction=0
  -- A hysteretic restart. No permanent capsize-style latching.
  s.waterInverted=false
  s.waterDisabled=false
end
-- Repair clears flooding without changing the vehicle pose or velocity.
function M.repair(s) dry(s,0) end
function M.apply(s,dt,kind)
  local pct=s.waterLandingSupportLost and 99
    or clamp(tonumber(s.baseHandling and s.baseHandling.percentSubmerged) or 100,1,1000)
  local amphibious=pct<50
  -- Authored wheel dummy flotation is available only on wheel-less helicopters.
  local shape=(kind=='heli' and amphibious and s.waterFloatShape) or s.waterShape
  local spheres=shape and shape.spheres
  if not spheres or #spheres==0 then dry(s,dt);return end
  local p,r,f,u=s.pos,s.right,s.forward,s.up
  local displaced,capacity=0,0
  local cx,cy,cz=0,0,0
  local wet=0
  for i=1,#spheres do
    local sp=spheres[i]
    local radius=sp[4]
    if radius and radius>.025 then
      local x=p.x+r.x*sp[1]+f.x*sp[2]+u.x*sp[3]
      local y=p.y+r.y*sp[1]+f.y*sp[2]+u.y*sp[3]
      local z=p.z+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]
      local volume=radius*radius*radius
      capacity=capacity+volume
      -- Probe below each sphere because Terra returns submerged evidence only.
      local surface=surfaceAt(x,y,z-radius-.02)
      if surface then
        local h=clamp(surface-(z-radius),0,2*radius)
        local fraction=h*h*(3*radius-h)/(4*radius*radius*radius)
        if fraction>0 then
          local weight=volume*fraction
          displaced=displaced+weight
          -- Approximate submerged spherical-cap centroid.
          local centerZ=z-radius+h*.5
          cx=cx+x*weight;cy=cy+y*weight;cz=cz+centerZ*weight
          wet=wet+1
        end
      end
    end
  end
  local immersed=capacity>0 and clamp(displaced/capacity,0,1) or 0
  s.waterImmersion=immersed
  s.waterWetSamples=wet
  -- Use first-contact downward velocity BEFORE hydrodynamic damping. Forward
  -- skimming alone is not a destructive water impact.
  local previous=s.waterPreviousImmersion or 0
  local down=max(0,-s.vel.z)
  if previous<=.015 and immersed>.025 and down>=damageTuning.get().impactSpeed then
    local mass=s.mass or 1000
    local impulse=mass*down*.35
    local damage=damageTuning.get()
    if impulse>=max(damage.impactImpulse,mass*damage.impactMassFactor) then
      local old=s.pendingStructuralImpact
      if not old or (old.impulse or 0)<impulse then
        s.pendingStructuralImpact={point={x=cx/displaced,y=cy/displaced,z=cz/displaced},
          impulse=impulse,speed=down,mass=mass,source='water_impact'}
      end
    end
  end
  if immersed<=0 then dry(s,dt);return end
  -- Only the initial contact phase receives reduced horizontal braking.
  -- A sustained underwater state returns to full resistance.
  local prevImmersion=previous
  if prevImmersion<=.015 then s.waterEntryAge=0
  else s.waterEntryAge=min(10,(s.waterEntryAge or 0)+dt) end
  -- Record entry severity before water damping changes velocity. Downward speed
  -- and rapid growth of submerged volume indicate a hard impact; high forward
  -- speed by itself must not punish a gentle skimming touchdown.
  if amphibious and kind=='plane' then
    local penetrationRate=max(0,(immersed-previous)/max(dt,0.001))
    local downward=max(0,-s.vel.z)
    local descentSeverity=clamp((downward-0.8)/5.2,0,1)
    local penetrationSeverity=clamp((penetrationRate-0.8)/3.6,0,1)
    local entrySeverity=max(descentSeverity,penetrationSeverity)
    -- Pontoons lose their effective horizontal displacement footprint when
    -- the fuselage is steeply pitched, especially nose-first. Record entry
    -- attitude so it cannot regain a full rebound by pitching mid-impact.
    local noseDown=max(0,-s.forward.z)
    local steepness=clamp((abs(s.forward.z)-0.57)/0.35,0,1)
    local attitude=steepness*(noseDown>0 and 1 or .8)
    s.waterEntryPitchSeverity=max(attitude,max(0,(s.waterEntryPitchSeverity or 0)-dt*.48))
    -- Keep the severity of an initial hard impact through its rebound. Let it
    -- fall off over time so a soft landing can settle without becoming trapped
    -- with high rebound suppression indefinitely.
    s.waterEntrySeverity=max(entrySeverity,max(0,(s.waterEntrySeverity or 0)-dt*0.75))
    end
  -- Handling-derived classification only, no model-name whitelist.
  s.waterAmphibious=amphibious
  -- Sustained, deep immersion is dangerous even for nominally amphibious
  -- aircraft. Use separate engage/release thresholds to avoid chattering at
  -- the waterline; never latch the state after emerging.
  if amphibious then
    if s.waterDeepTrapped then
      if immersed<.30 then s.waterDeepTrapped=false end
    elseif immersed>.45 then
      s.waterDeepTrapped=true
    end
  else
    s.waterDeepTrapped=false
  end
  local deepTrapped=s.waterDeepTrapped==true
  -- Inverted flotation is intentionally separate from ordinary aircraft flooding.
  -- Hysteresis prevents rapid on/off switching when waves rock the hull.
  if s.waterInverted then
    if s.up.z>0.25 then s.waterInverted=false end
  elseif s.up.z< -0.25 and immersed>.12 then
    s.waterInverted=true
  end
  local inverted=s.waterInverted==true
  local seconds=s.waterFloodSeconds or 0
  if inverted then
    seconds=min(30,seconds+dt*1.35)
  elseif deepTrapped then
    -- A brief deep dive can still be escaped; prolonged immersion floods it.
    seconds=min(30,seconds+dt*1.45)
  elseif not amphibious and immersed>=.35 then
    seconds=min(30,seconds+dt)
  elseif amphibious and not inverted and immersed<.30 then
    -- The aircraft has resurfaced onto its pontoons. Drain the accumulated
    -- deep-entry penalty quickly so later gentle landings float normally.
    seconds=max(0,seconds-dt*8)
  elseif immersed<=.15 then
    seconds=max(0,seconds-dt*1.4)
  elseif amphibious then
    seconds=max(0,seconds-dt*1.1)
  end
  s.waterFloodSeconds=seconds
  local floodStart=inverted and .6 or (deepTrapped and .45 or 2.5)
  local floodDuration=inverted and 5 or (deepTrapped and 4.2 or 4.5)
  s.waterFloodFraction=clamp((seconds-floodStart)/floodDuration,0,1)
  local cutoff=(kind=='plane') and .30 or .75
  local restart=(kind=='plane') and .18 or .60
  -- Deeply submerged amphibious aircraft lose propulsion until they reach
  -- reasonably shallow water again, just like inverted recovery.
  if amphibious then
    s.waterDisabled=inverted or deepTrapped
  elseif inverted then
    s.waterDisabled=true
  elseif s.waterDisabled then
    if immersed<=restart then s.waterDisabled=false end
  elseif immersed>=cutoff then
    s.waterDisabled=true
  end
  local buoyScale=(kind=='heli') and tuning.values().helicopterBuoyancyScale or 1
  local buoyCoeff=(100/pct)*buoyScale
  if not amphibious or s.waterFloodFraction>0 then
    -- Deep immersion eventually removes all buoyancy; it is not a permanent
    -- state, and recovery restores buoyancy once flooding drains away.
    local floodedCeiling=(inverted or (amphibious and deepTrapped)) and 0.0 or (amphibious and 0.10 or 0.55)
    buoyCoeff=buoyCoeff+(min(buoyCoeff,floodedCeiling)-buoyCoeff)*s.waterFloodFraction
  end
  local buoyAccel=min(9.81*3,9.81*immersed*buoyCoeff)
  if amphibious and kind=='plane' then
    -- A steep fuselage cannot use its pontoons as broad waterplane supports.
    -- Work at shallow contact too, before the deep-immersion trap engages.
    local pitchLoss=(s.waterEntryPitchSeverity or 0)
    local penetration=clamp((immersed-.08)/.28,0,1)
    buoyAccel=buoyAccel*(1-.88*pitchLoss*penetration)
  end
  if amphibious and deepTrapped then
    -- V520's strong rebound suppression remains for hard water entries.
    -- For amphibious planes, gentler touchdowns keep more of the original
    -- buoyancy; a rapid descent or rapid penetration restores V520 strength.
    -- Helicopters preserve their V520 response unchanged.
    local suppression=.90
    if kind=='plane' then
      suppression=.12+.78*(s.waterEntrySeverity or 0)
    end
    buoyAccel=buoyAccel*(1-suppression*clamp((immersed-.45)/.35,0,1))
  end
  if not amphibious then
    -- Ordinary aircraft are not designed to be buoyant boats. The initial
    -- water contact should never augment rotor lift enough to hover there.
    buoyAccel=min(buoyAccel,9.81*.78*(1-s.waterFloodFraction))
  end
  local vx,vy,vz=s.vel.x,s.vel.y,s.vel.z
  local speed=sqrt(vx*vx+vy*vy)
  -- Drag and heave damping are contact-dependent, not an artificial waterline lock.
  local flooded=not amphibious
  -- Water pulls back on the whole helicopter, not just the vertical axis.
  -- A fully inverted aircraft is heavily braked and no longer bounces.
  local hDrag
  local vDrag
  local aDrag
  if amphibious and kind=='plane' and not inverted then
    -- V523: One continuous hydrodynamic resistance path for level landings,
    -- nose dives and sustained deep submersion. V522 changed pontoon lift with
    -- pitch, but the deepTrapped branch below still jumped immediately from
    -- light skimming drag to heavy sinking drag at 45% immersion. Interpolate
    -- the force coefficients instead, using the same contact geometry and the
    -- existing entry-momentum envelope below. A pitched plane builds drag
    -- sooner as its hull punches into the water; a level Skimmer can skim.
    local pitch=clamp(s.waterEntryPitchSeverity or 0,0,1)
    local penetration=clamp((immersed-.08)/.72,0,1)
    local deepResistance=clamp((immersed-.30)/.55,0,1)
    local pitchedResistance=pitch*penetration
    local resistance=clamp(max(deepResistance,pitchedResistance),0,1)
    local skimH=.25+min(speed*.035,1.4)
    local waterTuning=tuning.values()
    if speed<waterTuning.seaplanePlaningSpeedMps then
      local t=speed/waterTuning.seaplanePlaningSpeedMps
      skimH=skimH+waterTuning.seaplaneLowSpeedDrag*(1-t*t*(3-2*t))
    end
    local skimV=1+min(abs(vz)*.16,2)
    local submergedH=19+min(speed*.65,14)
    local submergedV=15+min(abs(vz)*1.2,10)
    hDrag=skimH+(submergedH-skimH)*resistance
    vDrag=skimV+(submergedV-skimV)*resistance
    aDrag=.9+(19-.9)*resistance
  elseif inverted then
    hDrag=22+min(speed*.8,15);vDrag=24+min(abs(vz)*1.8,12);aDrag=26
  elseif deepTrapped then
    -- Apply real translational/angular water drag while submerged. Do not
    -- teleport or clamp the aircraft to the water surface.
    hDrag=19+min(speed*.65,14)
    vDrag=15+min(abs(vz)*1.2,10)
    aDrag=19
  elseif kind=='heli' then
    hDrag=(flooded and 11 or 6.5)+min(speed*.45,9)
    vDrag=(flooded and 11 or 7.5)+min(abs(vz)*.9,9)
    aDrag=flooded and 13 or 8
  elseif flooded then
    hDrag=4.5+min(speed*.12,3);vDrag=6.5+min(abs(vz)*.5,5);aDrag=6
  else
    hDrag=.25+min(speed*.035,1.4);vDrag=1+min(abs(vz)*.16,2);aDrag=.9
  end
  -- Glancing water entry displaces water in the travel direction instead of
  -- cancelling horizontal momentum on the first submerged simulation tick.
  -- This is a finite entry transient, not an underwater thrust/force boost.
  local entryAge=s.waterEntryAge or 0
  local horizontalShare=speed/(speed+abs(vz)+.1)
  local entryEnvelope=clamp(1-entryAge/.75,0,1)*horizontalShare
  local entryRetention=.20+.80*(1-entryEnvelope)
  local horizontal=exp(-dt*immersed*hDrag*entryRetention)
  local vertical=exp(-dt*immersed*vDrag)
  s.vel.x=vx*horizontal
  s.vel.y=vy*horizontal
  s.vel.z=vz*vertical+buoyAccel*dt
  s.pos.x=s.pos.x+(s.vel.x-vx)*dt
  s.pos.y=s.pos.y+(s.vel.y-vy)*dt
  s.pos.z=s.pos.z+(s.vel.z-vz)*dt
  -- Buoyant force is applied off-centre in the original rigid body axes.
  -- Use the original scalar turn mass; never borrow a boat steering/capsize path.
  local mass=s.mass or 1
  local com=s.centreOfMass or {x=0,y=0,z=0}
  local centerX=p.x+r.x*com.x+f.x*com.y+u.x*com.z
  local centerY=p.y+r.y*com.x+f.y*com.y+u.y*com.z
  local rx,ry=cx/displaced-centerX,cy/displaced-centerY
  local torqueScale=mass*buoyAccel/max(1,s.turnMass or mass)
  local wx=clamp(ry*torqueScale*dt,-.12,.12)
  local wy=clamp(-rx*torqueScale*dt,-.12,.12)
  local angularDamp=exp(-dt*immersed*aDrag)
  s.angVel.x=(s.angVel.x+wx)*angularDamp
  s.angVel.y=(s.angVel.y+wy)*angularDamp
  s.angVel.z=s.angVel.z*angularDamp
  s.waterPreviousImmersion=immersed
end
return M
