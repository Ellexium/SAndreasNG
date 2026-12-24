-- Recovered SA audio catalogue. Mounted bank manifests own model identity;
-- profile families own immutable sample assignments. Resolve at vehicle discovery.
local M={}
local ROOT='/art/sounds/envtraffic/'
local function file(bank,sample)
  return string.format('%saircraftEngineSFX/Bank_%03d/sound_%03d.wav',ROOT,bank,sample+1)
end
local function heli(bank)
  return {front=file(bank,0),rear=file(bank,1),distant=file(132,3)}
end
local apache,maverick,r22=heli(6),heli(79),heli(98)
local rc={front=file(102,0),rc=true}
local function prop(bank)
  return {kind='prop',front=file(bank,0),rear=file(bank,1),near=file(132,17),distant=file(132,16)}
end
local single,fast,twin=prop(114),prop(47),prop(128)
local function jet(base,thrust,distant)
  return {kind='jet',front=file(132,10),rear=file(132,11),thrust=file(132,26),distant=file(132,14),
    base=10^(base/20),thrustDb=thrust,distantGain=10^(distant/20)}
end
local smallJet=jet(8,0,-100)
local airliner=jet(20,6,-8)
local cargo=jet(8,0,-12)
local rcPlane={kind='rc',front=file(100,0)}
local heliFamilies={APACHE=apache,MAVERICK=maverick,R22=r22,RC_HELI_P=rc}
local planeFamilies={SINGLEPROP=single,FASTPROP=fast,TWINPROP=twin,RC_CAR_P=rcPlane}
local jetFamilies={small=smallJet,airliner=airliner,cargo=cargo}
local byId,byName,carBanks={},{},{}
M.planeLayers={'front','rear','near','distant','thrust'}
local function read(path)
  local ok,j=pcall(jsonReadFile,path)
  if ok and type(j)=='table' then return j end
  log('W','EnvTraffic.SAEngineProfiles','Unreadable audio metadata: '..path)
end
local function manifests(dir,visit)
  local paths=FS:findFiles(ROOT..dir..'/','vehicle_mapping.json',-1,true,false)
  table.sort(paths)
  for _,path in ipairs(paths) do
    local j=read(path)
    local folder=path:match('^(.*[/])vehicle_mapping%.json$')
    if j and folder and type(j.vehicles)=='table' and type(j.bank_name)=='string' then visit(j,folder) end
  end
end
local function index(v,kind,profile)
  if type(v.model_id)~='number' or type(v.model)~='string' then return end
  local name=v.model:lower()
  local old=byId[v.model_id]
  if old then
    if old.name~=name or old.kind~=kind or old.profile~=profile then
      log('E','EnvTraffic.SAEngineProfiles','Conflicting audio identity: '..v.model_id..' '..name)
    end
    return
  end
  if byName[name] then
    log('E','EnvTraffic.SAEngineProfiles','Duplicate audio template: '..name)
    return
  end
  local entry={name=name,kind=kind,profile=profile}
  byId[v.model_id]=entry;byName[name]=entry
end
function M.refresh()
  byId,byName,carBanks={},{},{}
  manifests('ambientEngineSFX',function(j,folder)
    local bank
    for _,v in ipairs(j.vehicles) do
      if v.audio_type=='AE_CAR' and type(v.engine_volume_offset_db)=='number' then
        if not bank then
          if not FS:fileExists(folder..'sound_001.wav') or not FS:fileExists(folder..'sound_002.wav') then
            log('W','EnvTraffic.SAEngineProfiles','Missing engine pair: '..folder);break
          end
          bank={folder=folder,name=j.bank_name}
          carBanks[#carBanks+1]=bank
        end
        index(v,'car',{bank=folder,gain=10^(v.engine_volume_offset_db/20)})
      end
    end
  end)
  local jets=read('/art/envtraffic/saJetAudioProfiles.json') or {}
  manifests('aircraftEngineSFX',function(j)
    for _,v in ipairs(j.vehicles) do
      local kind,profile
      if v.audio_type=='AE_AIRCRAFT_HELICOPTER' or (v.audio_type=='AE_SPECIAL' and v.player_bank=='RC_HELI_P') then
        kind='heli';profile=heliFamilies[v.player_bank]
      elseif v.audio_type=='AE_AIRCRAFT_PLANE' or (v.audio_type=='AE_SPECIAL' and v.player_bank=='RC_CAR_P') then
        kind='plane';profile=planeFamilies[v.player_bank]
        if v.bank_role=='shared_jet_runtime' then profile=jetFamilies[jets[tostring(v.model_id)]] end
      end
      if profile then index(v,kind,profile) end
    end
  end)
end
function M.carBanks() return carBanks end
function M.resolve(desc,kind)
  local source=type(desc.source)=='table' and desc.source or {}
  local provenance
  if kind=='car' then provenance=source.audio else provenance=source.audioSFX end
  local marker=kind=='car' and '#audioTemplate=' or '#audioSFXTemplate='
  local donor=type(provenance)=='string' and provenance:match(marker..'([%w_%-]+)$')
  local entry
  if donor then
    entry=byName[donor:lower()]
  elseif not source.modDefinition and desc.sourceGame=='GTA_SA' then
    local ide=type(desc.ide)=='table' and desc.ide.values
    local ideId=type(ide)=='table' and tonumber(ide.model_id) or nil
    local id=tonumber(desc.modelId)
    if desc.modelId==nil then id=ideId end
    if id and (not ideId or id==ideId) then entry=byId[id] end
  end
  if entry and entry.kind==kind then return entry.profile end
  -- Non-car SA audio types are intentionally outside the ordinary-car mixer.
  if kind~='car' or donor or source.modDefinition then
    log('W','EnvTraffic.SAEngineProfiles','Unresolved '..kind..' audio profile: '..desc.id)
  end
end
-- Directional samples have dedicated sample pools. Cone properties are set
-- before registration; they never change while a voice is borrowed.
local frontCone={direction=1,outsideGain=.33}
local rearCone={direction=-1,outsideGain=.5}
local function eachMixSample(mix,fn)
  for _,layer in ipairs(M.planeLayers) do
    local path=mix[layer]
    if path then
      local cone
      if layer=='front' and mix.rear then cone=frontCone
      elseif layer=='rear' then cone=rearCone end
      fn(path,cone)
    end
  end
end
M.legacyMaverickAudio={
  engineMain="/art/sounds/envtraffic/helicopters/maverick/maverick_engine_b079_s002.wav",
  engineLayer="/art/sounds/envtraffic/helicopters/maverick/maverick_engine_more_treble_b079_s001.wav",
  rearRotor="/art/sounds/envtraffic/helicopters/maverick/maverick_rear_rotor.wav"
}
function M.usesLegacyMaverick(desc)
  return desc.saEngineProfile==maverick
end
function M.eachHeliSample(fn)
  for _,mix in ipairs({apache,r22,rc}) do eachMixSample(mix,fn) end
end
function M.eachPlaneSample(fn)
  for _,profile in ipairs({single,fast,twin,smallJet,rcPlane}) do
    eachMixSample(profile,fn)
  end
end
return M
