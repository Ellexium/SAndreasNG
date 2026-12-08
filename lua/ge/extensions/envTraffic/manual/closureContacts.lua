-- Authored closure sensor hulls act as attached contact shapes. The closure
-- dynamics module remains the only owner of hinge angle and angular velocity.
local M={}
local sensors=require('envTraffic/diagnostics/damageSensors')
local terra=require('envTraffic/bridge/terraEnvironment')
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local rad=math.pi/180
local function clamp(v,a,b) return max(a,min(b,v)) end
local function strain(p,value)
  -- Normal soft closure contacts should not detach a panel. Accumulate only
  -- high-energy hinge loads; gradual decay prevents weak rubs adding forever.
  p.hingeStrain=min(12,(p.hingeStrain or 0)+max(0,value))
end

local function pivotAndAxis(hinge,pose,offset)
  local pivot=hinge.pivot
  if not pivot then return end
  local right,forward,up=pose.right,pose.forward,pose.up
  local px=pose.pos.x-right.x*pivot[1]-forward.x*pivot[2]+up.x*(pivot[3]+(offset or 0))
  local py=pose.pos.y-right.y*pivot[1]-forward.y*pivot[2]+up.y*(pivot[3]+(offset or 0))
  local pz=pose.pos.z-right.z*pivot[1]-forward.z*pivot[2]+up.z*(pivot[3]+(offset or 0))
  local direction=hinge.direction or 1
  local axis=hinge.axis=='x' and right or up
  local sign=hinge.axis=='x' and -direction or direction
  return px,py,pz,axis.x*sign,axis.y*sign,axis.z*sign
end
local function worldCorner(box,i)
  local ex,ey,ez=box.halfExtents[1],box.halfExtents[2],box.halfExtents[3]
  local sx=i%2==0 and 1 or -1
  local sy=math.floor(i/2)%2==1 and 1 or -1
  local sz=math.floor(i/4)%2==1 and 1 or -1
  return box.center.x+box.x.x*sx*ex+box.y.x*sy*ey+box.z.x*sz*ez,
    box.center.y+box.x.y*sx*ex+box.y.y*sy*ey+box.z.y*sz*ez,
    box.center.z+box.x.z*sx*ex+box.y.z*sy*ey+box.z.z*sz*ez
end
local function height(x,y,z)
  if terra.isHole(x,y) then return terra.getStaticGroundHeight(x,y,z+0.8,3) end
  return terra.getSurfaceHeightBelow(x,y,z+0.8)
end
local function eligible(c,car,sensor)
  if not c or c.count==0 or not car or not car.nativeComponents
      or not sensor or sensor.count==0 then return end
  local hybrid=car.vehicleDef and car.vehicleDef.hybrid
  return hybrid and (hybrid.closureHinges or hybrid.doorHinges)
