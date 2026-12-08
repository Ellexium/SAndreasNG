local M={enabled=false}
local colors
function M.set(value) M.enabled=value end
local function palette()
  if not colors then colors={route=ColorF(.1,.7,1,1),goal=ColorF(1,.8,.15,1),target=ColorF(.8,.3,1,1),clear=ColorF(.2,1,.35,.65),hit=ColorF(1,.2,.1,1),bounds=ColorF(1,.55,.2,.65)} end
  return colors
end
function M.ray(trace,x,y,z,dx,dy,dz,reach,d)
  local i=#trace+1
  trace[i]={x,y,z,dx,dy,dz,reach,d}
end
function M.drawRays(trace)
  if not trace then return end
  local c=palette()
  for _,r in ipairs(trace) do
    local d=r[8] or r[7]
    local p=vec3(r[1],r[2],r[3]);local q=vec3(r[1]+r[4]*d,r[2]+r[5]*d,r[3]+r[6]*d)
    local hit=d<r[7]
    debugDrawer:drawLine(p,q,hit and c.hit or c.clear,1)
    if hit then debugDrawer:drawSphere(q,.25,c.hit) end
  end
end
function M.drawJob(job,p,target)
  local c=palette();local a=vec3(p.x,p.y,p.z+.4)
  if target then debugDrawer:drawLine(a,vec3(target.x,target.y,target.z+.4),c.target,1) end
  if job.goal then
    local q=job.goal;debugDrawer:drawLine(a,vec3(q.x,q.y,q.z),c.goal,3)
    debugDrawer:drawSphere(vec3(q.x,q.y,q.z),.65,c.goal)
  end
  if job.road and job.path then
    for i=math.max(1,job.index-1),math.min(#job.path-1,job.index+24) do
      local u,v=job.path[i].pos,job.path[i+1].pos
      debugDrawer:drawLine(vec3(u.x,u.y,u.z+.5),vec3(v.x,v.y,v.z+.5),c.route,3)
    end
  end
  debugDrawer:drawText(a,job.label..(job.actorClass=='helicopter' and '' or ' | '..(job.road and (job.path and job.index<=#job.path and 'ROAD' or 'NO ROUTE / DIRECT') or 'DIRECT')) ..(job.reverseX and ' | REVERSE' or ''),c.goal)
  M.drawRays(job.trace)
end
function M.roof(samples,x,y,z)
  if z then samples[#samples+1]={x,y,z} end
end
function M.drawFlightRoute(n,p)
  local c=palette()
  if n.samples then
    for _,q in ipairs(n.samples) do debugDrawer:drawSphere(vec3(q[1],q[2],q[3]),.6,c.clear) end
  end
  if n.guide.x then
    local q=n.guide
    debugDrawer:drawLine(vec3(p.x,p.y,p.z),vec3(q.x,q.y,q.z),c.route,2)
    debugDrawer:drawSphere(vec3(q.x,q.y,q.z),.8,c.goal)
  end
end
function M.rotor(center,r,f,radius)
  local c=palette();local last
  for i=0,16 do
    local angle=i*math.pi/8
    local x,y=math.cos(angle)*radius,math.sin(angle)*radius
    local p=vec3(center.x+r.x*x+f.x*y,center.y+r.y*x+f.y*y,center.z+r.z*x+f.z*y)
    if last then debugDrawer:drawLine(last,p,c.bounds,2) end
    last=p
  end
end
function M.box(center,right,forward,up,w,l,h,color)
  local c=color or palette().bounds;local pts={}
  for i=0,7 do
    local x=i%2==0 and -w or w;local y=math.floor(i/2)%2==0 and -l or l;local z=i<4 and -h or h
    pts[i+1]=vec3(center.x+right.x*x+forward.x*y+up.x*z,center.y+right.y*x+forward.y*y+up.y*z,center.z+right.z*x+forward.z*y+up.z*z)
  end
  for i=0,7 do
    if i%2==0 then debugDrawer:drawLine(pts[i+1],pts[i+2],c,1) end
    if math.floor(i/2)%2==0 then debugDrawer:drawLine(pts[i+1],pts[i+3],c,1) end
    if i<4 then debugDrawer:drawLine(pts[i+1],pts[i+5],c,1) end
  end
end
return M
