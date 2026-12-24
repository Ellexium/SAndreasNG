-- Shared authored chassis contact mathematics, independent of VLUA worker lifecycle.
-- Work buffers and profiling counters are provided by the caller; no per-pair allocation.
local M={}
local abs,sqrt,min,max=math.abs,math.sqrt,math.min,math.max
local envelope=require("envTraffic/physics/predictiveEnvelope")
function M.applyImpulse(s,jx,jy,jz,rx,ry,rz,im,it)
  im=im or 1/max(1,s.mass)
  it=it or 1/max(1,s.turnMass)
  local v,t=s.moveSpeed,s.turnSpeed
  v.x=v.x+jx*im;v.y=v.y+jy*im;v.z=v.z+jz*im
  local ax,ay,az=(ry*jz-rz*jy)*it,(rz*jx-rx*jz)*it,(rx*jy-ry*jx)*it
  if s.propLimit then
    local scale=s.propLimit(t.x*50,t.y*50,t.z*50,ax*50,ay*50,az*50,s.propSpinLimit,math.huge)
    ax,ay,az=ax*scale,ay*scale,az*scale
  end
  t.x=t.x+ax;t.y=t.y+ay;t.z=t.z+az
  -- Preserve the impulse PER CONTACT (normal + friction), not PER BOX.
  -- A summed box impulse loses its application point and collision torque.
  -- The reusable row is created once for each selected Atlas contact.
  local row=s._atlasContactRow
  if row then
    -- GTA impulse units -> SI N*s, as in V250. Do not retune magnitudes here.
    row[2]=row[2]+jx*50;row[3]=row[3]+jy*50;row[4]=row[4]+jz*50
  end
end

function M.chassisContact(a,b)
  local sa,sb=a.state,b.state
  local ac,bc=a.car,b.car
  local az,bz=sa.pos.z,sb.pos.z
  if abs(bz-az)>=ac.halfHeight+bc.halfHeight then return nil,1 end

  local afx,afy=sa.forward.x,sa.forward.y
  local bfx,bfy=sb.forward.x,sb.forward.y
  local fal=sqrt(afx*afx+afy*afy);local fbl=sqrt(bfx*bfx+bfy*bfy)
  if fal<0.01 or fbl<0.01 then return nil,2 end
  afx,afy=afx/fal,afy/fal;bfx,bfy=bfx/fbl,bfy/fbl
  local arx,ary=afy,-afx
  local brx,bry=bfy,-bfx
  local aF=(ac.frontExtent+ac.rearExtent)*0.5
  local bF=(bc.frontExtent+bc.rearExtent)*0.5
  local aOffset=(ac.frontExtent-ac.rearExtent)*0.5
  local bOffset=(bc.frontExtent-bc.rearExtent)*0.5
  local ax=sa.pos.x+afx*aOffset;local ay=sa.pos.y+afy*aOffset
  local bx=sb.pos.x+bfx*bOffset;local by=sb.pos.y+bfy*bOffset
  local dx,dy=bx-ax,by-ay
  local bestDepth=1e12
  local nx,ny=0,0
  for k=1,4 do
    local x,y
    if k==1 then x,y=arx,ary
    elseif k==2 then x,y=afx,afy
    elseif k==3 then x,y=brx,bry
    else x,y=bfx,bfy end
    local proj=dx*x+dy*y
    local ra=ac.halfWidth*abs(x*arx+y*ary)+aF*abs(x*afx+y*afy)
    local rb=bc.halfWidth*abs(x*brx+y*bry)+bF*abs(x*bfx+y*bfy)
    local penetration=ra+rb-abs(proj)
    if penetration<=0 then return nil,2 end
    if penetration<bestDepth then
      bestDepth=penetration
      if proj>=0 then nx,ny=x,y else nx,ny=-x,-y end
    end
  end
  -- Test the vertical separating axis as well. For a simple first pass,
  -- only horizontal car-to-car contacts are resolved; stacked roofs and
  -- overlapping highway levels must not create an upward launching impulse.
  local zDepth=ac.halfHeight+bc.halfHeight-abs(bz-az)
  if zDepth < bestDepth*0.7 then return nil,3 end
  return nx,ny,bestDepth, (ax+bx)*0.5, (ay+by)*0.5, (az+bz)*0.5
