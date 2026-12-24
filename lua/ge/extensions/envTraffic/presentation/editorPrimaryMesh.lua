local M={}
-- Aircraft fuselages may be individually owned structural meshes.
function M.primary(o)
  if not o then return nil end
  local best,rank,bestName
  for name,row in pairs(o.structuralMeshes or {}) do
    local lower=name:lower()
    local score=(lower:match('^chassis') or lower:match('^fuselage')) and 3 or (lower:match('^body') and 2 or nil)
    if score and row.mesh and not (o.detachedStructuralParts and o.detachedStructuralParts[name]) and (not rank or score>rank or (score==rank and name<bestName)) then
      best,rank,bestName=row,score,name
    end
  end
  if best then return best.mesh,best.pivot end
  return o.body,0
end
return M
