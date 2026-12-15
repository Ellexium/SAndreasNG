-- ImVehFt EML emergency lights for the standalone manual EnvTraffic car.
-- ImVehFt EML switch values are ABSOLUTE timestamps within each channel cycle.
-- E.g. 100,250 means 100ms then 150ms, cycling at 250ms.
-- DFF lamp normals determine the outward axis for both emergency light types.
local M={}
local sceneFolders=require('envTraffic/presentation/sceneFolders')
local native=require('envTraffic/presentation/hybridNative')
local transformGate=require('envTraffic/presentation/transformGate')
local storage=require('envTraffic/config/storage')
local lightConePose=require('envTraffic/presentation/lightConePose')
local TAG='EnvTrafficEML'
local MAX_CHANNELS=32
local CONE_SETTINGS='emergency_spotlight_tuning.json'
local coneAngle=213
local originOffsetM=-0.11
local emitterMode='spotlight'
local settingsLoaded=false
local function clampedAngle(value)
  local n=tonumber(value)
  if not n or n~=n or n==math.huge or n==-math.huge then return nil end
  return math.floor(math.max(30,math.min(360,n))+0.5)
end
local function innerAngle(outer)
  return math.min(outer-1,math.max(5,math.floor(outer*0.7+0.5)))
end
local function validOffset(value)
  local n=tonumber(value)
  if not n or n~=n or n==math.huge or n==-math.huge then return nil end
  local limited=math.max(-5,math.min(5,n))
  return (limited<0 and -1 or 1)*math.floor(math.abs(limited)*100+0.5)/100
end
local function validMode(value)
  return value=='spotlight' or value=='pointlight'
end
local function persist()
  return storage.writeSetting(CONE_SETTINGS,{version=2,outerAngle=coneAngle,
    originOffsetM=originOffsetM,emitterMode=emitterMode})
end
function M.loadSettings()
  if settingsLoaded then return true end
  settingsLoaded=true
  local value=storage.readSetting(CONE_SETTINGS)
  if type(value)=='table' then
    coneAngle=clampedAngle(value.outerAngle) or coneAngle
    originOffsetM=validOffset(value.originOffsetM) or originOffsetM
    if validMode(value.emitterMode) then emitterMode=value.emitterMode end
  end
  return value~=nil
end
function M.getConeAngle()
  if not settingsLoaded then M.loadSettings() end
  return coneAngle
end
function M.getOriginOffset()
  if not settingsLoaded then M.loadSettings() end
  return originOffsetM
end
function M.getEmitterMode()
  if not settingsLoaded then M.loadSettings() end
  return emitterMode
end
function M.setConeAngle(value,state)
  local angle=clampedAngle(value)
  if not angle then return false,'Invalid EML spotlight angle' end
  if not settingsLoaded then M.loadSettings() end
  if angle==coneAngle then return true end
  local previous=coneAngle
  coneAngle=angle
  local ok,err=persist()
  if not ok then coneAngle=previous;return false,err end
  if state then
    state.coneAngle=angle
    for _,obj in pairs(state.spotLights) do
      obj:setField('outerAngle',0,tostring(angle))
      obj:setField('innerAngle',0,tostring(innerAngle(angle)))
    end
  end
  return true
end

local function validPosition(p)
  if type(p)~='table' or #p~=3 then return false end
  for i=1,3 do
    local n=tonumber(p[i])
    if not n or n~=n or math.abs(n)>60 then return false end
  end
  return true
end
local function validMesh(s)
  return type(s)=='string' and #s>0 and #s<160 and s:match('^[%w_%-]+$')~=nil
end
local function normalizeDirection(p)
  if type(p)~='table' or #p~=3 then return nil end
  local x,y,z=tonumber(p[1]),tonumber(p[2]),tonumber(p[3])
  if not x or not y or not z or x~=x or y~=y or z~=z
    or math.abs(x)>10 or math.abs(y)>10 or math.abs(z)>10 then return nil end
  local len=math.sqrt(x*x+y*y+z*z)
  if len<1e-5 then return nil end
  return {x/len,y/len,z/len}
