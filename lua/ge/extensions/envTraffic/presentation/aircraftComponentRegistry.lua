-- Generic component registry. All per-aircraft definitions come from vehicle.json.
-- No model names, component aliases, or mutable damage state are stored here.
local M={}
local function safe(t) return type(t)=='table' and t or {} end
local known={aileron=true,elevator=true,rudder=true,flap=true,auxiliaryPitch=true,
  propeller=true,mainRotor=true,tailRotor=true,landingGear=true,wheel=true,
  wing=true,horizontalStabilizer=true,verticalStabilizer=true,tailBoom=true,
  fuselage=true,door=true,float=true,strut=true,chassis=true,attachment=true,
  decorative=true,auxWheel=true,miscFixed=true}
local function fallback(name)
  name=tostring(name or ''):lower()
  if name:find('aileron',1,true) then return 'aileron' end
  if name:find('elevator',1,true) then return 'elevator' end
  if name:find('rudder',1,true) then return 'rudder' end
  if name:find('flap',1,true) then return 'flap' end
  if name:find('prop',1,true) then return 'propeller' end
  if name:match('^gear[_%-]') then return 'landingGear' end
  if name:match('^wheel_') then return 'wheel' end
  return 'attachment'
end
-- Explicit converter overrides outrank all heuristics. Geometry inference
-- outranks uncertain name hints in the exported component inventory.
function M.resolve(descriptor,name,geometricRole)
  local d=safe(descriptor)
  local entries=safe(safe(d.componentRegistry).components)
  local entry=entries[name] or entries[tostring(name or ''):lower()]
  entry=safe(entry)
  local override=safe(d.componentRoles)[name] or safe(d.componentRoles)[tostring(name or ''):lower()]
  if entry.roleSource=='csvExplicit' and type(entry.role)=='string' and known[entry.role] then
    return {role=entry.role,source='csvExplicit',data=entry}
  end
  if type(override)=='string' and known[override] then
    return {role=override,source='explicitConverter',data=entry}
  end
  local exported=entry.role
  local isExplicit=entry.roleSource=='converterExplicit' or entry.roleSource=='csvExplicit'
  if isExplicit and known[exported] then
    return {role=exported,source='explicitConverter',data=entry}
  end
  if type(geometricRole)=='string' and known[geometricRole] then
    return {role=geometricRole,source='runtimeGeometry',data=entry}
  end
  if known[exported] then
    return {role=exported,source=entry.roleSource or 'converterInference',data=entry}
  end
  return {role=fallback(name),source='legacyFallback',data=entry}
end
function M.components(descriptor) return safe(safe(descriptor).componentRegistry).components or {} end
return M
