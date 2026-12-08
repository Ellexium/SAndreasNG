-- V310: GE-side defensive native JBeam contact validator.
-- Units: metres, m/s, rad/s, N*s. Does not replace native physics solver.
local M={}
local sqrt,abs,max=math.sqrt,math.abs,math.max
local function sane(n) return type(n)=='number' and n==n and abs(n)<1e7 end
local function xyz(v) return v and sane(v.x) and sane(v.y) and sane(v.z) end
function M.check(row,vel,omega,origin)
  local rx,ry,rz=row[5],row[6],row[7]
  local nx,ny,nz=row[8],row[9],row[10]
  local ix,iy,iz=row[2],row[3],row[4]
  if not (sane(rx) and sane(ry) and sane(rz) and sane(nx) and sane(ny) and sane(nz) and
      sane(ix) and sane(iy) and sane(iz)) then return nil end
  local unit=nx*nx+ny*ny+nz*nz
  if unit<.8 or unit>1.2 then return nil end
  local predicted=row[19]==1
  local measured=xyz(vel) and xyz(omega) and xyz(origin) and
    sane(row[25]) and sane(row[26]) and sane(row[27])
  local ax,ay,az=0,0,0
  local rvx,rvy,rvz=0,0,0
  local vn=nil
  if xyz(origin) then ax,ay,az=rx-origin.x,ry-origin.y,rz-origin.z end
  if measured then
    rvx=vel.x+omega.y*az-omega.z*ay-row[25]
    rvy=vel.y+omega.z*ax-omega.x*az-row[26]
    rvz=vel.z+omega.x*ay-omega.y*ax-row[27]
    vn=rvx*nx+rvy*ny+rvz*nz
  end
  local fx,fy,fz=row[13],row[14],row[15]
  local frictionValid=sane(fx) and sane(fy) and sane(fz)
  local fm=frictionValid and sqrt(fx*fx+fy*fy+fz*fz) or 0
  if frictionValid then
    frictionValid=abs(fx*nx+fy*ny+fz*nz)<=.06*fm+.05 and
      fm*fm<=ix*ix+iy*iy+iz*iz+.5
  end
  local slipWork=nil
  if measured and frictionValid and fm>1e-8 then
    -- Friction applied to the native body must oppose its CURRENT relative
    -- tangential slip, not the old slip the worker saw several ms ago.
    local tx,ty,tz=rvx-vn*nx,rvy-vn*ny,rvz-vn*nz
    slipWork=fx*tx+fy*ty+fz*tz
    local slipMag=sqrt(tx*tx+ty*ty+tz*tz)
    if slipWork>max(5,.05*fm*slipMag) then frictionValid=false end
  end
  local reject=measured and vn>=.5
  local ox,oy,oz=ix,iy,iz
  local action='delivered'
  local outFx,outFy,outFz=frictionValid and fx or 0,frictionValid and fy or 0,frictionValid and fz or 0
  if reject then
    if predicted then
      ox,oy,oz=0,0,0
      outFx,outFy,outFz=0,0,0
      action='discarded_separating_prediction'
    elseif frictionValid and fm>1e-8 then
      ox,oy,oz=fx,fy,fz
      action='friction_only_separating'
    else
      ox,oy,oz=0,0,0
      outFx,outFy,outFz=0,0,0
      action='discarded_separating_normal'
    end
  elseif measured and fm>1e-8 and not frictionValid then
    -- Drop just the stale friction; preserve a genuine approaching normal.
    -- Do not tell Atlas that the rejected friction is still part of total j.
    ox,oy,oz=ix-fx,iy-fy,iz-fz
    action='delivered_without_stale_friction'
  elseif not frictionValid then
    -- If the worker's friction metadata was malformed, avoid claiming a
    -- directional component from it. Keep original total impulse for safety.
    outFx,outFy,outFz=0,0,0
  end
  local spin=nil
  if xyz(omega) and xyz(origin) then
    spin=omega.x*(ay*oz-az*oy)+omega.y*(az*ox-ax*oz)+omega.z*(ax*oy-ay*ox)
  end
  return {ix=ox,iy=oy,iz=oz,fx=outFx,fy=outFy,fz=outFz,
    nativeNormalSpeedMps=vn,spinWorkIndicator=spin,
    tangentialWorkIndicator=slipWork,action=action}
end
return M
