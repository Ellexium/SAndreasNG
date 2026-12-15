local M={}
local sin,cos,pi,atan2,sqrt=math.sin,math.cos,math.pi,math.atan2,math.sqrt
local max,min,ceil=math.max,math.min,math.ceil
local tau=2*pi

-- Intersect the authored solid triangles with a circle outside the hub.
-- Merging occupied arcs avoids counting triangle corners, UV seams or duplicate faces as blades.
local function bladeArcs(triangles,radius)
  local arcs={}
  local rr=radius*radius
  for _,t in ipairs(triangles) do
    local angles={0,tau}
    for i=1,5,2 do
      local j=i==5 and 1 or i+2
      local x,y=t[i],t[i+1]
      local dx,dy=t[j]-x,t[j+1]-y
      local a=dx*dx+dy*dy
      if a>1e-16 then
        local b=x*dx+y*dy
        local d=b*b-a*(x*x+y*y-rr)
        if d>=0 then
          local q=sqrt(d)
          for _,s in ipairs({(-b-q)/a,(-b+q)/a}) do
            if s>=0 and s<=1 then
              local angle=atan2(y+s*dy,x+s*dx)%tau
              angles[#angles+1]=angle
              -- A projected edge-on blade still intersects at a point.
              arcs[#arcs+1]={angle,angle}
            end
          end
        end
      end
    end
    local ax,ay,bx,by,cx,cy=t[1],t[2],t[3],t[4],t[5],t[6]
    local area=(bx-ax)*(cy-ay)-(by-ay)*(cx-ax)
    if math.abs(area)>1e-12 then
      table.sort(angles)
      for i=1,#angles-1 do
        local lo,hi=angles[i],angles[i+1]
        local a=(lo+hi)*.5
        local x,y=radius*cos(a),radius*sin(a)
        local ab=(bx-ax)*(y-ay)-(by-ay)*(x-ax)
        local bc=(cx-bx)*(y-by)-(cy-by)*(x-bx)
        local ca=(ax-cx)*(y-cy)-(ay-cy)*(x-cx)
        if ab*area>=0 and bc*area>=0 and ca*area>=0 then
          arcs[#arcs+1]={lo,hi}
        end
      end
    end
  end
  table.sort(arcs,function(a,b) return a[1]<b[1] end)
  local merged={}
  -- Join sub-degree mesh seams, not the real gaps between blades.
  local seam=pi/180
  for _,arc in ipairs(arcs) do
    local last=merged[#merged]
    if last and arc[1]<=last[2]+seam then last[2]=max(last[2],arc[2])
    else merged[#merged+1]=arc end
  end
  local first,last=merged[1],merged[#merged]
  if #merged>1 and first[1]+tau-last[2]<=seam then
    last[2]=first[2]+tau
    table.remove(merged,1)
  end
  return merged
end

-- DAE positions use the same local frame as the rotor renderer. The tail
-- rotor is in Y/Z rather than X/Y. Empty blades mean a continuous disc,
-- never an invented two/four-blade model for blur-only geometry.
function M.fromMesh(parts,pivot,tail,blurOnly)
  local triangles,points={},{}
  local radius2,lo,hi=0,math.huge,-math.huge
  for _,part in ipairs(parts) do
    for _,sm in ipairs(part.submeshes) do
      local verts={}
      for i,v in ipairs(sm.verts) do
        local x,y,z=v.x-pivot.x,v.y-pivot.y,v.z-pivot.z
        if tail then x,y,z=y,z,x end
        verts[i]={x,y};points[#points+1]=verts[i]
        radius2=max(radius2,x*x+y*y);lo=min(lo,z);hi=max(hi,z)
      end
      if not blurOnly then
        for i=1,#sm.faces,3 do
          local a,b,c=verts[sm.faces[i].v+1],verts[sm.faces[i+1].v+1],verts[sm.faces[i+2].v+1]
          triangles[#triangles+1]={a[1],a[2],b[1],b[2],c[1],c[2]}
        end
      end
    end
  end
  local radius=sqrt(radius2)
  if radius<=.05 then return nil end
  local blades={}
  if not blurOnly then
    for _,arc in ipairs(bladeArcs(triangles,radius*.72)) do
      -- A continuous or broad fan has no resolved solid blade centerline.
      if arc[2]-arc[1]>=pi*.5 then blades={};break end
      blades[#blades+1]={(arc[1]+arc[2])*.5%tau,0}
    end
    for _,p in ipairs(points) do
      local best,extent=nil,0
      for _,blade in ipairs(blades) do
        local d=p[1]*cos(blade[1])+p[2]*sin(blade[1])
        if d>extent then best,extent=blade,d end
      end
      if best then best[2]=max(best[2],extent) end
    end
  end
  return {pivot=pivot,radius=radius,thickness=max(.03,(hi-lo)*.5),blades=blades}
end

function M.isDisc(spec,rpm)
  return rpm>=.33 or #spec.blades==0
end

local function push(out,x,y,z,r)
  out[#out+1]={x,y,z,r}
end

local function fullDisc(spec)
  if spec.disc then return spec.disc end
  local out={}
  local radius,p=spec.radius,spec.pivot
  local rings=max(1,ceil(radius/max(.58,radius/9)))
  local step=radius/rings
  local sr=min(radius,.62,max(.16,step*.80,spec.thickness))
  push(out,p.x,p.y,p.z,sr)
  local last=max(0,radius-sr)
  for j=1,rings do
    local rr=last*j/rings
    local count=max(6,ceil(tau*rr/(sr*1.40)))
    for k=0,count-1 do
      local a=k*tau/count
      push(out,p.x+cos(a)*rr,p.y+sin(a)*rr,p.z,sr)
    end
  end
  spec.disc=out
  return out
end

function M.build(spec,rpm,angle,tipGrid,tipSize)
  if not spec then return {} end
  if M.isDisc(spec,rpm) then return fullDisc(spec) end
  local p=spec.pivot
  local out={}
  local n=max(1,min(4,math.floor(tipGrid+.5)))
  local size=max(.15,min(1.5,tipSize))
  local gap=size/n
  local tipSphere=max(.07,gap*.74)
  for _,blade in ipairs(spec.blades) do
    local radius=blade[2]
    local count=max(4,ceil(radius/.45))
    local step=radius/count
    local sr=min(radius,.40,max(.12,step*.78,spec.thickness))
    local t=blade[1]-angle
    local cx,cy=cos(t),sin(t)
    for i=0,count-1 do
      local rr=min(radius-sr,i*step+sr)
      push(out,p.x+cx*rr,p.y+cy*rr,p.z,sr)
    end
    local tipRadius=max(0,radius-size*.5-tipSphere)
    for ix=1,n do
      local radial=(ix-(n+1)*.5)*gap
      for iy=1,n do
        local tangent=(iy-(n+1)*.5)*gap
        for iz=1,n do
          local h=(iz-(n+1)*.5)*gap
          local length=tipRadius+radial
          push(out,p.x+cx*length-cy*tangent,p.y+cy*length+cx*tangent,p.z+h,tipSphere)
        end
      end
    end
  end
  return out
end

-- Detached fragments retain the same authored blade directions, with the
-- existing cheaper six-sphere sampling per blade and local rotor-frame offsets.
function M.fragmentShapes(spec,tail)
  local r=spec.radius
  local sr=max(tail and .025 or .10,min(.42,max(spec.thickness*.8,r*.045)))
  local shapes={{type='sphere',offset={0,0,0},radius=max(tail and .04 or .18,sr*1.5)}}
  local function add(x,y,radius)
    shapes[#shapes+1]={type='sphere',offset=tail and {0,x,y} or {x,y,0},radius=radius}
  end
  if #spec.blades==0 then
    local p=spec.pivot
    for _,sp in ipairs(fullDisc(spec)) do add(sp[1]-p.x,sp[2]-p.y,sp[4]) end
  else
    for _,blade in ipairs(spec.blades) do
      local x,y=cos(blade[1]),sin(blade[1])
      for i=1,6 do local d=blade[2]*i/6;add(x*d,y*d,sr) end
    end
  end
  return shapes
end
return M
