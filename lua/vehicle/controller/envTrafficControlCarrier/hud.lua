-- Native GELua telemetry owned by the selected control-carrier vehicle.
-- Publish telemetry without replacing native electrics control states.
local M={}
local throttle,brake,steering,driverParking=0,0,0,0
local air,wheel,lights,left,right,lit,rpm,gear,maxGears,foglights=0,0,0,0,0,0,0,0,0,0
local coolant,fuelFraction,ignitionEnabled=81,1,false
local gearLabel='N'
local active=false
-- The carrier main controller owns the native stream record.
local MAX_RPM=5300
local main
local function fillElectrics()
  local e=electrics.values
  e.airspeed=air
  -- Native speedometer variants can use wheelspeed as their primary source.
  -- Rotorcraft have no driven wheels, so provide airspeed as the gauge fallback.
  e.wheelspeed=(wheel==0 and maxGears==0) and air or wheel
  -- These are instrument outputs, not native driver requests. The input
  -- state observer does not read them, so they track each selected car.
  e.signal_L=left~=0 and lit~=0 and 1 or 0
  e.signal_R=right~=0 and lit~=0 and 1 or 0
  e.left_signal=left~=0 and 1 or 0
  e.right_signal=right~=0 and 1 or 0
  e.hazard=left~=0 and right~=0 and 1 or 0
  e.turnsignal=left~=0 and right==0 and -1 or right~=0 and left==0 and 1 or 0
  -- Leave BeamNG's own headlights/lowbeam/lowhighbeam fields to electrics.
  -- They reflect the target adopted via electrics.setLightsState(), rather
  -- than fighting its native command and update logic every HUD frame.
  e.envTrafficHeadlights=lights
  e.foglights=foglights
  -- Basic electrics used by BeamNG's Vue tachometer and compatible gauges.
  e.watertemp=coolant
  e.oiltemp=coolant
  e.rpm=rpm
  e.rpmTacho=rpm
  e.idlerpm=750
  e.maxrpm=MAX_RPM
  e.gearIndex=gear
  e.reverse=gear<0 and 1 or 0
  e.gear=gearLabel
  e.fuel=fuelFraction
  e.lowfuel=fuelFraction<0.1
  e.checkengine=false
  e.ignition=ignitionEnabled
  e.running=e.ignition
end
local function applyDriverInputs()
  local e=electrics.values
  e.parkingbrake=driverParking
  e.parkingbrake_input=driverParking
  e.parkingbrakelight=driverParking
  e.brake=brake
  e.brake_input=brake
  e.brakelights=brake
  e.steering_input=steering
  main.engineInfo[19]=throttle
  main.throttle=throttle
  main.brake=brake
  main.steering=steering
end
local function publish()
  fillElectrics()
  -- Mutate the native engineInfo record rather than swapping its table
  -- every telemetry update. The standard engineInfo stream owns this record.
  local info=main.engineInfo
  -- JS engineInfo[1] maps to Lua slot 2.
  info[2]=MAX_RPM
  info[4]=rpm
  info[5]=rpm
  info[6]=gear
  info[7]=maxGears
  -- JS engineInfo[11]/[12] map to Lua slots 12/13.
  info[11]=air
  info[12]=fuelFraction
  info[13]=1
  info[14]='manual'
  info[17]=gear
  info[18]=ignitionEnabled and 1 or 0
  applyDriverInputs()
end
function M.clear(isActive)
  active=isActive
  throttle,brake,steering,driverParking=0,0,0,0
  air,wheel,lights,left,right,lit,rpm,gear,maxGears,foglights=0,0,0,0,0,0,0,0,0,0
  coolant,fuelFraction,ignitionEnabled=81,1,isActive
  gearLabel='N'
  publish()
end
function M.init(owner)
  main=owner
  M.clear(false)
end
function M.set(airspeed,wheelspeed,headlight,L,R,flash,engineRPM,gearIndex,forwardGears,temp,fuel,ignition,fog)
  if gear~=gearIndex then
    gearLabel=gearIndex<0 and 'R' or gearIndex==0 and 'N' or tostring(gearIndex)
  end
  air,wheel,lights,left,right,lit=airspeed,wheelspeed,headlight,L,R,flash
  rpm,gear,maxGears,coolant,fuelFraction,ignitionEnabled,foglights=engineRPM,gearIndex,forwardGears,temp,fuel,ignition~=0,fog
  publish()
end
function M.setDriverInputs(gas,pedalBrake,wheelSteering,handbrake)
  throttle,brake,steering,driverParking=gas,pedalBrake,wheelSteering,handbrake
  applyDriverInputs()
end
-- envTrafficCarrierTelemetry.updateGFX runs after native electrics, before UI streams.
function M.apply()
  if active then publish() end
end
return M
