-- Per-GELua-car Skia plate texture ownership. No JBeam vehicle is required.
local skia=require('core/skiaTemplate')
local designs=require('core/licensePlateDesign')
local M={}
local startup=require('envTraffic/diagnostics/ambientStartup')
local defaultPath='vehicles/common/licenseplates/default/licensePlate-default.sktemplate.json'
local textOnlyPath='vehicles/common/licenseplates/sandreasng_text_only/licensePlate-default.sktemplate.json'
local cachedDesigns={}
local serial=0
local usedIds={}
local activeTags={}

-- BeamNG's old version-2 plate definitions used JSON + an HTML renderer.
-- Translate their static background, font atlas and text layout into Skia
-- without registering JBeam parts or executing third-party HTML/Javascript.
local function supportedPath(path)
  return type(path)=='string' and
    path:match('^vehicles/common/licenseplates/[%w_%-/%.]+%.json$') and
    not path:find('..',1,true)
end

-- Legacy plate JSON allows // comments and trailing commas; some older
-- font atlases also have adjacent glyph objects without a comma.
local function decodeLegacyFile(path)
  local source=assert(readFile(path),'Cannot read license plate definition: '..path)
  local output={}
  local quoted,escaped,lineComment=false,false,false
  for i=1,#source do
    local c=source:sub(i,i)
    local nextChar=source:sub(i+1,i+1)
    if lineComment then
      if c=='\n' or c=='\r' then lineComment=false;output[#output+1]=c end
    elseif quoted then
      output[#output+1]=c
      if escaped then escaped=false
      elseif c=='\\' then escaped=true
      elseif c=='"' then quoted=false end
    elseif c=='"' then quoted=true;output[#output+1]=c
    elseif c=='/' and nextChar=='/' then lineComment=true
    else output[#output+1]=c end
  end
  local cleaned=table.concat(output)
  cleaned=cleaned:gsub('}%s*{','},{')
    :gsub(',%s*}', '}'):gsub(',%s*%]', ']')
  return assert(jsonDecode(cleaned),'Malformed legacy license plate JSON: '..path)
end

local function legacyFontPath(legacyPath,atlas,layoutPath)
  local fontPath=layoutPath or (legacyPath:match('^(.-)[^/]+$')..'platefont.json')
  if not FS:fileExists(fontPath) or not atlas or not FS:fileExists(atlas) then
    return 'plate'
  end
  local font=decodeLegacyFile(fontPath)
  assert(font.chars and font.chars.char,'Invalid legacy plate font: '..fontPath)
  local hash=0
  for i=1,#fontPath do hash=(hash*33+fontPath:byte(i))%4294967296 end
  local normalized=string.format('/temp/envtraffic_legacy_platefont_%08x.json',hash)
  jsonWriteFile(normalized,font,true)
  assert(FS:fileExists(normalized),'Failed to prepare legacy license plate font: '..fontPath)
  return normalized,font
end

local function loadLegacyDesign(path)
  local old=decodeLegacyFile(path)
  assert(old.version==2 and old.data and old.data.format and old.data.format['30-15'],
    'Not a supported version-2 30-15 license plate: '..path)
  local oldFmt=old.data.format['30-15']
  local oldText=oldFmt.text or {}
  local diffuse=oldFmt.diffuse or {}
  local bump=oldFmt.bump or {}
  local oldSize=oldFmt.size or {}
  local width=tonumber(oldSize.x) or 512
  local height=tonumber(oldSize.y) or 256
  assert(width>0 and height>0 and width<=4096 and height<=4096,
    'Invalid legacy plate dimensions: '..path)
  local atlas=diffuse.spriteImg
  local font,fontInfo=legacyFontPath(path,atlas,oldFmt.characterLayout)
  local charsets={c='ABCDEFGHIJKLMNOPQRSTUVWXYZ',C='ABCDEFGHIJKLMNOPQRSTUVWXYZ',
    d='0123456789',D='0123456789'}
  local gen=old.data.gen or {}
  for key,value in pairs(gen.patternData or {}) do
    if type(value)=='string' or type(value)=='table' then charsets[key]=value end
  end
  local function pattern(value)
    return value:gsub('%%([%a])',function(c) return '{'..c..'}' end)
  end
  local patterns={}
  local sourcePatterns=gen.pattern or {}
  if type(sourcePatterns)=='string' then sourcePatterns={sourcePatterns} end
  for _,value in ipairs(sourcePatterns) do patterns[#patterns+1]=pattern(value) end
  if #patterns==0 then patterns[1]='{c}{c}{c}-{d}{d}{d}' end
  local cuts=oldText.textCut
  local maximum=tonumber(oldText.limit) or 12
  if cuts and #cuts>0 then
    maximum=0
    for _,cut in ipairs(cuts) do maximum=math.max(maximum,tonumber(cut[2]) or 0) end
  end
  maximum=math.max(1,math.min(32,math.floor(maximum)))
  local fontLineHeight=tonumber(fontInfo and fontInfo.common and fontInfo.common.lineHeight) or 115
  local nodes={}
  local count=cuts and #cuts or 1
  local function indexed(field,index,default)
    local value=oldText[field]
    if type(value)=='table' then value=value[index] end
    return tonumber(value) or default
  end
  for index=1,count do
    local scale=indexed('scale',index,1)
    local lineHeight=math.floor(fontLineHeight*scale+0.5)
    local x=indexed('x',index,0.5)
    local y=indexed('y',index,0.5)
    local node={type='text',name='plate'..index,
      text=cuts and ('{seg'..index..'}') or '{plate}',
      font=font, fontSize=lineHeight,fit='shrink',
      color=oldText.color or 'black',anchorX=x,anchorBias=0.5,
      style={position='absolute',left=0,top=math.floor(y*height-lineHeight/2),
        width=width,height=lineHeight}}
    if font~='plate' then
      node.fontAtlas=atlas
      if bump.spriteImg and FS:fileExists(bump.spriteImg) then node.fontNormalAtlas=bump.spriteImg end
    end
    nodes[#nodes+1]=node
  end
  local fmt={size={width,height},background=diffuse.backgroundImg or 'white',
    normal=bump.backgroundImg,root={type='group',name='root',
      style={width=width,height=height},children=nodes}}
  if cuts and #cuts>0 then fmt.segments=cuts end
  return {name=old.name or path,version=3,type='licenseplate',
    legacyUpper=oldText.toUpperCase~=false,
    vars={plate={type='string',default=#patterns==1 and patterns[1] or patterns,
      charsets=charsets,minLength=0,maxLength=maximum}},
    format={['30-15']=fmt}}
end

local function loadDesign(path)
  if path:match('%.sktemplate%.json$') then return designs.loadDesign(path) end
  return loadLegacyDesign(path)
end

-- BeamNG core/vehicles.lua clamps the fully expanded plate text, not
-- individual {vid}/{vname} tokens. Count UTF-8 characters like that API.
local function clampPlateText(text,design)
  local limit=tonumber(design.vars and design.vars.plate and design.vars.plate.maxLength) or 32
  local pos=1
  for _=1,limit do
    if pos>#text then return text end
    pos=pos+1
    while pos<=#text do
      local byte=text:byte(pos)
      if byte<128 or byte>=192 then break end
      pos=pos+1
    end
  end
  return text:sub(1,pos-1)
end

local function reserveVehicleId()
  local id=math.random(10000,99999)
  while usedIds[id] do id=id==99999 and 10000 or id+1 end
  usedIds[id]=true
  return id
end

local function designForLevel(requestedPath)
  if requestedPath then
    assert(supportedPath(requestedPath) and FS:fileExists(requestedPath),
      'Saved license plate design is unavailable')
  end
  local level=core_levels.getLevelName(getMissionFilename())
  local folder=level and ('vehicles/common/licenseplates/'..level..'/')
  local path=requestedPath or (folder and folder..'licensePlate-default.sktemplate.json' or defaultPath)
  if not FS:fileExists(path) then
    local legacy=folder and folder..'licensePlate-default.json'
    path=legacy and FS:fileExists(legacy) and legacy or defaultPath
  end
  local design=cachedDesigns[path]
  if not design then
    design=loadDesign(path)
    if not (design and design.format and design.format['30-15']) then
      if requestedPath then error('Saved plate design does not support GTA plate format') end
      path=defaultPath
      design=cachedDesigns[path] or loadDesign(path)
    end
    assert(design and design.format and design.format['30-15'],
      'Default license plate template unavailable')
    cachedDesigns[path]=design
  end
  return path,design
end

-- Discover installed map and add-on Skia designs when the user opens the picker.
-- Only templates supporting the GELua 30-15 plate surface are offered.
function M.listDesigns()
  local choices={{path=textOnlyPath,label='Plain White'}}
  local paths=FS:findFiles('vehicles/common/licenseplates/','*.sktemplate.json',-1,true,false) or {}
  local legacyPaths=FS:findFiles('vehicles/common/licenseplates/','*.json',-1,true,false) or {}
  for _,path in ipairs(legacyPaths) do paths[#paths+1]=path end
  paths[#paths+1]=defaultPath
  local seen={[textOnlyPath]=true}
  for _,raw in ipairs(paths) do
    local path=raw:gsub('^/',''):gsub('\\','/')
    if not seen[path] and supportedPath(path) and
      (path:match('%.sktemplate%.json$') or
      (not path:match('platefont%.json$') and not path:match('%.sktemplate%.json$'))) then
      seen[path]=true
      -- External map/mod definitions may be malformed or incompatible.
      local ok,design=pcall(loadDesign,path)
      if ok and design and design.format and design.format['30-15'] then
        local folder=path:match('licenseplates/([^/]+)/') or path
        local filename=path:match('([^/]+)%.json$') or ''
        filename=filename:gsub('%.sktemplate$','')
        local label=folder:gsub('_',' ')
        if filename~='licensePlate-default' then label=label..' / '..filename end
        if not path:match('%.sktemplate%.json$') then label=label..' (Legacy)' end
        choices[#choices+1]={path=path,label=label}
        cachedDesigns[path]=design
      end
    end
  end
  table.sort(choices,function(a,b)
    if a.path==textOnlyPath then return true end
    if b.path==textOnlyPath then return false end
    return a.label:lower()<b.label:lower()
  end)
  return choices
end

function M.maxTextLength()
  local _,design=designForLevel()
  return math.max(1,math.min(32,math.floor(tonumber(design.vars and design.vars.plate and design.vars.plate.maxLength) or 32)))
end
function M.isPlateMaterial(def)
  local name=(def.mapTo or def.name or ''):lower()
  if name:match('_carplate$') or name:match('_carplate_base$') then return true end
  for _,stage in ipairs(def.Stages or {}) do
    local path=stage.baseColorMap
    if type(path)=='string' and path:lower():match('carplate%.color%.png$') then return true end
  end
  return false
end

function M.override(def,plate)
  if not plate or not M.isPlateMaterial(def) then return def,false end
  local result=deepcopy(def)
  local stage=result.Stages[1]
  stage.baseColorMap=plate.diffuse
  stage.normalMap=plate.normal
  stage.roughnessMap=plate.specular
  stage.metallicMap=plate.metallic
  stage.baseColorFactor={1,1,1,1}
  stage.metallicFactor=1
  stage.roughnessFactor=1
  stage.normalMapUseUV=0
  stage.retroreflectivity=0.2
  result.dynamicCubemap=true
  stage.colorPaletteMap=nil
  return result,true
end

function M.updateRuntime(name,def,plate)
  if not M.isPlateMaterial(def) or not plate then return end
  local mat=scenetree.findObject(name)
  if not mat then return end
  local stages=M.override(def,plate).Stages
  for index,stage in ipairs(stages) do
    for _,field in ipairs({'baseColorMap','normalMap','roughnessMap','metallicMap'}) do
      mat:setField(field,index-1,stage[field] or '')
    end
  end
  mat:flush()
  mat:reload()
end
local function deleteFiles(plate)
  if not plate then return end
  for _,path in ipairs(plate.files) do
    if FS:fileExists(path) then FS:removeFile(path) end
  end
end

-- Recover generated PNG maps left by interrupted sessions or failed teardown.
-- Active owners retain their maps across extension and mission lifecycle hooks.
function M.cleanupStaleFiles()
  local ok,paths=pcall(FS.findFiles,FS,'/temp','envtraffic_plate_*.png',0,false,false)
  if not ok or type(paths)~='table' then return 0,0 end
  local deleted,failed=0,0
  for _,path in ipairs(paths) do
    local tag=path:match('^/temp/envtraffic_plate_(%d+_%d+_%d%d%d%d%d%d%d)%.png$')
      or path:match('^/temp/envtraffic_plate_(%d+_%d+_%d%d%d%d%d%d%d)_[nsm]%.png$')
    if tag and not activeTags[tag] then
      local removed,result=pcall(FS.removeFile,FS,path)
      if removed and result~=false and not FS:fileExists(path) then
        deleted=deleted+1
      else
        failed=failed+1
      end
    end
  end
  return deleted,failed
end

function M.new(instanceId,cachePrefix)
  local owner={}
  local current,virtualId
  local function renderPlate(model,explicitText,requestedDesign)
    local path,design=designForLevel(requestedDesign)
    -- Use the same variables as BeamNG's ordinary per-vehicle generator.
    -- GELua has no JBeam ID, so assign a unique five-digit virtual ID.
    if not virtualId then virtualId=reserveVehicleId() end
    local vehicleKey={getId=function() return virtualId end,
      getJBeamFilename=function() return model end,
      getDynDataFieldbyName=function(_,field)
        if field=='licenseFormats' then return '["30-15"]' end
      end}
    local supplied=explicitText~=nil and explicitText or skia.generateText(design,vehicleKey)
    if design.legacyUpper then supplied=supplied:upper() end
    local text=clampPlateText(supplied,design)
    local render=skia.resolveFormat(design,'30-15',text,vehicleKey)
    assert(render,'Skia plate format 30-15 not renderable')
    render.emboss=math.max(render.emboss or 0,5)
    serial=serial+1
    local tag=string.format('%d_%d_%07d',instanceId,serial,math.random(1000000,9999999))
    -- The native PNG API writes the diffuse map at the exact supplied path.
    local prefix=cachePrefix or '/temp/envtraffic_plate_'..tag
    local file=prefix..'.png'
    local plate={tag=tag,text=text,design=path,
      maxLength=math.max(1,math.min(32,math.floor(tonumber(design.vars and design.vars.plate and design.vars.plate.maxLength) or 32))),diffuse=file,
      files={file,prefix..'_n.png',prefix..'_s.png',prefix..'_m.png'}}
    local success,drawn
    if startup.active then success,drawn=pcall(startup.call,'plates.Skia.renderPNG',templateRenderMapsPng,jsonEncode(render),file)
    else success,drawn=pcall(templateRenderMapsPng,jsonEncode(render),file) end
    if not success or drawn~=true or not FS:fileExists(file) then
      deleteFiles(plate)
      return nil,'Native Skia PNG output failed for '..path..': '..tostring(drawn)
    end
    -- Skia's companion maps use the image stem, not the complete .png path.
    -- Only reference maps that the native renderer actually wrote.
    plate.normal=FS:fileExists(prefix..'_n.png') and prefix..'_n.png' or nil
    plate.specular=FS:fileExists(prefix..'_s.png') and prefix..'_s.png' or nil
    plate.metallic=FS:fileExists(prefix..'_m.png') and prefix..'_m.png' or nil
    current=plate
    if not cachePrefix then activeTags[plate.tag]=true end
    return current
  end
  function owner.prepare(model)
    if current then return current end
    -- User-supplied level templates and a native render call are external
    -- boundaries. A broken plate cannot prevent the car from spawning.
    local ok,result,reason=pcall(renderPlate,model)
    if not ok then
      if virtualId then usedIds[virtualId]=nil;virtualId=nil end
      return nil,result
    end
    return result,reason
  end
  function owner.setText(model,text,design)
    if type(text)~='string' then return false,'Invalid license plate text' end
    -- A new tag forces new textures/skins; the old plate is kept until
    -- native actor replacement completes, so failures can roll back.
    local previous=current
    local ok,nextPlate,reason=pcall(renderPlate,model,text,design)
    if not ok then return false,nextPlate end
    if not nextPlate then return false,reason end
    return true,previous
  end
  function owner.commit(previous)
    if previous and previous~=current then
      activeTags[previous.tag]=nil
      deleteFiles(previous)
    end
  end
  function owner.rollback(previous)
    if current~=previous then
      activeTags[current.tag]=nil
      deleteFiles(current)
      current=previous
    end
  end
  owner.isPlateMaterial=M.isPlateMaterial
  function owner.info() return current end
  function owner.maxTextLength() return current and current.maxLength or M.maxTextLength() end
  function owner.updateRuntime(name,def) return M.updateRuntime(name,def,current) end
  function owner.override(def) return M.override(def,current) end
  function owner.release()
    if not cachePrefix then
      if current then activeTags[current.tag]=nil end
      deleteFiles(current)
    end
    if virtualId then usedIds[virtualId]=nil;virtualId=nil end
    current=nil
  end
  return owner
end
-- Ambient textures are map/model resources, not vehicle-owned files.
-- A manifest is the completion marker and records optional maps actually rendered.
local function ambientPlate(model,instanceId)
  local level=core_levels.getLevelName(getMissionFilename())
  assert(level and level:match('^[%w_%-]+$') and model:match('^[%w_%-]+$'), 'Invalid ambient plate cache key')
  local root='/temp/envtraffic/plates'
  local mapDir=root..'/'..level
  local dir=mapDir..'/'..model
  local prefix=dir..'/plate'
  local manifest=dir..'/plate.json'
  local plate
  if FS:fileExists(manifest) then
    local ok,value=pcall(jsonReadFile,manifest)
    plate=ok and value
    if type(plate)=='table' and plate.version==1 and type(plate.tag)=='string'
        and plate.tag:match('^%d+_%d+_%d%d%d%d%d%d%d$') and type(plate.text)=='string'
        and type(plate.design)=='string' and type(plate.maxLength)=='number'
        and FS:fileExists(prefix..'.png')
        and (not plate.normal or FS:fileExists(prefix..'_n.png'))
        and (not plate.specular or FS:fileExists(prefix..'_s.png'))
        and (not plate.metallic or FS:fileExists(prefix..'_m.png')) then
      plate.diffuse=prefix..'.png'
      plate.normal=plate.normal and prefix..'_n.png' or nil
      plate.specular=plate.specular and prefix..'_s.png' or nil
      plate.metallic=plate.metallic and prefix..'_m.png' or nil
      return plate
    end
    FS:removeFile(manifest)
  end
  FS:directoryCreate('/temp/envtraffic')
  FS:directoryCreate(root)
  FS:directoryCreate(mapDir)
  FS:directoryCreate(dir)
  -- Remove an incomplete generation before rendering so stale companion maps
  -- cannot be mistaken for maps produced by this invocation.
  for _,suffix in ipairs({'.png','_n.png','_s.png','_m.png'}) do
    local file=prefix..suffix
    if FS:fileExists(file) then FS:removeFile(file) end
  end
  local owner=M.new(instanceId,prefix)
  local err
  plate,err=owner.prepare(model)
  owner.release()
  if not plate then return nil,err end
  local written=jsonWriteFile(manifest,{version=1,tag=plate.tag,text=plate.text,design=plate.design,maxLength=plate.maxLength,
    normal=plate.normal~=nil,specular=plate.specular~=nil,metallic=plate.metallic~=nil},true)
  if written==false or not FS:fileExists(manifest) then
    deleteFiles(plate)
    return nil,'Cannot publish ambient plate manifest: '..manifest
  end
  return plate
end
function M.prepareAmbient(model,instanceId)
  local ok,plate,err=pcall(ambientPlate,model,instanceId)
  if not ok then return nil,plate end
  return plate,err
end

function M._installStartupTiming(C)
  C.wrap(M,'prepareAmbient','presentation.carLicensePlates.prepareAmbient',false,function(model) return model end)
  C.wrap(M,'new','presentation.carLicensePlates.new',false)
  C.bind('presentation.carLicensePlates.loadDesign',loadDesign,function(f) loadDesign=f end,false)
  C.bind('presentation.carLicensePlates.loadLegacyDesign',loadLegacyDesign,function(f) loadLegacyDesign=f end,false)
end
return M