end
-- Resting contact: use the rotating convex sensor hull's actual lower corners.
-- A contact can only alter the owned hinge's angular state, not integrate a
-- second six-degree-of-freedom rigid body.
function M.ground(c,car,pose,sensor,offset,dt)
  local hinges=eligible(c,car,sensor)
  if not hinges or not pose or not pose.pos then return 0 end
  local n=0
  for id,p in pairs(c.parts) do
    local entry,hinge=sensor.parts[id],hinges[id]
    if entry and hinge and not p.latched then
      local damaged=(car._hybridDamage or {})[id]==true
      local box=sensors.worldBox(entry,hinge,p.angle/rad,pose,offset,damaged)
      local hx,hy,hz,ax,ay,az=pivotAndAxis(hinge,pose,offset)
      if box and hx then
        -- Lowest corners are enough for flat/undulating ground support.
        local lowest,second=1e9,1e9
        local first,other
        for i=0,7 do
          local x,y,z=worldCorner(box,i)
          if z<lowest then second,other=lowest,first;lowest,first=z,i
          elseif z<second then second,other=z,i end
        end
        -- Choose the strongest contact once. Sequential corrections from two
        -- corners made the hinge alternate between discrete target angles.
        local correction,weight,peakIncoming=0,0,0
        for j=1,2 do
          local idx=j==1 and first or other
          if idx~=nil then
            local x,y,z=worldCorner(box,idx)
            local floor=height(x,y,z)
            if floor and z-floor<0.055 and z-floor> -0.65 then
              local rx,ry=x-hx,y-hy
              -- Height sensitivity to the hinge angle at this contact.
              local slope=ax*ry-ay*rx
              local gap=z-floor
              if abs(slope)>0.075 then
                local v=pose.moveSpeed
                local contactVel=(v and v.z*50 or 0)+slope*p.omega
                if contactVel<0.02 or gap< -0.002 then
                  local denom=slope*slope+0.15
                  -- Incoming motion generates an angular impulse; resting
                  -- penetration generates velocity bias, not a position snap.
                  local impact=contactVel<0 and -0.68*contactVel*slope/denom or 0
                  local bias=gap<0 and -gap*slope/denom*0.25/dt or 0
                  local candidate=clamp(impact+bias,-2.4,2.4)
                  local priority=max(-gap,0)+max(-contactVel,0)*dt
                  if priority>weight then
                    correction,weight=candidate,priority
                    peakIncoming=max(0,-contactVel)
                  end
                  n=n+1
                end
              end
            end
          end
        end
        if weight>0 then
          -- Resting penetration may repeatedly apply a strong velocity bias.
          -- That must NOT erode a hinge merely because a car is leaning on it.
          if peakIncoming>3.5 and abs(correction)>0.95 then
            strain(p,(abs(correction)-0.95)*min(2,(peakIncoming-3.5)*0.4))
          end
          -- The hinge remains the sole angle integrator. Bound how quickly
          -- sustained contacts may change omega to avoid visible jerks.
          p.omega=clamp(p.omega+clamp(correction,-18*dt,18*dt),-4.2,4.2)
          p.sleeping=false
          p.restSeconds=0
        end
      end
    end
  end
  return n
end
-- External worker contact impulses are already collision-solved against the
-- chassis. Attribute the part of the impulse falling on an open panel to its
-- existing hinge. The chassis solver remains the only chassis-force owner.
function M.impacts(c,car,pose,sensor,offset,rows)
  local hinges=eligible(c,car,sensor)
  if not hinges or not pose or not rows then return 0 end
  local n=0
  for i=1,#rows do
    local row=rows[i]
    local x,y,z,ix,iy,iz=row[1],row[2],row[3],row[4],row[5],row[6]
    if x and ix then
      local chosen,chosenTorque,nearest=nil,0,0.22
      for id,p in pairs(c.parts) do
        local hinge,entry=hinges[id],sensor.parts[id]
        if hinge and entry and not p.latched then
          local damaged=(car._hybridDamage or {})[id]==true
          local box=sensors.worldBox(entry,hinge,p.angle/rad,pose,offset,damaged)
          if box then
            local dx,dy,dz=x-box.center.x,y-box.center.y,z-box.center.z
            local e=box.halfExtents
            local ox=max(0,abs(dx*box.x.x+dy*box.x.y+dz*box.x.z)-e[1])
            local oy=max(0,abs(dx*box.y.x+dy*box.y.y+dz*box.y.z)-e[2])
            local oz=max(0,abs(dx*box.z.x+dy*box.z.y+dz*box.z.z)-e[3])
            local dist=sqrt(ox*ox+oy*oy+oz*oz)
            if dist<nearest then
              local hx,hy,hz,ax,ay,az=pivotAndAxis(hinge,pose,offset)
              if hx then
                local rx,ry,rz=x-hx,y-hy,z-hz
                local tx,ty,tz=ry*iz-rz*iy,rz*ix-rx*iz,rx*iy-ry*ix
                chosen,chosenTorque,nearest=p,tx*ax+ty*ay+tz*az,dist
              end
            end
          end
        end
      end
      if chosen then
        -- Engine impulses are N*s, hinge inertia is dimensionless in this
        -- existing normalized solver. Convert at this one physics boundary.
        local impulseOmega=chosenTorque*0.0015/chosen.inertia
        if abs(impulseOmega)>0.65 then strain(chosen,(abs(impulseOmega)-0.65)*1.5) end
        chosen.omega=clamp(chosen.omega+impulseOmega,-4.2,4.2)
        chosen.sleeping=false;chosen.restSeconds=0
        n=n+1
      end
    end
  end
  return n
