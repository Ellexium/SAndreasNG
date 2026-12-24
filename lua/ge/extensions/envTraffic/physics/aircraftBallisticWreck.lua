-- Shared ballistic chassis motion after loss of the primary lifting system.
-- The existing aircraft collision solvers remain the sole contact authority.
local M={}
local sqrt,exp,sin,cos=math.sqrt,math.exp,math.sin,math.cos
local function rotate(a,wx,wy,wz,dt)
  local speed=sqrt(wx*wx+wy*wy+wz*wz)
  if speed<1e-8 then return a.x,a.y,a.z end
  local inv=1/speed
  local ax,ay,az=wx*inv,wy*inv,wz*inv
  local angle=speed*dt
  local c=cos(angle)
  local t=1-c
  local s=sin(angle)
  local projection=ax*a.x+ay*a.y+az*a.z
  return a.x*c+(ay*a.z-az*a.y)*s+ax*projection*t,
    a.y*c+(az*a.x-ax*a.z)*s+ay*projection*t,
    a.z*c+(ax*a.y-ay*a.x)*s+az*projection*t
end
function M.step(state,dt)
  local p,v,w=state.pos,state.vel,state.angVel
  -- Quadratic blunt-body drag, no wing lift, rotor lift, thrust, or
  -- attitude-restoring control. Keep real impact-generated angular velocity.
  local speed=sqrt(v.x*v.x+v.y*v.y+v.z*v.z)
  local drag=0.0018*speed
  local retention=1/(1+drag*dt)
  v.x=v.x*retention
  v.y=v.y*retention
  v.z=v.z*retention-9.81*dt
  p.x=p.x+v.x*dt;p.y=p.y+v.y*dt;p.z=p.z+v.z*dt
  -- Modest air angular resistance, no world-up reference whatsoever.
  local spinRetention=exp(-.16*dt)
  w.x=w.x*spinRetention;w.y=w.y*spinRetention;w.z=w.z*spinRetention
  local r,f,u=state.right,state.forward,state.up
  local rx,ry,rz=rotate(r,w.x,w.y,w.z,dt)
  local fx,fy,fz=rotate(f,w.x,w.y,w.z,dt)
  local rn=sqrt(rx*rx+ry*ry+rz*rz)
  rx,ry,rz=rx/rn,ry/rn,rz/rn
  local fd=fx*rx+fy*ry+fz*rz
  fx,fy,fz=fx-fd*rx,fy-fd*ry,fz-fd*rz
  local fn=sqrt(fx*fx+fy*fy+fz*fz)
  fx,fy,fz=fx/fn,fy/fn,fz/fn
  r.x,r.y,r.z=rx,ry,rz
  f.x,f.y,f.z=fx,fy,fz
  u.x,u.y,u.z=ry*fz-rz*fy,rz*fx-rx*fz,rx*fy-ry*fx
  state.steps=state.steps+1
  local debug=state.debug
  if debug then debug.lift=0;debug.thrust=0;debug.drag=drag*speed end
end
return M
