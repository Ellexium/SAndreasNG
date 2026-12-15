-- Capture-only scope collector. No engine timer or wrappers until a capture starts.
local M={}
function M.new(clock)
  local timer=not clock and hptimer() or nil
  local C={rows={},stack={},restore={},timeline={},rootMs=0,rootByPhase={},phase="setup",slowCalls={}}
  function C.now() return clock and clock() or timer:stop() end -- BeamNG hptimer:stop() returns elapsed milliseconds.
  local function enter(name)
    local parent=C.stack[#C.stack]
    local path=parent and (parent.path..' / '..name) or name
    local s={path=path,name=name,start=C.now(),child=0}
    C.stack[#C.stack+1]=s
    return s
  end
  local function root(ms)
    C.rootMs=C.rootMs+ms
    C.rootByPhase[C.phase]=(C.rootByPhase[C.phase] or 0)+ms
  end
  local function record(path,name,ms,selfMs,ok)
    local r=C.rows[path]
    if not r then r={path=path,name=name,calls=0,totalMs=0,selfMs=0,maxMs=0,errors=0};C.rows[path]=r end
    r.calls=r.calls+1;r.totalMs=r.totalMs+ms;r.selfMs=r.selfMs+selfMs;r.maxMs=math.max(r.maxMs,ms)
    if not ok then r.errors=r.errors+1 end
  end
  function C.account(name,ms)
    ms=math.max(0,ms)
    root(ms);record(name,name,ms,ms,true)
  end
  local function leave(s,ok)
    local ms=math.max(0,C.now()-s.start)
    C.stack[#C.stack]=nil
    local parent=C.stack[#C.stack]
    if parent then parent.child=parent.child+ms else root(ms) end
    local selfMs=math.max(0,ms-s.child)
    record(s.path,s.name,ms,selfMs,ok)
    -- Bounded individual slow calls, ranked by exclusive rather than nested time.
    if selfMs>=10 then
      local list=C.slowCalls
      local idx=#list+1
      if idx>64 then
        idx=1
        for i=2,#list do if list[i].selfMs<list[idx].selfMs then idx=i end end
        if selfMs<=list[idx].selfMs then return end
      end
      list[idx]={path=s.path,startMs=s.start,totalMs=ms,selfMs=selfMs,phase=C.phase}
    end
  end
  function C.call(name,fn,...)
    local s=enter(name)
    local function result(ok,...)
      leave(s,ok)
      if not ok then error((...),0) end
      return ...
    end
    return result(pcall(fn,...))
  end
  function C.bind(name,fn,set,root,detail)
    assert(type(fn)=='function','Missing startup profiling target: '..name)
    C.restore[#C.restore+1]=function() set(fn) end
    set(function(...)
      if #C.stack==0 and (not root or (type(root)=='function' and not root())) then return fn(...) end
      local label=detail and detail(...) or nil
      if label then
        return C.call(name,C.call,name..' ['..label..']',fn,...)
      end
      return C.call(name,fn,...)
    end)
  end
  function C.wrap(t,key,name,root,detail)
    C.bind(name,t[key],function(fn) t[key]=fn end,root,detail)
  end
  function C.mark(name,data)
    C.timeline[#C.timeline+1]={name=name,atMs=C.now(),data=data}
  end
  function C.export()
    local rows,groups,flat={},{},{}
    for _,r in pairs(C.rows) do
      r.avgMs=r.totalMs/r.calls;rows[#rows+1]=r
      local g=groups[r.name]
      if not g then g={name=r.name,calls=0,totalMs=0,selfMs=0,maxMs=0,errors=0};groups[r.name]=g;flat[#flat+1]=g end
      g.calls=g.calls+r.calls;g.totalMs=g.totalMs+r.totalMs;g.selfMs=g.selfMs+r.selfMs
      g.maxMs=math.max(g.maxMs,r.maxMs);g.errors=g.errors+r.errors
    end
    for _,g in ipairs(flat) do g.avgMs=g.totalMs/g.calls;g.selfSharePercent=C.rootMs>0 and 100*g.selfMs/C.rootMs or 0 end
    table.sort(rows,function(a,b) return a.selfMs>b.selfMs end)
    table.sort(flat,function(a,b) return a.selfMs>b.selfMs end)
    table.sort(C.slowCalls,function(a,b) return a.selfMs>b.selfMs end)
    return {scopes=rows,flat=flat,rootTotalMs=C.rootMs,rootByPhase=C.rootByPhase,timeline=C.timeline,slowCalls=C.slowCalls}
  end
  function C.uninstall()
    for i=#C.restore,1,-1 do C.restore[i]() end
    C.restore={}
  end
  return C
end
function M.luaLiteral(v)
  local kind=type(v)
  if kind=='string' then return string.format('%q',v) end
  if kind=='number' then return string.format('%.17g',v) end
  if kind=='boolean' then return tostring(v) end
  local parts={'{'}
  for k,item in pairs(v) do parts[#parts+1]='['..M.luaLiteral(k)..']='..M.luaLiteral(item)..',' end
  parts[#parts+1]='}'
  return table.concat(parts)
end
return M
