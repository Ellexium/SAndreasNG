-- Explicit benchmark only. Never alter production materials or actor ownership.
local M={}
local native=require('envTraffic/presentation/hybridNative')
local timing=require('envTraffic/startupTiming')
local folders=require('envTraffic/presentation/sceneFolders')
local colorFields={useInstanceRenderData='1',instanceColor='1 0.15 0.15 1',instanceColor1='0.15 1 0.15 1',instanceColor2='0.15 0.15 1 1'}
local function fields(obj,keys)
  local result={}
  for key in pairs(keys) do
    local ok,value=pcall(function() return obj:getField(key,0) end)
    result[key]=ok and tostring(value) or ('ERROR: '..tostring(value))
  end
  return result
end
local function capability(obj,mesh)
  local result={meshHidingExposed=obj.setMeshHidden~=nil,transformExposed=obj.setPosRot~=nil,hideObjectExposed=obj.setHidden~=nil,materialChangeExposed=obj.changeMaterial~=nil,targetQueryExposed=obj.getTargetName~=nil}
  if result.meshHidingExposed and mesh then
    local ok,err=pcall(function() obj:setMeshHidden(mesh,true);obj:setMeshHidden(mesh,false) end)
    result.meshHidingCallAccepted=ok
    if not ok then result.meshHidingError=tostring(err) end
  end
  if obj.getTargetCount then
    local ok,count=pcall(function() return obj:getTargetCount() end)
    if ok then result.targetCount=count end
  end
  return result
end
local function tsActor(C,car,shape,skin,name,colors)
  local obj
  local ok,err=pcall(function()
    obj=C.call('TSStatic.createObject',createObject,'TSStatic')
    assert(obj,'TSStatic constructor returned nil')
    C.call('TSStatic.setFields',function()
      obj:setField('shapeName',0,shape)
      obj:setField('dynamic',0,'1')
      obj:setField('collisionType',0,'None')
      obj:setField('decalType',0,'None')
      obj:setField('position',0,'0 0 -10000')
      if skin~='' then obj:setField('skin',0,skin) end
      if colors then for k,v in pairs(colors) do obj:setField(k,0,v) end end
    end)
    C.call('TSStatic.registerObject',function() obj:registerObject(name) end)
    local actual=scenetree.findObject(name)
    assert(actual,'TSStatic registration failed')
    assert(actual:getField('shapeName',0)==shape,'TSStatic shapeName readback mismatch')
    actual.canSave=false
    folders.addToVehicle(car.sceneFolder,actual)
    actual:setPosition(vec3(0,0,-10000))
  end)
  if not ok then
    if obj then pcall(function() obj:delete() end) end
    return nil,tostring(err)
  end
  return scenetree.findObject(name)
