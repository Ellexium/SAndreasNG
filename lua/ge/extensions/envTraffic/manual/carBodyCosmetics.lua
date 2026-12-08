-- Per-car adjustments of existing GELua panel PMs and the stock-exhaust PM.
-- Hinge, damage, fragments and native distant geometry remain their existing owners.
local procedural=require('envTraffic/presentation/closureProcedural')
local M={}
local defaultFinish={metallicFactor=0.72,roughnessFactor=0.24,
  clearCoatFactor=1,clearCoatRoughnessFactor=0.04}
local function clone(value)
  if type(value)~='table' then return value end
  local copy={}
  for k,v in pairs(value) do copy[k]=clone(v) end
  return copy
end
local function fresh(a)
  return {position={0,0,0},rotation={0,0,0},scale={1,1,1},hidden=false,
    customPaint=false,paintJobEnabled=true}
end
local function scalePart(part)
  local s=part.adjustment.scale
  local scale=vec3(s[1],s[2],s[3])
  for _,obj in pairs(part.objs or {}) do obj:setScale(scale) end
  for _,lamp in ipairs(part.lamps or {}) do
    for _,obj in pairs(lamp.objs or {}) do obj:setScale(scale) end
  end
end
-- Plate geometry is vehicle-local. Cosmetic transforms rotate about the plate center.
local function rotationBasis(r)
  local x,y,z=math.rad(r[1]),math.rad(r[2]),math.rad(r[3])
  local cx,sx,cy,sy,cz,sz=math.cos(x),math.sin(x),math.cos(y),math.sin(y),math.cos(z),math.sin(z)
  return {cz*cy,sz*cy,-sy},
    {cz*sy*sx-sz*cx,sz*sy*sx+cz*cx,cy*sx},
    {cz*sy*cx+sz*sx,sz*sy*cx-cz*sx,cy*cx}
end
local function refreshPlateTransform(record)
  local a=record.adjustment
  local p,r,s=a.position,a.rotation,a.scale
  local xx,yy,zz=rotationBasis(r)
  local c=record.localPlateCenter
  local bias={c[1]+p[1]-xx[1]*s[1]*c[1]-yy[1]*s[2]*c[2]-zz[1]*s[3]*c[3],
    c[2]+p[2]-xx[2]*s[1]*c[1]-yy[2]*s[2]*c[2]-zz[2]*s[3]*c[3],
    c[3]+p[3]-xx[3]*s[1]*c[1]-yy[3]*s[2]*c[2]-zz[3]*s[3]*c[3]}
  local corrected=(p[1]~=0 or p[2]~=0 or p[3]~=0 or
    r[1]~=0 or r[2]~=0 or r[3]~=0 or s[1]~=1 or s[2]~=1 or s[3]~=1)
    and {bias=bias,x=xx,y=yy,z=zz} or nil
  record.cosmeticTransform=corrected
  record.cosmeticRigidTransform=corrected
  record.plateRigidRevision=(record.plateRigidRevision or 0)+1
  record.actor:setScale(vec3(s[1],s[2],s[3]))
end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function point(frame,v)
  local o,x,y,z=frame.origin,frame.x,frame.y,frame.z
  return {x=o.x+x.x*v[1]+y.x*v[2]+z.x*v[3],
    y=o.y+x.y*v[1]+y.y*v[2]+z.y*v[3],z=o.z+x.z*v[1]+y.z*v[2]+z.z*v[3]}
end
local function projected(frame,p)
  local v={x=p.x-frame.origin.x,y=p.y-frame.origin.y,z=p.z-frame.origin.z}
  return {dot(v,frame.x),dot(v,frame.y),dot(v,frame.z)}
end
local function frameRotation(frame,r)
  local x,y,z=rotationBasis(r)
  local axes={}
  for i,a in ipairs({x,y,z}) do
    axes[i]={x=frame.x.x*a[1]+frame.y.x*a[2]+frame.z.x*a[3],
      y=frame.x.y*a[1]+frame.y.y*a[2]+frame.z.y*a[3],
      z=frame.x.z*a[1]+frame.y.z*a[2]+frame.z.z*a[3]}
  end
  return axes
end
local function localEuler(frame,world)
  local x,y,z=world[1],world[2],world[3]
  local m11,m21,m31=dot(x,frame.x),dot(x,frame.y),dot(x,frame.z)
  local m32,m33=dot(y,frame.z),dot(z,frame.z)
  local m12,m22=dot(y,frame.x),dot(y,frame.y)
  local ry=math.asin(math.max(-1,math.min(1,-m31)))
  local rx,rz
  if math.abs(math.cos(ry))>1e-5 then
    rx=math.atan2(m32,m33);rz=math.atan2(m21,m11)
  else
    rx=0;rz=math.atan2(-m12,m22)
  end
  return {math.deg(rx),math.deg(ry),math.deg(rz)}
