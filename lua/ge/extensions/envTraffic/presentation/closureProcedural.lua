-- GELua body panels and their attached lamps share the same moving PM basis.
-- The native actor retains unattached lamps, extras and the distant shell.
local M={}
local native=require('envTraffic/presentation/hybridNative')
local bumperBounce=require('envTraffic/physics/bumperBounce')
local sin,cos,rad=math.sin,math.cos,math.pi/180
local bodyNames={door_lf="Front Left Door",door_rf="Front Right Door",door_lr="Rear Left Door",door_rr="Rear Right Door",bonnet="Hood",boot="Trunk",bump_front="Front Bumper",bump_rear="Rear Bumper"}

function M.new()
  return {mode='procedural',parts={},detached={},bouncing={},created=0,triangles=0,active=0,writes=0,
    lampCreated=0,lampActive=0,lampWrites=0,error=nil,
    warmup={status='unprepared',preparationMs=0,frames=0,presentationMs=0,parts={}},exhaust=nil}
end

local function hide(part)
  if part and part.visible then part.visible:setHidden(true);part.visible=nil end
end

local function hideAssembly(part)
  hide(part)
  for _,lamp in ipairs(part.lamps or {}) do hide(lamp) end
end

function M.reset(c,car)
  for _,part in pairs(c.parts) do hideAssembly(part) end
  if c.exhaust then hide(c.exhaust) end
  for _,part in pairs(c.detached or {}) do hideAssembly(part) end
  if car then
    native.clearExternalClosures(car)
    for id,part in pairs(c.parts) do
      if part.fixed then native.setPanelExternal(car,id,false) end
    end
  end
  for _,part in pairs(c.parts) do part.external=false;part.attachmentFrame=nil end
  c.active=0
  c.lampActive=0
end

function M.clear(c,car)
  M.reset(c,car)
  -- The manual vehicle's allVisuals list owns these scene objects.
  if car and c.exhaust then native.setStockExhaustPM(car,false) end
  c.parts={};c.detached={};c.exhaust=nil;c.bodyChoiceCache=nil;bumperBounce.clear(c);c.preparedBounce=nil
  c.created=0;c.triangles=0;c.writes=0
  c.lampCreated=0;c.lampWrites=0
  c.error=nil
  c.warmup={status='unprepared',preparationMs=0,frames=0,presentationMs=0,parts={}}
end

function M.setMode(c,mode)
  if mode~='static' and mode~='procedural' then return false,'Invalid closure renderer' end
  c.mode=mode
  return true
end

local function hingeMap(car)
  local h=car and car.vehicleDef and car.vehicleDef.hybrid or {}
  return h.closureHinges or h.doorHinges or {},h
end

