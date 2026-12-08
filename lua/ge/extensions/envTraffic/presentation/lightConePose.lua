-- Place a DAE-local cone emitter using the same quaternion convention as regular SpotLights.
local M={}

local function quaternionAxes(r,f,u)
  local m00,m01,m02=r.x,f.x,u.x
  local m10,m11,m12=r.y,f.y,u.y
  local m20,m21,m22=r.z,f.z,u.z
  local x,y,z,w
  local tr=m00+m11+m22
  if tr>0 then
    local t=math.sqrt(tr+1)*2;w=0.25*t;x=(m21-m12)/t;y=(m02-m20)/t;z=(m10-m01)/t
  elseif m00>m11 and m00>m22 then
    local t=math.sqrt(1+m00-m11-m22)*2;w=(m21-m12)/t;x=0.25*t;y=(m01+m10)/t;z=(m02+m20)/t
  elseif m11>m22 then
    local t=math.sqrt(1+m11-m00-m22)*2;w=(m02-m20)/t;x=(m01+m10)/t;y=0.25*t;z=(m12+m21)/t
  else
    local t=math.sqrt(1+m22-m00-m11)*2;w=(m10-m01)/t;x=(m02+m20)/t;y=(m12+m21)/t;z=0.25*t
  end
  local length=math.sqrt(x*x+y*y+z*z+w*w)
  if length<1e-8 then return 0,0,0,1 end
  return -x/length,-y/length,-z/length,w/length
end

function M.place(obj,localPosition,localDirection,pose,drop)
  local pos,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local x,y,z=localPosition[1],localPosition[2],localPosition[3]+(drop or 0)
  local px=pos.x-r.x*x-f.x*y+u.x*z
  local py=pos.y-r.y*x-f.y*y+u.y*z
  local pz=pos.z-r.z*x-f.z*y+u.z*z
  local dx,dy,dz=localDirection[1],localDirection[2],localDirection[3]
  local fx,fy,fz=-r.x*dx-f.x*dy+u.x*dz,
                 -r.y*dx-f.y*dy+u.y*dz,
                 -r.z*dx-f.z*dy+u.z*dz
  local dot=r.x*fx+r.y*fy+r.z*fz
  local rx,ry,rz=r.x-dot*fx,r.y-dot*fy,r.z-dot*fz
  local len=math.sqrt(rx*rx+ry*ry+rz*rz)
  if len<1e-6 then
    dot=u.x*fx+u.y*fy+u.z*fz
    rx,ry,rz=u.x-dot*fx,u.y-dot*fy,u.z-dot*fz
    len=math.sqrt(rx*rx+ry*ry+rz*rz)
  end
  if len<1e-6 then
    dot=f.x*fx+f.y*fy+f.z*fz
    rx,ry,rz=f.x-dot*fx,f.y-dot*fy,f.z-dot*fz
    len=math.sqrt(rx*rx+ry*ry+rz*rz)
  end
  rx,ry,rz=rx/len,ry/len,rz/len
  local ux,uy,uz=ry*fz-rz*fy,rz*fx-rx*fz,rx*fy-ry*fx
  local qx,qy,qz,qw=quaternionAxes({x=rx,y=ry,z=rz},{x=fx,y=fy,z=fz},{x=ux,y=uy,z=uz})
  obj:setPosRot(px,py,pz,qx,qy,qz,qw)
  return px,py,pz,qx,qy,qz,qw,fx,fy,fz
end

return M
