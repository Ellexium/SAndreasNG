-- DynamicDecalMgr-based manual tire trails. Rendering only; no tire forces or VLua jobs.
local M={}
local settings=require('envTraffic/config/skidmarkSettings')
local lod=require('envTraffic/presentation/lod')
local views={}
local surfaces=require('envTraffic/physics/surfaceTypes')
local sqrt,abs,max,min,floor,cos,sin=math.sqrt,math.abs,math.max,math.min,math.floor,math.cos,math.sin
local texture='art/decals/envtraffic/skid_tire.png'
local marks,head,count={},0,0
local anchors={}
local pool,poolSize={},0
local elapsed=0
local palette,paletteOpacity={},-1
local distancePalette,distancePaletteOpacity={},-1
local totals={created=0,submitted=0,dropped=0}
local lastContact
local rendererValidated,rendererError=false,nil
local function wheelKey(owner,index)
  return tostring(tonumber(owner) or 0)..':'..tostring(index)
end
local function clearAnchors(owner)
  if owner==nil then
    for key in pairs(anchors) do anchors[key]=nil end
  else
    local prefix=tostring(tonumber(owner) or 0)..':'
    for key in pairs(anchors) do
      if key:sub(1,#prefix)==prefix then anchors[key]=nil end
    end
  end
end
function M.resetAnchors(owner) clearAnchors(owner) end
function M.clear()
  marks,head,count={},0,0
  pool,poolSize={},0
  clearAnchors()
  lastContact=nil
  rendererValidated,rendererError=false,nil
  totals.created,totals.submitted,totals.dropped=0,0,0
end
local function put(ax,ay,az,bx,by,bz,width,intensity)
  local dx,dy=bx-ax,by-ay
  local len=sqrt(dx*dx+dy*dy)
  if len<0.005 then return end
  local cap=settings.get().maxSegments
  head=(head%cap)+1
  local mark=marks[head] or {}
  mark.x=(ax+bx)*0.5;mark.y=(ay+by)*0.5;mark.z=(az+bz)*0.5+0.025
  mark.dx=dx/len;mark.dy=dy/len;mark.length=len
  mark.width=width;mark.intensity=min(1,max(0,intensity));mark.time=elapsed
  marks[head]=mark
  count=min(count+1,cap)
  totals.created=totals.created+1
end
function M.selectSlip(state,c,i,cfg)
  if not (c and c.hit and c.point and c.contactSpeed and c.normal and c.normal.z>0.45) or not surfaces.allowRoadEffects(c.surfaceId) then return 0 end
  local h=state.handling
  if not (h and h.flags and state.forward and state.right) then return 0 end
  local mode=state.wheelStates and state.wheelStates[i] or 0
  if mode==0 then return 0 end
  local rear=i==2 or i==4
  local angle=rear and (state.rearSteerEffectiveAngle or 0)
    or (state.effectiveSteerAngle or state.steerAngle or 0)
  local cs,sn=cos(angle),sin(angle)
  local v=c.contactSpeed
  local f=v.x*state.forward.x+v.y*state.forward.y+v.z*state.forward.z
  local r=v.x*state.right.x+v.y*state.right.y+v.z*state.right.z
  local forward=(f*cs-r*sn)*50
  local lateral=abs((f*sn+r*cs)*50)
  local slip=0
  if cfg.lockup and mode==3 then
    slip=max(slip,sqrt(forward*forward+lateral*lateral))
  end
  if cfg.lateral then slip=max(slip,lateral) end
  if cfg.wheelspin and mode==1 then
    local tread=state.wheelTreadSpeeds and state.wheelTreadSpeeds[i] or forward
    slip=max(slip,abs(tread-forward))
  end
  return slip
end
local function extendTrail(id,x,y,z,width,intensity,cfg)
  local prev=anchors[id]
  if prev then
    local dx,dy,dz=x-prev.x,y-prev.y,z-prev.z
    local len=sqrt(dx*dx+dy*dy)
    if len>cfg.maxGapM or abs(dz)>0.7 then
      totals.dropped=totals.dropped+1
      anchors[id]={x=x,y=y,z=z}
    elseif len>=cfg.spacingM then
      local n=min(32,floor(len/cfg.spacingM))
      local ax,ay,az=prev.x,prev.y,prev.z
      for j=1,n do
        local t=min(1,j*cfg.spacingM/len)
        local bx,by,bz=prev.x+dx*t,prev.y+dy*t,prev.z+dz*t
        put(ax,ay,az,bx,by,bz,width,intensity)
        ax,ay,az=bx,by,bz
      end
      anchors[id]={x=ax,y=ay,z=az}
    end
  else
    anchors[id]={x=x,y=y,z=z}
  end
end
function M.observe(state,contacts,wheelWidths,dualRearOffsets,owner)
  local cfg=settings.get()
  if not cfg.enabled or not (cfg.lockup or cfg.lateral or cfg.wheelspin) or not state then
    clearAnchors(owner);return
  end
  local denom=max(0.01,cfg.fullSlipMps-cfg.minSlipMps)
  for i=1,4 do
    local c=contacts and contacts[i]
    if c and c.hit and c.point and c.normal and c.normal.z>0.45 then
      if not lastContact then lastContact={} end
      lastContact.x,lastContact.y,lastContact.z=c.point.x,c.point.y,c.point.z
    end
    local innerId=(i==2 and 5) or (i==4 and 6) or nil
    local slip=M.selectSlip(state,c,i,cfg)
    if slip<cfg.minSlipMps then
      anchors[wheelKey(owner,i)]=nil
      if innerId then anchors[wheelKey(owner,innerId)]=nil end
    else
      local p=c.point
      local intensity=min(1,max(0,(slip-cfg.minSlipMps)/denom))
      local entry=wheelWidths and wheelWidths[i]
      local w=type(entry)=='table' and (entry.width or entry.tireWidth) or entry
      w=max(0.08,min(0.7,tonumber(w) or 0.24))*cfg.widthScale
      extendTrail(wheelKey(owner,i),p.x,p.y,p.z,w,intensity,cfg)
      if innerId then
        local inward=dualRearOffsets and dualRearOffsets[i]
        if inward then
          local dx,dy=state.right.x*inward,state.right.y*inward
          local n=c.normal
          local dz=-(n.x*dx+n.y*dy)/n.z
          extendTrail(wheelKey(owner,innerId),p.x+dx,p.y+dy,p.z+dz,w,intensity,cfg)
        else
          anchors[wheelKey(owner,innerId)]=nil
        end
      end
    end
  end
end
function M.tick(dt)
  local t=tonumber(dt) or 0
  elapsed=elapsed+max(0,min(t,0.2))
  settings.tick(t)
end
local function colors(opacity)
  if opacity==paletteOpacity then return end
  paletteOpacity=opacity
  for i=1,16 do palette[i]=ColorF(0.025,0.025,0.025,opacity*(0.24+0.76*i/16)) end
end
local function distanceColors(opacity)
  if opacity==distancePaletteOpacity then return end
  distancePaletteOpacity=opacity
  for i=1,64 do distancePalette[i]=ColorF(0.025,0.025,0.025,opacity*i/64) end
end
-- Shared decals cannot use a primary-camera fade in split-screen.
local function splitDistanceSquared(m,fadeStartSq)
  if not views.complete then return 0 end
  local nearest=math.huge
  for i=1,views.count do
    local p=views[i].pos
    local dx,dy=m.x-p.x,m.y-p.y
    local d=dx*dx+dy*dy
    if d<=fadeStartSq then return d end
    if d<nearest then nearest=d end
  end
  return nearest
end
local function ensureSlot(i)
  if i<=poolSize then return end
  pool[i]={texture=texture,position=vec3(0,0,0),forwardVec=vec3(0,1,0),
    scale=vec3(0.22,0.2,settings.get().projectionDepthM),color=ColorF(0.03,0.03,0.03,0.6),
    fadeStart=85,fadeEnd=110}
  poolSize=i
end
function M.onPreRender()
  local cfg=settings.get()
  if not cfg.enabled or count==0 or cfg.opacity<=0 or rendererError then return end
  totals.submitted=0
  local mgr=Engine and Engine.Render and Engine.Render.DynamicDecalMgr
  if not (mgr and mgr.addDecals and vec3 and ColorF) then return end
  lod.collectCameras(views)
  colors(cfg.opacity)
  local radius=cfg.drawDistanceM
  local radius2=radius*radius
  local fadeStart=radius*0.82
  local fadeStartSq=fadeStart*fadeStart
  local split=views.split
  -- Keep the native fade outside the playable range while Lua owns split admission.
  local nativeStart,nativeEnd=fadeStart,radius
  if split then nativeStart,nativeEnd=1000000,2000000 end
  local idx=0
  local ageFade=min(10,cfg.lifetimeS*0.3)
  for i=1,count do
    local m=marks[i]
    if m then
      local age=elapsed-m.time
      if age>=0 and age<cfg.lifetimeS then
        local distanceSq=split and splitDistanceSquared(m,fadeStartSq)
        local admitted
        if split then admitted=distanceSq<radius2
        else admitted=lod.withinCameraDistance(views,m.x,m.y,nil,radius2) end
        if admitted then
          local fade=age>cfg.lifetimeS-ageFade and (cfg.lifetimeS-age)/ageFade or 1
          local level=max(1,min(16,floor((0.2+0.8*m.intensity)*fade*16+0.5)))
          local color=palette[level]
          if split and distanceSq>fadeStartSq then
            local distanceFade=(radius-sqrt(distanceSq))/(radius-fadeStart)
            local distanceLevel=floor((0.24+0.76*level/16)*distanceFade*64+0.5)
            if distanceLevel>0 then
              distanceColors(cfg.opacity)
              color=distancePalette[distanceLevel]
            else color=nil end
          end
          if color then
            idx=idx+1;ensureSlot(idx)
            local e=pool[idx]
            e.position:set(m.x,m.y,m.z)
            e.forwardVec:set(m.dx,m.dy,0)
            e.scale:set(m.width,m.length,cfg.projectionDepthM)
            e.fadeStart,e.fadeEnd=nativeStart,nativeEnd
            e.color=color
          end
        end
      end
    end
  end
  if idx>0 then
    if not rendererValidated then
      local ok,err=pcall(mgr.addDecals,pool,idx)
      if not ok then rendererError=tostring(err);return end
      rendererValidated=true
    else
      mgr.addDecals(pool,idx)
    end
    totals.submitted=idx
  end
end
function M.preview()
  if not lastContact then return false,'No grounded manual wheel contact yet' end
  local p=lastContact
  for i=0,9 do
    local y=p.y+0.11*i
    put(p.x,p.y+0.11*(i-1),p.z,p.x,y,p.z,0.25,0.9)
  end
  return true
end
function M.snapshot()
  local s={segments=count,created=totals.created,visible=totals.submitted,
    dropped=totals.dropped,renderer=Engine and Engine.Render and (not not Engine.Render.DynamicDecalMgr),
    validated=rendererValidated,lastError=rendererError}
  return s
end
return M
