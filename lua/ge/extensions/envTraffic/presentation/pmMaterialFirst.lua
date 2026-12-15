local M={}
local startup=require('envTraffic/diagnostics/ambientStartup')
local pending,owned,byObject={},{},{}
local count=0
local TAG='EnvTrafficPMWarmup'

local function isAlive(job)
  local obj=scenetree.findObject(job.name)
  return owned[job.name]==job and obj and obj:getId()==job.id
end
local function forget(job)
  if owned[job.name]~=job then return end
  owned[job.name]=nil
  byObject[job.obj]=nil
  count=count-1
end
function M.forget(obj)
  local job=byObject[obj]
  if job then forget(job) end
end
function M.forgetGroup(group)
  if count==0 then return end
  group=Sim.upcast(group)
  for i=0,group:getCount()-1 do
    local obj=group:getObject(i)
    if obj:getClassName()=='SimGroup' then M.forgetGroup(obj)
    elseif obj:getClassName()=='ProceduralMesh' then
      local job=owned[obj:getName()]
      if job and job.id==obj:getId() then forget(job) end
    end
  end
end
local function queue(job)
  if not job.queued then
    job.queued=true
    pending[#pending+1]=job
  end
end
function M.create(obj,name,submeshes,owner)
  obj:setField('collisionType',0,'None')
  local prior=owned[name]
  if prior then forget(prior) end
  local job={obj=obj,name=name,id=obj:getId(),geometry={submeshes}}
  owned[name],byObject[obj]=job,job
  count=count+1
  if owner then
    local jobs=owner.pmJobs
    if not jobs then jobs={};owner.pmJobs=jobs end
    jobs[#jobs+1]=job
  end
  queue(job)
end
function M.replace(obj,submeshes)
  local job=assert(byObject[obj],'PM replacement outside owned lifecycle')
  job.geometry={submeshes}
  if not job.queued then obj:createMesh(job.geometry) end
end
function M.onPreRender()
  if #pending==0 then return 0,0,0 end
  local jobs=pending
  pending={}
  local capture=startup.active
  local failed,skipped=0,0
  for _,job in ipairs(jobs) do
    job.queued=false
    if isAlive(job) then
      local ok,err
      if capture then
        local category=job.name:match('^envTraffic_fleet_swing_') and 'damageClosure' or
          (job.name:match('^envTraffic_saFleet_') and (job.name:match('^envTraffic_saFleet_%d+_(.+)$') or 'base') or 'other')
        ok,err=pcall(startup.call,'PM.createMesh.'..category,function() job.obj:createMesh(job.geometry) end)
      else
        ok,err=pcall(function() job.obj:createMesh(job.geometry) end)
      end
      if not ok then
        failed=failed+1
        log('E',TAG,'Real PM createMesh failed '..job.name..': '..tostring(err))
      end
    else
      if owned[job.name]==job then forget(job) end
      skipped=skipped+1
    end
  end
  if capture then startup.meshBatch(#jobs,failed,skipped) end
  return #jobs,failed,skipped
end
function M.refreshOwned(owner)
  local n=0
  for _,job in ipairs(owner.pmJobs) do
    if isAlive(job) then
      local ok,err=pcall(M.replace,job.obj,job.geometry[1])
      if not ok then return false,'PM refresh failed '..job.name..': '..tostring(err) end
      n=n+1
    end
  end
  if n==0 then return false,'no owned ProceduralMeshes to refresh' end
  return true,n
end

function M.count() return count end

local relocated
-- Native static collision bakes PM position but ignores collisionType and scale.
-- Keep the whole fleet below the existing underground parking region, preserving spacing.
function M.relocate()
  assert(not relocated,'PM relocation already active')
  local rows,stale={},{}
  local highest=-math.huge
  for _,job in pairs(owned) do
    if isAlive(job) then
      local pos=vec3(job.obj:getPosition())
      rows[#rows+1]={job=job,pos=pos}
      highest=math.max(highest,pos.z)
    else stale[#stale+1]=job end
  end
  for _,job in ipairs(stale) do forget(job) end
  if #rows==0 then return 0,0 end
  local dz=math.min(-1000,-10000-highest)
  relocated=rows
  for _,row in ipairs(rows) do
    local p=row.pos
    row.job.obj:setPosition(vec3(p.x,p.y,p.z+dz))
  end
  return #rows,dz
end

function M.restorePositions()
  local rows=relocated
  relocated=nil
  if not rows then return 0,0,0 end
  local restored,skipped,failed=0,0,0
  for _,row in ipairs(rows) do
    local job=row.job
    if isAlive(job) then
      -- A native lifetime change can occur while the static collision load is asynchronous.
      local ok,err=pcall(function() job.obj:setPosition(row.pos) end)
      if ok then restored=restored+1
      else
        failed=failed+1
        log('E',TAG,'PM position restoration failed '..job.name..': '..tostring(err))
      end
    else
      if owned[job.name]==job then forget(job) end
      skipped=skipped+1
    end
  end
  return restored,skipped,failed
end

function M.snapshot()
  return {state=#pending>0 and 'pending' or 'idle',pendingMeshes=#pending}
end
function M.reset()
  pending,owned,byObject={},{},{}
  count=0
end
function M._installStartupTiming(C)
  C.wrap(M,'create','presentation.pmMaterialFirst.create',false)
  C.bind('PM.validateLiveObject',isAlive,function(f) isAlive=f end)
  C.wrap(M,'onPreRender','presentation.pmMaterialFirst.onPreRender',function() return #pending>0 end)
end
return M