end
local function defaultDirection(position)
  -- Older siren.json has DFF dummy positions but no DFF lens normal.
  -- Aim clear of the body: forward grille or rear fixtures, upward roof lamps.
  if position then
    local x,y,z=position[1],position[2],position[3]
    if y<-0.9 and z<0.35 then return {0,-1,0} end
    if y>0.9 and z<0.35 then return {0,1,0} end
  end
  return {0,0,1}
end
function M.validate(raw,hybrid)
  if type(raw)~='table' or tonumber(raw.schemaVersion)~=2
    or raw.type~='ImVehFt_EML' or raw.coordinateSpace~='convertedDAE'
    or type(raw.channels)~='table' or #raw.channels<1 or #raw.channels>MAX_CHANNELS then
    return nil,'Unsupported siren.json schema or empty emergency-light channels'
  end
  if type(hybrid)~='table' or type(hybrid.lamps)~='table' then
    return nil,'siren.json requires a hybrid native light actor'
  end
  local available={}
  for _,lamp in ipairs(hybrid.lamps) do
    if type(lamp.role)=='string' then
      local group=available[lamp.role]
      if not group then group={};available[lamp.role]=group end
      group[#group+1]=lamp.states
    end
  end
  local channels,used={},{}
  local usable=0
  local positionedEmitters,authoredDirections=0,0
  for _,src in ipairs(raw.channels) do
    local id=tonumber(src.id)
    if not id or id%1~=0 or id<1 or id>MAX_CHANNELS or used[id] then
      return nil,'Invalid or duplicate EML channel id'
    end
    used[id]=true
    local pattern=src.pattern
    if type(pattern)~='table' or pattern.mode~='eml_switch_sequence'
      or type(pattern.switchingTimesMs)~='table'
      or (pattern.startingState~=0 and pattern.startingState~=1) then
      return nil,'Invalid EML switching sequence for channel '..id
    end
    local times,boundaries,period={},{},0
    if #pattern.switchingTimesMs>64 then return nil,'Too many EML switches for channel '..id end
    -- ImVehFt values are cumulative switching timestamps, not interval
    -- durations. The AVS ImVehFt adapter decodes them by subtracting the
    -- preceding timestamp. Store those positive durations for playback.
    -- The FINAL timestamp is the channel's cycle length, not a fixed 1s
    -- loop and not the sum of the raw timestamps.
    for _,value in ipairs(pattern.switchingTimesMs) do
      local boundary=tonumber(value)
      if not boundary or boundary~=boundary or boundary<=period or boundary>60000 then
        return nil,'Invalid/non-increasing EML switching timestamp on channel '..id
      end
      times[#times+1]=boundary-period
      boundaries[#boundaries+1]=boundary
      period=boundary
    end
    if #times==0 then return nil,'Empty EML pattern on channel '..id end
    local parts=src.nativeMeshes and src.nativeMeshes.parts
    parts=type(parts)=='table' and parts or {}
    local nativeGroup=available[string.format('siren_%02d',id)] or {}
    local found=false
    for _,part in ipairs(parts) do
      if not validMesh(part.off) or not validMesh(part.on) then
        return nil,'Invalid EML native mesh name on channel '..id
      end
      local matched=false
      for _,nativeRec in ipairs(nativeGroup) do
        if nativeRec.off==part.off and nativeRec.on==part.on then
          matched=true
          break
        end
      end
      if not matched then
        return nil,'Siren mesh names disagree with vehicle.json for channel '..id..'; reconvert vehicle'
      end
      found=true
    end
    local position=validPosition(src.position) and src.position
    local size=math.max(0,math.min(4,tonumber(src.coronaSize) or 0))
    if found or (position and size>0) then usable=usable+1 end
    if position and size>0 then positionedEmitters=positionedEmitters+1 end
    local rgb=src.colorRGB
    if type(rgb)~='table' or #rgb~=3 then
      return nil,'Missing EML RGB on channel '..id
    end
    local color={}
    for i=1,3 do
      local v=tonumber(rgb[i])
      if not v or v~=v or v<0 or v>255 then return nil,'Invalid EML RGB on channel '..id end
      color[i]=v/255
    end
    local parent=tonumber(src.parentId) or 0
    if parent%1~=0 or parent<0 or parent>MAX_CHANNELS or parent==id then
      return nil,'Invalid EML parent channel '..id
    end
    local authoredDirection=normalizeDirection(src.direction)
    if authoredDirection and position and size>0 then authoredDirections=authoredDirections+1 end
    local direction=authoredDirection or defaultDirection(position)
    -- Baseline emitter sits 3.5cm beyond the lens before user offset.
    local lightLocal=position and {position[1]+0.035*direction[1],
      position[2]+0.035*direction[2],position[3]+0.035*direction[3]}
    channels[#channels+1]={
      id=id,parentId=parent,position=position,color=color,
      lightLocal=lightLocal,direction=direction,
      alpha=math.max(0,math.min(255,tonumber(src.colorAlpha) or 255))/255,
      coronaSize=size,
      durations=times,boundaries=boundaries,periodMs=period,initial=pattern.startingState,
      flashInertia=tonumber(src.flashInertia) or 0,
      lightType=tonumber(src.lightType) or 0,
    }
  end
  if usable==0 then return nil,'No usable emergency lamp meshes or positioned light emitters in siren.json' end
  return {raw=raw,channels=channels,count=#channels,visibleCount=usable,
    positionedEmitters=positionedEmitters,authoredDirections=authoredDirections}
end

local function makeSpotlight(state,ch)
  local obj=createObject('SpotLight')
  if not obj then
    log('W',TAG,'SpotLight unavailable for EML channel '..ch.id)
    return nil
  end
  local name='envTraffic_eml_spot_'..tostring(state.serial)..'_'..ch.id
  local range=math.max(6,math.min(12,5+ch.coronaSize*2.5))
  local r,g,b=ch.color[1],ch.color[2],ch.color[3]
  -- Use the same nominal on-axis intensity as the optional PointLight.
  local candela=math.max(400,2000*ch.alpha)
  local fields={range=range,innerAngle=innerAngle(state.coneAngle),outerAngle=state.coneAngle,
    intensity=candela,intensityUnit='cd',brightness=1,
    color=string.format('%.4f %.4f %.4f 1',r,g,b),
    castShadows='0',isEnabled='0'}
  for k,value in pairs(fields) do obj:setField(k,0,tostring(value)) end
  obj.canSave=false
  obj:registerObject(name)
  if state.owner then sceneFolders.add(state.owner,'EmergencyLights',obj,'SpotLights')
  elseif scenetree and scenetree.MissionGroup then scenetree.MissionGroup:addObject(obj.obj) end
  return obj
end

local function makePointLight(state,ch)
  local obj=createObject('PointLight')
  if not obj then
    log('W',TAG,'PointLight unavailable for EML channel '..ch.id)
    return nil
  end
  local name='envTraffic_eml_point_'..tostring(state.serial)..'_'..ch.id
  local radius=math.max(6,math.min(12,5+ch.coronaSize*2.5))
  local r,g,b=ch.color[1],ch.color[2],ch.color[3]
  local lumens=math.max(400,2000*ch.alpha)*(4*math.pi)
  local fields={radius=radius,intensity=lumens,intensityUnit='lm',brightness=1,
    color=string.format('%.4f %.4f %.4f 1',r,g,b),
    castShadows='0',sourceRadius='0.03',isEnabled='0'}
  for k,value in pairs(fields) do obj:setField(k,0,tostring(value)) end
  obj.canSave=false
  obj:registerObject(name)
  if state.owner then sceneFolders.add(state.owner,'EmergencyLights',obj,'PointLights')
  elseif scenetree and scenetree.MissionGroup then scenetree.MissionGroup:addObject(obj.obj) end
  return obj
end

local function cacheOffsets(state)
  local offset=state.originOffsetM
  for _,ch in ipairs(state.config.channels) do
    if ch.lightLocal then
      local p,d=ch.lightLocal,ch.direction
      state.offsetPositions[ch.id]={p[1]+d[1]*offset,p[2]+d[2]*offset,p[3]+d[3]*offset}
    end
  end
end
local function lightSet(state,mode)
  local set=mode=='spotlight' and state.spotLights or state.pointLights
  local make=mode=='spotlight' and makeSpotlight or makePointLight
  for _,ch in ipairs(state.config.channels) do
    if ch.coronaSize>0 and ch.lightLocal and not set[ch.id] then
      local obj=make(state,ch)
      if not obj then return nil,'Cannot create '..mode..' for EML channel '..ch.id end
      set[ch.id]=obj
    end
  end
  return set
end

local nextSerial=0
function M.create(config,owner)
  if not config then return nil end
  nextSerial=nextSerial+1
  local state={config=config,owner=owner,serial=nextSerial,coneAngle=M.getConeAngle(),
    originOffsetM=M.getOriginOffset(),mode=M.getEmitterMode(),clockMs=0,
    spotLights={},pointLights={},points={},offsetPositions={},
    states={},rawStates={},nextSwitchMs={},lastPose={},
    poseGeneration=0,placedGeneration={},active=false}
  cacheOffsets(state)
  state.points=lightSet(state,state.mode) or {}
  return state
end
function M.setMissionDormant(state,value)
  if not state then return end
  for id,obj in pairs(state.points) do
    if state.states[id] then obj:setLightEnabled(not value) end
  end
end
function M.setEnabled(state,enabled,car)
  if not state then return false end
  enabled=enabled==true
  if enabled==state.active then return state.active end
  state.active=enabled
  state.clockMs=0
  if enabled then
    -- Restart every channel at its initial phase, including re-enables.
    for _,ch in ipairs(state.config.channels) do state.nextSwitchMs[ch.id]=nil end
  else
    for _,ch in ipairs(state.config.channels) do
      local id=ch.id
      if state.states[id] then
        if car then native.setEmergencyChannel(car,id,false) end
        local obj=state.points[id]
        if obj then obj:setLightEnabled(false) end
      end
      state.states[id]=false
    end
  end
  return state.active
end

-- The EML switch times are absolute channel-cycle boundaries. Re-evaluate
-- only when one is crossed, not once per render frame. A phase lookup handles
-- arbitrarily large sim-time steps without replaying skipped transitions.
local function refreshRawState(state,ch,now)
  local phase=now%ch.periodMs
  local boundaries=ch.boundaries
  local nextIndex=1
  while phase>=boundaries[nextIndex] do nextIndex=nextIndex+1 end
  local id=ch.id
  state.rawStates[id]=(ch.initial==1) ~= (nextIndex%2==0)
  state.nextSwitchMs[id]=now-phase+boundaries[nextIndex]
end

-- Share the presentation transform threshold; cache only accepted poses.
local function poseChanged(state,pose,drop)
  if not pose then return false end
  local last=state.lastPose
  local offset=drop or 0
  if last and last[1] and state.lastDrop==offset
      and not transformGate.changed(last,pose.pos,pose.right,pose.forward) then
    return false
  end
  state.lastPose=transformGate.capture(last,pose.pos,pose.right,pose.forward)
  state.lastDrop=offset
  return true
end

local function place(obj,ch,pose,drop,state)
  local p=state.offsetPositions[ch.id]
  if state.mode=='spotlight' then
    lightConePose.place(obj,p,ch.direction,pose,drop)
  else
    local pos,r,f,u=pose.pos,pose.right,pose.forward,pose.up
    local x,y,z=p[1],p[2],p[3]+(drop or 0)
    obj:setPosition(vec3(pos.x-r.x*x-f.x*y+u.x*z,
      pos.y-r.y*x-f.y*y+u.y*z,pos.z-r.z*x-f.z*y+u.z*z))
  end
end

function M.setOriginOffset(value,state,pose,drop)
  local offset=validOffset(value)
  if not offset then return false,'Invalid EML origin offset' end
  if not settingsLoaded then M.loadSettings() end
  if offset==originOffsetM then return true end
  local old=originOffsetM
  originOffsetM=offset
  local ok,err=persist()
  if not ok then originOffsetM=old;return false,err end
  if state then
    state.originOffsetM=offset
    cacheOffsets(state)
    state.placedGeneration={}
    if pose and state.active then
      for _,ch in ipairs(state.config.channels) do
        local obj=state.points[ch.id]
        if obj and state.states[ch.id] then
          place(obj,ch,pose,drop,state)
          state.placedGeneration[ch.id]=state.poseGeneration
        end
      end
    end
  end
  return true
end

function M.setEmitterMode(mode,state,pose,drop)
  if not validMode(mode) then return false,'Invalid EML light type' end
  if not settingsLoaded then M.loadSettings() end
  if mode==emitterMode and (not state or state.mode==mode) then return true end
  local newLights
  if state then
    local err
    newLights,err=lightSet(state,mode)
    if not newLights then return false,err end
  end
  local old=emitterMode
  emitterMode=mode
  local ok,err=persist()
  if not ok then emitterMode=old;return false,err end
  if state then
    local oldLights=state.points
    for _,ch in ipairs(state.config.channels) do
      local id=ch.id
      if state.active and state.states[id] and oldLights[id] then
        oldLights[id]:setLightEnabled(false)
      end
    end
    state.mode=mode
    state.points=newLights
    state.placedGeneration={}
    if pose and state.active then
      for _,ch in ipairs(state.config.channels) do
        local id=ch.id
        local obj=newLights[id]
        if obj and state.states[id] then
          place(obj,ch,pose,drop,state)
          state.placedGeneration[id]=state.poseGeneration
          obj:setLightEnabled(true)
        end
      end
      state.modeSyncPending=false
    else
      state.modeSyncPending=state.active
    end
  end
  return true
end

function M.update(state,car,pose,drop,dtSim)
  if not state or not car or not state.active then return end
  local now=state.clockMs+dtSim*1000
  state.clockMs=now
  local channels=state.config.channels
  local raw=state.rawStates
  -- Phase 1: update all raw channels before resolving parents. Parents may
  -- appear after children in the converter input; the two-phase order matters.
  for i=1,#channels do
    local ch=channels[i]
    if not state.nextSwitchMs[ch.id] or now>=state.nextSwitchMs[ch.id] then
      refreshRawState(state,ch,now)
    end
  end
  drop=drop or 0
  if poseChanged(state,pose,drop) then state.poseGeneration=state.poseGeneration+1 end
  local states,points=state.states,state.points
  for i=1,#channels do
    local ch=channels[i]
    local id=ch.id
    local on=raw[id]
    if ch.parentId>0 then on=on and raw[ch.parentId]==true end
    local previous=states[id]
    local changed=previous~=on
    if changed then
      states[id]=on
      native.setEmergencyChannel(car,id,on)
    end
    local obj=points[id]
    if obj then
      if on and pose and state.placedGeneration[id]~=state.poseGeneration then
        place(obj,ch,pose,drop,state)
        state.placedGeneration[id]=state.poseGeneration
      end
      if (changed or state.modeSyncPending) and (on or previous==true) then obj:setLightEnabled(on) end
    end
  end
  state.modeSyncPending=false
end
function M.destroy(state,car)
  if not state or state.destroyed then return end
  -- A failed spawn can have already removed the parent SimGroup. Cached
  -- userdata then points to deleted objects, so resolve by registered name.
  -- This function is for whole-car teardown, not an in-place light toggle.
  local lookup=scenetree and scenetree.findObject
  for id,object in pairs(state.spotLights) do
    local name='envTraffic_eml_spot_'..state.serial..'_'..id
    local live=lookup and lookup(name) or (not lookup and object)
    if live then live:delete() end
  end
  for id,object in pairs(state.pointLights) do
    local name='envTraffic_eml_point_'..state.serial..'_'..id
    local live=lookup and lookup(name) or (not lookup and object)
    if live then live:delete() end
  end
  state.active=false
  state.destroyed=true
  state.points={}
  state.spotLights={}
  state.pointLights={}
end
return M
