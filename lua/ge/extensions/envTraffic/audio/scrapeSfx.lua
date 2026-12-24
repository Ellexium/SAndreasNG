-- Continuous positional body-contact scraping for all EnvTraffic vehicle classes.
-- File-backed SFXEmitter, no FMOD events and no audio host vehicle.
local M={}
local settings=require('envTraffic/audio/collisionSettings')
local lod=require('envTraffic/presentation/lod')
local tireSmoke=require('envTraffic/presentation/tireSmoke')
local terra=require('envTraffic/bridge/terraEnvironment')
local wheelMaterial=require('envTraffic/physics/wheelMaterial')
local surfaceDust=require('envTraffic/presentation/surfaceDust')
local terrainSfx=require('envTraffic/audio/terrainSfx')
local PATH='/art/sounds/envtraffic/impactsfx/scrape-metal.wav'
local CAPACITY=12
local SMOKE_SLOTS=10
local SMOKE_SPACING=.32
local pool={}
local owned={}
local ready=false
local absent=false
local clock=0
local stats={created=0,observed=0,started=0,missing=0,errors=0,lastError=nil,bodyContacts=0,renderMoves=0,smokeContacts=0,smokeActive=0}
local abs,min,max,sqrt=math.abs,math.min,math.max,math.sqrt
local function clamp(v,a,b) return max(a,min(b,v)) end
local function finite(v) return type(v)=='number' and v==v and abs(v)<1e7 end
local function field(o,k,v) o:setField(k,0,tostring(v)) end
local function fail(err)
  stats.errors=stats.errors+1;stats.lastError=tostring(err)
  if stats.errors<=4 then log('W','EnvTrafficScrapeSfx',stats.lastError) end
end
-- Scrape smoke uses tireSmoke-owned grey datablocks independent of tire tint.
-- Two nodes per active voice, reused until the voice is released.
local smokeSerial=0
local function inRange(x,y,z,dist)
  local p=lod.distanceReference()
  if not p then return true end
  local dx,dy,dz=x-p.x,y-p.y,z-p.z
  return dx*dx+dy*dy+dz*dz<=dist*dist
end
local function smokeStop(v)
  if not v.smokeNodes then return end
  for _,node in ipairs(v.smokeNodes) do
    if node.active then pcall(node.object.setActive,node.object,false);node.active=false end
  end
end
local function smokeDestroy(v)
  smokeStop(v)
  if v.smokeNodes then
    for _,node in ipairs(v.smokeNodes) do pcall(node.object.delete,node.object) end
    v.smokeNodes=nil
  end
end
local function smokePrepare(v)
  if v.smokeNodes then return true end
  local rates,nodeData=tireSmoke.scrapeResources()
  if not rates or not nodeData then return false end
  local nodes={}
  for i=1,SMOKE_SLOTS do
    local ok,obj=pcall(function()
      local o=assert(createObject('ParticleEmitterNode'))
      o.canSave=false
      field(o,'dataBlock','EnvTrafficTireSmokeNodeDataV406')
      field(o,'emitter','EnvTrafficScrapeSmokeRateV1075_1')
      field(o,'velocity',0.4);field(o,'active','0')
      smokeSerial=smokeSerial+1
      o:registerObject('EnvTrafficScrapeSmoke_'..smokeSerial)
      o:setPosRot(0,0,-10000,0,0,0,1)
      o:setEmitterDataBlock(rates[1]);o:setActive(false)
      return o
    end)
    if not ok then
      for _,node in ipairs(nodes) do pcall(node.object.delete,node.object) end
      fail(obj);return false
    end
    nodes[i]={object=obj,active=false,level=1,x=nil,y=nil,z=nil,contact=nil}
  end
  v.smokeNodes=nodes
  return true
