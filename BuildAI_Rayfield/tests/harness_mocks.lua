-- ============================================================================
--  BuildAI_Rayfield test harness: simulated Roblox/executor environment
-- ----------------------------------------------------------------------------
--  This file is the prelude of a generated Luau program (see run_tests.py).
--  It provides, WITHOUT any real game or executor privileges:
--   * a virtual clock (the script under test receives a fake `os` table whose
--     clock() is virtual, so Motion.every scheduling, backoff and the config
--     save debounce can be stepped deterministically);
--   * a cooperative `task` scheduler (spawn/wait/delay/defer/cancel) running
--     on that virtual clock -- threads only run when the harness pumps time;
--   * mock game services, Instances, signals and Enum/Vector3/CFrame types;
--   * a mock Rayfield faithful to the pinned build's element semantics:
--     Toggle/Slider/Dropdown :Set() fire their Callback, Paragraph:Set takes
--     {Title, Content}, Label:Set takes a string, IsVisible() reports the
--     hidden state. `game:HttpGet` returns a sentinel that the mock
--     `loadstring` intercepts, so no network is ever touched;
--   * an in-memory executor filesystem (isfile/readfile/writefile) and a real
--     (small) JSON encoder/decoder behind the HttpService mock, so the config
--     load/save paths under test are the script's own.
--  Executor-only functions (setthreadidentity, firesignal, getconnections)
--  are plain mock functions or nil, per scenario -- the script must degrade
--  gracefully when they are absent, and a test proves it does.
-- ============================================================================

local REAL_OS = os
local REAL_LOADSTRING = loadstring

-- ---------------------------------------------------------------- virtual time + cooperative task scheduler
local VIRTUAL = { now = 0 }
local THREADS = {}
local THREAD_ERRORS = {}
local function vclock() return VIRTUAL.now end

