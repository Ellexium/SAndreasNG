-- Worker-authorized contacts use pre-created, spawn-warmed closure PMs.
-- Untouched ambient traffic does no contact attribution, even though its renderer is prepared.
local M={}
local sensors=require('envTraffic/diagnostics/damageSensors')
local impacts=require('envTraffic/diagnostics/damageImpact')
local dynamics=require('envTraffic/manual/closureDynamics')
local closureContacts=require('envTraffic/manual/closureContacts')
local procedural=require('envTraffic/presentation/closureProcedural')
local native=require('envTraffic/presentation/hybridNative')
local resources=require('envTraffic/fleet/vehicleResources')
local glassImpact=require('envTraffic/audio/glassImpact')
local customSfx=require('envTraffic/audio/customVehicleSfx')
local fragments=require('envTraffic/physics/generalFragmentManager')
local damageSettings=require('envTraffic/config/damagedPartsSettings')
local DT=1/30
local function controller(car)
  local c=car._ambientImpactControl
  if c then return c end
  c={sensors=sensors.new(),impact=impacts.new(),swing=dynamics.new(),
    renderer=procedural.new(),accumulator=0,events=0,detached={},hitCounts={},hitTimes={}}
  local h=car.vehicleDef and car.vehicleDef.hybrid
  sensors.configure(c.sensors,h)
  car._ambientImpactControl=c
  return c
end
local function opsFor(car,create)
  return {prefix='envTraffic_fleet_swing_'..car.id..'_',data=car.assets.compiled,
    sections=function(mesh) return resources.closureSections(car,mesh) end,
    create=function(name,sections,kind,detail)
      return create(car,name,sections,kind,detail)
    end}
end
-- The sole preparation entry point for ALL ambient visual creation paths.
local handoff
function M.prepare(car,create,place)
  if not car or not car.nativeComponents or not create then return false,'no hybrid actor' end
  local c=controller(car)
  if place then
    c.fragmentOwner=c.fragmentOwner or {}
    c.fragmentOwner.placeFragmentExperimentMesh=place
  end
  if c.prepared then return true,c.renderer.created end
  local valid,ok,created=pcall(procedural.prepareAll,c.renderer,car,opsFor(car,create),false)
  if not valid then created=ok;ok=false end
  c.prepared=ok==true
  if c.prepared then
    dynamics.prepare(c.swing,car,c.renderer.parts)
    fragments.prepareCar(c.fragmentOwner,car,c.renderer,c.sensors,false,c.swing,function(id)
      return dynamics.releaseGrab(c.swing,car,car.state,id,native.setClosureContinuousAngle)
    end,function(id) return handoff(car,c,id) end,true)
  end
  if ok then c.prepareError=nil else c.prepareError=tostring(created) end
  return ok,created
end
-- VLua traffic uses exactly the manual GELua registered fragment manager. A
-- closure's prepared mesh is the fragment mesh, not a newly created duplicate.
local function v(x,y,z) return {x=x or 0,y=y or 0,z=z or 0} end
handoff=function(car,c,id,extraVelocity)
  if c.detached[id] or not c.prepared or not c.fragmentOwner then return false end
  local h=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinges=h.closureHinges or h.doorHinges or {}
  local hinge=hinges[id]
  local fixed=not hinge and (h.damageParts or {})[id] and procedural.isRemovableFixedPanel(id)
  if not hinge and not fixed then return false end
  local plan=fragments.closurePlan(c.fragmentOwner,id)
  if not plan or not c.renderer.parts[id] then return false end
  local pose=car.renderPose or car.state
  local state=car.state
  local part=c.swing.parts[id] or c.renderer.bouncing[id]
  local angle=part and part.angle or ((car._hybridContinuousClosureAngles or {})[id] or
    (car._hybridClosureAngles or {})[id] or 0)*math.pi/180
  local direction=part and part.direction or (hinge and tonumber(hinge.direction)) or 1
  local axis=part and part.axis or (hinge and hinge.axis) or 'z'
  local wasDamaged=(car._hybridDamage or {})[id]==true
  if not wasDamaged then native.setDamage(car,id,true) end
  local mesh=procedural.detach(c.renderer,car,id,true)
  if not mesh then
    if not wasDamaged then native.setDamage(car,id,false) end
    return false
  end
  local bodyId=fragments.activateClosure(c.fragmentOwner,id,mesh,pose,state,car.bodyVisualZOffset or 0,
    angle,direction,axis,part and part.omega or 0,nil,extraVelocity)
  c.detached[id]=bodyId
  c.hitCounts[id]=nil;c.hitTimes[id]=nil
  dynamics.stop(c.swing,id)
  return true
