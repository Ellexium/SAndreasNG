-- GELua uses the same compiled resource as VLua, with independent wheel slots.
local compiled=require('envTraffic/presentation/compiledPM')
local tankTurret=require('envTraffic/presentation/tankTurret')
local hybridNative=require('envTraffic/presentation/hybridNative')
local sceneFolders=require('envTraffic/presentation/sceneFolders')
local M={}
function M.new(scene,materialsOwner,instanceSuffix,acceptHybridCar,plate)
  local function sections(mesh,panelId)
    return compiled.sections(mesh,true,function(source,id)
      return id and materialsOwner.panelMaterial(id,source) or materialsOwner.resolve(source)
    end,panelId)
  end
  local function build(activeVehicle,activeModel,activeExtras,selectedPaint,paintFinish)
    local h=activeVehicle.hybrid
    assert(h and h.schemaVersion==6,'STRICT HYBRID: reconvert '..activeModel)
    local data=compiled.load(h)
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
      local s,t=sections(mesh)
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
    local plan=compiled.plan(data,activeVehicle.wheelSizing)
    local prepared={}
    for _,slot in ipairs(data.manualWheelSlots) do
      local entry=prepared[slot.mesh]
      if not entry then
        local mesh,scale=compiled.wheel(data,slot.mesh,plan)
        local s,t=sections(mesh)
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
      wheelSlots[id]={id=id,label=slot.label,side=slot.side,parent=slot.parent,width=slot.width,
        radius=slot.radius*entry.scale,offset={x=offset.x,y=offset.y,z=offset.z}}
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
  return {sections=sections,build=build}
end
return M
