-- Positions are already in baked DAE local coordinates, not vehicle solver axes.
-- Materials remain controlled by vehicleLighting; these are optional projected lights.
local M={}
local storage=require('envTraffic/config/storage')
local sceneFolders=require("envTraffic/presentation/sceneFolders")
local nightLighting=require("envTraffic/presentation/timeOfDay")
local headlightConfig=require("envTraffic/presentation/headlightConfig")
local transformGate=require('envTraffic/presentation/transformGate')
local profiler=require('envTraffic/diagnostics/profiler')
-- Diagnostic-only counters. No spotlight behavior is changed.
local spotTimer=(type(HighPerfTimer)=='function') and HighPerfTimer() or nil
local function spotNow() return spotTimer and spotTimer:elapsed() or os.clock() end
local spotDiag={}
local function resetSpotDiag()
  spotDiag={fleetCalls=0,manualCalls=0,slotsVisited=0,slotsHidden=0,slotsNoPose=0,
    slotsNoSignal=0,slotsDisabled=0,groupsVisited=0,groupsMissing=0,
    sidesVisited=0,desiredSides=0,transformSkipped=0,transforms=0,
    transformTotalMs=0,transformMaxMs=0,setPosRotCalls=0,setPosRotTotalMs=0,
    setPosRotMaxMs=0,activationChanges=0,poseUnchangedSlots=0,
    fleetInactiveSlots=0,lightingGateCulled=0,lightingGateWakes=0,diagOverheadNote='Timers around each actual transform and setPosRot add overhead; measured times are inclusive of instrumentation.'}
end
resetSpotDiag()
function M.resetInstrumentation() resetSpotDiag() end
function M.getInstrumentation()
  local out={}
  for k,v in pairs(spotDiag) do out[k]=v end
  return out
end
local TAG='EnvTrafficSpotlights'
local groupsOrder={'headlights','foglights','taillights','licensePlate','brakes','reverse','indicatorsFront','indicatorsRear'}
local sides={'left','right'}
local groupSettings={
  headlights={range=1.0,intensity=22000,color='1 0.93 0.80 1',inner=24,outer=53,rear=false,down=3},
  foglights={range=0.4,intensity=11000,color='1 0.93 0.80 1',inner=30,outer=65,rear=false,down=4},
  taillights={range=0.14,intensity=599,color='1 0.08 0.025 1',inner=30,outer=75,rear=true,down=0},
  licensePlate={range=0.45,intensity=90,color='1 0.94 0.83 1',inner=30,outer=75,rear=true,down=0},
  brakes={range=15.8/48,intensity=478,color='1 0.065 0.02 1',inner=30,outer=70,rear=true,down=0},
  reverse={range=0.50,intensity=289,color='1 1 0.91 1',inner=25,outer=67,rear=true,down=2},
  indicatorsFront={range=0.125,intensity=741,color='1 0.40 0.03 1',inner=30,outer=70,rear=false,down=0},
  indicatorsRear={range=0.125,intensity=1585,color='1 0.40 0.03 1',inner=30,outer=70,rear=true,down=0},
}
-- Brightness maxima are kept distinct so each light type remains easy to fine-tune.
local groupIntensityMax={
  headlights=100000,foglights=100000,taillights=5000,licensePlate=1000,brakes=10000,reverse=10000,
  indicatorsFront=5000,indicatorsRear=5000,
}
-- Absolute default lengths for types that should not respond to the base range slider.
-- Headlights (48 m) and brakes (15.8 m at 48 m base) intentionally stay base-linked.
local defaultGroupIntensities={licensePlate=48}
local defaultGroupRanges={taillights=3.2,licensePlate=0.189999998,reverse=2.8,indicatorsFront=6.3,indicatorsRear=5.1}
local types={'headlights','foglights','taillights','licensePlate','brakes','reverse','indicators'}
local defaultPlateTuning={brightness=0.00999999978,yawDegrees=0,pitchDegrees=18.6000004,offsetX=0,offsetY=0.00400000019,offsetZ=0.00700000022,coneAngle=131.899994,spacingPercent=79}
local plateTuningLimits={brightness={0,5},yawDegrees={-90,90},pitchDegrees={-90,90},
  offsetX={-0.25,0.25},offsetY={-0.25,0.25},offsetZ={-0.25,0.25},
  coneAngle={35,170},spacingPercent={0,300}}
local platePoseRevision=0
local settings={
  enabled=true,rangeMeters=48,
  groupRanges={indicatorsFront=6.3,indicatorsRear=5.1,licensePlate=0.189999998,reverse=2.8,taillights=3.2},groupIntensities={licensePlate=48}, -- nil range follows the existing base-range slider
  traffic={headlights=true,foglights=false,taillights=true,licensePlate=true,brakes=true,reverse=true,indicators=true},
  manual={headlights=true,foglights=true,taillights=true,licensePlate=true,brakes=true,reverse=true,indicators=true},
  trafficIndicatorTest='off',
  licensePlateTuning={brightness=0.00999999978,coneAngle=131.899994,offsetX=0,offsetY=0.00400000019,offsetZ=0.00700000022,pitchDegrees=18.6000004,spacingPercent=79,yawDegrees=0},
}
local LIGHT_SETTINGS='spotlight_tuning.json'
local settingsError=nil
local function saveTuning()
  local ok,err=storage.writeSetting(LIGHT_SETTINGS,{
    version=3,enabled=settings.enabled,rangeMeters=settings.rangeMeters,
    groupRanges=settings.groupRanges,groupIntensities=settings.groupIntensities,
    licensePlateTuning=settings.licensePlateTuning,
    traffic=settings.traffic,manual=settings.manual,
  })
  settingsError=err
  return ok
