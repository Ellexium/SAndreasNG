-- GELua car collision packets and ordered worker responses.
-- World/physics own the chassis state; this module owns cross-VM transaction identity.
local capture=require('envTraffic/diagnostics/manualCollisionCapture')
local M={}
function M.new(id,physicsHz)
  local generation,serial,replySerial,hits=0,0,0,0
  local latencyMs=nil
  local sentTicks={}
  local packet={}
  local owner={}
  function owner.restart(resetHits)
    generation=generation+1
    serial,replySerial=0,0
    sentTicks={}
    latencyMs=nil
    if resetHits then hits=0 end
  end
  function owner.generation() return generation end
  function owner.hits() return hits end
  function owner.latencyMs() return latencyMs end
  function owner.packet(state,pose,definition,contacts,tick,debug)
    serial=serial+1
    packet.entityId=id
    packet.generation=id*100000+generation
    packet.serial=serial
    if debug then
      local slot=(serial-1)%64+1
      local sent=sentTicks[slot]
      if not sent then sent={};sentTicks[slot]=sent end
      sent.serial=serial
      sent.tick=tick
    end
    packet.sleeping=state._envStableRestAsleep==true
    packet.state=state
    packet.visualPose=pose
    packet.definition=definition
    packet.pairOnlyContacts=contacts
    local count,point,normal=0,nil,nil
    for i=1,4 do
      local c=contacts[i]
      if c and c.hit then
        count=count+1
        if not point then point,normal=c.point,c.normal end
      end
    end
    packet.wheelSupport=count
    packet.groundPoint=point
    packet.groundNormal=normal
    return packet
  end
  function owner.apply(expectedGeneration,responseSerial,state,tick,debug,
    dvx,dvy,dvz,dtx,dty,dtz,dpx,dpy,dpz,dyaw)
    if expectedGeneration~=id*100000+generation or responseSerial<=replySerial or
      responseSerial>serial then return false end
    replySerial=responseSerial
    if debug then
      local sent=sentTicks[(responseSerial-1)%64+1]
      if sent and sent.serial==responseSerial then
        latencyMs=math.max(0,tick-sent.tick)*(1000/physicsHz)
      end
    end
    local prior=capture.active() and capture.stateRow(state) or nil
    if prior then
      capture.event('worker_collision_reply',{
        generation=expectedGeneration,serial=responseSerial,
        deltaVelocityMps={dvx*50,dvy*50,dvz*50},
        deltaAngularRadS={dtx*50,dty*50,dtz*50},
        deltaPositionM={dpx,dpy,dpz},deltaOrientationYawRad=dyaw or 0,
        before=prior})
    end
    local v,t,p=state.moveSpeed,state.turnSpeed,state.pos
    v.x=v.x+dvx;v.y=v.y+dvy;v.z=v.z+dvz
    t.x=t.x+dtx;t.y=t.y+dty;t.z=t.z+dtz
    p.x=p.x+dpx;p.y=p.y+dpy;p.z=p.z+dpz
    if dyaw and dyaw~=0 then
      local c,sn=math.cos(dyaw),math.sin(dyaw)
      local right,forward,up=state.right,state.forward,state.up
      local x,y=right.x,right.y;right.x,right.y=c*x-sn*y,sn*x+c*y
      x,y=forward.x,forward.y;forward.x,forward.y=c*x-sn*y,sn*x+c*y
      x,y=up.x,up.y;up.x,up.y=c*x-sn*y,sn*x+c*y
    end
    hits=hits+1
    if prior then
      capture.event('worker_collision_applied',{
        generation=expectedGeneration,serial=responseSerial,
        before=prior,after=capture.stateRow(state)})
    end
    return true
  end
  return owner
end
return M
