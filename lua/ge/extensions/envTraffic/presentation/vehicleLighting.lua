-- Native converter imvehft RGB material roles, no JBeam/glowMap discovery.
-- All emissive states are compiled ONCE at spawn. Runtime switches only PM visibility.
local M={}
local catalog=require('envTraffic/catalog/catalog')
local materials=require('envTraffic/presentation/materials')
local headlightConfig=require('envTraffic/presentation/headlightConfig')
local transitions=0
function M.getTransitionCount() return transitions end
-- Materials may be compiled at spawn, but light transitions never reload them.
function M.getRuntimeReloadCount() return 0 end
function M.reset()
  transitions=0
end
function M.getRules(model)
  local desc=catalog.getDefinition(model)
  return (desc and desc.lighting and desc.lighting.matchedMaterials) or {}
end
function M.create(model,source,defs,name,owned,vehicleDef)
  local rule=M.getRules(model)[source]
  if not rule or type(rule.states)~='table' then return nil end
  local base=defs and defs[rule.states.off or source]
  if type(base)~='table' then return nil end
  local states={}
  for state,matName in pairs(rule.states) do
    local mat=defs and defs[matName]
    local stage=mat and mat.Stages and mat.Stages[1]
    if stage and stage.emissiveMap then
      states[state]={map=stage.emissiveMap,factor=stage.emissiveFactor or {1,1,1},nits=tonumber(stage.emissiveIntensityNits) or 0}
    end
  end
  if not next(states) then return nil end
  local role=tostring(rule.role or '')
  local headlight=(role=='headlight_left' or role=='headlight_right'
    or role=='foglight_left' or role=='foglight_right') and headlightConfig.resolve(vehicleDef) or nil
  if headlight and states.on then
    -- Only illuminate headlight roles. Indicators/reverse/tails keep converter colors.
    states.on.factor=headlight.emissiveRGB
    states.on.nits=states.on.nits*headlight.lowBeamMultiplier
  end
  -- Never synthesize a dim running lamp from a brake-only (brake_spec)
  -- material: the DFF explicitly marked it brake-only. Dedicated nightlights
  -- and standard 185/255 60 0 tail/brake materials carry running states.
  -- The converter's OFF material preserves its authored PBR appearance;
  -- variants differ solely in emissive map/factor/nits. Do NOT register a
  -- mutable per-car material then flush/reload it on every light event.
  local variantNames={}
  local variantObjects={}
  local order={'off','tail','brake','on'}
  for i=1,#order do
    local state=order[i]
    if state=='off' or states[state] then
      local variant={}
      for key,value in pairs(base) do variant[key]=value end
      variant.Stages={}
      for stageIndex,stage in ipairs(base.Stages or {}) do
        local copy={}
        for key,value in pairs(stage) do copy[key]=value end
        variant.Stages[stageIndex]=copy
      end
      if not variant.Stages[1] then variant.Stages[1]={} end
      local v=states[state]
      local stage=variant.Stages[1]
      stage.emissiveMap=v and v.map or ''
      stage.emissiveFactor=v and v.factor or {0,0,0}
      stage.emissiveIntensityNits=v and v.nits or 0
      local matName=materials.register(name..'_'..state,variant,owned,nil,nil,nil,nil,nil,true)
      if not matName then error('cannot register lamp material '..name..'/'..state) end
      variantNames[state]=matName
      variantObjects[state]=scenetree.findObject(matName)
    end
  end
  return {name=variantNames.off,obj=variantObjects.off,
    variantNames=variantNames,variantObjects=variantObjects,
    states=states,role=role,
    headlightDisabled=(role=='headlight_left' or role=='headlight_right')
      and type(vehicleDef)=='table' and type(vehicleDef.headlights)=='table'
      and vehicleDef.headlights.enabled==false or false,
    current=false}

end
-- Headlights/running lights are independently commanded; brake and reverse
-- stay functional in daylight. Indicators are side-specific, with the caller
-- supplying the blink phase rather than ticking every material individually.
function M.update(entry,braking,reversing,lightsOn,indicatorLeft,indicatorRight,foglights)
  local states=entry.states or {}
  local state=nil
  local role=entry.role or ''
  if role=='reverse' then
    if reversing and states.on then state='on' end
  elseif role=='indicator_front_left' or role=='indicator_rear_left' then
    if indicatorLeft and states.on then state='on' end
  elseif role=='indicator_front_right' or role=='indicator_rear_right' then
    if indicatorRight and states.on then state='on' end
  elseif role=='headlight_left' or role=='headlight_right' then
    if lightsOn and not entry.headlightDisabled and states.on then state='on' end
  elseif role=='foglight_left' or role=='foglight_right' then
    if foglights and states.on then state='on' end
  elseif role=='nightlights' then
    if lightsOn and states.tail then state='tail' end
  elseif role=='brake_indicator_left' or role=='brake_indicator_right' then
    local blink = role=='brake_indicator_left' and indicatorLeft or indicatorRight
    if blink and states.on then state='on'
    elseif braking and states.brake then state='brake'
    elseif lightsOn and states.tail then state='tail' end
  elseif role=='brake_left' or role=='brake_right' then
    if braking and states.brake then state='brake'
    elseif lightsOn and states.tail then state='tail' end
  elseif role=='brake_spec_left' or role=='brake_spec_right' then
    if braking and states.brake then state='brake' end
  end
  if entry.current==state then return end
  entry.current=state
  -- Precompiled materials are immutable. The presentation layer shows the
  -- corresponding lamp PM, hiding the other variants; no material API calls.
  transitions=transitions+1
end
return M
