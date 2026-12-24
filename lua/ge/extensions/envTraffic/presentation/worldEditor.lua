-- Editor session owns temporary visibility only; native resource groups stay intact.
local M={}
local session
local pauseKey='EnvTrafficWorldEditor'
local function object(id) return scenetree.findObjectById(id) end
local function snapshot(s,o,show)
  if not o.isHidden or not o.setHidden then return end
  local id=o:getID()
  if s.visibility[id] then return end
  local row={hidden=o:isHidden(),name=o:getName()}
  s.visibility[id]=row
  if o:getClassName()=='ParticleEmitterNode' then
    o=Sim.upcast(o)
    -- Native field is the serialized emitter activation state.
    local active=o:getField('active',0)
    if active=='1' or active=='0' or active=='true' or active=='false' then
      row.active=active=='1' or active=='true'
      o:setActive(false)
    else
      log('W','EnvTrafficEditor','Cannot snapshot emitter activation: '..row.name)
    end
  end
  o:setHidden(not show)
end
local function walk(s,group,owned)
  for i=0,group:getCount()-1 do
    local o=group:getObject(i)
    local name=o:getName() or ''
    local belongs=owned or name:lower():sub(1,10)=='envtraffic'
    local class=o:getClassName()
    if class=='SimGroup' or class=='SimSet' then
      walk(s,Sim.upcast(o),belongs)
    elseif belongs then snapshot(s,o,s.chassis[o:getID()]~=nil) end
  end
end
local function transform(o)
  local p,q=o:getPosition(),o:getRotation()
  return {x=p.x,y=p.y,z=p.z,qx=q.x,qy=q.y,qz=q.z,qw=q.w}
end
local function changed(a,b)
  return a.x~=b.x or a.y~=b.y or a.z~=b.z or math.abs(a.qx*b.qx+a.qy*b.qy+a.qz*b.qz+a.qw*b.qw)<0.99999999
end
-- PM presentation submits the conjugate of the DAE basis, whose X/Y axes
-- are opposite the logical right/forward axes.
local function target(t,offset)
  local x,y,z,w=-t.qx,-t.qy,-t.qz,t.qw
  local f={x=-2*(x*y-z*w),y=-(1-2*(x*x+z*z)),z=-2*(y*z+x*w)}
  local u={x=2*(x*z+y*w),y=2*(y*z-x*w),z=1-2*(x*x+y*y)}
  if type(offset)=='number' then
    return {pos={x=t.x-u.x*offset,y=t.y-u.y*offset,z=t.z-u.z*offset},forward=f,up=u}
  end
  local r={x=1-2*(y*y+z*z),y=2*(x*y+z*w),z=2*(x*z-y*w)}
  return {pos={x=t.x-r.x*offset.x+f.x*offset.y-u.x*offset.z,
    y=t.y-r.y*offset.x+f.y*offset.y-u.y*offset.z,
    z=t.z-r.z*offset.x+f.z*offset.y-u.z*offset.z},forward=f,up=u}
end
-- Scale is editor-session state, not a logical vehicle transform.
local function restoreScale(id,row)
  local o=object(id)
  if not o or o:getName()~=row.name then return end
  local v=o:getScale()
  local scale=row.scale
  if v.x~=scale.x or v.y~=scale.y or v.z~=scale.z then
    o:setScale(vec3(scale.x,scale.y,scale.z))
  end
end
function M.restoreScales(ids)
  local s=session
  if not s then return end
  if ids then
    for _,id in ipairs(ids) do
      local row=s.chassis[id]
      if row then restoreScale(id,row) end
    end
  else
    for id,row in pairs(s.chassis) do restoreScale(id,row) end
  end
end
function M.active() return session~=nil end
function M.open(registry,workers,fleet)
  if session then return end
  local s={visibility={},chassis={},fleet=fleet}
  session=s
  simTimeAuthority.pushPauseRequest(pauseKey)
  registry.cancelGrab()
  registry.each(function(e)
    local o,offset=e.instance.editorChassis()
    if o then
      local scale=o:getScale()
      s.chassis[o:getID()]={instance=e.instance,offset=offset,initial=transform(o),name=o:getName(),scale={x=scale.x,y=scale.y,z=scale.z}}
    end
  end)
  fleet.eachEditorBody(function(car,o)
    local scale=o:getScale()
    local id=o:getID()
    local row={car=car,offset=car.bodyVisualZOffset,name=o:getName(),scale={x=scale.x,y=scale.y,z=scale.z}}
    s.chassis[id]=row
    snapshot(s,o,true)
    fleet.placeEditorBody(car)
    row.initial=transform(o)
  end)
  walk(s,scenetree.MissionGroup,false)
  -- Some effects are registered directly, outside MissionGroup.
  for _,class in ipairs({'ParticleEmitterNode','LightBase','ProceduralMesh','StaticShape','TSStatic','SFXEmitter'}) do
    for _,name in ipairs(scenetree.findClassObjects(class) or {}) do
      if name:lower():sub(1,10)=='envtraffic' then
        local o=scenetree.findObject(name)
        if o then snapshot(s,o,s.chassis[o:getID()]~=nil) end
      end
    end
  end
  for i=0,be:getObjectCount()-1 do
    local o=be:getObject(i)
    local model=o:getJBeamFilename()
    if model=='envtrafficcontrol' or model=='envtrafficcarrier' or model=='envtrafficaudio' or workers.isCarrierVehicle(o:getID()) then
      snapshot(s,o,false)
    end
  end
  for id in pairs(s.chassis) do
    local o=object(id)
    if o then snapshot(s,o,true) end
  end
end
function M.close(commit)
  local s=session
  if not s then return end
  M.restoreScales()
  session=nil
  if commit then
    for id,row in pairs(s.chassis) do
      local o=object(id)
      if o and o:getName()==row.name and changed(row.initial,transform(o)) then
        local pose=target(transform(o),row.offset)
        local called,ok,why
        if row.car then
          called,ok,why=pcall(s.fleet.editorTeleportBody,row.car,pose)
        else
          called,ok,why=pcall(row.instance.editorTeleport,pose)
        end
        if not called or not ok then log('E','EnvTrafficEditor',tostring(called and why or ok)) end
      end
    end
  end
  for id,row in pairs(s.chassis) do
    if row.car then s.fleet.placeEditorBody(row.car,id) end
  end
  for id,row in pairs(s.visibility) do
    local o=object(id)
    if o and o:getName()==row.name then
      o:setHidden(row.hidden)
      if row.active~=nil then Sim.upcast(o):setActive(row.active) end
    end
  end
  simTimeAuthority.popPauseRequest(pauseKey)
end
return M
