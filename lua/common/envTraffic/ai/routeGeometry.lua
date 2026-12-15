-- Ordinary lane-to-lane trajectory geometry.
local M={}
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local function clamp(v,lo,hi) return max(lo,min(hi,v)) end
local function newPoint(x,y,z) return {x=x,y=y,z=z} end
-- Sample clipped lane-to-lane connectors without changing graph ownership.
-- Samples retain local graph indices for route ownership.
local function makeDriveGeometry(path,profile)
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
  local compounds={}
  local compoundEnd=0
  local i=2
  while i<n-1 do
    local a,b,c,d=path[i-1],path[i],path[i+1],path[i+2]
    if c.flowJunction and b.flowJunction then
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
            if originalFits then
              compounds[i]=curve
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

function M.build(path,profile)
  local drive,count=makeDriveGeometry(path,profile)
  if drive then return finishDrivePath(path,drive,count) end
end
return M