end

-- Attached panels are hinge-owned shapes. This sampler reports other-vehicle
-- penetration to the existing hinge; it never integrates an extra rigid body.
local function closestOnBox(box,x,y,z)
  local dx,dy,dz=x-box.center.x,y-box.center.y,z-box.center.z
  local e=box.halfExtents
  local u=dx*box.x.x+dy*box.x.y+dz*box.x.z
  local v=dx*box.y.x+dy*box.y.y+dz*box.y.z
  local w=dx*box.z.x+dy*box.z.y+dz*box.z.z
  local cu,cv,cw=clamp(u,-e[1],e[1]),clamp(v,-e[2],e[2]),clamp(w,-e[3],e[3])
  local px=box.center.x+cu*box.x.x+cv*box.y.x+cw*box.z.x
  local py=box.center.y+cu*box.x.y+cv*box.y.y+cw*box.z.y
  local pz=box.center.z+cu*box.x.z+cv*box.y.z+cw*box.z.z
  local nx,ny,nz=px-x,py-y,pz-z
  local d2=nx*nx+ny*ny+nz*nz
  if d2>1e-10 then
    local d=sqrt(d2)
    return px,py,pz,nx/d,ny/d,nz/d,d
  end
  -- When a node/sphere centre is inside the panel box, use the nearest face.
  local a,b,c=e[1]-abs(u),e[2]-abs(v),e[3]-abs(w)
  local bx,by,bz,depth
  if a<=b and a<=c then
    local sign=u>=0 and 1 or -1
    bx,by,bz=box.x.x*sign,box.x.y*sign,box.x.z*sign;depth=a
  elseif b<=c then
    local sign=v>=0 and 1 or -1
    bx,by,bz=box.y.x*sign,box.y.y*sign,box.y.z*sign;depth=b
  else
    local sign=w>=0 and 1 or -1
    bx,by,bz=box.z.x*sign,box.z.y*sign,box.z.z*sign;depth=c
  end
  return px,py,pz,bx,by,bz,-depth
end

local function applyVehicleContact(p,hinge,pose,offset,box,x,y,z,radius,dt)
  local px,py,pz,nx,ny,nz,dist=closestOnBox(box,x,y,z)
  local depth=radius-dist
  if depth<=0 or depth>0.75 then return nil end
  local hx,hy,hz,ax,ay,az=pivotAndAxis(hinge,pose,offset)
  if not hx then return nil end
  local rx,ry,rz=px-hx,py-hy,pz-hz
  local cx,cy,cz=ay*rz-az*ry,az*rx-ax*rz,ax*ry-ay*rx
  local leverage=cx*nx+cy*ny+cz*nz
  if abs(leverage)<0.07 then return nil end
  local v=pose.moveSpeed
  local vx,vy,vz=v and v.x*50 or 0,v and v.y*50 or 0,v and v.z*50 or 0
  local closing=nx*vx+ny*vy+nz*vz+leverage*p.omega
  -- The correction is a velocity bias. closureDynamics is the sole angle owner.
  local bias=min(1.7,depth*6)
  local delta=(bias-min(0,closing))*leverage/(leverage*leverage+0.25)
  if abs(delta)<0.0001 then return nil end
  return delta
end

