local M={active=false}
local pm=require('envTraffic/presentation/pmMaterialFirst')
local TAG='EnvTraffic.PMCollision'
local frame=0
local lastBegin
local transaction
local TIMEOUT=5

local function finish(success,reason)
  local t=transaction
  if t.phase=='relocated' then
    local timer=hptimer()
    local restored,skipped,failed=pm.restorePositions()
    reason=reason..string.format(' restored=%d skipped=%d failed=%d restoreMs=%.3f totalDisplacedMs=%.3f',restored,skipped,failed,timer:stop(),t.timer:stop())
    success=success and failed==0
  end
  transaction=nil
  if M.active then M.active=false;guihooks.trigger('EnvTrafficTrafficChanged') end
  log(success and 'I' or 'E',TAG,reason..' baseline='..tostring(t.baseline)..' displaced='..tostring(t.instances)..' PMs='..tostring(t.meshes))
end

function M.cancel()
  if transaction then finish(false,'Collision recovery cancelled by lifecycle') end
  lastBegin=nil
  frame=0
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
        t.beginTime,t.elapsed=stamp,0
        t.instances,t.endTime,t.endFrame,t.physicsFrame=nil,nil,nil,nil
      end
    else
      local t=transaction
      if t and t.beginTime and stamp>=t.beginTime then
        if source=='PhysicsPlugin' and line:find('Physics collision reloaded',1,true)==1 and not t.endTime then
          t.instances,t.endTime,t.endFrame=tonumber(line:match('(%d+) instances generated')),stamp,frame
          if t.phase=='external' then t.baseline=t.instances end
          if not M.active then M.active=true;guihooks.trigger('EnvTrafficTrafficChanged') end
        elseif source=='libbeamng.engine.staticCollision' and line:find('*** Loaded Static Collision',1,true)==1 and not t.physicsFrame then
          t.physicsFrame=frame
        end
      end
    end
  end
end

function M.onUpdate(dt)
  if not transaction and pm.count()==0 then return end
  frame=frame+1
  readEvents()
  local t=transaction
  if not t then return end
  t.elapsed=t.elapsed+dt
  local complete=t.endTime and frame>t.endFrame and
    ((t.instances==0 and not Engine.getNeedCollisionRebuild()) or
    (t.instances and t.instances>0 and t.physicsFrame and frame>t.physicsFrame))
  if complete then
    if t.phase=='external' then
      if t.instances==0 then finish(true,'External reload already empty');return end
      -- TODO: find a reliable pre-extraction interception point for native reloads.
      -- Until then, a second reload relocates unwanted baked collision without replacing warmed PMs.
      t.phase='relocated'
      t.elapsed=0
      t.beginTime,t.instances,t.endTime,t.endFrame,t.physicsFrame=nil,nil,nil,nil,nil
      t.timer=hptimer()
      local timer=hptimer()
      local ok,meshes,dz=pcall(pm.relocate)
      if not ok then finish(false,'PM relocation failed: '..tostring(meshes));return end
      t.meshes=meshes
      if meshes==0 then finish(false,'No live PMs to relocate');return end
      log('I',TAG,string.format('Corrective relocation PMs=%d dz=%.3f moveMs=%.3f',meshes,dz,timer:stop()))
      timer=hptimer()
      local requested,err=pcall(function() be:reloadCollision() end)
      if not requested then finish(false,'Corrective collision request failed: '..tostring(err));return end
      log('I',TAG,string.format('Corrective collision requested callMs=%.3f',timer:stop()))
    else
      finish(true,'Corrective collision relocation completed')
    end
  elseif t.elapsed>=TIMEOUT then
    finish(false,t.phase=='external' and 'External collision acknowledgement timeout' or 'Corrective collision acknowledgement timeout; collision unverified')
  end
end
return M