end

-- Return the reused manifold, rejection classification, and projected-normal count.
function M.manifold(a,b,manifold,colPhysics)
  if a.car.collision and b.car.collision then
    local count=colPhysics.contacts(a.car.collision,b.car.collision,manifold)
    local usable,projectedCount=0,0
    for i=1,count do
      local c=manifold[i]
      local nx,ny,nz,projected=colPhysics.groundedLateralNormal(a,b,c[1],c[2],c[3])
      if nx then
        usable=usable+1
        if usable~=i then manifold[i],manifold[usable]=manifold[usable],manifold[i] end
        local slot=manifold[usable]
        slot[1],slot[2],slot[3]=nx,ny,nz
        if projected then projectedCount=projectedCount+1 end
      end
    end
    return usable,true,nil,projectedCount,count
  end
  local nx,ny,depth,cx,cy,cz=M.chassisContact(a,b)
  if nx then
    local c=manifold[1]
    if not c then c={};manifold[1]=c end
    c[1],c[2],c[3],c[4],c[5],c[6],c[7]=nx,ny,0,depth,cx,cy,cz
    return 1,false
  end
  return 0,false,ny
end

function M.updatePredictionBounds(job,enabled,seconds,scale,curve)
  if job._parkedCollisionFrozen then return end
  local s=job.state;local p=s.pos;local r=job.car.collisionRadius
  local dx,dy,dz=0,0,0
  if enabled then
    local v=s.moveSpeed
    local factor=envelope.saSweepFactor(v.x,v.y,v.z,seconds,scale,curve)
    dx,dy,dz=v.x*factor,v.y*factor,v.z*factor
  end
  job._pairDx,job._pairDy,job._pairDz=dx,dy,dz
  job._pairMinX=min(p.x,p.x+dx)-r;job._pairMaxX=max(p.x,p.x+dx)+r
  job._pairMinY=min(p.y,p.y+dy)-r;job._pairMaxY=max(p.y,p.y+dy)+r
  job._pairMinZ=min(p.z,p.z+dz)-r;job._pairMaxZ=max(p.z,p.z+dz)+r
end

function M.pairBoundsIntersect(a,b)
  return a._pairMinX<=b._pairMaxX and b._pairMinX<=a._pairMaxX and
    a._pairMinY<=b._pairMaxY and b._pairMinY<=a._pairMaxY and
    a._pairMinZ<=b._pairMaxZ and b._pairMinZ<=a._pairMaxZ
end

function M.sortX(order,count,p,predictive)
  for i=2,count do
    local current=order[i]
    local x=predictive and current._pairMinX or current.state.pos.x
    local k=i-1
    while k>=1 and (predictive and order[k]._pairMinX or order[k].state.pos.x)>x do
      order[k+1]=order[k];k=k-1
      if p then p.chInsertionMoves=p.chInsertionMoves+1 end
    end
    order[k+1]=current
  end
end

function M.sweepX(order,count,p,counters,resolvePair,predictive)
  local tickPairs=0
  for i=1,count-1 do
    local a=order[i];local pa=a.state.pos;local ar=a.car.collisionRadius
    for k=i+1,count do
      local b=order[k];local pb=b.state.pos
      local range=ar+b.car.collisionRadius
      if p then p.chPairsX=p.chPairsX+1;tickPairs=tickPairs+1 end
      if (predictive and b._pairMinX>a._pairMaxX) or (not predictive and pb.x-pa.x>range) then
        if p then p.chSweepBreaks=p.chSweepBreaks+1 end
        break
      end
      if not (a._parkedCollisionFrozen and b._parkedCollisionFrozen and
          not a.sleepWakeRequested and not b.sleepWakeRequested) and
        ((predictive and M.pairBoundsIntersect(a,b)) or
        (not predictive and abs(pb.y-pa.y)<=range and abs(pb.z-pa.z)<=
          ((a.car.collision and ar or a.car.halfHeight)+(b.car.collision and b.car.collisionRadius or b.car.halfHeight)))) then
        counters.tested=counters.tested+1
        if p then p.chPairsYZ=p.chPairsYZ+1;p.chSATTests=p.chSATTests+1 end
        resolvePair(a,b)
      end
    end
  end
  return tickPairs
end

return M
