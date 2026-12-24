-- Settings only. No UI-owned simulation or per-frame physics.
local M={}
local im=ui_imgui
local settings=require('envTraffic/config/licensePlateSwingSettings')
local fields={
  {'gravity','Gravity multiplier','x',0,3},
  {'mass','Plate mass','kg',0.05,3},
  {'inertia','Inertia multiplier (slower swing)','x',0.5,12},
  {'damping','Hinge damping','N m s',0,0.25},
  {'friction','Dry hinge friction','N m',0,0.04},
  {'aerodynamicDrag','Normal aerodynamic drag coefficient','Cd',0,3},
  {'windExposure','Relative airflow exposure','x',0,1},
  {'pivotAcceleration','Acceleration/braking response','x',0,3},
  {'maxAngle','Travel limit each direction','degrees',45,179},
  {'maxSpeed','Maximum angular speed','rad/s',1,30},
}
local pointers={front={},rear={}}
for _,side in ipairs({'front','rear'}) do
  for _,item in ipairs(fields) do pointers[side][item[1]]=im.FloatPtr(0) end
end
local errorText
function M.render()
  im.TextWrapped('Each plate is a top-hinged pendulum with a moving pivot, gravity, inertia, friction and flat-plate airflow. Front and rear tune independently; changes save automatically.')
  im.TextWrapped('The plate swings through vertical without a stop. Its travel limit only prevents extreme rotation. Lights remain attached to the non-swinging plate transform.')
  local cfg=settings.get()
  for _,side in ipairs({'front','rear'}) do
    im.Separator()
    im.TextUnformatted(side=='front' and 'Front license plate' or 'Rear license plate')
    for _,item in ipairs(fields) do
      local key,label,unit,lo,hi=item[1],item[2],item[3],item[4],item[5]
      local p=pointers[side][key]
      p[0]=cfg[side][key]
      if im.SliderFloat(label..' ('..unit..')##pendulum_'..side..'_'..key,p,lo,hi,'%.4f') then
        local ok,err=settings.set(side,key,p[0])
        if ok then errorText=nil else errorText=err end
      end
    end
    if im.Button('Reset '..side..' defaults##pendulum_reset_'..side) then
      local ok,err=settings.reset(side)
      if ok then errorText=nil else errorText=err end
    end
  end
  if errorText then im.TextUnformatted('Save error: '..errorText) end
end
return M