end
function M.getSettingsError() return settingsError end
-- Load before light allocation; stored fields are user input, so validate here.
function M.loadSettings()
  local data=storage.readSetting(LIGHT_SETTINGS)
  if not data then return false end
  if type(data.enabled)=='boolean' then settings.enabled=data.enabled end
  local function assignNumber(field,lo,hi,integer)
    local n=data[field]
    if type(n)=='number' and n==n and n~=math.huge and n~=-math.huge then
      n=math.max(lo,math.min(hi,n))
      settings[field]=integer and math.floor(n) or n
    end
  end
  assignNumber('rangeMeters',8,1000,false)
  local savedPlate=data.licensePlateTuning
  if type(savedPlate)=='table' then
    for field,bounds in pairs(plateTuningLimits) do
      local n=savedPlate[field]
      if type(n)=='number' and n==n and n~=math.huge and n~=-math.huge then
        settings.licensePlateTuning[field]=math.max(bounds[1],math.min(bounds[2],n))
      end
    end
  end
  for _,source in ipairs({'traffic','manual'}) do
    if type(data[source])=='table' then
      for _,typ in ipairs(types) do
        if type(data[source][typ])=='boolean' then settings[source][typ]=data[source][typ] end
      end
    end
  end
  for _,group in ipairs(groupsOrder) do
    local length=type(data.groupRanges)=='table' and data.groupRanges[group]
    if type(length)=='number' and length==length and length~=math.huge and length~=-math.huge then
      settings.groupRanges[group]=group=='licensePlate' and math.max(0.1,math.min(2,length))
        or math.max(1,math.min(1000,length))
    end
    local intensity=type(data.groupIntensities)=='table' and data.groupIntensities[group]
    if type(intensity)=='number' and intensity==intensity and intensity~=math.huge and intensity~=-math.huge then
      settings.groupIntensities[group]=math.floor(math.max(0,math.min(groupIntensityMax[group],intensity))+0.5)
    end
  end
  return true
end
local fleetById={}
local manualSlots={}
local counts={fleet=0,manual=0,objects=0,failed=0}
local byType={traffic={},manual={}}
local warned=false
local function safeDelete(obj) if obj then pcall(function() obj:delete() end) end end
local function setField(obj,k,v) obj:setField(k,0,tostring(v)) end
local function enableLight(obj,value)
  if obj then obj:setLightEnabled(value) end
end
local function rangeFor(group)
  if group=='licensePlate' then return settings.groupRanges.licensePlate or 0.45 end
  if group=='foglights' then
    return settings.groupRanges.foglights or 0.4*(settings.groupRanges.headlights or settings.rangeMeters)
  end
  return settings.groupRanges[group] or (settings.rangeMeters*groupSettings[group].range)
end
local function intensityFor(group)
  return settings.groupIntensities[group] or groupSettings[group].intensity
end
-- BeamNG's legacy brightness setter can overwrite the physical candela intensity.
-- For license plates, brightness is an explicit multiplier, not a second engine
-- brightness property. The actual SpotLight intensity is always the final value.
local function outputIntensityFor(group)
  local cd=intensityFor(group)
  return group=='licensePlate' and cd*settings.licensePlateTuning.brightness or cd
end
local function finiteNumber(v)
  local n=tonumber(v)
  if not n or n~=n or n==math.huge or n==-math.huge then return nil end
  return n
end
-- Update already-allocated lights in-place, without recreating them or changing their active state.
local function updateAllocatedGroup(group,field,value)
  local function updateSlotField(slot)
    local pair=slot and slot.groups[group]
    if pair then
      for _,side in ipairs(sides) do
        if pair[side] then
          local actual=value
          if group=='headlights' and field=='intensity' then
            actual=value*(pair.lightMultiplier or 1)
            pair._intensity=actual
          end
          setField(pair[side],field,actual)
        end
      end
    end
  end
  for _,slot in pairs(fleetById) do updateSlotField(slot) end
  for _,slot in pairs(manualSlots) do updateSlotField(slot) end
end
local function createLight(name,group,owner)
  if scenetree and scenetree.findObject then
    local previous=scenetree.findObject(name)
    if previous then safeDelete(previous) end
  end
  local obj=createObject('SpotLight')
  if not obj then
    if not warned then log('E',TAG,'SpotLight creation failed');warned=true end
    counts.failed=counts.failed+1
    return nil
  end
  local setting=groupSettings[group]
  setField(obj,'range',rangeFor(group))
  setField(obj,'innerAngle',setting.inner)
  setField(obj,'outerAngle',group=='licensePlate' and settings.licensePlateTuning.coneAngle or setting.outer)
  setField(obj,'intensityUnit','cd')
  setField(obj,'color',setting.color)
  setField(obj,'castShadows','0')
  setField(obj,'isEnabled','0')
  -- Keep legacy brightness neutral; writing it after intensity can silently
  -- replace the configured candela output (especially visible at low values).
  setField(obj,'brightness',1)
  setField(obj,'intensity',outputIntensityFor(group))
  obj.canSave=false
  obj:registerObject(name)
  -- Reassert physical intensity on the registered scene object as well.
  setField(obj,'intensity',outputIntensityFor(group))
  assert(owner and owner.group,'SpotLight must belong to a vehicle')
  sceneFolders.add(owner,'SpotLights',obj,group)
  enableLight(obj,false)
  counts.objects=counts.objects+1
  return obj
