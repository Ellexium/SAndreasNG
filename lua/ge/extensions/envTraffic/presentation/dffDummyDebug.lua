-- V578: read-only converter DFF frame markers. Only drawn when explicitly enabled.
local M={}
local markerColor,meshColor,textColor,background
local function init()
  if markerColor then return end
  markerColor=ColorF(1,.18,.82,.95)
  meshColor=ColorF(.22,.76,1,.95)
  textColor=ColorF(1,1,1,1)
  background=ColorI(0,0,0,205)
end
function M.draw(car,pose)
  local def=car and car.vehicleDef
  local data=def and def.dummies
  local entries=data and data.entries
  if not (debugDrawer and type(entries)=='table' and pose and pose.pos and pose.right and pose.forward and pose.up) then return end
  -- The converter exports (-X,-Y,+Z) for DAE local coordinates, whereas
  -- the physics pose's right/forward basis is (+X,+Y,+Z) in GTA space.
  if data.coordinateSpace~='beamng_vehicle_local_meters' then return end
  init()
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local drop=tonumber(def.originDrop) or 0 -- cars shift the physical pose vertically
  for i=1,#entries do
    local entry=entries[i]
    local xyz=type(entry)=='table' and entry.position
    if type(xyz)=='table' then
      local bx,by,bz=tonumber(xyz[1]),tonumber(xyz[2]),tonumber(xyz[3])
      if bx and by and bz and bx==bx and by==by and bz==bz and math.abs(bx)<150 and math.abs(by)<150 and math.abs(bz)<150 then
        local x,y,z=-bx,-by,bz+drop
        local wx=p.x+r.x*x+f.x*y+u.x*z
        local wy=p.y+r.y*x+f.y*y+u.y*z
        local wz=p.z+r.z*x+f.z*y+u.z*z
        local point=vec3(wx,wy,wz)
        local color=entry.hasGeometry and meshColor or markerColor
        if debugDrawer.drawSphere then debugDrawer:drawSphere(point,.065,color) end
        if debugDrawer.drawText and type(entry.name)=='string' then
          debugDrawer:drawText(vec3(wx,wy,wz+.13),entry.name,color)
        elseif debugDrawer.drawTextAdvanced and type(entry.name)=='string' then
          debugDrawer:drawTextAdvanced(vec3(wx,wy,wz+.13),String(' '..entry.name..' '),textColor,true,false,background)
        end
      end
    end
  end
end
return M
