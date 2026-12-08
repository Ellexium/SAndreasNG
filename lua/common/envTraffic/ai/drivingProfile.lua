-- Worker-local driving capabilities and route speed/steering preparation.
local M={}
local abs,min,max,sqrt,atan,tan,sin=math.abs,math.min,math.max,math.sqrt,math.atan,math.tan,math.sin
local function clamp(v,lo,hi) return max(lo,min(hi,v)) end

function M.configure(car,wheels)
  local h=car.state.handling
  local front=(wheels[1].y+wheels[3].y)*0.5
  local rear=(wheels[2].y+wheels[4].y)*0.5
  local wheelbase=max(0.5,abs(front-rear))
  local lock=clamp(math.rad(h.steeringLock),0.05,1.35)
  local pivot=h.flags.steerRearWheels and front or rear
  local grip=car.state.surfaceAdhesion*h.tractionMultiplier
  -- Invert landVehicle's asin(adhesion * traction * 16 / speedTick^2)
  -- with traction=h.tractionMultiplier/1000, speedTick=m/s / 50.
  -- Keep a reserve for tracking corrections and unmodelled tire slip.
  car.drivingProfile={wheelbase=wheelbase,pivot=pivot,lock=lock,invLock=1/lock,
    minRadius=wheelbase/tan(lock),steerSpeedSq=grip*40,
    frontExtent=car.frontExtent,rearExtent=car.rearExtent,halfWidth=car.halfWidth,
    frontAxle=front,rearAxle=rear,frontTrack=abs(wheels[1].x-wheels[3].x)*0.5,rearTrack=abs(wheels[2].x-wheels[4].x)*0.5,
    lateralAccel=clamp(grip*0.65,1.25,3.2),
    brake=clamp(h.brakeDeceleration*0.42,1.6,4.0),accel=1.8,
    entryLead=car.frontExtent+0.8,exitTail=car.rearExtent+0.8}
end

-- The drive path is already sampled (including straight sections). Derive
-- signed curvature, nominal axle command and the longitudinal speed envelope
-- once. All distances and tangents are shared with the route cursor.
function M.prepare(drive,arc,path,profile,cruise)
  local n=#drive
  for i=1,n-1 do
    local a,b=drive[i],drive[i+1]
    local length=arc[i+1]-arc[i]
    a.length=length;a.invLength=1/length
    a.tx=(b.pos.x-a.pos.x)*a.invLength
    a.ty=(b.pos.y-a.pos.y)*a.invLength
    local link=path[b.navIndex-1].link
    local speed=link and link.speedLimit
    a.roadSpeedSq=(speed and speed>1 and speed<80 and min(cruise,max(5.5,speed)) or cruise)^2
  end
  drive[n].tx,drive[n].ty=drive[n-1].tx,drive[n-1].ty
  local previous=drive[1]
  for i=1,n do drive[i].speedSq=nil end
  for i=1,n do
    local p=drive[i]
    local k=0
    local tx,ty=p.tx,p.ty
    if i>1 and i<n then
      local a,b=drive[i-1],drive[i+1]
      local dx,dy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
      local chord=sqrt(dx*dx+dy*dy)
      local cross=a.tx*p.ty-a.ty*p.tx
      local dot=a.tx*p.tx+a.ty*p.ty
      if chord>0.01 then k=2*cross/chord end
      -- Unsmoothed acute vertices have no continuous feasible curvature.
      -- Retain a positive crawl cap and maximum signed steering there.
      if dot<0.6 and not p.corner then
        k=(cross>=0 and 1 or -1)*max(abs(k),1/profile.minRadius)
      end
      tx,ty=a.tx+p.tx,a.ty+p.ty
      local len=sqrt(tx*tx+ty*ty)
      if len>0.01 then tx,ty=tx/len,ty/len else tx,ty=p.tx,p.ty end
    end
    -- For a path of the chassis origin, convert its curvature to the
    -- unsteered-axle curvature, and account for the origin's tangent offset.
    local offset=clamp(profile.pivot*k,-0.85,0.85)
    local angle=atan(profile.wheelbase*k/sqrt(1-offset*offset))
    local nominal=clamp(angle,-profile.lock,profile.lock)
    local beta=math.asin(offset)
    local c,d=math.cos(beta),sin(beta)
    p.bodyTx,p.bodyTy=tx*c-ty*d,tx*d+ty*c
    p.curvature=k;p.nominal=nominal*profile.invLock
    local cap=min(p.roadSpeedSq or previous.roadSpeedSq,previous.roadSpeedSq)
    if abs(k)>0.0001 then
      cap=min(cap,profile.lateralAccel/abs(k),profile.steerSpeedSq/max(0.001,sin(min(profile.lock,abs(angle)+0.07))))
      if abs(angle)>profile.lock then cap=min(cap,2.2^2) end
    end
    p.localSpeedSq=max(1.8^2,cap)
    previous=p
  end
  -- Extend bend caps ahead of the nose and behind the tail. The samples
  -- are bounded in spacing, so this never requires per-decision geometry.
  for i=1,n do
    local p=drive[i]
    local cap=p.localSpeedSq
    if abs(p.curvature)>0.0001 then
      local j=i-1
      while j>=1 and arc[i]-arc[j]<=profile.entryLead do
        drive[j].speedSq=min(drive[j].speedSq or drive[j].localSpeedSq,cap);j=j-1
      end
      j=i+1
      while j<=n and arc[j]-arc[i]<=profile.exitTail do
        drive[j].speedSq=min(drive[j].speedSq or drive[j].localSpeedSq,cap);j=j+1
      end
    end
    p.speedSq=min(p.speedSq or cap,cap)
  end
  for i=n-1,1,-1 do
    local p,q=drive[i],drive[i+1]
    p.speedSq=min(p.speedSq,q.speedSq+2*profile.brake*p.length)
  end
  for i=2,n do
    local p,q=drive[i-1],drive[i]
    q.speedSq=min(q.speedSq,p.speedSq+2*profile.accel*p.length)
  end
  -- Straight sections retain ordinary target steering. Only near a bend
  -- do we need the extra live tracking correction. The 8 m window covers
  -- the 5 m steering preview plus up to 3 m between route samples.
  local nextTurn=math.huge
  for i=n,1,-1 do
    local p=drive[i]
    if abs(p.curvature)>0.0001 then nextTurn=arc[i] end
    p.steerActive=nextTurn-arc[i]<=8
  end
  local lastTurn=-math.huge
  for i=1,n do
    local p=drive[i]
    if abs(p.curvature)>0.0001 then lastTurn=arc[i] end
    p.steerActive=p.steerActive or arc[i]-lastTurn<=profile.exitTail+3
    p.localSpeedSq=nil;p.curvature=nil
  end
end
return M
