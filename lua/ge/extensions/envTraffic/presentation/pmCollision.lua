local M={active=false}
local pm=require('envTraffic/presentation/pmMaterialFirst')
local TAG='EnvTraffic.PMCollision'
local frame=0
local lastBegin
local transaction
local TIMEOUT=5

function M.cancel()
  transaction=nil
  M.active=false
  lastBegin=nil
  frame=0
end
local function finish(success,reason)
  local t=transaction
  transaction=nil
  M.active=false
  log(success and 'I' or 'E',TAG,reason..' baseline='..tostring(t.baseline)..' clean='..tostring(t.instances)..' PMs='..tostring(t.meshes))
end
local function restore(t,verified,reason)
  t.phase='restore'
  t.verified=verified
  t.reason=reason
  t.elapsed=0
end
function M.canSubmitMeshes() return transaction and transaction.phase=='restore' end
function M.meshesSubmitted(submitted,failed,skipped)
  local t=transaction
  finish(t.verified and failed==0,t.reason..' submitted='..submitted..' failed='..failed..' skipped='..skipped)
end

local function readEvents()
  local entries=Engine.getFrameLog()
  if not entries then return end
  for _,entry in ipairs(entries) do
    local source,line,stamp=entry[3],entry[4],entry[1]
    if source=='PhysicsPlugin' and line:find('Physics collision reloading',1,true)==1 then
      if not lastBegin or stamp>lastBegin then
        lastBegin=stamp
        local t=transaction
        if not t then
          t={phase='external'}
          transaction=t
        end
        if t.phase~='restore' then
          t.beginTime,t.elapsed=stamp,0
          t.instances,t.endTime,t.endFrame,t.physicsFrame=nil,nil,nil,nil
        end
      end
    else
      local t=transaction
      if t and t.phase~='restore' and t.beginTime and stamp>=t.beginTime then
        if source=='PhysicsPlugin' and line:find('Physics collision reloaded',1,true)==1 and not t.endTime then
          t.instances,t.endTime,t.endFrame=tonumber(line:match('(%d+) instances generated')),stamp,frame
          if t.phase=='external' then t.baseline=t.instances end
          M.active=true
        elseif source=='libbeamng.engine.staticCollision' and line:find('*** Loaded Static Collision',1,true)==1 and not t.physicsFrame then
          t.physicsFrame=frame
        end
      end
    end
  end
end
function M.onUpdate(dt,rebind)
  if not transaction and pm.count()==0 then return end
  frame=frame+1
  readEvents()
  local t=transaction
  if not t then return end
  t.elapsed=t.elapsed+dt
  if t.phase=='restore' then
    if t.elapsed>=TIMEOUT then finish(false,'Render submission timeout; geometry released') end
    return
  end
  local complete=t.endTime and frame>t.endFrame and
    ((t.instances==0 and not Engine.getNeedCollisionRebuild()) or
    (t.instances and t.instances>0 and t.physicsFrame and frame>t.physicsFrame))
  if complete then
    if t.phase=='external' then
      if t.instances==0 then finish(true,'External reload already empty');return end
      -- Clear the external event before issuing our own native request.
      t.phase='clean'
      t.elapsed=0
      t.beginTime,t.instances,t.endTime,t.endFrame,t.physicsFrame=nil,nil,nil,nil,nil
      local ok,requested,meshes,reason=pcall(pm.isolate,function() be:reloadCollision() end,rebind)
      if not ok then restore(t,false,'Isolation failed: '..tostring(requested));return end
      t.meshes=meshes
      if not requested then restore(t,false,'Isolation failed: '..tostring(reason)) end
    else
      restore(t,t.instances~=nil,'Corrective collision reload completed')
    end
  elseif t.elapsed>=TIMEOUT then
    if t.phase=='external' then finish(false,'External collision acknowledgement timeout')
    else restore(t,false,'Corrective collision acknowledgement timeout') end
  end
end
return M
