-- Strict speed-controlled geometric presentation scheduler. Below the displayed
-- 0.0 ft/s speed tier, wait 2 seconds of continuous displayed zero speed,
-- then hold geometry at 0 Hz after one final published pose.
-- This is independent of the optional 5/10/15 Hz low-speed throttle.
-- Physics, AI, electrical lights and worker authority are never throttled.
local M={}
local sqrt,max,min=math.sqrt,math.max,math.min
local enabled=true
local FEET_TO_CM=30.48
-- fleetDebug displays speed with %.1f ft/s: speeds below 0.05 ft/s
-- therefore display as 0.0. Compare squared GTA-velocity units without sqrt.
local ZERO_SPEED_INTERNAL_SQ=(0.05*0.3048/50)^2
local thresholdCmS=FEET_TO_CM -- default 1 ft/s; slider 1..8 by 0.5 ft/s
local rateHz=10
local ZERO_DWELL_SECONDS=2.0
local simulationPaused=false
local version=1
local stats={checks=0,slowChecks=0,entries=0,skips=0,limitedUpdates=0,
  wakes=0,speedWakes=0,activeCars=0,eligibleCars=0,skipLampRefreshes=0,
  zeroCars=0,zeroEntries=0,zeroSkips=0,zeroSpeedExits=0}
local function configure() version=version+1 end
function M.setEnabled(v)
  v=not not v
  if enabled~=v then enabled=v;configure() end
  return enabled
end
function M.setThresholdFtS(ft)
  local steps=max(2,min(16,math.floor((tonumber(ft) or thresholdCmS/FEET_TO_CM)*2+0.5)))
  local v=steps*0.5*FEET_TO_CM
  if thresholdCmS~=v then thresholdCmS=v;configure() end
  return steps*0.5
end
function M.setThreshold(cm)
  M.setThresholdFtS((tonumber(cm) or thresholdCmS)/FEET_TO_CM)
  return thresholdCmS
end
function M.getThresholdFtS() return thresholdCmS/FEET_TO_CM end
function M.setRate(hz)
  local v=tonumber(hz) or rateHz
  if v~=5 and v~=10 and v~=15 then return rateHz end
  if rateHz~=v then rateHz=v;configure() end
  return rateHz
end
function M.isEnabled() return enabled end
function M.getThreshold() return thresholdCmS end
function M.getRate() return rateHz end
function M.isActive(car)
  local s=car and car._stationaryPM
  return enabled and s and s.version==version and s.active==true or false
end
function M.isZeroFrozen(car)
  return car and car._zeroPresentationFrozen==true or false
end
function M.setSimulationPaused(value) simulationPaused=value==true end
function M.isSimulationPaused() return simulationPaused end
function M.startFrame()
  stats.activeCars=0;stats.eligibleCars=0;stats.zeroCars=0
end
function M.reset(car)
  if car then
    car._stationaryPM=nil
    car._zeroPresentationFrozen=nil
    car._zeroPresentationStartedAt=nil
  end
end

-- Run before the distance-rate gate so the zero-speed dwell timer advances
-- even when far-distance scheduling or the optional low-speed throttle skips.
-- 2 seconds of consecutive displayed 0.0 ft/s are required; any nonzero
-- sample restarts the timer. Caller pauses the presentation clock when the
-- whole game simulation is paused. A reveal/distance-tier transition may
-- publish a pose, but it does not mistake stale geometry for an initial pose.
-- Returns (skipPose, exitedZero, inZeroSpeedTier).
function M.shouldSkipZero(car,allowed,now)
  local v=car and car.state and car.state.moveSpeed
  local zero=v and (v.x*v.x+v.y*v.y+v.z*v.z)<ZERO_SPEED_INTERNAL_SQ
  if not zero or not allowed or type(now)~='number' then
    local exited=car and car._zeroPresentationFrozen==true or false
    if car then
      car._zeroPresentationFrozen=nil
      car._zeroPresentationStartedAt=nil
    end
    if exited and not zero then stats.zeroSpeedExits=stats.zeroSpeedExits+1 end
    return false,exited,false
  end
  stats.zeroCars=stats.zeroCars+1
  if car._zeroPresentationFrozen then
    stats.zeroSkips=stats.zeroSkips+1
    return true,false,true
  end
  -- Record dwell once per zero-speed streak, not once per presented pose.
  local started=car._zeroPresentationStartedAt
  if started==nil or now<started then
    car._zeroPresentationStartedAt=now
    started=now
  end
  if now-started+1e-8<ZERO_DWELL_SECONDS then
    return false,false,false -- use the selected 10 Hz slow-speed rate
  end
  car._zeroPresentationFrozen=true
  car._stationaryPM=nil -- entering 0 Hz retires the low-speed deadline
  stats.zeroEntries=stats.zeroEntries+1
  return false,false,true -- publish one final pose, then freeze