end
local function hideGroup(pair)
  if not pair then return end
  for _,side in ipairs(sides) do
    if pair.active[side] then
      enableLight(pair[side],false)
      pair.active[side]=false
    end
  end
end
local function hideSlot(slot)
  if not slot then return end
  for _,group in pairs(slot.groups) do hideGroup(group) end
end
local function removeSlot(slot)
  if not slot then return end
  for _,pair in pairs(slot.groups) do
    for _,side in ipairs(sides) do
      if pair[side] then
        safeDelete(pair[side])
        counts.objects=math.max(0,counts.objects-1)
      end
    end
  end
end
local function slotFor(id,owner)
  return {id=id,key=tostring(id),groups={},sceneFolder=owner,
    fleetSignals={lightsOn=false,foglights=false,braking=false,reversing=false,
      indicatorLeft=false,indicatorRight=false,bodyPublished=false,licensePlateNear=true}}
end
-- Group folders do not inherit motion; reuse the published-transform gate.
local function sameSlotPose(slot,pose,drop)
  local last=slot.lastPose
  local offset=drop or 0
  if last and slot.lastDrop==offset
      and not transformGate.changed(last,pose.pos,pose.right,pose.forward) then
    return true
  end
  slot.lastPose=transformGate.capture(last,pose.pos,pose.right,pose.forward)
  slot.lastDrop=offset
  return false
end
local function valid(p)
  return type(p)=='table' and #p==3 and tonumber(p[1]) and tonumber(p[2]) and tonumber(p[3])
end
local function emitters(def)
  local l=type(def)=='table' and def.lighting
  local e=type(l)=='table' and l.emitters
  if type(e)~='table' or e.coordinateSpace~='convertedDAE' then return nil end
  return e
end
-- Converter emitter definitions are immutable for a spawned catalog car.
local emitterPositions=setmetatable({},{__mode='k'})
local function positions(e,group)
  if not e then return nil end
  local cache=emitterPositions[e]
  if not cache then cache={};emitterPositions[e]=cache end
  local found=cache[group]
  if found~=nil then return found end
  local lamps=e[group]
  if type(lamps)~='table' then cache[group]=false;return nil end
  local out={}
  for _,lamp in ipairs(lamps) do
    if (lamp.side=='left' or lamp.side=='right') and valid(lamp.position)
      and (group~='licensePlate' or valid(lamp.direction)) then
      out[lamp.side]={tonumber(lamp.position[1]),tonumber(lamp.position[2]),tonumber(lamp.position[3])}
    end
  end
  local result=(out.left or out.right) and out or false
  cache[group]=result
  return result
end
-- Match the quaternion convention of the V076 procedural-mesh attachment.
local function quaternionAxes(r,f,u)
  local m00,m01,m02=r.x,f.x,u.x
  local m10,m11,m12=r.y,f.y,u.y
  local m20,m21,m22=r.z,f.z,u.z
  local x,y,z,w
  local tr=m00+m11+m22
  if tr>0 then
    local t=math.sqrt(tr+1)*2;w=0.25*t;x=(m21-m12)/t;y=(m02-m20)/t;z=(m10-m01)/t
  elseif m00>m11 and m00>m22 then
    local t=math.sqrt(1+m00-m11-m22)*2;w=(m21-m12)/t;x=0.25*t;y=(m01+m10)/t;z=(m02+m20)/t
  elseif m11>m22 then
    local t=math.sqrt(1+m11-m00-m22)*2;w=(m02-m20)/t;x=(m01+m10)/t;y=0.25*t;z=(m12+m21)/t
  else
    local t=math.sqrt(1+m22-m00-m11)*2;w=(m10-m01)/t;x=(m02+m20)/t;y=(m12+m21)/t;z=0.25*t
  end
  local length=math.sqrt(x*x+y*y+z*z+w*w)
  if length<1e-8 then return 0,0,0,1 end
  return -x/length,-y/length,-z/length,w/length
end
local function hingeFor(car,part)
  if not car or not part then return nil,0 end
  local hybrid=car.vehicleDef and car.vehicleDef.hybrid
  local hinges=hybrid and hybrid.closureHinges
  local rec=hinges and hinges[part]
  local angles=car._hybridContinuousClosureAngles
  local angle=angles and angles[part]
  if angle==nil then angle=car._hybridClosureAngles and car._hybridClosureAngles[part] or 0 end
  if not rec or not rec.pivot or (rec.axis~='x' and rec.axis~='z') then return nil,0 end
  return rec,(tonumber(angle) or 0)*(tonumber(rec.direction) or 1)
end
local function rotateWorld(v,axis,c,s)
  local dot=axis.x*v.x+axis.y*v.y+axis.z*v.z
  return {x=v.x*c+(axis.y*v.z-axis.z*v.y)*s+axis.x*dot*(1-c),
          y=v.y*c+(axis.z*v.x-axis.x*v.z)*s+axis.y*dot*(1-c),
          z=v.z*c+(axis.x*v.y-axis.y*v.x)*s+axis.z*dot*(1-c)}
