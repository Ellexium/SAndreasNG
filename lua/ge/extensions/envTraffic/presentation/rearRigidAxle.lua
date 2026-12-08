-- One visual PM for both rear wheels.  The two physical wheel contacts remain
-- independent: a rigid axle passes through their *current* suspension centers.
-- Local X is the common spindle; local Y/Z rotate together about X for spin.
-- No geometry rebuilding, no second rear-wheel object.
local M={}
local sqrt=math.sqrt
local function norm(x,y,z)
  local l=sqrt(x*x+y*y+z*z)
  if l<1e-7 then return nil,nil,nil end
  return x/l,y/l,z/l
end

-- left,right: independently suspension-resolved wheel center positions;
-- facing: current body forward, side: body right. Reuses the caller's scratch.
function M.basis(left,right,facing,side,spin,out)
  local dx,dy,dz=right.x-left.x,right.y-left.y,right.z-left.z
  local ax,ay,az=norm(dx,dy,dz)
  if not ax then error('STRICT HYBRID: rear wheel centers coincide; cannot form rigid axle') end
  -- The converter's rear-wheel pair has local +X following -vehicle-right.
  local origX,origY,origZ=-side.x,-side.y,-side.z
  if ax*origX+ay*origY+az*origZ<0 then ax,ay,az=-ax,-ay,-az end
  -- Reproject local -forward onto the plane orthogonal to the axle. This
  -- yields roll/camber from unequal compressions, without changing wheel spin.
  local bx,by,bz=-facing.x,-facing.y,-facing.z
  local proj=bx*ax+by*ay+bz*az
  bx,by,bz=norm(bx-proj*ax,by-proj*ay,bz-proj*az)
  if not bx then error('STRICT HYBRID: rear axle parallel to vehicle forward') end
  local cx,cy,cz=ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx
  local sn,cs=math.sin(spin or 0),math.cos(spin or 0)
  out=out or {{},{},{},{}}
  local x,y,z,pos=out[1],out[2],out[3],out[4]
  x.x,x.y,x.z=ax,ay,az
  y.x,y.y,y.z=bx*cs+cx*sn,by*cs+cy*sn,bz*cs+cz*sn
  z.x,z.y,z.z=-bx*sn+cx*cs,-by*sn+cy*cs,-bz*sn+cz*cs
  pos.x,pos.y,pos.z=(left.x+right.x)*.5,(left.y+right.y)*.5,(left.z+right.z)*.5
  return pos,x,y,z
end
return M
