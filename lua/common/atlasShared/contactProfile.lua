local M={active=false}
local timer,stats
local stride=32
local function now() return timer:getTime() end
local function bucket(name)
  local b=stats.stages[name]
  if not b then b={calls=0,samples=0,ms=0,peakMs=0};stats.stages[name]=b end
  b.calls=b.calls+1
  return b
end
local function record(b,elapsed)
  b.samples=b.samples+1;b.ms=b.ms+elapsed
  b.peakMs=math.max(b.peakMs,elapsed)
end
function M.start()
  timer=HighPerfTimer()
  stats={vehicleId=obj:getID(),physicsSteps=0,simSeconds=0,sampleEvery=stride,crumpleSubphaseSampleEvery=stride-1,stages={},counts={}}
  M.active=true
end
function M.status()
  if not stats then return {active=false} end
  local out={active=M.active,vehicleId=stats.vehicleId,physicsSteps=stats.physicsSteps,simSeconds=stats.simSeconds,sampleEvery=stride,crumpleSubphaseSampleEvery=stride-1,stages={},counts={}}
  for name,n in pairs(stats.counts) do out.counts[name]=n end
  for name,b in pairs(stats.stages) do
    local avg=b.samples>0 and b.ms/b.samples or 0
    out.stages[name]={calls=b.calls,samples=b.samples,sampledMs=b.ms,meanMs=avg,peakSampleMs=b.peakMs,estimatedMs=avg*b.calls}
  end
  return out
end
function M.count(name,n)
  stats.counts[name]=(stats.counts[name] or 0)+n
end
function M.stop()
  M.active=false;timer=nil
  return M.status()
end
function M.measure(name,fn,...)
  local b=bucket(name)
  local t=now()
  fn(...)
  record(b,now()-t)
end
-- Controller updates are sparse, time every one. Native-step subphases
-- retain sampled timing. Nested categories must not be added to their parent.
function M.begin(name,all)
  if not M.active then return end
  local b=bucket(name)
  if all or (b.calls-1)%(stride-1)==0 then return b,now() end
end
function M.finish(b,t)
  if b then record(b,now()-t) end
end
local function sampled(name,fn,dt)
  local b=bucket(name)
  if (b.calls-1)%stride==0 then
    local t=now();fn(dt);record(b,now()-t)
  else fn(dt) end
end
function M.step(dt,cluster,crumple,pulse,hasPulses)
  stats.physicsSteps=stats.physicsSteps+1;stats.simSeconds=stats.simSeconds+dt
  sampled(cluster.profileState(),cluster.step,dt)
  local state=crumple.profileState()
  if state=="crumpleLoading" then M.measure(state,crumple.step,dt)
  else sampled(state,crumple.step,dt) end
  sampled(hasPulses and 'pulseActive' or 'pulseIdle',pulse,dt)
end
return M
