local M={}
-- A finite broad phase encloses the existing adjustable outer spray ring.
function M.contains(dx,dy,dz,nx,ny,nz,radius,reach)
  local d2=dx*dx+dy*dy+dz*dz
  if d2>reach*reach then return false end
  local a=dx*nx+dy*ny+dz*nz
  if a<=0 then return false end
  local width=radius+a*.5
  return d2-a*a<=width*width
end
-- Project the axis onto the observed horizontal surface, bounded by reach.
function M.offset(height,nx,ny,nz,reach)
  if height<=0 or nz>=0 then return 0,0 end
  local a=math.min(reach,height/-nz)
  return nx*a,ny*a
end
return M
