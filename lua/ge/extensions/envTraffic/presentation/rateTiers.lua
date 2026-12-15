-- Visible traffic chassis presentation rates, measured from the camera (player fallback).
-- Does not change AI, simulation/physics clocks, or the off-frustum freeze policy.
local M={}
local NEAR_SQ=100*100
local CAMERA_UNCAPPED_SQ=25*25
local TEN_HZ_SQ=500*500
local INTERVAL={ [1]=1/25, [2]=1/10 }

-- 0 = near (uncapped), 1 = 25 Hz for 100-500m, 2 = 10 Hz at 500m and beyond.
-- No reference means near/fail-open, matching the old distance-LOD behavior.
function M.isWithinCameraSphere(distSq)
  return distSq~=nil and distSq<=CAMERA_UNCAPPED_SQ
end
function M.classify(distSq)
  if not distSq then return 0,nil end
  if distSq<=NEAR_SQ then return 0,nil end
  if distSq>=TEN_HZ_SQ then return 2,INTERVAL[2] end
  return 1,INTERVAL[1]
end

-- Preserve the prior deadline's phase when possible, avoiding common 60 FPS
-- quantization losses. A newly entered tier or reappearing car starts fresh.
function M.nextDeadline(now,previous,interval,reset)
  if not interval then return nil end
  if previous and not reset then
    local nextAt=previous+interval
    if nextAt>now then return nextAt end
  end
  return now+interval
end
return M
