-- COL-driven water particles and water movement audio for GELua cars and aircraft.
-- Boats retain their independent, existing boatParticles and boat SFX ownership.
local M={}
local particles=require('envTraffic/presentation/boatParticles')
local sfx=require('envTraffic/audio/customVehicleSfx')
local owners={}
local sqrt=math.sqrt
local function key(kind,id) return 'water_'..kind..'_'..tostring(id) end
function M.suspend(kind,id)
  local k=key(kind,id)
  particles.suspend(k)
  sfx.releaseWaterMotion(k)
end
function M.release(kind,id)
  local k=key(kind,id)
  particles.release(k)
  sfx.releaseWaterMotion(k)
  owners[k]=nil
end
function M.prepare(kind,id,shape)
  M.release(kind,id)
  local k=key(kind,id)
  local ok,why=particles.prepareVehicle(k,shape,kind=='fragment')
  if ok then owners[k]=true end
  return ok,why
end
-- Clear any cached water owners when the mission ends, including owners
-- whose vehicle was removed by the engine without a normal destroy callback.
-- The native particle datablocks are released separately, after all owners.
function M.reset()
  for k in pairs(owners) do
    particles.release(k)
    sfx.releaseWaterMotion(k)
    owners[k]=nil
  end
end
function M.setShape(kind,id,shape)
  local k=key(kind,id)
  if not owners[k] then return false end
  return particles.setVehicleShape(k,shape)
end
function M.deactivate(kind,id,shape)
  local k=key(kind,id)
  if owners[k] then particles.deactivateVehicle(k,shape) end
end
function M.physics(kind,id,state,dt,cachedKey,knownSurface,hasKnownSurface)
  local k=cachedKey or key(kind,id)
  if not owners[k] then return end
  local velocity=state.vel or state.moveSpeed
  -- Fragment velocities arrive already relative to Terra's river current.
  -- A piece drifting with the water must not emit residual entry splashes.
  local quiet=kind=='fragment' and velocity and
    velocity.x*velocity.x+velocity.y*velocity.y<=1.15*1.15
  particles.physicsObserve(k,state,dt,knownSurface,hasKnownSurface,quiet)
  particles.observe(k,state,dt)
  if velocity and kind~='fragment' then
    local scale=state.vel and 1 or 30
    local speed=(quiet and 0 or sqrt(velocity.x*velocity.x+velocity.y*velocity.y+
      (kind=='fragment' and 0 or velocity.z*velocity.z)))*scale
    -- Sound tracks water motion; zero if all COL spheres are dry.
    local wetFraction=particles.vehicleWetFraction(k)
    sfx.waterMotionTick(k,state,speed,wetFraction,dt)
  end
end
function M.present(kind,id,pose,dt,cachedKey)
  local k=cachedKey or key(kind,id)
  if not owners[k] then return end
  particles.present(k,pose,dt)
  if kind~='fragment' then sfx.waterMotionPresentation(k,pose) end
end
return M
