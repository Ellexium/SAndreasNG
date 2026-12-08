-- Classifies connected visual wheel geometry once per cached DAE part.
-- Axis X is the axle; tire cross-sections lie in the Y/Z plane.
local M={}
local min,max,abs,pi,atan2=math.min,math.max,math.abs,math.pi,math.atan2
local cache=setmetatable({}, {__mode='k'})

local function root(parents,n)
  local r=n
  while parents[r]~=r do r=parents[r] end
  while parents[n]~=n do
    local nextNode=parents[n]
    parents[n]=r
    n=nextNode
  end
  return r
end

local function addSection(target,source)
  local section={material=source.material,verts={},normals={},uvs={},faces={}}
  target.submeshes[#target.submeshes+1]=section
  return section
end

local function copyTriangle(source,target,index)
  for i=index,index+2 do
    local src=source.faces[i]
    local vertexId=#target.verts
    target.verts[#target.verts+1]=source.verts[src.v+1]
    target.normals[#target.normals+1]=source.normals[src.n+1]
    target.uvs[#target.uvs+1]=source.uvs[src.u+1]
    target.faces[#target.faces+1]={v=vertexId,n=vertexId,u=vertexId}
  end
end

local function analyze(part)
  local ids,parents,vertices={}, {}, {}
  local byPosition={}
  local faceIds={}
  local function idFor(vertex)
    -- Source triangle corners duplicate positions across UV and material seams.
    local key=string.format('%.4f:%.4f:%.4f',vertex.x,vertex.y,vertex.z)
    local id=byPosition[key]
    if not id then
      id=#vertices+1
      byPosition[key]=id
      parents[id]=id
      vertices[id]=vertex
    end
    return id
  end
  for sectionIndex,section in ipairs(part.submeshes) do
    local faces=section.faces
    local sectionRoots={}
    faceIds[sectionIndex]=sectionRoots
    for f=1,#faces,3 do
      local a=idFor(section.verts[faces[f].v+1])
      local b=idFor(section.verts[faces[f+1].v+1])
      local c=idFor(section.verts[faces[f+2].v+1])
      local ra=root(parents,a)
      parents[root(parents,b)]=ra
      parents[root(parents,c)]=ra
      sectionRoots[f]=a
    end
  end
  local components,componentOrder={},{}
  for id,v in ipairs(vertices) do
    local r=root(parents,id)
    local component=components[r]
    if not component then
      component={minx=v.x,maxx=v.x,miny=v.y,maxy=v.y,minz=v.z,maxz=v.z,count=0,points={}}
      components[r]=component
      componentOrder[#componentOrder+1]=component
    end
    component.minx=min(component.minx,v.x)
    component.maxx=max(component.maxx,v.x)
    component.miny=min(component.miny,v.y)
    component.maxy=max(component.maxy,v.y)
    component.minz=min(component.minz,v.z)
    component.maxz=max(component.maxz,v.z)
    component.count=component.count+1
    component.points[#component.points+1]=v
  end
  local candidates={}
  for _,c in ipairs(componentOrder) do
    c.dx=c.maxx-c.minx
    c.dy=c.maxy-c.miny
    c.dz=c.maxz-c.minz
    c.diameter=max(c.dy,c.dz)
    c.cx=(c.maxx+c.minx)*.5
    c.cy=(c.maxy+c.miny)*.5
    c.cz=(c.maxz+c.minz)*.5
    if c.count>=16 and c.diameter>.08 and min(c.dy,c.dz)>=c.diameter*.80
        and c.dx<=c.diameter*.80 then
      local sectors={}
      local count=0
      for _,v in ipairs(c.points) do
        local y,z=v.y-c.cy,v.z-c.cz
        if y*y+z*z>c.diameter*c.diameter*.14 then
          local angle=atan2(z,y)
          local sector=math.floor((angle+pi)/(2*pi)*12)%12
          if not sectors[sector] then sectors[sector]=true;count=count+1 end
        end
      end
      if count>=8 then
        c.spinning=true
        candidates[#candidates+1]=c
      end
    end
  end
  if #candidates==0 then
    return {spinning=false,groups={{part=part,spinning=false}}}
  end
  -- Coaxial small hub faces belong with their tire instead of forming static discs.
  for _,c in ipairs(componentOrder) do
    if not c.spinning then
      for _,tire in ipairs(candidates) do
        if c.diameter<=tire.diameter*.65
            and abs(c.cy-tire.cy)<=tire.diameter*.12
            and abs(c.cz-tire.cz)<=tire.diameter*.12
            and abs(c.cx-tire.cx)<=tire.diameter*.40 then
          c.owner=tire
          break
        end
      end
    end
  end
  local groups={}
  local groupFor={}
  local staticGroup=nil
  for _,c in ipairs(componentOrder) do
    local tire=c.spinning and c or c.owner
    local group
    if tire then
      group=groupFor[tire]
      if not group then
        group={spinning=true,pivot={x=tire.cx,y=tire.cy,z=tire.cz},part={submeshes={}}}
        groupFor[tire]=group
        groups[#groups+1]=group
      end
    else
      if not staticGroup then
        staticGroup={spinning=false,part={submeshes={}}}
        groups[#groups+1]=staticGroup
      end
      group=staticGroup
    end
    c.group=group
  end
  if #groups==1 then
    return {spinning=groups[1].spinning,groups={{part=part,spinning=groups[1].spinning}}}
  end
  for sectionIndex,section in ipairs(part.submeshes) do
    local dest={}
    for f=1,#section.faces,3 do
      local vertexId=faceIds[sectionIndex][f]
      local group=components[root(parents,vertexId)].group
      local target=dest[group]
      if not target then target=addSection(group.part,section);dest[group]=target end
      copyTriangle(section,target,f)
    end
  end
  return {spinning=true,groups=groups}
end

function M.classify(part)
  local value=cache[part]
  if not value then
    value=analyze(part)
    cache[part]=value
  end
  return value
end
return M