end

local function reportHit(car,c,id,impulse,speed,now,projectile,hingeOverload,kick,source,damageEvent)
  if c.detached[id] or not c.sensors.parts[id] then return false end
  local h=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinges=h.closureHinges or h.doorHinges or {}
  if not hinges[id] and (not (h.damageParts or {})[id] or
      not procedural.isRemovableFixedPanel(id)) then return false end
  local kind=damageSettings.closureType(id)
  local cfg=damageSettings.get()
  local prefix='closure_'..kind..'_'
  if cfg[prefix..'enabled']<0.5 then return false end
  projectile=projectile==true
  hingeOverload=hingeOverload==true
  local chanceDetach=false
  if projectile then
    if cfg[prefix..'tank']<0.5 then return false end
  elseif hingeOverload then
    if cfg[prefix..'hinge']<0.5 then return false end
  else
    local name=source==1 and 'native' or source==2 and 'gelua' or
      source==3 and 'ambient' or 'world'
    if cfg[prefix..name]<0.5 then return false end
    local chance=cfg[prefix..'damageDetachChance'] or 0
    chanceDetach=damageEvent==true and chance>0 and (chance>=1 or math.random()<chance)
    if not chanceDetach and not damageSettings.qualifies(kind,impulse,speed) then return false end
  end
  if not projectile and (now or 0)-(c.hitTimes[id] or -1000)<0.35 then return false end
  c.hitTimes[id]=now or 0
  local count=(c.hitCounts[id] or 0)+1
  c.hitCounts[id]=count
  if not chanceDetach and not (projectile and cfg.closure_tankInstant>=0.5) and count<cfg[prefix..'hits'] then return false end
  return handoff(car,c,id,kick)
end

function M.contacts(car,rows,now)
  if not car or not car.nativeComponents or not rows or not rows[1] then return 0 end
  local c=car._ambientImpactControl
  if not c then return 0 end
  glassImpact.onBodyContacts(car,car.state,rows,now,true)
  closureContacts.impacts(c.swing,car,car.state,c.sensors,car.bodyVisualZOffset or 0,rows)
  if c.sensors.count==0 then return 0 end
  local function setDamage(id)
    local ok=native.setDamage(car,id,true)
    if ok then
      procedural.startBumperBounce(c.renderer,car,id,c.impact.lastImpulseNs)
      glassImpact.onPartDamage(car,car.state,c.sensors,id,car.bodyVisualZOffset or 0,
        c.impact.lastImpulseNs,c.impact.lastSpeedMps)
    end
    return ok
  end
  local function pop(id,omega)
    -- No DAE parsing, material registration or PM allocations in impact handling.
    if c.detached[id] or not c.prepared or not c.renderer.parts[id] then return false end
    return dynamics.releaseOne(c.swing,car,car.state,id,omega,native.setClosureContinuousAngle)
  end
  c.events=c.events+#rows
  return impacts.process(c.impact,c.sensors,car,car.state,car.bodyVisualZOffset or 0,
    rows,now,setDamage,pop,function(id,impulse,speed,at,projectile,hingeOverload,kick,source,damageEvent)
      return reportHit(car,c,id,impulse,speed,at,projectile,hingeOverload,kick,source,damageEvent)
    end)
