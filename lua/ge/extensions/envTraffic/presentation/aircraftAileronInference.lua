-- Name-independent detection of separately authored wing-mounted roll surfaces.
-- Only geometric evidence promotes a part to the aileron role. No misc_* dependency.
local M={}
local abs,max,min=math.abs,math.max,math.min
local function gap2(a,b)
  local dx=max(0,abs(a.x-b.x)-.5*(a.dx+b.dx))
  local dy=max(0,abs(a.y-b.y)-.5*(a.dy+b.dy))
  local dz=max(0,abs(a.z-b.z)-.5*(a.dz+b.dz))
  return dx*dx+dy*dy+dz*dz
end
local function shape(b)
  return b and abs(b.x)>.65 and b.dx>.40 and b.dx<7.5 and
    b.dy>.015 and b.dy<1.8 and b.dz<max(.32,b.dx*.22) and
    b.dz<.55 and b.dx>1.1*b.dz
end
local function sameWing(a,b)
  return a.x*b.x>0 and abs(a.x-b.x)<max(1.7,.40*(a.dx+b.dx))
    and abs(a.y-b.y)<1.7 and abs(a.z-b.z)<1.1
end
local function mirrored(a,b)
  if a.x*b.x>=0 then return false end
  if abs(a.x+b.x)>max(.85,.28*max(abs(a.x),abs(b.x))) then return false end
  if abs(a.y-b.y)>.95 or abs(a.z-b.z)>.75 then return false end
  if min(a.dx,b.dx)<.38*max(a.dx,b.dx) then return false end
  if min(a.dy,b.dy)<.30*max(a.dy,b.dy) then return false end
  return true
end
function M.infer(parts,kind,bounds)
  if kind~='plane' then return {} end
  local authored,wings,candidates={},{},{}
  for _,part in ipairs(parts or {}) do
    local n=tostring(part.name or ''):lower()
    local b=bounds(part)
    if b then
      if n:find('aileron',1,true) then
        authored[#authored+1]=b
      elseif n:find('wing',1,true) then
        wings[#wings+1]=b
      elseif shape(b) and not (n:find('_vlo',1,true) or n:find('chassis',1,true)
          or n:find('fuselage',1,true) or n:find('wheel',1,true)
          or n:find('gear',1,true) or n:find('rotor',1,true)
          or n:find('prop',1,true) or n:find('pontoon',1,true)
          or n:find('strut',1,true) or n:find('float',1,true)
          or n:find('rudder',1,true) or n:find('elevator',1,true)
          or n:find('flap',1,true) or n:find('door',1,true)) then
        candidates[#candidates+1]={name=n,b=b}
      end
    end
  end
  local result={}
  local supported={}
  for i,row in ipairs(candidates) do
    local b=row.b
    local wingClose=false
    for _,wing in ipairs(wings) do
      if wing.x*b.x>0 and gap2(b,wing)<.35*.35 then
        wingClose=true;break
      end
    end
    -- An authored aileron is an even stronger geometric reference than a
    -- wing segment's sometimes sliced or unusually broad bounding box.
    local authoredClose=false
    for _,reference in ipairs(authored) do
      if sameWing(b,reference) then authoredClose=true;break end
    end
    supported[i]=wingClose or authoredClose
    if authoredClose then result[row.name]=true end
  end
  for i,a in ipairs(candidates) do
    if supported[i] then
      for j=i+1,#candidates do
        local b=candidates[j]
        if supported[j] and mirrored(a.b,b.b) then
          result[a.name]=true
          result[b.name]=true
        end
      end
    end
  end
  return result
end
return M
