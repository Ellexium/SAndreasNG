local M={}
local particleTime=require('envTraffic/presentation/particleTime')
local config=require('envTraffic/config/destructionVfxSettings')
local gelua=require('envTraffic/manual/geLuaRegistry')
local fragments=require('envTraffic/physics/generalFragmentManager')
local fleet=require('envTraffic/fleet/core')
local collisionAudio=require('envTraffic/audio/collisionSettings')
local terra=require('envTraffic/bridge/terraEnvironment')
local lod=require('envTraffic/presentation/lod')
local spawnViews,updateViews={},{}
local BURN_PATH='/art/sounds/envtraffic/impactsfx/burning.wav'
local burnAvailable=nil
local max,min=math.max,math.min
local particleTexture='art/shapes/particles/smoke'
local nodeData,definitions,slots=nil,{},{}
local emitters={}
local initialized=false
local prewarmRequested=false
local revision,preparedRevision=0,-1
local errorText
local serial=0
local count=0
local MAX_SLOTS=12
local carSlots={}
local LIGHT_UPDATE_PERIOD=1/20
local function field(obj,key,val,index) obj:setField(key,index or 0,tostring(val)) end
local function destroy(obj) if obj then pcall(function() obj:delete() end) end end
local function create(kind,name,props,arrays)
  local obj=assert(createObject(kind),'Cannot construct '..kind)
  obj.canSave=false
  for k,val in pairs(props) do field(obj,k,val) end
  if arrays then
    for key,arr in pairs(arrays) do
      for i,val in ipairs(arr) do field(obj,key,val,i-1) end
    end
  end
  obj:registerObject(name)
  return obj
end
local function stop(slot)
  if slot.fire then slot.fire:setActive(false) end
  if slot.smoke then slot.smoke:setActive(false) end
  if slot.light then slot.light:setLightEnabled(false) end
  if slot.burn then slot.burn:stop();slot.burn:setField('volume',0,'0') end
  slot.anchor=nil
  slot.active=false
  slot.emissionPaused=false
end
local function clearCarSlots()
  for id,slot in pairs(carSlots) do
    destroy(slot.engine)
    for _,node in ipairs(slot.bonnet) do destroy(node) end
    carSlots[id]=nil
  end
end
local function clearNodes()
  for _,slot in ipairs(slots) do
    stop(slot);destroy(slot.fire);destroy(slot.smoke);destroy(slot.light);destroy(slot.burn)
  end
  slots={};count=0
end
local function clearResources(nativeTeardown)
  clearCarSlots()
  clearNodes()
  -- All particle definitions precede their referencing emitters in particleDefs.
  if not nativeTeardown then
    for i=#definitions,1,-1 do destroy(definitions[i]) end
  end
  definitions={};emitters={}
  if nodeData then particleTime.untrack(nodeData) end
  if not nativeTeardown then destroy(nodeData) end
  nodeData=nil
  initialized=false
