-- V183.4: dedicated BeamNG-native Taxi I6 audio host.
-- Only the proven throttle + RPM path remains. The real traffic physics
-- never executes here: this host runs its own isolated VLUA engine device.
local M={}
M.type='auxiliary'
M.defaultOrder=950
local AV_PER_RPM=math.pi/30
local MAX_RPM=5300
local RISE,FALL=2600,4400
local targetRPM=0
local targetLoad,targetThrottle=0,0
local rpm,load=0,0
local active=false
local engine=nil
local ticks=0
local starterRequested=false
local wasActive=false
local lastWarning=false
local preOverrideRPM,maxNativeDrift,nativeOverrideWrites=0,0,0
local throttleApplied=0
local function clamp(x,lo,hi)
  x=tonumber(x) or lo
  if x~=x then return lo end
  return math.max(lo,math.min(hi,x))
end
local function refreshEngine()
  if not engine and powertrain and powertrain.getDevice then
    engine=powertrain.getDevice('mainEngine')
  end
  return engine
end
function M.init()
  targetRPM=0;targetLoad=0;targetThrottle=0
  rpm=0;load=0;active=false;engine=nil;ticks=0
  starterRequested=false;wasActive=false;lastWarning=false
  preOverrideRPM=0;maxNativeDrift=0;nativeOverrideWrites=0;throttleApplied=0
end
function M.reset() M.init() end
function M.setAudioTarget(newRPM,newLoad,newThrottle,enable)
  targetRPM=clamp(newRPM,0,MAX_RPM)
  targetLoad=clamp(newLoad,0,1)
  targetThrottle=clamp(newThrottle,0,1)
  active=tonumber(enable)==1
end
function M.setTestMode(value)
  -- V183.4 no longer uses native-feedback/native-throttle/other A/B modes.
  return value=='legacyOverride'
end
function M.updateGFX(dt)
  dt=clamp(dt,0,0.1)
  if dt<=0 then return end
  local e=refreshEngine()
  if not e then
    if not lastWarning then
      log('W','EnvTrafficAudio','Native mainEngine not available')
      lastWarning=true
    end
    return
  end
  if not active then
    if wasActive and e.setIgnition then e:setIgnition(0) end
    starterRequested=false
    rpm=0
  else
    if not starterRequested then
      starterRequested=true
      if e.setIgnition then e:setIgnition(1) end
      if e.activateStarter then e:activateStarter() end
    end
    if targetRPM<1 then
      rpm=0
    else
      local wanted=rpm+(targetRPM-rpm)*(1-math.exp(-dt*9))
      rpm=clamp(rpm+clamp(wanted-rpm,-FALL*dt,RISE*dt),0,MAX_RPM)
    end
  end
  wasActive=active
  load=load+((active and targetLoad or 0)-load)*(1-math.exp(-dt*5))
  local throttle=active and targetThrottle or 0
  throttleApplied=throttle
  if electrics and electrics.values then
    electrics.values.throttle=throttle
    electrics.values.rpm=rpm
    electrics.values.rpmTacho=rpm
  end
  if input then input.throttle=throttle end
  preOverrideRPM=(tonumber(e.outputAV1) or 0)/AV_PER_RPM
  if ticks>15 then maxNativeDrift=math.max(maxNativeDrift,math.abs(preOverrideRPM-rpm)) end
  e.outputAV1=rpm*AV_PER_RPM
  e.inputAV=rpm*AV_PER_RPM
  e.engineLoad=load
  e.instantEngineLoad=load
  nativeOverrideWrites=nativeOverrideWrites+1
  ticks=ticks+1
end
function M.update(dt)
  -- At physics rate, only reassert the smoothed GFX target. No resampling of
  -- EnvTraffic state, fleet scans, PI feedback, or physics-side controller.
  if not active then return end
  local e=refreshEngine()
  if not e then return end
  e.outputAV1=rpm*AV_PER_RPM
  e.inputAV=rpm*AV_PER_RPM
  e.engineLoad=load
  e.instantEngineLoad=load
  nativeOverrideWrites=nativeOverrideWrites+1
end
function M.getAudioStatus()
  return {active=active,engineFound=refreshEngine()~=nil,
    mode='legacyOverride',targetRPM=targetRPM,appliedRPM=rpm,load=load,ticks=ticks,
    nativeEngineRPM=engine and (engine.outputAV1 or 0)/AV_PER_RPM or 0,
    feedbackThrottle=throttleApplied,feedbackError=0,feedbackIntegral=0,
    preOverrideRPM=preOverrideRPM,maxNativeDrift=maxNativeDrift,
    maxAudioRPM=MAX_RPM,nativeOverrideWrites=nativeOverrideWrites}
end
return M
