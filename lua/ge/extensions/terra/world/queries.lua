-- Terra V002: authoritative native GE world query boundary.
-- Generic environment observations only: no terrain-hole/vehicle acceptance policy.
-- Reusable engine-vector scratch avoids allocations per ray/height request.
local M={}
local rayOrigin,rayDirection,heightPoint
local stats={staticRays=0,staticHits=0,heightQueries=0,heightHits=0}
local function scratch()
  if not rayOrigin then
    rayOrigin=vec3(0,0,0);rayDirection=vec3(0,0,0);heightPoint=vec3(0,0,0)
  end
end
function M.hasStaticRays() return type(castRayStatic)=='function' and type(vec3)=='function' end
function M.hasHeightQuery() return be~=nil and type(be.getSurfaceHeightBelow)=='function' and type(vec3)=='function' end
-- Scalar results intentionally avoid snapshot allocations in high-frequency GE callers.
-- nil means no confirmed native hit / unavailable API, never a fabricated surface.
function M.castStaticRay(ox,oy,oz,dx,dy,dz,reach)
  if not M.hasStaticRays() or type(reach)~='number' or reach<=0 then return nil end
  scratch()
  rayOrigin.x,rayOrigin.y,rayOrigin.z=ox,oy,oz
  rayDirection.x,rayDirection.y,rayDirection.z=dx,dy,dz
  stats.staticRays=stats.staticRays+1
  local distance=castRayStatic(rayOrigin,rayDirection,reach,true)
  if type(distance)=='number' and distance==distance and distance>=0 and distance<reach then
    stats.staticHits=stats.staticHits+1
    return distance
  end
end
function M.surfaceHeightBelow(x,y,z)
  if not M.hasHeightQuery() then return nil end
  scratch()
  heightPoint.x,heightPoint.y,heightPoint.z=x,y,z
  stats.heightQueries=stats.heightQueries+1
  local height=be:getSurfaceHeightBelow(heightPoint)
  if type(height)=='number' and height==height and height>-1e10 and height<1e10 then
    stats.heightHits=stats.heightHits+1
    return height
  end
end
function M.staticGroundHeight(x,y,z,reach)
  local distance=M.castStaticRay(x,y,z,0,0,-1,reach)
  if distance then return z-distance end
end
function M.getRayCount() return stats.staticRays end
function M.getStats()
  return {staticRays=stats.staticRays,staticHits=stats.staticHits,
    heightQueries=stats.heightQueries,heightHits=stats.heightHits}
end
return M
