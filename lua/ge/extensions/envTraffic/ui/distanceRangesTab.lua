local M={}
local im=ui_imgui
local ffi=require('ffi')
local distanceRanges=require('envTraffic/diagnostics/distanceRanges')
local rangeSearch=im.ArrayChar(128)
local distancePages={}
local distancePreviousSearch=''
local DISTANCE_ROWS_PER_PAGE=8
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

-- This inventory is for auditing, not editing: variable ranges are read from
-- the current runtime snapshot. Filter by category, threshold, or source file.
function M.render(snapshot,distanceLayout,catalogSection)
  snapshot=snapshot or {}
  section('Distance range catalogue')
  im.Text('Reference: '..tostring(snapshot.effectivePlayerSource or 'native BeamNG player'))
  im.TextWrapped('Read-only, code-audited distances. Adjustable entries show live values; camera-relative presentation, audio and lighting ranges remain independent of the selected player source.')
  im.InputText('Search range / effect / module##rangeFilter',rangeSearch,128)
  local needle=ffi.string(rangeSearch):lower()
  if needle~=distancePreviousSearch then
    distancePages={}
    distancePreviousSearch=needle
  end
  local entries=distanceRanges.rows(snapshot)
  local grouped,groups,found={}, {}, {}
  for _,entry in ipairs(entries) do
    local category=entry.category or 'Other'
    if not found[category] then
      found[category]=true
      groups[#groups+1]=category
    end
    -- A category-name match reveals every threshold in that category. A
    -- threshold/source/effect match reveals only matching rows in its category.
    -- Without a search all categories coexist, exactly like the Vehicle List.
    local categoryMatches=needle~='' and category:lower():find(needle,1,true)~=nil
    local rowMatches=needle=='' or categoryMatches or
      (entry.name..' '..entry.metres..' '..entry.reference..' '..entry.meaning..' '..entry.source):lower():find(needle,1,true)
    if rowMatches then
      local rows=grouped[category]
      if not rows then rows={};grouped[category]=rows end
      rows[#rows+1]=entry
    end
  end
  table.sort(groups)
  local matching=0
  for _,rows in pairs(grouped) do matching=matching+#rows end
  im.Text(string.format('%d matching ranges / %d audited thresholds',matching,#entries))
  for _,category in ipairs(groups) do
    local rows=grouped[category]
    if rows and #rows>0 then
      if catalogSection(distanceLayout,category,category..' ('..#rows..')','Click to show thresholds',true) then
        local pageCount=math.max(1,math.ceil(#rows/DISTANCE_ROWS_PER_PAGE))
        local page=math.max(1,math.min(pageCount,distancePages[category] or 1))
        distancePages[category]=page
        local first=(page-1)*DISTANCE_ROWS_PER_PAGE+1
        local last=math.min(#rows,page*DISTANCE_ROWS_PER_PAGE)
        if pageCount>1 then
          if page>1 and im.SmallButton('Previous##rangePrev_'..category) then
            page=page-1
          end
          if page>1 then im.SameLine() end
          if page<pageCount and im.SmallButton('Next##rangeNext_'..category) then
            page=page+1
          end
          if page~=distancePages[category] then
            distancePages[category]=page
            first=(page-1)*DISTANCE_ROWS_PER_PAGE+1
            last=math.min(#rows,page*DISTANCE_ROWS_PER_PAGE)
          end
        end
        im.Text(string.format('Showing %d-%d of %d ranges  |  Page %d/%d',
          first,last,#rows,page,pageCount))
        -- Never enable TableFlags_ScrollX without an explicit outer size:
        -- its implicit height consumes the rest of the EnvTraffic window and
        -- visually traps all subsequent category headers underneath it.
        -- The Vehicle List uses the same naturally-sized BeginTable call.
        local tableOK=type(im.BeginTable)=='function' and type(im.EndTable)=='function'
          and type(im.TableNextRow)=='function' and type(im.TableSetColumnIndex)=='function'
        local opened=tableOK and im.BeginTable('envtc_distance_range_'..category,5) or false
        if opened and type(im.TableSetupColumn)=='function' and type(im.TableHeadersRow)=='function' then
          for _,label in ipairs({'Feature','Metres','Reference','Effect','Source file'}) do
            im.TableSetupColumn(label)
          end
          im.TableHeadersRow()
        end
        for i=first,last do
          local entry=rows[i]
          if opened then im.TableNextRow();im.TableSetColumnIndex(0) end
          im.TextUnformatted(entry.name)
          if opened then im.TableSetColumnIndex(1) else im.SameLine() end
          im.TextUnformatted(entry.metres)
          if opened then im.TableSetColumnIndex(2) else im.SameLine() end
          im.TextUnformatted(entry.reference)
          if opened then im.TableSetColumnIndex(3) else im.SameLine() end
          im.TextUnformatted(entry.meaning)
          if opened then im.TableSetColumnIndex(4) else im.SameLine() end
          im.TextUnformatted(entry.source)
        end
        if opened then im.EndTable() end
      end
    end
  end
  if matching==0 then im.TextUnformatted('No matching distance ranges.') end
end

return M