-- Oriented-box SAT: three face axes from each box and nine edge crosses.
-- Returns the shallowest penetration axis directed from native box to panel.
local function boxOverlap(a,b)
  local dx,dy,dz=a.center.x-b.center.x,a.center.y-b.center.y,a.center.z-b.center.z
  local best=math.huge
  local nx,ny,nz
  local function test(x,y,z)
    local l2=x*x+y*y+z*z
    if l2<1e-10 then return true end -- Parallel edges have no separating cross axis.
    local inv=1/sqrt(l2)
    x,y,z=x*inv,y*inv,z*inv
    local distance=abs(dx*x+dy*y+dz*z)
    local ra=0
    local rb=0
    for i=1,3 do
      local v=i==1 and a.x or (i==2 and a.y or a.z)
      ra=ra+a.halfExtents[i]*abs(x*v.x+y*v.y+z*v.z)
      v=i==1 and b.x or (i==2 and b.y or b.z)
      rb=rb+b.halfExtents[i]*abs(x*v.x+y*v.y+z*v.z)
    end
    local overlap=ra+rb-distance
    if overlap<=0 then return false end
    if overlap<best then
      local sign=(dx*x+dy*y+dz*z)>=0 and 1 or -1
      best,nx,ny,nz=overlap,x*sign,y*sign,z*sign
    end
    return true
  end
  for i=1,3 do
    local v=i==1 and a.x or (i==2 and a.y or a.z)
    if not test(v.x,v.y,v.z) then return nil end
    v=i==1 and b.x or (i==2 and b.y or b.z)
    if not test(v.x,v.y,v.z) then return nil end
  end
  for i=1,3 do
    local u=i==1 and a.x or (i==2 and a.y or a.z)
    for j=1,3 do
      local v=j==1 and b.x or (j==2 and b.y or b.z)
      if not test(u.y*v.z-u.z*v.y,u.z*v.x-u.x*v.z,u.x*v.y-u.y*v.x) then return nil end
    end
  end
  return best,nx,ny,nz
end

local function applyAtlasBoxContact(p,hinge,pose,offset,box,other,dt)
  local depth,nx,ny,nz=boxOverlap(box,other)
  if not depth or depth>0.75 then return nil end
  local hx,hy,hz,ax,ay,az=pivotAndAxis(hinge,pose,offset)
  if not hx then return nil end
  -- Contact is on the closure nearest the Atlas box, not its centre.
  local px,py,pz=closestOnBox(box,other.center.x,other.center.y,other.center.z)
  local rx,ry,rz=px-hx,py-hy,pz-hz
  local cx,cy,cz=ay*rz-az*ry,az*rx-ax*rz,ax*ry-ay*rx
  local leverage=cx*nx+cy*ny+cz*nz
  if abs(leverage)<0.07 then return nil end
  local v=pose.moveSpeed
  local vx,vy,vz=v and v.x*50 or 0,v and v.y*50 or 0,v and v.z*50 or 0
  local closing=nx*vx+ny*vy+nz*vz+leverage*p.omega
  local bias=min(1.7,depth*6)
  local delta=(bias-min(0,closing))*leverage/(leverage*leverage+0.25)
  return abs(delta)>=0.0001 and delta
end