end
local function smokePresent(v,pose)
  if not v.active or not v.smokeNodes then return end
  if clock>=(v.smokeWaterNext or 0) then
    v.smokeWaterNext=clock+.16
    local surface=terra.waterSurfaceAt(v.x,v.y,v.z-.35)
    v.smokeWet=surface~=nil and v.z<=surface+.12
  end
  if v.smokeWet then smokeStop(v);return end
  local cfg=settings.get()
  if not cfg.enabled or not cfg.scrapeEnabled or not cfg.scrapeSmokeEnabled
      or (cfg.scrapeSmokeDensity or 0)<=0 or v.forced
      or not inRange(v.x,v.y,v.z,cfg.scrapeSmokeDistance or 100) then
    smokeStop(v);return
  end
  local intensity=clamp((v.speed-cfg.scrapeThresholdMps)/max(.1,cfg.scrapeFullMps-cfg.scrapeThresholdMps),0,1)
  local level=clamp(math.ceil(intensity*5*(cfg.scrapeSmokeDensity or .65)),0,10)
  if v.gain<.015 or v.seen<clock-.24 then level=0 end
  local rates=level>0 and select(1,tireSmoke.scrapeResources()) or nil
  local p=pose and pose.pos
  for i,node in ipairs(v.smokeNodes) do
    local contact=node.contact
    local use=level>0 and rates and contact and (contact.surfaceId or 0)<2
    if not use then
      if node.active then node.object:setActive(false);node.active=false end
    else
      local x,y,z
      if p and pose.right and pose.forward and pose.up and contact.lx then
        local r,f,u=pose.right,pose.forward,pose.up
        x=p.x+r.x*contact.lx+f.x*contact.ly+u.x*contact.lz
        y=p.y+r.y*contact.lx+f.y*contact.ly+u.y*contact.lz
        z=p.z+r.z*contact.lx+f.z*contact.ly+u.z*contact.lz
      else
        x=v.x+(contact.dx or 0);y=v.y+(contact.dy or 0);z=v.z+(contact.dz or 0)
      end
      if not node.x or (x-node.x)^2+(y-node.y)^2+(z-node.z)^2>.00001 then
        node.object:setPosRot(x,y,z,0,0,0,1)
        node.x,node.y,node.z=x,y,z
      end
      if node.level~=level then node.object:setEmitterDataBlock(rates[level]);node.level=level end
      if not node.active then node.object:setActive(true);node.active=true end
    end
  end
end
local function stop(v)
  if not v.active then return end
  local ok,err=pcall(v.object.stop,v.object)
  if not ok then fail(err) end
  if v.key then owned[v.key]=nil end
  smokeStop(v)
  for _,node in ipairs(v.smokeNodes or {}) do node.contact=nil end
  v.contacts=nil
  if v.slot then surfaceDust.reset('scrape'..v.slot,true);terrainSfx.removeScrape(v.slot) end
  v.surfaceCaches=nil;v.surfaceId=0;v.surfacePaint=nil
  v.active=false;v.key=nil;v.gain=0;v.speed=0;v.forced=false;v.smokeWaterNext=nil;v.smokeWet=nil
end
function M.prepare()
  if ready then return true end
  if absent then return false end
  if not (FS and FS.fileExists and FS:fileExists(PATH)) then
    absent=true;stats.missing=stats.missing+1
    stats.lastError='Optional scrape WAV not mounted: '..PATH
    return false
  end
  if type(createObject)~='function' or type(vec3)~='function' then return false end
  for i=1,CAPACITY do
    if not pool[i] then
      local ok,result=pcall(function()
        local o=assert(createObject('SFXEmitter'),'SFXEmitter unavailable')
        field(o,'fileName',PATH);field(o,'playOnAdd','0')
        field(o,'isLooping','1');field(o,'is3D','1')
        field(o,'isStreaming','0');field(o,'volume','0');field(o,'pitch','1')
        field(o,'fadeInTime','0');field(o,'fadeOutTime','0')
        o.canSave=false
        o:registerObject('EnvTrafficScrape_'..i)
        return {object=o,slot=i,active=false,gain=0,seen=-100,lastPositionAt=-100}
      end)
      if not ok then fail(result);return false end
      pool[i]=result;stats.created=stats.created+1
      surfaceDust.prepareOwner('scrape'..i)
    end
  end
  ready=true
  return true
end

function M.prepareDestruction()
  if not M.prepare() then return false end
  for _,voice in ipairs(pool) do
    if settings.get().scrapeSmokeEnabled then smokePrepare(voice) end
    if not voice.position then voice.position=vec3(0,0,0) end
  end
  return true
end