local TASK = {}
function TASK.spawn(fn, ...)
  local args = table.pack(...)
  local co = coroutine.create(fn)
  THREADS[#THREADS + 1] = { co = co, args = args, wake = VIRTUAL.now, started = false, dead = false }
  return co
end
function TASK.wait(sec)
  coroutine.yield(VIRTUAL.now + (sec or (1 / 60)))
  return VIRTUAL.now
end
function TASK.delay(sec, fn, ...)
  local args = table.pack(...)
  return TASK.spawn(function()
    TASK.wait(sec)
    return fn(table.unpack(args, 1, args.n))
  end)
end
function TASK.defer(fn, ...)
  local args = table.pack(...)
  return TASK.spawn(function()
    TASK.wait()
    return fn(table.unpack(args, 1, args.n))
  end)
end
function TASK.cancel(co)
  for _, t in ipairs(THREADS) do if t.co == co then t.dead = true end end
end

local function pumpUntil(target)
  local steps = 0
  while true do
    steps += 1
    if steps > 3000000 then error("scheduler step cap exceeded at t=" .. tostring(VIRTUAL.now) .. " (runaway loop?)") end
    local best, bestIdx = nil, nil
    for i, t in ipairs(THREADS) do
      if not t.dead and t.wake <= target then
        if not best or t.wake < best.wake then best, bestIdx = t, i end
      end
    end
    if not best then break end
    if best.wake > VIRTUAL.now then VIRTUAL.now = best.wake end
    local results
    if not best.started then
      best.started = true
      results = table.pack(coroutine.resume(best.co, table.unpack(best.args, 1, best.args.n)))
    else
      results = table.pack(coroutine.resume(best.co))
    end
    if coroutine.status(best.co) == "dead" then
      table.remove(THREADS, bestIdx)
      if not results[1] then THREAD_ERRORS[#THREAD_ERRORS + 1] = tostring(results[2]) end
    else
      local w = results[2]
      best.wake = type(w) == "number" and w or (VIRTUAL.now + 1 / 60)
      if best.wake < VIRTUAL.now then best.wake = VIRTUAL.now end
    end
  end
  VIRTUAL.now = target
end
local function step(sec) pumpUntil(VIRTUAL.now + sec) end
local function resetScheduler()
  VIRTUAL.now = 0
  THREADS = {}
  THREAD_ERRORS = {}
end

-- ---------------------------------------------------------------- minimal JSON (HttpService mock)
local function jsonDecode(text)
  local pos, len = 1, #text
  local function err(msg) error("JSON: " .. msg .. " at " .. pos) end
  local function skipWs()
    while pos <= len do
      local c = string.sub(text, pos, pos)
      if c == " " or c == "\t" or c == "\n" or c == "\r" then pos += 1 else break end
    end
  end
  local parseValue
  local function parseString()
    pos += 1
    local out = {}
    while pos <= len do
      local c = string.sub(text, pos, pos)
      if c == '"' then pos += 1 return table.concat(out) end
      if c == "\\" then
        local n = string.sub(text, pos + 1, pos + 1)
        pos += 2
        if n == '"' then out[#out + 1] = '"'
        elseif n == "\\" then out[#out + 1] = "\\"
        elseif n == "/" then out[#out + 1] = "/"
        elseif n == "n" then out[#out + 1] = "\n"
        elseif n == "r" then out[#out + 1] = "\r"
        elseif n == "t" then out[#out + 1] = "\t"
        elseif n == "b" then out[#out + 1] = "\b"
        elseif n == "f" then out[#out + 1] = "\f"
        elseif n == "u" then
          local hex = string.sub(text, pos, pos + 3)
          pos += 4
          out[#out + 1] = utf8.char(tonumber(hex, 16) or 63)
        else err("bad escape") end
      else
        out[#out + 1] = c
        pos += 1
      end
    end
    err("unterminated string")
  end
  local function parseNumber()
    local s = pos
    while pos <= len do
      local c = string.sub(text, pos, pos)
      if string.find("0123456789+-.eE", c, 1, true) then pos += 1 else break end
    end
    local n = tonumber(string.sub(text, s, pos - 1))
    if n == nil then err("bad number") end
    return n
  end
  parseValue = function()
    skipWs()
    if pos > len then err("unexpected end") end
    local c = string.sub(text, pos, pos)
    if c == '"' then return parseString()
    elseif c == "{" then
      pos += 1
      local obj = {}
      skipWs()
      if string.sub(text, pos, pos) == "}" then pos += 1 return obj end
      while true do
        skipWs()
        local k = parseString()
        skipWs()
        if string.sub(text, pos, pos) ~= ":" then err("expected :") end
        pos += 1
        obj[k] = parseValue()
        skipWs()
        local d = string.sub(text, pos, pos)
        if d == "}" then pos += 1 return obj elseif d == "," then pos += 1 else err("expected , or }") end
      end
    elseif c == "[" then
      pos += 1
      local arr = {}
      skipWs()
      if string.sub(text, pos, pos) == "]" then pos += 1 return arr end
      while true do
        arr[#arr + 1] = parseValue()
        skipWs()
        local d = string.sub(text, pos, pos)
        if d == "]" then pos += 1 return arr elseif d == "," then pos += 1 else err("expected , or ]") end
      end
    elseif string.sub(text, pos, pos + 3) == "true" then pos += 4 return true
    elseif string.sub(text, pos, pos + 4) == "false" then pos += 5 return false
    elseif string.sub(text, pos, pos + 3) == "null" then pos += 4 return nil
    else return parseNumber() end
  end
  local v = parseValue()
  skipWs()
  return v
end

local function jsonEncode(v)
  local tv = type(v)
  if v == nil then return "null" end
  if tv == "boolean" then return v and "true" or "false" end
  if tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    return tostring(v)
  end
  if tv == "string" then
    local s = string.gsub(v, '["\\%z\1-\31]', function(c)
      if c == '"' then return '\\"' elseif c == "\\" then return "\\\\" else return string.format("\\u%04x", string.byte(c)) end
    end)
    return '"' .. s .. '"'
  end
  if tv == "table" then
    local count, isArray = 0, true
    for k in pairs(v) do
      count += 1
      if type(k) ~= "number" or math.floor(k) ~= k or k < 1 then isArray = false end
    end
    if isArray and count == #v then
      local parts = {}
      for i = 1, #v do parts[#parts + 1] = jsonEncode(v[i]) end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    local parts = {}
    for k, val in pairs(v) do parts[#parts + 1] = jsonEncode(tostring(k)) .. ":" .. jsonEncode(val) end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return "null"
end

-- ---------------------------------------------------------------- mock Instances, signals, types
local function newInstance(className)
  local inst = { ClassName = className, Parent = nil, _attrs = {}, _children = {}, _findCount = 0 }
  function inst:GetAttribute(k) return self._attrs[k] end
  function inst:SetAttribute(k, v) self._attrs[k] = v return v end
  function inst:FindFirstChild(name, recursive)
    self._findCount += 1
    local c = self._children[name]
    if c ~= nil then return c end
    if recursive then
      for _, child in pairs(self._children) do
        if child.FindFirstChild then
          local f = child:FindFirstChild(name, true)
          if f then return f end
        end
      end
    end
    return nil
  end
  function inst:FindFirstChildOfClass(cls)
    for _, c in pairs(self._children) do if c.ClassName == cls then return c end end
    return nil
  end
  function inst:GetChildren()
    local o = {}
    for _, c in pairs(self._children) do o[#o + 1] = c end
    return o
  end
  function inst:IsA(cls) return self.ClassName == cls end
  return inst
end

local function newSignal(_name)
  local s = { _name = _name, _conns = {} }
  function s:Connect(fn)
    local conn = { _fn = fn, _disc = false }
    function conn:Disconnect() self._disc = true end
    s._conns[#s._conns + 1] = conn
    return conn
  end
  function s:Fire(...)
    for _, c in ipairs(self._conns) do if not c._disc then c._fn(...) end end
  end
  return s
end

local function enumTable()
  local t = {}
  return setmetatable(t, { __index = function(tt, k) local v = { Name = k } rawset(tt, k, v) return v end })
end
local ENUM = { KeyCode = enumTable(), UserInputType = enumTable() }
local VECTOR3 = {
  new = function(x, y, z)
    x, y, z = x or 0, y or 0, z or 0
    return { X = x, Y = y, Z = z, Magnitude = math.sqrt(x * x + y * y + z * z) }
  end,
}
VECTOR3.zero = VECTOR3.new(0, 0, 0)
local VECTOR2 = { new = function(x, y) return { X = x or 0, Y = y or 0 } end }
local CFRAME = {
  new = function() return { Position = VECTOR3.zero } end,
  Angles = function() return {} end,
  lookAt = function() return {} end,
}
local UDIM2 = { new = function() return {} end, fromOffset = function() return {} end, fromScale = function() return {} end }
local COLOR3 = { fromRGB = function() return {} end, new = function() return {} end }

-- ---------------------------------------------------------------- mock Rayfield (pinned-build semantics)
local function makeMockRayfield(env, opts)
  local R = { _visible = true, _destroyed = 0, windows = {}, notifies = {} }
  function R:CreateWindow(settings)
    local window = { _settings = settings, tabs = {} }
    R.windows[#R.windows + 1] = window
    local function makeTab(name)
      local tab = { _name = name, elements = {} }
      local function reg(el) tab.elements[#tab.elements + 1] = el return el end
      function tab:CreateSection(title) return reg({ kind = "section", Name = title }) end
      function tab:CreateButton(st) return reg({ kind = "button", Name = st.Name, _cb = st.Callback, setCount = 0 }) end
      function tab:CreateToggle(st)
        local el = { kind = "toggle", Name = st.Name, CurrentValue = st.CurrentValue, _cb = st.Callback, setCount = 0 }
        function el:Set(v)
          self.setCount += 1
          self.CurrentValue = (v == true)
          if self._cb then self._cb(self.CurrentValue) end -- pinned Rayfield: :Set fires the Callback
        end
        return reg(el)
      end
      function tab:CreateSlider(st)
        local el = { kind = "slider", Name = st.Name, Range = st.Range, Increment = st.Increment, Suffix = st.Suffix,
          CurrentValue = st.CurrentValue, _cb = st.Callback, setCount = 0 }
        function el:Set(v)
          self.setCount += 1
          local nv = math.clamp(v, self.Range[1], self.Range[2])
          self.CurrentValue = nv
          if self._cb then self._cb(nv) end
        end
        return reg(el)
      end
      function tab:CreateDropdown(st)
        local el = { kind = "dropdown", Name = st.Name, Options = st.Options, CurrentOption = st.CurrentOption,
          MultipleOptions = st.MultipleOptions, _cb = st.Callback, setCount = 0 }
        function el:Set(v)
          self.setCount += 1
          self.CurrentOption = v
          if self._cb then self._cb(v) end
        end
        function el:_pick(labels)
          self.CurrentOption = labels
          if self._cb then self._cb(labels) end
        end
        return reg(el)
      end
      function tab:CreateLabel(text)
        local el = { kind = "label", Text = text, setCount = 0, _failNext = false }
        function el:Set(t)
          self.setCount += 1
          if self._failNext then self._failNext = false error("mock label set failed") end
          self.Text = t
        end
        return reg(el)
      end
      function tab:CreateParagraph(st)
        local el = { kind = "paragraph", Title = st.Title, Content = st.Content, setCount = 0, _failNext = false }
        function el:Set(t)
          self.setCount += 1
          if self._failNext then self._failNext = false error("mock paragraph set failed") end
          self.Title = t.Title
          self.Content = t.Content
        end
        return reg(el)
      end
      return tab
    end
    function window:CreateTab(name, icon)
      if opts.failTabIcon and icon ~= nil then error("mock: tab icon rejected") end
      local t = makeTab(name)
      window.tabs[#window.tabs + 1] = t
      return t
    end
    return window
  end
  function R:Notify(st) R.notifies[#R.notifies + 1] = st end
  function R:Destroy() self._destroyed += 1 end
  if not opts.noIsVisible then
    function R:IsVisible() return self._visible == true end
  end
  return R
end

-- ---------------------------------------------------------------- scenario environment factory
local RAYFIELD_SENTINEL = "__BUILDREVISED_MOCK_RAYFIELD__"
local function makeEnv(opts)
  opts = opts or {}
  local env = {
    opts = opts, fs = {}, writes = {}, warns = {}, httpGetUrls = {}, rayfields = {}, modules = {},
    task = TASK,
    osMock = { clock = vclock, time = REAL_OS.time, date = REAL_OS.date },
  }
  if opts.saveJson ~= nil then env.fs["BuildAIRayfield.json"] = opts.saveJson end
  if opts.fs then for k, v in pairs(opts.fs) do env.fs[k] = v end end

  local player = newInstance("Player")
  player.UserId = 1
  player.DisplayName = "Tester"
  player.Character = nil
  env.player = player

  local playersSvc = { LocalPlayer = player, _byId = { [1] = player } }
  function playersSvc:GetPlayerByUserId(uid) return self._byId[uid] end
  local httpSvc = {}
  function httpSvc:JSONDecode(t) return jsonDecode(t) end
  function httpSvc:JSONEncode(t) return jsonEncode(t) end
  local uis = { InputBegan = newSignal("InputBegan") }
  local repl = newInstance("ReplicatedStorage")
  local services = { Players = playersSvc, HttpService = httpSvc, UserInputService = uis, ReplicatedStorage = repl }
  if opts.noVirtualUser then services.VirtualUser = false end
  local function getService(name)
    local s = services[name]
    if s == nil then s = newInstance(name) services[name] = s end
    return s
  end
  env.services, env.repl, env.uis = services, repl, uis

  local gameMock = { PlaceId = opts.placeId or 125668991074299, GameId = opts.gameId or 10776505075 }
  function gameMock:GetService(name) return getService(name) end
  function gameMock:HttpGet(url)
    env.httpGetUrls[#env.httpGetUrls + 1] = url
    if opts.httpGetMode == "404" then return "404: Not Found" end
    if opts.httpGetMode == "badlib" then return "return {answer=42}" end
    if opts.httpGetMode == "errorlib" then return "return error('mock rayfield exploded')" end
    return RAYFIELD_SENTINEL
  end
  env.game = gameMock
  env.workspace = newInstance("Workspace")

  env.genv = { BUILDAI_TEST_HOOKS = true }
  if opts.noTestHooks then env.genv.BUILDAI_TEST_HOOKS = nil end
  if opts.force then env.genv.BUILDAI_FORCE = true end
  env.getgenv = function() return env.genv end
  env.warn = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    env.warns[#env.warns + 1] = table.concat(parts, " ")
  end
  env.isfile = function(p) return env.fs[p] ~= nil end
  env.readfile = function(p) return env.fs[p] end
  env.writefile = function(p, t)
    env.fs[p] = tostring(t)
    env.writes[#env.writes + 1] = { name = p, text = tostring(t), at = VIRTUAL.now }
  end
  env.require = nil
  if not opts.noRequire then
    env.require = function(node)
      local m = env.modules[node]
      if m == nil then error("harness: no module registered for this node") end
      return m
    end
  end
  env.setthreadidentity = opts.setthreadidentity -- nil by default: identity() must no-op
  env.firesignal, env.getconnections = nil, nil
  if not opts.noFiresignal then
    env.firesignal = function() return true end
    env.getconnections = function() return {} end
  end
  env.loadstring = function(src)
    if src == RAYFIELD_SENTINEL then
      return function()
        local R = makeMockRayfield(env, opts)
        env.rayfields[#env.rayfields + 1] = R
        return R
      end
    end
    return REAL_LOADSTRING(src)
  end
  return env
end

local function freshScenario(opts)
  resetScheduler()
  return makeEnv(opts)
end

-- build a ReplicatedStorage tree: Shared/RBXUtil/Net/<remotes>, Shared/Core/<modules...>, Balancing/Core/<modules...>
local function buildGameTree(env, spec)
  spec = spec or {}
  local function node(className, children)
    local inst = newInstance(className)
    for name, child in pairs(children or {}) do
      child.Parent = inst
      inst._children[name] = child
    end
    return inst
  end
  local netChildren = {}
  for name, remote in pairs(spec.remotes or {}) do netChildren[name] = remote end
  local net = node("Folder", netChildren)
  local rbxutil = node("Folder", { Net = net })
  local sharedCoreChildren = {}
  for name, mod in pairs(spec.sharedCore or {}) do sharedCoreChildren[name] = mod end
  local sharedCore = node("Folder", sharedCoreChildren)
  local shared = node("Folder", { RBXUtil = rbxutil, Core = sharedCore })
  local balCoreChildren = {}
  for name, mod in pairs(spec.balCore or {}) do balCoreChildren[name] = mod end
  local balCore = node("Folder", balCoreChildren)
  local balancing = node("Folder", { Core = balCore })
  env.repl._children["Shared"] = shared
  shared.Parent = env.repl
  env.repl._children["Balancing"] = balancing
  balancing.Parent = env.repl
  return { net = net, shared = shared, sharedCore = sharedCore, balancingCore = balCore }
end

-- call a wrapper-loaded chunk (revised or, for benchmarks, original) with an env's mocks bound as locals
local function loadInto(env, runner)
  return runner(
    env.task, env.warn, env.game, env.workspace, ENUM, VECTOR3, CFRAME, UDIM2, COLOR3,
    env.getgenv, env.loadstring, env.isfile, env.readfile, env.writefile, env.require,
    env.setthreadidentity, env.firesignal, env.getconnections, env.osMock, VECTOR2)
end

-- ---------------------------------------------------------------- tiny test framework
local TESTS = {}
local function test(name, fn) TESTS[#TESTS + 1] = { name = name, fn = fn } end
local function check(cond, msg)
  if not cond then error("check failed: " .. tostring(msg), 2) end
end
local function eq(got, want, msg)
  if got ~= want then error(string.format("expected %s, got %s%s", tostring(want), tostring(got), msg and (" (" .. msg .. ")") or ""), 2) end
end
local function approx(got, want, tol, msg)
  if type(got) ~= "number" or math.abs(got - want) > tol then
    error(string.format("expected ~%s (+/-%s), got %s%s", tostring(want), tostring(tol), tostring(got), msg and (" (" .. msg .. ")") or ""), 2)
  end
end
local function listEq(got, want, msg)
  if type(got) ~= "table" then error("expected list, got " .. type(got) .. (msg and (" (" .. msg .. ")") or ""), 2) end
  if #got ~= #want then error(string.format("list length: expected %d, got %d%s", #want, #got, msg and (" (" .. msg .. ")") or ""), 2) end
  for i = 1, #want do
    if got[i] ~= want[i] then error(string.format("list[%d]: expected %s, got %s%s", i, tostring(want[i]), tostring(got[i]), msg and (" (" .. msg .. ")") or ""), 2) end
  end
end
local function runTests()
  local passed, failed = 0, {}
  for _, t in ipairs(TESTS) do
    local ok, err = pcall(t.fn)
    if ok then
      passed += 1
      print("PASS " .. t.name)
    else
      failed[#failed + 1] = t.name
      print("FAIL " .. t.name .. "\n     " .. tostring(err))
    end
  end
  print(string.format("---- %d passed, %d failed, %d total", passed, #failed, passed + #failed))
  if #failed > 0 then error("TESTS FAILED: " .. table.concat(failed, ", ")) end
end

local function findElement(rayfield, windowIdx, tabIdx, kind, name)
  local window = rayfield.windows[windowIdx or 1]
  if not window then return nil end
  local tab = window.tabs[tabIdx or 1]
  if not tab then return nil end
  for _, el in ipairs(tab.elements) do
    if el.kind == kind and (name == nil or el.Name == name or el.Title == name) then return el end
  end
  return nil
end
local function countKeys(t)
  local n = 0
  for _ in pairs(t) do n += 1 end
  return n
end
