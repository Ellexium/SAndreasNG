-- Shared signed motion prediction for GE visualization and VLUA contacts.
-- Velocities expressed in GTA units are 1/50 of physical metres/second.
local M={}
local sqrt,abs,min=math.sqrt,math.abs,math.min

function M.curveWeightGta(vx,vy,vz,curve)
  if curve==0 then return 1 end
  return min(1,sqrt(vx*vx+vy*vy+vz*vz)*1.8)^curve
end

function M.curveWeightKmh(kmh,curve)
  if curve==0 then return 1 end
  return min(1,kmh/100)^curve
end

function M.saSweepFactor(vx,vy,vz,seconds,scale,curve)
  return 50*seconds*scale*M.curveWeightGta(vx,vy,vz,curve)
end

function M.localGrowth(vRight,vForward,vUp,width,length,height,growthScale)
  local rate=growthScale*0.1
  return vRight*width*rate,vForward*length*rate,vUp*height*rate
end

function M.weightedDisplacement(leadX,leadY,leadZ,growthX,growthY,growthZ,weight)
  return (leadX+growthX)*weight,(leadY+growthY)*weight,(leadZ+growthZ)*weight
end

function M.atlasDisplacement(leadX,leadY,leadZ,growthX,growthY,growthZ,vx,vy,vz,curve)
  return M.weightedDisplacement(leadX,leadY,leadZ,growthX,growthY,growthZ,
    M.curveWeightGta(vx,vy,vz,curve))
end

function M.boxHalfExtent(half,localDisplacement)
  return half+abs(localDisplacement)*0.5
end

-- Legacy Atlas capsule uses just its trimmed predictive interval.
-- The authored physical COL remains separate; B1 will query the union.
function M.capsuleInterval(sweepX,sweepY,sweepZ,squish)
  local active=sweepX*sweepX+sweepY*sweepY+sweepZ*sweepZ>1e-10
  local trim=active and squish or 0
  return active,trim,1-trim
end

-- Canonical envelope contract: physical pose at fraction zero, plus an
-- independent predicted interval. B-stage solvers must query both.
function M.physicalAndPredictedInterval(sweepX,sweepY,sweepZ,squish)
  local active,trim,remain=M.capsuleInterval(sweepX,sweepY,sweepZ,squish)
  return 0,active and trim or 0,active and (trim+remain) or 0
end
return M
