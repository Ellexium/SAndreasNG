-- Light-material ProceduralMeshes shared by manual cars and AI fleet.
-- Own only visibility/pose presentation; never mutate Material objects.
local M={}

-- Sections are already converter-authored and grouped by source material.
-- Only remove sections for which light states can actually be built.
function M.extract(sections,getEntry,createObjectForLamp,prefix,objects)
  local body={}
  local lamps={}
  local grouped={}
  for _,section in ipairs(sections or {}) do
    local source=section.source
    local entry=source and getEntry(source) or nil
    if entry and entry.variantNames then
      local group=grouped[source]
      if not group then group={entry=entry,sections={}};grouped[source]=group end
      group.sections[#group.sections+1]=section
    else
      body[#body+1]=section
    end
  end
  -- Iterate original section order, not unordered table iteration. This also
  -- keeps the PM and material identity stable across runs.
  local visited={}
  for _,section in ipairs(sections or {}) do
    local source=section.source
    local group=source and grouped[source]
    if group and not visited[source] then
      visited[source]=true
      for _,state in ipairs({'off','tail','brake','on'}) do
        local material=group.entry.variantNames[state]
        if material then
          local converted={}
          for _,part in ipairs(group.sections) do
            converted[#converted+1]={verts=part.verts,normals=part.normals,
              uvs=part.uvs,faces=part.faces,material=material}
          end
          local suffix=source:gsub('[^%w_]','_')..'_'..state
          local obj=createObjectForLamp(prefix..suffix,converted,group.entry,state)
          local lamp={obj=obj,entry=group.entry,state=state,active=false,last=nil}
          lamps[#lamps+1]=lamp
          if objects then objects[#objects+1]=obj end
        end
      end
    end
  end
  return body,lamps
end

-- A hidden PM does not get setPosRot until it becomes visible again. Before
-- unhiding, force a fresh transform to prevent a one-frame ghost at an old pose.
function M.present(lamps,visible,pos,xAxis,yAxis,zAxis,publish)
  for i=1,#(lamps or {}) do
    local lamp=lamps[i]
    local activeState=lamp.entry.current or 'off'
    local wanted=(visible and lamp.state==activeState) and true or false
    if wanted then
      publish(lamp,pos,xAxis,yAxis,zAxis,not lamp.active)
      if not lamp.active then
        lamp.obj:setHidden(false)
        lamp.active=true
      end
    elseif lamp.active then
      lamp.obj:setHidden(true)
      lamp.active=false
    end
  end
end

function M.hide(lamps)
  for i=1,#(lamps or {}) do
    local lamp=lamps[i]
    if lamp.active then lamp.obj:setHidden(true);lamp.active=false end
  end
end

return M
