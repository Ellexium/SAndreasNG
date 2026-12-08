local M={}
local sin,cos,pi=math.sin,math.cos,math.pi
local max,min,ceil=math.max,math.min,math.ceil

local function push(out,x,y,z,r)
  out[#out+1]={x,y,z,r}
end

local function fullDisc(spec)
  if spec.disc then return spec.disc end
  local out={}
  local radius,p=spec.radius,spec.pivot
  local rings=max(1,ceil(radius/max(.58,radius/9)))
  local step=radius/rings
  local sr=min(radius,.62,max(.16,step*.80,spec.thickness))
  push(out,p.x,p.y,p.z,sr)
  local last=max(0,radius-sr)
  for j=1,rings do
    local rr=last*j/rings
    local count=max(6,ceil(2*pi*rr/(sr*1.40)))
    for k=0,count-1 do
      local a=k*2*pi/count
      push(out,p.x+cos(a)*rr,p.y+sin(a)*rr,p.z,sr)
    end
  end
  spec.disc=out
  return out
end

function M.build(spec,rpm,angle,tipGrid,tipSize)
  if not spec then return {} end
  if (rpm or 0)>=.33 then return fullDisc(spec) end
  local radius,p=spec.radius,spec.pivot
  local out={}
  local count=max(4,ceil(radius/.45))
  local step=radius/count
  local sr=min(radius,.40,max(.12,step*.78,spec.thickness))
  -- The renderer rotates clockwise from above using negative sine.
  local a=-(angle or 0)
  for i=0,count-1 do
    local rr=min(radius-sr,i*step+sr)
    for k=0,1 do
      local t=a+k*pi
      push(out,p.x+cos(t)*rr,p.y+sin(t)*rr,p.z,sr)
    end
  end
  local n=max(1,min(4,math.floor((tipGrid or 2)+.5)))
  local size=max(.15,min(1.5,tipSize or .55))
  local gap=size/n
  local tipSphere=max(.07,gap*.74)
  local tipRadius=max(0,radius-size*.5-tipSphere)
  for blade=0,1 do
    local t=a+blade*pi
    local cx,cy=cos(t),sin(t)
    for ix=1,n do
      local radial=(ix-(n+1)*.5)*gap
      for iy=1,n do
        local tangent=(iy-(n+1)*.5)*gap
        for iz=1,n do
          local h=(iz-(n+1)*.5)*gap
          local length=tipRadius+radial
          push(out,p.x+cx*length-cy*tangent,p.y+cy*length+cx*tangent,p.z+h,tipSphere)
        end
      end
    end
  end
  return out
end
return M
