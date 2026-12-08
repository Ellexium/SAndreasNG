local M={}
local abs,min,max,cos,sin=math.abs,math.min,math.max,math.cos,math.sin
-- VLUA-only native JBeam depenetration yaw; one budget per Atlas pose.
local ATLAS_DEPEN_YAW_LIMIT=0.012 -- per simulated body / Atlas pose
local ATLAS_DEPEN_LATERAL_MIN=0.75
function M.resolveAtlasOverlapYaw(state,nz,yawLever,invM,invI,correction,serial,gen)
  -- Roof, steep, inverted, and central hits use the old translation path.
  if nz*nz>=1-ATLAS_DEPEN_LATERAL_MIN^2 or state.up.z<=0.75 or
     abs(yawLever)>=30 or yawLever*yawLever*invI<=1e-12 then
    return correction,0
  end
  local effective=invM+yawLever*yawLever*invI
  local lambda=correction/effective
  local wanted=-lambda*yawLever*invI
  if state._atlasDepenYawSerial~=serial or state._atlasDepenYawGen~=gen then
    state._atlasDepenYawSerial=serial
    state._atlasDepenYawGen=gen
    state._atlasDepenYawUsed=0
  end
  local used=state._atlasDepenYawUsed or 0
  local available=ATLAS_DEPEN_YAW_LIMIT-abs(used)
  local actual=0
  if available>0 and wanted==wanted and (used==0 or used*wanted>=0) then
    actual=max(-available,min(available,wanted))
  end
  state._atlasDepenYawUsed=used+actual
  -- If yaw is capped, return its unspent separation into translation.
  -- This keeps the contact from becoming more deeply embedded.
  local shift=lambda*invM+(actual-wanted)*yawLever
  if actual~=0 then
    local p,r,f,u,com=state.pos,state.right,state.forward,state.up,state.centreOfMass
    local comX=p.x+r.x*com.x+f.x*com.y+u.x*com.z
    local comY=p.y+r.y*com.x+f.y*com.y+u.y*com.z
    local c,sn=cos(actual),sin(actual)
    local x,y=r.x,r.y;r.x,r.y=c*x-sn*y,sn*x+c*y
    x,y=f.x,f.y;f.x,f.y=c*x-sn*y,sn*x+c*y
    x,y=u.x,u.y;u.x,u.y=c*x-sn*y,sn*x+c*y
    p.x=comX-(r.x*com.x+f.x*com.y+u.x*com.z)
    p.y=comY-(r.y*com.x+f.y*com.y+u.y*com.z)
  end
  return shift,actual
end

return M
