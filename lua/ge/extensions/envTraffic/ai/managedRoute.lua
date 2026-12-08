local M={}
local driver=require('envTraffic/ai/driver')
local min,max,sqrt=math.min,math.max,math.sqrt
local budget=1
function M.beginTick() budget=1 end
local function distanceSq(a,b) return (a.x-b.x)^2+(a.y-b.y)^2 end
function M.waypoint(job,p,target,speed,width)
  local d=distanceSq(p,target)
  if job.road then
    if d< 35^2 then job.road=nil;job.path=nil;job.repath=nil;return end
  elseif d> 60^2 then job.road=true
  else return end
  job.repath=max(0,(job.repath or 0)-.1)
  local path=job.path
  local moved=not job.routeTarget or distanceSq(job.routeTarget,target)>35^2
  local offRoute=false
  if path and job.index>1 and job.index<=#path then
    local a,b=path[job.index-1].pos,path[job.index].pos
    local x,y=b.x-a.x,b.y-a.y
    local l=x*x+y*y
    local t=l>0 and max(0,min(1,((p.x-a.x)*x+(p.y-a.y)*y)/l)) or 0
    offRoute=(p.x-a.x-x*t)^2+(p.y-a.y-y*t)^2>60^2
  end
  if budget>0 and job.repath==0 and (not path or moved or offRoute or job.index>#path) then
    budget=budget-1;job.repath=1.5
    local data=map and map.getMap()
    if not data or not data.nodes or not next(data.nodes) then job.path=nil;return end
    local previous=path and path[job.index] and path[job.index].pos
    path=driver.buildTargetRoute(p,target,width)
    job.path=path;job.index=1;job.routeTarget={x=target.x,y=target.y}
    if path and #path>1 then
      local u,v=path[1].pos,path[2].pos
      if (p.x-u.x)*(v.x-u.x)+(p.y-u.y)*(v.y-u.y)>0 then job.index=2 end
      -- Retain the current node when a moving target causes a replan on the same road.
      if previous and not offRoute then
        for j=job.index,#path do
          if distanceSq(previous,path[j].pos)<4 then job.index=j;break end
        end
      end
    end
  end
  if not path then return end
  local reach=max(3,min(9,speed*.25))
  local i=job.index
  while i<=#path do
    local q=path[i].pos
    local passed=false
    if i>1 then
      local prev=path[i-1].pos
      local x,y=q.x-prev.x,q.y-prev.y
      passed=(p.x-q.x)*x+(p.y-q.y)*y>0 and distanceSq(p,q)<(reach*2)^2
    end
    if distanceSq(p,q)>reach^2 and not passed then break end
    i=i+1
  end
  job.index=i
  if i<=#path then
    return path[i].pos,path[i+1] and path[i+1].pos
  end
end
return M
