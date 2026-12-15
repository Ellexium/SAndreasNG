local M={}
local settings=require('envTraffic/config/explosionSettings')
local geLua=require('envTraffic/manual/geLuaRegistry')
local fragments=require('envTraffic/physics/generalFragmentManager')
local aircraftComponents=require('envTraffic/diagnostics/aircraftComponents')
local particleBurst=require('envTraffic/presentation/explosionParticles')
local waterSpray=require('envTraffic/presentation/waterExplosionSpray')
local fireVfx=require('envTraffic/presentation/destructionVfx')
local health=require('envTraffic/physics/vehicleHealth')
local terraEnvironment=require('envTraffic/bridge/terraEnvironment')
local atlasCollision=require('envTraffic/bridge/playerAtlasCollision')
local active={}
local preview
local nextId=0
local vluaContact
local EXPLOSION_SOUND='/art/sounds/envtraffic/impactsfx/explosion_1.wav'
local MAX_EXPLOSIONS=20
local SOUND_LIFETIME=4 -- Conservative lease while the SFX emitter plays; sample duration is not exposed here.
local soundVoices={}
local SOUND_MERGE_DISTANCE_SQ=18*18
local SOUND_MERGE_WINDOW=.18
local recentSounds={}
local slots={}
local clock=0
local soundRate=1
local soundAvailable
local resourcesReady=false
local destructionPrepared=false
local hitFields={'hit','nativeHit','nativeDetachedHit','nativeSustain','nativeDebrisPending','vluaHit','fireHit','nativeFireHit','vluaFireHit'}
local physicalFields={'startRadius','maxRadius','speed','impulse','falloff','upBias','cogBias','fragmentStrength','sourceChassisStrength','nativeStrength','nativeSustainDuration','nativeSustainStrength','nativeSustainDecay','nativeDebrisPatterns','thickness','fireRadius','breakRadius','popRadius','damageRadius','showDamageRadii'}
local function clearBody(b)
  b.source=nil
  for _,key in ipairs(hitFields) do local t=b[key];for k in pairs(t) do t[k]=nil end end
end
local function prepare(profile)
  particleBurst.prepare(profile)
  if resourcesReady then return end
  soundAvailable=FS:fileExists(EXPLOSION_SOUND)
  if not soundAvailable then
    log('W','EnvTrafficExplosion','Explosion sound not mounted: '..EXPLOSION_SOUND)
  end
  for i=1,MAX_EXPLOSIONS do
    local body={slotId=i,preview=false,ignite=fireVfx.spawn}
    for _,key in ipairs(hitFields) do body[key]={} end
    slots[i]={physical=false,freeAt=0,body=body}
  end
  resourcesReady=true
end
local function soundShouldPlay(pos,volume)
  if not soundAvailable or volume<=0 then return false end
  for i=1,#recentSounds do
    local previous=recentSounds[i]
    if clock-previous.time<=SOUND_MERGE_WINDOW then
      local dx,dy,dz=pos.x-previous.x,pos.y-previous.y,pos.z-previous.z
      if dx*dx+dy*dy+dz*dz<=SOUND_MERGE_DISTANCE_SQ then return false end
    end
  end
  return true
end
local function voiceFor(slotId)
  local voice=soundVoices[slotId]
  if voice then return voice end
  voice=assert(createObject('SFXEmitter'),'Explosion SFXEmitter unavailable')
  voice.canSave=false
  voice:setField('fileName',0,EXPLOSION_SOUND)
  voice:setField('playOnAdd',0,'0')
  voice:setField('isLooping',0,'0')
  voice:setField('is3D',0,'1')
  voice:setField('isStreaming',0,'0')
  voice:setField('referenceDistance',0,'8')
  voice:setField('maxDistance',0,'250')
  voice:registerObject('EnvTrafficExplosionSound_'..slotId)
  soundVoices[slotId]=voice
  return voice
end
function M.prepareDestruction()
  if destructionPrepared then return true end
  prepare()
  for _,name in ipairs(settings.types()) do particleBurst.prepareProfile(settings.snapshot(name)) end
  if soundAvailable then for i=1,MAX_EXPLOSIONS do voiceFor(i) end end
  local ok,why=fireVfx.prepareDestruction()
  if not ok then log('W','EnvTrafficExplosion',tostring(why)) end
  require('envTraffic/audio/scrapeSfx').prepareDestruction()
  destructionPrepared=true
  return true
