-- Project converter-authored weapon origins into the normal DFF-dummy stream.
-- This is an in-memory catalog addition; the authored vehicle.json stays unchanged.
-- No Rockstar lookup constants, weapon firing, or projectile spawning live here.
local M={}
local abs=math.abs

local function finite(n)
  return type(n)=='number' and n==n and abs(n)<150
end

local function xyz(t)
  if type(t)~='table' then return nil end
  local x,y,z=tonumber(t[1]),tonumber(t[2]),tonumber(t[3])
  if finite(x) and finite(y) and finite(z) then return {x,y,z} end
end

local function sourcePosition(entry)
  -- The converter's preferredOrigin.position is in BeamNG local coordinates;
  -- fallback sources below are GTA-local and require the (-X,-Y,+Z) transform.
  local preferred=type(entry.preferredOrigin)=='table' and entry.preferredOrigin
  local p=preferred and xyz(preferred.position)
  if p then return p, xyz(preferred.sourcePositionGta), preferred.kind end
  local mx,my,mz=tonumber(entry.manual_currentX),tonumber(entry.manual_currentY),tonumber(entry.manual_currentZ)
  if finite(mx) and finite(my) and finite(mz) then
    return {-mx,-my,mz},{mx,my,mz},'editorOverride'
  end
  local fallback=xyz(entry.fallbackPosition)
  if fallback then return fallback,xyz(entry.fallbackPositionGta),'hardcodedFallback' end
  local fx,fy,fz=tonumber(entry.original_fallbackX),tonumber(entry.original_fallbackY),tonumber(entry.original_fallbackZ)
  if finite(fx) and finite(fy) and finite(fz) then
    return {-fx,-fy,fz},{fx,fy,fz},'hardcodedFallback'
  end
end

local function label(entry)
  local typ=entry.weaponType
  if typ~='machine_gun' and typ~='missile' then return nil end
  local name=typ
  local variant=tostring(entry.variant or '')
  if variant~='' and variant~='primary' then name=name..' '..variant end
  if entry.mirror==true or entry.mirror=='yes' then name=name..' (mirror)' end
  return name
end

function M.augment(desc)
  if type(desc)~='table' then return 0 end
  local weapons=desc.weapons
  local rows=type(weapons)=='table' and weapons.entries
  if type(rows)~='table' then return 0 end
  -- Do not modify nonstandard/unknown coordinate spaces.
  if weapons.coordinateSpace and weapons.coordinateSpace~='beamng_vehicle_local_meters' then return 0 end
  local dummies=desc.dummies
  if type(dummies)~='table' then
    dummies={coordinateSpace='beamng_vehicle_local_meters',entries={}}
    desc.dummies=dummies
  end
  if dummies.coordinateSpace~='beamng_vehicle_local_meters' then return 0 end
  if type(dummies.entries)~='table' then dummies.entries={} end
  local entries=dummies.entries
  -- Idempotent for repeated discovery or reloaded descriptors.
  for i=#entries,1,-1 do
    if type(entries[i])=='table' and entries[i].source=='vehicle_json_weapon_origin' then
      table.remove(entries,i)
    end
  end
  local count=0
  for i,weapon in ipairs(rows) do
    if type(weapon)=='table' and weapon.enabled~=false then
      local name=label(weapon)
      local pos,original,kind=sourcePosition(weapon)
      if name and pos then
        entries[#entries+1]={
          name=name,position=pos,sourcePositionGta=original,
          hasGeometry=false,virtual=true,source='vehicle_json_weapon_origin',
          weaponType=weapon.weaponType,variant=weapon.variant or 'primary',
          mirror=weapon.mirror==true or weapon.mirror=='yes',originKind=kind,
          weaponEntryIndex=i,
        }
        count=count+1
      end
    end
  end
  return count
end
return M
