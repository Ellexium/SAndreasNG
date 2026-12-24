-- Mass-biased credit applied to the original contact impulse.
local M={}
local min,max=math.min,math.max
function M.compute(t,mass,gain)
  local push=t.pushScale
  local strength=t.heavyCarryStrength
  if strength<=0 or not mass or not gain or mass~=mass or gain~=gain or
     mass==math.huge or gain==math.huge or mass==-math.huge or gain==-math.huge or
     gain<=0 then return push,0 end
  local start=t.heavyCarryStartKg
  local full=max(start+1,t.heavyCarryFullKg)
  if mass<=start then return push,0 end
  -- Smoothstep gives a quiet transition for ordinary passenger cars.
  local x=max(0,min(1,(mass-start)/(full-start)))
  local massWeight=x*x*(3-2*x)
  local movement=max(0,min(1,gain/t.heavyCarrySpeedMS))
  local credit=max(0,min(1,strength*massWeight*movement))
  return push*(1-credit),credit
end
return M