end
local function place(obj,p,pose,drop,group,hinge,angle,aim,otherPlateAnchor,plateRecord)
  local pos,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local x,y,z=p[1],p[2],p[3]
  if group=='licensePlate' then
    local tune=settings.licensePlateTuning
    if otherPlateAnchor then
      -- Retain the converter's center and plate orientation while changing lamp separation.
      local spread=(tune.spacingPercent-100)*0.005
      x=x+(x-otherPlateAnchor[1])*spread
      y=y+(y-otherPlateAnchor[2])*spread
      z=z+(z-otherPlateAnchor[3])*spread
    end
    x=x+tune.offsetX;y=y+tune.offsetY;z=z+tune.offsetZ
  end
  local orientationRight,orientationForward,orientationUp=r,f,u
  if hinge and angle~=0 then
    local radians=math.rad(angle)
    local c,s=math.cos(radians),math.sin(radians)
    local pivot=hinge.pivot
    local a,b,pa,pb
    if hinge.axis=='x' then
      a,b,pa,pb=y,z,pivot[2],pivot[3]
      y=pa+c*(a-pa)-s*(b-pb)
      z=pb+s*(a-pa)+c*(b-pb)
    else
      a,b,pa,pb=x,y,pivot[1],pivot[2]
      x=pa+c*(a-pa)-s*(b-pb)
      y=pb+s*(a-pa)+c*(b-pb)
    end
    local axis=hinge.axis=='x' and {x=-r.x,y=-r.y,z=-r.z} or u
    orientationRight=rotateWorld(r,axis,c,s)
    orientationForward=rotateWorld(f,axis,c,s)
    orientationUp=rotateWorld(u,axis,c,s)
  end
  local off=z+(drop or 0)
  local px=pos.x-r.x*x-f.x*y+u.x*off
  local py=pos.y-r.y*x-f.y*y+u.y*off
  local pz=pos.z-r.z*x-f.z*y+u.z*off
  local rx,ry,rz,fx,fy,fz
  if aim then
    -- Directions and positions use the same baked DAE basis and hinge rotation.
    fx=-orientationRight.x*aim[1]-orientationForward.x*aim[2]+orientationUp.x*aim[3]
    fy=-orientationRight.y*aim[1]-orientationForward.y*aim[2]+orientationUp.y*aim[3]
    fz=-orientationRight.z*aim[1]-orientationForward.z*aim[2]+orientationUp.z*aim[3]
    local ux,uy,uz=orientationUp.x,orientationUp.y,orientationUp.z
    rx,ry,rz=fy*uz-fz*uy,fz*ux-fx*uz,fx*uy-fy*ux
    local length=math.sqrt(rx*rx+ry*ry+rz*rz)
    if length<1e-6 then
      ux,uy,uz=orientationForward.x,orientationForward.y,orientationForward.z
      rx,ry,rz=fy*uz-fz*uy,fz*ux-fx*uz,fx*uy-fy*ux
      length=math.sqrt(rx*rx+ry*ry+rz*rz)
    end
    rx,ry,rz=rx/length,ry/length,rz/length
    if group=='licensePlate' then
      local tune=settings.licensePlateTuning
      local yaw=math.rad(tune.yawDegrees)
      if yaw~=0 then
        local c,s=math.cos(yaw),math.sin(yaw)
        local bx,by,bz=fx,fy,fz
        fx,fy,fz=bx*c+rx*s,by*c+ry*s,bz*c+rz*s
        rx,ry,rz=rx*c-bx*s,ry*c-by*s,rz*c-bz*s
      end
      local pitch=math.rad(tune.pitchDegrees)
      if pitch~=0 then
        local c,s=math.cos(pitch),math.sin(pitch)
        local ux,uy,uz=ry*fz-rz*fy,rz*fx-rx*fz,rx*fy-ry*fx
        fx,fy,fz=fx*c-ux*s,fy*c-uy*s,fz*c-uz*s
      end
    end
  else
    local cfg=groupSettings[group]
    local dir=cfg.rear and -1 or 1
    local pitch=(cfg.down or 0)*math.pi/180
    local cp,sp=math.cos(pitch),math.sin(pitch)
    rx,ry,rz=orientationRight.x*dir,orientationRight.y*dir,orientationRight.z*dir
    fx,fy,fz=orientationForward.x*cp*dir-orientationUp.x*sp,
             orientationForward.y*cp*dir-orientationUp.y*sp,
             orientationForward.z*cp*dir-orientationUp.z*sp
  end
  local ux,uy,uz=ry*fz-rz*fy,rz*fx-rx*fz,rx*fy-ry*fx
  -- The stock lamp pose above is authoritative. Only moved plates remap it;
  -- untouched vehicles keep precisely the V1040 position and orientation.
  local t=plateRecord and plateRecord.cosmeticRigidTransform
  local source=plateRecord and plateRecord.originalFrame
  local target=plateRecord and plateRecord.attachmentFrame
  if source and target and (t or plateRecord.attachmentOverride~=plateRecord.defaultAttachment) then
    local function localVector(v)
      return {v.x*source.x.x+v.y*source.x.y+v.z*source.x.z,
        v.x*source.y.x+v.y*source.y.y+v.z*source.y.z,
        v.x*source.z.x+v.y*source.z.y+v.z*source.z.z}
    end
    local function mapped(v,asPoint)
      local localV=localVector(v)
      if t then
        local ax,ay,az=t.x,t.y,t.z
        local sx,sy,sz=localV[1],localV[2],localV[3]
        if asPoint then
          local scale=plateRecord.adjustment.scale
          sx,sy,sz=sx*scale[1],sy*scale[2],sz*scale[3]
        end
        localV={ax[1]*sx+ay[1]*sy+az[1]*sz,
          ax[2]*sx+ay[2]*sy+az[2]*sz,
          ax[3]*sx+ay[3]*sy+az[3]*sz}
        if asPoint then
          localV[1]=localV[1]+t.bias[1]
          localV[2]=localV[2]+t.bias[2]
          localV[3]=localV[3]+t.bias[3]
        end
      end
      return {x=target.x.x*localV[1]+target.y.x*localV[2]+target.z.x*localV[3],
        y=target.x.y*localV[1]+target.y.y*localV[2]+target.z.y*localV[3],
        z=target.x.z*localV[1]+target.y.z*localV[2]+target.z.z*localV[3]}
    end
    local v=mapped({x=px-source.origin.x,y=py-source.origin.y,z=pz-source.origin.z},true)
    px,py,pz=target.origin.x+v.x,target.origin.y+v.y,target.origin.z+v.z
    local right=mapped({x=rx,y=ry,z=rz},false)
    local forward=mapped({x=fx,y=fy,z=fz},false)
    local up=mapped({x=ux,y=uy,z=uz},false)
    rx,ry,rz=right.x,right.y,right.z
    fx,fy,fz=forward.x,forward.y,forward.z
    ux,uy,uz=up.x,up.y,up.z
  end
  local qx,qy,qz,qw=quaternionAxes({x=rx,y=ry,z=rz},{x=fx,y=fy,z=fz},{x=ux,y=uy,z=uz})
  local t0=profiler.isEnabled() and spotNow() or nil
  obj:setPosRot(px,py,pz,qx,qy,qz,qw)
  if t0 then
    local ms=(spotNow()-t0)*1000
    spotDiag.setPosRotCalls=spotDiag.setPosRotCalls+1
    spotDiag.setPosRotTotalMs=spotDiag.setPosRotTotalMs+ms
    if ms>spotDiag.setPosRotMaxMs then spotDiag.setPosRotMaxMs=ms end
  end
