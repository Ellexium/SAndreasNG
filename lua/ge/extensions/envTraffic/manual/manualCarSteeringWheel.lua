-- Animate the converter-authored steering wheel pivot and axis.
local M={}
local sin,cos=math.sin,math.cos
local function spinWorld(out,ex,ey,ez,axis,c,s,t,a,b,d)
  local dot=axis.x*ex+axis.y*ey+axis.z*ez
  local x=ex*c+(axis.y*ez-axis.z*ey)*s+axis.x*dot*t
  local y=ey*c+(axis.z*ex-axis.x*ez)*s+axis.y*dot*t
  local z=ez*c+(axis.x*ey-axis.y*ex)*s+axis.z*dot*t
  out.x,out.y,out.z=a.x*x+b.x*y+d.x*z,a.y*x+b.y*y+d.y*z,a.z*x+b.z*y+d.z*z
end
function M.pose(bodyPos,xAxis,yAxis,zAxis,pivot,axis,steerAngle,out)
  local angle=math.max(-4.7,math.min(4.7,(steerAngle or 0)*5))
  local c,s=cos(angle),sin(angle)
  local t=1-c
  local p,x,y,z=out[1],out[2],out[3],out[4]
  p.x=bodyPos.x+xAxis.x*pivot.x+yAxis.x*pivot.y+zAxis.x*pivot.z
  p.y=bodyPos.y+xAxis.y*pivot.x+yAxis.y*pivot.y+zAxis.y*pivot.z
  p.z=bodyPos.z+xAxis.z*pivot.x+yAxis.z*pivot.y+zAxis.z*pivot.z
  spinWorld(x,1,0,0,axis,c,s,t,xAxis,yAxis,zAxis)
  spinWorld(y,0,1,0,axis,c,s,t,xAxis,yAxis,zAxis)
  spinWorld(z,0,0,1,axis,c,s,t,xAxis,yAxis,zAxis)
  return p,x,y,z
end
return M
