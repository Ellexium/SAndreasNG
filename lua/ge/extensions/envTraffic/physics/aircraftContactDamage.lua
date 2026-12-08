-- V645: Shared GELua aircraft verified point-impact bridge.
-- The ground oracle remains the only ground sampler. Record the incoming
-- normal point velocity BEFORE speculative forces can cancel it, but do not
-- report damage until the same authored point actually reaches a surface.
local M={}
local sqrt,max,min=math.sqrt,math.max,math.min
local tuning=require('envTraffic/config/aircraftDamageTuning')
local function key(lx,ly,lz)
  return string.format('%.5f/%.5f/%.5f',lx,ly,lz)
end
local function valid(flight,st)
  return flight and st and st.pos and st.moveSpeed and st.turnSpeed
end
local function approach(flight,st,lx,ly,lz)
  local a=flight._envAircraftApproaches
  if not a then a={};flight._envAircraftApproaches=a end
  local id=key(lx,ly,lz)
  local row=a[id]
  return id,row,a
end
-- Return relative point approach speed in SI m/s. The caller supplies the
-- verified ground normal; this is not chassis COM vertical speed.
function M.pointClosing(st,wx,wy,wz,nx,ny,nz,core)
  local arm={x=wx-st.pos.x,y=wy-st.pos.y,z=wz-st.pos.z}
  local v=core.getSpeedAt(st,arm)
  return max(0,-(v.x*nx+v.y*ny+v.z*nz)*50)
end
function M.recentApproach(flight,lx,ly,lz,tick)
  local a=flight and flight._envAircraftApproaches
  local row=a and a[key(lx,ly,lz)]
  if row and (tick-row.tick)<=3 and (tick-row.tick)>=0 then return row.speed end
  return 0
end
-- Observe only surfaces verified by the existing oracle; no new scene calls.
-- Predictive precontact speed alone is NOT a damage event. It is latched for
-- up to three fixed physics ticks, then confirmed at real near-contact.
function M.observe(flight,st,core,tick,lx,ly,lz,wx,wy,wz,radius,
    sx,sy,sz,nx,ny,nz,source,closingOverride)
  if not valid(flight,st) then return end
  local cfg=tuning.get()
  if not cfg.impactEnabled then return end
  local gap=(wx-sx)*nx+(wy-sy)*ny+(wz-sz)*nz-radius
  if gap < -.62 or gap > 1.4 then return end
  local speed=closingOverride or M.pointClosing(st,wx,wy,wz,nx,ny,nz,core)
  if speed<cfg.impactSpeed and gap>.12 then return end
  local id,row,rows=approach(flight,st,lx,ly,lz)
  if row and (tick-row.tick>3 or tick<row.tick) then row=nil;rows[id]=nil end
  -- Keep a true approach within one simulation travel interval of contact.
  -- Stationary objects and ordinary taxiing never arm the damage bridge.
  if speed >= cfg.impactSpeed and gap <= max(.18,speed/30+.15) then
    if not row or speed > row.speed then
      row={speed=speed,tick=tick};rows[id]=row
    else row.tick=tick end
  end
  if gap > .12 or gap < -.62 or not row then return end
  if row.emitted and tick-row.emitted < 9 then return end
  local closing=max(speed,row.speed)
  if closing < cfg.impactSpeed then return end
  local mass=max(0,tonumber(flight.mass) or tonumber(st.mass) or 0)
  local impulse=mass*closing*.25
  if impulse < max(cfg.impactImpulse,mass*cfg.impactMassFactor) then return end
  row.emitted=tick
  -- Do not replace a stronger real worker/static collision in the same tick.
  local old=flight.pendingStructuralImpact
  if not old or (tonumber(old.impulse) or 0)<impulse then
    flight.pendingStructuralImpact={point={x=sx,y=sy,z=sz},
      impulse=impulse,speed=closing,mass=mass,
      source=source or 'verified_aircraft_ground_sphere'}
  end
end
function M.reset(flight)
  if flight then flight._envAircraftApproaches=nil end
end
return M
