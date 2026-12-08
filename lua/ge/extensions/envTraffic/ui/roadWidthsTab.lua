local M={}
local im=ui_imgui
local roadStretchMeters = im.IntPtr(300)
local roadNearbyMeters = im.IntPtr(200)
local roadWidthLimit = im.FloatPtr(6.0)
local roadWidthMessage='Open this tab, index the ambient-navigable roads, then select a stretch.'
local roadWidthPage=1
local roadWidthLastEdge=nil
local ROAD_WIDTH_ROWS_PER_PAGE=14
local function section(name)
  im.Separator()
  im.TextUnformatted(name)
end

function M.render()
  section('Navigable road width viewer (read only)')
  im.TextWrapped('Maps ALL BeamNG navigation links, including roads EnvTraffic cannot spawn on. Width at each end = 2 x node radius. This is graph width, not measured pavement or shoulder clearance.')
  local r=envTraffic.saRoadWidthsSnapshot()
  if im.Button(r.ready and 'Navigation indexed' or 'Index navigable roads') then
    local ok,err=envTraffic.saRoadWidthsLoad()
    roadWidthMessage=ok and 'Navigation links cached; select a road to inspect.' or ('Index failed: '..tostring(err))
    r=envTraffic.saRoadWidthsSnapshot()
  end
  im.TextUnformatted(string.format('Navigation graph: %d links | ambient eligible: %d | filtered out: %d',r.graphEdges or 0,r.edges or 0,r.filteredEdges or 0))
  if r.spawnIndexReady then
    im.Text(string.format('Spawner indexed %d / viewer eligible %d | %s',
      r.spawnIndexedEdges or 0,r.edges or 0,
      r.spawnIndexMatches and 'MATCH' or 'MISMATCH (rebuild fleet/map)'))
  else
    im.TextUnformatted('Spawner road index not built: start an ambient fleet to compare.')
  end
  im.Text(string.format('Filtered: private %d | low drivability %d | narrow %d | length %d | degenerate %d | single-sided graph entries %d',
    r.filteredPrivate or 0,r.filteredDrive or 0,r.filteredWidth or 0,r.filteredLength or 0,r.ignoredDegenerate or 0,r.oneWayOnly or 0))
  im.Text(string.format('Road purpose: redundant %d | parking %d | terminal %d | directed detour rules %d',r.filteredRedundant or 0,r.filteredParking or 0,r.filteredTerminal or 0,r.detourRules or 0))
  im.Text(string.format('V200 SIGNALS: %d active | graph junction candidates %d | geometric crossings %d | unsignaled splits %d | grade-separated crossings %d',
    r.junctionSignals or 0,r.junctionNodeCandidates or 0,r.junctionCrossingCandidates or 0,
    r.junctionNonConflicting or 0,r.junctionGradeSeparated or 0))
  im.TextWrapped('Signal markers: BLUE center; GREEN/RED actual timed approach groups; small AMBER = non-conflicting split; GREY = grade-separated crossing (no signal). Synthetic crossings halfway along graph links are controlled by the AI too.')
  im.Text(string.format('Road directions (nav oneWay flag): %d one-way | %d two-way',r.oneWayEdges or 0,r.twoWayEdges or 0))
  if im.Button(r.all and '[X] SHOW ENTIRE NAVIGATION GRAPH' or '[ ] SHOW ENTIRE NAVIGATION GRAPH') then
    local ok,err=envTraffic.saRoadWidthsSetAll(not r.all)
    roadWidthMessage=ok and (r.all and 'Full-map overlay disabled.' or 'All nav graph links drawn, including rejected ambient spawn roads.') or tostring(err)
    r=envTraffic.saRoadWidthsSnapshot()
  end
  im.TextWrapped('Centerlines: red = low drivability, amber = medium, green = high. MAGENTA = too narrow to spawn; BLUE = too short/long; GREY = private; PURPLE = redundant branch; ORANGE = parking access; RED = terminal access. Near-camera labels show W, D, road direction (ONE-WAY / TWO-WAY), and rejection reason. A road not in the BeamNG graph cannot be shown here.')
  if r.all and im.Button(r.spawnOverlay and '[X] ROAD PURPOSE / SPAWN COLORS' or '[ ] ROAD PURPOSE / SPAWN COLORS') then
    envTraffic.saRoadWidthsSetSpawnOverlay(not r.spawnOverlay)
    r=envTraffic.saRoadWidthsSnapshot()
  end
  if r.all and r.spawnOverlay then
    im.TextWrapped('Purpose colors: GREEN legitimate regular origin; BLUE off-road/special origin; RED do not spawn (parking/terminal); PURPLE redundant origin; GREY intrinsic spawn restriction. DASHED GOLD marks membership in a complete avoidable through-detour, not a driving ban. Camera, occupancy, route and body width still affect actual spawning. BIG restrictions remain in force.')
  end
  if r.all and im.Button(r.allEligibleOnly and '[X] AMBIENT-ELIGIBLE LINKS ONLY' or '[ ] AMBIENT-ELIGIBLE LINKS ONLY') then
    envTraffic.saRoadWidthsSetAllEligibleOnly(not r.allEligibleOnly)
    r=envTraffic.saRoadWidthsSnapshot()
  end
  if r.all then
    im.Text(string.format('Mapped drivability min %.2f / max %.2f | red %d / amber %d / green %d',
      r.driveMin or 0,r.driveMax or 0,r.driveLow or 0,r.driveMedium or 0,r.driveHigh or 0))
  end
  if r.error then im.TextWrapped('Status: '..tostring(r.error)) end
  if im.Button('Pick road at camera aim') then
    local ok,err=envTraffic.saRoadWidthsPickAim()
    roadWidthMessage=ok and 'Selected road at camera aim.' or tostring(err)
  end
  im.SameLine()
  if im.Button('Nearest road under camera') then
    local ok,err=envTraffic.saRoadWidthsPickCamera()
    roadWidthMessage=ok and 'Selected road under camera.' or tostring(err)
  end
  im.SameLine()
  if im.Button('Nearest road to player') then
    local ok,err=envTraffic.saRoadWidthsPickPlayer()
    roadWidthMessage=ok and 'Selected nearest road to player.' or tostring(err)
  end
  im.TextWrapped(roadWidthMessage)
  r=envTraffic.saRoadWidthsSnapshot()
  if im.Button(r.enabled and '[X] Draw widths in world' or '[ ] Draw widths in world') then
    local ok,err=envTraffic.saRoadWidthsSetEnabled(not r.enabled)
    if not ok then roadWidthMessage=tostring(err) end
    r=envTraffic.saRoadWidthsSnapshot()
  end
  im.SameLine()
  if im.Button(r.nearby and '[X] Color nearby eligible roads' or '[ ] Color nearby eligible roads') then
    envTraffic.saRoadWidthsSetNearby(not r.nearby)
  end
  if im.SliderFloat('Narrow width marker (m)',roadWidthLimit,3.6,15.0,'%.1f') then
    envTraffic.saRoadWidthsSetLimit(roadWidthLimit[0])
  end
  if im.SliderInt('Nearby road display radius (m)',roadNearbyMeters,30,700) then
    envTraffic.saRoadWidthsSetNearbyRadius(roadNearbyMeters[0])
  end
  if im.SliderInt('Selected stretch target (m)',roadStretchMeters,30,1600) then
    envTraffic.saRoadWidthsSetLength(roadStretchMeters[0])
  end
  im.TextWrapped('Selected stretch WIDTH boundaries: red = narrow, amber = middle, green = wide. All-road CENTERLINES show ambient eligibility/drivability. This is diagnostic only, no one-way rules are changed.')
  r=envTraffic.saRoadWidthsSnapshot()
  if not r.selected then
    roadWidthLastEdge=nil
    roadWidthPage=1
    im.TextWrapped('Choose any navigation edge, including filtered ones. Stretches follow the straightest connected road. Select a row to recenter.')
    return
  end
  im.Separator()
  if r.spawnIndexReady then
    im.Text('Selected edge in spawner: '..(r.selectedIndexed and 'YES' or 'NO (excluded or index mismatch)'))
  end
  im.Text(string.format('Selected edge #%d | %s | stretch %.0f m | %d links',
    r.selectedEdge or 0,r.selectedRoadDirection or 'UNKNOWN',r.totalLength or 0,#(r.rows or {})))
  im.Text(string.format('Conservative minimum width: %.2f m  |  maximum node-based width: %.2f m',r.minimumWidth or 0,r.maximumWidth or 0))
  im.TextUnformatted('Edge selection  |  length  |  minimum width  |  endpoint widths  |  drivability  |  direction')
  -- Bound row rendering to avoid unbounded window growth.
  local rows=r.rows or {}
  local rowCount=#rows
  local pageCount=math.max(1,math.ceil(rowCount/ROAD_WIDTH_ROWS_PER_PAGE))
  if roadWidthLastEdge~=r.selectedEdge then
    roadWidthLastEdge=r.selectedEdge
    roadWidthPage=1
  end
  roadWidthPage=math.max(1,math.min(pageCount,roadWidthPage))
  if pageCount>1 then
    if roadWidthPage>1 and im.Button('Previous links##road_width_previous') then
      roadWidthPage=roadWidthPage-1
    end
    if roadWidthPage>1 then im.SameLine() end
    if roadWidthPage<pageCount and im.Button('Next links##road_width_next') then
      roadWidthPage=roadWidthPage+1
    end
    im.Text(string.format('Links page %d / %d (%d total)',roadWidthPage,pageCount,rowCount))
  end
  local firstRow=(roadWidthPage-1)*ROAD_WIDTH_ROWS_PER_PAGE+1
  for i=firstRow,math.min(rowCount,firstRow+ROAD_WIDTH_ROWS_PER_PAGE-1) do
    local row=rows[i]
    if im.SmallButton((row.active and '>> ' or 'Select ')..'##roadedge'..tostring(i)) then
      local ok,err=envTraffic.saRoadWidthsSelect(i)
      roadWidthMessage=ok and ('Recentered stretch on navigation edge #'..tostring(row.id)) or ('Selection failed: '..tostring(err))
    end
    im.SameLine()
    im.Text(string.format('#%d   %.0fm   %.2fm   [%.2f, %.2f]   drive %.2f   %s   %s',
      row.id or 0,row.length or 0,row.width or 0,row.widthA or 0,row.widthB or 0,row.drivability or 0,
      row.roadDirection or 'UNKNOWN',
      row.spawnPolicy))
  end
  im.TextWrapped('Selection displays measured NAVIGATION GRAPH widths, not actual collision-safe shoulders. Road-purpose colors describe the cached ambient policy.')
end

return M
