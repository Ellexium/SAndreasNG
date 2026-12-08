-- Per-record fuel arithmetic. Vehicle registries own lifecycle and propulsion shutdown.
local M={}
local config=require('envTraffic/config/healthSettings')
local max,min=math.max,math.min
local fuelClasses={car='Car',helicopter='Helicopter',plane='Plane',boat='Boat',hovercraft='Hovercraft'}
local function profile(record)
  if record.isTank then return 'Tank' end
  return fuelClasses[record.kind] or 'Car'
end
function M.init(record)
  local s=config.get()
  local k=profile(record)
  record.fuelCapacity=s['fuel'..k..'Capacity']
  record.fuelRemaining=record.fuelCapacity*s.fuelStartingPercent/100
  record.fuelEmpty=record.fuelRemaining<=0
  record.fuelWasDisabled=false
  record.fuelShutdownApplied=false
end
function M.update(record,dt,load,operational)
  local s=config.get()
  if s.fuelEnabled<0.5 then return end
  if record.fuelEmpty then
    if not record.fuelShutdownApplied then
      record.fuelShutdownApplied=true
      return true
    end
    return
  end
  if not operational or dt<=0 then return end
  local k=profile(record)
  local idle=s['fuel'..k..'Idle']
  local peak=s['fuel'..k..'Max']
  local demand=max(0,min(1,load))
  local rate=idle+(peak-idle)*demand^1.4
  record.fuelRemaining=max(0,record.fuelRemaining-rate*dt/3600)
  if record.fuelRemaining==0 then
    record.fuelEmpty=true
    record.fuelShutdownApplied=true
    return true
  end
end
function M.refuel(record)
  record.fuelRemaining=record.fuelCapacity
  local wasEmpty=record.fuelEmpty
  record.fuelEmpty=false
  record.fuelShutdownApplied=false
  return wasEmpty
end
function M.fraction(record)
  return record.fuelCapacity>0 and record.fuelRemaining/record.fuelCapacity or 0
end
return M
