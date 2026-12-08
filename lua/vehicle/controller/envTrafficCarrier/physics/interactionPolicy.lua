-- Damage eligibility only. This module does not affect chassis collision forces.
local M={}
local WINDOW_SECONDS=5
function M.reset(job)
  job._interactionUntil=0
  job._interactionPermanent=false
  job.playerInteracted=false
  job._rollRecoveryLocked=false
end
function M.lockRollRecovery(job)
  if not job then return false end
  job._rollRecoveryLocked=true
  if job.state then
    job.state._groundRollActive=false
    job.state._groundRollDwell=0
  end
  return true
end
function M.arm(job,now)
  if not job then return false end
  if not job._interactionPermanent then
    job._interactionUntil=(now or 0)+WINDOW_SECONDS
  end
  job.playerInteracted=true
  if job.car.parkedStatus then job.car.parkedStatus=32 end
  M.lockRollRecovery(job)
  return true
end
-- Inspector override is independent of the five-second interaction window.
-- Turning it off releases the authorization immediately, without changing
-- the existing behavior of subsequent real player impacts.
function M.setPermanent(job,enabled)
  if not job then return false end
  enabled=enabled==true
  job._interactionPermanent=enabled
  job._interactionUntil=enabled and math.huge or 0
  job.playerInteracted=enabled
  if enabled then M.lockRollRecovery(job) end
  return true
end
function M.rollRecoveryMode(job)
  if not job or job._rollRecoveryLocked then return nil end
  if job.manualEnabled then return 'steer' end
  if not job.playerInteracted then return 'auto' end
  return nil
end
function M.active(job,now)
  return job~=nil and (job._interactionUntil or 0)>(now or 0)
end
function M.pairAllowed(a,b,now)
  return M.active(a,now) or M.active(b,now)
end
-- A manually driven VLua car authorizes direct interaction only with a parked peer.
function M.classifyPair(a,b,manual,now)
  local directA=(a==manual and manual~=nil) or (b.car.parkedStatus and a.manualEnabled)
  local directB=(b==manual and manual~=nil) or (a.car.parkedStatus and b.manualEnabled)
  return directA or directB or M.pairAllowed(a,b,now), directB, directA
end
function M.expire(job,now)
  if job.playerInteracted and not M.active(job,now) then job.playerInteracted=false end
end
return M
