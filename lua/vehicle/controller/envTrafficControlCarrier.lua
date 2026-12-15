-- Native player-input adapter; no simulated chassis or traffic jobs.
-- Sends changed native axes and observes BeamNG-owned electrics states.
-- GE remains authoritative over procedural vehicle physics and output state.
local M={}
M.type='main'
M.gearboxBehavior='arcade'
M.engineInfo={0,0,1000,1000,0,0,0,0,0,0,0,0,0,'manual',obj:getId(),0,0,1,0,0,0,0}
M.fireEngineTemperature=0
M.throttle=0
M.brake=0
M.clutchRatio=0
M.drivingAggression=0
M.shiftingAggression=0
-- Native drivetrain requests do not own the logical automatic transmission.
M.shiftUp=nop
M.shiftDown=nop
M.shiftToGearIndex=nop
M.setStarter=nop
M.setEngineIgnition=nop
M.sendTorqueData=nop
M.vehicleActivated=nop
function M.setGearboxMode(mode)
  if mode~='arcade' and mode~='realistic' then return end
  M.gearboxBehavior=mode
  electrics.values.gearboxMode=mode
end
function M.cycleGearboxModes()
  M.setGearboxMode(M.gearboxBehavior=='arcade' and 'realistic' or 'arcade')
end
function M.setFreeze(mode)
  electrics.values.freezeState=mode==1
end
M.defaultOrder=10000
local targetId=0
local targetKind='gelua'
local targetClass='car'
local epoch=0
local last={-1,-1,-2,-1}
local sequence=0
local driverSequence=0
local IDLE_EPS=0.004
local hud=require('controller/envTrafficControlCarrier/hud')
local nativeMirror=require('controller/envTrafficControlCarrier/nativeInputMirror')
local nativeState=require('controller/envTrafficControlCarrier/nativeState')
local actionSequence=0
local history=require('controller/envTrafficControlCarrier/recoveryHistory')
function M.activateRecovery(id,token,rows,seed,priorCarrier,priorEpoch)
  if token~=epoch or targetKind~='gelua' or id~=targetId then return false end
  if not history.activate(id,token,rows,seed,priorCarrier,priorEpoch) then return false end
  obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._vluaControlCarrierRecoveryAck(%d,%d,%d) end',obj:getID(),id,token))
  return true
end
M.forgetRecovery=history.forget
local homeSequence=0
local homeBaseline=false
local lastFrozen
local homeStamp={0,0,0,0,0,0,0,0,0}
-- The shared carrier borrows the logical owner's native Home metadata.
-- Existing save observation only publishes changes made by native Save Home.
function M.setHome(id,token,px,py,pz,fx,fy,fz,ux,uy,uz)
  if targetKind~='gelua' or targetId~=id or epoch~=token then return false end
  -- Native saveHome can alias a recorded point. Replace, never mutate it.
  local home={pos=vec3(px,py,pz),dirFront=vec3(fx,fy,fz),dirUp=vec3(ux,uy,uz)}
  recovery.homePoint=home
  local a=homeStamp
  local p,f,u=home.pos,home.dirFront,home.dirUp
  a[1],a[2],a[3]=p.x,p.y,p.z
  a[4],a[5],a[6]=f.x,f.y,f.z
  a[7],a[8],a[9]=u.x,u.y,u.z
  homeBaseline=true
  return true
end
local function observeNativeHome()
  local home=recovery and recovery.homePoint
  if not home then homeBaseline=false;return end
  local p,f,u=home.pos,home.dirFront,home.dirUp
  if not (p and f and u) then homeBaseline=false;return end
  local a=homeStamp
  if homeBaseline and
    a[1]==p.x and a[2]==p.y and a[3]==p.z and
    a[4]==f.x and a[5]==f.y and a[6]==f.z and
    a[7]==u.x and a[8]==u.y and a[9]==u.z then return end
  a[1],a[2],a[3]=p.x,p.y,p.z
  a[4],a[5],a[6]=f.x,f.y,f.z
  a[7],a[8],a[9]=u.x,u.y,u.z
  if homeBaseline then
    homeSequence=homeSequence+1
    obj:queueGameEngineLua(string.format(
      'if envTraffic then envTraffic._vluaControlCarrierHomeSaved(%d,%d,%d,%d) end',
      obj:getID(),targetId,epoch,homeSequence))
  else
    homeBaseline=true
  end
end
function M.init()
  history.select(nil)
  lastFrozen=nil
  targetId=0;targetKind='gelua';targetClass='car';epoch=0;sequence=0;driverSequence=0;actionSequence=0
  homeSequence=0;homeBaseline=false
  local mode=settings.getValue('defaultGearboxBehavior',nil,playerInfo.persona)
  M.setGearboxMode(mode=='realistic' and 'realistic' or 'arcade')
  M.setFreeze(controller.isFrozen and 1 or 0)
  hud.init(M)
  nativeMirror.release()
  nativeState.reset()
  for i=1,4 do last[i]=-2 end
  obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._vluaControlCarrierReady(%d) end',obj:getID()))
end
function M.reset()
  -- A native R/reset on the carrier represents a reset of the GELua target.
  -- Do not discard targetId/epoch: GELua still owns the selected body.
  history.reset()
  nativeMirror.release()
  nativeState.reset()
  homeBaseline=false
  lastFrozen=nil
  driverSequence=0
  for i=1,4 do last[i]=-2 end
