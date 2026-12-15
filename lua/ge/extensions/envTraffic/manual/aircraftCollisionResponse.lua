local M={}
local max,min,sqrt=math.max,math.min,math.sqrt
local function yawAxis(a,angle)
  local c,si=math.cos(angle),math.sin(angle)
  local x,y=a.x,a.y
  a.x=c*x-si*y;a.y=si*x+c*y
end
function M.apply(body,s,repliedByCarrier,sounds,soundId,structural,gen,serial,dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
  if not body or gen~=body.generation or serial>body.serial or serial<body.serial-45 then return false end
  -- Every worker owns different traffic jobs, but shares this pose serial.
  -- Deduplicate per carrier, not globally, or cars on later workers ghost.
  local key=tonumber(carrierId) or 0
  if serial<=(repliedByCarrier[key] or 0) then return false end
  repliedByCarrier[key]=serial
  local crashBefore=structural and impacts and #impacts>0 and
    sqrt(s.vel.x*s.vel.x+s.vel.y*s.vel.y+s.vel.z*s.vel.z)
  s.vel.x=s.vel.x+(tonumber(dvx) or 0)*50
  s.vel.y=s.vel.y+(tonumber(dvy) or 0)*50
  s.vel.z=s.vel.z+(tonumber(dvz) or 0)*50
  s.angVel.x=max(-2,min(2,s.angVel.x+(tonumber(dtx) or 0)*50))
  s.angVel.y=max(-2,min(2,s.angVel.y+(tonumber(dty) or 0)*50))
  s.angVel.z=max(-2,min(2,s.angVel.z+(tonumber(dtz) or 0)*50))
  s.pos.x=s.pos.x+(tonumber(dpx) or 0)
  s.pos.y=s.pos.y+(tonumber(dpy) or 0)
  s.pos.z=s.pos.z+(tonumber(dpz) or 0)
  if dyaw and dyaw~=0 then
    yawAxis(s.right,dyaw);yawAxis(s.forward,dyaw);yawAxis(s.up,dyaw)
  end
  local best,peak=nil,0
  for _,hit in ipairs(impacts or {}) do
    local nx,ny,nz=tonumber(hit[4]),tonumber(hit[5]),tonumber(hit[6])
    if hit[11]~=1 and (hit[12] or 0)==0 and nx and ny and nz then
      local magnitude=sqrt(nx*nx+ny*ny+nz*nz)
      if magnitude>peak then peak=magnitude;best=hit end
    end
  end
  if best then
    local dx,dy,dz=best[1]-s.pos.x,best[2]-s.pos.y,best[3]-s.pos.z
    local height=dx*s.up.x+dy*s.up.y+dz*s.up.z
    local nx,ny,nz=best[4],best[5],best[6]
    local normalDot=nx*s.up.x+ny*s.up.y+nz*s.up.z
    local below=height<(s.centreOfMass and s.centreOfMass.z or 0)+.65
    local kind=below and normalDot>peak*.42 and 'underside' or 'body'
    if structural and (not s.pendingStructuralImpact or
        (tonumber(s.pendingStructuralImpact.impulse) or 0)<peak) then
      s.pendingStructuralImpact={point={x=best[1],y=best[2],z=best[3]},
        impulse=peak,speed=tonumber(best[7]) or 0,mass=s.mass,
        source='aircraft_collision_worker',crashBefore=crashBefore,
        crashAfter=sqrt(s.vel.x*s.vel.x+s.vel.y*s.vel.y+s.vel.z*s.vel.z)}
    end
    sounds.hit(soundId,best[1],best[2],best[3],peak,best[7],kind,s)
  end
  return true
end
return M