end
function M.new(renderer,materials,getPaint,getVehicle,applyGlass,getNativeCar)
  local owner={}
  local glassColor={255,255,255}
  local glassDarkness=0
  local plateParts
  local function plates()
    if plateParts then return plateParts end
    plateParts={}
    local car=getNativeCar()
    if not car then return plateParts end
    for _,side in ipairs({'front','rear'}) do
      local record=car._nativePlateBySide and car._nativePlateBySide[side]
      if record then
        local id='license_plate_'..side
        local a=fresh()
        a.swing=false
        local original=record.localPlateCenter
        if record.virtual then
          local vehicle=car.vehicleDef
          local y=side=='front' and -(vehicle.frontExtent-0.10) or vehicle.rearExtent-0.10
          local z=math.max(0.45,math.min(1.10,vehicle.chassisBottomExtent+0.20))
          a.position={-original[1],y-original[2],z-original[3]-vehicle.originDrop}
          if side=='front' and record.generic then a.rotation[3]=180 end
          a.hidden=true
        end
        local defaultParent=record.virtual and 'Body' or
          ((record.group.owner or record.group.id)=='body' and 'Body' or (record.group.owner or record.group.id))
        if record.virtual then
          local bumper=side=='front' and 'bump_front' or 'bump_rear'
          local parent=renderer.parts[bumper]
          if parent and parent.attachmentFrame and record.bodyFrame then
            local c=record.localPlateCenter
            local worldCenter=point(record.bodyFrame,
              {c[1]+a.position[1],c[2]+a.position[2],c[3]+a.position[3]})
            local localCenter=projected(parent.attachmentFrame,worldCenter)
            a.position={localCenter[1]-c[1],localCenter[2]-c[2],localCenter[3]-c[3]}
            a.rotation=localEuler(parent.attachmentFrame,frameRotation(record.bodyFrame,a.rotation))
            defaultParent=bumper
          end
        end
        a.attachment=defaultParent
        record.defaultAttachment=defaultParent
        record.attachmentOverride=defaultParent
        record.adjustment=a
        record.originalAdjustment=clone(a)
        refreshPlateTransform(record)
        plateParts[id]={record=record,label=(side=='front' and 'Front' or 'Rear')..
          ' License Plate'..(record.virtual and '*' or '')}
      end
    end
    return plateParts
  end
  local function attachmentFrame(record,name)
    if name=='Body' then return record.bodyFrame end
    local parent=renderer.parts[name]
    return parent and parent.attachmentFrame
  end
  local function partOf(id)
    local plate=plates()[id]
    if plate then return plate.record,true end
    local part=procedural.bodyPart(renderer,id)
    if not part then return nil end
    if not part.adjustment then part.adjustment=fresh() end
    if not part.originalAdjustment then part.originalAdjustment=clone(part.adjustment) end
    return part,false
  end
  local choices,choicesSource,choicesVehicle,choicesPlates
  function owner.choices()
    local source=procedural.bodyChoices(renderer)
    local vehicle=getVehicle()
    local plateList=plates()
    if choices and source==choicesSource and vehicle==choicesVehicle and plateList==choicesPlates then return choices end
    local list={}
    local tintSupported=vehicle and vehicle.hybrid and
      #vehicle.hybrid.nativeGlassMaterials>0
    for _,part in ipairs(source) do
      if part.id~='windscreen' and part.id~='windshield' then
        list[#list+1]=part
      end
    end
    for id,plate in pairs(plateList) do
      list[#list+1]={id=id,label=plate.label}
    end
    if tintSupported then list[#list+1]={id='glass_tint',label='Glass Tint'} end
    table.sort(list,function(a,b) return a.label<b.label end)
    choices,choicesSource,choicesVehicle,choicesPlates=list,source,vehicle,plateList
    return choices
  end
  function owner.snapshot(id)
    if id=='glass_tint' then return {color=clone(glassColor),darkness=glassDarkness} end
    local part=partOf(id)
    return part and clone(part.adjustment)
  end
  function owner.state(id)
    if id=='glass_tint' then return {id=id,bodyPart=true,glassTint=true,detached=false,
      color=glassColor,darkness=glassDarkness,paintSlots={},paintJobSupported=false} end
    local part,isPlate=partOf(id)
    if not part then return nil end
    if isPlate then
      local a=part.adjustment
      return {id=id,bodyPart=true,detached=part.detached==true,
        position=a.position,rotation=a.rotation,scale=a.scale,hidden=a.hidden,
        licensePlate=true,swing=a.swing,attachment=a.attachment,attachments=(function()
          local list={{id='Body',label='Body'}}
          for name in pairs(renderer.parts) do list[#list+1]={id=name,label=name:gsub('_',' ')} end
          table.sort(list,function(x,y) return x.id=='Body' or (y.id~='Body' and x.label<y.label) end)
          return list
        end)(),
        defaults={position=part.originalAdjustment.position,
          rotation=part.originalAdjustment.rotation,scale=part.originalAdjustment.scale},
        paintSlots={},customPaint=false,paintJobSupported=false,mirrorSupported=false}
    end
    local a=part.adjustment
    local colors,finish=getPaint()
    local slots,remappable=materials.panelInfo(id)
    local vehicle=getVehicle()
    return {id=id,bodyPart=true,detached=renderer.detached[id]~=nil,
      position=a.position,rotation=a.rotation,scale=a.scale,hidden=a.hidden,
      defaults={position=part.originalAdjustment.position,rotation=part.originalAdjustment.rotation,
        scale=part.originalAdjustment.scale},
      paintSlots=slots,customPaint=a.customPaint,
      colors=a.customPaint and a.customColors or colors,
      finish=a.customPaint and a.customFinish or finish or defaultFinish,
      paintJobSupported=remappable and vehicle and vehicle.paintJobs and
        #vehicle.paintJobs.options>0 or false,
      paintJobEnabled=a.paintJobEnabled,mirrorSupported=false}
  end
  function owner.restore(id,state)
    if id=='glass_tint' then
      local ok,reason=applyGlass(state.color,state.darkness)
      if not ok then return false,reason end
      glassColor=clone(state.color)
      glassDarkness=state.darkness
      return true
    end
    local part,isPlate=partOf(id)
    if not part then return false,'Body component is no longer available' end
    if isPlate and part.detached or not isPlate and renderer.detached[id] then
      return false,'Repair the detached body part first'
    end
    part.adjustment=clone(state)
    if isPlate then
      part.attachmentOverride=part.adjustment.attachment or part.defaultAttachment
      refreshPlateTransform(part)
      if not part.adjustment.swing then part.pendulum=nil end
      return true
    end
    scalePart(part)
    local a=part.adjustment
    materials.panelPaint(id,a.customPaint,a.customColors,a.customFinish)
    materials.panelPaintJob(id,a.paintJobEnabled)
    -- A tracked PM must be hidden before releasing its visibility reference.
    -- Otherwise Undo/Redo leaves an unowned mesh frozen at its previous pose.
    if a.hidden then
      if part.visible then part.visible:setHidden(true);part.visible=nil end
      for _,lamp in ipairs(part.lamps or {}) do
        if lamp.visible then lamp.visible:setHidden(true);lamp.visible=nil end
      end
    end
    part.last={}
    for _,lamp in ipairs(part.lamps or {}) do lamp.last={} end
    return true
  end
  function owner.adjust(id,field,value)
    if id=='glass_tint' then
      if field=='reset' then return owner.restore(id,{color={255,255,255},darkness=0}) end
      if field=='glassDarkness' then
        if type(value)~='number' or value~=value or value<0 or value>1 then
          return false,'Invalid glass darkness'
        end
        return owner.restore(id,{color=glassColor,darkness=value})
      end
      if field~='glassColor' or type(value)~='table' or #value~=3 then
        return false,'Glass Tint only supports color and darkness changes'
      end
      for _,channel in ipairs(value) do
        if type(channel)~='number' or channel<0 or channel>255 then
          return false,'Invalid glass colour'
        end
      end
      return owner.restore(id,{color=value,darkness=glassDarkness})
    end
    local part,isPlate=partOf(id)
    if not part then return false,'Body component is not available' end
    if isPlate and part.detached or not isPlate and renderer.detached[id] then
      return false,'Repair the detached body part first'
    end
    local a=part.adjustment
    if field=='reset' then
      return owner.restore(id,part.originalAdjustment)
    elseif isPlate and field=='swing' then
      if type(value)~='boolean' then return false,'Invalid plate swing setting' end
      a.swing=value
      if not value then part.pendulum=nil end
      return true
    elseif isPlate and field=='attachment' then
      local valid=value=='Body' or renderer.parts[value]~=nil
      if not valid then return false,'Attachment does not exist' end
      local oldFrame=attachmentFrame(part,a.attachment)
      local newFrame=attachmentFrame(part,value)
      if not oldFrame or not newFrame then return false,'Target attachment is not currently posed' end
      local c=part.localPlateCenter
      local oldCenter=point(oldFrame,{c[1]+a.position[1],c[2]+a.position[2],c[3]+a.position[3]})
      local oldAxes=frameRotation(oldFrame,a.rotation)
      local nextPos=projected(newFrame,oldCenter)
      a.position={nextPos[1]-c[1],nextPos[2]-c[2],nextPos[3]-c[3]}
      a.rotation=localEuler(newFrame,oldAxes)
      a.attachment=value
      part.attachmentOverride=value
    elseif field=='position' or field=='rotation' or field=='scale' then
      local axis,n=value.axis,value.value
      local min,max=field=='scale' and 0.05 or (field=='rotation' and -360 or (isPlate and -40 or -20)),
        field=='scale' and 10 or (field=='rotation' and 360 or (isPlate and 40 or 20))
      if type(axis)~='number' or axis<1 or axis>3 or type(n)~='number' or n~=n or n<min or n>max then
        return false,'Adjustment value is out of range'
      end
      a[field][axis]=n
      if field=='scale' and not isPlate then scalePart(part) end
    elseif field=='hidden' then
      if type(value)~='boolean' then return false,'Invalid visibility' end
      a.hidden=value
    elseif isPlate then
      return false,'Unsupported license plate adjustment'
    elseif field=='customPaint' then
      local slots=materials.panelInfo(id)
      if #slots==0 then return false,'This component has no paint colour slots' end
      if type(value)~='boolean' then return false,'Invalid paint override' end
      a.customPaint=value
      if value and not a.customColors then
        local colors,finish=getPaint()
        a.customColors=clone(colors)
        a.customFinish=clone(finish or defaultFinish)
      end
      materials.panelPaint(id,value,a.customColors,a.customFinish)
    elseif field=='color' then
      if not a.customPaint then return false,'Enable individual paint first' end
      local slots=materials.panelInfo(id)
      local valid=false
      for _,slot in ipairs(slots) do if slot==value.slot then valid=true;break end end
      if not valid or type(value.rgb)~='table' or #value.rgb~=3 then return false,'Invalid paint colour slot' end
      for _,n in ipairs(value.rgb) do
        if type(n)~='number' or n<0 or n>255 then return false,'Invalid paint colour' end
      end
      a.customColors[value.slot]=clone(value.rgb)
      materials.panelPaint(id,true,a.customColors,a.customFinish)
    elseif field=='finish' then
      if not a.customPaint then return false,'Enable individual paint first' end
      if defaultFinish[value.field]==nil or type(value.value)~='number' or
         value.value<0 or value.value>1 then return false,'Invalid paint finish' end
      a.customFinish[value.field]=value.value
      materials.panelPaint(id,true,a.customColors,a.customFinish)
    elseif field=='paintJob' then
      if type(value)~='boolean' then return false,'Invalid paintjob setting' end
      local slots,remappable=materials.panelInfo(id)
      local vehicle=getVehicle()
      if not remappable or not vehicle or not vehicle.paintJobs or
        #vehicle.paintJobs.options==0 then return false,'Body component has no paintjob remap' end
      a.paintJobEnabled=value
      materials.panelPaintJob(id,value)
    else
      return false,'Unsupported body part adjustment'
    end
    if isPlate then refreshPlateTransform(part)
    else part.last={} end
    return true
  end
  function owner.plateGizmoPose(id)
    local plate=plates()[id]
    local record=plate and plate.record
    if not record or record.detached or not record.visible or record.adjustment.hidden then return nil end
    local frame=record.attachmentFrame
    if not frame then return nil end
    local c,p=record.localPlateCenter,record.adjustment.position
    local x,y,z=frame.x,frame.y,frame.z
    local t=record.cosmeticTransform
    local sc=record.adjustment.scale
    local px,py,pz=c[1]+p[1],c[2]+p[2],c[3]+p[3]
    if t then
      px=t.bias[1]+t.x[1]*sc[1]*c[1]+t.y[1]*sc[2]*c[2]+t.z[1]*sc[3]*c[3]
      py=t.bias[2]+t.x[2]*sc[1]*c[1]+t.y[2]*sc[2]*c[2]+t.z[2]*sc[3]*c[3]
      pz=t.bias[3]+t.x[3]*sc[1]*c[1]+t.y[3]*sc[2]*c[2]+t.z[3]*sc[3]*c[3]
    end
    local origin=frame.origin
    local point={x=origin.x+x.x*px+y.x*py+z.x*pz,
      y=origin.y+x.y*px+y.y*py+z.y*pz,z=origin.z+x.z*px+y.z*py+z.z*pz}
    local function rotated(a)
      return {x=x.x*a[1]+y.x*a[2]+z.x*a[3],
        y=x.y*a[1]+y.y*a[2]+z.y*a[3],z=x.z*a[1]+y.z*a[2]+z.z*a[3]}
    end
    return {position=point,axes=t and {rotated(t.x),rotated(t.y),rotated(t.z)} or {x,y,z},
      offsetAxes={x,y,z},adjustment=record.adjustment}
  end
  return owner
end
return M