end
settings.setResourceChangeCallback(function(profile)
  if destructionPrepared then particleBurst.prepareProfile(profile) end
end)
-- BeamNG's engine time scale is authoritative even on frames where the
-- quantized simulation delta is zero. Only sample it during a live lease.
local function syncSoundRate()
  local rate=be:getEnabled() and be:getSimulationTimeScale() or 0
  if rate==soundRate then return end
  soundRate=rate
  local pitch=rate>0 and rate or 0.001
  for i,voice in pairs(soundVoices) do
    local slot=slots[i]
    if slot.soundUntil and slot.soundUntil>clock then
      voice:setVolumePitchCT(rate>0 and slot.soundVolume or 0,pitch,0,0)
      if rate>0 and slot.soundPending then slot.soundPending=nil;voice:play() end
    end
  end
end
local function blastSound(slotId,pos,volume)
  if not soundAvailable or volume<=0 then return end
  syncSoundRate()
  for i=#recentSounds,1,-1 do
    if clock-recentSounds[i].time>SOUND_MERGE_WINDOW then table.remove(recentSounds,i) end
  end
  recentSounds[#recentSounds+1]={time=clock,x=pos.x,y=pos.y,z=pos.z}
  local voice=voiceFor(slotId)
  local slot=slots[slotId]
  slot.soundUntil=clock+SOUND_LIFETIME
  slot.soundVolume=volume
  voice:stop()
  voice:setPosition(vec3(pos.x,pos.y,pos.z))
  voice:setVolumePitchCT(soundRate>0 and volume or 0,soundRate>0 and soundRate or 0.001,0,0)
  if soundRate>0 then voice:play() else slot.soundPending=true end
end
local function stopSounds(destroy)
  for i,voice in pairs(soundVoices) do
    voice:stop()
    if destroy then voice:delete();soundVoices[i]=nil end
  end
end
local function acquire(profile,hasPhysics,hasSound)
  for i=1,MAX_EXPLOSIONS do
    local slot=slots[i]
    if not slot.physical and slot.freeAt<=clock then
      slot.physical=hasPhysics
      slot.soundUntil=nil;slot.soundVolume=nil;slot.soundPending=nil
      slot.freeAt=clock+math.max(particleBurst.duration(profile),
        hasSound and profile.explosionSoundVolume>0 and soundAvailable and SOUND_LIFETIME or 0)
      return i
    end
  end
  return nil
end
local max,sqrt=math.max,math.sqrt
local function distance(x,y,z) return sqrt(x*x+y*y+z*z) end
local function contactDistance(blast,packet)
  local pose=packet.state
  local shape=packet.shape or (packet.definition and packet.definition.collision)
  local spheres=shape and shape.spheres
  local minDistance=math.huge
  if not spheres then return distance(pose.pos.x-blast.x,pose.pos.y-blast.y,pose.pos.z-blast.z) end
  local r,f,u=pose.right,pose.forward,pose.up
  for i=1,#spheres do
    local sp=spheres[i]
    local x=pose.pos.x+r.x*sp[1]+f.x*sp[2]+u.x*sp[3]-blast.x
    local y=pose.pos.y+r.y*sp[1]+f.y*sp[2]+u.y*sp[3]-blast.y
    local z=pose.pos.z+r.z*sp[1]+f.z*sp[2]+u.z*sp[3]-blast.z
    local dist=distance(x,y,z)-sp[4]
    if dist<minDistance then minDistance=dist end
  end
  return max(0,minDistance)
end
local function strike(blast,e,packet,dist,scale)
  local p=packet.state.pos
  local dx,dy,dz=p.x-blast.x,p.y-blast.y,p.z-blast.z
  local length=distance(dx,dy,dz)
  if length<0.001 then dx,dy,dz=0,0,1;length=1 end
  local strength=blast.impulse*(1-dist/blast.maxRadius)^blast.falloff*scale
  local mass=max(1,packet.state.mass or 1000)
  local impulse=strength/(mass*50*length)
  local up=blast.upBias*strength/(mass*50)
  -- World-up torque must not reverse when the target is inverted.
  local axisX,axisY,axisZ=-dy,dx,0
  local axisLength=distance(axisX,axisY,axisZ)
  local turn=axisLength>0.001 and blast.cogBias*strength/(mass*50)*0.6/axisLength or 0
  return e.instance.applyTrafficCollisionResponse(packet.generation,packet.serial,
    dx*impulse,dy*impulse,dz*impulse+up,axisX*turn,axisY*turn,axisZ*turn,0,0,0,0,nil,-nextId)
end
function M.setVluaContact(fn) vluaContact=fn end
function M.spawn(pos,isPreview,profileName,forward,source,directAircraft)
  if source then
    local water=terraEnvironment.waterSurfaceAt(pos.x,pos.y,pos.z-.35)
    if water and pos.z<=water+.12 then return nil,'Vehicle is submerged' end
  end
  if isPreview==true then
    M.placePreview(pos)
    return 0
  end
  local profile=settings.snapshot(profileName)
  prepare(profile)
  if (profileName or settings.selected())=='Muzzle Flash' then
    local slotId=acquire(profile,false,false)
    if not slotId then return nil end
    particleBurst.emit(slotId,pos,profile,forward)
    return 0
  end
  local playSound=soundShouldPlay(pos,profile.explosionSoundVolume)
  local slotId=acquire(profile,true,playSound)
  if not slotId then return nil end
  nextId=nextId+1
  local b=slots[slotId].body
  clearBody(b)
  if directAircraft then
    for id in pairs(directAircraft) do b.hit[id]=true;b.fireHit[id]=true end
  end
  b.id,b.x,b.y,b.z,b.age,b.radius,b.source=nextId,pos.x,pos.y,pos.z,0,profile.startRadius,source
  for _,key in ipairs(physicalFields) do b[key]=profile[key] end
  active[#active+1]=b
  particleBurst.emit(slotId,pos,profile,forward)
  if playSound then blastSound(slotId,pos,profile.explosionSoundVolume) end
  return b.id
end
-- Triggered at the resolved aircraft machine_gun dummy, never at an impact.
function M.waterSplash(pos)
  return waterSpray.spawn(pos)
end
function M.muzzleFlash(pos,forward)
  local profile=settings.snapshot('Muzzle Flash')
  prepare(profile)
  local slotId=acquire(profile,false,false)
  if not slotId then return false end
  particleBurst.emit(slotId,pos,profile,forward)
  return true
end
function M.placePreview(pos)
  preview={x=pos.x,y=pos.y,z=pos.z,enabled=true}
end
function M.setPreviewEnabled(enabled)
  if preview then preview.enabled=enabled end
end
function M.isPreviewEnabled() return preview~=nil and preview.enabled end
function M.hasPreview() return preview~=nil end
function M.getPreviewPosition() return preview end
function M.clearPreview() preview=nil end
function M.clear()
  for i=#active,1,-1 do active[i]=nil end
  for _,slot in ipairs(slots) do slot.physical=false;slot.freeAt=0;slot.soundUntil=nil;slot.soundVolume=nil;slot.soundPending=nil;clearBody(slot.body) end
  clock=0
  recentSounds={}
  preview=nil
  particleBurst.stop()
  waterSpray.clear()
  stopSounds(false)
end
function M.destroy(nativeTeardown)
  M.clear()
  particleBurst.destroy(nativeTeardown)
  waterSpray.destroy(nativeTeardown)
  stopSounds(true)
  slots={}
  resourcesReady=false
  destructionPrepared=false
  soundAvailable=nil
end
function M.previewParticles(pos,forward)
  local profile=settings.snapshot()
  prepare(profile)
  local slotId=acquire(profile,false,false)
  if not slotId then return false end
  return particleBurst.emit(slotId,pos,profile,forward)
end
function M.count() return #active end
function M.hasPhysical()
  for i=1,#active do if not active[i].preview then return true end end
  return false
end
function M.update(dt)
  local last=recentSounds[#recentSounds]
  if last and clock-last.time<SOUND_LIFETIME then syncSoundRate() end
  if dt<=0 then
    particleBurst.update(0)
    waterSpray.update(0)
    return
  end
  clock=clock+dt
  particleBurst.update(dt)
  waterSpray.update(dt)
  if #active==0 then return end
  for i=#active,1,-1 do
    local b=active[i]
    b.age=b.age+dt
    b.radius=b.startRadius+b.age*b.speed
    if not b.preview then
      geLua.each(function(e)
        if not b.hit[e.id] or (b.fireRadius>0 and not b.fireHit[e.id]) then
          local packet=e.instance.getCollisionBridgeState()
          if packet then
            local dist=contactDistance(b,packet)
            if dist<=b.radius and dist<=b.maxRadius then
              if b.fireRadius>0 and dist<=b.fireRadius and not b.fireHit[e.id] then
                b.fireHit[e.id]=true
                b.ignite(b,{kind='gelua',id=e.id})
              end
              if not b.hit[e.id] then
                b.hit[e.id]=true
                local scale=(b.source and b.source.kind=='gelua' and b.source.id==e.id)
                  and b.sourceChassisStrength or 1
                if scale>0 then strike(b,e,packet,dist,scale) end
                local healthKind= e.kind=='car' and 'explosionCar' or e.kind=='helicopter' and 'explosionHelicopter'
                  or e.kind=='plane' and 'explosionPlane' or e.kind=='boat' and 'explosionBoat' or 'explosionHovercraft'
                health.explosion(e,b,dist,healthKind,function() geLua.setDisabled(e.id,true) end)
                if e.kind=='car' then
                  e.instance.onExplosionDamage(b)
                elseif e.kind=='plane' or e.kind=='helicopter' then
                  aircraftComponents.explosionDamage(e.instance,e.kind,b)
                end
              end
            end
          end
        end
      end)
      atlasCollision.explosionContact(b)
      vluaContact(b)
      fragments.explosionContact(b)
    end
    if b.radius>b.maxRadius+b.thickness and not next(b.nativeSustain) and not next(b.nativeDebrisPending) then
      slots[b.slotId].physical=false
      clearBody(b)
      table.remove(active,i)
    end
  end
end
local function drawBlast(b,r,isPreview)
  if r<=0 then return end
  local p=vec3(b.x,b.y,b.z)
  local col=isPreview and ColorF(.20,.72,1,.35) or ColorF(1,.48,.12,.4)
  local boundary=isPreview and ColorF(.20,.72,1,.86) or ColorF(1,.48,.12,.86)
  debugDrawer:drawSphere(p,r,col)
  if b.showDamageRadii>=0.5 then
    if b.fireRadius>0 then debugDrawer:drawSphere(p,b.fireRadius,ColorF(1,.28,.02,.75)) end
    debugDrawer:drawSphere(p,b.breakRadius,ColorF(1,.15,.1,.8))
    debugDrawer:drawSphere(p,b.popRadius,ColorF(1,.8,.1,.75))
    debugDrawer:drawSphere(p,b.damageRadius,ColorF(.2,1,.3,.7))
  end
  for j=0,23 do
    local a=2*math.pi*j/24
    local c=2*math.pi*(j+1)/24
    local ax,ay=r*math.cos(a),r*math.sin(a)
    local cx,cy=r*math.cos(c),r*math.sin(c)
    debugDrawer:drawLine(vec3(b.x+ax,b.y+ay,b.z),vec3(b.x+cx,b.y+cy,b.z),boundary,2)
    debugDrawer:drawLine(vec3(b.x+ax,b.y,b.z+ay),vec3(b.x+cx,b.y,b.z+cy),boundary,2)
    debugDrawer:drawLine(vec3(b.x,b.y+ax,b.z+ay),vec3(b.x,b.y+cx,b.z+cy),boundary,2)
  end
end
function M.draw()
  if not debugDrawer then return end
  if settings.get().showDetonationDebug>=0.5 then
    for i=1,#active do
      local b=active[i]
      drawBlast(b,math.min(b.radius,b.maxRadius),false)
    end
  end
  if preview and preview.enabled then
    local p=settings.get()
    drawBlast({x=preview.x,y=preview.y,z=preview.z,
      fireRadius=p.fireRadius,breakRadius=p.breakRadius,popRadius=p.popRadius,damageRadius=p.damageRadius,
      showDamageRadii=p.showDamageRadii},p.maxRadius,true)
  end
end
return M