end
function M.resetCounters()
  for key in pairs(stats) do stats[key]=0 end
end
local function ensure(car)
  local s=car._stationaryPM
  if not s then s={};car._stationaryPM=s end
  if s.version~=version then
    s.version=version;s.active=false;s.nextAt=nil
  end
  return s
end
-- Return true only when a full body/wheel pose can be skipped. Reveal,
-- visibility, dormant and emergency handling are dealt with by the caller.
function M.shouldSkip(car,now,allowed)
  if not enabled or not allowed or not car or not car.state or not car.state.pos then
    -- Reset only the low-speed deadline. The zero-speed dwell/freeze owns its
    -- own state and must survive disabled throttle and >500m distance tiers.
    if car then car._stationaryPM=nil end
    return false
  end
  stats.checks=stats.checks+1
  stats.eligibleCars=stats.eligibleCars+1
  local s=ensure(car)
  local v=car.state.moveSpeed
  -- Velocity is GTA internal units, 50 m/s per unit. Without a valid velocity
  -- we cannot safely classify the speed tier; use ordinary presentation.
  local speed=v and sqrt(v.x*v.x+v.y*v.y+v.z*v.z)*50
  if not speed or speed>thresholdCmS*0.01 then
    if s.active then
      stats.wakes=stats.wakes+1
      stats.speedWakes=stats.speedWakes+1
    end
    s.active=false;s.nextAt=nil
    return false
  end
  stats.slowChecks=stats.slowChecks+1
  if not s.active then
    -- First eligible presentation must establish a visible pose. No settle
    -- delay: starting on the next render frame, the selected Hz is authority.
    s.active=true;s.nextAt=now+1/rateHz
    stats.entries=stats.entries+1
    stats.activeCars=stats.activeCars+1
    stats.limitedUpdates=stats.limitedUpdates+1
    return false
  end
  stats.activeCars=stats.activeCars+1
  if now+1e-8<(s.nextAt or 0) then
    stats.skips=stats.skips+1
    return true
  end
  s.nextAt=now+1/rateHz
  stats.limitedUpdates=stats.limitedUpdates+1
  return false
end
function M.lampRefresh() stats.skipLampRefreshes=stats.skipLampRefreshes+1 end
function M.snapshot(s)
  s.stationaryPresentationEnabled=enabled
  s.stationaryPresentationThresholdCmS=thresholdCmS
  s.stationaryPresentationThresholdFtS=thresholdCmS/FEET_TO_CM
  s.stationaryPresentationHz=rateHz
  s.zeroPresentationDwellSeconds=ZERO_DWELL_SECONDS
  s.simulationPresentationPaused=simulationPaused
  s.stationaryPresentationActiveCars=stats.activeCars
  s.stationaryPresentationEligibleCars=stats.eligibleCars
  s.stationaryPresentationChecks=stats.checks
  s.stationaryPresentationSlowChecks=stats.slowChecks
  s.stationaryPresentationEntries=stats.entries
  s.stationaryPresentationSkips=stats.skips
  s.stationaryPresentationLimitedUpdates=stats.limitedUpdates
  s.stationaryPresentationWakes=stats.wakes
  s.stationaryPresentationSpeedWakes=stats.speedWakes
  s.stationaryPresentationLampRefreshes=stats.skipLampRefreshes
  s.zeroPresentationCars=stats.zeroCars
  s.zeroPresentationEntries=stats.zeroEntries
  s.zeroPresentationSkips=stats.zeroSkips
  s.zeroPresentationSpeedExits=stats.zeroSpeedExits
  s.stationaryPresentationProfilerMeaning='Within 25m of the camera, ordinary moving and zero-speed-dwell presentation caps are bypassed; global pause and the 2-second zero-speed freeze still apply everywhere. Outside the sphere, selected low-speed and distance caps are unchanged. Skips avoid pose/transform work, not measured saved milliseconds.'
end
return M
