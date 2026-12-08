-- Atlas V049: mass-biased measured-motion credit. The calling Atlas code
-- applies (1-credit) to the original contact impulse, not to a rearward
-- structural compensator. Returned effectivePush is diagnostic only.
-- Pure calculation, with no allocation and no BeamNG-specific dependencies.
local M={}
local min,max=math.min,math.max
function M.compute(t,trafficMass,awayGain)
  local push=t.pushScale or 1
  local strength=t.heavyCarryStrength or 0
  local mass=tonumber(trafficMass)
  local gain=tonumber(awayGain)
  if strength<=0 or not mass or not gain or mass~=mass or gain~=gain or
     mass==math.huge or gain==math.huge or mass==-math.huge or gain==-math.huge or
     gain<=0 then return push,0 end
  local start=t.heavyCarryStartKg or 2200
  local full=max(start+1,t.heavyCarryFullKg or 8500)
  if mass<=start then return push,0 end
  -- Smoothstep gives a quiet transition for ordinary passenger cars.
  local x=max(0,min(1,(mass-start)/(full-start)))
  local massWeight=x*x*(3-2*x)
  local movement=max(0,min(1,gain/max(0.1,t.heavyCarrySpeedMS or 1)))
  local credit=max(0,min(1,strength*massWeight*movement))
  return push*(1-credit),credit
end
-- Directional contact traction is based on the worker's REAL friction impulse
-- and the target vehicle's velocity at the impact point. It cannot generate a
-- new force by itself. A stationary vehicle or opposite-directed slip gets no
-- additional yaw/retention; lighter traffic follows the existing solver path.
function M.directionalWeight(t,trafficMass,tx,ty,tz,vx,vy,vz)
  local strength=t.heavyDirectionalStrength or 0
  local mass=tonumber(trafficMass)
  if strength<=0 or not mass or mass~=mass or mass==math.huge or mass==-math.huge then return 0 end
  local start=t.heavyCarryStartKg or 2200
  local full=max(start+1,t.heavyCarryFullKg or 8500)
  if mass<=start then return 0 end
  local x=max(0,min(1,(mass-start)/(full-start)))
  local massWeight=x*x*(3-2*x)
  tx,ty,tz=tonumber(tx) or 0,tonumber(ty) or 0,tonumber(tz) or 0
  vx,vy,vz=tonumber(vx) or 0,tonumber(vy) or 0,tonumber(vz) or 0
  if tx~=tx or ty~=ty or tz~=tz or vx~=vx or vy~=vy or vz~=vz then return 0 end
  local tangent=math.sqrt(tx*tx+ty*ty+tz*tz)
  local speed=math.sqrt(vx*vx+vy*vy+vz*vz)
  if tangent<1e-6 or speed<1e-6 or tangent==math.huge or speed==math.huge then return 0 end
  -- The heavy target must actually move WITH the tangential traction it
  -- imposes on the native car. Reverse truck direction -> reverse yaw.
  local alignment=(tx*vx+ty*vy+tz*vz)/(tangent*speed)
  if alignment<=0 then return 0 end
  local movement=max(0,min(1,speed/max(.1,t.heavyDirectionalSpeedMS or 1)))
  return max(0,min(1,strength*massWeight*movement*min(1,alignment)))
end
return M
