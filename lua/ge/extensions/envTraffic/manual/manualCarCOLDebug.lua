-- Opt-in authored-COL geometry debug renderer. No physics/terrain queries.
local atlasSweepBridge=require('envTraffic/bridge/workerBridge')
local envelope=require('envTraffic/physics/predictiveEnvelope')
local M={}
local sphereColor,faceColor
function M.draw(pose,state,shape)
  if not (shape and pose and debugDrawer) then return end
  if not sphereColor then
    sphereColor=ColorF(0.10,1,0.86,0.16)
    faceColor=ColorF(1,0.67,0.16,0.80)
  end
  local p,r,f,u=pose.pos,pose.right,pose.forward,pose.up
  local color=sphereColor
  local v=state.moveSpeed
  local sweep=atlasSweepBridge.isAtlasSaSweepEnabled() and
    envelope.saSweepFactor(v.x,v.y,v.z,atlasSweepBridge.getAtlasSaSweepMs()*.001,
      atlasSweepBridge.getAtlasSaSweepScale(),atlasSweepBridge.getAtlasSaSweepCurve()) or 0
  local squish=atlasSweepBridge.getAtlasSaSweepSquish()
  for i=1,#shape.spheres do
    local v=shape.spheres[i]
    local x=p.x+r.x*v[1]+f.x*v[2]+u.x*v[3]
    local y=p.y+r.y*v[1]+f.y*v[2]+u.y*v[3]
    local z=p.z+r.z*v[1]+f.z*v[2]+u.z*v[3]
    if sweep>0 then
      local m=state.moveSpeed
      local sx,sy,sz=x+m.x*sweep*squish,y+m.y*sweep*squish,z+m.z*sweep*squish
      local ex,ey,ez=x+m.x*sweep,y+m.y*sweep,z+m.z*sweep
      debugDrawer:drawSphere(vec3(sx,sy,sz),v[4],color)
      if (ex-sx)^2+(ey-sy)^2+(ez-sz)^2>0.0001 then
        debugDrawer:drawSphere(vec3(ex,ey,ez),v[4],color)
        debugDrawer:drawLine(vec3(sx,sy,sz),vec3(ex,ey,ez),color,1)
      end
    else
      debugDrawer:drawSphere(vec3(x,y,z),v[4],color)
    end
  end
  color=faceColor
  for i=1,#shape.faces do
    local q=shape.faces[i]
    for edge=0,2 do
      local a=edge*3+1
      local b=((edge+1)%3)*3+1
      debugDrawer:drawLine(
        vec3(p.x+r.x*q[a]+f.x*q[a+1]+u.x*q[a+2],
          p.y+r.y*q[a]+f.y*q[a+1]+u.y*q[a+2],
          p.z+r.z*q[a]+f.z*q[a+1]+u.z*q[a+2]),
        vec3(p.x+r.x*q[b]+f.x*q[b+1]+u.x*q[b+2],
          p.y+r.y*q[b]+f.y*q[b+1]+u.y*q[b+2],
          p.z+r.z*q[b]+f.z*q[b+1]+u.z*q[b+2]),color,1)
    end
  end
end

return M
