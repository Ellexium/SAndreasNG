-- Shared aircraft sphere-ground acquisition and high-speed landing lookahead.
-- Each instance owns independent surface history, scratch and damage state.
local surfaceContinuity=require('envTraffic/physics/surfaceContinuity')
local abs,max,min=math.abs,math.max,math.min
local GTA_DT=50/30
local M={}

function M.new(ctx)
  local arm={x=0,y=0,z=0}
  local speed={x=0,y=0,z=0}
  local axis={x=0,y=0,z=0}
  local force={x=0,y=0,z=0}
  local core=ctx.core
  local terrainHeight,staticHeight=ctx.terrainHeight,ctx.staticHeight
  local normalAt=ctx.normalAt
  local damage=ctx.damage
  return function(st,quadrant,lx,ly,lz,radius,wx,wy,wz)
    local bottom=wz-radius
    local height=surfaceContinuity.sample(ctx.histories,quadrant,
      wx,wy,bottom,terrainHeight,staticHeight,nil,nil,nil)
    if not height then
      -- Bounded recovery of an already penetrated runway, not new support.
      local start=bottom+.65
      local candidate=terrainHeight(wx,wy,start)
      if not candidate then candidate=staticHeight(wx,wy,start) end
      if candidate and bottom-candidate>=-.55 and bottom-candidate<=.05 then
        height=candidate
      end
    end
    if not height then return nil end
    local nx,ny,nz=normalAt(wx,wy,height,terrainHeight)
    if (wz-height)*nz-radius<-.62 or nz<.18 then return nil end
    local gap=(wz-height)*nz-radius
    if abs(gap)<.085 then
      st._worldGroundSupport={x=wx,y=wy,z=height,nx=nx,ny=ny,nz=nz,tick=ctx.steps}
    end
    arm.x,arm.y,arm.z=wx-st.pos.x,wy-st.pos.y,wz-st.pos.z
    core.getSpeedAt(st,arm,speed)
    local vn=speed.x*nx+speed.y*ny+speed.z*nz
    if damage then
      damage.observe(ctx.flight,st,core,ctx.steps,lx,ly,lz,wx,wy,wz,radius,
        wx,wy,height,nx,ny,nz,'authored_aircraft_ground_point',max(0,-vn*50))
    end
    if gap<max(.7,-vn*GTA_DT+.2) then
      local nextX,nextY=wx+speed.x*GTA_DT,wy+speed.y*GTA_DT
      local nextZ=wz+speed.z*GTA_DT
      local nextHeight=surfaceContinuity.sample(ctx.lookahead,quadrant,nextX,nextY,
        max(bottom,nextZ-radius),terrainHeight,staticHeight,nil,nil,nil)
      if nextHeight then
        local futureGap=(nextZ-nextHeight)*nz-radius
        if futureGap<.003 and vn<-.0001 then
          local desired=min(.02,vn+(.003-futureGap)/GTA_DT)
          if desired>vn then
            axis.x,axis.y,axis.z=nx,ny,nz
            local mass=core.getMassAt(st,arm,axis)
            force.x,force.y,force.z=nx*(desired-vn)*mass,
              ny*(desired-vn)*mass,nz*(desired-vn)*mass
            core.applyForce(st,force,arm,true)
          end
        end
      end
    end
    return wx,wy,height,nx,ny,nz
  end
end
return M