-- Render-frame translation mirrors the vehicle's visual presentation. No 80 ms
-- update throttle or 12 cm dead zone: those caused audible positional stepping.
-- Reuse one vec3 per voice rather than allocating an object every rendered frame.
local function updatePosition(v,force)
  if not v.active then return end
  if not force and v.lastX==v.x and v.lastY==v.y and v.lastZ==v.z then return end
  local at=v.position
  if not at then at=vec3(v.x,v.y,v.z);v.position=at
  else at.x,at.y,at.z=v.x,v.y,v.z end
  local ok,err=pcall(v.object.setPosition,v.object,at)
  if not ok then fail(err);stop(v);return end
  v.lastX,v.lastY,v.lastZ=v.x,v.y,v.z
  stats.renderMoves=stats.renderMoves+1
end
local function acquire()
  for _,v in ipairs(pool) do if not v.active then return v end end
  local quietest=nil
  for _,v in ipairs(pool) do if not quietest or v.gain<quietest.gain then quietest=v end end
  if quietest then stop(quietest) end
  return quietest
end
local function start(key,x,y,z,speed,forced)
  if not ready then return false end
  local v=acquire()
  if not v then return false end
  local cfg=settings.get()
  local ok,err=pcall(function()
    v.key=key;v.x=x;v.y=y;v.z=z;v.speed=speed;v.seen=clock
    v.forced=forced or false;v.active=true;v.gain=0;v.surfaceCaches={};v.surfaceId=0;v.surfacePaint=nil;v.lastPositionAt=-100;v.lastX=nil;v.lastY=nil;v.lastZ=nil
    field(v.object,'referenceDistance',cfg.scrapeRefDistance)
    field(v.object,'maxDistance',cfg.scrapeMaxDistance)
    updatePosition(v,true)
    v.object:play()
  end)
  if not ok then fail(err);stop(v);return false end
  owned[key]=v;stats.started=stats.started+1
  return true
end
function M.observe(key,x,y,z,speed,supportCount,resting)
  key=tostring(key or '')
  if key=='' or not (finite(x) and finite(y) and finite(z) and finite(speed)) then return false end
  local cfg=settings.get()
  local v=owned[key]
  if not cfg.enabled or not cfg.scrapeEnabled or resting or (supportCount or 0)<1 then
    if v then v.seen=clock-1 end
    return false
  end
  speed=clamp(speed,0,150)
  if not v and speed<cfg.scrapeThresholdMps then return false end
  stats.observed=stats.observed+1
  if not v then
    if not start(key,x,y,z,speed,false) then return false end
    v=owned[key]
  end
  if v then v.x=x;v.y=y;v.z=z;v.speed=speed;v.seen=clock;return true end
  return false
