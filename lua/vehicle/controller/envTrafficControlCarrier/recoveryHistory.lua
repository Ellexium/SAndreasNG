-- Logical history is checkpointed in GE; native recovery borrows one live deque.
-- No native function is replaced. The public input gate protects handoffs.
local M={}
local dequeue=require('dequeue')
local target,owner,lease,live
local refs,indices={},{}
local first,last=1,0
local clock=0
local function resetMirror()
  refs,indices={},{};first,last=1,0
end
local function row(p)
  local a,f,u=p.pos,p.dirFront,p.dirUp
  return string.format('{%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g}',a.x,a.y,a.z,f.x,f.y,f.z,u.x,u.y,u.z)
end
local function point(a)
  return {pos=vec3(a[1],a[2],a[3]),dirFront=vec3(a[4],a[5],a[6]),dirUp=vec3(a[7],a[8],a[9])}
end
-- Native deque operations are append-right, drop-left and rewind-right.
-- Find the retained suffix boundary by point identity, then send only edits.
local function publish(resetDrop)
  if not owner or not lease then return end
  local n=live:length()
  if not resetDrop and n==last-first+1 and (n==0 or live:peek_right()==refs[last]) then return end
  local fresh={}
  local retained=n
  while retained>0 and not indices[live:peek_right()] do
    fresh[#fresh+1]=live:pop_right();retained=retained-1
  end
  local oldLast=retained>0 and indices[live:peek_right()] or first-1
  local oldFirst=oldLast-retained+1
  local drop=retained>0 and oldFirst-first or last-first+1
  for i=first,first+drop-1 do indices[refs[i]]=nil;refs[i]=nil end
  for i=oldLast+1,last do
    if refs[i] then indices[refs[i]]=nil;refs[i]=nil end
  end
  first=oldFirst;last=oldLast
  local rows={}
  for i=#fresh,1,-1 do
    local p=fresh[i];live:push_right(p);last=last+1;refs[last]=p;indices[p]=last
    rows[#rows+1]=string.format('%q',row(p))
  end
  obj:queueGameEngineLua(string.format('if envTraffic then envTraffic._vluaControlCarrierRecoveryHistory(%d,%d,%d,%d,%d,{%s}) end',
    obj:getID(),owner,lease,resetDrop or drop,retained,table.concat(rows,',')))
end
-- Keep the owned reference even if native clear/deserialization swaps M.recoveryPoints.
function M.guard()
  if not owner or recovery.recoveryPoints==live then return false end
  recovery.cancelRecoveringPreview()
  recovery.recoveryPoints=live
  recovery.recoveryHooksOnly=false
  return true
end
function M.select(id,force)
  if not force and target==id then return end
  if owner then
    M.guard();recovery.cancelRecoveringPreview();publish()
  else
    recovery.cancelRecoveringPreview()
  end
  owner,lease,live=nil,nil,nil
  target=id;clock=0;resetMirror()
  recovery.recoveryPoints=dequeue.new()
  recovery.homePoint=nil
  recovery.recoveryHooksOnly=id~=nil or force==true
end
function M.activate(id,epoch,rows,seed,priorCarrier,priorEpoch)
  if target~=id then return false end
  if owner==id and lease==epoch then M.guard();return true end
  local resetDrop
  if owner==id and priorCarrier==obj:getID() and priorEpoch==lease then
    M.guard()
    -- Same actor after a native reset: retain the live deque and preview.
    -- GE supplies its last checkpoint as the baseline only for a fresh lease.
    resetMirror()
    -- Atomically replace the old GE checkpoint with the retained live contents.
    resetDrop=#rows
  else
    recovery.cancelRecoveringPreview()
    live=dequeue.new();resetMirror()
    for i=1,#rows do
      local p=point(rows[i]);live:push_right(p);refs[i]=p;indices[p]=i
    end
    last=#rows
    recovery.recoveryPoints=live
  end
  owner=id;lease=epoch;clock=0
  if live:is_empty() then live:push_right(point(seed)) end
  recovery.recoveryHooksOnly=false
  publish(resetDrop)
  return true
end
function M.forget(id)
  if target~=id then return end
  owner,lease,live=nil,nil,nil
  M.select(nil,true)
end
function M.active() return owner~=nil end
function M.tick(dt)
  if not owner then return end
  clock=clock+dt
  if clock>=0.2 then clock=clock%0.2;publish() end
end
function M.reset()
  if owner then M.guard();publish() end
end
return M
