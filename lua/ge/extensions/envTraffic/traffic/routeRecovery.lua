-- SR28: Event-only navigation recovery classification and failure watchdog.
-- Not an AI/physics hot path. No road queries, mesh writes or recurring IPC.
local M={}
function M.kind(code,blocker)
  return code==2 and blocker and 'detour' or 'continuation'
end
function M.atEnd(car)
  local a=car.ai
  local path=a.path
  if not path or #path<2 or a.pathIndex<#path then return false end
  local p,q=car.state.pos,path[#path].pos
  local dx,dy=p.x-q.x,p.y-q.y
  return a.workerStatusCode==22 or (a.lastAllowedSpeed<0.4 and dx*dx+dy*dy<=36)
end
function M.failed(car,now,pos,kind,reason)
  if kind~='continuation' or not car or not pos then return nil end
  local w=car._routeRecoveryWatch
  if not w then
    w={since=now,x=pos.x,y=pos.y,failures=0}
    car._routeRecoveryWatch=w
  end
  local dx,dy=pos.x-w.x,pos.y-w.y
  if dx*dx+dy*dy>2.25 then
    w.since=now;w.x=pos.x;w.y=pos.y;w.failures=0;w.rescueReady=nil
  end
  w.failures=w.failures+1
  w.lastReason=reason or 'continuation_failed'
  w.lastAt=now
  w.rescueReady=w.failures>=4 and now-w.since>=20 or nil
  return w
end
function M.reset(car)
  if car then car._routeRecoveryWatch=nil end
end
function M.ready(car)
  local w=car and car._routeRecoveryWatch
  return w and w.rescueReady==true
end
return M