end
local function allowed(source,group)
  local typ=(group=='indicatorsFront' or group=='indicatorsRear') and 'indicators' or group
  return settings.enabled and settings[source][typ]
end
-- Allocate every available emitter at visual construction, regardless of
-- daylight, visibility, activation flags, and global spotlight settings.
local function prepareSlot(slot,def,source)
  local e=emitters(def)
  if not e then return slot end
  local style=headlightConfig.resolve(def)
  for _,group in ipairs(groupsOrder) do
    local points=positions(e,group)
    if points then
      local pair={active={left=false,right=false},points=points,directions={},attachments={},lastHingeAngles={}}
      for _,marker in ipairs(e[group] or {}) do
        if marker.side=='left' or marker.side=='right' then
          pair.attachments[marker.side]=marker.attachmentPart or marker.closure
          if group=='licensePlate' and valid(marker.direction) then
            pair.directions[marker.side]=marker.direction
          end
        end
      end
      slot.groups[group]=pair
      for _,side in ipairs(sides) do
        if points[side] then
          local name='envTraffic_spotlight_'..source..'_'..slot.key..'_'..group..'_'..side
          pair[side]=createLight(name,group,slot.sceneFolder)
          if (group=='indicatorsFront' or group=='indicatorsRear') and pair[side] then
            local colors=def.lighting.indicatorSpotlightColors
            local rgb=colors and colors[group] and colors[group][side]
            if rgb then
              setField(pair[side],'color',string.format('%.4f %.4f %.4f 1',rgb[1],rgb[2],rgb[3]))
            end
          end
          if (group=='headlights' or group=='foglights') and pair[side] then
            local color=(style and style.spotlightColor) or groupSettings.headlights.color
            local multiplier=group=='headlights' and ((style and style.lowBeamMultiplier) or 1) or 1
            setField(pair[side],'color',color)
            setField(pair[side],'intensity',intensityFor(group)*multiplier)
            pair._color=color
            pair._intensity=intensityFor(group)*multiplier
            pair.lightMultiplier=multiplier
          end
        end
      end
    end
  end
  return slot
end
function M.prepareFleetCar(car)
  if not car or not car.id or not car.sceneFolder then return false end
  if fleetById[car.id] then return true end
  local slot=slotFor(car.id,car.sceneFolder)
  slot.closureCar=car
  fleetById[car.id]=prepareSlot(slot,car.vehicleDef,'traffic')
  return true
end
function M.prepareManual(def,owner,closureCar,entityId)
  if not owner then return false end
  local id=tonumber(entityId) or 0
  if manualSlots[id] then M.clearManual(id) end
  local slot=slotFor('manual_'..id,owner)
  slot.closureCar=closureCar
  manualSlots[id]=prepareSlot(slot,def,'manual')
  return true
