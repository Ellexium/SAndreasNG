-- GTA SA CPlane landing-gear animation profiles reconstructed from original
-- PreRender's model-id jump table (0x6CAAF8) and frame transforms (0x6C9D7E).
-- Deployment input policy is EnvTraffic-owned; GTA pad structures are not used.
local M={}
local rad=math.pi/180
local profiles={
  rustler={id=476,parts={gear_l={axis=1,angle=-85*rad},gear_r={axis=1,angle=85*rad}}},
  -- GTA targets remain the defaults; the generated per-aircraft data table
  -- overrides misc_a endpoints and hinge positions after offline mesh fitting.
  shamal={id=519,parts={gear_l={axis=1,angle=-85*rad},gear_r={axis=1,angle=85*rad},
    misc_a={axis=0,angle=130*rad,gtaAngle=130*rad}}},
  at400={id=577,parts={gear_l={axis=1,angle=-85*rad},gear_r={axis=1,angle=85*rad},
    misc_a={axis=0,angle=130*rad,gtaAngle=130*rad}}},
  hydra={id=520,parts={gear_l={axis=0,angle=-90*rad},gear_r={axis=0,angle=-90*rad},
    misc_a={axis=0,angle=-80*rad,gtaAngle=-80*rad},
    misc_b={axis=0,angle=130*rad}}},
  nevada={id=553,parts={gear_l={axis=0,angle=75*rad},gear_r={axis=0,angle=75*rad}}},
  androm={id=592,parts={gear_l={axis=0,angle=130*rad},gear_r={axis=0,angle=130*rad},misc_a={axis=0,angle=-130*rad}}},
}
-- A single generic override path. Offline fitting supplies per-model data;
-- runtime rendering never performs triangle tests or an expensive search.
local noseFits=require('envTraffic/physics/aircraftNoseFit')
for model,components in pairs(noseFits) do
  local profile=profiles[model]
  if profile and type(components)=='table' then
    for name,fit in pairs(components) do
      local spec=profile.parts[name]
      if spec and type(fit.angleDegrees)=='number' and type(fit.pivot)=='table' then
        spec.angle=fit.angleDegrees*rad
        spec.pivot=fit.pivot
      end
    end
  end
end
local function clamp(x,lo,hi) return math.max(lo,math.min(hi,x)) end
function M.profile(model) return profiles[tostring(model or ''):lower()] end
function M.create(model)
  local profile=M.profile(model)
  return {profile=profile,model=tostring(model or ''),retractable=profile~=nil,
    signed=0,position=0,desiredUp=false,contactsEnabled=true,
    mode='automatic',phase='down',groundTime=0,airTime=0,
    decisionClock=0,aboveGround=nil}
end
function M.setAutomatic(g,on)
  if not g then return false end
  g.mode=(on==false) and 'manual' or 'automatic'
  return true
end
function M.request(g,down)
  if not g or not g.retractable then return false end
  g.desiredUp=not (down==true)
  g.contactsEnabled=(not g.desiredUp and g.signed==0)
  return true
end
function M.reset(g)
  if not g then return end
  g.signed=0;g.position=0;g.desiredUp=false;g.contactsEnabled=true
  g.groundTime=0;g.airTime=0;g.decisionClock=0;g.aboveGround=nil
  g.phase='down'
end
-- GTA's raw CTimer timestep is normalized to 50 Hz units. In the 30 Hz
-- GELua solver, delta(gear) = 0.02 * (50*dt), a one-second full travel.
function M.step(g,dt)
  if not g or not g.retractable then return end
  local v=g.signed
  local delta=0.02*50*clamp(tonumber(dt) or 0,0,0.2)
  if g.desiredUp then
    if v<0 then v=-v end
    v=math.min(1,v+delta)
    if v>=1-1e-6 then v=1 end
  else
    if v>0 then v=-v end
    v=math.min(0,v+delta)
    if v>=-1e-6 then v=0 end
  end
  g.signed=v
  g.position=math.abs(v)
  if v==0 and not g.desiredUp then g.phase='down'
  elseif v>=1 and g.desiredUp then g.phase='up'
  elseif g.desiredUp then g.phase='raising'
  else g.phase='lowering' end
  -- Original CPlane uses status=2 during retraction and restores status=0
  -- at the down endpoint. Shared BeamNG tire contacts follow that policy.
  g.contactsEnabled=g.phase=='down'
end
-- EnvTraffic automatic policy: taxi and launch gear-down; retract only after
-- definite airborne clearance, deploy on descent/near-ground approach.
-- AGL is measured by the existing terrain oracle in manualAirplane.
function M.autoStep(g,state,agl,dt)
  if not g or not g.retractable or g.mode~='automatic' then return end
  dt=clamp(tonumber(dt) or 0,0,0.2)
  local grounded=state.grounded==true
  if grounded then g.groundTime=g.groundTime+dt;g.airTime=0
  else g.airTime=g.airTime+dt;g.groundTime=0 end
  if type(agl)=='number' then g.aboveGround=agl end
  local height=g.aboveGround
  if grounded then
    M.request(g,true)
  elseif height then
    if height>=12 and g.airTime>=0.45 and state.vel.z>0.75 then
      M.request(g,false)
    elseif height<=35 and state.vel.z<-.7 then
      M.request(g,true)
    elseif height<=7 then
      M.request(g,true)
    end
  end
end
function M.snapshot(g)
  if not g then return nil end
  return {retractable=g.retractable,phase=g.phase,mode=g.mode,
    signed=g.signed,position=g.position,desiredUp=g.desiredUp,
    contactsEnabled=g.contactsEnabled,aboveGround=g.aboveGround}
end
return M