end
local function def(kind,name,props,arrays)
  local obj=create(kind,name,props,arrays)
  definitions[#definitions+1]=obj
  return obj
end
local function particleDefs(s)
  local fireColor={
    '1 0.89 0.25 0.83','1 0.49 0.045 0.78',
    '0.75 0.095 0.015 0.40','0.20 0.025 0.015 0'
  }
  local dark=max(0.02,1-s.smokeDarkness)
  local alpha=s.smokeOpacity
  local smokeColor={
    string.format('%.3f %.3f %.3f 0',dark,dark,dark),
    string.format('%.3f %.3f %.3f %.3f',dark,dark,dark,alpha),
    string.format('%.3f %.3f %.3f %.3f',dark*1.35,dark*1.35,dark*1.35,alpha*0.56),
    string.format('%.3f %.3f %.3f 0',dark*1.8,dark*1.8,dark*1.8)
  }
  def('ParticleData','EnvTrafficDestructionFireParticle',{
    textureName=particleTexture,animTexName=particleTexture,
    dragCoefficient=0.9,gravityCoefficient=-0.22*s.fireRise,
    windCoefficient=0.2,inheritedVelFactor=0,
    lifetimeMS=670,lifetimeVarianceMS=180,
    spinRandomMin=-120,spinRandomMax=120,useInvAlpha='1',
  },{colors=fireColor,sizes={0.21*s.fireSize,0.53*s.fireSize,0.69*s.fireSize,0.20*s.fireSize},times={0,0.22,0.62,1}})
  def('ParticleData','EnvTrafficDestructionSmokeParticle',{
    textureName=particleTexture,animTexName=particleTexture,
    dragCoefficient=0.65,gravityCoefficient=-0.28*s.smokeRise,
    windCoefficient=0.55,inheritedVelFactor=0,
    lifetimeMS=2800,lifetimeVarianceMS=450,
    spinRandomMin=-75,spinRandomMax=75,useInvAlpha='1',
  },{colors=smokeColor,sizes={0.34*s.smokeSize,0.95*s.smokeSize,1.65*s.smokeSize,2.5*s.smokeSize},times={0,0.18,0.54,1}})
  local aircraftDark=max(0.02,1-s.aircraftSmokeDarkness)
  local aircraftAlpha=s.aircraftSmokeOpacity
  local aircraftColor={
    string.format('%.3f %.3f %.3f 0',aircraftDark,aircraftDark,aircraftDark),
    string.format('%.3f %.3f %.3f %.3f',aircraftDark,aircraftDark,aircraftDark,aircraftAlpha),
    string.format('%.3f %.3f %.3f %.3f',aircraftDark*1.35,aircraftDark*1.35,aircraftDark*1.35,aircraftAlpha*0.56),
    string.format('%.3f %.3f %.3f 0',aircraftDark*1.8,aircraftDark*1.8,aircraftDark*1.8)
  }
  def('ParticleData','EnvTrafficAircraftDamageSmokeParticle',{
    textureName=particleTexture,animTexName=particleTexture,
    dragCoefficient=0.65,gravityCoefficient=-0.28*s.aircraftSmokeRise,
    windCoefficient=0.55,inheritedVelFactor=0,
    lifetimeMS=math.floor(s.aircraftSmokeLifetime),lifetimeVarianceMS=math.floor(s.aircraftSmokeLifetime*450/2800),
    spinRandomMin=-75,spinRandomMax=75,useInvAlpha='1',
  },{colors=aircraftColor,sizes={0.34*s.aircraftSmokeSize,0.95*s.aircraftSmokeSize,1.65*s.aircraftSmokeSize,2.5*s.aircraftSmokeSize},times={0,0.18,0.54,1}})
  for _,name in ipairs({'carBonnet','carEngine'}) do
    local dark=max(0.02,1-s[name..'Darkness'])
    local alpha=s[name..'Opacity']
    local color={
      string.format('%.3f %.3f %.3f 0',dark,dark,dark),
      string.format('%.3f %.3f %.3f %.3f',dark,dark,dark,alpha),
      string.format('%.3f %.3f %.3f %.3f',dark*1.35,dark*1.35,dark*1.35,alpha*0.56),
      string.format('%.3f %.3f %.3f 0',dark*1.8,dark*1.8,dark*1.8)
    }
    def('ParticleData','EnvTraffic'..name..'SmokeParticle',{
      textureName=particleTexture,animTexName=particleTexture,
      dragCoefficient=0.65,gravityCoefficient=-0.28*s[name..'Rise'],
      windCoefficient=0.55,inheritedVelFactor=0,
      lifetimeMS=math.floor(s[name..'Lifetime']),
      lifetimeVarianceMS=math.floor(s[name..'Lifetime']*450/2800),
      spinRandomMin=-75,spinRandomMax=75,useInvAlpha='1',
    },{colors=color,sizes={0.34*s[name..'Size'],0.95*s[name..'Size'],
      1.65*s[name..'Size'],2.5*s[name..'Size']},times={0,0.18,0.54,1}})
  end
  for level=1,8 do
    local intensity=level/8
    local fp=max(18,math.floor(150/(max(0.05,s.fireDensity)*intensity)))
    local sp=max(24,math.floor(180/(max(0.05,s.smokeDensity)*intensity)))
    emitters['Fire'..level]=def('ParticleEmitterData','EnvTrafficDestructionFireRate'..level,{
      particles='EnvTrafficDestructionFireParticle',ejectionPeriodMS=fp,periodVarianceMS=math.floor(fp*0.10),
      ejectionVelocity=0.5*s.fireRise,velocityVariance=0.32*s.fireRise,
      thetaMin=0,thetaMax=55,phiVariance=360,ejectionOffset=0,blendStyle=s.fireEmissive and 'ADDITIVE' or 'NORMAL',
    })
    emitters['Smoke'..level]=def('ParticleEmitterData','EnvTrafficDestructionSmokeRate'..level,{
      particles='EnvTrafficDestructionSmokeParticle',ejectionPeriodMS=sp,periodVarianceMS=math.floor(sp*0.10),
      ejectionVelocity=0.48*s.smokeRise,velocityVariance=0.28*s.smokeRise,
      thetaMin=0,thetaMax=45,phiVariance=360,ejectionOffset=0,blendStyle='NORMAL',
    })
    local ap=max(24,math.floor(180/(max(0.05,s.aircraftSmokeDensity)*intensity)))
    emitters['AircraftSmoke'..level]=def('ParticleEmitterData','EnvTrafficAircraftSmokeRate'..level,{
      particles='EnvTrafficAircraftDamageSmokeParticle',ejectionPeriodMS=ap,periodVarianceMS=math.floor(ap*0.10),
      ejectionVelocity=0.48*s.aircraftSmokeRise,velocityVariance=0.28*s.aircraftSmokeRise,
      thetaMin=0,thetaMax=45,phiVariance=360,ejectionOffset=0,blendStyle='NORMAL',
    })
    for _,name in ipairs({'carBonnet','carEngine'}) do
      local rate=max(24,math.floor(180/(max(0.05,s[name..'Density'])*intensity)))
      emitters[name..level]=def('ParticleEmitterData','EnvTraffic'..name..'SmokeRate'..level,{
        particles='EnvTraffic'..name..'SmokeParticle',
        ejectionPeriodMS=rate,periodVarianceMS=math.floor(rate*0.10),
        ejectionVelocity=0.48*s[name..'Rise'],velocityVariance=0.28*s[name..'Rise'],
        thetaMin=0,thetaMax=45,phiVariance=360,ejectionOffset=0,blendStyle='NORMAL',
      })
    end
  end
end
local function newNode(label)
  serial=serial+1
  local obj=create('ParticleEmitterNode','EnvTrafficDestruction_'..label..'_'..serial,{
    dataBlock='EnvTrafficDestructionNodeData',
    emitter=(label=='carBonnet' or label=='carEngine') and ('EnvTraffic'..label..'SmokeRate1')
      or ('EnvTrafficDestruction'..label..'Rate1'),
    velocity=0.3,active='0',
  })
  obj:setPosRot(0,0,-10000,0,0,0,1)
  obj:setActive(false)
  return obj
end
-- Native deformation is owned by JBeam nodes, not by the shell explosion position.
local function nativeNodeWorld(vehicle,node,out)
  local ok,rel=pcall(vehicle.getNodePosition,vehicle,node)
  if not ok or not rel then return nil end
  local origin=vehicle:getPosition()
  out=out or {}
  out.x=origin.x+rel.x;out.y=origin.y+rel.y;out.z=origin.z+rel.z
  return out
end
local function nativeAnchor(id,pos,nodeId)
  local vehicle=be and be:getObjectByID(id)
  if not vehicle or not vehicle.getNodeCount or not vehicle.getNodePosition then return nil end
  local ok,count=pcall(vehicle.getNodeCount,vehicle)
  if not ok or type(count)~='number' or count<1 then return nil end
  if nodeId~=nil then
    if nodeId<0 or nodeId>=count then return nil end
    return {kind='native',id=id,vehicle=vehicle,node=nodeId}
  end
  local closest,best
  local point={}
  for i=0,count-1 do
    local p=nativeNodeWorld(vehicle,i,point)
    if p then
      local dx,dy,dz=p.x-pos.x,p.y-pos.y,p.z-pos.z
      local dist=dx*dx+dy*dy+dz*dz
      if not best or dist<best then best=dist;closest=i end
    end
  end
  if not closest then return nil end
  return {kind='native',id=id,vehicle=vehicle,node=closest}
end
local function getTarget(kind,id)
  if kind=='fragment' then return fragments.getDestructionVfxTarget(id) end
  if kind=='ambient' then
    local st=fleet.getCameraTarget(id,true)
    if not st then return nil end
    return st,nil
  end
  local e=gelua.get(id)
  if not e then return nil end
  return e.instance.getDestructionVfxTarget()
end
local function toLocal(st,pos)
  local dx,dy,dz=pos.x-st.pos.x,pos.y-st.pos.y,pos.z-st.pos.z
  return dx*st.right.x+dy*st.right.y+dz*st.right.z,
    dx*st.forward.x+dy*st.forward.y+dz*st.forward.z,
    dx*st.up.x+dy*st.up.y+dz*st.up.z
end
local function nearestSphereSurface(shape,x,y,z)
  local spheres=shape and shape.spheres
  if not spheres or #spheres==0 then return x,y,z end
  local bx,by,bz,best,selected=nil,nil,nil,math.huge,nil
  for i=1,#spheres do
    local sp=spheres[i]
    local dx,dy,dz=x-sp[1],y-sp[2],z-sp[3]
    local len=math.sqrt(dx*dx+dy*dy+dz*dz)
    local radius=sp[4]
    local px,py,pz
    if len>1e-7 then
      local a=radius/len
      px,py,pz=sp[1]+dx*a,sp[2]+dy*a,sp[3]+dz*a
    else
      px,py,pz=sp[1],sp[2],sp[3]+radius
    end
    local dd=(x-px)^2+(y-py)^2+(z-pz)^2
    if dd<best then best=dd;bx,by,bz=px,py,pz;selected=sp end
  end
  return bx,by,bz,selected
end
local function closestBodyPoint(kind,st,shape,pos)
  local x,y,z=toLocal(st,pos)
  if kind=='ambient' and not (shape and shape.spheres and #shape.spheres>0) then
    -- Use the authored body envelope only for traffic without collision spheres.
    local halfWidth=(st.width or 0)*0.5
    local front=(st.length or 0)*0.5
    local halfHeight=(st.height or 0)*0.5
    if halfWidth>0 and front>0 and halfHeight>0 then
      local bottom=(st.centerHeight or 0)-halfHeight
      local top=bottom+2*halfHeight
      local cx=math.max(-halfWidth,math.min(halfWidth,x))
      local cy=math.max(-front,math.min(front,y))
      local cz=math.max(bottom,math.min(top,z))
      if cx==x and cy==y and cz==z then
        local a={halfWidth-x,halfWidth+x,front-y,front+y,top-z,z-bottom}
        local near=1
        for i=2,6 do if a[i]<a[near] then near=i end end
        if near==1 then cx=halfWidth elseif near==2 then cx=-halfWidth
        elseif near==3 then cy=front elseif near==4 then cy=-front
        elseif near==5 then cz=top else cz=bottom end
      end
      return cx,cy,cz
    end
  end
  return nearestSphereSurface(shape,x,y,z)
end
local function vehicleAnchor(kind,id,pos,collisionShape)
  local st,shape,shapeRevision=getTarget(kind,id)
  if collisionShape then shape=collisionShape end
  if not st or not st.pos or not st.right or not st.forward or not st.up then return nil end
  if (kind=='gelua' or kind=='fragment') and (not shape or #(shape.spheres or {})==0) then return nil end
  local x,y,z,sphere=closestBodyPoint(kind,st,shape,pos)
  local anchor={kind=kind,id=id,x=x,y=y,z=z,
    generation=kind=='ambient' and st.generation}
  if sphere then
    anchor.sphere=sphere
    anchor.shape=shape;anchor.shapeRevision=shapeRevision
    anchor.offsetX=x-sphere[1]
    anchor.offsetY=y-sphere[2]
    anchor.offsetZ=z-sphere[3]
  end
  return anchor
end
local function anchoredPosition(anchor,out)
  if anchor.kind=='native' then
    if not be or be:getObjectByID(anchor.id)~=anchor.vehicle then return nil end
    return nativeNodeWorld(anchor.vehicle,anchor.node,out)
  end
  local st,shape,shapeRevision=getTarget(anchor.kind,anchor.id)
  if not st then return nil end
  if anchor.kind=='ambient' and st.generation~=anchor.generation then return nil end
  local px=st.pos.x+st.right.x*anchor.x+st.forward.x*anchor.y+st.up.x*anchor.z
  local py=st.pos.y+st.right.y*anchor.x+st.forward.y*anchor.y+st.up.y*anchor.z
  local pz=st.pos.z+st.right.z*anchor.x+st.forward.z*anchor.y+st.up.z*anchor.z
  if anchor.sphere and (shape~=anchor.shape or shapeRevision~=anchor.shapeRevision) then
    if not shape or not shape.spheres then return nil end
    local source=anchor.sphere
    local found
    for i=1,#shape.spheres do
      local sp=shape.spheres[i]
      if sp==source or (sp[1]==source[1] and sp[2]==source[2] and
          sp[3]==source[3] and sp[4]==source[4]) then
        found=sp
        break
      end
    end
    if not found then return nil end
    anchor.sphere=found
    anchor.shape=shape;anchor.shapeRevision=shapeRevision
    anchor.x=found[1]+anchor.offsetX
    anchor.y=found[2]+anchor.offsetY
    anchor.z=found[3]+anchor.offsetZ
    px=st.pos.x+st.right.x*anchor.x+st.forward.x*anchor.y+st.up.x*anchor.z
    py=st.pos.y+st.right.y*anchor.x+st.forward.y*anchor.y+st.up.y*anchor.z
    pz=st.pos.z+st.right.z*anchor.x+st.forward.z*anchor.y+st.up.z*anchor.z
  end
  out=out or {}
  out.x=px;out.y=py;out.z=pz
  return out
end
local function makeLight()
  local obj=assert(createObject('PointLight'),'Fire PointLight unavailable')
  obj.canSave=false
  serial=serial+1
  obj:setField('intensityUnit',0,'lm')
  obj:setField('castShadows',0,'0')
  obj:setField('brightness',0,'1')
  obj:setField('isEnabled',0,'0')
  obj:registerObject('EnvTrafficDestructionFireLight_'..serial)
  if scenetree and scenetree.MissionGroup then scenetree.MissionGroup:addObject(obj.obj) end
  obj:setLightEnabled(false)
  return obj
end
local function burningEmitter(slot)
  if slot.burn then return slot.burn end
  if burnAvailable==nil then
    burnAvailable=FS and FS.fileExists and FS:fileExists(BURN_PATH) or false
    if not burnAvailable then errorText='Burning WAV not mounted: '..BURN_PATH end
  end
  if not burnAvailable then return nil end
  local obj=assert(createObject('SFXEmitter'),'Burning SFXEmitter unavailable')
  obj.canSave=false
  field(obj,'fileName',BURN_PATH)
  field(obj,'playOnAdd','0')
  field(obj,'isLooping','1')
  field(obj,'is3D','1')
  field(obj,'isStreaming','0')
  field(obj,'fadeInTime','0')
  field(obj,'fadeOutTime','0')
  field(obj,'referenceDistance','4')
  field(obj,'maxDistance','130')
  field(obj,'pitch','1')
  field(obj,'volume','0')
  serial=serial+1
  obj:registerObject('EnvTrafficDestructionBurn_'..serial)
  slot.burn=obj
  return obj
end
local function burningGain(slot,now)
  local tuning=collisionAudio.get()
  local age=now-slot.startTime
  local remaining=slot.untilTime-now
  local rampIn=tuning.burningFadeIn>0 and min(1,max(0,age/tuning.burningFadeIn)) or 1
  local rampOut=tuning.burningFadeOut>0 and min(1,max(0,remaining/tuning.burningFadeOut)) or 1
  return tuning.burningVolume*min(rampIn,rampOut)
end
local function updateBurning(slot,now,audible)
  local gain=audible and burningGain(slot,now) or 0
  if slot.burn.setVolumePitchCT then slot.burn:setVolumePitchCT(gain,1,0,0)
  else field(slot.burn,'volume',gain) end
end
local function updateLight(slot,s,now)
  if not (s.fireLightEnabled and s.fireEnabled and s.fireDensity>0) then
    if slot.light then slot.light:setLightEnabled(false) end
    return
  end
  if not slot.light then slot.light=makeLight() end
  local l=slot.light
  l:setField('radius',0,tostring(s.fireLightRadius))
  l:setField('color',0,string.format('%.3f %.3f %.3f 1',s.fireLightRed,s.fireLightGreen,s.fireLightBlue))
  local phase=now*16+slot.flickerPhase
  local flicker=1-s.fireLightFlicker*(0.5+0.25*math.sin(phase)+0.25*math.sin(phase*1.91))
  l:setField('intensity',0,string.format('%.1f',s.fireLightIntensity*flicker))
  l:setPosition(vec3(slot.pos.x,slot.pos.y,slot.pos.z+0.14))
  l:setLightEnabled(true)
end
local function ensure()
  if initialized and preparedRevision==revision then return true end
  clearResources()
  if type(createObject)~='function' then errorText='BeamNG particle creation API unavailable';return false,errorText end
  local ok,err=pcall(function()
    particleDefs(config.get())
    nodeData=create('ParticleEmitterNodeData','EnvTrafficDestructionNodeData',{timeMultiple=1})
    particleTime.track(nodeData)
  end)
  if not ok then
    errorText=tostring(err);clearResources();return false,errorText
  end
  initialized=true;preparedRevision=revision;errorText=nil
  return true
end
local function createSlot()
  local slot={pos={}}
  slots[#slots+1]=slot
  local ok,err=pcall(function()
    slot.fire=newNode('Fire');slot.smoke=newNode('Smoke')
    if prewarmRequested then slot.light=makeLight();burningEmitter(slot) end
  end)
  if not ok then
    destroy(slot.fire);destroy(slot.smoke);destroy(slot.light);destroy(slot.burn)
    slots[#slots]=nil;errorText=tostring(err);return nil
  end
  return slot
end
function M.prepareDestruction()
  prewarmRequested=true
  local ok,why=ensure()
  if not ok then return false,why end
  while #slots<MAX_SLOTS do if not createSlot() then return false,errorText end end
  for _,slot in ipairs(slots) do
    if not slot.light then slot.light=makeLight() end
    burningEmitter(slot)
  end
  return true
end
function M.changed()
  revision=revision+1
  if prewarmRequested then return M.prepareDestruction() end
end
local function selectSlot()
  for _,slot in ipairs(slots) do if not slot.active then return slot end end
  if #slots<MAX_SLOTS then return createSlot() end
  local oldest=slots[1]
  for _,slot in ipairs(slots) do
    if slot.untilTime<oldest.untilTime then oldest=slot end
  end
  stop(oldest)
  return oldest
end
local clock=0
-- GELua cars own bonnet state and geometry. This module owns only the emitters.
function M.carSmoke(id)
  if not config.get().carSmokeEnabled then return true end
  if carSlots[id] then return true end
  local e=gelua.get(id)
  if not e or not e.instance.getCarSmokePlacement() then return false end
  local ok,err=ensure()
  if not ok then return false,err end
  carSlots[id]={bonnet={},engine=newNode('carEngine'),levels={}}
  return true
end
function M.extinguishCarSmoke(id)
  local slot=carSlots[id]
  if not slot then return end
  destroy(slot.engine)
  for _,node in ipairs(slot.bonnet) do destroy(node) end
  carSlots[id]=nil
end
local function stopCarNode(slot,index,node)
  if slot.levels[index]~=0 then
    node:setActive(false)
    slot.levels[index]=0
  end
end
local function setCarNode(slot,index,node,kind,density,enabled,x,y,z)
  if density<=0 or not enabled then
    stopCarNode(slot,index,node)
    return
  end
  local level=min(8,max(1,math.floor(density/3*8+0.5)))
  if slot.levels[index]~=level then
    node:setActive(false)
    node:setEmitterDataBlock(emitters[kind..level])
    node:setActive(true)
    slot.levels[index]=level
  end
  node:setPosRot(x,y,z,0,0,0,1)
end
local function updateCarSmoke(s)
  for id,slot in pairs(carSlots) do
    local e=gelua.get(id)
    local data=e and e.instance.getCarSmokePlacement()
    if not data then
      M.extinguishCarSmoke(id)
    else
      local pose=data.pose
      local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
      local edge=data.edge
      local engineMode=data.detached or data.angle>=s.carSmokeEngineAngle*math.pi/180
      if engineMode then
        for i,node in ipairs(slot.bonnet) do stopCarNode(slot,i,node) end
        local xyz=data.engine
        if xyz then
          local x=-xyz[1]+s.carEngineOffsetX
          local y=-xyz[2]+s.carEngineOffsetY
          local z=xyz[3]+data.originDrop+s.carEngineOffsetZ
          setCarNode(slot,0,slot.engine,'carEngine',s.carEngineDensity,s.carSmokeEnabled,
            p.x+r.x*x+f.x*y+u.x*z,
            p.y+r.y*x+f.y*y+u.y*z,
            p.z+r.z*x+f.z*y+u.z*z)
        else
          stopCarNode(slot,0,slot.engine)
        end
      else
        stopCarNode(slot,0,slot.engine)
        if edge then
          local count=math.floor(s.carBonnetEmitterCount+0.5)
          for i=1,count do
            local node=slot.bonnet[i]
            if not node then node=newNode('carBonnet');slot.bonnet[i]=node end
            local x=edge.low+(edge.high-edge.low)*i/(count+1)
            local y,z=edge.y,edge.z
            local a=data.angle*edge.direction
            local cs,ss=math.cos(a),math.sin(a)
            if edge.axis=='z' then
              local dx,dy=x-edge.px,y-edge.py
              x=edge.px+dx*cs-dy*ss
              y=edge.py+dx*ss+dy*cs
            else
              local dy,dz=y-edge.py,z-edge.pz
              y=edge.py+dy*cs+dz*ss
              z=edge.pz+dz*cs-dy*ss
            end
            x=-x+s.carBonnetOffsetX
            y=-y+s.carBonnetOffsetY
            z=z+data.originDrop+s.carBonnetOffsetZ
            setCarNode(slot,i,node,'carBonnet',s.carBonnetDensity,s.carSmokeEnabled,
              p.x+r.x*x+f.x*y+u.x*z,
              p.y+r.y*x+f.y*y+u.y*z,
              p.z+r.z*x+f.z*y+u.z*z)
          end
          for i=count+1,#slot.bonnet do stopCarNode(slot,i,slot.bonnet[i]) end
        end
      end
    end
  end
end
function M.spawn(pos,target,smokeOnly)
  local water=terra.waterSurfaceAt(pos.x,pos.y,pos.z-.35)
  if water and pos.z<=water+.12 then return false,'Underwater fire suppressed' end
  local s=config.get()
  if smokeOnly and not s.aircraftSmokeEnabled then return false,'Aircraft smoke disabled' end
  if not smokeOnly and not s.fireEnabled and not s.smokeEnabled then return false,'Fire and smoke both disabled' end
  local burning=not smokeOnly and s.fireEnabled and s.fireDensity>0
  local multiseat=settings.getValue('multiseat')
  local anchor
  if target then
    if target.kind=='native' then
      if s.impactFollowVehicle or target.node~=nil then anchor=nativeAnchor(target.id,pos,target.node) end
    elseif target.kind=='gelua' or target.kind=='ambient' or target.kind=='fragment' then
      anchor=vehicleAnchor(target.kind,target.id,pos,target.shape)
    end
  end
  if anchor and target and target.sphere then
    local sp=target.sphere
    anchor.sphere=sp;anchor.x=sp[1];anchor.y=sp[2];anchor.z=sp[3]+sp[4]
    anchor.offsetX=0;anchor.offsetY=0;anchor.offsetZ=sp[4]
  end
  pos=(anchor and anchoredPosition(anchor)) or pos
  lod.collectCameras(spawnViews)
  local visual=lod.withinCameraDistance(spawnViews,pos.x,pos.y,pos.z,s.drawDistance*s.drawDistance)
  -- Retain attached smoke even before a view reaches it. Keep the existing
  -- out-of-range burning admission policy; audio ownership is unchanged.
  local follows=anchor and (s.impactFollowVehicle or smokeOnly or anchor.kind=='fragment' or (anchor.kind=='native' and anchor.node~=nil))
  if not visual and not (multiseat and burning) and not (follows and not burning) then
    return false,'Beyond VFX draw distance'
  end
  local ok,err=ensure()
  if not ok then return false,err end
  local slot=selectSlot()
  if not slot then return false,errorText end
  local function activate(obj,prefix,enabled,density)
    obj:setActive(false)
    if enabled and density>0 then
      local level=min(8,max(1,math.floor(density/3*8+0.5)))
      obj:setEmitterDataBlock(emitters[prefix..level])
      obj:setPosRot(pos.x,pos.y,pos.z,0,0,0,1)
      obj:setActive(visual and particleTime.running())
      return true
    end
    return false
  end
  slot.anchor=anchor
  slot.smokeOnly=smokeOnly==true
  slot.visual=visual
  slot.burning=false
  if target and (s.impactFollowVehicle or target.node~=nil) and not slot.anchor then
    errorText='Unable to attach fire to '..tostring(target.kind)..' target ID '..tostring(target.id)
  end
  slot.fireOn=activate(slot.fire,'Fire',burning,s.fireDensity)
  local water=terra.waterSurfaceAt(pos.x,pos.y,pos.z-.35)
  slot.smokeWet=water~=nil and pos.z<=water+.12
  slot.smokeWaterNext=clock+.16
  slot.smokeOn=activate(slot.smoke,smokeOnly and 'AircraftSmoke' or 'Smoke',
    smokeOnly and s.aircraftSmokeEnabled or (not smokeOnly and s.smokeEnabled),
    smokeOnly and s.aircraftSmokeDensity or s.smokeDensity)
  if slot.smokeWet then slot.smoke:setActive(false) end
  slot.emissionPaused=not particleTime.running()
  local point=slot.pos
  if not point then point={};slot.pos=point end
  point.x=pos.x;point.y=pos.y;point.z=pos.z
  if slot.light then slot.light:setLightEnabled(false) end
  slot.flickerPhase=(count%7)*1.19
  slot.nextLight=0
  if visual and burning and s.fireLightEnabled then
    local ready,problem=pcall(updateLight,slot,s,clock)
    if not ready then errorText=tostring(problem) end
  end
  slot.active=true;slot.startTime=clock;slot.untilTime=clock+s.duration
  if burning then
    local soundOk,soundErr=pcall(function()
      local sound=burningEmitter(slot)
      if sound then
        sound:setPosition(vec3(pos.x,pos.y,pos.z))
        sound:play()
        slot.burning=true
        updateBurning(slot,clock,multiseat)
      end
    end)
    if not soundOk then errorText=tostring(soundErr) end
  end
  count=count+1
  return true
end
function M.impact(pos,target)
  if not config.get().projectileImpactEnabled then return end
  M.spawn(pos,target)
end
function M.expiry(pos)
  if not config.get().projectileExpiryEnabled then return end
  M.spawn(pos)
end
function M.preview(pos,aircraftSmoke)
  return M.spawn(pos,nil,aircraftSmoke==true)
end
-- Called after aircraft parts successfully change physics ownership.
-- Transfer only spheres explicitly claimed by the detached fragment.
-- The original COL coordinates identify the source sphere across filtered lists.
function M.transferDetachedSpheres(parentId,bodies)
  for _,slot in ipairs(slots) do
    local anchor=slot.active and slot.anchor
    if anchor and anchor.kind=='gelua' and anchor.id==parentId and anchor.sphere then
      local sp=anchor.sphere
      for _,body in ipairs(bodies) do
        local owned=false
        for _,source in ipairs(body.rockstar or {}) do
          if sp[1]==-source.x and sp[2]==-source.y and
              sp[3]==source.z and sp[4]==source.radius then
            owned=true
            break
          end
        end
        if owned then
          local st=getTarget('gelua',parentId)
          local p={x=st.pos.x+st.right.x*anchor.x+st.forward.x*anchor.y+st.up.x*anchor.z,
            y=st.pos.y+st.right.y*anchor.x+st.forward.y*anchor.y+st.up.y*anchor.z,
            z=st.pos.z+st.right.z*anchor.x+st.forward.z*anchor.y+st.up.z*anchor.z}
          local nextAnchor=vehicleAnchor('fragment',body.id,p)
          if nextAnchor then slot.anchor=nextAnchor end
          break
        end
      end
    end
  end
end
-- All fire anchors resolve against the current, surviving GELua collision hull.
local function sphereWorld(st,sp)
  return {x=st.pos.x+st.right.x*sp[1]+st.forward.x*sp[2]+st.up.x*(sp[3]+sp[4]),
    y=st.pos.y+st.right.y*sp[1]+st.forward.y*sp[2]+st.up.y*(sp[3]+sp[4]),
    z=st.pos.z+st.right.z*sp[1]+st.forward.z*sp[2]+st.up.z*(sp[3]+sp[4])}
end
function M.igniteAircraftBody(id,n)
  local st,shape=getTarget('gelua',id)
  if not st or not shape or not shape.spheres then return end
  local spheres=shape.spheres
  local count=#spheres
  if count==0 then return end
  local selected={}
  for i=1,math.min(n,count) do
    local k=math.random(count-i+1)
    local index=0
    for j=1,count do
      if not selected[j] then
        index=index+1
        if index==k then selected[j]=true;M.spawn(sphereWorld(st,spheres[j]),{kind='gelua',id=id,sphere=spheres[j]});break end
      end
    end
  end
end
function M.igniteAircraftTailJunction(id,pos)
  local st,shape=getTarget('gelua',id)
  if not st or not shape or not shape.spheres or #shape.spheres==0 then return end
  local best,bestPos,bestDist=nil,nil,math.huge
  for _,sp in ipairs(shape.spheres) do
    local p=sphereWorld(st,sp)
    local dx,dy,dz=p.x-pos.x,p.y-pos.y,p.z-pos.z
    local dist=dx*dx+dy*dy+dz*dz
    if dist<bestDist then best,bestPos,bestDist=sp,p,dist end
  end
  if best then M.spawn(bestPos,{kind='gelua',id=id,sphere=best}) end
end
function M.aircraftSmoke(id,pos)
  for _,slot in ipairs(slots) do
    if slot.active and slot.smokeOnly and slot.anchor and slot.anchor.kind=='gelua' and slot.anchor.id==id then
      slot.untilTime=clock+config.get().duration
      return true
    end
  end
  return M.spawn(pos,{kind='gelua',id=id},true)
end
function M.extinguishAircraftSmoke(id)
  for _,slot in ipairs(slots) do
    if slot.active and slot.smokeOnly and slot.anchor and slot.anchor.kind=='gelua' and slot.anchor.id==id then
      stop(slot)
    end
  end
end
function M.extinguishVehicle(kind,id)
  for _,slot in ipairs(slots) do
    if slot.active and slot.anchor and slot.anchor.kind==kind and slot.anchor.id==id then
      stop(slot)
    end
  end
end
function M.stopAll()
  for _,slot in ipairs(slots) do stop(slot) end
end
function M.update(dt)
  if dt<=0 then
    for _,slot in ipairs(slots) do
      if slot.active and not slot.emissionPaused then
        slot.fire:setActive(false)
        slot.smoke:setActive(false)
        slot.emissionPaused=true
      end
    end
    for _,slot in pairs(carSlots) do
      for i,node in ipairs(slot.bonnet) do stopCarNode(slot,i,node) end
      stopCarNode(slot,0,slot.engine)
    end
    return
  end
  clock=clock+dt
  local s=config.get()
  local multiseat=settings.getValue('multiseat')
  local nearest,camera,best
  updateViews.count=nil
  local rangeSq=s.drawDistance*s.drawDistance
  for _,slot in ipairs(slots) do
    if slot.active then
      if clock>=slot.untilTime then
        stop(slot)
      else
        if slot.anchor then
          local p=anchoredPosition(slot.anchor,slot.pos)
          if p then
            if slot.burning then slot.burn:setPosition(vec3(p.x,p.y,p.z)) end
            if s.impactFollowVehicle or slot.smokeOnly or slot.anchor.kind=='fragment' or (slot.anchor.kind=='native' and slot.anchor.node~=nil) then
              if slot.visual and slot.fireOn then slot.fire:setPosRot(p.x,p.y,p.z,0,0,0,1) end
              if slot.visual and slot.smokeOn then slot.smoke:setPosRot(p.x,p.y,p.z,0,0,0,1) end
            else
              slot.anchor=nil
            end
          else
            -- The owner has been deleted, recycled, or its attachment geometry
            -- is gone. Extinguish the entire effect rather than leaving an
            -- orphaned emitter, point light, and looping sound in the world.
            -- Independent fragments remain valid until their own registry
            -- entry disappears; recycling the original vehicle alone does
            -- not invalidate a still-registered fragment.
            stop(slot)
          end
        end
        if slot.active and clock>=(slot.smokeWaterNext or 0) then
          slot.smokeWaterNext=clock+.16
          local p=slot.pos
          local anchor=slot.anchor
          local wet=anchor and anchor.kind=='fragment' and fragments.isWaterWet(anchor.id) or false
          if not wet then
            local surface=terra.waterSurfaceAt(p.x,p.y,p.z-.35)
            wet=surface~=nil and p.z<=surface+.12
            if not wet and anchor and (anchor.kind=='gelua' or anchor.kind=='ambient') then
              local st=getTarget(anchor.kind,anchor.id)
              if st then
                local level=terra.waterSurfaceAt(st.pos.x,st.pos.y,st.pos.z-.55)
                wet=level~=nil and st.pos.z<=level+.4
              end
            end
          end
          if wet then
            stop(slot)
          elseif wet~=slot.smokeWet then
            slot.smokeWet=wet
            slot.smoke:setActive(slot.visual and slot.smokeOn and not wet)
          end
        end
        if slot.active then
          if updateViews.count==nil then lod.collectCameras(updateViews) end
          local p=slot.pos
          local visual=lod.withinCameraDistance(updateViews,p.x,p.y,p.z,rangeSq)
          if visual~=slot.visual or slot.emissionPaused then
            slot.visual=visual;slot.emissionPaused=false
            if visual then
              if slot.fireOn then slot.fire:setPosRot(p.x,p.y,p.z,0,0,0,1) end
              if slot.smokeOn then slot.smoke:setPosRot(p.x,p.y,p.z,0,0,0,1) end
              slot.nextLight=0
            elseif slot.light then slot.light:setLightEnabled(false) end
            slot.fire:setActive(visual and slot.fireOn)
            slot.smoke:setActive(visual and slot.smokeOn and not slot.smokeWet)
          end
        end
        if slot.active and slot.visual and slot.fireOn and clock>=slot.nextLight then
          local ok,err=pcall(updateLight,slot,s,clock)
          if not ok then errorText=tostring(err) end
          slot.nextLight=clock+LIGHT_UPDATE_PERIOD
        end
        if slot.active and slot.burning then
          if multiseat then
            updateBurning(slot,clock,true)
          else
            if not nearest then camera=getCameraPosition();nearest=slot end
            if camera then
              local p=slot.pos
              local dx,dy,dz=p.x-camera.x,p.y-camera.y,p.z-camera.z
              local d=dx*dx+dy*dy+dz*dz
              if not best or d<best then nearest=slot;best=d end
            end
          end
        end
      end
    end
  end
  if nearest then
    for _,slot in ipairs(slots) do
      if slot.active and slot.burning then updateBurning(slot,clock,slot==nearest) end
    end
  end
  if next(carSlots) then updateCarSmoke(s) end
  if initialized and revision~=preparedRevision then
    -- Datablock changes affect new particles; shut down old emitters first.
    clearResources()
  end
end
function M.snapshot()
  local active=0
  for _,slot in ipairs(slots) do if slot.active then active=active+1 end end
  return {ready=initialized,active=active,allocated=#slots,spawned=count,error=errorText,
    texture=particleTexture}
end
function M.destroy(nativeTeardown)
  clearResources(nativeTeardown);errorText=nil;clock=0;serial=0;count=0;revision=0;preparedRevision=-1;prewarmRequested=false
end
return M
