-- Terra V003: contact-plane evidence from native static-world rays.
-- Generic geometric reconstruction; no COL spheres, impulses, ground ownership,
-- vehicle motion, or physics response. Returns scalar tuples to minimize garbage.
local M={}
local abs,sqrt,sin,cos=math.abs,math.sqrt,math.sin,math.cos
local queries=require('terra/world/queries')
local function cast(ox,oy,oz,dx,dy,dz,reach)
  return queries.castStaticRay(ox,oy,oz,dx,dy,dz,reach)
end
function M.reconstructContactNormal(ox,oy,oz,dx,dy,dz,distance,reach)
  local horizontal=sqrt(dx*dx+dy*dy)
  local tx,ty,tz
  if horizontal>1e-5 then tx,ty,tz=-dy/horizontal,dx/horizontal,0
  else tx,ty,tz=1,0,0 end
  local ux,uy,uz=dy*tz-dz*ty,dz*tx-dx*tz,dx*ty-dy*tx
  local gap=.14
  local hx,hy,hz=ox+dx*distance,oy+dy*distance,oz+dz*distance
  -- Lateral companion. Try both sides before rejecting thin edges.
  local lateral=cast(ox+tx*gap,oy+ty*gap,oz+tz*gap,dx,dy,dz,reach)
  local side=1
  if not lateral or abs(lateral-distance)>.65 then
    lateral=cast(ox-tx*gap,oy-ty*gap,oz-tz*gap,dx,dy,dz,reach)
    side=-1
  end
  local ax,ay,az
  if lateral and abs(lateral-distance)<=.65 then
    ax,ay,az=tx*gap*side+dx*(lateral-distance),
             ty*gap*side+dy*(lateral-distance),
             tz*gap*side+dz*(lateral-distance)
  else
    -- Thin poles: obtain a *second actual ray hit* via a small fan.
    local c,s=cos(.14),sin(.14)
    for sign=1,-1,-2 do
      local fx,fy,fz=dx*c+tx*s*sign,dy*c+ty*s*sign,dz*c+tz*s*sign
      local fd=cast(ox,oy,oz,fx,fy,fz,reach)
      if fd and abs(fd-distance)<.42 then
        ax,ay,az=fx*fd-dx*distance,fy*fd-dy*distance,fz*fd-dz*distance
        break
      end
    end
    if not ax then return nil,'insufficient_hits_for_normal' end
  end
  local al=sqrt(ax*ax+ay*ay+az*az)
  if al<.02 then return nil,'degenerate_lateral_baseline' end
  -- Normal's other independent tangent sample. Unlike the old version,
  -- this companion is not discarded for a large world-Z normal.
  local vertical=cast(ox+ux*gap,oy+uy*gap,oz+uz*gap,dx,dy,dz,reach)
  local otherSide=1
  if not vertical or abs(vertical-distance)>.65 then
    vertical=cast(ox-ux*gap,oy-uy*gap,oz-uz*gap,dx,dy,dz,reach)
    otherSide=-1
  end
  local bx,by,bz
  local source='two_axis'
  if vertical and abs(vertical-distance)<=.65 then
    bx,by,bz=ux*gap*otherSide+dx*(vertical-distance),
             uy*gap*otherSide+dy*(vertical-distance),
             uz*gap*otherSide+dz*(vertical-distance)
  else
    -- One-axis reconstruction is lower confidence, but retains genuine
    -- thin vertical geometry when the second parallel ray misses entirely.
    -- This is ONLY used with a confirmed lateral hit, not one ray alone.
    bx,by,bz=ux,uy,uz
    source='one_axis'
  end
  local cx,cy,cz=ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx
  local length=sqrt(cx*cx+cy*cy+cz*cz)
  if length<.01 then return nil,'degenerate_normal' end
  local nx,ny,nz=cx/length,cy/length,cz/length
  local facing=nx*dx+ny*dy+nz*dz
  if facing>0 then nx,ny,nz=-nx,-ny,-nz;facing=-facing end
  if facing>-.045 then return nil,'grazing_or_uncertain_normal',nx,ny,nz,source end
  return nx,ny,nz,hx,hy,hz,source
end


return M
