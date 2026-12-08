-- Shared aircraft-style farthest-point silhouette sampling for rigid debris.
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
return M
