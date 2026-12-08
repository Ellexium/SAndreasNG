-- GTA vehicles.ide wheel diameters, with the existing DAE/physics radius kept
-- as the reference in ratio mode. Corner order is FL,RL,FR,RR.
local M={}
local SCALE=0.8 -- Converter's GTA-to-BeamNG world scale.
local function valid(n)
  n=tonumber(n)
  return n and n==n and n>0 and n<10 and n~=math.huge and n~=-math.huge and n or nil
end
function M.resolve(wheels,ide,mode,count)
  local original=valid(wheels and wheels.radius)
  if not original or original<0.1 or original>1.5 then return nil,'invalid converter wheel radius' end
  local sizes=wheels and wheels.ideWheelScale or {}
  local front=valid(sizes.front) or valid(ide and ide.front_wheel_scale)
  local rear=valid(sizes.rear) or valid(ide and ide.rear_wheel_scale)
  local effective=mode or 'ide_ratio'
  if effective~='geometry' and effective~='ide_ratio' and effective~='ide_absolute' then
    return nil,'invalid wheel sizing mode '..tostring(effective)
  end
  local fr,rr=original,original
  if effective=='ide_ratio' then
    if front and rear then rr=original*(rear/front) end
  elseif effective=='ide_absolute' then
    if front and rear then fr,rr=front*SCALE*0.5,rear*SCALE*0.5 end
  end
  if fr<0.1 or fr>1.5 or rr<0.1 or rr>1.5 then
    return nil,string.format('IDE wheel sizing outside supported 0.1..1.5 m radius: front %.3f rear %.3f',fr,rr)
  end
  local radii={}
  for i=1,(count or 4) do radii[i]=(i==1 or i==3) and fr or rr end
  return {radii=radii,front=fr,rear=rr,original=original,
    mode=effective,ideFront=front,ideRear=rear,
    visualRatio=(front and rear) and (rear/front) or 1,
    hasIde=(front~=nil and rear~=nil)}
end
return M
