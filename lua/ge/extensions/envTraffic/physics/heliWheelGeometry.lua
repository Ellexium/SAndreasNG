-- Common DFF wheel metrics for helicopter contact and visual alignment.
-- Measurements are extracted from the same converter DAE in local metres.
local M={}
function M.isWheelPart(name)
  name=tostring(name or ''):lower()
  return name=='wheel' or name=='wheela' or name:match('^wheel_[a-z][a-z]$')~=nil
end
function M.center(part)
  local minx,miny,minz=math.huge,math.huge,math.huge
  local maxx,maxy,maxz=-math.huge,-math.huge,-math.huge
  for _,sm in ipairs(part.submeshes or {}) do
    for _,v in ipairs(sm.verts or {}) do
      minx=math.min(minx,v.x);maxx=math.max(maxx,v.x)
      miny=math.min(miny,v.y);maxy=math.max(maxy,v.y)
      minz=math.min(minz,v.z);maxz=math.max(maxz,v.z)
    end
  end
  if minx==math.huge then return {x=0,y=0,z=0} end
  return {x=(minx+maxx)*0.5,y=(miny+maxy)*0.5,z=(minz+maxz)*0.5}
end
function M.radius(part)
  local miny,minz,maxy,maxz=math.huge,math.huge,-math.huge,-math.huge
  for _,sm in ipairs(part.submeshes or {}) do
    for _,v in ipairs(sm.verts or {}) do
      miny=math.min(miny,v.y);maxy=math.max(maxy,v.y)
      minz=math.min(minz,v.z);maxz=math.max(maxz,v.z)
    end
  end
  if miny==math.huge then return nil end
  local dy,dz=maxy-miny,maxz-minz
  -- Do not treat skids, covers, or elongated struts as tires.
  if dy<0.06 or dz<0.06 or math.min(dy,dz)/math.max(dy,dz)<0.65 then return nil end
  local radius=(dy+dz)*0.25
  return radius>0.035 and radius<1.5 and radius
end
function M.fromAsset(asset)
  if not asset or not asset.dae then return nil end
  local dae=require('envTraffic/presentation/daeVisual')
  local parsed=dae.getParts(asset.dae)
  if not parsed then return nil end
  for _,part in ipairs(parsed.parts or {}) do
    if M.isWheelPart(part.name) then return M.radius(part) end
  end
end
return M
