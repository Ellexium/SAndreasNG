-- Pure trajectory geometry. GE precomputes footprint variants at population creation;
-- the worker only assembles prepared blocks or ordinary fillets.
local M={}
local drivingProfile=require('envTraffic/ai/drivingProfile')
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local function clamp(v,lo,hi) return max(lo,min(hi,v)) end
local function newPoint(x,y,z) return {x=x,y=y,z=z} end
-- Local road envelopes are graph estimates. Signed opposingSide is authored
-- by GE only for a known single lane in each direction, never guessed from yaw.
local function footprintRoads(path,first,last)
  local roads,opposed={},false
  for j=max(1,first),min(#path-1,last) do
    local a,b=path[j],path[j+1]
    if a.roadPos and b.roadPos then
      local dx,dy=b.roadPos.x-a.roadPos.x,b.roadPos.y-a.roadPos.y
      local len=sqrt(dx*dx+dy*dy)
      if len>0.01 then
        local side=a.opposingSide or 0
        roads[#roads+1]={x=a.roadPos.x,y=a.roadPos.y,tx=dx/len,ty=dy/len,len=len,r=a.radius,dr=b.radius-a.radius,side=side}
        opposed=opposed or side~=0
      end
    end
  end
  return roads,opposed
end

local function pointClearance(roads,x,y)
  local gap,intrusion=math.huge,0
  for _,r in ipairs(roads) do
    local rx,ry=x-r.x,y-r.y
    local along=rx*r.tx+ry*r.ty
    local cross=rx*r.ty-ry*r.tx
    local q=clamp(along,0,r.len)
    local radius=r.r+r.dr*q/r.len
    gap=min(gap,sqrt((along-q)^2+cross^2)-radius)
    if r.side~=0 and along>=0 and along<=r.len and abs(cross)<=radius+0.5 then
      intrusion=max(intrusion,0.20-cross*r.side)
    end
  end
  return gap,intrusion
end

local function measureFootprint(roads,profile,x,y,fx,fy)
  local peak,total,off,wheelOff=0,0,0,0
  for axle=-1,1,2 do
    local f=axle==1 and profile.frontExtent or -profile.rearExtent
    local wf=axle==1 and profile.frontAxle or profile.rearAxle
    local track=axle==1 and profile.frontTrack or profile.rearTrack
    for lateral=-1,1,2 do
      local w=lateral*profile.halfWidth
      local gap,intrusion=pointClearance(roads,x+fx*f+fy*w,y+fy*f-fx*w)
      peak=max(peak,intrusion);total=total+intrusion;off=max(off,gap)
      w=lateral*track
      local wheelGap=pointClearance(roads,x+fx*wf+fy*w,y+fy*wf-fx*w)
      wheelOff=max(wheelOff,wheelGap)
    end
  end
  return peak,total,off,wheelOff
end

-- Sample clipped lane-to-lane connectors without changing graph ownership.
-- Samples retain local graph indices, remapped when prepared blocks are assembled.
local function makeDriveGeometry(path,profile,optimize,problemTurns)
  local n=#path
  local originalArc={0}
  for i=2,n do
    local a,b=path[i-1].pos,path[i].pos
    local dx,dy=b.x-a.x,b.y-a.y
    originalArc[i]=originalArc[i-1]+sqrt(dx*dx+dy*dy)
  end
  local function onGraph(meters)
    local lo,hi=1,n-1
    while lo<hi do
      local mid=math.floor((lo+hi)*0.5)
      if originalArc[mid+1]<meters then lo=mid+1 else hi=mid end
    end
    local edge=lo
    local a,b=path[edge].pos,path[edge+1].pos
    local len=originalArc[edge+1]-originalArc[edge]
    local t=len>0.01 and clamp((meters-originalArc[edge])/len,0,1) or 1
    return a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t,a.z+(b.z-a.z)*t,edge+1
  end
  -- Closely spaced same-sign junction turns often describe a single road
  -- opening rather than two physical steering events. Reserve one continuous
  -- tangent connector across that opening before ordinary fillets are clipped.
  local function makeCurve(index,entry,exit,ix,iy,ox,oy,h1,h2)
    local x0,y0,z0=onGraph(entry)
    local x3,y3,z3=onGraph(exit)
    return {index=index,entry=entry,exit=exit,x0=x0,y0=y0,z0=z0,
      x1=x0+ix*h1,y1=y0+iy*h1,x2=x3-ox*h2,y2=y3-oy*h2,x3=x3,y3=y3,z3=z3}
  end
  -- Sample body orientation using the same axle-offset curvature model as
  -- drivingProfile.prepare. Reject new curves outside the steering lock.
  local optimizeTurn
  if optimize then
  optimizeTurn=function(base,first,last,emin,emax,xmin,xmax,entryVertex,exitVertex,ix,iy,ox,oy,ratio)
    if emax<=emin or xmax<=xmin then return end
    local roads,opposed=footprintRoads(path,first-1,last)
    if not opposed then return end
    local samples={}
    local function measure(c)
      local peak,total,off,steer,wheelOff=0,0,0,0,0
      for j=0,24 do
        local t=j/24;local u=1-t
        local x=u*u*u*c.x0+3*u*u*t*c.x1+3*u*t*t*c.x2+t*t*t*c.x3
        local y=u*u*u*c.y0+3*u*u*t*c.y1+3*u*t*t*c.y2+t*t*t*c.y3
        local dx=3*(u*u*(c.x1-c.x0)+2*u*t*(c.x2-c.x1)+t*t*(c.x3-c.x2))
        local dy=3*(u*u*(c.y1-c.y0)+2*u*t*(c.y2-c.y1)+t*t*(c.y3-c.y2))
        local ddx=6*(u*(c.x2-2*c.x1+c.x0)+t*(c.x3-2*c.x2+c.x1))
        local ddy=6*(u*(c.y2-2*c.y1+c.y0)+t*(c.y3-2*c.y2+c.y1))
        local len=sqrt(dx*dx+dy*dy)
        if len<0.01 then return math.huge,math.huge,math.huge,math.huge,math.huge end
        local k=(dx*ddy-dy*ddx)/(len^3)
        local offset=clamp(profile.pivot*k,-0.85,0.85)
        local angle=abs(math.atan(profile.wheelbase*k/sqrt(1-offset*offset)))
        steer=max(steer,angle*profile.invLock)
        if steer>1 then return math.huge,math.huge,math.huge,math.huge,steer end
        local cs=sqrt(1-offset*offset)
        local fx,fy=(dx*cs-dy*offset)/len,(dx*offset+dy*cs)/len
        local index=j*4+1
        samples[index],samples[index+1],samples[index+2],samples[index+3]=x,y,fx,fy
      end
      for j=1,97,4 do
        local p,t,o,w=measureFootprint(roads,profile,samples[j],samples[j+1],samples[j+2],samples[j+3])
        local distance=0
        if j>1 then distance=sqrt((samples[j]-samples[j-4])^2+(samples[j+1]-samples[j-3])^2) end
        peak=max(peak,p);total=total+t*distance;off=max(off,o);wheelOff=max(wheelOff,w)
      end
      return peak,total,wheelOff,off,steer
    end
    local bestPeak,bestTotal,bestWheel,bestOff,bestSteer=measure(base)
    local best=bestSteer<=1 and base or nil
    if best and bestPeak==0 then return best end
    -- Compare opposing clearance before estimated shoulder use. Graph radii
    -- do not establish whether the shoulder is physically traversable.
    local subdivisions=optimize==2 and 8 or 6
    local handles=optimize==2 and 6 or 4
    for e=0,subdivisions do for x=0,subdivisions do
      local entry=emin+(emax-emin)*e/subdivisions
      local exit=xmin+(xmax-xmin)*x/subdivisions
      for h=0,handles do for k=0,handles do
        local c=makeCurve(base.index,entry,exit,ix,iy,ox,oy,
          (entryVertex-entry)*ratio*(0.75+h*0.5/handles),(exit-exitVertex)*ratio*(0.75+k*0.5/handles))
        local peak,total,wheel,off,steer=measure(c)
        if steer<=1 and (not best or peak<bestPeak or (peak==bestPeak and
            (total<bestTotal or (total==bestTotal and (wheel<bestWheel or (wheel==bestWheel and
            (off<bestOff or (off==bestOff and steer<bestSteer)))))))) then
          best,bestPeak,bestTotal,bestWheel,bestOff,bestSteer=c,peak,total,wheel,off,steer
        end
      end end
    end end
    return best
  end
  end
  local compounds={}
  local compoundEnd=0
  local i=2
  while i<n-1 do
    local a,b,c,d=path[i-1],path[i],path[i+1],path[i+2]
    if c.flowJunction and (b.flowJunction or (optimize and (problemTurns[i] or problemTurns[i+1]))) then
      local ix,iy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
      local mx,my=c.pos.x-b.pos.x,c.pos.y-b.pos.y
      local ox,oy=d.pos.x-c.pos.x,d.pos.y-c.pos.y
      local il,ml,ol=sqrt(ix*ix+iy*iy),sqrt(mx*mx+my*my),sqrt(ox*ox+oy*oy)
      if il>1 and ml>1 and ml<12 and ol>1 then
        ix,iy,mx,my,ox,oy=ix/il,iy/il,mx/ml,my/ml,ox/ol,oy/ol
        local first,second=ix*my-iy*mx,mx*oy-my*ox
        local cross,dot=ix*oy-iy*ox,ix*ox+iy*oy
        if first*second>0.05 and abs(cross)>0.25 and dot> -0.80 then
          local dx,dy=c.pos.x-b.pos.x,c.pos.y-b.pos.y
          local t=(dx*oy-dy*ox)/cross
          local u=(dx*iy-dy*ix)/cross
          local theta=math.acos(clamp(dot,-1,1))
          local radius=sqrt(profile.minRadius^2+profile.pivot^2)
          local reach=max(radius*math.tan(theta*0.5)*1.14,t+1,1-u)
          local entry=originalArc[i]+t-reach
          local exit=originalArc[i+1]+u+reach
          local entryMin=max(originalArc[i-1]+0.5,compoundEnd+0.5)
          local entryMax=originalArc[i]-0.5
          local exitMin=originalArc[i+1]+0.5
          local exitMax=originalArc[i+2]-0.5
          if t>=0 and u<=0 and entryMax>entryMin and exitMax>exitMin then
            local ratio=4/3*math.tan(theta*0.25)/math.tan(theta*0.5)
            local e,x=clamp(entry,entryMin,entryMax),clamp(exit,exitMin,exitMax)
            local curve=makeCurve(i+1,e,x,ix,iy,ox,oy,ratio*(originalArc[i]+t-e),ratio*(x-originalArc[i+1]-u))
            local originalFits=entry>=entryMin and entry<=entryMax and exit>=exitMin and exit<=exitMax
            local optimized
            if optimize and (problemTurns[i] or problemTurns[i+1]) then
              optimized=optimizeTurn(curve,i-1,i+2,entryMin,entryMax,exitMin,exitMax,originalArc[i]+t,originalArc[i+1]+u,ix,iy,ox,oy,ratio)
            end
            if optimized or (b.flowJunction and originalFits) then
              compounds[i]=optimized or curve
              compoundEnd=compounds[i].exit
              i=i+1
            end
          end
        end
      end
    end
    i=i+1
  end
  local curves={}
  local previousEnd=0
  for i=2,n-1 do
    local compound=compounds[i]
    if compound and compound.entry>=previousEnd then
      curves[#curves+1]=compound;previousEnd=compound.exit
    elseif not compounds[i-1] then
      compounds[i]=nil -- an uninstalled compound must not suppress its second bend
      local a,b,c=path[i-1],path[i],path[i+1]
      if a.pos and c.pos then
        local ix,iy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
        local ox,oy=c.pos.x-b.pos.x,c.pos.y-b.pos.y
        local il,ol=sqrt(ix*ix+iy*iy),sqrt(ox*ox+oy*oy)
        if il>1 and ol>1 then
          ix,iy=ix/il,iy/il;ox,oy=ox/ol,oy/ol
          local dot=ix*ox+iy*oy
          -- No connectors for straight passages or near U-turns.
          if dot<(b.flowJunction and 0.90 or 0.96) and dot> -0.72 then
            -- The incoming junction graph edge may be short because a separate
            -- split node is close to the main junction. Crucially, the entry
            -- distance is NOT clamped to 44% of that one graph edge as in SR11.
            -- Use cross-road half-width to start at the actual road opening.
            local crossHalf=max(2.5,tonumber(b.radius) or 3.5, min(tonumber(c.radius) or 3.5,8.0)*0.85)
            local turnSize=sqrt(max(0,1-dot))*0.85+0.35
            local wantedIn=clamp((crossHalf*1.32+2.0)*turnSize,4.4,17.0)
            local wantedOut=clamp((crossHalf*0.85+1.0)*turnSize,3.0,12.0)
            local at=originalArc[i]
            local theta=math.acos(clamp(dot,-1,1))
            -- A nearby NON-CONFLICTING SPLIT is frequently the map author's
            -- last graph marker at the physical mouth of a side road. If the
            -- previous marked node is on a near-straight incoming approach,
            -- use it as a preferred turn-entry landmark (with nose lead).
            -- Some maps have no such node: the road-width estimate remains.
            if a.flowJunction and i>=3 then
              local before=path[i-2].pos
              local px,py=a.pos.x-before.x,a.pos.y-before.y
              local pl=sqrt(px*px+py*py)
              local splitGap=at-originalArc[i-1]
              if pl>1 and splitGap>2.5 and splitGap<18
                  and (px*ix+py*iy)/pl>0.91 then
                wantedIn=clamp(splitGap+1.8,max(4.4,wantedIn*0.56),wantedIn*1.1)
              end
            end
            -- Keep connectors disjoint, and leave an approach to another turn.
            -- Never cut across a preceding/following bend. A marked junction
            -- may extend through straight split nodes at the road mouth.
            -- The path is at the chassis origin, not the rear axle. Allow
            -- a longer entry/exit for a vehicle whose lock cannot fit the
            -- nominal fillet, within the existing road-opening scale.
            if b.flowJunction then
              local originRadius=sqrt(profile.minRadius^2+profile.pivot^2)
              local needed=originRadius*math.tan(theta*0.5)*1.10
              local reach=min(needed,17.0,crossHalf*2.3+2.0)
              wantedIn=max(wantedIn,reach);wantedOut=max(wantedOut,reach)
            end
            local availableIn,availableOut=il,ol
            if b.flowJunction then
              for j=i-2,1,-1 do
                local p,q=path[j].pos,path[j+1].pos
                local dx,dy=q.x-p.x,q.y-p.y
                local len=sqrt(dx*dx+dy*dy)
                if len<0.01 or (dx*ix+dy*iy)/len<0.985 then break end
                availableIn=availableIn+len
                if availableIn>=wantedIn then break end
              end
              for j=i+1,n-1 do
                local p,q=path[j].pos,path[j+1].pos
                local dx,dy=q.x-p.x,q.y-p.y
                local len=sqrt(dx*dx+dy*dy)
                if len<0.01 or (dx*ox+dy*oy)/len<0.985 then break end
                availableOut=availableOut+len
                if availableOut>=wantedIn then break end
              end
            else
              wantedIn=min(wantedIn,il*0.44)
              wantedOut=min(wantedOut,ol*0.44)
            end
            local reach=min(wantedIn,max(wantedOut,wantedIn*0.80),availableIn*0.92,availableOut*0.92)
            local entry=max(previousEnd+0.5,at-reach,0)
            local exit=min(originalArc[n],at+reach,compounds[i+1] and compounds[i+1].entry-0.5 or originalArc[n])
            if exit>entry+3 and at>entry+1 and exit>at+1 then
              local ex,ey,ez=onGraph(entry)
              local xx,xy,xz=onGraph(exit)
              -- Circular-fillet Bezier handles; endpoints stay on the assigned
              -- lane and handles stay inside their incoming/outgoing tangents.
              local ratio=4/3*math.tan(theta*0.25)/math.tan(theta*0.5)
              local c1len=(at-entry)*ratio
              local c2len=(exit-at)*ratio
              local curve={index=i,entry=entry,exit=exit,
                x0=ex,y0=ey,z0=ez,x1=ex+ix*c1len,y1=ey+iy*c1len,
                x2=xx-ox*c2len,y2=xy-oy*c2len,x3=xx,y3=xy,z3=xz}
              if optimize and problemTurns[i] then
                curve=optimizeTurn(curve,i-1,i+1,max(previousEnd+0.5,at-il*0.92),at-1,
                  at+1,min(at+ol*0.92,compounds[i+1] and compounds[i+1].entry-0.5 or originalArc[n]),at,at,ix,iy,ox,oy,ratio) or curve
              end
              curves[#curves+1]=curve
              previousEnd=curve.exit
            end
          end
        end
      end
    end
  end
  local drive={}
  local function append(x,y,z,nav,corner)
    local last=drive[#drive]
    if last and (x-last.pos.x)^2+(y-last.pos.y)^2<0.0001 then
      last.navIndex=max(last.navIndex,nav);last.corner=last.corner or corner
      return
    end
    if last then
      local p=last.pos
      local dx,dy=x-p.x,y-p.y
      local pieces=math.ceil(sqrt(dx*dx+dy*dy)/3.0)
      for j=1,pieces-1 do
        local t=j/pieces
        drive[#drive+1]={pos=newPoint(p.x+dx*t,p.y+dy*t,p.z+(z-p.z)*t),navIndex=nav,corner=false}
      end
    end
    drive[#drive+1]={pos=newPoint(x,y,z),navIndex=nav,corner=corner}
  end
  local graphCursor=2
  local function appendGraph(startMeters,endMeters)
    if endMeters<=startMeters+0.0001 then return end
    while graphCursor<n and originalArc[graphCursor]<=startMeters+0.001 do graphCursor=graphCursor+1 end
    while graphCursor<n and originalArc[graphCursor]<endMeters-0.001 do
      local p=path[graphCursor].pos
      append(p.x,p.y,p.z,graphCursor,false)
      graphCursor=graphCursor+1
    end
    local x,y,z,nav=onGraph(endMeters)
    append(x,y,z,nav,false)
  end
  local first=path[1].pos
  append(first.x,first.y,first.z,2,false)
  local cursor=0
  for j=1,#curves do
    local c=curves[j]
    appendGraph(cursor,c.entry)
    -- ~1 m spatial steps around the turn; only a fixed, bounded allocation
    -- when installing the route, never inside update() or presentation.
    local chord=sqrt((c.x3-c.x0)^2+(c.y3-c.y0)^2)
    local steps=math.floor(clamp(chord*1.5,8,18))
    for k=1,steps do
      local t=k/steps;local u=1-t
      local x=u*u*u*c.x0+3*u*u*t*c.x1+3*u*t*t*c.x2+t*t*t*c.x3
      local y=u*u*u*c.y0+3*u*u*t*c.y1+3*u*t*t*c.y2+t*t*t*c.y3
      local z=c.z0+(c.z3-c.z0)*t
      -- Retain junction ownership until the body enters the departure lane.
      append(x,y,z,t<0.80 and c.index or c.index+1,true)
    end
    cursor=c.exit
  end
  appendGraph(cursor,originalArc[n])
  if #drive<2 then return nil end
  return drive,#curves
end

-- Offer a more outward legal departure target to the same curve builder.
-- Never change the assigned graph path or shift into another travel lane.
local function departurePath(path,profile)
  local shifted={}
  for i,p in ipairs(path) do shifted[i]=p end
  for i=2,#path-1 do
    local a,b,c=path[i-1],path[i],path[i+1]
    local side=b.opposingSide or 0
    if b.flowJunction and side~=0 and a.roadPos and b.roadPos and c.roadPos then
      local ix,iy=b.roadPos.x-a.roadPos.x,b.roadPos.y-a.roadPos.y
      local ox,oy=c.roadPos.x-b.roadPos.x,c.roadPos.y-b.roadPos.y
      local il,ol=sqrt(ix*ix+iy*iy),sqrt(ox*ox+oy*oy)
      if il>1 and ol>1 and (ix*ox+iy*oy)/(il*ol)<0.90 then
        local distance=0
        for j=i,#path-1 do
          local p,q=path[j],path[j+1]
          if p.opposingSide~=side or distance>=24 or (j>i and p.flowJunction) then break end
          local dx,dy=q.roadPos.x-p.roadPos.x,q.roadPos.y-p.roadPos.y
          local len=sqrt(dx*dx+dy*dy)
          if len<0.01 then break end
          local rx,ry=dy/len*side,-dx/len*side
          local lateral=(p.pos.x-p.roadPos.x)*rx+(p.pos.y-p.roadPos.y)*ry
          local available=max(0,min(p.radius,q.radius)-profile.halfWidth-0.10-lateral)
          local reserve=min(0.30,available)*clamp((24-distance)/12,0,1)
          if reserve>0.01 then
            local copy={};for k,v in pairs(p) do copy[k]=v end
            copy.pos=newPoint(p.pos.x+rx*reserve,p.pos.y+ry*reserve,p.pos.z)
            shifted[j]=copy
          end
          distance=distance+len
        end
      end
    end
  end
  return shifted
end

-- Evaluate the prepared body orientation, including the straight samples
-- adjacent to each junction. The comparison is per junction, never a global
-- average that can hide a new opposing-lane intrusion elsewhere on a route.
local function turnFootprints(path,drive,profile)
  local results={}
  for i=2,#path-1 do
    local a,b=path[i-1],path[i]
    if b.flowJunction and ((a.opposingSide or 0)~=0 or (b.opposingSide or 0)~=0) then
      local roads=footprintRoads(path,i-3,i+3)
      local peak,total,off,wheelOff,steer=0,0,0,0,0
      for j,p in ipairs(drive) do
        if p.navIndex>=i-1 and p.navIndex<=i+2 then
          local intrusion,exposure,bodyGap,wheelGap=measureFootprint(roads,profile,p.pos.x,p.pos.y,p.bodyTx,p.bodyTy)
          peak=max(peak,intrusion);total=total+exposure*(p.length or 0);off=max(off,bodyGap);wheelOff=max(wheelOff,wheelGap)
          if j>1 and j<#drive then
            local before,after=drive[j-1],drive[j+1]
            local dx,dy=after.pos.x-before.pos.x,after.pos.y-before.pos.y
            local chord=sqrt(dx*dx+dy*dy)
            if chord>0.01 then
              local k=2*(before.tx*p.ty-before.ty*p.tx)/chord
              if before.tx*p.tx+before.ty*p.ty<0.6 and not p.corner then k=max(abs(k),1/profile.minRadius) end
              local offset=clamp(profile.pivot*k,-0.85,0.85)
              steer=max(steer,abs(math.atan(profile.wheelbase*k/sqrt(1-offset*offset)))*profile.invLock)
            end
          end
        end
      end
      results[i]={peak=peak,total=total,off=off,wheelOff=wheelOff,steer=steer}
    end
  end
  return results
end


local function finishDrivePath(path,drive,curveCount)
  local n=#path
  local arc={0}
  for i=2,#drive do
    local a,b=drive[i-1].pos,drive[i].pos
    local dx,dy=b.x-a.x,b.y-a.y
    arc[i]=arc[i-1]+sqrt(dx*dx+dy*dy)
  end
  path._drivePath=drive
  path._arcMeters=arc -- all worker-local route meters are driving meters
  path._driveCurveCount=curveCount
  -- Index real route turns once at installation. Degree-three junction markers
  -- alone are insufficient: straight-through travel must stay unsignaled.
  local turns={}
  for i=2,n-1 do
    local a,b,c=path[i-1],path[i],path[i+1]
    if b.flowJunction and a.pos and b.pos and c.pos then
      local ix,iy=b.pos.x-a.pos.x,b.pos.y-a.pos.y
      local ox,oy=c.pos.x-b.pos.x,c.pos.y-b.pos.y
      local il,ol=sqrt(ix*ix+iy*iy),sqrt(ox*ox+oy*oy)
      if il>1 and ol>1 then
        local dot=(ix*ox+iy*oy)/(il*ol)
        local cross=(ix*oy-iy*ox)/(il*ol)
        -- At least ~30 degrees of intentional turn, excluding near-U-turn
        -- junction connectors whose signaling policy is map-dependent.
        if dot<0.86 and dot> -0.80 and abs(cross)>0.49 then
          local anchor,bestD2=nil,math.huge
          for j=1,#drive-1 do
            local p,q=drive[j],drive[j+1]
            if (p.navIndex>=i-1 and p.navIndex<=i+1)
                or (q.navIndex>=i-1 and q.navIndex<=i+1) then
              local dx,dy=q.pos.x-p.pos.x,q.pos.y-p.pos.y
              local length2=dx*dx+dy*dy
              local t=length2>1e-6 and clamp(
                ((b.pos.x-p.pos.x)*dx+(b.pos.y-p.pos.y)*dy)/length2,0,1) or 0
              local ex,ey=b.pos.x-p.pos.x-dx*t,b.pos.y-p.pos.y-dy*t
              local d2=ex*ex+ey*ey
              if d2<bestD2 then
                bestD2=d2
                anchor=arc[j]+t*(arc[j+1]-arc[j])
              end
            end
          end
          if anchor then turns[#turns+1]={meters=anchor,side=cross>0 and 2 or 1} end
        end
      end
    end
  end
  path._indicatorTurns=turns
  return drive
end

local function makeDrivePath(path,profile,optimize,problemTurns)
  local drive,count=makeDriveGeometry(path,profile,optimize,problemTurns)
  if drive then return finishDrivePath(path,drive,count) end
end

local function optimizePath(path,profile)
  local cruise=13.5
  local changed=false
  local drive=makeDrivePath(path,profile,false)
  if not drive then return end
  local arc,turns,count=path._arcMeters,path._indicatorTurns,path._driveCurveCount
  drivingProfile.prepare(drive,arc,path,profile,cruise)
  local baseline=turnFootprints(path,drive,profile)
  local problemTurns={}
  for i,old in pairs(baseline) do if old.peak>0.25 then problemTurns[i]=true end end
  if next(problemTurns) then
    local alternative=departurePath(path,profile)
    local bestPeak,bestTotal,bestWheel,bestOff=0,0,0,0
    for _,old in pairs(baseline) do
      bestPeak=bestPeak+old.peak;bestTotal=bestTotal+old.total
      bestWheel=bestWheel+old.wheelOff;bestOff=bestOff+old.off
    end
    for variant=1,3 do
      local candidate=makeDrivePath(alternative,profile,variant>1 and variant-1 or false,problemTurns)
      if candidate then
        drivingProfile.prepare(candidate,alternative._arcMeters,path,profile,cruise)
        local comparison=turnFootprints(path,candidate,profile)
        local valid,improved=true,false
        local peak,total,wheel,off=0,0,0,0
        for i,old in pairs(baseline) do
          local new=comparison[i]
          if new.peak>old.peak+0.025 or new.steer>max(1,old.steer)+0.025 then valid=false;break end
          improved=improved or new.peak<old.peak-0.05 or (new.peak<=old.peak and new.total<old.total-0.05)
          peak=peak+new.peak;total=total+new.total
          wheel=wheel+new.wheelOff;off=off+new.off
        end
        if valid and improved and (peak<bestPeak or (peak==bestPeak and
            (total<bestTotal or (total==bestTotal and (wheel<bestWheel or
            (wheel==bestWheel and off<bestOff)))))) then
          changed=true
          drive,arc,turns,count=candidate,alternative._arcMeters,alternative._indicatorTurns,alternative._driveCurveCount
          bestPeak,bestTotal,bestWheel,bestOff=peak,total,wheel,off
          if variant==2 then break end -- coarse compound already improved clearance
        end
      end
    end
  end
  path._drivePath,path._arcMeters,path._indicatorTurns,path._driveCurveCount=drive,arc,turns,count
  if changed then return drive,path._driveCurveCount end
end

-- A 36 m lane chord gives an ordinary fillet (17 m maximum reach) room on
-- either side of the seam. Midpoints are rebuilt from the same wire coordinates.
local SEAM_LENGTH2=36*36
local function nextSeam(path,lo)
  for i=lo+1,#path-1 do
    local a,b=path[i].pos,path[i+1].pos
    local dx,dy=b.x-a.x,b.y-a.y
    if dx*dx+dy*dy>=SEAM_LENGTH2 then return i end
  end
  return #path
end
local function bounds(path,lo,hi)
  return max(1,lo),min(#path,hi+1),lo>0,hi<#path
end
local function midpoint(a,b)
  local p,q=a.pos,b.pos
  local road
  if a.roadPos and b.roadPos then
    local u,v=a.roadPos,b.roadPos
    road=newPoint((u.x+v.x)*0.5,(u.y+v.y)*0.5,(u.z+v.z)*0.5)
  end
  return {pos=newPoint((p.x+q.x)*0.5,(p.y+q.y)*0.5,(p.z+q.z)*0.5),
    roadPos=road,radius=(a.radius+b.radius)*0.5,link=a.link,opposingSide=a.opposingSide,flowJunction=false}
end
local function slice(path,lo,hi)
  local first,last,sm,em=bounds(path,lo,hi)
  local out={}
  for i=first,last do out[#out+1]=path[i] end
  if sm then out[1]=midpoint(path[first],path[first+1]) end
  if em then out[#out]=midpoint(path[last-1],path[last]) end
  return out,first-1
end

-- Only geometry inputs participate. Grip, cruise and braking are applied
-- to the assembled route in the worker's existing speed-envelope pass.
function M.profileKey(p)
  return string.format('%.17g|%.17g|%.17g|%.17g|%.17g|%.17g|%.17g|%.17g|%.17g|%.17g',
    p.wheelbase,p.pivot,p.lock,p.frontExtent,p.rearExtent,p.halfWidth,p.frontAxle,p.rearAxle,p.frontTrack,p.rearTrack)
end
local function bucket(group,path,first,create)
  local p=path[first].pos
  local column=group[p.x]
  if not column then
    if not create then return end
    column={};group[p.x]=column
  end
  local row=column[p.y]
  if not row and create then row={};column[p.y]=row end
  return row
end
local function lookup(group,path,lo,hi)
  local first,last,sm,em=bounds(path,lo,hi)
  local candidates=bucket(group,path,first,false)
  if not candidates then return end
  for _,entry in ipairs(candidates) do
    local keys=entry[3]
    if sm==entry[1] and em==entry[2] and #keys==last-first+1 then
      local match=true
      for i=first,last do
        local p=path[i];local q=keys[i-first+1];local v,r=p.pos,p.roadPos
        if not r or v.x~=q[1] or v.y~=q[2] or v.z~=q[3] or r.x~=q[4] or r.y~=q[5]
            or p.radius~=q[6] or (p.flowJunction and 1 or 0)~=q[7] or (p.opposingSide or 0)~=q[8] then
          match=false;break
        end
      end
      if match then return entry end
    end
  end
end

-- GE only. Cache failed candidates during this batch as well, then publish
-- only the improved geometry. Never called by the worker route installer.
function M.precompute(library,path,profile,key)
  local group=library[key]
  if not group then group={};library[key]=group end
  local tested,improved=0,0
  local lo=0
  while lo<#path do
    local hi=nextSeam(path,lo)
    local first,last,sm,em=bounds(path,lo,hi)
    local eligible=false
    for i=first+1,last-1 do
      if path[i].flowJunction and ((path[i-1].opposingSide or 0)~=0 or (path[i].opposingSide or 0)~=0) then
        eligible=true;break
      end
    end
    if eligible and not lookup(group,path,lo,hi) then
      local keys={}
      for i=first,last do
        local p=path[i];local r=p.roadPos
        if not r then keys=nil;break end
        keys[#keys+1]={p.pos.x,p.pos.y,p.pos.z,r.x,r.y,p.radius,p.flowJunction and 1 or 0,p.opposingSide or 0}
      end
      if keys then
        local drive,count=optimizePath(slice(path,lo,hi),profile)
        local rows=false
        tested=tested+1
        if drive then
          rows={}
          for i,p in ipairs(drive) do rows[i]={p.pos.x,p.pos.y,p.pos.z,p.navIndex,p.corner and 1 or 0} end
          improved=improved+1
        end
        local candidates=bucket(group,path,first,true)
        candidates[#candidates+1]={sm,em,keys,rows,count or 0}
      end
    end
    lo=hi
  end
  return tested,improved
end

local library={}
function M.clearLibrary() library={} end
function M.installLibrary(key,entries)
  local group=library[key]
  if not group then group={};library[key]=group end
  for _,entry in ipairs(entries) do
    local p=entry[3][1]
    local column=group[p[1]]
    if not column then column={};group[p[1]]=column end
    local row=column[p[2]]
    if not row then row={};column[p[2]]=row end
    row[#row+1]=entry
  end
end

-- Worker installation: no footprint evaluation, departure variant, candidate
-- generation or cache fill. Missing geometry takes the ordinary curve path.
function M.build(path,profile,road)
  if road and next(library) then
    local key=profile._turnLibraryKey
    if not key then key=M.profileKey(profile);profile._turnLibraryKey=key end
    local group=library[key]
    if group then
      local drive,curveCount,cursor=nil,0,0
      local function gap(lo,hi)
        if lo==hi then return end
        local segment,offset=slice(path,lo,hi)
        local samples,count=makeDriveGeometry(segment,profile,false)
        if not samples then return end
        for i=#drive>0 and 2 or 1,#samples do
          local p=samples[i];p.navIndex=p.navIndex+offset
          drive[#drive+1]=p
        end
        curveCount=curveCount+count
      end
      local lo=0
      while lo<#path do
        local hi=nextSeam(path,lo)
        local entry=lookup(group,path,lo,hi)
        if entry then
          drive=drive or {}
          gap(cursor,lo)
          local offset=max(1,lo)-1
          local rows=entry[4]
          for i=#drive>0 and 2 or 1,#rows do
            local p=rows[i]
            drive[#drive+1]={pos=newPoint(p[1],p[2],p[3]),navIndex=p[4]+offset,corner=p[5]==1}
          end
          curveCount=curveCount+entry[5]
          cursor=hi
        end
        lo=hi
      end
      if drive then
        gap(cursor,#path)
        return finishDrivePath(path,drive,curveCount)
      end
    end
  end
  return makeDrivePath(path,profile,false)
end
function M._installStartupTiming(C)
  C.bind('turnPrewarm.geometry.optimizePath',optimizePath,function(f) optimizePath=f end)
end
return M
