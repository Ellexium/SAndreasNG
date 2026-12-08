-- V148 brake-lamp intent for procedural fleet cars.
-- The contact/driver brake command is authoritative. Prediction is allowed
-- only for a material upcoming slowdown, not merely for a nearby vehicle.
-- A short hold eliminates light chatter across asynchronous VLUA pose packets.
local M={}
local min,max=math.min,math.max
function M.evaluate(car,leadMs,dt)
  if not car then return false,false end
  local a=car.ai
  local commanded=(a and a.braking==true) or false
  local predicted=false
  if a then
    local v=0
    v=max(0,(tonumber(car.externalSpeedKmh) or 0)/3.6)
    local limit=tonumber(a.lastAllowedSpeed) or v
    local lead=min(.25,max(0,tonumber(leadMs) or 0)*.001)
    -- Proximity alone is not a stop signal.
    predicted=not a.coastingForLead and (a.lastProximity or 1)<.80 and v>1.25
      and (v-limit)>max(0.42,0.80-lead*1.2)
  end
  local active=commanded or predicted
  -- Sim-time/surface-frame duration; no os.clock dependency or new IPC.
  local hold=car._brakeLampHoldSeconds or 0
  if active then
    hold=0.34
  else
    hold=max(0,hold-min(0.15,max(0,tonumber(dt) or 0.04)))
  end
  car._brakeLampHoldSeconds=hold
  return active or hold>0, predicted and not commanded
end
return M