end
-- A contact manifold reports actual solid-world surface normals, including
-- walls and roofs. Aircraft and GE cars submit their post-solver chassis state.
-- For ordinary rolling vehicles, ground support alone is not scraping.
function M.observeBody(key,state,groundSupports,rollingContacts,rigidSupport,resting,tiltLimit,groundSamples)
  if not state or not state.pos or not state.moveSpeed or not state.turnSpeed then return false end
  if resting then M.remove(key);return false end
  local p,r,f,u=state.pos,state.right,state.forward,state.up
  local v,w=state.moveSpeed,state.turnSpeed
  if not (p and r and f and u) then return false end
  local manifold=state.chassisManifold
  local points=manifold and (manifold.age or 99)<=4 and manifold.points
  local bodyDragging=(tonumber(groundSupports) or 0)>0 and
    (rigidSupport or u.z<(tiltLimit or .55) or (rollingContacts or 0)==0)
  local useSamples=groundSamples and #groundSamples>0 and
    ((tonumber(rollingContacts) or 0)==0 or u.z<.65 or rigidSupport)
  if not bodyDragging and not useSamples and (not points or #points==0) then
    local voice=owned[tostring(key or '')]
    if voice then voice.seen=clock-1 end
    return false
  end
  local bestSpeed,bestX,bestY,bestZ=0,p.x,p.y,p.z-.4
  local qualified=false
  local scrapeContacts={}
  local function consider(x,y,z,lx,ly,lz,nx,ny,nz,source,surfaceId,surfacePaint)
    local ax,ay,az=x-p.x,y-p.y,z-p.z
    local vx=v.x+w.y*az-w.z*ay
    local vy=v.y+w.z*ax-w.x*az
    local vz=v.z+w.x*ay-w.y*ax
    nx,ny,nz=nx or 0,ny or 0,nz or 1
    local vn=vx*nx+vy*ny+vz*nz
    local tx,ty,tz=vx-vn*nx,vy-vn*ny,vz-vn*nz
    local speed=sqrt(tx*tx+ty*ty+tz*tz)*50
    if speed>bestSpeed then bestSpeed=speed;bestX,bestY,bestZ=x,y,z end
    if speed>.1 and finite(x) and finite(y) and finite(z) then
      scrapeContacts[#scrapeContacts+1]={speed=speed,lx=lx,ly=ly,lz=lz,x=x,y=y,z=z,nz=nz,source=source,surfaceId=surfaceId,surfacePaint=surfacePaint}
    end
    qualified=true
  end
  -- COL-derived sample points remain valid when the plane is completely
  -- inverted and its normal landing-support solver registers no contacts.
  if useSamples then
    for _,c in ipairs(groundSamples) do consider(c.x,c.y,c.z,c.lx,c.ly,c.lz,c.nx,c.ny,c.nz,c.source,c.surfaceId,c.surfacePaint) end
  end
  if points then
    for i=1,#points do
      local c=points[i]
      if c.active and not c.speculative and (c.depth or -1)>-0.018 then
        local ax=r.x*c.lx+f.x*c.ly+u.x*c.lz
        local ay=r.y*c.lx+f.y*c.ly+u.y*c.lz
        local az=r.z*c.lx+f.z*c.ly+u.z*c.lz
        local rx,ry,rz=c.rx or ax,c.ry or ay,c.rz or az
        local vx=v.x+w.y*rz-w.z*ry
        local vy=v.y+w.z*rx-w.x*rz
        local vz=v.z+w.x*ry-w.y*rx
        local vn=vx*c.nx+vy*c.ny+vz*c.nz
        local tx,ty,tz=vx-vn*c.nx,vy-vn*c.ny,vz-vn*c.nz
        local speed=sqrt(tx*tx+ty*ty+tz*tz)*50
        if speed>bestSpeed then bestSpeed=speed;bestX,bestY,bestZ=p.x+ax,p.y+ay,p.z+az end
        consider(p.x+ax,p.y+ay,p.z+az,c.lx,c.ly,c.lz,c.nx,c.ny,c.nz,'height')
      end
    end
  end
  -- Rigid pontoons/skids are physical sliding contacts even when level.
  -- A rolling vehicle only contributes a ground scrape if its body is actually
  -- supported in a non-wheel orientation or on its belly with tires unloaded.
  if bodyDragging then
    local speed=sqrt(v.x*v.x+v.y*v.y)*50
    if rigidSupport then
      local support=state._envRigidContactShape
      if support and support.spheres then
        for _,sphere in ipairs(support.spheres) do
          local ax=r.x*sphere[1]+f.x*sphere[2]+u.x*sphere[3]
          local ay=r.y*sphere[1]+f.y*sphere[2]+u.y*sphere[3]
          local az=r.z*sphere[1]+f.z*sphere[2]+u.z*sphere[3]
          local vx=v.x+w.y*az-w.z*ay
          local vy=v.y+w.z*ax-w.x*az
          local sv=sqrt(vx*vx+vy*vy)*50
          if sv>speed then speed=sv end
        end
      end
    end
    if speed>bestSpeed then bestSpeed=speed;bestX,bestY,bestZ=p.x,p.y,p.z-.4 end
    qualified=true
  end
  if not qualified then
    local voice=owned[tostring(key or '')]
    if voice then voice.seen=clock-1 end
    return false
  end
  -- Add intermediate contacts only along longitudinal *side* edges.
  -- Pair points on the SAME lateral side of the body with compatible X and
  -- Z coordinates; never bridge left-to-right across the aircraft's nose.
  -- Both endpoints must be actual contacts, so a lifted skid stays silent.
  if #scrapeContacts>=2 then
    local originals={}
    local outerX=0
    for i,c in ipairs(scrapeContacts) do
      originals[i]=c
      outerX=max(outerX,abs(c.lx or 0))
    end
    local edges={}
    for i=1,#originals do
      local a=originals[i]
      if a.lx and abs(a.lx)>=max(.17,outerX*.58) then
        local candidate=nil
        local bestDist=math.huge
        for j=1,#originals do
          local b=originals[j]
          if i~=j and b.lx and a.lx*b.lx>0 and
              abs(a.lx-b.lx)<max(.22,outerX*.3) and
              abs((a.lz or 0)-(b.lz or 0))<.35 then
            local dy=(b.ly or 0)-(a.ly or 0)
            if dy>.40 and dy<bestDist then
              bestDist=dy;candidate=b
            end
          end
        end
        if candidate then edges[#edges+1]={a,candidate,bestDist} end
      end
    end
    table.sort(edges,function(a,b) return a[3]>b[3] end)
    local slotsLeft=SMOKE_SLOTS-#scrapeContacts
    for _,edge in ipairs(edges) do
      if slotsLeft<=0 then break end
      local a,b,dist=edge[1],edge[2],edge[3]
      local divisions=math.min(1+math.floor(dist/SMOKE_SPACING),5)
      for k=1,divisions-1 do
        if slotsLeft<=0 then break end
        local t=k/divisions
        local x=a.x+(b.x-a.x)*t
        local y=a.y+(b.y-a.y)*t
        local z=a.z+(b.z-a.z)*t
        local lx=(a.lx or 0)+((b.lx or 0)-(a.lx or 0))*t
        local ly=(a.ly or 0)+((b.ly or 0)-(a.ly or 0))*t
        local lz=(a.lz or 0)+((b.lz or 0)-(a.lz or 0))*t
        consider(x,y,z,lx,ly,lz,0,0,1,a.source==b.source and a.source or 'height')
        slotsLeft=slotsLeft-1
      end
    end
  end
  -- Contact positions are authoritative for smoke. In particular, the
  -- vehicle-centre audio fallback must NEVER become a particle source.
  -- Preserve separated samples so independent emitters don't repeatedly
  -- jump to whichever one happens to be fastest this physics tick.
  table.sort(scrapeContacts,function(a,b) return a.speed>b.speed end)
  local selected={}
  for _,c in ipairs(scrapeContacts) do
    local separate=true
    for _,old in ipairs(selected) do
      if (c.x-old.x)^2+(c.y-old.y)^2+(c.z-old.z)^2<SMOKE_SPACING^2 then
        separate=false;break
      end
    end
    if separate then
      selected[#selected+1]=c
      if #selected>=SMOKE_SLOTS then break end
    end
  end
  scrapeContacts=selected
  local ok=M.observe(key,bestX,bestY,bestZ,bestSpeed,1,false)
  if ok then
    local voice=owned[tostring(key or '')]
    if voice then
      voice.offsetX,voice.offsetY,voice.offsetZ=bestX-p.x,bestY-p.y,bestZ-p.z
      local odx,ody,odz=bestX-p.x,bestY-p.y,bestZ-p.z
      voice.contactLocal={lx=odx*r.x+ody*r.y+odz*r.z,
        ly=odx*f.x+ody*f.y+odz*f.z,lz=odx*u.x+ody*u.y+odz*u.z}
      -- Classification at the actual body contact, never at the audio fallback
      -- or the car's wheel positions. The wheel classifier verifies TerrainBlock
      -- identity and rejects coincident mesh roads and other static supports.
      local caches=voice.surfaceCaches
      local tick=math.floor(clock*10)
      for i,c in ipairs(scrapeContacts) do
        local id=c.surfaceId
        if id==nil and (c.nz or 0)>.45 then
          local cache=caches[i]
          if not cache then cache={};caches[i]=cache end
          id=wheelMaterial.resolve(cache,c.x,c.y,c.z,c.source or 'height',tick)
          c.surfacePaint=cache.paintName
        end
        c.surfaceId=id or 0
      end
      voice.surfaceId=0;voice.surfacePaint=nil
      for _,c in ipairs(scrapeContacts) do
        if c.surfaceId>0 then voice.surfaceId=c.surfaceId;voice.surfacePaint=c.surfacePaint;break end
      end
      -- Match contacts to their nearest previous emitter slot, preserving
      -- emitter identity while several contact patches scrape at once.
      -- Only real sampled contacts may emit; no centre-of-body fallback.
      voice.contacts={}
      local remaining={}
      for _,c in ipairs(scrapeContacts) do
        local dx,dy,dz=c.x-p.x,c.y-p.y,c.z-p.z
        remaining[#remaining+1]={lx=dx*r.x+dy*r.y+dz*r.z,
          ly=dx*f.x+dy*f.y+dz*f.z,lz=dx*u.x+dy*u.y+dz*u.z,
          dx=c.x-bestX,dy=c.y-bestY,dz=c.z-bestZ,
          speed=c.speed,surfaceId=c.surfaceId,surfacePaint=c.surfacePaint}
      end
      voice.contacts=remaining
      terrainSfx.observeScrape(voice.slot,scrapeContacts)
      if settings.get().scrapeSmokeEnabled and #remaining>0 then
        smokePrepare(voice)
        local nodes=voice.smokeNodes
        if nodes then
          local assigned={}
          -- First retain the slots whose old local contacts still exist.
          for _,node in ipairs(nodes) do
            local old=node.contact
            if old then
              local bestJ,bestD=nil,SMOKE_SPACING^2*4
              for j,c in ipairs(remaining) do
                if not assigned[j] then
                  local d=(c.lx-old.lx)^2+(c.ly-old.ly)^2+(c.lz-old.lz)^2
                  if d<bestD then bestD=d;bestJ=j end
                end
              end
              if bestJ then node.contact=remaining[bestJ];assigned[bestJ]=true
              else node.contact=nil end
            end
          end
          for j,c in ipairs(remaining) do
            if not assigned[j] then
              for _,node in ipairs(nodes) do
                if not node.contact then node.contact=c;assigned[j]=true;break end
              end
            end
          end
        end
      else
        for _,node in ipairs(voice.smokeNodes or {}) do node.contact=nil end
      end
      stats.smokeContacts=stats.smokeContacts+#voice.contacts
      if settings.get().scrapeSmokeEnabled then smokePrepare(voice) end
    end
    stats.bodyContacts=stats.bodyContacts+1
  end
  return ok
end

-- Presentation runs AFTER render prediction, every graphics frame, so
-- positional audio shares the same timeline as the visible vehicle body.
-- No simulation-side polling or time gate is used to reposition the emitter.
function M.presentation(key,renderPose)
  local voice=owned[tostring(key or '')]
  if not voice or not renderPose or not renderPose.pos then return end
  local p=renderPose.pos
  if voice.contactLocal and renderPose.right and renderPose.forward and renderPose.up then
    local c=voice.contactLocal
    local r,f,u=renderPose.right,renderPose.forward,renderPose.up
    voice.x=p.x+r.x*c.lx+f.x*c.ly+u.x*c.lz
    voice.y=p.y+r.y*c.lx+f.y*c.ly+u.y*c.lz
    voice.z=p.z+r.z*c.lx+f.z*c.ly+u.z*c.lz
  else
    voice.x=p.x+(voice.offsetX or 0)
    voice.y=p.y+(voice.offsetY or 0)
    voice.z=p.z+(voice.offsetZ or 0)
  end
  updatePosition(voice,false)
  smokePresent(voice,renderPose)
  if voice.slot then
    local contacts=voice.contacts
    local located=voice.fxContacts
    if not located then located={};voice.fxContacts=located end
    for i=1,6 do
      local c=contacts and contacts[i]
      if c then
        local r,f,u=renderPose.right,renderPose.forward,renderPose.up
        local point=located[i]
        if not point then point={};located[i]=point end
        if r and f and u then
          point.x=p.x+r.x*c.lx+f.x*c.ly+u.x*c.lz
          point.y=p.y+r.y*c.lx+f.y*c.ly+u.y*c.lz
          point.z=p.z+r.z*c.lx+f.z*c.ly+u.z*c.lz
        else
          point.x=voice.x+(c.dx or 0)
          point.y=voice.y+(c.dy or 0)
          point.z=voice.z+(c.dz or 0)
        end
        point.speed=c.speed;point.surfaceId=c.surfaceId
      else
        located[i]=nil
      end
    end
    surfaceDust.observeScrape('scrape'..voice.slot,located)
    terrainSfx.scrapePresentation(voice.slot,located)
  end
end

function M.remove(key)
  local v=owned[tostring(key or '')]
  if v then stop(v) end
end
function M.tick(dt,realDt)
  local step=clamp(tonumber(realDt or dt) or 0,0,.15)
  clock=clock+step
  local cfg=settings.get()
  for _,v in ipairs(pool) do
    if v.active then
      local live=(v.forced and clock<(v.previewEnd or (v.seen+1.2))) or (cfg.enabled and cfg.scrapeEnabled
        and clock-v.seen<.22 and v.speed>=cfg.scrapeThresholdMps)
      local intensity=clamp((v.speed-cfg.scrapeThresholdMps)/max(.1,cfg.scrapeFullMps-cfg.scrapeThresholdMps),0,1)
      local metalAllowed=v.surfaceId<2 or cfg.scrapeMetalOnTerrain
      local desired=live and metalAllowed and (cfg.scrapeMinVolume+(cfg.scrapeMaxVolume-cfg.scrapeMinVolume)*intensity)
        *cfg.scrapeGain*cfg.masterGain or 0
      desired=clamp(desired,0,3)
      local fade=desired>v.gain and cfg.scrapeFadeIn or cfg.scrapeFadeOut
      local delta=step*max(.1,cfg.scrapeMaxVolume*cfg.scrapeGain*cfg.masterGain)/max(.01,fade)
      v.gain=v.gain<desired and min(desired,v.gain+delta) or max(desired,v.gain-delta)
      if desired==0 and v.gain<.003 and not (live and not metalAllowed) then stop(v)
      else
        local pitch=clamp(cfg.scrapePitchMin+(cfg.scrapePitchMax-cfg.scrapePitchMin)*intensity,.35,2)
        local ok,err
        if v.object.setVolumePitchCT then
          ok,err=pcall(v.object.setVolumePitchCT,v.object,v.gain,pitch,0,0)
        else
          ok,err=pcall(function() field(v.object,'volume',v.gain);field(v.object,'pitch',pitch) end)
        end
        if not ok then fail(err);stop(v)
        end
      end
    end
  end
end
function M.preview()
  if not M.prepare() then return false,'Scrape sample missing or emitter unavailable' end
  local p=lod.distanceReference()
  if not p then return false,'Camera unavailable' end
  local key='__scrape_preview__'
  M.remove(key)
  if not start(key,p.x,p.y,p.z,settings.get().scrapeFullMps,true) then
    return false,'Scrape sample missing or emitter unavailable'
  end
  owned[key].seen=clock+1.2
  -- Preview is bounded by time, even if no vehicle updates are generated.
  owned[key].previewEnd=clock+1.2
  return true,'Preview started'
end
function M.snapshot()
  local active=0
  for _,v in ipairs(pool) do if v.active then active=active+1 end end
  local smokeActive=0
  for _,v in ipairs(pool) do if v.smokeNodes then for _,n in ipairs(v.smokeNodes) do if n.active then smokeActive=smokeActive+1 end end end end
  local surfaces={}
  for _,v in ipairs(pool) do
    if v.active and v.surfaceId and v.surfaceId>0 then
      surfaces[#surfaces+1]={slot=v.slot,surfaceId=v.surfaceId,paint=v.surfacePaint,contacts=#(v.contacts or {})}
    end
  end
  return {surfaces=surfaces,created=stats.created,active=active,observed=stats.observed,started=stats.started,smokeContacts=stats.smokeContacts,smokeActive=smokeActive,
    missing=stats.missing,errors=stats.errors,lastError=stats.lastError,bodyContacts=stats.bodyContacts,renderMoves=stats.renderMoves}
end
function M.destroy()
  for i,v in ipairs(pool) do
    stop(v)
    smokeDestroy(v)
    local ok,err=pcall(v.object.delete,v.object)
    if not ok then fail(err) end
    pool[i]=nil
  end
  ready=false;absent=false;owned={};clock=0;stats.created=0
end
return M
