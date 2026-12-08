-- Explicit, synchronous diagnostic. Does not run from any simulation callback.
local M={}
local timing=require('envTraffic/startupTiming')
local storage=require('envTraffic/config/storage')
local native=require('envTraffic/presentation/hybridNative')
local skins=require('envTraffic/presentation/customCarSkin')
local plates=require('envTraffic/presentation/carLicensePlates')
local folders=require('envTraffic/presentation/sceneFolders')
local catalog=require('envTraffic/catalog/catalog')
local serial=0
local function colorsFor(key)
  local colors={}
  for hex in key:gmatch('[^_]+') do
    colors[#colors+1]={tonumber(hex:sub(1,2),16),tonumber(hex:sub(3,4),16),tonumber(hex:sub(5,6),16)}
  end
  return colors
end
local function runModel(def,split,direct,repeats,firstSkinMode,paired)
  if not def or not def.hybrid then return nil,'Select a converted road vehicle' end
  local h=def.hybrid
  if h.paintMode~='shared-staticshape-skin-v1' then return nil,'Shared native palette required' end
  local keys={}
  for key in pairs(h.nativePaletteVariants) do keys[#keys+1]=key end
  table.sort(keys)
  local keyA,keyB=keys[1],keys[2]
  local a,b=h.nativePaletteVariants[keyA],keyB and h.nativePaletteVariants[keyB]
  if not a then return nil,'No authored native palette' end
  repeats=math.max(1,math.min(10,math.floor(repeats or 3)))
  serial=serial+1
  local C=timing.new()
  local report={build='V1239',version=1,model=def.model,descriptor=def.path,mission=getMissionFilename(),
    legacySamplePrefix='production.',currentFactory='direct-staticshape',mode=split and 'split' or 'combined',firstSkinMode=firstSkinMode,directRequested=direct==true,repeats=repeats,datablock=a.dataBlock,
    datablockInitiallyPresent=scenetree.findObject(a.dataBlock)~=nil,shape=a.dae,nativeMaterials=h.nativeMaterials,
    meshNames=#h.nativeMeshNames,paletteCount=#keys,paletteA=keyA,paletteB=keyB or false,
    samples={},notes={
      'All durations are GELua wall milliseconds. Samples are sequential and cumulative engine caches are not reset.',
      'First use means datablock absent; the native shape, CDAE, shaders and OS caches may already be warm. Restart BeamNG before comparing combined and split runs.',
      'Combined uses the V1229 TorqueScript control; split registers its datablock separately. Historical production.* sample labels refer to that control, not V1230 production. currentFactory.sameSkin uses the actual V1230 factory.',
      'Authored and unskinned samples omit generated plate overrides, so they are diagnostic comparisons, not visually equivalent production replacements.',
      'Actors are placed below the world and retained through the sample sequence to preserve live resource ownership, then deleted. No render or GPU completion is measured.',
      'Direct construction is the V1230 production path: datablock, skin field and mesh hiding API are checked, not visual equivalence.',
      'Benchmark can warm engine caches and leaves ordinary model datablocks/base materials registered. It does not delete engine caches or shared authored materials.',
      'Temporary dynamic skin references are held until the end to permit exact cache-hit tests. Cleanup timings are recorded separately.'}}
  local held,names={},{}
  local car={vehicleDef=def,id=900000000+serial,paintColors=colorsFor(keyA)}
  local function nextName()
    local name='envtBench_'..os.date('%H%M%S')..'_'..serial..'_'..(#names+1)
    while scenetree.findObject(name) do name=name..'_x' end
    names[#names+1]=name
    return name
  end
  local function sample(label,fn,metadata)
    local row=metadata or {};row.name=label;row.atMs=C.now()
    report.samples[#report.samples+1]=row
    local ok,result,err=pcall(C.call,'benchmark.'..label,fn)
    row.ms=C.now()-row.atMs;row.ok=ok and result~=nil and result~=false
    if not row.ok then row.error=tostring(ok and err or result) end
    return row.ok,result,err
  end
  local function requireSample(label,fn,metadata)
    local ok,result,err=sample(label,fn,metadata)
    if not ok then error(tostring(err or result),0) end
    return result
  end
  local function prepareDynamic(label,key,plate)
    car.paintColors=colorsFor(key);car.licensePlate=plate
    local variant,cacheKey
    requireSample(label,function()
      local v,err,k=native._benchmarkVariant(car,h)
      if not v then return nil,err end
      variant,cacheKey=v,k
      if k then skins.acquire(k);held[#held+1]=k end
      return true
    end,{palette=key,plateTag=plate and plate.tag or false})
    local row=report.samples[#report.samples];row.skin=variant.skin;row.cacheKey=cacheKey or false
    return variant
  end
  local function actor(label,variant,experimental)
    local name=nextName()
    local row={skin=variant.skin,datablockPresent=scenetree.findObject(variant.dataBlock)~=nil,actor=name}
    local ok=sample(label,function()
      if experimental then return native._benchmarkDirectActor(car,variant,name) end
      return native._benchmarkActor(car,h,variant,name)
    end,row)
    return ok
  end
  local plain={dataBlock=a.dataBlock,dae=a.dae,materials=a.materials,skin=''}
  local function firstActor(label,variant,experimental)
    if split then
      if scenetree.findObject(variant.dataBlock) then report.splitSkipped='Datablock already registered'
      else requireSample('datablock.registerOnly',function() return native._benchmarkRegisterDatablock(car,h,variant,nextName()) end) end
    end
    if experimental then return actor(label,variant,true) end
    assert(actor(label,variant,false),'First actor failed')
    return true
  end
  local ok,err=pcall(function()
    native._installStartupTiming(C);skins._installStartupTiming(C);plates._installStartupTiming(C)
    car.sceneFolder=folders.createVehicle('NativeActorBenchmark')
    if firstSkinMode=='authored' then
      requireSample('authoredA.loadMaterials',function() loadJsonMaterialsFile(a.materials);return true end)
      firstActor('authoredA.first',a)
    elseif firstSkinMode=='unskinned' then
      firstActor('unskinned.first',plain)
    elseif firstSkinMode=='direct' then
      requireSample('authoredA.loadMaterials',function() loadJsonMaterialsFile(a.materials);return true end)
      report.directFirstSucceeded=firstActor('direct.authored.first',a,true)
      assert(actor('authoredA.first',a,false),'Authored control actor failed')
    end
    local plate
    local hasPlate
    requireSample('plate.detect',function() hasPlate=skins.hasPlate(h);return true end)
    if hasPlate then
      local success,result=sample('plate.prepareAmbient',function() return plates.prepareAmbient(def.model,car.id) end)
      if success then plate=result else report.plateUnavailable=true end
    end
    report.plateTag=plate and plate.tag or false
    local dyn=prepareDynamic('dynamicA.prepare.first',keyA,plate)
    if firstSkinMode=='dynamic' then firstActor('production.firstActor',dyn)
    else assert(actor('production.firstActor',dyn,false),'First production actor failed') end
    for i=1,repeats do
      local cached=prepareDynamic('dynamicA.prepare.repeat',keyA,plate)
      assert(actor('production.sameSkin',cached,false),'Repeated production actor failed')
    end
    if b then
      local dynB=prepareDynamic('dynamicB.prepare.first',keyB,plate)
      assert(actor('production.differentSkin.first',dynB,false),'Different production skin failed')
      for i=1,repeats do assert(actor('production.differentSkin.repeat',dynB,false),'Repeated different skin failed') end
    end
    local function authored(label,v,alreadyLoaded)
      if not alreadyLoaded then
        requireSample(label..'.loadMaterials',function() loadJsonMaterialsFile(v.materials);return true end)
        assert(actor(label..'.first',v,false),'Authored actor failed')
      end
      for i=1,repeats do assert(actor(label..'.repeat',v,false),'Repeated authored actor failed') end
    end
    authored('authoredA',a,firstSkinMode=='authored' or firstSkinMode=='direct')
    if b then authored('authoredB',b,false) end
    for i=1,repeats do assert(actor('unskinned.repeat',plain,false),'Unskinned actor failed') end
    if direct then
      if paired then
        -- Alternate order with exactly the same live material and datablock.
        for _,pair in ipairs({{label='dynamic',variant=dyn},{label='authored',variant=a}}) do
          for i=1,repeats do
            local label='paired.'..pair.label
            if i%2==0 then
              assert(actor(label..'.torqueScript',pair.variant,false),'Paired control failed')
              if not actor(label..'.direct',pair.variant,true) then break end
            else
              local success=actor(label..'.direct',pair.variant,true)
              assert(actor(label..'.torqueScript',pair.variant,false),'Paired control failed')
              if not success then break end
            end
          end
        end
      else
        for i=1,repeats do if not actor('direct.sameSkin',dyn,true) then break end end
        actor('direct.authored',a,true)
      end
    end
    if paired then
      local name=nextName()
      sample('currentFactory.sameSkin',function() return native._benchmarkCurrentActor(car,h,dyn,name) end,{actor=name,skin=dyn.skin,datablockPresent=true})
      report.alternatives=require('envTraffic/diagnostics/nativeActorProbes').model(C,car,h,plain,a,nextName,repeats)
    end
  end)
  if not ok then report.error=tostring(err) end
  local cleanupErrors={}
  local function cleanup(label,fn,...)
    local success,why=pcall(C.call,label,fn,...)
    if not success then cleanupErrors[#cleanupErrors+1]=tostring(why) end
  end
  local cleanupOk,cleanupFailure=pcall(C.call,'benchmark.cleanup',function()
    for _,name in ipairs(names) do
      local obj=scenetree.findObject(name)
      if obj then cleanup('benchmark.cleanup.deleteActor',function() obj:delete() end) end
      cleanup('benchmark.cleanup.deleteScript',native._benchmarkCleanupScript,name)
    end
    if car.sceneFolder then cleanup('benchmark.cleanup.deleteFolder',folders.destroyVehicle,car.sceneFolder) end
    report.remainingActors={}
    for _,name in ipairs(names) do
      if scenetree.findObject(name) then report.remainingActors[#report.remainingActors+1]=name end
    end
    if #report.remainingActors==0 then
      cleanup('benchmark.cleanup.releaseSkins',function()
        for _,key in ipairs(held) do skins.retire(key) end
        skins.sweep()
      end)
    else
      cleanupErrors[#cleanupErrors+1]='Actors remain registered; retained their skin ownership'
    end
  end)
  C.uninstall()
  if not cleanupOk then cleanupErrors[#cleanupErrors+1]=tostring(cleanupFailure) end
  local clean=#cleanupErrors==0
  if not clean then report.cleanupError=table.concat(cleanupErrors,'; ') end
  report.wallMs=C.now();report.ge=C.export()
  report.status=(ok and clean) and 'complete' or 'partial'
  report.failedSamples=0
  local groups={}
  for _,row in ipairs(report.samples) do
    if not row.ok then report.failedSamples=report.failedSamples+1
    else
      local values=groups[row.name]
      if not values then values={};groups[row.name]=values end
      values[#values+1]=row.ms
    end
  end
  report.sampleSummary={}
  for name,values in pairs(groups) do
    table.sort(values)
    local count=#values;local total=0
    for _,ms in ipairs(values) do total=total+ms end
    local median=(values[math.floor((count+1)/2)]+values[math.ceil((count+1)/2)])/2
    report.sampleSummary[name]={count=count,totalMs=total,meanMs=total/count,medianMs=median,minMs=values[1],maxMs=values[count]}
  end
  return report
end

function M.run(model,split,direct,repeats,firstSkinMode)
  firstSkinMode=firstSkinMode or 'dynamic'
  if firstSkinMode~='dynamic' and firstSkinMode~='authored' and firstSkinMode~='unskinned' then return false,'Invalid first actor skin mode' end
  if require('envTraffic/diagnostics/ambientStartup').active then return false,'Finish ambient startup capture first' end
  local report,err=runModel(catalog.getDefinition(model),split,direct,repeats,firstSkinMode,false)
  if not report then return false,err end
  local prefix='envtraffic_native_actor_benchmark_'..os.date('%Y%m%d_%H%M%S')..'_'
  local path=storage.profile(prefix..serial..'.json')
  while FS:fileExists(path) do serial=serial+1;path=storage.profile(prefix..serial..'.json') end
  local wrote,res=pcall(jsonWriteFile,path,report,true)
  if not wrote or res==false or not FS:fileExists(path) then return false,'Cannot write native benchmark: '..tostring(res) end
  log('I','EnvTraffic.NativeActorBenchmark',report.status..': '..path)
  return report.status=='complete',path
end
-- One preflight per explicit Start Ambient. Sample enabled catalog definitions,
-- not an altered production fleet roster; retain normal random selection.
function M.runSelected()
  local timer=hptimer()
  local report={version=1,status='complete',strategy='enabled_catalog_stratified',models={},plan={},repeats=3,maxModels=10,failedSamples=0,alternativeFailedSamples=0,
    notes={
      'Preflight runs before the production startup collector is installed; its timings are separate.',
      'Distinct enabled model datablocks are sampled by mesh count, preferring unregistered datablocks. Actual fleet selection is unchanged.',
      'Cross-model first-use comparisons are not controlled cold-cache comparisons; within-model paired warm comparisons share the same skin and datablock.',
      'The direct-first group registers the datablock separately, then tries direct GELua registration. Preflight direct probe failures are recorded separately; normal production uses direct construction without a TorqueScript actor fallback.',
      'Benchmark warms model datablocks, material definitions, shape/CDAE caches and possibly ambient plate resources; subsequent fleet timings are post-benchmark, not cold.',
      'Preparing new ambient plates may consume random values; normal fleet selection logic is unchanged, but the exact random roster can differ.',
      'Authored/unskinned controls omit generated plate overrides. No visual equivalence or GPU completion is established.'}}
  local candidates,seen={},{}
  for _,entry in ipairs(catalog.selectedEntries()) do
    local def=catalog.resolve(entry)
    local h=def and def.hybrid
    if h and h.paintMode=='shared-staticshape-skin-v1' then
      local _,variant=next(h.nativePaletteVariants)
      if variant and not seen[variant.dataBlock] then
        seen[variant.dataBlock]=true
        candidates[#candidates+1]={def=def,db=variant.dataBlock,meshNames=#h.nativeMeshNames,present=scenetree.findObject(variant.dataBlock)~=nil}
      end
    end
  end
  report.eligibleModels=#candidates
  table.sort(candidates,function(a,b)
    if a.present~=b.present then return not a.present end
    if a.meshNames~=b.meshNames then return a.meshNames<b.meshNames end
    return a.def.path<b.def.path
  end)
  local cold=0
  for _,row in ipairs(candidates) do if not row.present then cold=cold+1 end end
  report.unregisteredCandidates=cold
  local count=math.min(report.maxModels,#candidates)
  if count==0 then report.status='skipped';report.reason='No enabled shared-palette road models';report.wallMs=timer:stop();return report end
  local modes={{split=false,skin='dynamic'},{split=true,skin='dynamic'},{split=false,skin='authored'},{split=false,skin='unskinned'},{split=true,skin='direct'}}
  local coldCount=math.min(cold,count)
  local warmCount=count-coldCount
  local function pick(i,n,start,available)
    return candidates[start+math.floor((i-0.5)*available/n)]
  end
  for i=1,count do
    local row=i<=coldCount and pick(i,coldCount,1,cold) or pick(i-coldCount,warmCount,cold+1,#candidates-cold)
    local mode=modes[(i-1)%#modes+1]
    report.plan[i]={model=row.def.model,descriptor=row.def.path,datablock=row.db,meshNames=row.meshNames,datablockInitiallyPresent=row.present,
      mode=mode.split and 'split' or 'combined',firstSkinMode=mode.skin}
    local ok,result,err=pcall(runModel,row.def,mode.split,true,report.repeats,mode.skin,true)
    if not ok or not result then
      result={model=row.def.model,status='partial',error=tostring(ok and err or result)}
      -- Unexpected errors may have interrupted cleanup; do not start a fleet.
      if not ok then report.unsafeCleanup=true end
    end
    report.models[#report.models+1]=result
    report.failedSamples=report.failedSamples+(result.failedSamples or 0)
    if result.alternatives then report.alternativeFailedSamples=report.alternativeFailedSamples+result.alternatives.failedSamples end
    if result.status~='complete' then report.status='partial' end
    if result.cleanupError or (result.remainingActors and #result.remainingActors>0) then report.unsafeCleanup=true end
    if report.unsafeCleanup then break end
  end
  if not report.unsafeCleanup then
    report.isolatedProbes=require('envTraffic/diagnostics/nativeActorProbes').isolated()
    report.alternativeFailedSamples=report.alternativeFailedSamples+report.isolatedProbes.failedSamples
    if report.isolatedProbes.unsafeCleanup then report.unsafeCleanup=true;report.status='partial' end
  end
  report.wallMs=timer:stop()
  return report
end
return M
