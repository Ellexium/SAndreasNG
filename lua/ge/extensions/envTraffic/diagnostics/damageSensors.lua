-- Converter-authored broadphase boxes and compound convex sensor shapes. No collision forces.
local M={}
local cos,sin,rad=math.cos,math.sin,math.pi/180
local function number(v) return type(v)=='number' and v==v and math.abs(v)<10000 end
local function validBox(b)
  if type(b)~='table' or type(b.center)~='table' or type(b.halfExtents)~='table' then return false end
  for i=1,3 do
    if not number(b.center[i]) or not number(b.halfExtents[i]) or b.halfExtents[i]<=0 then return false end
  end
  return true
end
local function validHull(hull)
  if type(hull)~='table' or type(hull.vertices)~='table' or #hull.vertices<4
      or type(hull.faces)~='table' or #hull.faces<4
      or type(hull.edges)~='table' or #hull.edges<3 then return false end
  local n=#hull.vertices
  for _,p in ipairs(hull.vertices) do
    if type(p)~='table' or not (number(p[1]) and number(p[2]) and number(p[3])) then return false end
  end
  for _,group in ipairs({hull.faces,hull.edges}) do
    local size=group==hull.faces and 3 or 2
    for _,ids in ipairs(group) do
      if type(ids)~='table' or #ids~=size then return false end
      for _,index in ipairs(ids) do
        if type(index)~='number' or index%1~=0 or index<0 or index>=n then return false end
      end
    end
  end
  return true
end
function M.new()
  return {enabled=false,showBounds=false,parts={},order={},count=0,hullCount=0,error=nil,hitMarks={}}
end
function M.clear(c)
  c.parts={};c.order={};c.count=0;c.hullCount=0;c.error=nil;c.enabled=false;c.showBounds=false;c.hitMarks={}