end
-- Position a preallocated light before its first enabled frame.
local function runGroup(slot,source,group,wantL,wantR,pose,drop,poseChanged,bodyPublished)
  local pair=slot.groups[group]
  if not pair then
    if profiler.isEnabled() then spotDiag.groupsMissing=spotDiag.groupsMissing+1 end
    return 0
  end
  local measure=profiler.isEnabled()
  if measure then spotDiag.groupsVisited=spotDiag.groupsVisited+1 end
  local allowedGroup=allowed(source,group)
  local plateRecord=group=='licensePlate' and slot.closureCar and
    slot.closureCar._nativePlateBySide and slot.closureCar._nativePlateBySide.rear or nil
  local boundRevision=plateRecord and plateRecord.plateRigidRevision or 0
  local platePoseChanged=group=='licensePlate' and
    (pair.platePoseRevision~=platePoseRevision or pair.boundRevision~=boundRevision)
  local active=0
  for _,side in ipairs(sides) do
    local part=pair.attachments[side]
    local hinge,angle=hingeFor(slot.closureCar,part)
    local damaged=part and slot.closureCar and slot.closureCar._hybridDamage
      and slot.closureCar._hybridDamage[part]==true
    local desired=allowedGroup and pair[side] and not damaged
      and ((side=='left' and wantL) or (side=='right' and wantR)) or false
    if measure then
      spotDiag.sidesVisited=spotDiag.sidesVisited+1
      if desired then spotDiag.desiredSides=spotDiag.desiredSides+1 end
    end
    local needsTransform=desired and (not pair.active[side] or poseChanged
      or pair.lastHingeAngles[side]~=angle or platePoseChanged)
    if needsTransform then
      local t0=measure and spotNow() or nil
      place(pair[side],pair.points[side],pose,drop,group,hinge,angle,pair.directions[side],
        group=='licensePlate' and pair.points[side=='left' and 'right' or 'left'] or nil,plateRecord)
      if t0 then
        local ms=(spotNow()-t0)*1000
        spotDiag.transforms=spotDiag.transforms+1
        spotDiag.transformTotalMs=spotDiag.transformTotalMs+ms
        if ms>spotDiag.transformMaxMs then spotDiag.transformMaxMs=ms end
      end
      pair.lastHingeAngles[side]=angle
    end
    if measure and desired and not needsTransform then
      spotDiag.transformSkipped=spotDiag.transformSkipped+1
    end
    if measure and desired~=pair.active[side] then spotDiag.activationChanges=spotDiag.activationChanges+1 end
    if desired~=pair.active[side] then
      enableLight(pair[side],desired)
      pair.active[side]=desired
    end
    if desired then active=active+1 end
  end
  if platePoseChanged then
    pair.platePoseRevision=platePoseRevision
    pair.boundRevision=boundRevision
  end
  return active
end
local function updateSlot(slot,source,def,pose,drop,flags)
  if not slot then return 0 end
  if profiler.isEnabled() then
    spotDiag.slotsVisited=spotDiag.slotsVisited+1
    if not pose then spotDiag.slotsNoPose=spotDiag.slotsNoPose+1 end
    if not settings.enabled then spotDiag.slotsDisabled=spotDiag.slotsDisabled+1 end
    if not (flags.lightsOn or flags.braking or flags.reversing or flags.indicatorLeft or flags.indicatorRight or flags.foglights) then
      spotDiag.slotsNoSignal=spotDiag.slotsNoSignal+1
    end
  end
  if not pose or not settings.enabled or not (flags.lightsOn or flags.braking
      or flags.reversing or flags.indicatorLeft or flags.indicatorRight or flags.foglights) then
    if profiler.isEnabled() then spotDiag.slotsHidden=spotDiag.slotsHidden+1 end
    hideSlot(slot)
    return 0
  end
  -- Fleet lights follow actual body/native transform publications. Blink and
  -- on/off states are still evaluated independently every presentation update.
  -- Manual lights keep their original pose comparison behavior.
  local poseChanged=source=='traffic' and flags.bodyPublished==true
    or (source~='traffic' and not sameSlotPose(slot,pose,drop))
  if profiler.isEnabled() and not poseChanged then spotDiag.poseUnchangedSlots=spotDiag.poseUnchangedSlots+1 end
  local lit=0
  local headlightsDisabled=type(def)=='table' and type(def.headlights)=='table'
    and def.headlights.enabled==false
  for _,group in ipairs(groupsOrder) do
    local l,r=false,false
    if group=='headlights' or group=='taillights' then
      l=flags.lightsOn and (group~='headlights' or not headlightsDisabled);r=l
    elseif group=='licensePlate' then
      -- The same camera-relative 100 ft signal radius used by the fleet's
      -- brake/reverse/indicator projections, without another distance query.
      -- Manual GELua vehicles are not range-culled by this traffic-only flag.
      l=flags.lightsOn and flags.licensePlateNear~=false and not headlightsDisabled;r=l
    elseif group=='foglights' then
      l=flags.foglights;r=l
    elseif group=='brakes' then
      l=flags.braking;r=l
    elseif group=='reverse' then
      l=flags.reversing;r=l
    elseif group=='indicatorsFront' or group=='indicatorsRear' then
      l=flags.indicatorLeft;r=flags.indicatorRight
    end
    local n=runGroup(slot,source,group,l,r,pose,drop,poseChanged,flags.bodyPublished)
    lit=lit+n
    if n>0 then byType[source][group]=(byType[source][group] or 0)+n end
  end
  return lit
end
function M.beginManualFrame()
  table.clear(byType.manual)
