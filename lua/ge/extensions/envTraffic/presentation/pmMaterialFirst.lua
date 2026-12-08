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
function M.create(obj,name,submeshes,owner,slot)
  obj:setField('collisionType',0,'None')
  local prior=owned[name]
  if prior then forget(prior) end
  local job={obj=obj,name=name,id=obj:getId(),geometry={submeshes},slot=slot}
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

-- Rebind only explicit presentation records, including maps keyed by PMs.
function M.rebindFields(record,replacements)
  if not record then return end
  local keys
  for key,value in pairs(record) do
    local newKey=replacements[key]
    if newKey then
      keys=keys or {}
      keys[#keys+1]={key,newKey,replacements[value] or value}
    elseif replacements[value] then record[key]=replacements[value] end
  end
  if keys then
    for _,row in ipairs(keys) do record[row[1]]=nil;record[row[2]]=row[3] end
  end
end
function M.count() return count end

-- Snapshot actual native presentation before deleting anything. The corrective
-- request sees no owned PMs; empty replacements preserve all logical owners.
function M.isolate(request,rebind)
  local jobs,stale={},{}
  for _,job in pairs(owned) do
    if isAlive(job) then
      local obj=job.obj
      jobs[#jobs+1]={job=job,old=obj,group=Sim.upcast(obj:getGroup()),
        transform=obj:getTransform(),scale=vec3(obj:getScale()),hidden=obj:isHidden()}
    else stale[#stale+1]=job end
  end
  for _,job in ipairs(stale) do forget(job) end
  if #jobs==0 then return false,'no live PMs' end
  -- Retain pending jobs if deletion fails. All successful replacements get
  -- fresh submissions, including meshes that had not yet reached pre-render.
  pending={}
  local retired,errors=0,{}
  for _,row in ipairs(jobs) do
    local job=row.job
    local ok,err=pcall(function() row.old:delete() end)
    local remaining=scenetree.findObject(job.name)
    row.deleted=not remaining
    if row.deleted then retired=retired+1
    else errors[#errors+1]='retirement failed '..job.name..': '..tostring(err) end
  end
  local requested=false
  if retired==#jobs then
    local ok,err=pcall(request)
    requested=ok
    if not ok then errors[#errors+1]='reload request failed: '..tostring(err) end
  end
  local replacements={}
  for _,row in ipairs(jobs) do
    local job=row.job
    local wasQueued=job.queued
    job.queued=false
    if row.deleted then
      local ok,err=pcall(function()
        local obj=assert(createObject('ProceduralMesh'),'PM creation failed')
        obj:registerObject(job.name)
        obj.canSave=false
        row.group:addObject(obj.obj)
        obj:setField('collisionType',0,'None')
        obj:setTransform(row.transform)
        obj:setScale(row.scale)
        obj:setHidden(row.hidden)
        byObject[row.old]=nil
        job.obj,job.id=obj,obj:getId()
        byObject[obj]=job
        if job.slot then job.slot.obj=obj end
        replacements[row.old]=obj
        queue(job)
      end)
      if not ok then errors[#errors+1]='recreation failed '..job.name..': '..tostring(err) end
    elseif wasQueued then queue(job) end
  end
  rebind(replacements)
  return requested and #errors==0,#jobs,table.concat(errors,'; ')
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
  C.wrap(M,'onPreRender','presentation.pmMaterialFirst.onPreRender',function() return #pending>0 end)
end
return M