end
function M.setTarget(id,token,kind,class,headlightState,px,py,pz,fx,fy,fz,ux,uy,uz)
  if token<epoch then return false end
  local hadHud=targetId~=0 and targetKind=='gelua'
  history.select(kind=='gelua' and id~=0 and id or nil)
  if kind~='gelua' and id~=0 then recovery.recoveryHooksOnly=false end
  nativeMirror.release()
  targetId=id;targetKind=kind;targetClass=(class=='car' or class=='boat') and class or 'aircraft';epoch=token;driverSequence=0;actionSequence=0
  homeSequence=0;homeBaseline=false
  lastFrozen=nil
  if targetId~=0 and targetClass~='aircraft' then nativeMirror.init() end
  if targetKind=='gelua' and targetId~=0 then hud.clear(true)
  elseif hadHud then hud.clear(false) end
  -- Adopt the new vehicle's headlights through BeamNG's own API, then
  -- baseline observation. Otherwise the previous car's switch position leaks
  -- into the next target, and BeamNG's 0/1/2 cycle drifts out of sync.
  electrics.setLightsState(headlightState)
  nativeState.align(electrics.values)
  if targetId~=0 and targetKind=='gelua' then M.setHome(targetId,epoch,px,py,pz,fx,fy,fz,ux,uy,uz) end
  -- Acknowledgment distinguishes a loaded native controller from a GE-only queue.
  obj:queueGameEngineLua(string.format(
    'if envTraffic then envTraffic._vluaControlCarrierTargetAck(%d,%d,%d) end',
    obj:getID(),targetId,epoch))
  for i=1,4 do last[i]=-2 end
  return true
end
function M.setHud(id,token,airspeed,wheelspeed,headlight,parking,L,R,flash,rpm,gear,maxGears,coolant,fuelFraction,ignition,fog)
  if targetKind~='gelua' or targetId==0 or id~=targetId or token~=epoch then return false end
  hud.set(airspeed,wheelspeed,headlight,L,R,flash,rpm,gear,maxGears,coolant,fuelFraction,ignition,fog)
  return true
end
-- Inject the final GELua axes into the carrier as native input events.
-- Raw hardware is read separately from input.lastInputs.local.
function M.setDriverInputs(id,token,seq,throttle,brake,steering,parking)
  if targetKind~='gelua' or targetClass~='car' or targetId==0 or id~=targetId or token~=epoch or seq<=driverSequence then return false end
  driverSequence=seq
  nativeMirror.apply(throttle,brake,steering,parking)
  hud.setDriverInputs(throttle,brake,steering,parking)
  return true
end
local function sendNativeAction(name,value)
  actionSequence=actionSequence+1
  obj:queueGameEngineLua(string.format(
    'if envTraffic then envTraffic._vluaControlCarrierAction(%d,%d,%d,%d,%q,%.4f) end',
    obj:getID(),targetId,epoch,actionSequence,name,value))
end
function M.updateGFX(dt)
  local frozen=controller.isFrozen==true
  local e=electrics.values
  e.freezeState=frozen
  e.gearboxMode=M.gearboxBehavior
  e.brake=math.min(math.max(input.brake or 0,0),1)
  e.clutch=math.min(math.max(input.clutch or 0,0),1)
  M.clutchRatio=1-e.clutch
  e.clutchRatio=M.clutchRatio
  if targetId~=0 and targetKind=='gelua' then
    if frozen~=lastFrozen then
      lastFrozen=frozen
      last[1]=-2
      obj:queueGameEngineLua(string.format(
        'if envTraffic then envTraffic._vluaControlCarrierFreeze(%d,%d,%d,%s) end',
        obj:getID(),targetId,epoch,tostring(frozen)))
    end
  end
  if targetId~=0 and targetKind=='gelua' then
    if history.guard() then
      local a=homeStamp
      M.setHome(targetId,epoch,a[1],a[2],a[3],a[4],a[5],a[6],a[7],a[8],a[9])
    end
    history.tick(dt)
    if history.active() then observeNativeHome() end
  end
  -- Read native control state independently of logical HUD data.
  -- HUD must never write the fields nativeState observes.
  if targetId~=0 and targetClass~='aircraft' then
    nativeState.sample(e,sendNativeAction)
  end
  if targetId==0 or targetClass=='aircraft' then return end
  local throttle,brake,steering,parking=nativeMirror.readPhysical()
  if targetKind=='gelua' and targetClass=='boat' then hud.setDriverInputs(throttle,brake,steering,parking) end
  -- Initial zero establishes a neutral driver packet for every new target.
  if last[1]~=-2 and math.abs(throttle-last[1])<IDLE_EPS and math.abs(brake-last[2])<IDLE_EPS and
      math.abs(steering-last[3])<IDLE_EPS and math.abs(parking-last[4])<IDLE_EPS then return end
  last[1],last[2],last[3],last[4]=throttle,brake,steering,parking
  sequence=sequence+1
  obj:queueGameEngineLua(string.format(
    'if envTraffic then envTraffic._vluaControlCarrierAxes(%d,%d,%d,%d,%.5f,%.5f,%.5f,%.5f) end',
    obj:getID(),targetId,epoch,sequence,throttle,brake,steering,parking))
end
-- Do not write electrics at the 2000Hz physics rate. updateGFX owns the bus.
return M