end
local function sample(C,report,label,fn,inspect)
  local row={name=label,atMs=C.now()}
  report.samples[#report.samples+1]=row
  local ok,obj,err=pcall(C.call,'probe.'..label,fn)
  row.ms=C.now()-row.atMs;row.ok=ok and obj~=nil and obj~=false
  if row.ok and inspect then
    local success,value=pcall(inspect,obj)
    if success then row.details=value else row.inspectionError=tostring(value) end
  elseif not row.ok then
    row.error=tostring(ok and err or obj)
    report.failedSamples=(report.failedSamples or 0)+1
  end
  return row.ok and obj or nil,row
end
function M.model(C,car,h,plain,authored,nextName,repeats)
  local report={samples={},failedSamples=0,notes={'Same original model DAE, warm resources; TSStatic uses dynamic=true and collision/decal None.','Instance fields are API/readback probes only: stock materials are not authored for instance tinting. No pixel or four-slot parity test.','TSStatic method acceptance does not prove rendering/mesh visibility equivalence.'}}
  local function inspect(obj)
    return {fields=fields(obj,{shapeName=true,skin=true,dynamic=true,collisionType=true,decalType=true,useInstanceRenderData=true,instanceColor=true,instanceColor1=true,instanceColor2=true}),capabilities=capability(obj,h.nativeMeshNames[1])}
  end
  local function ts(label,v,colors)
    return sample(C,report,label,function() return tsActor(C,car,v.dae,v.skin,nextName(),colors) end,inspect)
  end
  local function static(label,v,colors)
    return sample(C,report,label,function() return native._benchmarkDirectActor(car,v,nextName(),colors) end,inspect)
  end
  -- Alternate order within model; retain actors in existing benchmark folder.
  for i=1,repeats do
    if i%2==1 then static('StaticShape.plain',plain);ts('TSStatic.plain',plain)
    else ts('TSStatic.plain',plain);static('StaticShape.plain',plain) end
    if i%2==1 then ts('TSStatic.authored',authored);static('StaticShape.authored',authored)
    else static('StaticShape.authored',authored);ts('TSStatic.authored',authored) end
  end
  static('StaticShape.instanceColor',plain,colorFields)
  ts('TSStatic.instanceColor',plain,colorFields)
  return report
end

-- Synthetic fixtures use unique diagnostic targets. Never call changeMaterial on
-- a production model: Torque's API can modify shared mapTo mappings.
local root='/art/envtraffic/diagnostics/'
local target='envt1229_probe_base'
local replacement='envt1229_probe_replacement'
function M.isolated()
  local C=timing.new()
  local report={samples={},failedSamples=0,notes={'Synthetic 64-triangle shapes use 1 versus 64 geometry nodes, identical triangle count and one material. StaticShape and TSStatic results are separate; shape caches may already be warmed by the earlier class.','TSStatic instanceDiffuse is an experimental material field; readback alone is not proof of shader support.','changeMaterial uses only private diagnostic targets; mapTo changes are reported as shared mapping evidence, never as per-instance success.'}}
  local names,materials,datablocks={},{},{}
  local car={}
  local serial=tostring(os.time())
  local function nextName()
    local name='envtBench_isolated_'..serial..'_'..(#names+1)
    while scenetree.findObject(name) do name=name..'_x' end
    names[#names+1]=name;return name
  end
  local function material(name,rgb,instance)
    assert(not scenetree.findObject(name),'Diagnostic material already exists: '..name)
    local mat=createObject('Material')
    assert(mat,'Material constructor failed')
    materials[#materials+1]={name=name,obj=mat}
    mat:setField('mapTo',0,name);mat:setField('version',0,'1.5')
    mat:setField('baseColorFactor',0,rgb)
    if instance then mat:setField('instanceDiffuse',0,'1') end
    mat:registerObject(name)
    assert(scenetree.findObject(name),'Material registration failed')
    return mat
  end
  local ok,err=pcall(function()
    native._installStartupTiming(C)
    car.sceneFolder=folders.createVehicle('NativeActorIsolatedBenchmark')
    local base=sample(C,report,'fixture.material.base',function() return material(target,'1 1 1 1',true) end,function(obj) return fields(obj,{mapTo=true,instanceDiffuse=true}) end)
    local alt=sample(C,report,'fixture.material.replacement',function() return material(replacement,'0 0 1 1',false) end)
    if not base or not alt then return end
    local small,large=root..'mesh1.dae',root..'mesh64.dae'
    local function spawn(label,shape,colors)
      return sample(C,report,label,function() return tsActor(C,car,shape,'',nextName(),colors) end,function(obj) return {fields=fields(obj,colorFields),capabilities=capability(obj)} end)
    end
    local first=spawn('complexity.mesh1.first',small)
    spawn('complexity.mesh64.first',large)
    for i=1,3 do
      if i%2==1 then spawn('complexity.mesh64.warm',large);spawn('complexity.mesh1.warm',small)
      else spawn('complexity.mesh1.warm',small);spawn('complexity.mesh64.warm',large) end
    end
    local a=spawn('instanceColor.A',small,colorFields)
    local b=spawn('instanceColor.B',small,{useInstanceRenderData='1',instanceColor='0.15 1 0.15 1',instanceColor1='0.15 0.15 1 1',instanceColor2='1 0.15 0.15 1'})
    if a and b then report.instanceColorReadback={a=fields(a,colorFields),b=fields(b,colorFields)} end
    local staticFirst
    for _,fixture in ipairs({{label='mesh1',shape=small},{label='mesh64',shape=large}}) do
      local dbName=nextName()..'_db'
      datablocks[#datablocks+1]=dbName
      local variant={dataBlock=dbName,dae=fixture.shape,skin=''}
      local registered=sample(C,report,'StaticShape.'..fixture.label..'.datablock',function()
        return native._benchmarkRegisterBareDatablock(variant,nextName())
      end)
      if registered then
        for i=1,4 do
          local actor=sample(C,report,'StaticShape.'..fixture.label..(i==1 and '.first' or '.warm'),function()
            return native._benchmarkDirectActor(car,variant,nextName())
          end,function(obj) return capability(obj) end)
          if i==1 and fixture.label=='mesh1' then staticFirst=actor end
        end
      end
    end
    -- Prefer ShapeBase when available; TSStatic is the alternative API. Only
    -- use the verified private target, never a live model's material list.
    first=staticFirst and staticFirst.changeMaterial and staticFirst.getTargetName and staticFirst or first
    if first and first.changeMaterial and first.getTargetName then
      local queryOk,actual=pcall(function() return first:getTargetName(0) end)
      report.materialTarget=queryOk and tostring(actual) or false
      report.materialChangeClass=first==staticFirst and 'StaticShape' or 'TSStatic'
      if queryOk and actual==target then
        report.mappingBefore={base=base:getField('mapTo',0),replacement=alt:getField('mapTo',0)}
        sample(C,report,'material.changeMaterial',function()
          local result=first:changeMaterial(target,target,replacement)
          return result~=false
        end)
        report.mappingAfter={base=base:getField('mapTo',0),replacement=alt:getField('mapTo',0)}
        report.sharedMappingChanged=report.mappingBefore.base~=report.mappingAfter.base or report.mappingBefore.replacement~=report.mappingAfter.replacement
        -- Both mappings are private. Restore before deleting the fixture objects.
        if report.sharedMappingChanged then
          sample(C,report,'material.restoreMapping',function() first:changeMaterial(target,replacement,target);return true end)
          report.mappingRestored={base=base:getField('mapTo',0),replacement=alt:getField('mapTo',0)}
          report.mappingFullyRestored=report.mappingRestored.base==report.mappingBefore.base and report.mappingRestored.replacement==report.mappingBefore.replacement
          if not report.mappingFullyRestored then
            -- The reverse API can leave the replacement unmapped. Restore its
            -- private field too; this is not evidence of engine map restoration.
            sample(C,report,'material.restorePrivateFields',function()
              base:setField('mapTo',0,report.mappingBefore.base)
              alt:setField('mapTo',0,report.mappingBefore.replacement)
              return true
            end)
            report.mappingFinalFields={base=base:getField('mapTo',0),replacement=alt:getField('mapTo',0)}
          end
        end
      else report.materialChangeSkipped='Diagnostic target not confirmed' end
    else report.materialChangeSkipped='changeMaterial/getTargetName unavailable' end
  end)
  if not ok then report.error=tostring(err) end
  local errors={}
  local function cleanup(fn)
    local success,why=pcall(fn)
    if not success then errors[#errors+1]=tostring(why) end
  end
  for _,name in ipairs(names) do
    cleanup(function() local o=scenetree.findObject(name);if o then o:delete() end end)
    cleanup(function() native._benchmarkCleanupScript(name) end)
  end
  if car.sceneFolder then cleanup(function() folders.destroyVehicle(car.sceneFolder) end) end
  for _,name in ipairs(names) do if scenetree.findObject(name) then errors[#errors+1]='Actor remains: '..name end end
  for _,name in ipairs(datablocks) do cleanup(function() local o=scenetree.findObject(name);if o then o:delete() end end) end
  for _,name in ipairs(datablocks) do if scenetree.findObject(name) then errors[#errors+1]='Datablock remains: '..name end end
  for _,entry in ipairs(materials) do cleanup(function() entry.obj:delete() end) end
  for _,entry in ipairs(materials) do if scenetree.findObject(entry.name) then errors[#errors+1]='Material remains: '..entry.name end end
  if #errors>0 then report.unsafeCleanup=true;report.cleanupErrors=errors end
  report.status=ok and #errors==0 and 'complete' or 'partial'
  C.uninstall()
  report.wallMs=C.now();report.ge=C.export()
  return report
end
return M
