-- V189.2.4.24: one authority for brake-independent physical sleep / incoming wake.
-- This is NOT an independent physics engine or a polling loop. It operates
-- only on already-delivered VLUA neighborhood packets, never queries the world.
local M={}
local max,mathsqrt=math.max,math.sqrt
M.AI_WAKE_PERIOD=0.50
M.SETTLE_SECONDS=0.75
-- Match the zero-speed visual readout: 0.0 ft/s with one decimal place.
-- The old physics-idle shortcut accepted faster residual creeping speeds.
local ZERO_SPEED_INTERNAL_SQ=(0.05*0.3048/50)^2
local function approaching(dx,dy,vx,vy,radius)
  local closing=-(dx*vx+dy*vy)*50
  if closing<=0.20 then return false end
  local speed=mathsqrt(vx*vx+vy*vy)*50
  local reach=radius+0.75+speed*0.30
  return mathsqrt(dx*dx+dy*dy)<=reach
end
function M.approaching(state,car,neighbors)
  if not state or not state.pos then return false end
  local p=state.pos
  local ownRadius=max(car.frontExtent or 2,car.rearExtent or 2,car.halfWidth or 1)
  for _,other in ipairs(neighbors or {}) do
    local s=other.state
    if s and s.pos and s.moveSpeed then
      local dx,dy=s.pos.x-p.x,s.pos.y-p.y
      local vx,vy=(s.moveSpeed.x or 0)-(state.moveSpeed.x or 0),
        (s.moveSpeed.y or 0)-(state.moveSpeed.y or 0)
      if approaching(dx,dy,vx,vy,ownRadius+max(other.frontExtent or 2,other.rearExtent or 2,other.halfWidth or 1)) then
        return true
      end
    end
  end
  return false
end
-- Shared external wake rows: x,y,z,vx,vy,radius. Sleeping velocity is zero.
function M.approachingParked(state,car,proxies)
  local p=state.pos
  local radius=max(car.frontExtent,car.rearExtent,car.halfWidth)
  for i=1,#proxies do
    local q=proxies[i]
    local dx,dy=q[1]-p.x,q[2]-p.y
    if dx*dx+dy*dy<80*80 and math.abs(q[3]-p.z)<30
        and approaching(dx,dy,q[4],q[5],radius+q[6]) then return true end
  end
  return false
end
function M.motionQuiet(s,job)
  local v,w=s.moveSpeed,s.turnSpeed
  if not job or not (job.disabled or job.car.parkedStatus) then
    return v.x*v.x+v.y*v.y+v.z*v.z<ZERO_SPEED_INTERNAL_SQ
      and w.x*w.x+w.y*w.y+w.z*w.z<0.0000005
  end
  -- Non-driving cars may retain bounded ground-contact jitter,
  -- not genuine travel; use one anchor for the whole settling interval.
  local xy=(v.x*v.x+v.y*v.y)*2500
  local spin=(w.x*w.x+w.y*w.y+w.z*w.z)*2500
  if xy>.24*.24 or math.abs(v.z*50)>.9 or spin>.7*.7 then
    job._idleJitterAnchor=nil
    return false
  end
  local p,f,u=s.pos,s.forward,s.up
  local a=job._idleJitterAnchor
  if not a then
    a={x=p.x,y=p.y,z=p.z,
      fx=f.x,fy=f.y,fz=f.z,ux=u.x,uy=u.y,uz=u.z}
    job._idleJitterAnchor=a
  end
  local dx,dy,dz=p.x-a.x,p.y-a.y,p.z-a.z
  local dfx,dfy,dfz=f.x-a.fx,f.y-a.fy,f.z-a.fz
  local dux,duy,duz=u.x-a.ux,u.y-a.uy,u.z-a.uz
  if dx*dx+dy*dy>.055*.055 or math.abs(dz)>.10
      or dfx*dfx+dfy*dfy+dfz*dfz>.12*.12
      or dux*dux+duy*duy+duz*duz>.12*.12 then
    job._idleJitterAnchor=nil
    return false
  end
  return true
end
function M.wantsToMove(controls)
  return controls and math.abs(tonumber(controls.drive) or 0)>0.035
end
return M