end
function M.updateManual(def,pose,headlights,drop,signals,owner,entityId)
  if profiler.isEnabled() then spotDiag.manualCalls=spotDiag.manualCalls+1 end
  local id=tonumber(entityId) or 0
  local slot=manualSlots[id]
  if not slot then return end
  signals=signals or {}
  slot.lastLit=updateSlot(slot,'manual',def,pose,drop,{
    lightsOn=nightLighting.night and headlights==true,
    foglights=signals.foglights==true,
    braking=nightLighting.night and signals.braking==true,
    reversing=nightLighting.night and signals.reversing==true,
    indicatorLeft=nightLighting.night and signals.indicatorLeft==true,
    indicatorRight=nightLighting.night and signals.indicatorRight==true,
  })
  counts.manual=0
  for _,row in pairs(manualSlots) do counts.manual=counts.manual+(row.lastLit or 0) end
end
function M.clearManual(entityId)
  local id=tonumber(entityId) or 0
  local slot=manualSlots[id]
  if slot then removeSlot(slot);manualSlots[id]=nil end
  counts.manual=0
  for _,row in pairs(manualSlots) do counts.manual=counts.manual+(row.lastLit or 0) end
end
function M.updateFleet(cars,reference,isNight,visualsEnabled,clock)
  if profiler.isEnabled() then spotDiag.fleetCalls=spotDiag.fleetCalls+1 end
  counts.fleet=0;table.clear(byType.traffic)
  if not visualsEnabled then
    for _,slot in pairs(fleetById) do hideSlot(slot) end
    return
  end
  local blink=(clock%1)<0.5
  local test=settings.trafficIndicatorTest
  for _,car in ipairs(cars) do
    local slot=fleetById[car.id]
    if slot then
      -- Configurable camera radius OR frustum admission covers every VLua
      -- spotlight group, including manually controlled fleet cars. Never update poses
      -- for unadmitted cars; hide their lights only on the first culled frame.
      local excluded=car._lightingEligible~=true or (car.parkedStatus and (car.dormant or not car.manualControlled))
      if excluded then
        if not slot._lightingCulled then
          hideSlot(slot)
          slot._lightingCulled=true
        end
        if profiler.isEnabled() then spotDiag.lightingGateCulled=spotDiag.lightingGateCulled+1 end
      else
        if slot._lightingCulled then
          slot._lightingCulled=false
          if profiler.isEnabled() then spotDiag.lightingGateWakes=spotDiag.lightingGateWakes+1 end
        end
      local pose=car.renderPose
      local controls=car.controls
      local signalsNear=car.manualControlled or car._presentationSignalNear~=false
      local braking=signalsNear and (car._brakeLightSignal==true
        or (car._brakeLightSignal==nil and (controls.brake>0.10
          or controls.handbrake==true or (car.ai and car.ai.braking==true)))) or false
      local reversing=signalsNear and (car.ai and car.ai.reversing==true or false) or false
      local active=car._bodyVisible and not car._ambientEmergencyPending
      if profiler.isEnabled() and not active then spotDiag.fleetInactiveSlots=spotDiag.fleetInactiveSlots+1 end
      local lightOn=active and not car.disabled and (car._driverHeadlights==nil and isNight==true or car._driverHeadlights)
      local signals=slot.fleetSignals
      signals.lightsOn=lightOn
      signals.braking=lightOn and braking
      signals.reversing=lightOn and reversing
      signals.indicatorLeft=signalsNear and active and not car.disabled and ((car._indicatorLeft==true and car._indicatorOn==true) or (blink and (test=='left' or test=='hazards')))
      signals.indicatorRight=signalsNear and active and not car.disabled and ((car._indicatorRight==true and car._indicatorOn==true) or (blink and (test=='right' or test=='hazards')))
      signals.bodyPublished=car._spotlightBodyPublished==true
      signals.licensePlateNear=signalsNear
      counts.fleet=counts.fleet+updateSlot(slot,'traffic',car.vehicleDef,pose,car.bodyVisualZOffset,signals)
      end -- admitted lighting slot
    end
  end
end
function M.releaseFleetCar(id)
  local slot=fleetById[id]
  if not slot then return false end
  removeSlot(slot)
  fleetById[id]=nil
  return true
end

function M.clearFleet()
  for id,slot in pairs(fleetById) do removeSlot(slot);fleetById[id]=nil end
  counts.fleet=0;table.clear(byType.traffic)
end
function M.setEnabled(v)
  settings.enabled=v==true
  if not settings.enabled then
    for _,slot in pairs(fleetById) do hideSlot(slot) end
    for _,slot in pairs(manualSlots) do hideSlot(slot) end
    counts.fleet=0;counts.manual=0;table.clear(byType.traffic);table.clear(byType.manual)
  end
  saveTuning()
  return settings.enabled
end
function M.setTypeEnabled(source,typ,v)
  if (source~='traffic' and source~='manual') or settings[source][typ]==nil then return false end
  settings[source][typ]=v==true
  if not settings[source][typ] then
    local function hideMatching(slot)
      if not slot then return end
      if typ=='indicators' then
        hideGroup(slot.groups.indicatorsFront)
        hideGroup(slot.groups.indicatorsRear)
      else
        hideGroup(slot.groups[typ])
      end
    end
    if source=='manual' then for _,slot in pairs(manualSlots) do hideMatching(slot) end
    else for _,slot in pairs(fleetById) do hideMatching(slot) end end
  end
  saveTuning()
  return settings[source][typ]
