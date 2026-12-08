-- Shared GTA handling ID contract. IDE handling_id identifies the handling.dat row;
-- the DFF/vehicle model identifier is independent and need not be the same.
local M={}
function M.expected(descriptor,model)
  local ide=descriptor and descriptor.ide
  local values=ide and (ide.values or ide) or nil
  local id=values and values.handling_id
  if type(id)=='string' then id=id:match('^%s*(.-)%s*$') end
  if id==nil or id=='' then id=model end
  return tostring(id or ''):upper()
end
function M.check(parsed,descriptor,model,label)
  local expected=M.expected(descriptor,model)
  local actual=parsed and tostring(parsed.name or ''):upper() or ''
  if actual~=expected then
    return false,(label or 'Handling')..' ID '..actual..' does not match IDE handling ID '..expected..' for '..tostring(model or '?')
  end
  return true
end
return M
