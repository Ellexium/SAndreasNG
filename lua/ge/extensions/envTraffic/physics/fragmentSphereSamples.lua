-- Rigid component surface sampling from authored hulls and compiled body triangles.
-- Input points are local to the fragment's DAE frame; do not invert axes.
local M={}
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
function M.fromHullState(state,pivot)
  local points,seen={},{}
  for _,h in ipairs(state and state.hulls or {}) do
    for _,pt in ipairs(h.vertices or {}) do
      local x,y,z=pt[1],pt[2],pt[3]
      if type(x)=='number' and type(y)=='number' and type(z)=='number' then
        local key=string.format('%.3f:%.3f:%.3f',x,y,z)
        if not seen[key] then points[#points+1]={x=x,y=y,z=z};seen[key]=true end
      end
    end
  end
  if #points==0 and state and state.center then
    local c=state.center;local e=state.halfExtents or {.25,.25,.08}
    for sx=-1,1,2 do for sy=-1,1,2 do for sz=-1,1,2 do
      points[#points+1]={x=c[1]+sx*e[1],y=c[2]+sy*e[2],z=c[3]+sz*e[3]}
    end end end
  end
  if #points==0 then return nil end
  local minx,miny,minz=math.huge,math.huge,math.huge
  local maxx,maxy,maxz=-math.huge,-math.huge,-math.huge
  for _,p in ipairs(points) do
    minx=min(minx,p.x);miny=min(miny,p.y);minz=min(minz,p.z)
    maxx=max(maxx,p.x);maxy=max(maxy,p.y);maxz=max(maxz,p.z)
  end
  local cx,cy,cz=(minx+maxx)*.5,(miny+maxy)*.5,(minz+maxz)*.5
  local hx,hy,hz=max(.01,(maxx-minx)*.5),max(.01,(maxy-miny)*.5),max(.01,(maxz-minz)*.5)
  local thin=max(.03,min(hx,hy,hz)*2)
  local radius=max(.045,min(.18,thin*.60))
  -- Same farthest-point/minimum-distance coverage principle as the aircraft
  -- component generator, capped to 24 worker spheres per rigid fragment.
  local count=min(24,#points)
  local samples={}
  for _,p in ipairs(points) do
    p.used=false;p.minD=math.huge
    p.bias=1+.32*max(abs((p.x-cx)/hx),abs((p.y-cy)/hy),abs((p.z-cz)/hz))
  end
  for k=1,count do
    local pick,best=nil,-math.huge
    for i,p in ipairs(points) do
      if not p.used then
        local score=k==1 and ((p.x-cx)^2/hx^2+(p.y-cy)^2/hy^2+(p.z-cz)^2/hz^2) or p.minD*p.bias
        if score>best then pick,best=i,score end
      end
    end
    local pt=points[pick];pt.used=true
    samples[#samples+1]={x=pt.x,y=pt.y,z=pt.z,radius=radius}
    for _,q in ipairs(points) do
      if not q.used then
        local d=(q.x-pt.x)^2+(q.y-pt.y)^2+(q.z-pt.z)^2
        if d<q.minD then q.minD=d end
      end
    end
  end
  return samples
end
-- The body mesh has long triangles on flat panels. Sample their interiors, not
-- only the vertices. The spatial grid bounds density without a quadratic pass.
local chassisCache=setmetatable({},{__mode='k'})
local floor,ceil=math.floor,math.ceil
local function meshSamples(mesh,spacing,budget,originDrop)
  local cells,samples={},{}
  local radius=spacing*.90
  local function add(x,y,z)
    local ix,iy,iz=floor(x/spacing),floor(y/spacing),floor(z/spacing)
    local col=cells[ix]
    if not col then col={};cells[ix]=col end
    local row=col[iy]
    if not row then row={};col[iy]=row end
    local dx,dy,dz=x-(ix+.5)*spacing,y-(iy+.5)*spacing,z-(iz+.5)*spacing
    local d=dx*dx+dy*dy+dz*dz
    local sample=row[iz]
    if not sample then
      sample={-x,-y,z+originDrop,radius,d}
      row[iz]=sample
      samples[#samples+1]=sample
    elseif d<sample[5] then
      sample[1],sample[2],sample[3],sample[5]=-x,-y,z+originDrop,d
    end
  end
  for _,section in ipairs(mesh.sections) do
    if not section.manualOmit then
      local verts,faces=section.verts,section.faces
      for i=1,#faces,3 do
        local a,b,c=verts[faces[i].v+1],verts[faces[i+1].v+1],verts[faces[i+2].v+1]
        local bx,by,bz=b.x-a.x,b.y-a.y,b.z-a.z
        local cx,cy,cz=c.x-a.x,c.y-a.y,c.z-a.z
        local dx,dy,dz=c.x-b.x,c.y-b.y,c.z-b.z
        local n=max(1,ceil(sqrt(max(bx*bx+by*by+bz*bz,cx*cx+cy*cy+cz*cz,dx*dx+dy*dy+dz*dz))/(spacing*.6)))
        for u=0,n do
          local t=u/n
          for v=0,n-u do
            local q=v/n
            add(a.x+bx*t+cx*q,a.y+by*t+cy*q,a.z+bz*t+cz*q)
            if #samples>budget then return end
          end
        end
      end
    end
  end
  for _,sample in ipairs(samples) do sample[5]=nil end
  return samples
end
function M.chassis(data,originDrop)
  local byOrigin=chassisCache[data]
  if not byOrigin then byOrigin={};chassisCache[data]=byOrigin end
  local samples=byOrigin[originDrop]
  if samples then return samples end
  local spacing=.22
  repeat
    samples=meshSamples(data.body,spacing,512,originDrop)
    spacing=spacing*1.25
  until samples
  byOrigin[originDrop]=samples
  return samples
end
return M