end
function M.setRangeMeters(v)
  local n=finiteNumber(v)
  if not n then return settings.rangeMeters end
  settings.rangeMeters=math.max(8,math.min(1000,n))
  -- Per-type custom lengths deliberately stay fixed when the base range changes.
  for _,group in ipairs(groupsOrder) do
    if not settings.groupRanges[group] then
      updateAllocatedGroup(group,'range',rangeFor(group))
    end
  end
  saveTuning()
  return settings.rangeMeters
end
-- Per-type length overrides are absolute metres, not multipliers, and apply to
-- both ambient traffic and manually spawned cars.  The existing base slider
-- still controls categories that haven't been individually overridden.
function M.setGroupRangeMeters(group,v)
  if not groupSettings[group] then return nil end
  local n=finiteNumber(v)
  if not n then return rangeFor(group) end
  local length=group=='licensePlate' and math.max(0.1,math.min(2,n))
    or math.max(1,math.min(1000,n))
  settings.groupRanges[group]=length
  updateAllocatedGroup(group,'range',length)
  if group=='headlights' and not settings.groupRanges.foglights then
    updateAllocatedGroup('foglights','range',rangeFor('foglights'))
  end
  saveTuning()
  return length
end
function M.setGroupIntensity(group,v)
  if not groupSettings[group] then return nil end
  local n=finiteNumber(v)
  if not n then return intensityFor(group) end
  local intensity=math.floor(math.max(0,math.min(groupIntensityMax[group],n))+0.5)
  settings.groupIntensities[group]=intensity
  updateAllocatedGroup(group,'intensity',outputIntensityFor(group))
  saveTuning()
  return intensity
end
function M.resetGroupSettings(group)
  if not groupSettings[group] then return false end
  -- Reset to the configured preset: some types use absolute defaults, others follow base range.
  settings.groupRanges[group]=defaultGroupRanges[group]
  settings.groupIntensities[group]=defaultGroupIntensities[group]
  updateAllocatedGroup(group,'range',rangeFor(group))
  updateAllocatedGroup(group,'intensity',outputIntensityFor(group))
  if group=='headlights' and not settings.groupRanges.foglights then
    updateAllocatedGroup('foglights','range',rangeFor('foglights'))
  end
  saveTuning()
  return true
end
-- Offsets and angles adjust the converter-generated anchors without changing vehicle metadata.
-- A revision is applied to both lamps on the next eligible update, even if the body pose is unchanged.
function M.setLicensePlateTuning(field,v)
  local bounds=plateTuningLimits[field]
  if not bounds then return nil end
  local n=finiteNumber(v)
  if not n then return settings.licensePlateTuning[field] end
  n=math.max(bounds[1],math.min(bounds[2],n))
  if settings.licensePlateTuning[field]==n then return n end
  settings.licensePlateTuning[field]=n
  if field=='brightness' then updateAllocatedGroup('licensePlate','intensity',outputIntensityFor('licensePlate'))
  elseif field=='coneAngle' then updateAllocatedGroup('licensePlate','outerAngle',n)
  else platePoseRevision=platePoseRevision+1 end
  saveTuning()
  return n
end
function M.resetLicensePlateTuning()
  for field,value in pairs(defaultPlateTuning) do settings.licensePlateTuning[field]=value end
  settings.groupRanges.licensePlate=defaultGroupRanges.licensePlate
  settings.groupIntensities.licensePlate=defaultGroupIntensities.licensePlate
  updateAllocatedGroup('licensePlate','outerAngle',settings.licensePlateTuning.coneAngle)
  updateAllocatedGroup('licensePlate','range',rangeFor('licensePlate'))
  updateAllocatedGroup('licensePlate','intensity',outputIntensityFor('licensePlate'))
  platePoseRevision=platePoseRevision+1
  saveTuning()
  return true
end
function M.setTrafficIndicatorTest(v)
  if v=='off' or v=='left' or v=='right' or v=='hazards' then settings.trafficIndicatorTest=v end
  return settings.trafficIndicatorTest
end
function M.getSnapshot()
  local traffic,manual,groupControls={},{},{}
  local trafficCounts,manualCounts={},{}
  for group,n in pairs(byType.traffic) do trafficCounts[group]=n end
  for group,n in pairs(byType.manual) do manualCounts[group]=n end
  for _,typ in ipairs(types) do traffic[typ]=settings.traffic[typ];manual[typ]=settings.manual[typ] end
  for _,group in ipairs(groupsOrder) do
    groupControls[group]={rangeMeters=rangeFor(group),intensityCd=intensityFor(group),
      effectiveIntensityCd=outputIntensityFor(group),
      intensityMax=groupIntensityMax[group],customRange=settings.groupRanges[group]~=nil,
      customIntensity=settings.groupIntensities[group]~=nil}
  end
  return {enabled=settings.enabled,fleetActive=counts.fleet,manualActive=counts.manual,
    traffic=traffic,manual=manual,byType={traffic=trafficCounts,manual=manualCounts},
    groupControls=groupControls,
    licensePlateTuning=settings.licensePlateTuning,
    objects=counts.objects,failed=counts.failed,rangeMeters=settings.rangeMeters,
    trafficIndicatorTest=settings.trafficIndicatorTest,settingsError=settingsError}
end

function M._installStartupTiming(C)
  C.wrap(M,'prepareFleetCar','presentation.spotlights.prepareFleetCar',false)
  C.bind('presentation.spotlights.createLight',createLight,function(f) createLight=f end,false)
  C.bind('presentation.spotlights.prepareSlot',prepareSlot,function(f) prepareSlot=f end,false)
end
return M
