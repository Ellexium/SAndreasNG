-- Aircraft weapon dummies use BeamNG-local coordinates, whereas GELua pose
-- right and forward axes use the GTA frame. Apply the established conversion.
local M={}
function M.resolve(descriptor,pose,lastIndex,damage,weaponType)
  weaponType=weaponType or 'missile'
  if not (descriptor and descriptor.dummies and pose and pose.pos) then return nil end
  local entries=descriptor.dummies.entries
  if not entries then return nil end
  local count=0
  for i=1,#entries do
    if entries[i].weaponType==weaponType then count=count+1 end
  end
  if count==0 then return nil end
  local nextIndex=(lastIndex or 0)%count+1
  for step=0,count-1 do
    local target=(nextIndex+step-1)%count+1
    local index=0
    for i=1,#entries do
      local entry=entries[i]
      if entry.weaponType==weaponType then
        index=index+1
        if index==target then
        local xyz=entry.position
        local x,y,z=-xyz[1],-xyz[2],xyz[3]
        local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
        local mirrored=entry.mirror==true or (entry.name and entry.name:find('(mirror)',1,true))
        -- Converted dummy local +X matches the aircraft's left wing, and -X
        -- its right wing. A centerline mount is not tied to either wing.
        local left=x<-.001
        local right=x>.001
        local primaryOk=not damage or not ((left and damage.damageLeftWing) or (right and damage.damageRightWing))
        local mirrorOk=mirrored and (not damage or not ((left and damage.damageRightWing) or (right and damage.damageLeftWing)))
        if primaryOk or mirrorOk then
          local function at(side)
            return {x=p.x+r.x*side+f.x*y+u.x*z,y=p.y+r.y*side+f.y*y+u.y*z,z=p.z+r.z*side+f.z*y+u.z*z}
          end
          local origin=primaryOk and at(x) or at(-x)
          local opposite=primaryOk and mirrorOk and at(-x) or nil
          -- A mirrored mount with just one intact wing fires a single missile.
          -- Both wings missing: skip this dummy and try the next one.
          return origin,{x=f.x,y=f.y,z=f.z},index,opposite
        end
        end
      end
    end
  end
end
return M
