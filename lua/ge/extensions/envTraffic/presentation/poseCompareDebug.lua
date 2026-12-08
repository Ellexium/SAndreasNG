-- V258: debug-only comparison between authoritative COL/physics pose and
-- actual presented rigid chassis pose. Never samples or mutates simulation.
local M={}
local physical,rendered,offset,physicalDot,renderedDot,background
local function initColors()
  if physical then return end
  physical=ColorF(0.02,0.9,1,0.95)
  rendered=ColorF(1,0.22,0.78,0.95)
  offset=ColorF(1,0.85,0.09,0.96)
  physicalDot=ColorF(0.02,0.9,1,1)
  renderedDot=ColorF(1,0.22,0.78,1)
  background=ColorI(0,0,0,220)
end
local function p3(p,x,y,z)
  return vec3(p.pos.x+p.right.x*x+p.forward.x*y+p.up.x*z,
    p.pos.y+p.right.y*x+p.forward.y*y+p.up.y*z,
    p.pos.z+p.right.z*x+p.forward.z*y+p.up.z*z)
end
local function frame(p,width,front,rear,height,col)
  local z=height*0.40
  local a=p3(p,-width,front,z)
  local b=p3(p,width,front,z)
  local c=p3(p,width,-rear,z)
  local d=p3(p,-width,-rear,z)
  debugDrawer:drawLine(a,b,col,2)
  debugDrawer:drawLine(b,c,col,2)
  debugDrawer:drawLine(c,d,col,2)
  debugDrawer:drawLine(d,a,col,2)
  local tip=p3(p,0,front+0.45,z)
  debugDrawer:drawLine(p3(p,0,front,z),tip,col,2)
end
function M.draw(physics,visual,halfWidth,front,rear,height,label,packetAgeMs,replyMs,raw)
  if not debugDrawer or not (physics and physics.pos and physics.forward
    and visual and visual.pos and visual.forward) then return end
  initColors()
  local w=halfWidth or 0.85
  local fw=front or 2
  local bw=rear or 2
  local h=height or 0.9
  frame(physics,w,fw,bw,h,physical)
  frame(visual,w,fw,bw,h,rendered)
  local a,b=physics.pos,visual.pos
  local dx,dy,dz=b.x-a.x,b.y-a.y,b.z-a.z
  local delta=math.sqrt(dx*dx+dy*dy+dz*dz)
  if delta>0.001 then
    debugDrawer:drawLine(vec3(a.x,a.y,a.z+h*0.4),vec3(b.x,b.y,b.z+h*0.4),offset,3)
  end
  debugDrawer:drawSphere(vec3(a.x,a.y,a.z+h*0.4),0.07,physicalDot)
  if delta>0.01 then debugDrawer:drawSphere(vec3(b.x,b.y,b.z+h*0.4),0.07,renderedDot) end
  local fa,fb=physics.forward,visual.forward
  local dot=fa.x*fb.x+fa.y*fb.y
  local cross=fa.x*fb.y-fa.y*fb.x
  local yaw=math.deg(math.atan2(cross,dot))
  local age=packetAgeMs and string.format(label=='MANUAL' and ' tick %.0fms' or ' pkt %.0fms',packetAgeMs) or ''
  local reply=replyMs and string.format(' reply ~%.0fms',replyMs) or ''
  local msg=string.format('%s | %s | pose gap %.3fm yaw %+0.1f deg%s%s',
    tostring(label or 'vehicle'),raw and 'RAW' or 'PREDICTED',delta,yaw,age,reply)
  local where=vec3(a.x,a.y,a.z+2.75)
  if debugDrawer.drawTextAdvanced then
    debugDrawer:drawTextAdvanced(where,String(' '..msg..' '),offset,true,false,background)
  elseif debugDrawer.drawText then
    debugDrawer:drawText(where,msg,offset)
  end
end
return M