-- Sample only released panels, with a narrow vehicle broadphase and at 10 Hz.
-- Native nodes are read in the same world frame used by native fire attachment.
function M.vehicles(c,car,pose,sensor,offset,dt,ownId)
  local hinges=eligible(c,car,sensor)
  if not hinges or not pose or not pose.pos then return 0 end
  c.vehicleContactClock=(c.vehicleContactClock or 0)+dt
  if c.vehicleContactClock<0.1 then return 0 end
  local interval=c.vehicleContactClock
  c.vehicleContactClock=0
  local panels={}
  for id,p in pairs(c.parts) do
    local hinge,entry=hinges[id],sensor.parts[id]
    if hinge and entry and not p.latched then
      local damaged=car._hybridDamage and car._hybridDamage[id]==true
      local box=sensors.worldBox(entry,hinge,p.angle/rad,pose,offset,damaged)
      if box then panels[#panels+1]={p=p,hinge=hinge,box=box,delta=0} end
    end
  end
  if #panels==0 then return 0 end
  local hits=0
  local function sample(x,y,z,r)
    for i=1,#panels do
      local panel=panels[i]
      local box=panel.box
      local dx,dy,dz=x-box.center.x,y-box.center.y,z-box.center.z
      if dx*dx+dy*dy+dz*dz<25 then
        local delta=applyVehicleContact(panel.p,panel.hinge,pose,offset,box,x,y,z,r,interval)
        if delta then
          -- Aggregate all nodes/spheres for one hinge contact response.
          if abs(delta)>abs(panel.delta) then panel.delta=delta end
          hits=hits+1
        end
      end
    end
  end
  -- Reuse the Atlas collision bridge's current native rigid-box snapshots.
  -- Native node polling is not an accurate collision surface and is retired.
  local atlasBridge=require('envTraffic/bridge/playerAtlasCollision')
  local natives=atlasBridge.getClosureContactBoxes()
  local other={center={x=0,y=0,z=0},x={x=0,y=0,z=0},
    y={x=0,y=0,z=0},z={x=0,y=0,z=0},halfExtents={0,0,0}}
  for j=1,#natives do
    local sample=natives[j]
    local dx,dy,dz=sample.x-pose.pos.x,sample.y-pose.pos.y,sample.z-pose.pos.z
    if dx*dx+dy*dy+dz*dz<400 then
      for k=1,#sample.shape do
        local b=sample.shape[k]
        local bx=sample.x+sample.rx*b[1]+sample.fx*b[2]+sample.ux*b[3]
        local by=sample.y+sample.ry*b[1]+sample.fy*b[2]+sample.uy*b[3]
        local bz=sample.z+sample.rz*b[1]+sample.fz*b[2]+sample.uz*b[3]
        other.center.x,other.center.y,other.center.z=bx,by,bz
        other.x.x,other.x.y,other.x.z=sample.rx,sample.ry,sample.rz
        other.y.x,other.y.y,other.y.z=sample.fx,sample.fy,sample.fz
        other.z.x,other.z.y,other.z.z=sample.ux,sample.uy,sample.uz
        other.halfExtents[1],other.halfExtents[2],other.halfExtents[3]=b[4],b[5],b[6]
        for i=1,#panels do
          local panel=panels[i]
          local c=panel.box.center
          local ux,uy,uz=bx-c.x,by-c.y,bz-c.z
          if ux*ux+uy*uy+uz*uz<64 then
            local delta=applyAtlasBoxContact(panel.p,panel.hinge,pose,offset,panel.box,other,interval)
            if delta then
              if abs(delta)>abs(panel.delta) then panel.delta=delta end
              hits=hits+1
            end
          end
        end
      end
    end
  end
  -- Read-only collision target access. Do not call getCollisionBridgeState():
  -- that advances the collision transaction serial on some GELua vehicles.
  local registry=require('envTraffic/manual/geLuaRegistry')
  registry.each(function(e)
    if e.id~=ownId and e.instance.getDestructionVfxTarget then
      local st,shape=e.instance.getDestructionVfxTarget()
      if st and st.pos and shape and shape.spheres then
        local dx,dy,dz=st.pos.x-pose.pos.x,st.pos.y-pose.pos.y,st.pos.z-pose.pos.z
        if dx*dx+dy*dy+dz*dz<400 then
          for i=1,#shape.spheres do
            local sp=shape.spheres[i]
            local x=st.pos.x+st.right.x*sp[1]+st.forward.x*sp[2]+st.up.x*sp[3]
            local y=st.pos.y+st.right.y*sp[1]+st.forward.y*sp[2]+st.up.y*sp[3]
            local z=st.pos.z+st.right.z*sp[1]+st.forward.z*sp[2]+st.up.z*sp[3]
            sample(x,y,z,sp[4])
          end
        end
      end
    end
  end)
  for i=1,#panels do
    local panel=panels[i]
    if panel.delta~=0 then
      local p=panel.p
      if abs(panel.delta)>0.85 then strain(p,(abs(panel.delta)-0.85)*0.65) end
      p.omega=clamp(p.omega+clamp(panel.delta,-5*interval,5*interval),-4.2,4.2)
      p.sleeping=false
      p.restSeconds=0
    end
  end
  return hits
end
return M
