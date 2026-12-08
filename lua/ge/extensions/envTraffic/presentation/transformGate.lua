-- Per-ProceduralMesh transform-change gate, pure Lua and independent of EnvTraffic simulation.
-- Last published (not last calculated) positions and orientations are retained.
-- Translation threshold: 2 mm; angular threshold: 0.075 degrees. Both are
-- relative to the last engine submission, so small real movements accumulate.
local M={}
M.positionEpsilonMeters=0.002
M.rotationEpsilonDegrees=0.075
local distanceSqLimit=M.positionEpsilonMeters*M.positionEpsilonMeters
local minAxisDot=math.cos(math.rad(M.rotationEpsilonDegrees))
local stillDistanceSqLimit=0.006*0.006
local stillMinAxisDot=math.cos(math.rad(0.20))

-- Two perpendicular basis axes capture all 3 rotational degrees of freedom.
-- Dot products are sign-sensitive, so roll, yaw, pitch and wheel-spin are covered.
function M.changed(last,p,x,y,force,nearStill)
  if force or not last then return true end
  local dx,dy,dz=p.x-last[1],p.y-last[2],p.z-last[3]
  local displacementSq=nearStill and stillDistanceSqLimit or distanceSqLimit
  local axisDot=nearStill and stillMinAxisDot or minAxisDot
  if dx*dx+dy*dy+dz*dz>=displacementSq then return true end
  if x.x*last[4]+x.y*last[5]+x.z*last[6]<axisDot then return true end
  if y.x*last[7]+y.y*last[8]+y.z*last[9]<axisDot then return true end
  return false
end

-- Update the cache only once a transform has actually been sent to the engine.
-- Reuses numeric slots to avoid per-frame table allocations in steady state.
function M.capture(last,p,x,y)
  last=last or {}
  last[1],last[2],last[3]=p.x,p.y,p.z
  last[4],last[5],last[6]=x.x,x.y,x.z
  last[7],last[8],last[9]=y.x,y.y,y.z
  return last
end
return M
