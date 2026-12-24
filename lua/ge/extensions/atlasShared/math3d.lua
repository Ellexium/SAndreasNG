-- Rigid-proxy math.

local M = {}

function M.clamp(v,lo,hi)
  if v<lo then return lo end
  if v>hi then return hi end
  return v
end

function M.normalizeQuat(q)
  local x,y,z,w=q.x or 0,q.y or 0,q.z or 0,q.w or 1
  local l=math.sqrt(x*x+y*y+z*z+w*w)
  if l<1e-12 then return {x=0,y=0,z=0,w=1} end
  return {x=x/l,y=y/l,z=z/l,w=w/l}
end

function M.conjugateQuat(q)
  return {x=-q.x,y=-q.y,z=-q.z,w=q.w}
end

local function norm3(x,y,z)
  local l=math.sqrt(x*x+y*y+z*z)
  if l<1e-12 then return 0,0,0,0 end
  return x/l,y/l,z/l,l
end

-- Build a quaternion from BeamNG's live forward/up vectors. `forwardSign`
-- describes which Atlas local Y direction points toward vehicle forward:
--   -1 => local -Y is forward (normal BeamNG/JBeam convention)
--   +1 => local +Y is forward
-- We construct an orthonormal right-handed basis and convert its rotation
-- matrix to the same quaternion convention used by quatRotate().
function M.quatFromForwardUp(fx,fy,fz,ux,uy,uz,forwardSign)
  fx,fy,fz=norm3(fx,fy,fz)
  if fx==0 and fy==0 and fz==0 then return nil end
  local yx,yy,yz=fx*forwardSign,fy*forwardSign,fz*forwardSign

  -- Remove any forward component from up before normalizing.
  local d=ux*yx+uy*yy+uz*yz
  local zx,zy,zz=ux-yx*d,uy-yy*d,uz-yz*d
  zx,zy,zz=norm3(zx,zy,zz)
  if zx==0 and zy==0 and zz==0 then return nil end

  -- x = y cross z so x cross y = z. Recompute z from x/y to remove
  -- any residual numerical skew from the incoming vectors.
  local xx=yy*zz-yz*zy
  local xy=yz*zx-yx*zz
  local xz=yx*zy-yy*zx
  xx,xy,xz=norm3(xx,xy,xz)
  if xx==0 and xy==0 and xz==0 then return nil end
  zx=xy*yz-xz*yy
  zy=xz*yx-xx*yz
  zz=xx*yy-xy*yx
  zx,zy,zz=norm3(zx,zy,zz)

  -- Matrix columns are world-space local X/Y/Z axes.
  local m00,m01,m02=xx,yx,zx
  local m10,m11,m12=xy,yy,zy
  local m20,m21,m22=xz,yz,zz
  local qx,qy,qz,qw
  local tr=m00+m11+m22
  if tr>0 then
    local r=math.sqrt(tr+1.0)*2.0
    qw=0.25*r
    qx=(m21-m12)/r
    qy=(m02-m20)/r
    qz=(m10-m01)/r
  elseif m00>m11 and m00>m22 then
    local r=math.sqrt(1.0+m00-m11-m22)*2.0
    qw=(m21-m12)/r
    qx=0.25*r
    qy=(m01+m10)/r
    qz=(m02+m20)/r
  elseif m11>m22 then
    local r=math.sqrt(1.0+m11-m00-m22)*2.0
    qw=(m02-m20)/r
    qx=(m01+m10)/r
    qy=0.25*r
    qz=(m12+m21)/r
  else
    local r=math.sqrt(1.0+m22-m00-m11)*2.0
    qw=(m10-m01)/r
    qx=(m02+m20)/r
    qy=(m12+m21)/r
    qz=0.25*r
  end
  return M.normalizeQuat({x=qx,y=qy,z=qz,w=qw})
end

-- Live GE sampling may encounter an unavailable pose during object lifecycle changes.
function M.vehicleRotation(vehicle)
  local ok,q=pcall(function() return vehicle:getRotation() end)
  if not ok or not q then return {x=0,y=0,z=0,w=1} end
  return M.normalizeQuat(q)
end

function M.vehicleDirectionQuat(vehicle,forwardSign)
  local ok,dir,up=pcall(function()
    return vehicle:getDirectionVector(),vehicle:getDirectionVectorUp()
  end)
  if ok and dir and up then
    return M.quatFromForwardUp(dir.x,dir.y,dir.z,up.x,up.y,up.z,forwardSign)
  end
end

function M.quatRotate(q,x,y,z)
  local tx=2.0*(q.y*z-q.z*y)
  local ty=2.0*(q.z*x-q.x*z)
  local tz=2.0*(q.x*y-q.y*x)
  return
    x+q.w*tx+(q.y*tz-q.z*ty),
    y+q.w*ty+(q.z*tx-q.x*tz),
    z+q.w*tz+(q.x*ty-q.y*tx)
end

function M.quatInvRotate(q,x,y,z)
  local qx,qy,qz,qw=-q.x,-q.y,-q.z,q.w
  local tx=2.0*(qy*z-qz*y)
  local ty=2.0*(qz*x-qx*z)
  local tz=2.0*(qx*y-qy*x)
  return
    x+qw*tx+(qy*tz-qz*ty),
    y+qw*ty+(qz*tx-qx*tz),
    z+qw*tz+(qx*ty-qy*tx)
end

function M.component(p,axis)
  if axis=="x" then return p.x end
  if axis=="y" then return p.y end
  return p.z
end

local function basisComponents(q)
  local axx,axy,axz=M.quatRotate(q,1,0,0)
  local ayx,ayy,ayz=M.quatRotate(q,0,1,0)
  local azx,azy,azz=M.quatRotate(q,0,0,1)
  return math.abs(axx),math.abs(ayx),math.abs(azx),
    math.abs(axy),math.abs(ayy),math.abs(azy),
    math.abs(axz),math.abs(ayz),math.abs(azz)
end

function M.extentBasis(q,a)
  a[1],a[2],a[3],a[4],a[5],a[6],a[7],a[8],a[9]=basisComponents(q)
  return a
end

function M.extentsFromBasis(a,hx,hy,hz)
  return a[1]*hx+a[2]*hy+a[3]*hz,
    a[4]*hx+a[5]*hy+a[6]*hz,
    a[7]*hx+a[8]*hy+a[9]*hz
end

function M.worldCenter(pos,q,b)
  local rx,ry,rz=M.quatRotate(q,b.cx,b.cy,b.cz)
  return pos.x+rx,pos.y+ry,pos.z+rz
end

return M
