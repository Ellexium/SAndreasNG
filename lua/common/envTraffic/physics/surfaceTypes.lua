-- One shared material vocabulary for GE wheel contacts and VE tire forces.
-- Zero means unknown supporting material and preserves baseline road handling.
local M={}
M.names={[0]='Unknown',[1]='Asphalt/concrete',[2]='Gravel',[3]='Dirt',[4]='Sand',
  [5]='Grass',[6]='Mud',[7]='Rock',[8]='Snow',[9]='Ice'}
M.gripKeys={[1]='surfaceAsphaltGrip',[2]='surfaceGravelGrip',[3]='surfaceDirtGrip',
  [4]='surfaceSandGrip',[5]='surfaceGrassGrip',[6]='surfaceMudGrip',
  [7]='surfaceRockGrip',[8]='surfaceSnowGrip',[9]='surfaceIceGrip'}
function M.classify(name)
  if type(name)~='string' then return 0 end
  name=name:lower()
  if name:find('ice',1,true) or name:find('frozen',1,true) then return 9 end
  if name:find('snow',1,true) then return 8 end
  if name:find('mud',1,true) or name:find('swamp',1,true) then return 6 end
  if name:find('sand',1,true) or name:find('beach',1,true) then return 4 end
  if name:find('gravel',1,true) or name:find('pebble',1,true) or name:find('shingle',1,true) then return 2 end
  if name:find('dirt',1,true) or name:find('soil',1,true) or name:find('earth',1,true) or name:find('dust',1,true) then return 3 end
  if name:find('grass',1,true) or name:find('turf',1,true) or name:find('moss',1,true) then return 5 end
  if name:find('rock',1,true) or name:find('stone',1,true) or name:find('cliff',1,true) then return 7 end
  if name:find('asphalt',1,true) or name:find('concrete',1,true) or name:find('pavement',1,true)
    or name:find('tarmac',1,true) or name:find('road',1,true) or name:find('cement',1,true) then return 1 end
  return 0
end
-- Only a verified surface may contribute a nonzero wheel-sinking depth.
M.sinkKeys={[1]='surfaceAsphaltSinkM',[2]='surfaceGravelSinkM',[3]='surfaceDirtSinkM',
  [4]='surfaceSandSinkM',[5]='surfaceGrassSinkM',[6]='surfaceMudSinkM',
  [7]='surfaceRockSinkM',[8]='surfaceSnowSinkM',[9]='surfaceIceSinkM'}
-- Additional hull drag relative to mud, not tire grip. Unknown and hard road retain baseline.
M.undersideDragWeights={[2]=0.20,[3]=0.35,[4]=0.70,[5]=0.35,[6]=1,[7]=0.15,[8]=0.60}
function M.allowRoadEffects(id) return id==nil or id==0 or id==1 end
return M