end
-- Only the recipient VLua vehicle is searched. Hull distance is measured
-- from the projectile impact to surviving authored panel sensors, not chassis
-- center distance. Settings match the manual GELua car damage controls.
function M.tankImpact(car,worldPos,shotVelocity,now,isGun)
  if not car or not car.nativeComponents or not worldPos then return 0 end
  local c=car._ambientImpactControl
  if not c or not c.prepared or not c.sensors then return 0 end
  local cfg=damageSettings.get()
  local h=car.vehicleDef and car.vehicleDef.hybrid or {}
  local hinges=h.closureHinges or h.doorHinges or {}
  local pose=car.renderPose or car.state
  if not pose then return 0 end
  local near={}
  for _,id in ipairs(c.sensors.order or {}) do
    if not c.detached[id] and c.renderer.parts[id] and
        (hinges[id] or ((h.damageParts or {})[id] and procedural.isRemovableFixedPanel(id))) then
      local hinge=hinges[id]
      local part=c.swing.parts[id]
      local angle=part and part.angle*180/math.pi or
        (car._hybridContinuousClosureAngles or {})[id] or
        (car._hybridClosureAngles or {})[id] or 0
      local box=sensors.worldBox(c.sensors.parts[id],hinge,angle,pose,
        car.bodyVisualZOffset or 0,(car._hybridDamage or {})[id]==true)
      if box then
        local dx,dy,dz=worldPos.x-box.center.x,worldPos.y-box.center.y,worldPos.z-box.center.z
        local ext=box.halfExtents
        local function outside(axis,half)
          return math.max(0,math.abs(dx*axis.x+dy*axis.y+dz*axis.z)-half)
        end
        local a,b,d=outside(box.x,ext[1]),outside(box.y,ext[2]),outside(box.z,ext[3])
        local dist=math.sqrt(a*a+b*b+d*d)
        if dist<=(isGun and require('envTraffic/config/healthSettings').get().gunPanelRadius or cfg.closure_tankRadius) then near[#near+1]={id=id,dist=dist} end
      end
    end
  end
  table.sort(near,function(a,b) return a.dist==b.dist and a.id<b.id or a.dist<b.dist end)
  if isGun then
    local hp=require('envTraffic/config/healthSettings').get()
    local row=near[1]
    if hp.gunPanelEnabled<0.5 or not row or row.dist>hp.gunPanelRadius then return 0 end
    native.setDamage(car,row.id,true)
    local count=(c.hitCounts[row.id] or 0)+1
    c.hitCounts[row.id]=count
    if count>=hp.gunPanelHits then handoff(car,c,row.id,nil) end
    return 1
  end
  local kick=nil
  if shotVelocity and cfg.closure_tankKick>0 then
    local vx,vy,vz=shotVelocity.x or 0,shotVelocity.y or 0,shotVelocity.z or 0
    local n=math.sqrt(vx*vx+vy*vy+vz*vz)
    if n>0.001 then
      local scale=cfg.closure_tankKick/n
      kick=v(vx*scale,vy*scale,vz*scale)
    end
  end
  local changed=0
  for i=1,math.min(#near,math.floor(cfg.closure_tankMaxParts+0.5)) do
    if reportHit(car,c,near[i].id,0,0,now,true,false,kick) then changed=changed+1 end
  end
  return changed
end

function M.explosionDamage(car,blast)
  local c=car._ambientImpactControl
  if not c or not c.prepared or c.sensors.count==0 then return 0 end
  local partDamage=require('envTraffic/physics/explosionPartDamage')
  local h=car.vehicleDef.hybrid
  local count=0
  partDamage.each(blast,car,c.sensors,car.renderPose or car.state,car.bodyVisualZOffset or 0,
    function(id)
      local part=c.swing.parts[id]
      return part and part.angle*180/math.pi or
        (car._hybridContinuousClosureAngles or {})[id] or
        (car._hybridClosureAngles or {})[id] or 0
    end,
    function(id) return (car._hybridDamage or {})[id]==true end,
    function(id,tier,hinge)
      if not c.detached[id] then
        local ok
        if tier==1 then
          ok=handoff(car,c,id)
          if not ok then ok=native.setDamage(car,id,true) end
        elseif tier==2 and hinge then
          ok=dynamics.releaseOne(c.swing,car,car.state,id,2,native.setClosureContinuousAngle)
        else
          ok=native.setDamage(car,id,true)
          if ok then procedural.startBumperBounce(c.renderer,car,id,blast.impulse) end
        end
        if ok then count=count+1 end
      end
    end)
  return count
end

function M.advance(car,c,dt)
  c.accumulator=math.min(c.accumulator+math.max(0,dt or 0),0.15)
  while c.accumulator>=DT do
    procedural.advanceBumperBounce(c.renderer,car.state,DT)
    closureContacts.ground(c.swing,car,car.state,c.sensors,car.bodyVisualZOffset or 0,DT)
    dynamics.update(c.swing,car,car.state,DT,native.setClosureContinuousAngle,
      function(id) customSfx.doorClose(car.vehicleDef,car.state and car.state.pos) end)
    -- Match the manual car's independent hinge-overload failure path. Sample
    -- only active hinges; terrain support alone does not accumulate strain.
    local failed=nil
    for id,part in pairs(c.swing.parts) do
      part.hingeStrain=math.max(0,(part.hingeStrain or 0)-DT*0.85)
      local kind=damageSettings.closureType(id)
      if part.hingeStrain>=(damageSettings.get()['closure_'..kind..'_hingeStrain'] or 3.5) then
        part.hingeStrain=0
        failed=failed or {};failed[#failed+1]=id
      end
    end
    for _,id in ipairs(failed or {}) do
      reportHit(car,c,id,0,0,(car._ambientHingeClock or 0),false,true)
    end
    car._ambientHingeClock=(car._ambientHingeClock or 0)+DT
    c.accumulator=c.accumulator-DT
  end
end
function M.present(car,c,pose,bodyPos,writer)
  procedural.present(c.renderer,car,c.swing.parts,pose,bodyPos,c.accumulator,writer,false,car.state)
end
-- Recycling resets gameplay without destroying expensive and already-warmed meshes.
function M.resetForRecycle(car)
  local c=car and car._ambientImpactControl
  if not c then return end
  if c.fragmentOwner then fragments.reset(c.fragmentOwner) end
  for id in pairs(c.detached) do procedural.reclaim(c.renderer,car,id) end
  c.detached={};c.hitCounts={};c.hitTimes={}
  procedural.clearBumperBounce(c.renderer)
  procedural.reset(c.renderer,car)
  dynamics.clear(c.swing)
  impacts.reset(c.impact)
  glassImpact.reset(car)
  c.accumulator=0;c.events=0
  c.sensors.hitMarks={}
  car._ambientHingeClock=nil
  car._hybridContinuousClosureAngles=nil
  for id in pairs((car.vehicleDef and car.vehicleDef.hybrid and
      (car.vehicleDef.hybrid.closureHinges or car.vehicleDef.hybrid.doorHinges)) or {}) do
    native.setClosureAngle(car,id,0)
  end
end
function M.hide(car)
  local c=car and car._ambientImpactControl
  if c then procedural.reset(c.renderer,car) end
end
function M.markWarm(car)
  local c=car and car._ambientImpactControl
  if c and c.prepared and c.renderer.warmup then
    c.renderer.warmup.status='ready'
    c.renderer.warmup.phase='complete'
    c.renderer.warmup.frames=8
  end
end
function M.clear(car)
  local c=car and car._ambientImpactControl
  if not c then return end
  if c.fragmentOwner then fragments.reset(c.fragmentOwner,true) end
  for id in pairs(c.detached) do procedural.reclaim(c.renderer,car,id) end
  c.detached={};c.hitCounts={};c.hitTimes={}
  procedural.clear(c.renderer,car)
  dynamics.clear(c.swing)
  sensors.clear(c.sensors)
  glassImpact.reset(car)
  car._ambientImpactControl=nil
end
function M.snapshot(car)
  local c=car and car._ambientImpactControl
  if not c then return nil end
  return {events=c.events,prepared=c.prepared==true,prepareError=c.prepareError,damage=impacts.snapshot(c.impact),
    closures=dynamics.count(c.swing),detached=(function() local n=0;for _ in pairs(c.detached) do n=n+1 end;return n end)(),
    rendering=procedural.snapshot(c.renderer)}
end

function M._installStartupTiming(C)
  C.wrap(M,'prepare','fleet.ambientDamage.prepare',false)
  C.wrap(M,'clear','fleet.ambientDamage.clear',false)
  C.bind('fleet.ambientDamage.controller',controller,function(f) controller=f end,false)
end
return M
