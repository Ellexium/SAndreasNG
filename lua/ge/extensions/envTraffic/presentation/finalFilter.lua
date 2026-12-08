-- EnvTraffic V036: last-stage presentation pose filter.
-- Only changes a scratch render pose. Does not affect simulation, collision,
-- wheel contacts, path following, authoritative packets, or worker state.
local M={}
local exp,sqrt,max,min=math.exp,math.sqrt,math.max,math.min
local ms=90 -- adjustable via the Traffic Lab, zero disables the filter
local stats={frames=0,corrections=0,largeCorrections=0,hardResets=0,maxErrorMeters=0}

function M.setMilliseconds(value)
  ms=max(0,min(1000,tonumber(value) or 0))
  return ms
end
function M.getMilliseconds() return ms end

-- All five wheel PMs and the body must share the same filtered rigid pose.
-- The physics velocity is feed-forward (SA moveSpeed is meters/50th-second),
-- while late-packet position corrections are damped. An absolute lead bound
-- prevents presentation from racing excessively ahead of the actual car.
function M.apply(owner,pose,dt,reset)
  if not owner or not pose or not pose.pos then return pose end
  local s=owner._finalPresentationFilter
  if not s then s={};owner._finalPresentationFilter=s end
  local p,f,u=pose.pos,pose.forward,pose.up
  local step=max(0,min(tonumber(dt) or 0,0.075))
  local vx,vy,vz=0,0,0
  if pose.moveSpeed then
    vx=(pose.moveSpeed.x or 0)*50
    vy=(pose.moveSpeed.y or 0)*50
    vz=(pose.moveSpeed.z or 0)*50
  end
  if ms<=0 or reset or not s.active or step==0 then
    owner._finalPresentationReason=ms<=0 and "disabled" or reset and "reentry-reset" or not s.active and "initial" or "zero-dt"
    owner._finalPresentationRawError=0
    owner._finalPresentationOffsetLimit=nil
    s.x,s.y,s.z=p.x,p.y,p.z
    s.fx,s.fy,s.fz=f.x,f.y,f.z
    s.ux,s.uy,s.uz=u.x,u.y,u.z
    s.active=true
    if reset and ms>0 then stats.hardResets=stats.hardResets+1 end
    return pose
  end
  local dx,dy,dz=p.x-s.x,p.y-s.y,p.z-s.z
  local jump=sqrt(dx*dx+dy*dy+dz*dz)
  if jump>8 then
    owner._finalPresentationReason="large-teleport-reset"
    owner._finalPresentationRawError=jump
    owner._finalPresentationOffsetLimit=nil
    s.x,s.y,s.z=p.x,p.y,p.z
    s.fx,s.fy,s.fz=f.x,f.y,f.z
    s.ux,s.uy,s.uz=u.x,u.y,u.z
    stats.hardResets=stats.hardResets+1
    return pose
  end
  local tau=ms*0.001
  local gain=1-exp(-step/tau)
  -- Feed-forward keeps steady-speed motion continuous on frames where the
  -- worker pose is held. Only the *discrepancy* needs smoothing.
  local px,py,pz=s.x+vx*step,s.y+vy*step,s.z+vz*step
  local ex,ey,ez=p.x-px,p.y-py,p.z-pz
  local error=sqrt(ex*ex+ey*ey+ez*ez)
  if error>stats.maxErrorMeters then stats.maxErrorMeters=error end
  if error>0.15 then stats.corrections=stats.corrections+1 end
  if error>0.75 then stats.largeCorrections=stats.largeCorrections+1 end
  local x,y,z=px+gain*ex,py+gain*ey,pz+gain*ez
  local lagX,lagY,lagZ=x-p.x,y-p.y,z-p.z
  local lag=sqrt(lagX*lagX+lagY*lagY+lagZ*lagZ)
  local speed=sqrt(vx*vx+vy*vy+vz*vz)
  local maxOffset=min(1.8,max(0.3,speed*0.09))
  owner._finalPresentationReason=lag>maxOffset and "offset-clamped" or "smoothed"
  owner._finalPresentationRawError=error
  owner._finalPresentationOffsetLimit=maxOffset
  if lag>maxOffset then
    local k=maxOffset/lag
    x,y,z=p.x+lagX*k,p.y+lagY*k,p.z+lagZ*k
  end
  s.x,s.y,s.z=x,y,z
  p.x,p.y,p.z=x,y,z

  -- Orient the rigid chassis and wheel centers together, orthonormalizing
  -- right/forward/up after smoothing. Keep large genuine turns responsive.
  local fg=1-exp(-step/(tau*0.65))
  local fx=s.fx+(f.x-s.fx)*fg
  local fy=s.fy+(f.y-s.fy)*fg
  local fz=s.fz+(f.z-s.fz)*fg
  local fl=sqrt(fx*fx+fy*fy+fz*fz)
  if fl<0.01 then fx,fy,fz=f.x,f.y,f.z;fl=sqrt(fx*fx+fy*fy+fz*fz) end
  if fl>1e-8 then fx,fy,fz=fx/fl,fy/fl,fz/fl end
  local ux=s.ux+(u.x-s.ux)*fg
  local uy=s.uy+(u.y-s.uy)*fg
  local uz=s.uz+(u.z-s.uz)*fg
  local rx,ry,rz=fy*uz-fz*uy,fz*ux-fx*uz,fx*uy-fy*ux
  local rl=sqrt(rx*rx+ry*ry+rz*rz)
  if rl<0.01 then
    rx,ry,rz=pose.right.x,pose.right.y,pose.right.z
    rl=sqrt(rx*rx+ry*ry+rz*rz)
  end
  if rl>1e-8 then rx,ry,rz=rx/rl,ry/rl,rz/rl end
  ux,uy,uz=ry*fz-rz*fy,rz*fx-rx*fz,rx*fy-ry*fx
  s.fx,s.fy,s.fz=fx,fy,fz
  s.ux,s.uy,s.uz=ux,uy,uz
  f.x,f.y,f.z=fx,fy,fz
  u.x,u.y,u.z=ux,uy,uz
  pose.right.x,pose.right.y,pose.right.z=rx,ry,rz
  stats.frames=stats.frames+1
  return pose
end

function M.snapshot(out)
  out.finalSmoothingMs=ms
  out.finalFilterFrames=stats.frames
  out.finalFilterCorrections=stats.corrections
  out.finalFilterLargeCorrections=stats.largeCorrections
  out.finalFilterHardResets=stats.hardResets
  out.finalFilterMaxErrorMeters=stats.maxErrorMeters
end
return M
