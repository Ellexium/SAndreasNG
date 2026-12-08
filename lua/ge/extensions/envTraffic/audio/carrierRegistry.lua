-- V183.5: authoritative IDs of invisible BeamNG audio-only carrier vehicles.
-- These are sound hosts, NOT traffic obstacles. Keep membership independent of
-- pool ownership: an idle/parked carrier remains excluded until it is deleted.
local M={}
local ids={}
local epoch=0

function M.register(id)
  id=tonumber(id)
  if not id then return false end
  if not ids[id] then ids[id]=true; epoch=epoch+1 end
  return true
end

function M.unregister(id)
  id=tonumber(id)
  if not id then return false end
  if ids[id] then ids[id]=nil; epoch=epoch+1 end
  return true
end

function M.contains(id)
  id=tonumber(id)
  return id~=nil and ids[id]==true
end

function M.epoch() return epoch end

return M
