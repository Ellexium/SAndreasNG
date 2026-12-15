-- Boat-owned rigid-body collision adapter. No aircraft landing wheels, gears,
-- suspension, skid supports, wheel forensics or aircraft-specific services.
-- Only original Rockstar COL and generic EnvTraffic world collision are used.
local function makeInstance(instanceId)
  instanceId=math.floor(tonumber(instanceId) or 0)
  if instanceId<0 then error('GELua boat ID must be nonnegative') end
  local M={}
  local core=require('envTraffic/physics/geRuntime')
  local terra=require('envTraffic/bridge/terraEnvironment')
  local world=require('envTraffic/physics/staticWorldCOL')
  local continuity=require('envTraffic/physics/surfaceContinuity')
  local sounds=require('envTraffic/audio/collisionSfx')
  local scrape=require('envTraffic/audio/scrapeSfx')
  local abs,max,min,sqrt=math.abs,math.max,math.min,math.sqrt
  local body,proxy,boat
  local generation,steps,supports,worldContacts,serial=0,0,0,0,0
  local lastPose,history,lookahead=nil,{},{}
  local floorScratch={{},{},{},{}}
  local replies={}
  -- Beaching sleep only applies to dry boats touching original COL terrain.
  -- Times are accumulated across 30-Hz updates, rather than frame counts.
  local BEACH_DAMP_START=.42
  local BEACH_SLEEP_AFTER=1.45
  local BEACH_MAX_SPEED=.85   -- m/s: capture traces contain ~0.2-0.5 m/s pulses
  local BEACH_MAX_ANGULAR=.95 -- rad/s: stop low-frequency rocking, not impacts
  local function speed3(a) return sqrt(a.x*a.x+a.y*a.y+a.z*a.z) end
  local function wake()
    if not boat then return end
    boat.sleeping=false;boat.beachContactSeconds=0
    boat.beachIdleSeconds=0;boat.beachDamping=0
  end
  local GTA_DT=50/30
  local function terrain(x,y,z)
    if terra.isHole and terra.isHole(x,y) then return nil end
    return terra.getSurfaceHeightBelow(x,y,z)
  end
  local function static(x,y,z)
    return terra.getStaticGroundHeight and terra.getStaticGroundHeight(x,y,z,3) or nil
  end
  local function normalAt(x,y,h)
    local d=.22
    local a,b=terrain(x+d,y,h+.26),terrain(x-d,y,h+.26)
    local c,e=terrain(x,y+d,h+.26),terrain(x,y-d,h+.26)
    if not a or not b or not c or not e or max(abs(a-h),abs(b-h),abs(c-h),abs(e-h))>.35 then
      return 0,0,1
    end
    local nx,ny=-(a-b)/(2*d),-(c-e)/(2*d)
    local k=1/sqrt(1+nx*nx+ny*ny)
    return nx*k,ny*k,k
  end
  local function surface(st,index,lx,ly,lz,radius,wx,wy,wz)
    local bottom=wz-radius
    local h=continuity.sample(history,index,wx,wy,bottom,terrain,static,nil,nil,nil)
    if not h then
      local height=terrain(wx,wy,bottom+.65) or static(wx,wy,bottom+.65)
      if height and bottom-height>=-.55 and bottom-height<=.05 then h=height end
    end
    if not h then return nil end
    local nx,ny,nz=normalAt(wx,wy,h)
    local gap=(wz-h)*nz-radius
    if gap<-.62 or nz<.18 then return nil end
    if abs(gap)<.085 then st._worldGroundSupport={x=wx,y=wy,z=h,nx=nx,ny=ny,nz=nz,tick=steps} end
    local arm={x=wx-st.pos.x,y=wy-st.pos.y,z=wz-st.pos.z}
    local speed=core.getSpeedAt(st,arm)
    if gap<max(.7,-(speed.x*nx+speed.y*ny+speed.z*nz)*GTA_DT+.2) then
      local nextX,nextY,nextZ=wx+speed.x*GTA_DT,wy+speed.y*GTA_DT,wz+speed.z*GTA_DT
      local nextH=continuity.sample(lookahead,index,nextX,nextY,
        max(bottom,nextZ-radius),terrain,static,nil,nil,nil)
      if nextH then
        local vn=speed.x*nx+speed.y*ny+speed.z*nz
        local future=(nextZ-nextH)*nz-radius
        if future<.003 and vn<-.0001 then
          local desired=min(.02,vn+(.003-future)/GTA_DT)
          if desired>vn then
            local axis={x=nx,y=ny,z=nz}
            local mass=core.getMassAt(st,arm,axis)
            core.applyForce(st,{x=nx*(desired-vn)*mass,y=ny*(desired-vn)*mass,z=nz*(desired-vn)*mass},arm,true)
          end
        end
      end
    end
    return wx,wy,h,nx,ny,nz
  end
  local function pull()
    if not proxy or not boat then return end
    proxy.pos=boat.pos;proxy.right=boat.right;proxy.forward=boat.forward;proxy.up=boat.up
    proxy.mass=boat.mass;proxy.turnMass=boat.turnMass;proxy.centreOfMass=boat.centreOfMass
    if boat.baseHandling~=body.lastBaseHandling then
      proxy.handling=core.convertHandlingToGameUnits(boat.baseHandling)
      proxy._envHandlingId=tostring(boat.baseHandling.name):lower()
      body.lastBaseHandling=boat.baseHandling
    end
    proxy.moveSpeed.x=boat.vel.x/50;proxy.moveSpeed.y=boat.vel.y/50;proxy.moveSpeed.z=boat.vel.z/50
    proxy.turnSpeed.x=boat.angVel.x/50;proxy.turnSpeed.y=boat.angVel.y/50;proxy.turnSpeed.z=boat.angVel.z/50
  end
  local function push()
    boat.pos=proxy.pos;boat.right=proxy.right;boat.forward=proxy.forward;boat.up=proxy.up
    boat.vel.x=proxy.moveSpeed.x*50;boat.vel.y=proxy.moveSpeed.y*50;boat.vel.z=proxy.moveSpeed.z*50
    boat.angVel.x=proxy.turnSpeed.x*50;boat.angVel.y=proxy.turnSpeed.y*50;boat.angVel.z=proxy.turnSpeed.z*50
  end
  local function groundPass()
    supports=core.constrainCOLGround(proxy,body.definition.collision,floorScratch,
      {x=0,y=0,z=1},nil,GTA_DT,nil,surface)
    boat.grounded=supports>0
    if supports>0 then boat.lastCollision='ground' end
    return supports
  end
  local function scrapings()
    local samples={}
    local p,r,f,u=proxy.pos,proxy.right,proxy.forward,proxy.up
    for _,sp in ipairs(body.definition.collision.spheres or {}) do
      local lx,ly,lz,rad=sp[1],sp[2],sp[3],sp[4]
      local wx=p.x+r.x*lx+f.x*ly+u.x*lz
      local wy=p.y+r.y*lx+f.y*ly+u.y*lz
      local bottom=p.z+r.z*lx+f.z*ly+u.z*lz-rad
      local h=terrain(wx,wy,bottom+.3) or static(wx,wy,bottom+.3)
      if h and bottom-h<.09 and bottom-h>-.13 then
        samples[#samples+1]={x=wx,y=wy,z=h,lx=lx,ly=ly,lz=lz-rad}
      end
    end
    scrape.observeBody('rigid-boat-'..instanceId,proxy,max(supports,#samples),0,false,false,.92,samples)
  end
  function M.suspendForMission()
    generation=generation+1
    body.generation=body.generation+1
    serial=0;body.serial=0;replies={}
    scrape.remove('rigid-boat-'..instanceId)
  end
  function M.reset()
    scrape.remove('rigid-boat-'..instanceId)
    body,proxy,boat=nil,nil,nil
    steps,supports,worldContacts,serial=0,0,0,0
    lastPose,history,lookahead=nil,{},{}
    replies={}
  end
  function M.configure(geometry,state)
    M.reset()
    if type(geometry)~='table' or type(geometry.collision)~='table'
      or #(geometry.collision.spheres or {})==0 then
      return false,'Boat requires original Rockstar COL collision spheres'
    end
    local base=assert(state.baseHandling,'Boat base handling required')
    proxy=core.newState(core.convertHandlingToGameUnits(base),state.pos,state.forward,state.up)
    proxy.centreOfMass=state.centreOfMass;proxy.mass=state.mass;proxy.turnMass=state.turnMass
    proxy._envSlideKind='boat'
    generation=generation+1
    local def={collision=geometry.collision,dummies=geometry.dummies,halfWidth=geometry.halfWidth,
      frontExtent=geometry.frontExtent,rearExtent=geometry.rearExtent,halfHeight=geometry.halfHeight}
    body={generation=100000000+instanceId*100000+generation,serial=0,
      state=proxy,definition=def,fullCollision=geometry.collision,hullCollision=geometry.collision,
      isBoat=true,isPlane=false,isHelicopter=false,lastBaseHandling=base}
    boat=state
    return true
  end
  function M.replacementSupports()
    return body and body.definition.collision.spheres or nil
  end
  function M.bottomOffset()
    if not body then return nil end
    local lowest=math.huge
    for _,sp in ipairs(body.definition.collision.spheres) do lowest=min(lowest,sp[3]-sp[4]) end
    return lowest<math.huge and lowest
  end
  function M.preStep(dt)
    if not body then return end
    steps=steps+1
    -- Suppress small, repeated ground correction impulses once at rest.
    -- Significant inter-vehicle impulses are processed by applyResponse,
    -- which wakes the hull and resumes normal collision sampling.
    if boat.sleeping then return end
    pull();core.beginWorldDamage(proxy,false,true)
    local hits
    if steps%3==1 then
      local g=proxy._worldGroundSupport
      if g and steps-g.tick>6 then g=nil end
      hits=world.sample(proxy,body.definition.collision,lastPose,nil,g)
      lastPose=world.snapshotPose(proxy,lastPose)
    end
    core.resolveChassisContacts(proxy,hits,GTA_DT)
    groundPass()
    local rows=proxy._envWorldDamageContacts or {}
    local best,peak=nil,0
    for _,row in ipairs(rows) do
      local impulse=sqrt(row[4]*row[4]+row[5]*row[5]+row[6]*row[6])
      if impulse>peak then best,peak=row,impulse end
    end
    if best then
      require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,best[7],boat.mass)
      worldContacts=worldContacts+1
      sounds.hit('manual-boat-'..instanceId,best[1],best[2],best[3],peak,best[7],best[8]==1 and 'underside' or 'body')
    end
    push()
  end
  function M.postStep(dt)
    if not body then return end
    if boat.sleeping then return end
    pull();groundPass();scrapings();push()
    dt=max(0,min(tonumber(dt) or 0,.1))
    local input=boat.inputs or {}
    local activeInput=abs(input.throttleUp or 0)>.035 or
      abs(input.throttleDown or 0)>.035 or abs(input.yaw or 0)>.08
    local wet=(boat.debug and boat.debug.immersion or 0)>.008
    if supports<=0 or wet or activeInput then
      wake()
      return
    end
    boat.beachContactSeconds=(boat.beachContactSeconds or 0)+dt
    -- The source captures show repeated heave pulses, not physically
    -- meaningful propulsion. Dampen only after sustained dry hull contact.
    local velocity=speed3(boat.vel)
    local rotation=speed3(boat.angVel)
    local settled=velocity<BEACH_MAX_SPEED and rotation<BEACH_MAX_ANGULAR
    if settled then
      boat.beachIdleSeconds=(boat.beachIdleSeconds or 0)+dt
    else
      boat.beachIdleSeconds=max(0,(boat.beachIdleSeconds or 0)-dt*2)
    end
    local age=boat.beachIdleSeconds or 0
    local contactAge=boat.beachContactSeconds or 0
    if contactAge>BEACH_DAMP_START and age>BEACH_DAMP_START then
      local strength=min(1,(min(age,contactAge)-BEACH_DAMP_START)/.65)
      local linearFactor=math.exp(-(2+8*strength)*dt)
      local angularFactor=math.exp(-(3+11*strength)*dt)
      boat.vel.x=boat.vel.x*linearFactor;boat.vel.y=boat.vel.y*linearFactor
      boat.vel.z=boat.vel.z*linearFactor
      boat.angVel.x=boat.angVel.x*angularFactor
      boat.angVel.y=boat.angVel.y*angularFactor
      boat.angVel.z=boat.angVel.z*angularFactor
      boat.beachDamping=strength
    end
    if contactAge>=BEACH_SLEEP_AFTER and age>=BEACH_SLEEP_AFTER then
      -- Ease the remaining motion out over 0.45 s. The body remains at its
      -- integrated pose, so its final rendered position is never snapped.
      local blend=min(1,(min(contactAge,age)-BEACH_SLEEP_AFTER)/.45)
      local remain=1-blend
      boat.vel.x=boat.vel.x*remain;boat.vel.y=boat.vel.y*remain
      boat.vel.z=boat.vel.z*remain
      boat.angVel.x=boat.angVel.x*remain
      boat.angVel.y=boat.angVel.y*remain
      boat.angVel.z=boat.angVel.z*remain
      if blend>=1 then
        boat.sleeping=true
        boat.beachDamping=1
      end
    end
  end
  function M.snapshot()
    if not body then return nil end
    pull();serial=serial+1;body.serial=serial
    local g=proxy._worldGroundSupport
    if g and steps-(g.tick or 0)<=6 then
      body.groundPoint={x=g.x,y=g.y,z=g.z}
      body.groundNormal={x=g.nx,y=g.ny,z=g.nz}
    else body.groundPoint=nil;body.groundNormal=nil end
    return body
  end
  local function yawAxis(a,angle)
    local c,s=math.cos(angle),math.sin(angle)
    local x,y=a.x,a.y;a.x=c*x-s*y;a.y=s*x+c*y
  end
  function M.applyResponse(gen,receivedSerial,dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw,impacts,carrierId)
    if not body or gen~=body.generation or receivedSerial>body.serial
      or receivedSerial<body.serial-45 then return false end
    local key=tonumber(carrierId) or 0
    if receivedSerial<=(replies[key] or 0) then return false end
    replies[key]=receivedSerial
    -- Worker responses are in GTA game-frame velocity units. Wake only for
    -- meaningful motion, so microscopic solver noise cannot restart pulses.
    local impulse=sqrt(((tonumber(dvx) or 0)*50)^2+
      ((tonumber(dvy) or 0)*50)^2+((tonumber(dvz) or 0)*50)^2)
    local turnImpulse=sqrt(((tonumber(dtx) or 0)*50)^2+
      ((tonumber(dty) or 0)*50)^2+((tonumber(dtz) or 0)*50)^2)
    local correction=sqrt((tonumber(dpx) or 0)^2+
      (tonumber(dpy) or 0)^2+(tonumber(dpz) or 0)^2)
    if boat.sleeping then
      if impulse>.20 or turnImpulse>.12 or correction>.04 or abs(tonumber(dyaw) or 0)>.02 then
        wake()
      else
        return true
      end
    elseif impulse>.50 or turnImpulse>.32 or correction>.12 then
      boat.beachIdleSeconds=0
    end
    boat.vel.x=boat.vel.x+(tonumber(dvx) or 0)*50
    boat.vel.y=boat.vel.y+(tonumber(dvy) or 0)*50
    boat.vel.z=boat.vel.z+(tonumber(dvz) or 0)*50
    boat.angVel.x=max(-2,min(2,boat.angVel.x+(tonumber(dtx) or 0)*50))
    boat.angVel.y=max(-2,min(2,boat.angVel.y+(tonumber(dty) or 0)*50))
    boat.angVel.z=max(-2,min(2,boat.angVel.z+(tonumber(dtz) or 0)*50))
    boat.pos.x=boat.pos.x+(tonumber(dpx) or 0)
    boat.pos.y=boat.pos.y+(tonumber(dpy) or 0)
    boat.pos.z=boat.pos.z+(tonumber(dpz) or 0)
    if dyaw and dyaw~=0 then
      yawAxis(boat.right,dyaw);yawAxis(boat.forward,dyaw);yawAxis(boat.up,dyaw)
    end
    local best,peak=nil,0
    for _,hit in ipairs(impacts or {}) do
      local nx,ny,nz=tonumber(hit[4]),tonumber(hit[5]),tonumber(hit[6])
      if nx and ny and nz then
        local m=sqrt(nx*nx+ny*ny+nz*nz)
        if m>peak then peak=m;best=hit end
      end
    end
    if best then
      require('envTraffic/manual/geLuaRegistry').collisionDamage(instanceId,best[7],boat.mass)
      local dx,dy,dz=best[1]-boat.pos.x,best[2]-boat.pos.y,best[3]-boat.pos.z
      local height=dx*boat.up.x+dy*boat.up.y+dz*boat.up.z
      local normalDot=best[4]*boat.up.x+best[5]*boat.up.y+best[6]*boat.up.z
      local below=height<(boat.centreOfMass and boat.centreOfMass.z or 0)+.65
      sounds.hit('boat-worker-'..instanceId,best[1],best[2],best[3],peak,best[7],
        below and normalDot>peak*.42 and 'underside' or 'body')
    end
    return true
  end
  function M.getDebugCar(model)
    if not body then return nil end
    pull()
    return {id=-2000000-instanceId,vehicleModel=model,vehicleDef=body.definition,
      halfWidth=body.definition.halfWidth,frontExtent=body.definition.frontExtent,
      rearExtent=body.definition.rearExtent,state=proxy,renderPose=nil,
      ai={workerStatus='MANUAL BOAT'},_debugEntityId=instanceId,
      _debugManualBoat=true}
  end
  function M.status()
    return {enabled=body~=nil,reason=body and 'Original COL contact only' or 'not spawned',
      generation=body and body.generation,groundSupports=supports,
      worldContacts=worldContacts,contactMode='original_col_only',
      bodyGroundSupports=supports,groundedByHull=supports>0,
      sleeping=boat and boat.sleeping or false,
      beachIdleSeconds=boat and boat.beachIdleSeconds or 0,
      beachContactSeconds=boat and boat.beachContactSeconds or 0,
      fullForensics=nil}
  end
  return M
end
local singleton=makeInstance(0)
function singleton.new(instanceId)
  if not instanceId or instanceId<1 then error('GELua boat requires unique positive ID') end
  return makeInstance(instanceId)
end
return singleton
