-- One-time replacement placement only. Supports come from the active vehicle's
-- collision owner; Terra remains authoritative for terrain and static roads.
local terra=require('envTraffic/bridge/terraEnvironment')
local poseOps=require('envTraffic/manual/geluaPose')
local M={}

function M.resolve(targetPose,supports,clearance)
  local result=poseOps.copy(targetPose)
  local pos,f,u=result.pos,result.forward,result.up
  local rx,ry,rz=f.y*u.z-f.z*u.y,f.z*u.x-f.x*u.z,f.x*u.y-f.y*u.x
  local length=math.sqrt(rx*rx+ry*ry+rz*rz)
  if length<1e-8 then return result end
  rx,ry,rz=rx/length,ry/length,rz/length
  local lift=0
  for _,s in ipairs(supports) do
    local x,y,z,radius=s.x or s[1],s.y or s[2],s.z or s[3],s.radius or s[4]
    local wx=pos.x+rx*x+f.x*y+u.x*z
    local wy=pos.y+ry*x+f.y*y+u.y*z
    local wz=pos.z+rz*x+f.z*y+u.z*z
    local queryZ=math.max(pos.z,wz)+3
    local ground=terra.getSurfaceHeightBelow(wx,wy,queryZ)
    local road=terra.getStaticGroundHeight(wx,wy,queryZ,30)
    if road and road<=wz+2.5 and (not ground or road>ground) then ground=road end
    if ground then lift=math.max(lift,ground+radius+clearance-wz) end
  end
  if lift>0 then pos.z=pos.z+lift end
  return result
end
return M