end
function M.configure(c,hybrid)
  M.clear(c)
  local sensors=hybrid and hybrid.damageSensors
  if type(sensors)~='table' or (sensors.schemaVersion~=1 and sensors.schemaVersion~=2) or sensors.basis~='hybrid-components-local'
      or type(sensors.parts)~='table' then
    c.error='Reconvert this vehicle with Converter V372 to export damage sensors'
    return false,c.error
  end
  for id,entry in pairs(sensors.parts) do
    local available=(hybrid.damageParts or {})[id]
    if type(id)=='string' and type(entry)=='table' and available
        and type(entry.states)=='table' and validBox(entry.states.ok) and validBox(entry.states.dam) then
      if sensors.schemaVersion==2 then
        for _,state in ipairs({'ok','dam'}) do
          local shape=entry.states[state]
          if type(shape.hulls)~='table' or #shape.hulls==0 then
            M.clear(c);c.error='Missing convex sensor hulls for '..tostring(id);return false,c.error
          end
          for _,hull in ipairs(shape.hulls) do
            if not validHull(hull) then
              M.clear(c);c.error='Invalid convex hull for '..tostring(id);return false,c.error
            end
          end
        end
        c.hullCount=c.hullCount+#entry.states.ok.hulls
      end
      c.parts[id]=entry
      c.order[#c.order+1]=id
    else
      M.clear(c)
      c.error='Malformed sensor geometry for '..tostring(id)
      return false,c.error
    end
  end
  table.sort(c.order)
  c.count=#c.order
  if c.count==0 then c.error='Vehicle has no exported damage parts';return false,c.error end
  return true,c.count
end
function M.setEnabled(c,wanted)
  wanted=wanted==true
  if wanted and c.count==0 then return false,c.error or 'No damage sensors available' end
  c.enabled=wanted
  return true,c.enabled
end
function M.setShowBounds(c,wanted)
  c.showBounds=wanted==true
  return true,c.showBounds
end
function M.snapshot(c)
  return {enabled=c.enabled,showBounds=c.showBounds,count=c.count,hullCount=c.hullCount,error=c.error}
end

local function plus(a,b,scale)
  return {x=a.x+b.x*scale,y=a.y+b.y*scale,z=a.z+b.z*scale}
end
local function times(a,scale)
  return {x=a.x*scale,y=a.y*scale,z=a.z*scale}
end
local function basis(pose,offset)
  local u=pose.up
  return plus(pose.pos,u,tonumber(offset) or 0),times(pose.right,-1),times(pose.forward,-1),u
end

-- Shared with future hit attribution: complete OBB in the same transform used by the PM.
function M.worldBox(entry,hinge,angle,pose,offset,damaged)
  if not entry or not pose or not (pose.pos and pose.right and pose.forward and pose.up) then return nil end
  local box=entry.states[damaged and 'dam' or 'ok']
  if not validBox(box) then return nil end
  local origin,x,y,z=basis(pose,offset)
  local c=box.center
  local cx,cy,cz=c[1],c[2],c[3]
  local px,py,pz=0,0,0
  if hinge then
    local pivot=hinge.pivot or {0,0,0}
    px,py,pz=tonumber(pivot[1]) or 0,tonumber(pivot[2]) or 0,tonumber(pivot[3]) or 0
    origin=plus(plus(plus(origin,x,px),y,py),z,pz)
    cx,cy,cz=cx-px,cy-py,cz-pz
    local a=(tonumber(angle) or 0)*(tonumber(hinge.direction) or 1)*rad
    local cs,ss=cos(a),sin(a)
    if hinge.axis=='z' then
      local ox,oy=x,y
      x={x=ox.x*cs+oy.x*ss,y=ox.y*cs+oy.y*ss,z=ox.z*cs+oy.z*ss}
      y={x=oy.x*cs-ox.x*ss,y=oy.y*cs-ox.y*ss,z=oy.z*cs-ox.z*ss}
    elseif hinge.axis=='x' then
      local oy,oz=y,z
      y={x=oy.x*cs+oz.x*ss,y=oy.y*cs+oz.y*ss,z=oy.z*cs+oz.z*ss}
      z={x=oz.x*cs-oy.x*ss,y=oz.y*cs-oy.y*ss,z=oz.z*cs-oy.z*ss}
    end
  end
  local center=plus(plus(plus(origin,x,cx),y,cy),z,cz)
  return {center=center,x=x,y=y,z=z,halfExtents=box.halfExtents}
end

local function corner(box,a,b,c)
  local e=box.halfExtents
  local p=box.center
  p=plus(p,box.x,a*e[1])
  p=plus(p,box.y,b*e[2])
  return plus(p,box.z,c*e[3])
end
local edges={{1,2},{1,3},{1,5},{2,4},{2,6},{3,4},{3,7},{4,8},{5,6},{5,7},{6,8},{7,8}}
function M.worldHull(entry,hinge,angle,pose,offset,damaged,index)
  local state=entry and entry.states and entry.states[damaged and 'dam' or 'ok']
  local hull=state and state.hulls and state.hulls[index or 1]
  if not hull then return nil end
  local box=M.worldBox(entry,hinge,angle,pose,offset,damaged)
  if not box then return nil end
  local c=state.center
  local positions={}
  for i,p in ipairs(hull.vertices) do
    if type(p)~='table' or not (number(p[1]) and number(p[2]) and number(p[3])) then return nil end
    local x=p[1]-c[1];local y=p[2]-c[2];local z=p[3]-c[3]
    positions[i]=plus(plus(plus(box.center,box.x,x),box.y,y),box.z,z)
  end
  return {vertices=positions,faces=hull.faces,edges=hull.edges}
end
-- Display only. Impact attribution is independent of the visualization toggle.
function M.markHit(c,id,x,y,z)
  if not c.enabled then return end
  local marks=c.hitMarks
  if #marks>=8 then table.remove(marks,1) end
  marks[#marks+1]={id=id,x=x,y=y,z=z,frames=40}
end
local intactColor,panelColor,damagedColor,hitColor
local function drawBox(box,color,label)
  local corners={}
  local i=0
  for _,a in ipairs({-1,1}) do
    for _,b in ipairs({-1,1}) do
      for _,c in ipairs({-1,1}) do
        i=i+1
        local p=corner(box,a,b,c)
        corners[i]=vec3(p.x,p.y,p.z)
      end
    end
  end
  for _,edge in ipairs(edges) do
    debugDrawer:drawLine(corners[edge[1]],corners[edge[2]],color,2)
  end
  if debugDrawer.drawText then
    local p=box.center
    debugDrawer:drawText(vec3(p.x,p.y,p.z+0.07),label,color)
  end
end
M.drawWireBox=drawBox
local function drawHull(hull,color)
  for _,edge in ipairs(hull.edges) do
    local a,b=hull.vertices[edge[1]+1],hull.vertices[edge[2]+1]
    if a and b then
      debugDrawer:drawLine(vec3(a.x,a.y,a.z),vec3(b.x,b.y,b.z),color,2)
    end
  end
end
function M.draw(c,car,pose,originOffset)
  if not c.enabled or c.count==0 or not car or not pose or not debugDrawer or not vec3 or not ColorF then return end
  local hybrid=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinges=hybrid.closureHinges or hybrid.doorHinges or {}
  if not intactColor then
    intactColor=ColorF(0.1,0.9,1,0.95)
    panelColor=ColorF(1,0.7,0.22,0.95)
    damagedColor=ColorF(1,0.22,0.45,0.95)
    hitColor=ColorF(1,0.25,0.07,1)
  end
  local marks=c.hitMarks
  for i=#marks,1,-1 do
    local hit=marks[i]
    if debugDrawer.drawSphere then
      local p=vec3(hit.x,hit.y,hit.z)
      debugDrawer:drawSphere(p,0.12,hitColor)
      if debugDrawer.drawText then
        debugDrawer:drawText(vec3(hit.x,hit.y,hit.z+0.16),hit.id,hitColor)
      end
    end
    hit.frames=hit.frames-1
    if hit.frames<=0 then table.remove(marks,i) end
  end
  for _,id in ipairs(c.order) do
    local entry=c.parts[id]
    local isDamaged=car._hybridDamage and car._hybridDamage[id]==true
    local angle=(car._hybridContinuousClosureAngles or {})[id]
    if angle==nil then angle=(car._hybridClosureAngles or {})[id] or 0 end
    local box=M.worldBox(entry,hinges[id],angle,pose,originOffset,isDamaged)
    if box then
      local color=isDamaged and damagedColor or (hinges[id] and intactColor or panelColor)
      local state=entry.states[isDamaged and 'dam' or 'ok']
      if state.hulls then
        for index=1,#state.hulls do
          local hull=M.worldHull(entry,hinges[id],angle,pose,originOffset,isDamaged,index)
          if hull then drawHull(hull,color) end
        end
        if debugDrawer.drawText then
          local p=box.center
          debugDrawer:drawText(vec3(p.x,p.y,p.z+0.07),id,color)
        end
        if c.showBounds then drawBox(box,color,id) end
      else
        drawBox(box,color,id)
      end
    end
  end
end
return M
