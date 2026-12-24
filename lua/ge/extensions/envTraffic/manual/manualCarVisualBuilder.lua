-- GELua uses the same compiled resource as VLua, with independent wheel slots.
local compiled=require('envTraffic/presentation/compiledPM')
local wheelOpening=require('envTraffic/manual/wheelOpening')
local tankTurret=require('envTraffic/presentation/tankTurret')
local hybridNative=require('envTraffic/presentation/hybridNative')
local sceneFolders=require('envTraffic/presentation/sceneFolders')
local M={}
-- Weak keys follow the existing immutable compiled geometry lifetime.
local modelPlans=setmetatable({},{__mode='k'})
local geometryExpansionAngle=25
function M.setGeometryExpansionAngle(degrees)
  assert(type(degrees)=='number' and degrees>=0 and degrees<=40,'Geometry expansion angle must be a number from 0 to 40 degrees')
  geometryExpansionAngle=degrees
  return degrees
end
local function partition(src,isRed)
  local red,green={},{}
  local faces=src.faces
  for i=1,#faces,3 do
    local a,b,c=faces[i],faces[i+1],faces[i+2]
    local dst=isRed(a,b,c) and red or green
    local n=#dst
    dst[n+1],dst[n+2],dst[n+3]=a,b,c
  end
  return {red=#red>0 and (#green==0 and faces or red) or nil,
    green=#green>0 and (#red==0 and faces or green) or nil}
end
-- A roller joins opposite wheel centres, with the actual visual radius at each end.
local function steamrollers(anchors,tank,angle,tireVolumes)
  local slope=math.tan(math.rad(angle))
  local rollers={}
  local function pair(i,j)
    local a,b=anchors[i],anchors[j]
    if not a or not b then return end
    local dx,dy,dz=b.x-a.x,b.y-a.y,b.z-a.z
    local length2=dx*dx+dy*dy+dz*dz
    if length2==0 then return end
    rollers[#rollers+1]={x=a.x,y=a.y,z=a.z,dx=dx,dy=dy,dz=dz,
      invLength2=1/length2,r=a.r,dr=b.r-a.r,
      flare=math.sqrt(length2)*slope}
  end
  pair(1,3);pair(2,4);pair(5,6)
  if tank then for i=7,11,2 do pair(i,i+1) end end
  for _,w in ipairs(tireVolumes) do
    rollers[#rollers+1]={x=w.x-w.width*0.5,y=w.y,z=w.z,dx=w.width,dy=0,dz=0,
      invLength2=1/(w.width*w.width),r=w.r,dr=0}
  end
  return rollers
end
local function rollerPartition(src,rollers,pivot)
  local verts=src.verts
  local px,py,pz=0,0,0
  if pivot then px,py,pz=pivot[1],pivot[2],pivot[3] end
  return partition(src,function(a,b,c)
    local va,vb,vc=verts[a.v+1],verts[b.v+1],verts[c.v+1]
    local x=(va.x+vb.x+vc.x)/3+px
    local y=(va.y+vb.y+vc.y)/3+py
    local z=(va.z+vb.z+vc.z)/3+pz
    for _,r in ipairs(rollers) do
      local dx,dy,dz=x-r.x,y-r.y,z-r.z
      local t=(dx*r.dx+dy*r.dy+dz*r.dz)*r.invLength2
      if t>=0 and t<=1 then
        dx,dy,dz=dx-t*r.dx,dy-t*r.dy,dz-t*r.dz
        local radius=r.r+t*r.dr
        if r.flare then radius=radius+math.min(t,1-t,0.25)*r.flare end
        if dx*dx+dy*dy+dz*dz<=radius*radius then return false end
      end
    end
    return true
  end)
end
local function preparePlan(data,vehicle,scale)
  local angle=geometryExpansionAngle
  local cached=modelPlans[data]
  if cached and cached.definition==vehicle and cached.angle==angle then return cached end
  local wheels,tireVolumes={},{}
  for _,slot in ipairs(data.manualWheelSlots) do
    local id=slot.parent or slot.id
    -- Same physical axle mapping as manualCarPresentation.updateWheelVisual.
    local physicalId=vehicle.tankRoadwheels and id or (id==5 and 2 or (id==6 and 4 or id))
    local mount=vehicle.wheels[physicalId]
    local y=-mount.y
    if not vehicle.tankRoadwheels and id>=5 then
      y=y-(vehicle.hybrid.middleAxle.forwardOffsetMeters or 0)
    end
    local family=slot.mesh:sub(1,5)=='front' and 'front' or (slot.mesh:sub(1,6)=='middle' and 'middle' or 'rear')
    local r=slot.radius*scale[family]/data.wheelDefaultScale[family]
    local x,z=-mount.x,mount.z-vehicle.originDrop
    local offset=slot.offset
    tireVolumes[#tireVolumes+1]={x=x+offset.x,y=y+offset.y,z=z+offset.z,r=r,width=slot.width}
    if not slot.parent then wheels[id]={x=x,y=y,z=z,r=r} end
  end
  local plan={partitions={},definition=vehicle,angle=angle,
    openingRadii=cached and cached.definition==vehicle and cached.openingRadii or {},
    rollers=steamrollers(wheels,vehicle.tankRoadwheels,angle,tireVolumes)}
  modelPlans[data]=plan
  return plan
end
function M.new(scene,materialsOwner,instanceSuffix,acceptHybridCar,plate)
  local plan,data
  local function sections(mesh,panelId,wheel,articulated)
    if wheel then
      return compiled.sections(mesh,true,function(source) return materialsOwner.resolve(source,true) end)
    end
    local result,triangles={},0
    for _,src in ipairs(mesh.sections) do
      if not src.manualOmit then
        local source=src.material
        local partition=plan.partitions[src]
        if partition==nil then
          if materialsOwner.opaqueEligible(source,panelId) then
            local panel=panelId and data.damagePanels[panelId]
            if articulated then partition={red=src.faces}
            else partition=rollerPartition(src,plan.rollers,panel and panel.pivot) end
          else partition=false end
          plan.partitions[src]=partition
        end
        local function append(faces,material)
          result[#result+1]={verts=src.verts,normals=src.normals,uvs=src.uvs,faces=faces,source=source,material=material}
        end
        if partition then
          if partition.green then
            append(partition.green,panelId and materialsOwner.panelMaterial(panelId,source,false) or materialsOwner.resolve(source,nil,false))
          end
          if partition.red then
            append(partition.red,panelId and materialsOwner.panelMaterial(panelId,source,true) or materialsOwner.resolve(source,nil,true))
          end
        else
          append(src.faces,panelId and materialsOwner.panelMaterial(panelId,source) or materialsOwner.resolve(source))
        end
        triangles=triangles+#src.faces/3
      end
    end
    return result,triangles
  end
  local function build(activeVehicle,activeModel,activeExtras,selectedPaint,paintFinish)
    local h=activeVehicle.hybrid
    assert(h and h.schemaVersion==6,'STRICT HYBRID: reconvert '..activeModel)
    data=compiled.load(h)
    local wheelPlan=compiled.plan(data,activeVehicle.wheelSizing)
    plan=preparePlan(data,activeVehicle,wheelPlan)
    local paintColors=selectedPaint or {h.fixedPaintRGB,h.fixedPaintRGB}
    for _,slot in ipairs(h.nativePaintSlots or {}) do
      if not paintColors[slot] then paintColors[slot]=h.fixedPaintRGB end
    end
    local visual,articulatedTurret,turretMeshes,steeringVisual,steeringPivot,steeringAxis
    local wheelVisuals,wheelSlots,wheelInnerParents={},{},{}
    local body,triangles=sections(data.body)
    local submeshes=#body
    assert(#body>0,'Empty compiled manual body')
    visual=scene.newMesh('envTraffic_manual_body',body,'Body')
    local function meshObject(name,mesh,kind,detail)
      local s,t
      if detail=='Steering' then
        s,t=compiled.sections(mesh,true,function(source)
          return materialsOwner.resolve(source,nil,true)
        end)
      else
        s,t=sections(mesh,nil,nil,detail=='TankTurret' or detail=='TankCannon')
      end
      assert(#s>0,'Empty compiled manual mesh '..name)
      triangles=triangles+t;submeshes=submeshes+#s
      return scene.newMesh(name,s,kind,detail)
    end
    if data.steeringWheel then
      steeringPivot=data.steeringWheel.pivot;steeringAxis=data.steeringWheel.axis
      steeringVisual=meshObject('envTraffic_manual_steering_wheel',data.steeringWheel,'Body','Steering')
    end
    if data.tankArticulated then
      local tank=data.tankArticulated
      articulatedTurret=tankTurret.new(compiled.pivots(tank))
      turretMeshes={a=meshObject('envTraffic_manual_tank_turret',tank.a,'Body','TankTurret'),
        b=meshObject('envTraffic_manual_tank_cannon',tank.b,'Body','TankCannon')}
    end
    local prepared={}
    for _,slot in ipairs(data.manualWheelSlots) do
      local entry=prepared[slot.mesh]
      if not entry then
        local mesh,scale=compiled.wheel(data,slot.mesh,wheelPlan)
        local s,t=sections(mesh,nil,true)
        entry={sections=s,triangles=t,scale=scale};prepared[slot.mesh]=entry
      end
      local id=slot.id
      local wheelName
      if activeVehicle.tankRoadwheels then wheelName='tank_wheel_'..id
      elseif slot.parent then wheelName='inner_wheel_'..id
      else wheelName=({[1]='front_left',[2]='rear_left',[3]='front_right',[4]='rear_right',[5]='middle_left',[6]='middle_right'})[id] end
      wheelVisuals[id]=scene.newMesh('envTraffic_manual_'..wheelName,entry.sections,'Wheels')
      triangles=triangles+entry.triangles;submeshes=submeshes+#entry.sections
      local offset=slot.offset
      local opening=plan.openingRadii[slot]
      if opening==nil then
        local radius=slot.radius*entry.scale
        -- Identical compiled recipes can share a measurement even when their slot IDs differ.
        for previous,value in pairs(plan.openingRadii) do
          local p=previous.offset
          if previous.mesh==slot.mesh and previous.side==slot.side and previous.radius==slot.radius and
              p.x==offset.x and p.y==offset.y and p.z==offset.z then
            opening=value;break
          end
        end
        if opening==nil then
          opening=wheelOpening.radius(entry.sections,offset,radius,slot.side=='left' and 1 or -1)
        end
        plan.openingRadii[slot]=opening
      end
      wheelSlots[id]={id=id,label=slot.label,side=slot.side,parent=slot.parent,width=slot.width,
        radius=slot.radius*entry.scale,openingRadius=opening,offset={x=offset.x,y=offset.y,z=offset.z}}
      wheelInnerParents[id]=slot.parent
    end
    local dualRearMarkOffsets
    if data.dualRearMarkOffsets then
      dualRearMarkOffsets={[2]=data.dualRearMarkOffsets['2'],[4]=data.dualRearMarkOffsets['4']}
    end
    local car={_compiledPM=data,protectMotionBlur=true,id='manual_'..activeModel..instanceSuffix,vehicleDef=activeVehicle,vehicleModel=activeModel,
      _hybridArticulatedMeshes=articulatedTurret and {lod50_misc_a=true,lod50_misc_b=true} or nil,
      paintColors=paintColors,paintFinish=paintFinish,licensePlate=plate.info(),sceneFolder=scene.folder,selectedExtras=activeExtras or {},ai={reversing=false},_indicatorLeft=false,_indicatorRight=false}
    local actor,err=hybridNative.create(car,nil,sceneFolders)
    if not actor then error('STRICT HYBRID: native component shape failed: '..tostring(err)) end
    acceptHybridCar(car)
    scene.addObject(actor)
    local plateActors,plateErr=hybridNative.createPlateShapes(car,sceneFolders)
    if not plateActors then error('STRICT HYBRID: native plate shape failed: '..tostring(plateErr)) end
    for _,plateActor in ipairs(plateActors) do scene.addObject(plateActor) end
    local desired=2+#data.manualWheelSlots+(turretMeshes and 2 or 0)+(steeringVisual and 1 or 0)+#plateActors
    assert(#scene.objects==desired,'Unexpected compiled GELua object count')
    return {visual=visual,articulatedTurret=articulatedTurret,turretMeshes=turretMeshes,
      steeringVisual=steeringVisual,steeringPivot=steeringPivot,steeringAxis=steeringAxis,
      dualRearMarkOffsets=dualRearMarkOffsets,wheelVisualMounts=activeVehicle.wheels,
      wheelVisuals=wheelVisuals,wheelSlots=wheelSlots,wheelInnerParents=wheelInnerParents,
      visualMode='hybrid',visualTriangles=triangles,visualSubmeshes=submeshes,
      visualParts=#body+#wheelVisuals,paintColors=paintColors}
  end
  local function clear() plan,data=nil,nil end
  return {sections=sections,build=build,clear=clear}
end
return M