local function orderedKeys(t)
  local out={}
  for key in pairs(t or {}) do out[#out+1]=key end
  table.sort(out)
  return out
end

-- Compiled reference poses already have the exact hinge-local basis.
function M.prepare(c,car,released,ops,force)
  if c.mode~='procedural' and not force then return true end
  if not car or not car.nativeComponents then return false,'No native actor' end
  local hinges,h=hingeMap(car)
  local prefix=ops.prefix or 'envTraffic_manual_swing_'
  c.error=nil
  for id in pairs(released) do
    if not c.parts[id] and not c.detached[id] then
      local panel=ops.data.damagePanels[id]
      if not panel then return false,'Missing compiled panel: '..id end
      local rec=hinges[id]
      local pivot=panel.pivot
      local part={id=id,pivot={x=pivot[1],y=pivot[2],z=pivot[3]},
        axis=rec and rec.axis or 'z',direction=rec and (tonumber(rec.direction) or 1)<0 and -1 or 1,
        fixed=panel.fixed,objs={},visible=nil,last={},lamps={},external=false,
        adjustment={position={0,0,0},rotation={0,0,0},scale={1,1,1},hidden=false,
          customPaint=false,paintJobEnabled=true}}
      for _,which in ipairs({'ok','dam'}) do
        local sections,triangles=ops.sections(panel[which],id)
        if #sections==0 then return false,'Empty compiled panel: '..id..' '..which end
        part.objs[which]=ops.create(prefix..id..'_'..which,sections,'Damage','Hinged '..id)
        c.created=c.created+1;c.triangles=c.triangles+triangles
      end
      for i,spec in ipairs(panel.lamps) do
        local lamp={rec=h.lamps[spec.lampIndex],variant=spec.variant,objs={},visible=nil,last={}}
        for _,state in ipairs(orderedKeys(spec.states)) do
          local sections,triangles=ops.sections(spec.states[state],id)
          if #sections==0 then return false,'Empty compiled lamp: '..id..' '..state end
          lamp.objs[state]=ops.create(prefix..id..'_lamp_'..i..'_'..state,sections,'Damage','Hinged '..id..' lights')
          c.created=c.created+1;c.lampCreated=c.lampCreated+1;c.triangles=c.triangles+triangles
        end
        part.lamps[#part.lamps+1]=lamp
      end
      c.parts[id]=part;c.bodyChoiceCache=nil
    end
  end
  return true
end

-- Rebuilt PMs start hidden. Preserve moving-panel ownership and hinge motion,
-- but force the first render on each replacement to publish its pose and reveal
-- it rather than trusting the visibility cache from the deleted PM.
function M.rebindMeshes(c,replacements)
  local function rebind(slot,scale)
    for id,obj in pairs(slot.objs) do
      local new=replacements[obj]
      if new then
        slot.objs[id]=new
        new:setScale(scale)
      end
    end
    slot.visible=nil
    slot.last={}
  end
  local function assembly(part)
    local s=part.adjustment.scale
    local scale=vec3(s[1],s[2],s[3])
    rebind(part,scale)
    for _,lamp in ipairs(part.lamps or {}) do rebind(lamp,scale) end
  end
  for _,part in pairs(c.parts) do assembly(part) end
  if c.exhaust then assembly(c.exhaust) end
end

function M.rebindCollisionMeshes(c,replacements)
  local rebind=require('envTraffic/presentation/pmMaterialFirst').rebindFields
  local function slot(s)
    rebind(s,replacements)
    rebind(s.objs,replacements)
    rebind(s.last,replacements)
  end
  local function part(p)
    slot(p)
    for _,lamp in ipairs(p.lamps or {}) do slot(lamp) end
  end
  for _,p in pairs(c.parts) do part(p) end
  for _,p in pairs(c.detached) do part(p) end
  if c.parked then for _,p in pairs(c.parked.parts) do part(p) end end
  if c.exhaust then part(c.exhaust) end
end

-- Spawn-time preparation is distinct from the optional renderer selection.
-- Every eligible closure is prepared once, including attached light states.
function M.prepareAll(c,car,ops,buildStockExhaustPM)
  local hinges=hingeMap(car)
  local all={}
  for id,panel in pairs(ops.data.damagePanels) do
    local rec=hinges[id]
    all[id]={angle=0,omega=0,limit=rec and math.max(0,tonumber(rec.maxAngle) or 75)*rad or 0}
    if panel.fixed then all[id].minAngle=0 end
  end
  local start=os.clock()
  local ok,err=M.prepare(c,car,all,ops,true)
  local elapsed=(os.clock()-start)*1000
  if not ok then return false,err end
  if buildStockExhaustPM and not c.exhaust and ops.data.stockExhaust then
      local sections=ops.sections(ops.data.stockExhaust,'exhaust')
      if #sections>0 then
        local obj=ops.create('envTraffic_manual_stock_exhaust',sections,'Body','Stock Exhaust')
        c.exhaust={id='exhaust',objs={ok=obj},pivot={x=0,y=0,z=0},direction=1,axis='z',
          adjustment={position={0,0,0},rotation={0,0,0},scale={1,1,1},hidden=false,
            customPaint=false,paintJobEnabled=true},visible=nil,last={}}
        c.created=c.created+1
        c.bodyChoiceCache=nil
        native.setStockExhaustPM(car,true)
      end
  end
  bumperBounce.prepare(c)
  c.warmup={status=next(all) and 'pending' or 'ready',phase='intact',preparationMs=elapsed,
    frames=0,phaseFrame=0,presentationMs=0,parts=all}
  return true,c.created
end

local function positionPart(part,pose,bodyPos,angle,tilt,physics)
  local frame=physics and part.grabPhysicsScratch or (not physics and part.transformScratch)
  if not frame then
    frame={origin={},x={},y={},z={}}
    if physics then part.grabPhysicsScratch=frame else part.transformScratch=frame end
  end
  local p,x,y,z=frame.origin,frame.x,frame.y,frame.z
  local r,f,u=pose.right,pose.forward,pose.up
  local ax,ay,az=-r.x,-r.y,-r.z
  local bx,by,bz=-f.x,-f.y,-f.z
  local cx,cy,cz=u.x,u.y,u.z
  local pivot=part.pivot
  local px=bodyPos.x+ax*pivot.x+bx*pivot.y+cx*pivot.z
  local py=bodyPos.y+ay*pivot.x+by*pivot.y+cy*pivot.z
  local pz=bodyPos.z+az*pivot.x+bz*pivot.y+cz*pivot.z
  local a=part.direction*angle*rad
  local cs,ss=cos(a),sin(a)
  if part.axis=='z' then
    ax,ay,az,bx,by,bz=ax*cs+bx*ss,ay*cs+by*ss,az*cs+bz*ss,
      bx*cs-ax*ss,by*cs-ay*ss,bz*cs-az*ss
  else
    bx,by,bz,cx,cy,cz=bx*cs+cx*ss,by*cs+cy*ss,bz*cs+cz*ss,
      cx*cs-bx*ss,cy*cs-by*ss,cz*cs-bz*ss
  end
  if tilt and math.abs(tilt)>0.0000001 then
    local ct,st=cos(tilt),sin(tilt)
    ax,ay,az,cx,cy,cz=ax*ct+cx*st,ay*ct+cy*st,az*ct+cz*st,
      cx*ct-ax*st,cy*ct-ay*st,cz*ct-az*st
  end
  local adjustment=part.adjustment
  if adjustment then
    local pos=adjustment.position
    px=px+ax*pos[1]+bx*pos[2]+cx*pos[3]
    py=py+ay*pos[1]+by*pos[2]+cy*pos[3]
    pz=pz+az*pos[1]+bz*pos[2]+cz*pos[3]
    local rot=adjustment.rotation
    local cr,sr=cos(rot[1]*rad),sin(rot[1]*rad)
    local cp,sp=cos(rot[2]*rad),sin(rot[2]*rad)
    local ch,sh=cos(rot[3]*rad),sin(rot[3]*rad)
    local m11,m21,m31=ch*cp,sh*cp,-sp
    local m12,m22,m32=ch*sp*sr-sh*cr,sh*sp*sr+ch*cr,cp*sr
    local m13,m23,m33=ch*sp*cr+sh*sr,sh*sp*cr-ch*sr,cp*cr
    ax,ay,az,bx,by,bz,cx,cy,cz=
      ax*m11+bx*m21+cx*m31,ay*m11+by*m21+cy*m31,az*m11+bz*m21+cz*m31,
      ax*m12+bx*m22+cx*m32,ay*m12+by*m22+cy*m32,az*m12+bz*m22+cz*m32,
      ax*m13+bx*m23+cx*m33,ay*m13+by*m23+cy*m33,az*m13+bz*m23+cz*m33
  end
  p.x,p.y,p.z=px,py,pz
  x.x,x.y,x.z=ax,ay,az
  y.x,y.y,y.z=bx,by,bz
  z.x,z.y,z.z=cx,cy,cz
  return p,x,y,z
end

function M.grabFrame(part,car,name,pose,offset,physicsAngle)
  if part.adjustment.hidden or (car._hybridUpgradeReplacements and car._hybridUpgradeReplacements[name]) then return end
  if physicsAngle==nil and part.visible and part.attachmentFrame then
    local f=part.attachmentFrame
    return f.origin,f.x,f.y,f.z
  end
  local u=pose.up
  local p=pose.pos
  local angle=physicsAngle or (car._hybridContinuousClosureAngles or {})[name] or (car._hybridClosureAngles or {})[name] or 0
  return positionPart(part,pose,{x=p.x+u.x*offset,y=p.y+u.y*offset,z=p.z+u.z*offset},angle,nil,physicsAngle~=nil)
end

-- GELua's chassis is submitted every render frame using the final filtered
-- pose. Attached PMs must follow that exact pose, including the last tiny
-- settling corrections. Skip only an *identical* transform, never a 2/6 mm
-- threshold that would leave a parked panel behind the continuously updated body.
-- This is GELua-only; VLua traffic retains its independent transform gate.
local function publish(c,slot,obj,w,r,f,u,writer,lamp)
  local previous=slot.last[obj]
  local newlyVisible=slot.visible~=obj
  if newlyVisible or not previous
      or previous[1]~=w.x or previous[2]~=w.y or previous[3]~=w.z
      or previous[4]~=r.x or previous[5]~=r.y or previous[6]~=r.z
      or previous[7]~=f.x or previous[8]~=f.y or previous[9]~=f.z then
    writer(obj,w,r,f,u)
    previous=previous or {}
    previous[1],previous[2],previous[3]=w.x,w.y,w.z
    previous[4],previous[5],previous[6]=r.x,r.y,r.z
    previous[7],previous[8],previous[9]=f.x,f.y,f.z
    slot.last[obj]=previous
    c.writes=c.writes+1
    if lamp then c.lampWrites=c.lampWrites+1 end
  end
  if newlyVisible then
    hide(slot)
    obj:setHidden(false)
    slot.visible=obj
  end
end

function M.present(c,car,released,pose,bodyPos,remaining,writer,canWarmup)
  if not car or not car.nativeComponents or (not next(c.parts) and not c.exhaust) then return end
  local warm=c.warmup
  local warming=warm and canWarmup and not next(released or {}) and
    not car._hybridDistanceShell and not car._hybridParked and
    (warm.status=='pending' or warm.status=='showing')
  if warm and warm.status=='showing' and not warming then
    M.reset(c,car)
    warm.status='pending';warm.frames=0;warm.phaseFrame=0;warm.phase='intact'
  end
  if warming and warm.phaseFrame>=4 and warm.phase=='intact' then
    warm.phase='damaged'
    warm.phaseFrame=0
  end
  if warming and warm.phaseFrame>=4 and warm.phase=='damaged' then
    M.reset(c,car)
    warm.status='ready'
    warming=false
  end
  local source=warming and warm.parts or released
  local active,lamps=0,0
  local allow=(c.mode=='procedural' or warming) and not car._hybridDistanceShell and not car._hybridParked and not car._offscreenFrozen
  -- PM owns every prepared near-field panel, even at rest. Keep native only
  -- for the far shell, diagnostic parking, or missing PM geometry. No DAE cache.
  local steady=allow and not warming and c.mode=='procedural'
  local presentationStart=warming and os.clock() or nil
  for id,p in pairs(c.parts) do
    local moving=allow and ((source and source[id]) or (not warming and (c.bouncing or {})[id]))
    local external=steady or (moving~=nil and moving~=false) or p.adjustment.hidden
    if p.external~=external then
      if p.fixed then native.setPanelExternal(car,id,external)
      else native.setClosureExternal(car,id,external) end
      p.external=external
    end
    if external then
      local variant=warming and (warm.phase=='damaged' and 'dam' or 'ok')
        or ((car._hybridDamage or {})[id] and 'dam' or 'ok')
      local obj=p.objs[variant]
      local angle=0
      if moving then
        local a=moving
        local raw=a.angle+a.omega*math.max(0,math.min(remaining or 0,1/30))
        angle=(a.bounceAxis==0 and raw or math.max(a.minAngle or 0,math.min(a.limit,raw)))*180/math.pi
      end
      car._hybridContinuousClosureAngles=car._hybridContinuousClosureAngles or {}
      car._hybridContinuousClosureAngles[id]=angle
      local w,r,f,u=positionPart(p,pose,bodyPos,angle,moving and moving.bounceAxis==0 and moving.tilt or nil)
      p.attachmentFrame=p.transformScratch
      if p.adjustment.hidden or (car._hybridUpgradeReplacements and car._hybridUpgradeReplacements[id]) then
        hide(p)
      else
        publish(c,p,obj,w,r,f,u,writer,false)
      end
      for _,lamp in ipairs(p.lamps) do
        local wanted=(car._hybridLampState or {})[lamp.rec] or 'off'
        if warming then
          local states=orderedKeys(lamp.objs)
          wanted=states[(warm.phaseFrame%#states)+1]
        end
        if not lamp.objs[wanted] then wanted='off' end
        local target=not p.adjustment.hidden and not (car._hybridUpgradeReplacements and car._hybridUpgradeReplacements[id])
          and lamp.variant==variant and lamp.objs[wanted]
        if target then
          publish(c,lamp,target,w,r,f,u,writer,true)
          lamps=lamps+1
        else
          hide(lamp)
        end
      end
      active=active+1
    else
      p.attachmentFrame=nil
      hideAssembly(p)
    end
  end
  local exhaust=c.exhaust
  if exhaust then
    local use=steady and not car._hybridStockExhaustReplaced and not exhaust.adjustment.hidden
    local suppressNative=steady or exhaust.adjustment.hidden
    if car._hybridStockExhaustPM~=suppressNative then
      native.setStockExhaustPM(car,suppressNative)
    end
    if use then
      local w,r,f,u=positionPart(exhaust,pose,bodyPos,0,nil)
      exhaust.attachmentFrame=exhaust.transformScratch
      publish(c,exhaust,exhaust.objs.ok,w,r,f,u,writer,false)
    else hide(exhaust) end
  end
  c.active=active;c.lampActive=lamps
  if warming then
    warm.status='showing'
    warm.frames=warm.frames+1
    warm.phaseFrame=warm.phaseFrame+1
    warm.presentationMs=warm.presentationMs+(os.clock()-presentationStart)*1000
  end
end

-- The instance owns parked meshes only across a temporary respawn.
local function pooledMeshes(part)
  local out={}
  for _,obj in pairs(part.objs or {}) do out[#out+1]=obj end
  for _,lamp in ipairs(part.lamps or {}) do
    for _,obj in pairs(lamp.objs or {}) do out[#out+1]=obj end
  end
  return out
end
-- Detached assemblies retain their own live PMs while the physics fragment owns them.
function M.detachedMeshes(c)
  local result={}
  for _,part in pairs(c.detached) do
    for _,mesh in ipairs(pooledMeshes(part)) do result[mesh]=true end
  end
  return result
end
local function deletePool(pool,deleteObject)
  if not pool then return end
  for _,part in pairs(pool.parts) do
    for _,obj in ipairs(pooledMeshes(part)) do deleteObject(obj) end
  end
end
function M.discardDetachedPool(c,deleteObject)
  local pool=c.parked
  c.parked=nil
  deletePool(pool,deleteObject)
end
function M.stashDetached(c,model,daePath,allVisuals,folders,deleteObject)
  if not next(c.detached) then return end
  local pool=c.parked
  if not pool or pool.model~=model or pool.dae~=daePath then
    deletePool(pool,deleteObject)
    pool={model=model,dae=daePath,parts={}}
    c.parked=pool
  end
  local retained={}
  for id,part in pairs(c.detached) do
    local previous=pool.parts[id]
    if previous and previous~=part then
      for _,obj in ipairs(pooledMeshes(previous)) do deleteObject(obj) end
    end
    pool.parts[id]=part
    part.external=false;part.visible=nil
    for _,obj in ipairs(pooledMeshes(part)) do
      obj:setHidden(true)
      folders.parkObject(obj)
      retained[obj]=true
    end
  end
  for i=#allVisuals,1,-1 do
    if retained[allVisuals[i]] then table.remove(allVisuals,i) end
  end
  c.detached={}
end
function M.adoptDetached(c,model,daePath,car,scene,allVisuals,folders,deleteObject)
  local pool=c.parked
  if not pool then return end
  c.parked=nil
  if pool.model~=model or pool.dae~=daePath then
    deletePool(pool,deleteObject)
    return
  end
  local h=car and car.vehicleDef and car.vehicleDef.hybrid or {}
  for id,part in pairs(pool.parts) do
    local valid=(h.closureHinges or h.doorHinges or {})[id] or (h.damageParts or {})[id]
    if valid then
      part.external=false;part.visible=nil;part.last={}
      for _,lamp in ipairs(part.lamps or {}) do lamp.last={};lamp.visible=nil end
      for _,obj in ipairs(pooledMeshes(part)) do
        obj:setHidden(true)
        folders.add(scene,'Damage',obj,'Reused '..id)
        allVisuals[#allVisuals+1]=obj
        c.created=c.created+1
      end
      c.parts[id]=part
      c.bodyChoiceCache=nil
    else
      for _,obj in ipairs(pooledMeshes(part)) do deleteObject(obj) end
    end
  end
end

-- Recover a detached assembly without reconstructing its GPU meshes.
function M.reclaim(c,car,id)
  local part=c.detached[id]
  if not part then return false end
  c.detached[id]=nil
  c.parts[id]=part
  c.bodyChoiceCache=nil
  bumperBounce.stop(c,id)
  part.external=false
  part.attachmentFrame=nil
  hideAssembly(part)
  if car then
    if part.fixed then native.setPanelExternal(car,id,false)
    else native.setClosureExternal(car,id,false) end
  end
  return true
end

function M.startBumperBounce(c,car,id,impulse)
  return bumperBounce.start(c,car,id,impulse)
end
function M.forceBumperBounce(c,car,id,impulse)
  return bumperBounce.force(c,car,id,impulse)
end
function M.advanceBumperBounce(c,state,dt)
  return bumperBounce.step(c,state,dt)
end
function M.clearBumperBounce(c)
  return bumperBounce.clear(c)
end

function M.isRemovableFixedPanel(id)
  local name=tostring(id or ''):lower()
  return not (name:find('glass',1,true) or name:find('screen',1,true)
    or name:find('light',1,true) or name:find('window',1,true))
end

-- Transfer the already-created PM to the registered fragment manager.
-- Never recreate the panel at a new pose or let the parent present it again.
function M.detach(c,car,id,forceDamaged)
  local part=c.parts[id]
  if not part or c.detached[id] then return nil,'Closure PM unavailable' end
  local damaged=forceDamaged==true or (car._hybridDamage or {})[id]==true
  local selected=part.objs[damaged and 'dam' or 'ok']
  if not selected then return nil,'Closure variant PM missing' end
  c.parts[id]=nil
  c.bodyChoiceCache=nil
  c.detached[id]=part
  bumperBounce.stop(c,id)
  if part.fixed then native.setPanelExternal(car,id,true)
  else native.setClosureExternal(car,id,true) end
  part.external=true
  hideAssembly(part)
  selected:setHidden(false)
  part.visible=selected
  for _,lamp in ipairs(part.lamps) do
    if lamp.variant==(damaged and 'dam' or 'ok') then
      local wanted=(car._hybridLampState or {})[lamp.rec] or 'off'
      local obj=lamp.objs[wanted] or lamp.objs.off
      if obj then obj:setHidden(false);lamp.visible=obj end
    end
  end
  c.active=math.max(0,c.active-1)
  return selected
end

function M.bodyChoices(c)
  if c.bodyChoiceCache then return c.bodyChoiceCache end
  local list={}
  for id,part in pairs(c.parts) do
    list[#list+1]={id=id,label=bodyNames[id] or id:gsub('_',' ')}
  end
  if c.exhaust then list[#list+1]={id='exhaust',label='Exhaust'} end
  table.sort(list,function(a,b) return a.label<b.label end)
  c.bodyChoiceCache=list
  return list
end

function M.bodyPart(c,id) return id=='exhaust' and c.exhaust or c.parts[id] end

function M.snapshot(c)
  return {mode=c.mode,created=c.created,triangles=c.triangles,active=c.active,
    transformWrites=c.writes,lampObjects=c.lampCreated,lampActive=c.lampActive,
    lampTransformWrites=c.lampWrites,error=c.error,
    warmupStatus=c.warmup and c.warmup.status or 'unprepared',
    warmupFrames=c.warmup and c.warmup.frames or 0,
    warmupPhase=c.warmup and c.warmup.phase or 'none',
    preparationMs=c.warmup and c.warmup.preparationMs or 0}
end

function M._installStartupTiming(C)
  C.wrap(M,'prepareAll','presentation.closureProcedural.prepareAll',false)
  C.wrap(M,'prepare','presentation.closureProcedural.prepare',false)
  C.wrap(M,'clear','presentation.closureProcedural.clear',false)
end
return M
