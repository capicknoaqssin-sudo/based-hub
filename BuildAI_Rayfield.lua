-- ============================================================================
--  BUILD AN AI  ·  Rayfield edition (made for the phone) — performance / stability / security revision
--
--  What this file is: the "Build an AI" farm taken out of BASED Hub (github.com/Mrzaytoon/based-hub,
--  BasedHub.lua), with a thin layer in front of it that stands in for the hub (B, Config, Window,
--  Motion, util) and draws the tabs with Rayfield instead of the hub's own window. The farm's logic
--  is untouched except for six small, marked fixes in the first farm part (see CHANGELOG in the repo:
--  BuildAI_Rayfield/CHANGELOG.md). The original hub has no licence file: personal use, do not repost it.
--
--  Run it inside the game Build an AI (place 125668991074299). It needs an executor with
--  require() of game modules, and ideally setthreadidentity, firesignal or getconnections
--  (all optional: without them the farm still runs, pop-ups just may not close).
--  Settings are kept in BuildAIRayfield.json in the executor's workspace (validated on load, capped at 256 KiB).
--
--  Revision notes (details in BuildAI_Rayfield/REVIEW.md and CHANGELOG.md in the repository):
--   * Single instance: the stop handle is registered BEFORE anything can yield, so running the file
--     twice (even while the first copy is still loading) stops the first copy instead of duplicating it.
--   * Rayfield is loaded from a pinned commit (Build 1.766, c1971c5...) instead of a moving branch,
--     its shape is validated before use, and its usage analytics are opted out (RAYFIELD_ANALYTICS=false)
--     unless the user set the flag first. Override the source with getgenv().RAYFIELD_URL (own risk).
--   * The config layer validates every saved/set value against the control that owns it (range + step
--     for sliders, known ids for multi-selects, finite numbers, capped sizes), and a delayed save can
--     never write after this instance was stopped (it used to be able to overwrite a newer instance).
--   * UI update jobs (Motion.every) de-duplicate by scope, schedule start-to-start instead of drifting,
--     wait out repeated failures with backoff, and are all cancelled explicitly by stop().
--   * Status lines only recompute while the Rayfield window is actually visible (Rayfield:IsVisible());
--     a note handle's frame.Parent is real: false until its element exists, false again after stop().
--
--  Test hook (off unless explicitly enabled in your own executor session):
--   getgenv().BUILDAI_TEST_HOOKS = true  -- exposes the shim tables as __BuildAIRayfieldInternals for tests/
--  Development flag that already existed: getgenv().BUILDAI_FORCE = true skips the place check.
-- ============================================================================

local genv = (type(getgenv) == "function" and getgenv()) or _G

-- the game it is made for (BA.PLACE / BA.UNIVERSE in the farm); getgenv().BUILDAI_FORCE = true skips this check
local PLACE, UNIVERSE = 125668991074299, 10776505075
if not genv.BUILDAI_FORCE and game.PlaceId ~= PLACE and game.GameId ~= UNIVERSE then
  warn("Build an AI (Rayfield): this is not the Build an AI game, so nothing was started.")
  return
end

-- ---------------------------------------------------------------- single instance, registered before the first yield
-- Forward declarations: the stop closure below reads these upvalues, which are filled in as the file loads.
local RUN_TOKEN = {}
local B, Rayfield, RFWindow, stopImpl
local stopped = false
local internals = nil
if genv.BUILDAI_TEST_HOOKS == true then internals = {} end
local function clearOwnHandle()
  if genv.__BuildAIRayfield and genv.__BuildAIRayfield.token == RUN_TOKEN then genv.__BuildAIRayfield = nil end
  if internals and genv.__BuildAIRayfieldInternals == internals then genv.__BuildAIRayfieldInternals = nil end
end
-- a second run replaces the first: capture and stop the previous handle first, then register ours at once,
-- so a third run started while we are still loading (Rayfield fetch, window build) can still stop us.
do
  local prev = genv.__BuildAIRayfield
  if prev and prev.token ~= RUN_TOKEN and type(prev.stop) == "function" then pcall(prev.stop) end
end
genv.__BuildAIRayfield = { token = RUN_TOKEN, stop = function() if stopImpl then stopImpl() end end }
if internals then genv.__BuildAIRayfieldInternals = internals end

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")

-- ---------------------------------------------------------------- Rayfield, pinned to a verifiable commit
-- SiriusSoftwareLtd/Rayfield, Build 1.766 (the same build sirius.menu/rayfield served when this revision
-- was audited: internal RAYFIELD_COMMIT 93a1548..., InterfaceBuild UU2NX). A commit URL is immutable:
-- a push to their branch cannot change what runs here. Apache-2.0 (see BuildAI_Rayfield/REVIEW.md).
-- To update: change the commit, then re-check the element APIs used below (REVIEW.md lists them).
local RAYFIELD_COMMIT = "c1971c5ea990544b07dbad91a9f1cd753089291b"
local RAYFIELD_URL = (type(genv.RAYFIELD_URL) == "string" and genv.RAYFIELD_URL ~= "" and genv.RAYFIELD_URL)
  or ("https://raw.githubusercontent.com/SiriusSoftwareLtd/Rayfield/" .. RAYFIELD_COMMIT .. "/source.lua")
-- privacy: Rayfield sends anonymous usage counts unless this is false before it loads; respect a user's own setting
if genv.RAYFIELD_ANALYTICS == nil then genv.RAYFIELD_ANALYTICS = false end
local function loadRayfield()
  local okGet, src = pcall(function() return game:HttpGet(RAYFIELD_URL) end)
  if not okGet then return nil, tostring(src) end
  if type(src) ~= "string" or #src == 0 then return nil, "empty response" end
  -- the pinned source.lua is ~230 KiB; anything far larger is the wrong URL or a hostile reply: fail closed
  if #src > 2000000 then return nil, "response too large (" .. #src .. " bytes)" end
  if type(loadstring) ~= "function" then return nil, "loadstring unavailable" end
  local chunk, compileErr = loadstring(src)
  if type(chunk) ~= "function" then return nil, tostring(compileErr) end
  local okRun, lib = pcall(chunk)
  if not okRun then return nil, tostring(lib) end
  return lib
end
do
  local lib, loadErr = loadRayfield()
  if type(lib) ~= "table" or type(lib.CreateWindow) ~= "function" or type(lib.Notify) ~= "function" or type(lib.Destroy) ~= "function" then
    warn("Build an AI (Rayfield): the pinned Rayfield (" .. RAYFIELD_COMMIT .. ") could not be loaded (" .. tostring(loadErr or lib) .. "). Nothing was started. URL: " .. RAYFIELD_URL)
    clearOwnHandle()
    return
  end
  Rayfield = lib
end

-- ---------------------------------------------------------------- B: the small core the farm expects
B = { alive = true, connections = {} }
B.LP = Players.LocalPlayer
B.S = setmetatable({}, {
  __index = function(t, name)
    local ok, service = pcall(game.GetService, game, name)
    if ok and service then rawset(t, name, service) return service end
    return nil
  end,
})

local lastFault, faultCount = {}, 0
function B.fault(scope, err)
  local text = tostring(err)
  local now = os.clock()
  local key = tostring(scope) .. ":" .. string.sub(text, 1, 256)
  local prev = lastFault[key]
  if prev and now - prev < 10 then return end
  if not prev then
    faultCount += 1
    -- error texts can carry uids/numbers, so this table would grow for ever on a long session: reset it in one go
    if faultCount > 256 then lastFault, faultCount = {}, 0 end
  end
  lastFault[key] = now
  warn("[Build an AI] " .. tostring(scope) .. ": " .. string.sub(text, 1, 400))
end
local function trace(err) return debug.traceback(tostring(err), 2) end
local function tried(scope, ok, ...)
  if not ok then B.fault(scope, (...)) return nil end
  return ...
end
function B.try(scope, fn, ...) return tried(scope, xpcall(fn, trace, ...)) end
function B.safe(scope, fn) return function(...) return B.try(scope, fn, ...) end end
-- calling into the game's modules can drop the thread's identity: the farm calls this after each one
function B.identity()
  if type(setthreadidentity) == "function" then pcall(setthreadidentity, 8) end
end
function B.connect(signal, fn, scope)
  if type(fn) ~= "function" then return nil end
  local safe = B.safe(scope or "event", fn)
  local okConn, connection = pcall(function() return signal:Connect(safe) end)
  if not okConn or connection == nil then B.fault(scope or "event", connection) return nil end
  B.connections[#B.connections + 1] = connection
  return connection
end
function B.character(player)
  player = player or B.LP
  return player and player.Character
end
function B.humanoid(player)
  local character = B.character(player)
  return character and character:FindFirstChildOfClass("Humanoid")
end
function B.root(player)
  local character = B.character(player)
  if not character then return nil end
  return character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart
end
function B.game(spec) B.spec = spec end

-- ---------------------------------------------------------------- util
local util = {}
function util.comma(n)
  n = tonumber(n)
  if not n or n ~= n or n == math.huge or n == -math.huge then return "0" end
  local sign = n < 0 and "-" or ""
  local digits = tostring(math.floor(math.abs(n)))
  local out = ""
  while #digits > 3 do
    out = "," .. string.sub(digits, -3) .. out
    digits = string.sub(digits, 1, -4)
  end
  return sign .. digits .. out
end
function util.duration(seconds)
  seconds = math.max(0, math.floor(tonumber(seconds) or 0))
  if seconds < 60 then return seconds .. "s" end
  if seconds < 3600 then return string.format("%dm %02ds", seconds // 60, seconds % 60) end
  return string.format("%dh %02dm", seconds // 3600, (seconds % 3600) // 60)
end

-- ---------------------------------------------------------------- Motion.every: a loop that stops when the farm does
-- Revisions over the original: start-to-start scheduling (the original added the interval AFTER the work,
-- so every tick drifted later by the work's duration, and a long tick was followed by a full extra wait);
-- missed ticks are skipped, never caught up in a burst; hz is clamped so a bad call cannot spin;
-- a callback that keeps throwing backs off (x2, x4, x8, capped) instead of failing at full rate for ever;
-- jobs are registered by scope: registering the same scope again cancels the previous job (de-duplication,
-- so a rebuilt page cannot stack identical loops), and stop() cancels every registered job explicitly.
local Motion = {}
local jobsByScope = {}
function Motion.every(fn, hz, scope)
  scope = tostring(scope or "job")
  local job = { dead = true, scope = scope }
  function job.cancel()
    job.dead = true
    if jobsByScope[scope] == job then jobsByScope[scope] = nil end
  end
  if type(fn) ~= "function" then return job end
  local previous = jobsByScope[scope]
  if previous then previous.dead = true end
  job.dead = false
  jobsByScope[scope] = job
  local interval = nil
  if type(hz) == "number" and hz > 0 then interval = 1 / math.clamp(hz, 0.05, 10) end
  task.spawn(function()
    local errors = 0
    local lastStart = os.clock()
    while B.alive and not job.dead do
      local startedAt = os.clock()
      local okTick, errTick = xpcall(fn, trace, startedAt - lastStart)
      lastStart = startedAt
      local elapsed = os.clock() - startedAt
      local waitFor
      if okTick then
        errors = 0
        waitFor = interval
      else
        B.fault(scope, errTick)
        errors += 1
        if interval then waitFor = math.min(interval * 2 ^ math.min(errors, 3), 30)
        else waitFor = math.min(0.25 * 2 ^ math.min(errors, 3), 5) end
      end
      if waitFor then
        local sleep = waitFor - elapsed
        if sleep < 0.05 then sleep = 0.05 end -- the work overran the tick: one short pause, no catch-up burst
        task.wait(sleep)
      else
        task.wait()
      end
    end
    if jobsByScope[scope] == job then jobsByScope[scope] = nil end
  end)
  return job
end
local noteHandles = {} -- every status-line handle, so stop() can detach them all at once (see hub:page below)

-- ---------------------------------------------------------------- Config: flags, saved in a file, validated
-- Every value that enters here (saved JSON, UI callback, farm code) is checked against the schema of the
-- control that owns it: booleans stay booleans, numbers must be finite and are clamped/snapped to their
-- slider's range and step, multi-selects keep only known, de-duplicated ids, generic tables are copied
-- safely (bounded depth/size, non-finite numbers neutralised). A corrupt or hand-edited save file therefore
-- degrades to defaults instead of feeding absurd values (a "warm at" of 1e9, a million-entry list) to the farm.
local Config = {}
local values, defaults, defined, schemas, listeners, ui, pushing = {}, {}, {}, {}, {}, {}, {}
local SAVE_FILE = "BuildAIRayfield.json"
local SAVE_MAX_BYTES = 256 * 1024 -- the whole config is ~a hundred small flags; more than this is not our file
local saved = {}
do
  local canRead = type(isfile) == "function" and type(readfile) == "function"
  if canRead then
    local okRead, text = pcall(function() return isfile(SAVE_FILE) and readfile(SAVE_FILE) or nil end)
    if okRead and type(text) == "string" and #text > 1 then
      if #text > SAVE_MAX_BYTES then
        B.fault("config.load", "ignored oversized save file (" .. #text .. " bytes, cap " .. SAVE_MAX_BYTES .. ")")
      else
        local okJson, data = pcall(function() return HttpService:JSONDecode(text) end)
        if okJson and type(data) == "table" then saved = data end
      end
    end
  end
end
local function isFiniteNumber(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end
local function copySafe(value, depth)
  depth = depth or 0
  local tv = type(value)
  if tv == "number" then return isFiniteNumber(value) and value or 0 end
  if tv == "string" then return #value > 512 and string.sub(value, 1, 512) or value end
  if tv ~= "table" then return value end
  if depth >= 6 then return {} end
  local out, n = {}, 0
  for k, v in pairs(value) do
    n += 1
    if n > 512 then break end
    if type(k) == "string" or isFiniteNumber(k) then out[k] = copySafe(v, depth + 1) end
  end
  return out
end
local function schemaFrom(default, opts)
  opts = opts or {}
  local schema = {}
  if isFiniteNumber(opts.min) then schema.min = opts.min end
  if isFiniteNumber(opts.max) then schema.max = opts.max end
  if isFiniteNumber(opts.step) and opts.step > 0 then schema.step = opts.step end
  if type(opts.options) == "table" then
    schema.kind = "list"
    schema.allowed = {}
    for _, id in ipairs(opts.options) do schema.allowed[id] = true end
  elseif schema.min ~= nil or schema.max ~= nil then
    schema.kind = "number"
  else
    local td = type(default)
    if td == "boolean" then schema.kind = "bool"
    elseif td == "number" then schema.kind = "number"
    elseif td == "string" then schema.kind = "string"
    else schema.kind = "any" end
  end
  return schema
end
local function sanitizeValue(id, value)
  local schema = schemas[id]
  local default = defaults[id]
  if not schema then return copySafe(value) end
  if schema.kind == "bool" then
    if type(value) == "boolean" then return value end
    return default == true
  elseif schema.kind == "number" then
    local n = tonumber(value)
    if not isFiniteNumber(n) then n = tonumber(default) end
    if not isFiniteNumber(n) then n = 0 end
    if schema.min ~= nil and n < schema.min then n = schema.min end
    if schema.max ~= nil and n > schema.max then n = schema.max end
    if schema.step then
      local base = schema.min or 0
      n = base + math.round((n - base) / schema.step) * schema.step
      if schema.min ~= nil and n < schema.min then n = schema.min end
      if schema.max ~= nil and n > schema.max then n = schema.max end
      n = math.round(n * 1e10) / 1e10 -- tidy float dust from 0.05/0.1 steps before it is saved or compared
    end
    return n
  elseif schema.kind == "list" then
    if type(value) ~= "table" then return copySafe(default) end
    local out, seen = {}, {}
    for _, entry in ipairs(value) do
      if #out >= 256 then break end
      if (type(entry) == "string" or isFiniteNumber(entry)) and schema.allowed[entry] and not seen[entry] then
        seen[entry] = true
        out[#out + 1] = entry
      end
    end
    return out
  elseif schema.kind == "string" then
    if type(value) ~= "string" then return copySafe(default) end
    return #value > 256 and string.sub(value, 1, 256) or value
  else -- "any": a table (or other) value with no control schema, e.g. recentBuys / retiredList
    if type(value) ~= type(default) then return copySafe(default) end
    return copySafe(value)
  end
end
local pendingSave = false
local saveGen = 0
local function save()
  if pendingSave or type(writefile) ~= "function" or not B.alive then return end
  pendingSave = true
  local gen = saveGen
  task.delay(1, function()
    pendingSave = false
    -- stopped (or superseded by a newer run) while the debounce ran: never write a dead instance's values,
    -- the original code could overwrite the newer instance's file here
    if not B.alive or gen ~= saveGen then return end
    local okEnc, text = pcall(function() return HttpService:JSONEncode(values) end)
    if not okEnc or type(text) ~= "string" then B.fault("config.save", text) return end
    local okWrite, errWrite = pcall(writefile, SAVE_FILE, text)
    if not okWrite then B.fault("config.save", errWrite) end
  end)
end
function Config.define(id, default, opts)
  if type(id) ~= "string" or id == "" then return nil end
  if defined[id] then
    -- a later define may carry the control's schema (the farm's start() defines first, the slider/multi
    -- spec defines again): apply it to the value already loaded from the save file, and notify listeners:
    -- mirrors (Config.mirror) may already exist from the farm's start() and would otherwise keep the
    -- unsanitized value until the user next touches the control
    if opts then
      schemas[id] = schemaFrom(defaults[id], opts)
      local old = values[id]
      local clean = sanitizeValue(id, old)
      values[id] = clean
      if clean ~= old then
        local list = listeners[id]
        if list then
          for _, fn in ipairs(table.clone(list)) do B.try("config." .. id, fn, clean, old) end
        end
      end
    end
    return values[id]
  end
  defined[id] = true
  defaults[id] = copySafe(default)
  schemas[id] = schemaFrom(defaults[id], opts)
  local stored = saved[id]
  if stored ~= nil then values[id] = sanitizeValue(id, stored) else values[id] = copySafe(defaults[id]) end
  return values[id]
end
function Config.get(id) return values[id] end
function Config.set(id, value, quiet)
  if type(id) ~= "string" or id == "" then return end
  if not defined[id] then
    if value == nil then return end
    Config.define(id, value) -- first value becomes the default (original behaviour), schema inferred from it
  end
  local clean = sanitizeValue(id, value)
  local old = values[id]
  if type(clean) ~= "table" and old == clean then return end
  values[id] = clean
  local list = listeners[id]
  if list then
    for _, fn in ipairs(table.clone(list)) do B.try("config." .. id, fn, clean, old) end
  end
  local control = ui[id]
  if control and not pushing[id] then
    pushing[id] = true
    local okPush, errPush = pcall(control.push, clean)
    pushing[id] = nil
    if not okPush then B.fault("config.ui." .. id, errPush) end
  end
  if not quiet then save() end
end
function Config.on(id, fn, now)
  if type(fn) ~= "function" then return function() end end
  local list = listeners[id]
  if not list then list = {} listeners[id] = list end
  list[#list + 1] = fn
  if now and values[id] ~= nil then B.try("config." .. id, fn, values[id], nil) end
  return function()
    local current = listeners[id]
    if not current then return end
    for index = #current, 1, -1 do
      if current[index] == fn then table.remove(current, index) break end
    end
  end
end
function Config.mirror(map, onChange)
  local out = {}
  for key, id in pairs(map) do
    out[key] = values[id]
    Config.on(id, function(value)
      out[key] = value
      if onChange then onChange(key, value) end
    end)
  end
  return out
end
-- internal: drop every registration of this instance (called by stop). After this the tables are empty,
-- so the farm's closures over them, the jobs and the elements can all be collected together.
function Config._clear()
  saveGen += 1 -- invalidates a debounced save still in flight
  pendingSave = false
  table.clear(values)
  table.clear(defaults)
  table.clear(defined)
  table.clear(schemas)
  table.clear(listeners)
  table.clear(ui)
  table.clear(pushing)
  saved = {}
end

-- ---------------------------------------------------------------- stop: explicit, idempotent, safe to call twice
stopImpl = function()
  if stopped then return end
  stopped = true
  B.alive = false -- every farm loop checks this flag and exits at its next wake
  for _, job in pairs(jobsByScope) do job.dead = true end
  table.clear(jobsByScope)
  for _, handle in ipairs(noteHandles) do
    handle.element = nil
    if handle.frame then handle.frame.Parent = false end
  end
  table.clear(noteHandles)
  Config._clear()
  table.clear(lastFault)
  faultCount = 0
  for _, connection in ipairs(B.connections) do pcall(function() connection:Disconnect() end) end
  table.clear(B.connections)
  if Rayfield then pcall(function() Rayfield:Destroy() end) end
  RFWindow = nil
  clearOwnHandle()
end

-- ---------------------------------------------------------------- the Rayfield window
local okWin, madeWin = pcall(function()
  return Rayfield:CreateWindow({
    Name = "Build an AI",
    LoadingTitle = "Build an AI",
    LoadingSubtitle = "Rayfield edition",
    ConfigurationSaving = { Enabled = false },
    Discord = { Enabled = false },
    KeySystem = false,
    DisableRayfieldPrompts = true,
    DisableBuildWarnings = true,
  })
end)
if not okWin or type(madeWin) ~= "table" then
  warn("Build an AI (Rayfield): the window could not be created (" .. tostring(madeWin) .. "). Nothing was started.")
  stopImpl()
  return
end
RFWindow = madeWin

local Window = {}
function Window.anyOpen()
  -- the pinned Rayfield tracks its hidden state (K key / hide button / mobile "Show" prompt):
  -- status jobs check this first and skip their recompute while the window is hidden.
  -- Older Rayfield builds without IsVisible keep the original always-open behaviour.
  if Rayfield and type(Rayfield.IsVisible) == "function" then
    local okVis, visible = pcall(Rayfield.IsVisible, Rayfield)
    if okVis then return visible == true end
  end
  return true
end
function Window.toast(opts)
  opts = opts or {}
  local seconds = tonumber(opts.time)
  if not isFiniteNumber(seconds) then seconds = 4 end
  seconds = math.clamp(seconds, 1, 30)
  pcall(function()
    Rayfield:Notify({
      Title = tostring(opts.title or "Build an AI"),
      Content = tostring(opts.text or ""),
      Duration = seconds,
    })
  end)
end

-- ---------------------------------------------------------------- hub:page / page:section / section:toggle...
-- Each page is built in two steps: the farm describes its sections, then every element is made in order, so the
-- order on screen is the order of the sections even when the farm adds to one of them later.
local building = false
local ID_LABEL = { activity = "Status", info = "Now", check = "Log" }

local function newSection(page, spec)
  local section = { spec = spec or {}, items = {} }
  local function add(item) section.items[#section.items + 1] = item return item end
  local function registerUi(id, push)
    if ui[id] then B.fault("ui.duplicate", tostring(id)) end
    ui[id] = { push = push }
  end

  function section:note(s)
    s = s or {}
    local handle = { text = tostring(s.text or ""), shown = nil, element = nil }
    -- a real frame flag (the original was a constant { Parent = true }): false until the element exists,
    -- false again after stop()/reject. Farm status jobs guard on frame.Parent and skip their whole
    -- recompute (statusLine(), scans, string building) while it is false.
    local frame = { Parent = false }
    handle.frame = frame
    local asLabel = s.icon == "check"
    function handle.get() return handle.text end
    function handle.set(text)
      text = tostring(text or "")
      if #text > 1024 then text = string.sub(text, 1, 1024) end
      if text == handle.text and handle.shown == text then return end
      handle.text = text
      local element = handle.element
      if element and handle.shown ~= text then
        local okSet, errSet = pcall(function()
          if asLabel then element:Set(text ~= "" and text or " ")
          else element:Set({ Title = ID_LABEL[s.icon] or "Info", Content = text ~= "" and text or " " }) end
        end)
        if okSet then handle.shown = text else B.fault("note.set", errSet) end
        -- on failure shown stays behind, so the next tick retries instead of believing the text is on screen
      end
    end
    handle.create = function(tab)
      local shown = handle.text ~= "" and handle.text or " "
      if asLabel then handle.element = tab:CreateLabel(shown)
      else handle.element = tab:CreateParagraph({ Title = ID_LABEL[s.icon] or "Info", Content = shown }) end
      handle.shown = handle.text
      frame.Parent = true
    end
    noteHandles[#noteHandles + 1] = handle
    return add(handle)
  end

  function section:button(s)
    s = s or {}
    return add({ create = function(tab)
      tab:CreateButton({ Name = tostring(s.label or s.text or "Button"), Callback = function()
        if s.run then B.try("button." .. tostring(s.id), s.run) end
      end })
    end })
  end

  function section:toggle(s)
    s = s or {}
    Config.define(s.id, s.default == true)
    return add({ create = function(tab)
      local element = tab:CreateToggle({ Name = tostring(s.label or s.id), CurrentValue = Config.get(s.id) == true, Callback = function(value)
        if building or pushing[s.id] then return end
        Config.set(s.id, value == true)
      end })
      registerUi(s.id, function(value) element:Set(value == true) end)
    end })
  end

  function section:slider(s)
    s = s or {}
    local minV, maxV = tonumber(s.min), tonumber(s.max)
    if not isFiniteNumber(minV) then minV = 0 end
    if not isFiniteNumber(maxV) or maxV <= minV then
      maxV = minV + 100
      B.fault("slider." .. tostring(s.id), "bad range in spec, using " .. minV .. ".." .. maxV)
    end
    local stepV = tonumber(s.step)
    if not isFiniteNumber(stepV) or stepV <= 0 then stepV = 1 end
    Config.define(s.id, s.default, { min = minV, max = maxV, step = stepV })
    return add({ create = function(tab)
      local current = Config.get(s.id)
      if not isFiniteNumber(current) then current = math.clamp(tonumber(s.default) or minV, minV, maxV) end
      local element = tab:CreateSlider({ Name = tostring(s.label or s.id), Range = { minV, maxV }, Increment = stepV,
        Suffix = s.suffix ~= nil and tostring(s.suffix) or nil, CurrentValue = current, Callback = function(value)
          if building or pushing[s.id] then return end
          Config.set(s.id, value)
        end })
      registerUi(s.id, function(value)
        local v = tonumber(value)
        element:Set(isFiniteNumber(v) and v or current)
      end)
    end })
  end

  -- a choice of several: options are { id, label } pairs, the value is the list of chosen ids
  function section:multi(s)
    s = s or {}
    local allowedIds = {}
    for _, option in ipairs(s.options or {}) do
      if type(option) == "table" and type(option[1]) == "string" then allowedIds[#allowedIds + 1] = option[1] end
    end
    Config.define(s.id, s.default or {}, { options = allowedIds })
    return add({ create = function(tab)
      local labelOf, idOf, names = {}, {}, {}
      for _, option in ipairs(s.options or {}) do
        if type(option) == "table" then
          local id, label = option[1], option[2] or option[1]
          if type(id) == "string" and type(label) == "string" then
            if idOf[label] ~= nil then
              B.fault("multi." .. tostring(s.id), "duplicate option label skipped: " .. label)
            elseif labelOf[id] == nil then
              labelOf[id], idOf[label] = label, id
              names[#names + 1] = label
            end
          end
        end
      end
      local function toNames(list)
        local out = {}
        for _, id in ipairs(list or {}) do if labelOf[id] then out[#out + 1] = labelOf[id] end end
        return out
      end
      local element = tab:CreateDropdown({ Name = tostring(s.label or s.id), Options = names, CurrentOption = toNames(Config.get(s.id)),
        MultipleOptions = true, Callback = function(chosen)
          if building or pushing[s.id] then return end
          local list = {}
          for _, label in ipairs(type(chosen) == "table" and chosen or { chosen }) do
            if idOf[label] then list[#list + 1] = idOf[label] end
          end
          Config.set(s.id, list)
        end })
      registerUi(s.id, function(value) element:Set(toNames(value)) end)
    end })
  end

  page.sections[#page.sections + 1] = section
  return section
end

local hub = {}
function hub:page(spec)
  if type(spec) ~= "table" or type(spec.build) ~= "function" then
    B.fault("page.invalid", tostring(spec and spec.id))
    return
  end
  local page = { sections = {} }
  function page:section(s) return newSection(page, s) end
  local okBuild, err = xpcall(spec.build, trace, page)
  if not okBuild then B.fault("page." .. tostring(spec.id), err) end

  local tab
  local okTab, made = pcall(function() return RFWindow:CreateTab(tostring(spec.title or spec.id), spec.icon) end)
  if okTab and made then tab = made else
    local okPlain, plain = pcall(function() return RFWindow:CreateTab(tostring(spec.title or spec.id)) end)
    if okPlain then tab = plain end
  end
  if not tab then B.fault("page." .. tostring(spec.id), "the tab could not be made") return end

  local function buildAll()
    for _, section in ipairs(page.sections) do
      B.try("section", function()
        tab:CreateSection(tostring(section.spec.title or ""))
        for _, item in ipairs(section.items) do
          if item.create then B.try("element", item.create, tab) end
        end
      end)
    end
  end
  building = true
  local okAll, errAll = xpcall(buildAll, trace)
  building = false -- guaranteed reset even if the loop itself throws: callbacks must not stay muted for ever
  if not okAll then B.fault("page." .. tostring(spec.id), errAll) end
end

B.util, B.Window, B.Motion, B.Config = util, Window, Motion, Config
if internals then
  internals.B, internals.Config, internals.Motion = B, Config, Motion
  internals.Window, internals.util, internals.hub = Window, util, hub
  internals.jobsByScope, internals.noteHandles = jobsByScope, noteHandles
  internals.stop = function() if stopImpl then stopImpl() end end
  internals.rayfieldCommit, internals.rayfieldUrl = RAYFIELD_COMMIT, RAYFIELD_URL
end

-- ---------------------------------------------------------------- the farm itself (eight parts of BasedHub.lua)
-- Build an AI: all eight parts extracted from BasedHub.lua (BUILD of 2026-12-19)
-- Source: github.com/Mrzaytoon/based-hub. No LICENSE file in the repo: the author's rights apply. Personal use only; ask before sharing.
-- Each part is a 'do ... end' block that expects the hub's globals (B, S, Config, Window, Motion, util). See the list at the end of this file.
-- Revision: the eight parts are byte-identical to the supplied original except six marked fixes in buildai.lua
-- (subject() nil-player guard, refusal-reason cap, invoke() timeout circuit breaker, helpOrders pruning,
-- machineCache FIFO eviction, BA.tries sweep). Each is flagged with a "revision:" comment where it lands.

-- ################ lines 53643-55385 ################
do -- buildai.lua
-- ============================================================================
--  Build an AI   build the rigs, wire them, train the model, grow the data centre: by itself
--
--  Read from the game on 2026-12-09 (place 125668991074299, universe 10776505075, version 397: the client
--  decompiled, and the live state of the alt docidictimpi taken from a fresh start through the tutorial):
--
--   * Every action is one of the game's own RemoteFunctions in ReplicatedStorage.Shared.RBXUtil.Net, named
--     "RF/<name>". The server answers (ok, reason or value, text). Measured shapes:
--       PartIntent  Take(uid) / Seat(part, case, "Board/Cpu") / PutDown(uid, CFrame) / OpenBox(uid) /
--                   Flatten(openBox) / Power(case)  (Power TOGGLES: off = Running false, Need "", Blink Off)
--       PowerIntent Take(plug) / Plug(heldPlug, host, port): plugging one end answers (true, "Held", otherEnd),
--                   the other end is then in the hands; host = the instance with a HostKind attribute (the
--                   case Model, the Outlet MeshPart, the Router Model), port = its Attachment "Port_<id>" less
--                   "Port_".
--       TrainingIntent StartRun(nil) / PauseRun(bool)     ShopIntent Buy(id, count, nil) / Sell(uid)
--       BreakerIntent(circuit, true)   PremisesIntent Buy(tier)   ContractorIntent Order(job)
--       CrateIntent("Daily", "Daily")  RedeemCodeRF(code)         RE/DoorIntent:FireServer(doorModel) toggles
--   * Reach: Take and Seat are taken from 10 studs, refused from 12 ("TooFar"). Nothing else is checked: the
--     body is simply stood beside each thing.
--   * Taking a part out of a running machine switches it off; the run waits (it does not fail). A seat, a plug,
--     a power press: ~40 ms each. Limits: parts and cables 30 per 3 s, the shop 8 per 4 s, training 12 per 4 s.
--   * The money and the run are in the save the game replicates (Client.Init.Data.DataController:GetLocalData()
--     .Data: Economy.Cash, Training.{Gen, Grade, Run}, Premises.Tier, Shop.DailyAt). The rules the server runs
--     are shared: Shared.Core.Machine (Sockets, Seat, Remove, Compute, Draw, BootCheck), Economy.Catalogue,
--     Training, and the numbers in Balancing.Core (Hardware, Training, Power, Heat, Moving, Contractor).
--   * A machine's compute is the sum of its cards, halved if RAM < what the cards need, halved again if its draw
--     is over its fans' airflow (Machine.Compute). The breaker panel says each circuit's watts, capacity, on/off.
--   * Never sent from here: ResetProgressRF, ShopTestBuy, AdminAnnounce, QATeleport, LiveEvent, AccessIntent,
--     SkinIntent, OwnsGamepassViaGems, anything Robux, the Cmdr remotes. Only the names below can be sent at all.
--
--  The parts (games/buildai_*.lua) each own one thing: the run and the room, the rigs and the shop, the
--  rewards and the moves. This file is what they share: the game, the hands, and one worker that does one
--  job at a time, the most urgent first.
--
--  Read again on 2026-12-16 (version 676, dump Volt\workspace\dumps\125668991074299\676): the same intents, and new
--  ones for the late game: BuildIntent ("BuyLand"; (nil, "Crew", n); (nil, "Start", n)), ArchitectIntent ("Hire",
--  "Coffee"), StaffIntent (answers one table {Ok, Text, Code}: "HireApplicant", "LetGo", "Order" {Bay, Kind},
--  "UpgradeAll" {Kind, Row}, "Cancel"), DealIntent ("Sign" n, "Skip" n, "Drop" id, "Collect" id). Shop items unlock
--  by Shared.Core.Economy.Unlocked(item, {Gen, Premises, HandBuilt}) (the save's HandBuilt set: a ready-built node
--  opens once one of its class was built by hand). Income is paid on at most the model's DemandCap of served TF;
--  during a run every TF over the cap trains (Shared.Core.Training.Rates). Never sent: SkipTarget, TesterIntent,
--  DealerIntent, SaveSlotRF, GiftIntent, CompanyRF (Robux, testers, cars, save slots, gifts, the company name).
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util

local BA = { parts = {}, log = {}, calls = 0, refused = 0, reasons = {}, started = false, closed = 0, did = {} }
B.BuildAI = BA
BA.PLACE, BA.UNIVERSE, BA.VERSION = 125668991074299, 10776505075, 676

-- ---------------------------------------------------------------- remotes
-- The only names that can be sent, with the server's own rate (count per seconds), kept a little under it.
local FUNCTIONS = {
  PartIntent = { 24, 3 }, PowerIntent = { 24, 3 }, BreakerIntent = { 6, 3 }, TrainingIntent = { 10, 4 }, ShopIntent = { 7, 4 },
  PremisesIntent = { 2, 3 }, ContractorIntent = { 3, 3 }, CoffeeIntent = { 10, 4 }, CrateIntent = { 3, 4 }, RedeemCodeRF = { 3, 4 },
  BuildIntent = { 3, 1 }, ArchitectIntent = { 3, 1 }, StaffIntent = { 3, 1 }, DealIntent = { 6, 4 },
}
local EVENTS = { DoorIntent = { 6, 3 } }
BA.FUNCTIONS, BA.EVENTS = FUNCTIONS, EVENTS

local sent = {}
local function slot(name, limit)
  local list = sent[name]
  if not list then
    list = {}
    sent[name] = list
  end
  local count, per = limit[1], limit[2]
  while B.alive do
    local now = os.clock()
    while list[1] and now - list[1] > per do table.remove(list, 1) end
    if #list < count then
      list[#list + 1] = now
      return true
    end
    task.wait(math.max(0.03, per - (now - list[1]) + 0.01))
  end
  return false
end
function BA.net()
  local shared = S.ReplicatedStorage:FindFirstChild("Shared")
  local rbx = shared and shared:FindFirstChild("RBXUtil")
  return rbx and rbx:FindFirstChild("Net")
end
local remotes = {}
local function remote(kind, name)
  local key = kind .. "/" .. name
  local found = remotes[key]
  if found and found.Parent then return found end
  local net = BA.net()
  found = net and net:FindFirstChild(key)
  remotes[key] = found
  return found
end
local reasonsCount = 0 -- revision: distinct-key cap for BA.reasons (see BA.refusedFor)
function BA.refusedFor(name, reason)
  BA.refused += 1
  -- (a sale refused on a mate's lot as "Not yours": the server does not let this helper sell there, whatever the owner's
  -- Sell switch says; measured 2026-12-18. Nothing is sold or taken apart for selling on that lot after it)
  if name == "ShopIntent" and reason == "NotYours" and BA.help then BA.noSell[BA.help.lot] = true end
  local key = name .. ":" .. tostring(reason)
  -- revision: reason strings come from the server response; cap distinct keys kept (the refused total still counts)
  if BA.reasons[key] then BA.reasons[key] += 1
  elseif reasonsCount < 256 then reasonsCount += 1 BA.reasons[key] = 1 end
  BA.lastRefusal = { at = os.clock(), name = name, reason = reason }
end
local netDownUntil = 0 -- revision: circuit breaker after an invoke timeout (see invoke)
local function invoke(name, args)
  local limit = FUNCTIONS[name]
  if not limit then return false, "Never" end
  local rf = remote("RF", name)
  if not (rf and rf:IsA("RemoteFunction")) then return false, "NoRemote" end
  if os.clock() < netDownUntil then return false, "Unloaded" end -- revision: a peer invoke just timed out; do not pile up more unanswered ones
  if not slot(name, limit) then return false, "Unloaded" end
  local box = { done = false }
  BA.calls += 1
  task.spawn(function()
    local out = table.pack(pcall(function() return rf:InvokeServer(table.unpack(args, 1, args.n)) end))
    box.out, box.done = out, true
  end)
  local started = os.clock()
  while not box.done do
    if not B.alive then return false, "Unloaded" end
    if os.clock() - started > 10 then netDownUntil = os.clock() + 5 return false, "Timeout" end -- revision: 5 s breaker
    task.wait()
  end
  B.identity()
  local out = box.out
  if not out[1] then return false, "Error", tostring(out[2]) end
  -- (some intents answer one table: { Success, Message }; the technicians' { Ok, Text, Code })
  if type(out[2]) == "table" and out[2].Success ~= nil then
    return out[2].Success == true, out[2].Reason or out[2].Message, out[2].Message
  end
  if type(out[2]) == "table" and out[2].Ok ~= nil then
    return out[2].Ok == true, out[2].Code or out[2].Text, out[2].Text
  end
  return out[2] == true, out[3], out[4]
end
-- Asks one of the game's own intents: ok, value (or the refusal's reason), text. "Slow down" is waited out once.
function BA.call(name, ...)
  local args = table.pack(...)
  local ok, value, text = invoke(name, args)
  if not ok and value == "Busy" then
    task.wait(0.6)
    ok, value, text = invoke(name, args)
  end
  if not ok then BA.refusedFor(name, value) end
  return ok, value, text
end
function BA.fire(name, ...)
  local limit = EVENTS[name]
  if not limit then return false end
  local re = remote("RE", name)
  if not (re and re:IsA("RemoteEvent")) then return false end
  if not slot(name, limit) then return false end
  BA.calls += 1
  re:FireServer(...)
  return true
end

-- ---------------------------------------------------------------- the game's own modules
local mods = {}
local function need(key, node)
  local cached = mods[key]
  if cached then return cached end
  if type(require) ~= "function" or not (node and node:IsA("ModuleScript")) then return nil end
  local ok, value = pcall(require, node)
  B.identity()
  if ok and type(value) == "table" then
    mods[key] = value
    return value
  end
  return nil
end
-- ReplicatedStorage.Balancing.Core.<name>: the game's own numbers
function BA.bal(name)
  local bal = S.ReplicatedStorage:FindFirstChild("Balancing")
  local core = bal and bal:FindFirstChild("Core")
  return need("bal." .. name, core and core:FindFirstChild(name))
end
-- ReplicatedStorage.Shared.Core.<name>: the game's own rules, the ones the server runs
function BA.core(name)
  local shared = S.ReplicatedStorage:FindFirstChild("Shared")
  local core = shared and shared:FindFirstChild("Core")
  return need("core." .. name, core and core:FindFirstChild(name))
end
local function clientFolder()
  local scripts = B.LP:FindFirstChild("PlayerScripts")
  return scripts and scripts:FindFirstChild("Client")
end
-- one of the game's client controllers (StateManager.<name>), as the game loaded it
function BA.controller(name)
  local client = clientFolder()
  local manager = need("state", client and client:FindFirstChild("StateManager"))
  local found = manager and manager[name]
  return type(found) == "table" and found or nil
end
-- (a call into the game's code, its answer or nil: the game's helpers are not ours to let throw)
function BA.ask(fn, ...)
  if type(fn) ~= "function" then return nil end
  local out = table.pack(pcall(fn, ...))
  B.identity()
  if not out[1] then return nil end
  return table.unpack(out, 2, out.n)
end

-- ---------------------------------------------------------------- helping a mate
-- The game lets a player build on a friend's lot ("HELPING <NAME>: You can build on this lot", Balancing.Core.Access):
-- a helper can always carry, seat, plug, flip breakers, open doors and start a run; the owner switches on Order (paid
-- from the owner's cash, delivered to the owner's door), Sell and Bin (paid to the owner), Electrician and Move. The mate
-- is picked on purpose: standing on their lot, "Help the lot I'm on" (the game's own LotAccess.Helping: a lot another
-- owns that lets this player build). Never by where the body happens to be: on 2026-12-18 a first version did, the body
-- stood on a neighbour's lot (any friend's lot lets one build) and the hub started working a stranger's farm. The mate's
-- cash, generation, premises and hand-built classes are read as the lot shows them to helpers (HelpCash, HelpGen,
-- HelpHandBuilt, HelpPending, Premises: Access.Order.View), the run's state from the mate's own Player (TrainPhase,
-- Glitch, SiteCompute, DemandCap ...), and orders go out for the mate (ShopIntent Buy's fourth argument: the owner's
-- UserId, Client.Screen.Apps.Shop.Order). Helping ends with "Back to my lot", or when the mate leaves or stops letting
-- this player build. Not kept across sessions.
BA.help = nil
BA.mateId = nil
BA.helpOrders = {}
function BA.helpingLot()
  local mate = BA.mateId
  if not mate then
    BA.help = nil
    return nil
  end
  local access = BA.core("LotAccess")
  local lot = access and BA.ask(access.LotOfOwner, mate)
  if not (lot and lot.Parent and BA.ask(access.CanLocal, lot, B.LP.UserId, "Build") == true) then
    -- (the mate left, moved, or no longer lets this player build: back to its own lot)
    BA.mateId, BA.help = nil, nil
    BA.note("Stopped helping: that lot is gone or no longer lets you build.")
    return nil
  end
  if not (BA.help and BA.help.lot == lot) then
    BA.help = { lot = lot, owner = mate }
    BA.helpOrders = {}
  end
  BA.help.player = S.Players:GetPlayerByUserId(mate)
  return BA.help
end
-- Starts helping the owner of the lot this player stands on now (one that lets it build). ok, the mate's name or why not
function BA.helpHere()
  local access = BA.core("LotAccess")
  local lot, owner = nil, nil
  if access then lot, owner = BA.ask(access.Helping) end
  if not (lot and type(owner) == "number") then return false, "Stand on your mate's lot first (one that lets you build)." end
  BA.mateId = owner
  BA.helpingLot()
  local player = S.Players:GetPlayerByUserId(owner)
  return true, player and player.DisplayName or "your mate"
end
function BA.helpStop()
  BA.mateId, BA.help = nil, nil
end
-- May this be done on the lot worked now (always on its own; on a mate's lot what the mate switched on: "Order", "Sell",
-- "Bin", "Electrician", "Move")
BA.noSell = setmetatable({}, { __mode = "k" })
function BA.may(action)
  local help = BA.help
  if not help then return true end
  if action == "Sell" and BA.noSell[help.lot] then return false end
  local access = BA.core("LotAccess")
  return access ~= nil and BA.ask(access.CanLocal, help.lot, B.LP.UserId, action) == true
end
-- whose run and money the lot serves: this player, or the mate helped
function BA.subject()
  local help = BA.help
  return (help and help.player) or B.LP -- revision: help.player can be nil (mate just left): fall back to the local player
end
function BA.ownerId()
  local help = BA.help
  return help and help.owner or B.LP.UserId
end

-- ---------------------------------------------------------------- the save
local dataController
function BA.data()
  if not dataController then
    local client = clientFolder()
    local init = client and client:FindFirstChild("Init")
    local folder = init and init:FindFirstChild("Data")
    dataController = need("data", folder and folder:FindFirstChild("DataController"))
    if not dataController then return nil end
  end
  local ok, replica = pcall(dataController.GetLocalData, dataController)
  B.identity()
  if ok and type(replica) == "table" and type(replica.Data) == "table" then return replica.Data end
  return nil
end
-- (the cash the lot worked now may spend: the mate's, as the lot shows it to helpers, only when orders are allowed)
function BA.cash()
  local help = BA.help
  if help then return BA.may("Order") and (tonumber(help.lot:GetAttribute("HelpCash")) or 0) or 0 end
  local data = BA.data()
  return data and type(data.Economy) == "table" and tonumber(data.Economy.Cash) or 0
end
-- the last generation shipped (-1 before the first)
function BA.gen()
  local help = BA.help
  if help then return tonumber(help.lot:GetAttribute("HelpGen")) or -1 end
  local data = BA.data()
  return data and type(data.Training) == "table" and tonumber(data.Training.Gen) or -1
end
function BA.training()
  if BA.help then
    return { Gen = BA.gen(), Grade = BA.subject():GetAttribute("Grade"), Run = BA.run() }
  end
  local data = BA.data()
  return data and type(data.Training) == "table" and data.Training or {}
end
function BA.run()
  if BA.help then
    -- (a mate's run as their Player shows it: a phase while one runs; its pause is not shown to a helper)
    local phase = BA.subject():GetAttribute("TrainPhase")
    local active = type(phase) == "string" and phase ~= ""
    return { Active = active, Paused = false, Gen = active and BA.gen() + 1 or nil }
  end
  local run = BA.training().Run
  return type(run) == "table" and run or {}
end
function BA.tier()
  local help = BA.help
  if help then
    local premises = help.lot:GetAttribute("Premises")
    return type(premises) == "string" and premises ~= "" and premises or "Garage"
  end
  local data = BA.data()
  return data and type(data.Premises) == "table" and data.Premises.Tier or "Garage"
end
local TIERS = { "Garage", "Apartment", "SmallWarehouse", "BigWarehouse" }
function BA.tiers()
  local moving = BA.bal("Moving")
  return moving and type(moving.Order) == "table" and moving.Order or TIERS
end
function BA.tierIndex(tier)
  for index, name in ipairs(BA.tiers()) do
    if name == tier then return index end
  end
  return 1
end
function BA.orders()
  local help = BA.help
  if help then
    -- (a mate's orders are in the mate's save: the ones this hub sent for the lot in the last two minutes, and as many
    -- more as the lot says are pending)
    local out = {}
    local now = os.clock()
    -- revision: prune expired orders in place; the list otherwise grows for the whole session
    for index = #BA.helpOrders, 1, -1 do
      if now - BA.helpOrders[index].at >= 120 then table.remove(BA.helpOrders, index) end
    end
    for _, order in ipairs(BA.helpOrders) do
      if now - order.at < 120 then out[#out + 1] = { Id = order.id, Count = order.count } end
    end
    for _ = #out + 1, math.min(tonumber(help.lot:GetAttribute("HelpPending")) or 0, 20) do out[#out + 1] = {} end
    return out
  end
  local data = BA.data()
  local orders = data and type(data.Economy) == "table" and data.Economy.Orders
  return type(orders) == "table" and orders or {}
end
-- what is on its way, by id: count
function BA.coming()
  local out = {}
  for _, order in pairs(BA.orders()) do
    if type(order) == "table" and order.Id then out[order.Id] = (out[order.Id] or 0) + (tonumber(order.Count) or 1) end
  end
  return out
end
function BA.ready()
  if B.LP:GetAttribute("DataLoaded") ~= true then return false, "data" end
  local humanoid = B.humanoid()
  if not humanoid or humanoid.Health <= 0 or not B.root() then return false, "body" end
  return true
end

-- ---------------------------------------------------------------- the catalogue
local rows
-- every part the game knows, by id (Balancing.Core.Hardware.Parts): Kind, Price, Compute, Watts, RamGB, RamNeedGB, ...
function BA.rows()
  if rows then return rows end
  local hardware = BA.bal("Hardware")
  if not (hardware and type(hardware.Parts) == "table") then return {} end
  rows = {}
  for _, row in ipairs(hardware.Parts) do
    if type(row) == "table" and row.Id then rows[row.Id] = row end
  end
  return rows
end
function BA.row(id) return id and BA.rows()[id] or nil end
local shop
-- what the shop sells, by id (Economy.Catalogue): Price, Kind, Source, Box, Unlock
function BA.shop()
  if shop then return shop end
  local economy = BA.core("Economy")
  local groups = economy and BA.ask(economy.Catalogue)
  if type(groups) ~= "table" then return {} end
  local out = {}
  for _, group in ipairs(groups) do
    for _, item in ipairs(type(group) == "table" and type(group.Items) == "table" and group.Items or {}) do
      if type(item) == "table" and item.Id then out[item.Id] = item end
    end
  end
  if next(out) then shop = out end
  return out
end
-- the premises order the shop's unlocks count in: the street's four, then the desert hall
local PREMISES_ORDER = { "Garage", "Apartment", "SmallWarehouse", "BigWarehouse", "DesertHall" }
-- the highest premises this save has: the street site's tier, or the desert hall once it stands
function BA.topPremises()
  -- (a mate's lot: its own premises, as the store reckons them for a helper)
  if BA.help then return BA.tier() end
  if BA.hallBuilt() then return "DesertHall" end
  return BA.tier()
end
-- One rule for the hall's completion, shared by premises, technicians and Services.
function BA.hallBuilt()
  local data = BA.data()
  local desert = data and type(data.Sites) == "table" and data.Sites.Desert
  local build = type(desert) == "table" and desert.Build
  local phases = BA.bal("Build")
  local all = phases and type(phases.Phases) == "table" and #phases.Phases or 7
  return type(build) == "table" and all > 0 and (tonumber(build.Phase) or 0) >= all
end
function BA.unlockContext()
  local help = BA.help
  if help then
    -- (the context the game's own store builds for a helper: Client.Screen.Apps.Shop.Helping)
    local access = BA.core("LotAccess")
    local hand = {}
    for key in pairs(access and BA.ask(access.ParseCsv, help.lot:GetAttribute("HelpHandBuilt")) or {}) do hand[key] = 0 end
    return { Foreign = true, Gen = BA.gen(), Premises = BA.tier(), HandBuilt = hand, Cash = BA.cash(),
      Pending = tonumber(help.lot:GetAttribute("HelpPending")) or 0 }
  end
  local data = BA.data()
  return { Gen = BA.gen(), Premises = BA.topPremises(), HandBuilt = data and type(data.HandBuilt) == "table" and data.HandBuilt or {} }
end
function BA.unlockOk(unlock, item)
  -- (the game's own rule, Shared.Core.Economy.Unlocked: generation, premises, a node class built by hand)
  local economy = BA.core("Economy")
  if economy and type(economy.Unlocked) == "function" and item then
    local ok = BA.ask(economy.Unlocked, item, BA.unlockContext())
    if ok ~= nil then return ok == true end
  end
  if type(unlock) ~= "table" then return true end
  if unlock.Gen and BA.gen() < tonumber(unlock.Gen) then return false end
  if unlock.Premises then
    local have, want = 1, 99
    for index, name in ipairs(PREMISES_ORDER) do
      if name == BA.topPremises() then have = index end
      if name == unlock.Premises then want = index end
    end
    if have < want then return false end
  end
  if unlock.HandBuilt and not BA.unlockContext().HandBuilt[unlock.HandBuilt] then return false end
  return true
end
-- in the shop, open to this save, and for sale at all (Exclusive parts come from crates only)
function BA.buyable(id)
  local item = BA.shop()[id]
  if not item then return false end
  local row = BA.row(id)
  if row and (row.Exclusive or row.Sold == false) then return false end
  return BA.unlockOk(item.Unlock or (row and row.Unlock), item)
end
function BA.price(id)
  local item = BA.shop()[id]
  local row = BA.row(id)
  return tonumber(item and item.Price) or tonumber(row and row.Price) or math.huge
end
-- a part the sell lock holds (crate parts from tests, gifts, Robux): never offered for sale
function BA.locked(entry)
  local model = entry and entry.model
  return model ~= nil and (model:GetAttribute("Locked") == true or model:GetAttribute("LockedIn") ~= nil)
end

-- ---------------------------------------------------------------- the money: what a TF earns now
-- The model's demand cap, its pay per TF a minute (grade counted), and whether a run is training now.
function BA.economy()
  local training = BA.bal("Training")
  local gen = BA.gen()
  local row = training and type(training.Generations) == "table" and training.Generations[gen + 1]
  local grades = training and training.Grades or {}
  local grade = grades[tostring(BA.training().Grade or "B")] or { Pay = 1 }
  local run = BA.run()
  return {
    cap = tonumber(BA.subject():GetAttribute("DemandCap")) or tonumber(row and row.DemandCap) or 0,
    pay = (tonumber(row and row.PayPerTF) or 0) * (tonumber(grade.Pay) or 1),
    compute = tonumber(BA.subject():GetAttribute("SiteCompute")) or 0,
    paid = tonumber(BA.subject():GetAttribute("SitePaidTF")) or 0,
    incomePerMin = tonumber(BA.subject():GetAttribute("IncomePerMin")) or 0,
    training = run.Active == true and not run.Paused,
  }
end
-- Is the next model out of reach here (it needs a bigger building, or none is left)? Then compute past the cap earns
-- nothing until the move: the money goes to the move instead.
function BA.nextWaits()
  local training = BA.bal("Training")
  local list = training and type(training.Generations) == "table" and training.Generations or {}
  local nextRow = list[BA.gen() + 2]
  if not nextRow then return true, "max" end
  if nextRow.NeedsPremises then
    local have, want = 0, 99
    for index, name in ipairs(PREMISES_ORDER) do
      if name == BA.topPremises() then have = index end
      if name == nextRow.NeedsPremises then want = index end
    end
    if have < want then return true, nextRow.NeedsPremises end
  end
  return false
end

-- ---------------------------------------------------------------- the machine classes (Balancing.Core.Machines.Classes)
-- Every machine the game knows a full build of: its case, every part by socket, what it computes and draws full, its
-- price in parts, the card and how many, and the shop's ready-built one (Shop.Prebuilt) where there is one. The rows
-- whose parts can all be bought now are the ones the planner aims at.
local classCache
function BA.classes()
  if classCache then return classCache end
  local machines = BA.bal("Machines")
  local shopTable = BA.bal("Shop")
  local M = BA.core("Machine")
  if not (machines and type(machines.Classes) == "table" and M) then return {} end
  local prebuilt = {}
  local items = shopTable and type(shopTable.Prebuilt) == "table" and type(shopTable.Prebuilt.Items) == "table" and shopTable.Prebuilt.Items or {}
  for itemId, item in pairs(items) do
    if type(item) == "table" and item.Class then prebuilt[item.Class] = itemId end
  end
  local out = {}
  for id, class in pairs(machines.Classes) do
    if type(class) == "table" and class.Case and type(class.Parts) == "table" then
      local machine = BA.ask(M.New, class.Case)
      local price = BA.price(class.Case)
      local card, slots = nil, 0
      for _, row in ipairs(class.Parts) do
        if machine then machine = BA.with(machine, row.Socket, row.Part) end
        price += BA.price(row.Part)
        local partRow = BA.row(row.Part)
        if partRow and partRow.Kind == "Gpu" then
          card = row.Part
          slots += 1
        end
      end
      local tf, draw = 0, 0
      if machine then tf, draw = BA.rate(machine) end
      local caseRow = BA.row(class.Case) or {}
      out[id] = { id = id, name = class.Name or id, case = class.Case, parts = class.Parts, premises = class.Premises, card = card, slots = slots,
        tf = tf, draw = draw, price = price, server = caseRow.Form == "Server", liquid = caseRow.Liquid == true or (BA.row(card or "") or {}).Form == "Liquid",
        prebuilt = prebuilt[id] }
    end
  end
  if next(out) then classCache = out end
  return out
end
-- a class whose every part (case and all) the shop sells to this save now
function BA.classBuyable(class)
  if not (class and BA.buyable(class.case)) then return false end
  for _, row in ipairs(class.parts) do
    if not BA.buyable(row.Part) then return false end
  end
  return true
end

-- ---------------------------------------------------------------- machines, as the game reckons them
local machineCache, machineCount, machineOrder = {}, 0, {} -- revision: machineOrder is the FIFO eviction queue for machineCache
-- a machine's model -> the game's own machine table (Machine.Deserialise of its MachineJson)
function BA.machineOf(model)
  local json = model and model:GetAttribute("MachineJson")
  if type(json) ~= "string" then return nil end
  local hit = machineCache[json]
  if hit then return hit end
  local M = BA.core("Machine")
  if not M then return nil end
  local ok, raw = pcall(S.HttpService.JSONDecode, S.HttpService, json)
  if not ok or type(raw) ~= "table" then return nil end
  local machine = BA.ask(M.Deserialise, raw)
  if type(machine) ~= "table" then return nil end
  machineCount += 1
  machineCache[json] = machine
  machineOrder[#machineOrder + 1] = json
  -- revision: evict the oldest 64 entries instead of dropping the whole cache at once
  -- (the clear-all made the next scans re-deserialise every machine in one burst)
  if machineCount > 400 then
    for _ = 1, 64 do
      local oldest = table.remove(machineOrder, 1)
      if oldest and machineCache[oldest] then machineCache[oldest] = nil machineCount -= 1 end
    end
  end
  return machine
end
-- What the server would make of it, its parts alone (power and network aside): compute, draw, boots, the need.
function BA.rate(machine)
  local M = BA.core("Machine")
  if not (M and machine) then return 0, 0, false, nil end
  local fine, need = BA.ask(M.BootCheck, machine)
  local boots = fine == true or (type(need) == "table" and need.Check == "Context")
  local compute = tonumber((BA.ask(M.Compute, machine))) or 0
  local draw = tonumber((BA.ask(M.Draw, machine))) or 0
  return boots and compute or 0, draw, boots, (fine ~= true) and need or nil
end
function BA.sockets(machine)
  local M = BA.core("Machine")
  local list = M and machine and BA.ask(M.Sockets, machine)
  return type(list) == "table" and list or {}
end
function BA.summary(machine)
  local M = BA.core("Machine")
  local out = M and machine and BA.ask(M.Summary, machine)
  return type(out) == "table" and out or {}
end
-- the machine with `path` emptied (and what came out), or nil
function BA.without(machine, path)
  local M = BA.core("Machine")
  if not M then return nil end
  local after, removed = BA.ask(M.Remove, machine, path)
  if type(after) ~= "table" then return nil end
  return after, removed
end
-- the machine with a part of `id` in `path`, or nil and why not
local fakeUid = 0
function BA.with(machine, path, id)
  local M = BA.core("Machine")
  if not M then return nil, "nomodule" end
  fakeUid += 1
  local part = BA.ask(M.NewPart, id, "plan" .. fakeUid)
  if type(part) ~= "table" then return nil, "nopart" end
  local after, why = BA.ask(M.Seat, machine, path, part)
  if type(after) ~= "table" then return nil, why end
  return after
end

-- ---------------------------------------------------------------- the lot
-- The lot worked now: the mate's one being helped ("Help my mate"), else this player's own.
function BA.lot()
  local help = BA.helpingLot()
  if help then return help.lot end
  local cached = BA.lotModel
  if cached and cached.Parent and cached:GetAttribute("OwnerUserId") == B.LP.UserId then return cached end
  BA.lotModel = nil
  local street = workspace:FindFirstChild("Street")
  local lots = street and street:FindFirstChild("Lots")
  for _, lot in ipairs(lots and lots:GetChildren() or {}) do
    if lot:GetAttribute("OwnerUserId") == B.LP.UserId then
      BA.lotModel = lot
      return lot
    end
  end
  return nil
end
-- The player's desert lot (workspace.Desert.Lots), where manual installs happen. BA.lot() is always the street.
function BA.desertLot()
  local folder = workspace:FindFirstChild("Desert")
  local lots = folder and folder:FindFirstChild("Lots")
  for _, lot in ipairs(lots and lots:GetChildren() or {}) do
    if lot:GetAttribute("OwnerUserId") == B.LP.UserId then return lot end
  end
  return nil
end
-- What a box is, by its part id (Balancing.Core.Bulk.Roles): "Pack" (parts of one kind in one carton, they come out one
-- at a time), "LeadBox" (leads or small devices), "Pallet", "Container"; nil for a plain box.
-- From the small warehouse up, two or more of one thing in one order come packed so (Shared.Core.Bulk.Plan). Measured
-- 2026-12-19: two patch leads landed as one Box_LeadBox (Contains, Count, Open true from the start). Before that the hub
-- took it for an empty box, never saw the leads in it, and ordered more for ever (a user's farm did for 30 minutes).
local ROLES = { Box_PackS = "Pack", Box_PackM = "Pack", Box_LeadBox = "LeadBox", Box_Pallet = "Pallet", Box_Container = "Container" }
function BA.role(partId)
  if type(partId) ~= "string" or string.sub(partId, 1, 4) ~= "Box_" then return nil end
  if ROLES[partId] then return ROLES[partId] end
  local bulk = BA.core("Bulk")
  local role = bulk and BA.ask(bulk.Role, partId)
  return type(role) == "string" and role or nil
end
-- a lead's row (Balancing.Core.Cables.Cables): Type, Length
function BA.cable(id)
  local cables = BA.bal("Cables")
  local row = id and cables and type(cables.Cables) == "table" and cables.Cables[id]
  return type(row) == "table" and row or nil
end
local function pivotOf(instance)
  if instance:IsA("Attachment") then return instance.WorldPosition end
  if instance:IsA("BasePart") then return instance.Position end
  if instance:IsA("Model") then
    local root = instance:FindFirstChild("Root")
    if root and root:IsA("BasePart") then return root.Position end
    local ok, pivot = pcall(instance.GetPivot, instance)
    if ok then return pivot.Position end
  end
  return nil
end
BA.pivotOf = pivotOf
local function hostKey(host) return host:GetAttribute("Uid") or host.Name end
BA.hostKey = hostKey

-- the building's fixed hosts (outlets, router, panel, doors, bin), read again only when the building changes
local fixed = { building = nil, count = -1 }
local function readBuilding(building)
  local count = #building:GetDescendants()
  if fixed.building == building and fixed.count == count then return fixed end
  local out = { building = building, count = count, hosts = {}, doors = {}, panel = nil, bin = nil, seen = {} }
  for _, item in ipairs(building:GetDescendants()) do
    local kind = item:GetAttribute("Kind")
    if item:GetAttribute("HostKind") and not item:IsA("Attachment") then
      out.hosts[#out.hosts + 1] = item
    end
    -- (a tap whose housing carries no HostKind: its ports still name their type, so it is a host all the same)
    if item:IsA("Attachment") and item:GetAttribute("PortType") and string.sub(item.Name, 1, 5) == "Port_" then
      local owner = item.Parent
      local hosted = false
      local up = owner
      while up and up ~= building do
        if up:GetAttribute("HostKind") then hosted = true break end
        if up:GetAttribute("Bay") and up ~= owner then owner = up end
        up = up.Parent
      end
      if not hosted and owner and owner ~= building and not out.seen[owner] then
        out.seen[owner] = true
        out.hosts[#out.hosts + 1] = owner
      end
    end
    if kind == "Door" then out.doors[#out.doors + 1] = item end
    if kind == "Panel" and not out.panel then out.panel = item end
    if kind == "RecycleBin" and not out.bin then out.bin = item end
  end
  fixed = out
  return out
end
-- The circuit a host's ports are on: its own (outlets, drops), or a rack PDU's while its cord is in a live drop.
-- (Devices have none of their own: the run part follows their cord.)
local function circuitOf(owner, portType)
  local own = owner:GetAttribute("Circuit")
  if own then return own end
  if portType == "Power" and owner:GetAttribute("Kind") == "Rack" and owner:GetAttribute("PduLive") == true then return owner:GetAttribute("PduCircuit") end
  return nil
end
local function portsOf(host, into, owner)
  owner = owner or host
  for _, item in ipairs(host:GetDescendants()) do
    if item:IsA("Attachment") and item:GetAttribute("PortType") and string.sub(item.Name, 1, 5) == "Port_" then
      local portType = item:GetAttribute("PortType")
      into[#into + 1] = {
        host = host, owner = owner, key = hostKey(owner), id = string.sub(item.Name, 6), attachment = item,
        type = portType, role = item:GetAttribute("PortRole"), circuit = circuitOf(owner, portType),
        rack = owner:GetAttribute("Kind") == "Rack", device = owner:GetAttribute("Intent") == "PowerIntent",
      }
    end
  end
end

-- One look at everything on the lot. Cheap enough for every tick (a garage holds tens of things, a hall hundreds).
function BA.scan(lot)
  local street = lot == nil
  lot = lot or BA.lot()
  local W = { lot = lot, at = os.clock(), byUid = {}, machines = {}, loose = {}, boxes = {}, empties = {}, devices = {}, held = {},
    cables = {}, plugs = {}, used = {}, ports = {}, hosts = {}, doors = {}, racks = {}, panel = nil, bin = nil,
    packs = {}, leadBoxes = {}, decks = {}, covered = {} }
  if not lot then BA.W = W return W end
  local me = B.LP.UserId
  local objects = lot:FindFirstChild("Objects")
  local function note(model, top)
    local uid = model:GetAttribute("Uid")
    if not uid then return nil end
    local entry = {
      model = model, uid = uid, kind = model:GetAttribute("Kind"), id = model:GetAttribute("PartId"), state = model:GetAttribute("State"),
      machine = model:GetAttribute("Machine"), socket = model:GetAttribute("Socket"), owner = model:GetAttribute("Owner"),
      title = model:GetAttribute("Title"), top = top, intent = model:GetAttribute("Intent"),
      locked = model:GetAttribute("Locked") == true or model:GetAttribute("LockedIn") ~= nil,
    }
    W.byUid[uid] = entry
    if entry.state == "Held" and entry.owner == me then W.held[#W.held + 1] = entry end
    return entry
  end
  for _, model in ipairs(objects and objects:GetChildren() or {}) do
    local entry = note(model, true)
    if entry then
      entry.pos = pivotOf(model)
      if model:GetAttribute("HostKind") == "Machine" then
        entry.running = model:GetAttribute("Running") == true
        entry.need = model:GetAttribute("Need") or ""
        entry.blink = model:GetAttribute("Blink")
        entry.tf = tonumber(model:GetAttribute("ComputeTF")) or 0
        entry.temp = tonumber(model:GetAttribute("TempC")) or 20
        entry.heat = model:GetAttribute("Heat")
        entry.placed = entry.state ~= "Held"
        -- (a server node: it runs only on a rack's rail, fed by the rack's PDU and switch)
        local row = BA.row(entry.id)
        entry.server = row ~= nil and row.Form == "Server"
        -- (a liquid node fits a liquid rack only: Racks.Reasons.NeedsLiquidRack)
        entry.liquid = row ~= nil and row.Liquid == true
        entry.rail = model:GetAttribute("Rail")
        entry.bay = model:GetAttribute("RackBay")
        entry.racked = type(entry.rail) == "number" and entry.state ~= "Held"
        W.machines[#W.machines + 1] = entry
        W.hosts[#W.hosts + 1] = model
        portsOf(model, W.ports)
        -- (its parts, by uid: a part is taken out by its own uid)
        for _, child in ipairs(model:GetDescendants()) do
          if child:IsA("Model") and child:GetAttribute("Uid") then note(child, false) end
        end
      elseif entry.kind == "Rack" then
        -- (a rack: bolted into a bay, its PDU fed by a rack cord from the bay's drop, its switch uplinked to the router)
        entry.bolted = model:GetAttribute("Bolted") == true
        entry.bay = model:GetAttribute("Bay")
        entry.pduLive = model:GetAttribute("PduLive") == true
        entry.uplinked = model:GetAttribute("Uplinked") == true
        entry.circuit = entry.pduLive and model:GetAttribute("PduCircuit") or nil
        local row = BA.row(entry.id)
        entry.railCount = tonumber(row and row.Rails) or 4
        entry.liquid = row ~= nil and row.Liquid == true
        entry.rails = {}
        W.racks[#W.racks + 1] = entry
        W.hosts[#W.hosts + 1] = model
        portsOf(model, W.ports)
      elseif entry.kind == "Box" then
        entry.contains = model:GetAttribute("Contains")
        entry.open = model:GetAttribute("Open") == true
        entry.flat = model:GetAttribute("Flat") == true
        entry.on = model:GetAttribute("On")
        entry.role = BA.role(entry.id)
        entry.count = math.max(0, math.floor(tonumber(model:GetAttribute("Count")) or 0))
        entry.content = model:GetAttribute("Content")
        if entry.content == "" then entry.content = nil end
        if entry.flat then W.empties[#W.empties + 1] = entry
        elseif entry.role == "LeadBox" then
          -- (leads, or small devices: taken out one by one, never "opened")
          if entry.count > 0 and entry.contains then W.leadBoxes[#W.leadBoxes + 1] = entry else W.empties[#W.empties + 1] = entry end
        elseif entry.role == "Pallet" or entry.role == "Container" then
          -- (what stands on it is things of their own, each with its On: opened first, then taken off from the top)
          entry.items = math.max(0, math.floor(tonumber(model:GetAttribute("Items")) or 0))
          if not entry.open then W.boxes[#W.boxes + 1] = entry
          elseif entry.items > 0 then W.decks[#W.decks + 1] = entry
          elseif entry.role == "Pallet" then W.empties[#W.empties + 1] = entry end
        elseif entry.open and entry.role == "Pack" and (entry.count > 0 or entry.content) then
          -- (an open pack: one part lies in it, the next one comes up when that is taken)
          W.packs[#W.packs + 1] = entry
        elseif entry.open then W.empties[#W.empties + 1] = entry else W.boxes[#W.boxes + 1] = entry end
      elseif model:GetAttribute("HostKind") then
        W.devices[#W.devices + 1] = entry
        W.hosts[#W.hosts + 1] = model
        portsOf(model, W.ports)
      elseif entry.state == "Loose" or entry.state == "Held" then
        W.loose[#W.loose + 1] = entry
      end
    end
  end
  -- What lies on what. `covered[uid]`: the thing on top of it (nothing can be done with it before that is off). A pack's own
  -- part, and what stands on an opened pallet or container, do not cover it. `enclosed`: inside a wrapped pallet or a shut
  -- container, out of reach until that is opened (Shared.Core.Holder.Enclosure).
  for _, entry in pairs(W.byUid) do
    local on = entry.top and entry.model:GetAttribute("On")
    local under = type(on) == "string" and W.byUid[on]
    if under and under ~= entry then
      local role = under.role
      if not (role == "Pallet" or role == "Container" or (role == "Pack" and under.content == entry.uid)) then W.covered[on] = entry end
      local at = under
      for _ = 1, 16 do
        if not at then break end
        if (at.role == "Pallet" or at.role == "Container") and not at.open and not at.flat then
          entry.enclosed = at
          break
        end
        local next_ = at.model:GetAttribute("On")
        at = type(next_) == "string" and W.byUid[next_] or nil
      end
    end
  end
  local building = lot:FindFirstChild("Building")
  if building then
    local F = readBuilding(building)
    for _, host in ipairs(F.hosts) do
      if host.Parent then
        W.hosts[#W.hosts + 1] = host
        portsOf(host, W.ports)
      end
    end
    W.doors, W.panel, W.bin = F.doors, F.panel, F.bin
  end
  local cables = lot:FindFirstChild("Cables")
  local function readCable(cable, device)
    local entry = { model = cable, uid = cable:GetAttribute("Uid"), type = cable:GetAttribute("PortType"), id = cable:GetAttribute("CableId"),
      length = tonumber(cable:GetAttribute("Length")) or 12, fixed = cable:GetAttribute("Fixed") == true, ends = {}, device = device }
    for _, plug in ipairs(cable:GetChildren()) do
      if plug:GetAttribute("Kind") == "Plug" then
        local port = plug:GetAttribute("Port")
        -- (a rack's ports are named through its part: "p154871/Switch/Net2", "p154871/Pdu/Pdu1"; kept as host/port)
        if type(port) == "string" then
          local host, id = string.match(port, "^([^/]+)/.+/([^/]+)$")
          if host then port = host .. "/" .. id end
        end
        local p = { model = plug, uid = plug:GetAttribute("Uid"), state = plug:GetAttribute("State"), port = port, fits = plug:GetAttribute("Fits"),
          intent = plug:GetAttribute("Intent") or "PowerIntent", type = plug:GetAttribute("PortType") or entry.type, cable = entry, pos = pivotOf(plug) }
        entry.ends[#entry.ends + 1] = p
        W.plugs[#W.plugs + 1] = p
        if type(port) == "string" and port ~= "" then W.used[port] = p end
        if p.state == "Held" then W.held[#W.held + 1] = { model = plug, uid = p.uid, kind = "Plug", plug = p } end
      end
    end
    W.cables[#W.cables + 1] = entry
    return entry
  end
  for _, cable in ipairs(cables and cables:GetChildren() or {}) do
    if cable:GetAttribute("HostKind") then
      -- (a device: a power strip, a drop or dryer splitter, a network switch, a room AC. It lives with the cables, is
      -- taken and set down through PowerIntent, and has its own fixed cord, whose one plug feeds it.)
      local entry = note(cable, true)
      if entry then
        entry.pos = pivotOf(cable)
        entry.device = true
        W.devices[#W.devices + 1] = entry
        W.hosts[#W.hosts + 1] = cable
        portsOf(cable, W.ports)
        local cord = cable:FindFirstChild("Cord")
        if cord then
          entry.cord = readCable(cord, entry)
          entry.feed = entry.cord.ends[1]
        end
      end
    else
      readCable(cable)
    end
  end
  -- (each racked node on its rack's rail)
  for _, machine in ipairs(W.machines) do
    if machine.racked then
      for _, rack in ipairs(W.racks) do
        if rack.bolted and rack.bay == machine.bay then
          rack.rails[machine.rail] = machine
          machine.rack = rack
        end
      end
    end
  end
  if street then BA.W = W end
  return W
end

-- ---------------------------------------------------------------- the body
local function floorUnder(position, ignore)
  local params = RaycastParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  params.FilterDescendantsInstances = ignore
  local hit = workspace:Raycast(position + Vector3.new(0, 3, 0), Vector3.new(0, -40, 0), params)
  return hit and hit.Position.Y or nil
end
-- the middle of the room: the side a thing is stood beside from
function BA.roomMiddle()
  local lot = BA.lot()
  if not lot then return nil end
  local machines = {}
  for _, entry in ipairs(BA.W and BA.W.machines or {}) do
    if entry.pos then machines[#machines + 1] = entry.pos end
  end
  if #machines > 0 then
    local sum = Vector3.zero
    for _, pos in ipairs(machines) do sum += pos end
    return sum / #machines
  end
  local origin = lot:FindFirstChild("Origin")
  return origin and origin.Position or nil
end
-- a body-sized gap at a spot (nothing solid in it but the floor): a spot inside a wall is not stood in
local function clearFor(spot, ignore)
  local params = OverlapParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  params.FilterDescendantsInstances = ignore
  for _, part in ipairs(workspace:GetPartBoundsInBox(CFrame.new(spot), Vector3.new(1.6, 4.2, 1.6), params)) do
    if part.CanCollide and part.Transparency < 1 then return false end
  end
  return true
end
-- The wait after the body is moved, before acting: the server reads the body a beat after a move (measured: "TooFar"
-- on the odd call; 17 in a minute on a Loft on 2026-12-18), so never less than the network's one-way time and a
-- physics step, nor less than "Step wait".
function BA.settleTime()
  local settle = BA.O and BA.O.settle or 0.12
  local ok, ping = pcall(function() return B.LP:GetNetworkPing() end)
  ping = ok and tonumber(ping) or 0
  return math.max(settle, math.min(ping, 0.4) + 0.06)
end
-- Stands the body beside a point (`gap` studs off it), feet on the floor: from the room's side first, then the side
-- it is on now, then all round; never in a wall. True when it is within reach after.
function BA.goNear(target, gap, force)
  local root = B.root()
  if not (root and target) then return false end
  if typeof(target) == "Instance" then target = pivotOf(target) end
  if not target then return false end
  gap = gap or 3
  if not force and (root.Position - target).Magnitude <= math.max(6, gap + 2) then return true end
  local character = B.LP.Character
  local lot = BA.lot()
  local ignore = { character, lot and lot:FindFirstChild("Objects"), lot and lot:FindFirstChild("Cables") }
  local middle = BA.roomMiddle() or root.Position
  local sides = {
    Vector3.new(middle.X - target.X, 0, middle.Z - target.Z),
    Vector3.new(root.Position.X - target.X, 0, root.Position.Z - target.Z),
  }
  for step = 0, 7 do
    local angle = step * math.pi / 4
    sides[#sides + 1] = Vector3.new(math.cos(angle), 0, math.sin(angle))
  end
  for _, side in ipairs(sides) do
    if side.Magnitude > 0.3 then
      local spot = target + side.Unit * gap
      local floor = floorUnder(spot, ignore)
      if floor and math.abs(floor - target.Y) < 8 then
        local stand = Vector3.new(spot.X, floor + 3, spot.Z)
        if clearFor(stand, ignore) then
          root.AssemblyLinearVelocity = Vector3.zero
          root.AssemblyAngularVelocity = Vector3.zero
          root.CFrame = CFrame.lookAt(stand, Vector3.new(target.X, stand.Y, target.Z))
          task.wait(BA.settleTime())
          if (root.Position - target).Magnitude <= gap + 4 then return true end
        end
      end
    end
  end
  -- (nowhere clear found: straight beside it, as near as asked)
  root.CFrame = CFrame.new(target + Vector3.new(0, 2.5, 0) + (sides[1].Magnitude > 0.3 and sides[1].Unit * gap or Vector3.zero))
  task.wait(BA.settleTime())
  return (root.Position - target).Magnitude <= gap + 4
end

-- ---------------------------------------------------------------- the hands
local function partIntentFor(entry)
  if entry and entry.plug then return entry.plug.intent end
  -- (a device names its own: PowerIntent)
  return entry and entry.intent or "PartIntent"
end
-- What is in the hands now (the save's word for it, re-read).
function BA.holding()
  -- (at the desert the held thing stands on that lot: the street scan cannot see it, so take/put-down
  --  in a manual install misjudged the hands — a cord end taken from its box was sent to be taken again)
  local data = BA.data()
  if data and data.At == "Desert" then
    local lot = BA.desertLot()
    if lot then
      local W = BA.scan(lot)
      return W.held[1], W
    end
  end
  local W = BA.scan()
  return W.held[1], W
end
-- A free spot on the floor near a point: for setting a thing down. Spots that were refused are skipped a while.
local refusedSpots = {}
function BA.activeLot()
  local data = BA.data()
  if data and data.At == "Desert" and not BA.help then return BA.desertLot() end
  return BA.lot()
end
function BA.floorSpot(near, size)
  local lot = BA.activeLot()
  local root = B.root()
  near = near or (root and root.Position)
  if not (lot and near) then return nil end
  local ignore = { B.LP.Character }
  -- (the floor is found through machines, boxes and cables: a node's roof is not floor. Measured 2026-12-16: a card
  -- swapped out of a node was set down on top of it, and the node could not be racked, "Covered".)
  local throughStuff = { B.LP.Character, lot:FindFirstChild("Objects"), lot:FindFirstChild("Cables") }
  local params = OverlapParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  params.FilterDescendantsInstances = ignore
  local box = size or Vector3.new(2, 2, 2)
  for ring = 1, 6 do
    for step = 0, 7 do
      local angle = step * math.pi / 4 + ring * 0.3
      local spot = near + Vector3.new(math.cos(angle) * ring * 1.6, 0, math.sin(angle) * ring * 1.6)
      local key = string.format("%d,%d", math.floor(spot.X), math.floor(spot.Z))
      -- (rack bays and the aisle in front of them stay clear: BA.keepClear, from the racks part)
      local kept = BA.keepClear and BA.keepClear(spot, box)
      if not kept and (not refusedSpots[key] or os.clock() - refusedSpots[key] > 60) then
        local floor = floorUnder(spot, throughStuff)
        if floor and math.abs(floor - (near.Y - 3)) < 6 then
          local centre = Vector3.new(spot.X, floor + box.Y / 2 + 0.05, spot.Z)
          local touching = workspace:GetPartBoundsInBox(CFrame.new(centre), box * 0.95, params)
          local clear = true
          for _, part in ipairs(touching) do
            if part.CanCollide or part.CanQuery then
              clear = false
              break
            end
          end
          if clear then return CFrame.new(spot.X, floor + 0.05, spot.Z), key end
        end
      end
    end
  end
  return nil
end
-- Sets down what is held (anything at all), near `near` (or where the body is). True when the hands are empty after.
-- The game's own hands pick the resting spot first (GrabController.PutDownNear: the spot a player's click would
-- find, measured: one PutDown(uid, CFrame) a few studs ahead); a spot of ours only if that finds none.
function BA.putDown(near)
  local held = BA.holding()
  if not held then return true end
  -- (first an exact clear spot on the floor near it, squared to the building: nothing ends up stacked on something
  -- else, where it would cover it)
  local layout = BA.layout
  local body = B.root()
  if layout and held.model and held.kind ~= "Rack" and body then
    local size = layout.sizeOf(held.model)
    local spot = BA.floorSpot(near or body.Position, size + Vector3.new(0.4, 0, 0.4))
    local F = spot and layout.frame(BA.activeLot())
    if spot and F then
      local cf = CFrame.new(spot.X, spot.Y + size.Y / 2 + 0.02, spot.Z) * F.frame.Rotation
      if layout.putAt(held, cf, size) then return true end
    end
  end
  -- (the game's hands set a thing down where the view points, a few studs ahead and down: stood 3 studs off the
  -- spot, looking at it)
  if near then
    BA.goNear(near, 3, true)
    local camera = workspace.CurrentCamera
    if camera then
      local from = camera.CFrame.Position
      local flat = Vector3.new(near.X, from.Y, near.Z)
      if (flat - from).Magnitude > 0.2 then camera.CFrame = CFrame.lookAt(from, flat) end
    end
    task.wait(0.05)
  end
  local grab = BA.controller("GrabController")
  if grab and type(grab.PutDownNear) == "function" then
    BA.ask(grab.PutDownNear)
    local started = os.clock()
    while os.clock() - started < 0.8 do
      task.wait(0.1)
      if BA.holding() == nil then return true end
    end
  end
  -- (the game's own rest finder and the server's own check, Shared.Core.Handling: FindRest casts from the eyes along a
  -- look and settles what it meets; CheckRest is what the server asks of the CFrame. A spot of ours is never sent.)
  local handling = BA.core("Handling")
  local root = B.root()
  local model = held.model
  if handling and root and model then
    local ok, size = pcall(function() return model:IsA("Model") and model:GetExtentsSize() or model.Size end)
    size = ok and size or Vector3.new(1, 1, 1)
    local intent = held.kind == "Plug" and held.plug.intent or held.intent or "PartIntent"
    local eye = root.Position + Vector3.new(0, 1.5, 0)
    local look = root.CFrame.LookVector
    for _, turn in ipairs({ 0, 40, -40, 80, -80, 130, -130, 180 }) do
      for _, pitch in ipairs({ 55, 40, 70, 25 }) do
        local flat = (CFrame.Angles(0, math.rad(turn), 0) * Vector3.new(look.X, 0, look.Z)).Unit
        local aim = CFrame.lookAt(eye, eye + flat * math.cos(math.rad(pitch)) - Vector3.new(0, math.sin(math.rad(pitch)), 0))
        local rest = BA.ask(handling.FindRest, aim, size, 0, model)
        if typeof(rest) == "CFrame" then
          local fine = BA.ask(handling.CheckRest, root.Position, rest, size, model)
          if fine == true then
            local done = BA.call(intent, "PutDown", held.uid, rest, nil)
            if done then return true end
          end
        end
      end
    end
  end
  -- (still in the hands: the layout part carries it to the building's open spots; nothing is ever left held)
  if BA.holding() and BA.layout and not BA.layout.rescuing then return BA.layout.rescue() end
  return BA.holding() == nil
end
-- Calls an intent beside `target` (a position, or an instance: where it is now). Stood 3 studs off; when the server
-- says too far (it reads the body a beat after a move: measured, the odd one in ~20), stood closer and asked again
-- after a beat.
local function reach(target, name, ...)
  local where = typeof(target) == "Instance" and pivotOf(target) or target
  BA.goNear(where, 3)
  local ok, a, b = BA.call(name, ...)
  for _, gap in ipairs({ 1.5, 0.8 }) do
    if ok or a ~= "TooFar" or not where then break end
    BA.goNear(where, gap, true)
    task.wait(0.3)
    ok, a, b = BA.call(name, ...)
  end
  return ok, a, b
end
BA.reach = reach
local function whereOf(entry)
  return (entry.model and entry.model.Parent and pivotOf(entry.model)) or entry.pos
end
-- Takes a thing into the hands (the hands emptied first). True when it is held.
function BA.take(entry)
  if not entry then return false end
  local held = BA.holding()
  if held and held.uid == entry.uid then return true end
  if held and not BA.putDown() then return false end
  local ok = reach(whereOf(entry), partIntentFor(entry), "Take", entry.uid)
  return ok
end
-- Fits the held part into a machine's socket path.
function BA.seat(partUid, machine, path)
  return reach(whereOf(machine), "PartIntent", "Seat", partUid, machine.uid, path)
end
function BA.openBox(box)
  return reach(whereOf(box), "PartIntent", "OpenBox", box.uid)
end
-- A lead out of a lead box, into the hands (PowerIntent "TakeFrom", measured 2026-12-19: one end Held, the other Coiled).
-- The lead (its scan entry) and the scan it is in, or nil.
function BA.leadFromBox(W, id)
  for _, box in ipairs(W.leadBoxes) do
    if box.contains == id and box.state == "Loose" and not box.enclosed and not W.covered[box.uid] then
      if BA.holding() and not BA.putDown() then return nil end
      local ok = reach(whereOf(box), "PowerIntent", "TakeFrom", box.uid)
      if not ok then return nil end
      for _ = 1, 10 do
        local fresh = BA.scan(W.lot)
        local held = fresh.held[1]
        if held and held.plug then return held.plug.cable, fresh, held.plug end
        task.wait(0.05)
      end
      return nil
    end
  end
  return nil
end
-- Spare ones of a lead or small device: lying free at both ends, plus the ones still in their boxes.
function BA.spareLeads(W, id)
  local count = 0
  for _, cable in ipairs(W.cables) do
    if cable.id == id and not cable.device and not cable.fixed and cable.ends[1] then
      local loose = true
      for _, plug in ipairs(cable.ends) do
        if plug.state == "Plugged" then loose = false end
      end
      if loose then count += 1 end
    end
  end
  for _, box in ipairs(W.leadBoxes) do
    if box.contains == id then count += box.count end
  end
  return count
end
-- Parts still hidden in packs (open ones past the one lying on top, sealed ones whole), by id. What lies loose is not in it.
function BA.packed(W, openOnly)
  local out = {}
  for _, box in ipairs(W.packs) do
    if box.contains then out[box.contains] = (out[box.contains] or 0) + box.count end
  end
  if not openOnly then
    for _, box in ipairs(W.boxes) do
      if box.contains and box.role ~= "Pallet" and box.role ~= "Container" then out[box.contains] = (out[box.contains] or 0) + math.max(1, box.count) end
    end
  end
  return out
end
function BA.flatten(box)
  return reach(whereOf(box), "PartIntent", "Flatten", box.uid)
end
-- Presses a machine's power button only when it is off with nothing missing (the button toggles).
function BA.powerOn(machine)
  local model = machine.model
  if model:GetAttribute("Running") == true then return true end
  if (model:GetAttribute("Need") or "") ~= "" then return false end
  local ok, state = reach(whereOf(machine), "PartIntent", "Power", machine.uid)
  if ok and state == "Off" then
    -- (it was on after all: back on)
    ok, state = BA.call("PartIntent", "Power", machine.uid)
  end
  return ok and state == "On"
end
-- Plugs the held end into a port. ok, the end now in the hands (when the other end comes up), why
function BA.plug(heldUid, port)
  local ok, state, other = reach(port.attachment.WorldPosition, "PowerIntent", "Plug", heldUid, port.owner, port.id)
  if not ok then return false, nil, state end
  return true, state == "Held" and other or nil
end
function BA.door(door, open)
  if door:GetAttribute("Open") == open then return true end
  BA.goNear(pivotOf(door), 4)
  BA.fire("DoorIntent", door)
  local started = os.clock()
  while os.clock() - started < 1.5 and door:GetAttribute("Open") ~= open do task.wait(0.05) end
  return door:GetAttribute("Open") == open
end
function BA.breaker(circuit)
  local W = BA.W or BA.scan()
  if W.panel then return reach(pivotOf(W.panel), "BreakerIntent", circuit, true) end
  return BA.call("BreakerIntent", circuit, true)
end
-- An order from the store: for this player's lot, or, helping a mate, for the mate's lot (paid by the mate, delivered
-- to the mate's door: the store's own fourth argument is the owner's UserId). Never while the mate has orders off.
-- Orders may contain several units. Bulk deliveries can be in lead boxes, pallets or containers.
-- Protect against repeated purchases only when delivered inventory cannot be accounted for, not merely because
-- wiring has not caught up with the bulk shipment. Keep the protection scoped to the active lot.
-- ok, the order, the refusal's text, how many were ordered
-- The orders the shop still takes now (twelve on their way at most, Economy.Delivery.MaxPending)
function BA.orderRoom()
  local count = 0
  for _ in pairs(BA.orders()) do count += 1 end
  local economy = BA.bal("Economy")
  local most = economy and type(economy.Delivery) == "table" and tonumber(economy.Delivery.MaxPending) or 12
  return most - count
end
BA.ledger = {}
BA.stopped = {}
-- Count physical stock whether installed, loose, partially wired or still packed.
function BA.purchaseStock(W, id)
  local count = 0
  for _, cable in ipairs(W.cables or {}) do
    if cable.id == id and not cable.device and not cable.fixed then count += 1 end
  end
  for _, device in ipairs(W.devices or {}) do
    if device.id == id or device.kind == id then count += 1 end
  end
  for _, box in ipairs(W.leadBoxes or {}) do
    if box.contains == id then count += box.count end
  end
  return count + (BA.packed(W)[id] or 0)
end
function BA.mayBuy(id, count)
  local item = BA.shop()[id]
  if not (BA.cable(id) or (item and item.Source == "Device")) then return true end
  local now = os.clock()
  local activeLot = BA.activeLot()
  local W = activeLot and BA.scan(activeLot) or BA.W or BA.scan()
  local stock = BA.purchaseStock(W, id)
  local log = BA.ledger[id]
  local stopped = BA.stopped[id]
  if stopped and stopped.lot == W.lot and now < stopped.untilAt then
    if stock <= stopped.stock then return false end
    -- A late shipment has become visible: allow the actual shortage to be checked again.
    BA.stopped[id] = nil
  end
  if not log or log.lot ~= W.lot or now - log.at > 600 then
    log = { at = now, times = {}, stock = stock, lot = W.lot }
    BA.ledger[id] = log
  end
  local landed = 0
  for _, at in ipairs(log.times) do
    if now - at > 90 then landed += 1 end
  end
  local visible = math.max(0, stock - log.stock)
  local coming = (BA.coming()[id] or 0)
  if landed >= 6 and visible + coming < landed / 2 then
    BA.stopped[id] = { untilAt = now + 600, lot = W.lot, stock = stock }
    BA.ledger[id] = nil
    BA.note(string.format("Paused %s orders: %d ordered, %d visible and %d still coming. Check delivery stock.", BA.name(id), landed, visible, coming))
    return false
  end
  return true, log
end
function BA.maxBuyQuantity()
  local context = BA.unlockContext()
  local tier = context and context.Premises or BA.topPremises()
  local economy = BA.core("Economy")
  local direct = economy and tonumber((BA.ask(economy.MaxQuantity, tier)))
  if direct and direct >= 1 then return math.floor(direct) end
  local balancing = BA.bal("Economy")
  local delivery = balancing and balancing.Delivery or {}
  local byTier = delivery.MaxByTier or {}
  return math.max(1, math.floor(tonumber(byTier[tier]) or tonumber(delivery.MaxQuantity)
    or ({ Garage = 10, Apartment = 10, SmallWarehouse = 25, BigWarehouse = 50, DesertHall = 50 })[tier] or 10))
end
function BA.buy(id, count)
  count = math.floor(tonumber(count) or 1)
  if count < 1 then return false, "BadQuantity", "Quantity must be positive", 0 end
  local help = BA.help
  if help and not BA.may("Order") then return false, "Off:Order", "Orders are off on this lot", 0 end
  local fine, log = BA.mayBuy(id, count)
  if not fine then return false, "Stopped", "not again for now", 0 end
  local slots = BA.orderRoom()
  if slots < 1 then return false, "TooManyOrders", "Too many orders on the way", 0 end
  local limit = BA.maxBuyQuantity()
  local got, order, text = 0, nil, nil
  while got < count and slots > 0 do
    -- The game validates quantity per order, not per product type. Built nodes
    -- use pallets/containers and can be bought in the same batch as other SKUs.
    local batch = math.min(count - got, limit)
    local ok, value, why = BA.call("ShopIntent", "Buy", id, batch, help and help.owner or nil)
    if not ok then
      if got == 0 then return false, value, why, 0 end
      text = why
      break
    end
    order = value
    slots -= 1
    got += batch
    BA.did.bought = (BA.did.bought or 0) + batch
    BA.spent = (BA.spent or 0) + BA.price(id) * batch
    if log then
      for _ = 1, batch do log.times[#log.times + 1] = os.clock() end
    end
    if help then table.insert(BA.helpOrders, { id = id, count = batch, at = os.clock() }) end
  end
  return true, order, text, got
end

-- ---------------------------------------------------------------- the worker
-- Each part offers its most urgent job: { score, name, run }. One job runs at a time; the highest score first.
-- Scores: 100 an emergency (a tripped breaker, a glitch in a run), 80 the run itself, 60 a machine down,
-- 40 building, 20 shopping, 10 tidying.
BA.busy, BA.job, BA.jobs = false, nil, 0
-- Nothing is repeated for ever. After each job the lot is looked at again; a job that four times in three minutes left it
-- exactly as it found it (or as one of its earlier tries did: one job undoing another's) is set aside for two minutes,
-- then four, eight, up to fifteen, and the next most urgent one runs instead. (Reported 2026-12-19: "Bolt a rack into bay
-- A3 ... Obstructed" over and over, every other job waiting behind it.) Each part's due() says which of its waits a job
-- came through (BA.dueHit); setting it aside is a longer wait there.
BA.tries = {}
local triesCount = 0
local function sweepTries()
  -- revision: job names carry uids/bays, so BA.tries grows with every distinct job ever seen;
  -- past 512 entries, drop the oldest down to 384 (BA.retryAll still clears it whole)
  local entries = {}
  for name, tries in pairs(BA.tries) do entries[#entries + 1] = { name = name, at = tries.at or 0 } end
  table.sort(entries, function(a, b) return a.at < b.at end)
  local drop = math.max(0, #entries - 384)
  for i = 1, drop do BA.tries[entries[i].name] = nil end
  triesCount = #entries - drop
end
function BA.signature(W)
  local plugged, racked, bolted, live, running, on, sinks = 0, 0, 0, 0, 0, 0, 0
  for _, plug in ipairs(W.plugs) do
    if plug.state == "Plugged" then plugged += 1 end
  end
  for _, machine in ipairs(W.machines) do
    if machine.racked then racked += 1 end
    if machine.running then running += 1 end
    if machine.need == "" then sinks += 1 end
  end
  for _, rack in ipairs(W.racks) do
    if rack.bolted then bolted += 1 end
    if rack.pduLive then live += 1 end
    if rack.uplinked then live += 100 end
  end
  for _, device in ipairs(W.devices) do
    if device.model:GetAttribute("Switch") == true then on += 1 end
  end
  local seated = 0
  for _, entry in pairs(W.byUid) do
    if not entry.top then seated += 1 end
  end
  local G, L, K = BA.rigs or {}, BA.layout or {}, BA.racks or {}
  local leads = 0
  for _, box in ipairs(W.leadBoxes) do leads += box.count end
  return table.concat({ #W.machines, #W.loose, #W.boxes, #W.empties, #W.packs, #W.decks, leads, #W.cables, #W.devices, plugged, racked, bolted, live,
    running, on, sinks, seated, BA.did.bought or 0, G.moved or 0, L.moved or 0, K.placed or 0, K.cleared or 0, BA.gen() }, ",")
end
function BA.setAside(job)
  local tries = BA.tries[job.name]
  if not tries then return end
  tries.level = math.min((tries.level or 0) + 1, 4)
  local seconds = math.min(60 * 2 ^ tries.level, 900)
  tries.after = {}
  if job.hit then job.hit.wait[job.hit.key] = os.clock() + seconds end
  BA.note(string.format("%s: no change after 4 tries. Leaving it for %d min, doing the rest.", job.name, math.ceil(seconds / 60)))
end
function BA.judge(job, signature)
  -- (an emergency, the run itself and switching on are never set aside)
  if (job.score or 0) >= 75 then return end
  local now = os.clock()
  local tries = BA.tries[job.name]
  if not tries then
    tries = { after = {}, level = 0, at = now }
    BA.tries[job.name] = tries
    triesCount += 1
    if triesCount > 512 then sweepTries() end
  end
  if now - tries.at > 1800 then tries.level = 0 end
  tries.at = now
  local list = tries.after
  list[#list + 1] = { at = now, signature = signature }
  local same = 0
  for index = #list, 1, -1 do
    if now - list[index].at > 180 then table.remove(list, index)
    elseif list[index].signature == signature then same += 1 end
  end
  if same >= 4 then BA.setAside(job) end
end
-- Everything that was set aside, refused or waiting is tried again now (the Connections card's button).
function BA.retryAll()
  table.clear(BA.tries)
  triesCount = 0 -- revision: keep the sweep counter in sync
  table.clear(BA.stopped)
  table.clear(BA.ledger)
  local G, K, R = BA.rigs, BA.racks, BA.runner
  for _, part in ipairs({ G or {}, K or {}, R or {}, BA.layout or {}, BA.checks or {}, BA.desert or {} }) do
    for _, name in ipairs({ "wait", "refused", "fails", "blocked", "noReach", "idBad", "bad", "failed", "bayBad", "since", "manualShopWait_", "manualBayWait_", "manualBoxWait_" }) do
      if type(part[name]) == "table" then table.clear(part[name]) end
    end
  end
end
function BA.paused()
  local O = BA.O
  return O ~= nil and O.yield == true and os.clock() - (BA.played or -math.huge) < (O.yieldFor or 6)
end
function BA.manualDesertActive()
  local D, data = BA.desert, BA.data()
  return not BA.help and D and D.O and D.O.manualInstall and data and data.At == "Desert"
end
local function pick()
  local best
  local manualDesert = BA.manualDesertActive()
  for _, part in ipairs(BA.parts) do
    -- The street's urgent jobs used to pull the character away from manual desert work.
    if part.want and (not manualDesert or part.id == "desert" or part.id == "extra") then
      BA.dueHit = nil
      local ok, job = pcall(part.want)
      B.identity()
      if not ok and (BA.wantError ~= tostring(job)) then
        BA.wantError = tostring(job)
        BA.note("Hiccup in " .. tostring(part.id) .. ": " .. tostring(job))
      end
      if ok and type(job) == "table" then job.hit = job.hit or BA.dueHit end
      if ok and type(job) == "table" and type(job.run) == "function" and (not best or (job.score or 0) > (best.score or 0)) then best = job end
    end
  end
  return best
end
local function work()
  local last
  while B.alive do
    if BA.started and BA.ready() and not BA.paused() then
      local W = BA.scan()
      if last then
        B.try("buildai.judge", BA.judge, last, BA.signature(W))
        last = nil
      end
      local job = pick()
      if job then
        BA.busy, BA.job = true, job.name
        -- (a job that ends waiting for the shop says so, BA.noJudge: that is not a failed try)
        BA.noJudge = false
        local ok, err = pcall(job.run)
        B.identity()
        BA.jobs += 1
        last = not BA.noJudge and job or nil
        if not ok then BA.note("Hiccup in " .. tostring(job.name) .. ": " .. tostring(err)) end
        BA.busy = false
        task.wait(0.03)
      else
        BA.job = nil
        task.wait(0.25)
      end
    else
      task.wait(0.5)
    end
  end
end

-- ---------------------------------------------------------------- numbers, the log, the line on the page
function BA.short(n)
  n = tonumber(n) or 0
  if n < 0 then return "-" .. BA.short(-n) end
  local units = { { 1e15, "Qa" }, { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }
  for _, unit in ipairs(units) do
    if math.abs(n) >= unit[1] then return (string.format("%.2f%s", n / unit[1], unit[2]):gsub("%.?0+([A-Za-z]+)$", "%1")) end
  end
  if math.abs(n) < 100 and n ~= math.floor(n) then return string.format("%.2f", n) end
  return util.comma(math.floor(n))
end
function BA.cashText(n) return "$" .. BA.short(n) end
function BA.note(text)
  local log = BA.log
  log[#log + 1] = { at = os.clock(), text = text }
  if #log > 50 then table.remove(log, 1) end
  BA.status = text
end
function BA.toast(title, text, icon, tone)
  if Config.get("buildai.toasts") == false then return end
  Window.toast({ title = title, text = text, icon = icon or "cpu", tone = tone or "accent", time = 4 })
end
function BA.name(id)
  local row = BA.row(id)
  local item = BA.shop()[id]
  return (row and row.Name) or (item and item.Name) or tostring(id)
end

-- income now, measured from the cash (a minute's average, purchases left out)
BA.rateNow = 0
local samples = {}
local sampledLot
local function sampleCash()
  local cash = BA.cash()
  local now = os.clock()
  -- (a new lot worked, its own cash: the average starts again)
  local lot = BA.help and BA.help.lot or false
  if lot ~= sampledLot then
    sampledLot = lot
    table.clear(samples)
  end
  local spent = BA.spent or 0
  samples[#samples + 1] = { at = now, cash = cash + spent }
  while samples[1] and now - samples[1].at > 60 do table.remove(samples, 1) end
  local first = samples[1]
  if first and now - first.at > 5 then BA.rateNow = (cash + spent - first.cash) / (now - first.at) end
end

local function statusLine()
  if not BA.data() then return "Waiting for the game's data." end
  local parts = {}
  local help = BA.help
  if help then parts[#parts + 1] = "Helping " .. (help.player and help.player.DisplayName or "a mate") end
  parts[#parts + 1] = BA.cashText(BA.cash())
  parts[#parts + 1] = string.format("%s/s", BA.cashText(BA.rateNow))
  parts[#parts + 1] = string.format("%s TF", BA.short(tonumber(BA.subject():GetAttribute("SiteCompute")) or 0))
  local gen = BA.gen()
  parts[#parts + 1] = gen >= 0 and string.format("Gen %d %s", gen, tostring(BA.training().Grade or "")) or "No model yet"
  local run = BA.run()
  if run.Active then
    local size = tonumber(run.Size) or 0
    parts[#parts + 1] = string.format("training Gen %d %d%%", tonumber(run.Gen) or gen + 1, size > 0 and math.floor((tonumber(run.Done) or 0) / size * 100) or 0)
  end
  parts[#parts + 1] = BA.tierName(BA.tier())
  return table.concat(parts, "  ·  ")
end
BA.statusLine = statusLine
function BA.tierName(tier)
  local names = { Garage = "Garage", Apartment = "Loft", SmallWarehouse = "Small warehouse", BigWarehouse = "Big warehouse" }
  return names[tier] or tostring(tier)
end

-- ---------------------------------------------------------------- pop-ups
-- The game's windows that cover the view, each closed through its own controller. A window opened by the player's
-- own key or click in the second before it opened stays open (when asked).
BA.WINDOWS = {
  { "MonitorController", "Computer screen (Terminal, Browser, Shop)", open = "IsOpen", close = "CloseOverlay" },
  { "WhatsNewController", "What's new", open = "IsOpen", close = "Close" },
  { "RobuxShopController", "Robux shop", open = "IsOpen", close = "Close" },
  { "SkipController", "Skip offer", open = "IsOpen", close = "Close" },
  { "RailSoonCard", "Coming soon card", open = "IsOpen", close = "Close" },
  { "SettingsController", "Game settings", open = "IsOpen", close = "Close" },
  { "WelcomeBackController", "Welcome back", open = "IsOpen", close = "Close" },
  -- (the crate reveal has no close: its own Done button, pressed until it is gone, the first presses skip the show.
  -- Its other button, "Open another", costs Robux and is never pressed.)
  { "CrateRevealController", "Crate reveal", open = "IsOpen", gui = "CrateReveal", press = "Done" },
}
BA.WINDOW_DEFAULT = { "MonitorController", "WhatsNewController", "RobuxShopController", "SkipController", "RailSoonCard", "WelcomeBackController",
  "CrateRevealController" }
local function press(guiName, buttonName)
  local gui = B.LP:FindFirstChildOfClass("PlayerGui")
  local screen = gui and gui:FindFirstChild(guiName)
  local button = screen and screen:FindFirstChild(buttonName, true)
  if not (button and button:IsA("GuiButton")) then return false end
  if type(firesignal) == "function" and pcall(firesignal, button.Activated) then return true end
  if type(getconnections) == "function" then
    local ok, list = pcall(getconnections, button.Activated)
    for _, connection in ipairs(ok and list or {}) do pcall(function() connection:Fire() end) end
    return ok
  end
  return false
end
local firstSeen = {}
local function sweepWindows()
  local O = BA.O
  if not (O and O.closePopups) then return end
  local now = os.clock()
  local wanted = {}
  for _, name in ipairs(O.closeWindows or {}) do wanted[name] = true end
  for _, row in ipairs(BA.WINDOWS) do
    local name = row[1]
    local controller = wanted[name] and BA.controller(name)
    if controller and BA.ask(controller[row.open]) == true then
      local seen = firstSeen[name]
      if not seen then
        seen = { at = now, mine = now - (BA.touched or -math.huge) < 1.2 }
        firstSeen[name] = seen
      end
      if not (O.leaveMine and seen.mine) and now - seen.at >= (O.popupDelay or 0) then
        if row.press then
          if now - (seen.pressed or 0) >= 0.45 then
            seen.pressed = now
            press(row.gui, row.press)
          end
        else
          BA.ask(controller[row.close])
        end
        BA.closed += 1
      end
    else
      firstSeen[name] = nil
    end
  end
end
BA.sweepWindows = sweepWindows

-- ---------------------------------------------------------------- the tabs
local function extend(kind, page)
  for _, part in ipairs(BA.parts) do
    if part[kind] then B.try("buildai." .. part.id .. "." .. kind, part[kind], page) end
  end
end
local function has(kind)
  for _, part in ipairs(BA.parts) do
    if part[kind] then return true end
  end
  return false
end

-- The whole game in one press: every switch that earns, builds, wires, cools, trains, buys and claims. Robux never.
BA.FULL = {}
function BA.preset(on)
  for _, id in ipairs(BA.FULL) do Config.set("buildai." .. id, on == true) end
  if not on then
    Config.set("buildai.cosmeticFill", false)
    Config.set("buildai.manualInstall", false)
  end
end
function BA.full(id) BA.FULL[#BA.FULL + 1] = id end

local function farmPage(hub)
  hub:page({ id = "farm", title = "Farm", icon = "cpu", build = function(page)
    local you = page:section({ title = "Your lab", icon = "activity", full = true })
    local line = you:note({ icon = "activity", text = statusLine() })
    local doing = you:note({ icon = "info", text = "" })
    you:button({ id = "buildai.fullAuto", label = "Full auto", desc = "Builds, wires, trains, buys, moves up. Never Robux.", text = "Switch on", run = function()
      BA.preset(true)
      Window.toast({ title = "Full auto is on", text = "It plays the whole game. Robux is never asked for.", icon = "repeat", tone = "ok", time = 4 })
    end })
    you:button({ id = "buildai.stop", label = "Stop", desc = "Everything off.", text = "Switch off", run = function()
      BA.preset(false)
      Window.toast({ title = "Everything is off", icon = "circle-pause", time = 3 })
    end })
    Motion.every(function()
      if not (line.frame.Parent and Window.anyOpen()) then return end
      line.set(statusLine())
      local what = BA.job and ("Now: " .. BA.job .. ". ") or ""
      local W = BA.W
      local away = W and (not W.lot or (#(W.hosts or {}) == 0 and #(W.racks or {}) == 0 and #(W.machines or {}) == 0))
      doing.set(what .. (not BA.job and away and "Away from the street lot — travel back; desert orders continue." or (BA.status or "Idle.")))
    end, 0.5, "buildai.status")
    extend("farm", page)
    local mate = page:section({ title = "Help a mate", icon = "users", desc = "Their lot, their cash, what they allow." })
    mate:button({ id = "buildai.helpHere", label = "Help the lot I'm on", desc = "Stand on your mate's lot, then press.", text = "Help", run = function()
      local ok, text = BA.helpHere()
      if ok then
        BA.note("Helping " .. text .. ".")
        Window.toast({ title = "Helping " .. text, text = "It works their lot now.", icon = "users", tone = "ok", time = 4 })
      else
        Window.toast({ title = "Not on a mate's lot", text = text, icon = "users", tone = "warn", time = 4 })
      end
    end })
    mate:button({ id = "buildai.helpStop", label = "Back to my lot", desc = "Stops helping.", text = "Stop", run = function()
      BA.helpStop()
      BA.note("Back to your own lot.")
    end })
    local mateLine = mate:note({ icon = "info", text = "" })
    Motion.every(function()
      if not (mateLine.frame.Parent and Window.anyOpen()) then return end
      local help = BA.help
      if not help then
        mateLine.set("Not helping anyone now: it works your own lot.")
        return
      end
      local allowed = {}
      for _, action in ipairs({ "Order", "Sell", "Bin", "Electrician", "Move" }) do
        if BA.may(action) then allowed[#allowed + 1] = action end
      end
      mateLine.set(string.format("Helping %s  ·  they allow: %s", help.player and help.player.DisplayName or "a mate",
        #allowed > 0 and table.concat(allowed, ", ") or "building only"))
    end, 1, "buildai.mateLine")
    local pops = page:section({ title = "Pop-ups", icon = "eye-off", desc = "Keeps the view clear." })
    pops:toggle({ id = "buildai.closePopups", label = "Close pop-ups", desc = "Shuts the game's windows by itself.", default = true })
    pops:multi({ id = "buildai.closeWindows", label = "Windows", desc = "Which ones to shut.", options = BA.WINDOWS, default = BA.WINDOW_DEFAULT, empty = "None" })
    pops:toggle({ id = "buildai.leaveMine", label = "Leave ones I open", desc = "A window you open stays open.", default = true })
    pops:slider({ id = "buildai.popupDelay", label = "Close after", min = 0, max = 3, step = 0.1, default = 0, suffix = " s" })
    local session = page:section({ title = "Session", icon = "settings" })
    session:toggle({ id = "buildai.toasts", label = "Say what it did", desc = "A note for shipped models and big buys.", default = true, bindable = false })
    session:toggle({ id = "buildai.yield", label = "Pause while you play", desc = "Steps aside while you move or click.", default = false })
    session:slider({ id = "buildai.yieldFor", label = "Pause for", desc = "After your last key or click.", min = 2, max = 60, step = 1, default = 6, suffix = " s" })
    session:slider({ id = "buildai.settle", label = "Step wait", desc = "After each move, before acting.", min = 0, max = 0.5, step = 0.02, default = 0.12, suffix = " s" })
    session:toggle({ id = "buildai.antiAfk", label = "Anti idle kick", desc = "Keeps you in the server when idle: one controller tap a minute, only after 50 s without input.", default = true })
    local log = page:section({ title = "What it did", icon = "list" })
    local lines = {}
    for i = 1, 8 do lines[i] = log:note({ icon = "check", text = "" }) end
    Motion.every(function()
      if not (lines[1].frame.Parent and Window.anyOpen()) then return end
      local entries = BA.log
      for i = 1, 8 do
        local entry = entries[#entries - i + 1]
        lines[i].set(entry and string.format("%s  %s", util.duration and util.duration(os.clock() - entry.at) or string.format("%ds", math.floor(os.clock() - entry.at)), entry.text) or "")
      end
    end, 1, "buildai.log")
  end })
end

local function start(hub)
  Config.define("buildai.toasts", true)
  Config.define("buildai.yield", false)
  Config.define("buildai.yieldFor", 6)
  Config.define("buildai.settle", 0.12)
  Config.define("buildai.closePopups", true)
  Config.define("buildai.closeWindows", table.clone(BA.WINDOW_DEFAULT))
  Config.define("buildai.leaveMine", true)
  Config.define("buildai.popupDelay", 0)
  Config.define("buildai.antiAfk", true) -- revision (anti-AFK): o pulso fica mais abaixo em start(); toggle na aba Farm > Session
  BA.O = Config.mirror({ yield = "buildai.yield", yieldFor = "buildai.yieldFor", settle = "buildai.settle", closePopups = "buildai.closePopups",
    closeWindows = "buildai.closeWindows", leaveMine = "buildai.leaveMine", popupDelay = "buildai.popupDelay", antiAfk = "buildai.antiAfk" })
  local MOVES = { [Enum.KeyCode.W] = true, [Enum.KeyCode.A] = true, [Enum.KeyCode.S] = true, [Enum.KeyCode.D] = true, [Enum.KeyCode.Space] = true }
  B.connect(S.UserInputService.InputBegan, function(input, processed)
    local kind = input.UserInputType
    if kind == Enum.UserInputType.MouseButton1 or kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.Keyboard then
      BA.touched = os.clock()
    end
    if processed then return end
    if (kind == Enum.UserInputType.Keyboard and MOVES[input.KeyCode]) or kind == Enum.UserInputType.MouseButton1 then
      BA.played = os.clock()
    end
  end, "buildai.played")
  -- Anti idle kick (revision): sem input do jogador por 50 s (e 55 s desde o último
  -- pulso), um toque de controle via VirtualUser - serviço padrão do Roblox, sem
  -- nenhuma API de executor - reseta o timer de idle do servidor. Não move o
  -- personagem, então não atrapalha o ponto onde a farm trabalha. Sem VirtualUser
  -- disponível, fica quieto (um único fault no primeiro pulso falho).
  local antiAfkLastPulse, antiAfkWarned = -math.huge, false
  Motion.every(function()
    local O = BA.O
    if not (O and O.antiAfk) then return end
    local now = os.clock()
    if now - antiAfkLastPulse < 55 then return end
    local idleSince = math.max(BA.touched or -math.huge, BA.played or -math.huge)
    if now - idleSince < 50 then return end
    antiAfkLastPulse = now
    local vu = S.VirtualUser
    if not vu then return end
    local okCapture = pcall(function() vu:CaptureController() end)
    local okClick = pcall(function() vu:ClickButton2(Vector2.new()) end)
    if not okCapture and not okClick and not antiAfkWarned then
      antiAfkWarned = true
      B.fault("buildai.antiAfk", "VirtualUser unavailable; anti idle kick stays off")
    end
  end, 0.2, "buildai.antiAfk")
  task.spawn(function()
    while B.alive do
      B.try("buildai.windows", sweepWindows)
      B.try("buildai.sample", sampleCash)
      task.wait(0.25)
    end
  end)
  task.spawn(B.safe("buildai.work", work))
end

B.game({
  id = "buildai",
  name = "Build an AI",
  short = "Build an AI",
  tagline = "It builds, wires and trains. You watch it grow.",
  universes = { BA.UNIVERSE },
  places = { BA.PLACE },
  icon = "cpu",
  tabs = function(hub)
    start(hub)
    for _, part in ipairs(BA.parts) do
      if part.start then B.try("buildai." .. part.id, part.start, hub) end
    end
    -- (every part is here now: until this, none of them acts)
    BA.started = true
    farmPage(hub)
    if has("rigs") then
      hub:page({ id = "rigs", title = "Rigs", icon = "server", build = function(page) extend("rigs", page) end })
    end
    if has("shop") then
      hub:page({ id = "shop", title = "Shop", icon = "shopping-cart", build = function(page) extend("shop", page) end })
    end
    if has("extra") then
      hub:page({ id = "extra", title = "Rewards", icon = "gem", build = function(page) extend("extra", page) end })
    end
  end,
})
end

-- ################ lines 55386-55661 ################
do -- buildai_check.lua
-- ============================================================================
--  Build an AI   the connections: what every rack, node, tower and device needs, checked all the time, and put right
--
--  Read from the game (Balancing.Core.Cables, Machines.BootNeeds; Shared.Core.CableGraph, PortNeeds), version 676, and
--  measured live on 2026-12-19:
--   * A rack needs power (PduIn from the drop or tap over its bay: PduLive), a network uplink (Up1 or Up2 into the router or
--     its pod's network box, never into a network switch: Uplinked) and, a liquid one, coolant (CoolIn from the coolant tap
--     over its bay, live once the pod's liquid loop is fitted: CoolantLive). Its nodes need a power lead and a network lead
--     to the rack itself. A tower or an open frame needs both from the room. A device needs its cord in, a network switch
--     its Up port into the router too, an AC or a fan its switch on.
--   * Leads out at one end stay in their port at the other: two such held the last two router ports of a full warehouse, and
--     two racks (eight nodes, 12,800 TF) had no network. They are taken out after a while, and the wiring uses them again.
--   * A lead is sold by one of its plugs (ShopIntent "Sell", the plug's uid); a lead box by its own uid.
--  The other parts do the plugging (racks: cords, hoses, uplinks; run: machines). This one watches the result: a thing that
--  has every lead in and still says it has none is plugged in afresh, dead leads are cleared, spare ones are sold, and the
--  Connections card says in words what is missing where.
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local C = { wait = {}, refused = {}, since = {}, level = {}, replugged = 0, cleared = 0, sold = 0, problems = {}, totals = {} }
BA.checks = C

local function due(key, seconds)
  local now = os.clock()
  if now < (C.wait[key] or 0) then return false end
  C.wait[key] = now + seconds
  BA.dueHit = { wait = C.wait, key = key }
  return true
end
-- How long something has been so (its key seen again and again): seconds. Anything not seen in this look is forgotten.
local seenNow = {}
local function lasting(key)
  local now = os.clock()
  seenNow[key] = true
  C.since[key] = C.since[key] or now
  return now - C.since[key]
end

-- ---------------------------------------------------------------- what is missing
-- The game's own needs in words (Balancing.Core.Machines.BootNeeds)
C.WORDS = { NoPower = "no power", NoNetwork = "no network", NoCoolant = "no coolant", NoPsu = "no power supply", NoSpare = "no second supply",
  PsuShort = "supply too small", PsuTooSmall = "supply too small", NoStorage = "no drive", NoGpu = "no cards", NoRam = "no memory", NoCpu = "no CPU",
  HalfCpu = "one CPU short", NoBoard = "no board", NoCooler = "no cooler", NoFan = "no fans" }
-- Both ends of the lead in a port of a thing: is it in at both
local function inBoth(W, uid, id)
  local plug, far = BA.runner.leadAt(W, { uid = uid }, id)
  return plug ~= nil and far ~= nil and far.state == "Plugged", plug, far
end
C.inBoth = inBoth
-- Every rack, node, tower and device that lacks something: { where, what, entry, kind }
function C.look(W)
  local out = {}
  local totals = { racks = 0, racksOk = 0, nodes = 0, nodesOn = 0, floor = 0, floorOn = 0 }
  local G = BA.rigs
  local function add(where, what, entry, kind) out[#out + 1] = { where = where, what = what, entry = entry, kind = kind } end
  for _, rack in ipairs(W.racks) do
    totals.racks += 1
    local name = rack.bolted and ("Rack " .. tostring(rack.bay)) or "A rack"
    local has = next(rack.rails) ~= nil
    local cool = rack.liquid and rack.model:GetAttribute("CoolantLive") ~= true
    if not rack.bolted then add(name, "waiting for a free bay", rack, "bay")
    elseif not rack.pduLive then add(name, "no power", rack, "power")
    elseif has and not rack.uplinked then add(name, "no network", rack, "net")
    elseif cool then add(name, "no coolant", rack, "cool")
    else totals.racksOk += 1 end
    if rack.bolted and not rack.pduLive and has and not rack.uplinked then add(name, "no network", rack, "net") end
    if rack.bolted and cool and not (rack.pduLive and rack.uplinked) then add(name, "no coolant", rack, "cool") end
  end
  for _, machine in ipairs(W.machines) do
    local retired = G and (G.retired[machine.uid] or G.oldMachine(machine))
    if machine.server then totals.nodes += 1 else totals.floor += 1 end
    if machine.running then
      if machine.server then totals.nodesOn += 1 else totals.floorOn += 1 end
    elseif not retired and machine.state ~= "Held" then
      local need = machine.need
      local where = machine.racked and string.format("Rack %s rail %s", tostring(machine.bay), tostring(machine.rail)) or tostring(machine.title or "A machine")
      -- (a node with no network because its whole rack has none: the rack's line says it)
      local rack = machine.rack
      local rackSays = rack and ((need == "NoNetwork" and not rack.uplinked) or (need == "NoPower" and not rack.pduLive)
        or (need == "NoCoolant" and rack.liquid and rack.model:GetAttribute("CoolantLive") ~= true))
      -- (a node still standing on the floor waits for a rail, whatever lead it says it lacks)
      local words = need == "" and "off" or C.WORDS[need] or need
      if machine.server and not machine.racked and (need == "NoPower" or need == "NoNetwork" or need == "NoCoolant") then words = "waiting for a free rail" end
      if not rackSays then add(where, words, machine, "machine") end
    end
  end
  for _, device in ipairs(W.devices) do
    if device.feed and device.state ~= "Held" and not BA.racks.uselessHere(W, device) then
      local title = tostring(device.title or device.kind)
      if device.feed.state ~= "Plugged" then add(title, "not plugged in", device, "device")
      elseif device.kind == "NetSwitch" and not BA.runner.uplinked(W, device) then add(title, "no uplink to the router", device, "device")
      elseif device.model:GetAttribute("Switch") == false then add(title, "switched off", device, "device") end
    end
  end
  C.problems, C.totals = out, totals
  return out, totals
end

-- ---------------------------------------------------------------- putting it right
-- A lead that is in at both ends where the thing still says it has none, for a while, with nothing above it at fault:
-- plugged in afresh. Each time it did not help the next try waits twice as long (30 s, 1 min, ... 15 min).
local REPLUG = { NoPower = "Power", NoPowerLead = "Power", NoNetwork = "Net", NoNet = "Net" }
local function wrong(W)
  local runner = BA.runner
  for _, machine in ipairs(W.machines) do
    local kind = REPLUG[machine.need or ""]
    local rack = machine.rack
    if kind and machine.placed and not machine.running and not (BA.rigs and BA.rigs.retired[machine.uid]) and inBoth(W, machine.uid, kind) then
      -- (what feeds it must be alive: the rack's uplink or cord, a live circuit, a switch that is uplinked)
      local alive = true
      if rack then alive = kind == "Net" and rack.uplinked or kind == "Power" and rack.pduLive
      elseif kind == "Power" then
        local circuit = runner.circuit(W, runner.machineCircuit(W, machine))
        alive = circuit == nil or (circuit.on and circuit.live)
      end
      local key = machine.uid .. "/" .. kind
      if alive and lasting(key) > 12 and not (C.refused[key] and os.clock() < C.refused[key]) then return machine, kind, key end
    end
  end
  return nil
end
-- A lead with one end in a source (the router, a rack's sockets, an outlet, a tap) and the other end out for 40 seconds:
-- it feeds nothing and holds that port. Not while a run's glitch is being fixed (a popped lead is put back by the wiring).
local function dead(W)
  for _, cable in ipairs(W.cables) do
    if not cable.device and not cable.fixed and #cable.ends == 2 then
      local inPort, out
      for _, plug in ipairs(cable.ends) do
        if plug.state == "Plugged" then inPort = plug elseif plug.state ~= "Held" then out = plug end
      end
      local port = inPort and out and inPort.port and BA.runner.portOf(W, inPort.port)
      if port and port.role == "Source" and lasting("dead." .. tostring(cable.uid)) > 40 and not (C.refused[cable.uid] and os.clock() < C.refused[cable.uid]) then
        return inPort, port, cable
      end
    end
  end
  return nil
end
-- Leads lying free and lead boxes nothing here waits for: kept three of a kind (eight while nodes are on their way in),
-- the rest sold. Only after two minutes lying there, and not within five minutes of being bought.
local KEEP = 3
local function surplus(W)
  local runner, G, K = BA.runner, BA.rigs, BA.racks
  local wanted = {}
  for _, entry in pairs(runner.waiting or {}) do
    if os.clock() - entry.at < 120 then wanted[entry.id] = (wanted[entry.id] or 0) + 1 end
  end
  local comingNodes = K and (K.waitingNodes(W, false) + K.waitingNodes(W, true)) or 0
  local have, list = {}, {}
  for _, cable in ipairs(W.cables) do
    local free = cable.id and not cable.device and not cable.fixed and #cable.ends == 2 and cable.ends[1].state == "Loose" and cable.ends[2].state == "Loose"
    if free then
      local age = lasting("free." .. tostring(cable.uid))
      local bought = G and G.boughtAt[cable.id]
      have[cable.id] = (have[cable.id] or 0) + 1
      if have[cable.id] > KEEP + comingNodes + (wanted[cable.id] or 0) and age > 120 and not (bought and os.clock() - bought < 300) and not C.refused[cable.ends[1].uid] then
        list[#list + 1] = { uid = cable.ends[1].uid, id = cable.id }
      end
    end
  end
  for _, box in ipairs(W.leadBoxes) do
    local bought = G and G.boughtAt[box.contains]
    if box.state == "Loose" and not box.enclosed and BA.cable(box.contains) and lasting("box." .. box.uid) > 240 and not (bought and os.clock() - bought < 300)
      and not wanted[box.contains] and comingNodes == 0 and (have[box.contains] or 0) >= KEEP and not C.refused[box.uid] then
      list[#list + 1] = { uid = box.uid, id = box.contains, count = box.count }
    end
  end
  -- (a lead in use again, a box emptied: forgotten, so its wait starts afresh the next time)
  for key in pairs(C.since) do
    if not seenNow[key] and (string.match(key, "^free%.") or string.match(key, "^box%.")) then C.since[key] = nil end
  end
  return list
end

local function want()
  local O = C.O
  local W = BA.W
  local runner = BA.runner
  if not (O and W and W.lot and runner and runner.O and BA.racks) then return nil end
  if not due("look", 1) then return nil end
  table.clear(seenNow)
  C.look(W)
  local machine, kind, key = wrong(W)
  local plug, port, cable = dead(W)
  local spare = O.tidyLeads and BA.may("Sell") and due("spareLeads", 10) and surplus(W) or {}
  -- (what was not seen this time starts its count again when it is; spare leads are only looked at now and then)
  for old in pairs(C.since) do
    if not seenNow[old] and not string.match(old, "^free%.") and not string.match(old, "^box%.") then C.since[old] = nil end
  end
  if machine and runner.O.wire and due("replug." .. key, 5) then
    return { score = 71, name = string.format("Plug %s in afresh (%s)", runner.where(machine), kind == "Net" and "network" or "power"), run = function()
      local level = math.min((C.level[key] or 0) + 1, 6)
      C.level[key] = level
      C.refused[key] = os.clock() + math.min(15 * 2 ^ level, 900)
      C.since[key] = nil
      if runner.unplug(W, machine, kind) then
        C.replugged += 1
        BA.note(string.format("%s had its %s lead in and no %s: plugging it in afresh.", runner.where(machine), kind == "Net" and "network" or "power", kind == "Net" and "network" or "power"))
      end
    end }
  end
  local glitch = BA.subject():GetAttribute("Glitch")
  if plug and runner.O.wire and not (type(glitch) == "string" and glitch ~= "") and due("dead." .. tostring(cable.uid), 5) then
    return { score = 46, name = "Clear a dead lead out of " .. tostring(port.owner:GetAttribute("Title") or port.key), run = function()
      C.refused[cable.uid] = os.clock() + 120
      local ok = BA.reach(plug.pos or port.attachment.WorldPosition, plug.intent or "PowerIntent", "Unplug", plug.uid)
      BA.putDown()
      if ok then
        C.cleared += 1
        BA.note("Cleared a dead lead out of " .. tostring(port.owner:GetAttribute("Title") or port.key) .. ".")
      end
    end }
  end
  if #spare > 0 and due("sellLeads", 4) then
    return { score = 14, name = "Sell spare leads", run = function()
      local sold = 0
      for index, lead in ipairs(spare) do
        if index > 10 or not B.alive or not BA.may("Sell") then break end
        if BA.call("ShopIntent", "Sell", lead.uid) then sold += lead.count or 1 else C.refused[lead.uid] = os.clock() end
      end
      C.sold += sold
      if sold > 0 then BA.note(string.format("Sold %d spare lead%s.", sold, sold == 1 and "" or "s")) end
    end }
  end
  return nil
end

-- ---------------------------------------------------------------- the card
local function start(hub)
  Config.define("buildai.tidyLeads", false)
  C.O = Config.mirror({ tidyLeads = "buildai.tidyLeads" })
  BA.full("tidyLeads")
  -- (2026-12-19: came after Full auto; a farm already on Full auto gets it on once)
  Config.define("buildai.buy", false)
  Config.define("buildai.checkV1", false)
  if Config.get("buildai.checkV1") ~= true then
    if Config.get("buildai.buy") == true then Config.set("buildai.tidyLeads", true) end
    Config.set("buildai.checkV1", true)
  end
end

local function cards(page)
  local card = page:section({ title = "Connections", icon = "activity", desc = "Power, network and coolant of everything, checked all the time." })
  local line = card:note({ icon = "check", text = "" })
  local rows = {}
  for i = 1, 6 do rows[i] = card:note({ icon = "info", text = "" }) end
  card:button({ id = "buildai.retryAll", label = "Check it all again", desc = "Tries everything it had set aside.", text = "Check", run = function()
    BA.retryAll()
    BA.note("Checking every connection again.")
    Window.toast({ title = "Checking everything again", icon = "activity", tone = "ok", time = 3 })
  end })
  card:toggle({ id = "buildai.tidyLeads", label = "Sell spare leads", desc = "Keeps a few of each, sells the pile.", default = false })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    local W = BA.W
    if not (W and W.lot) then return end
    local problems, totals = C.look(W)
    local parts = {}
    if totals.racks > 0 then parts[#parts + 1] = string.format("Racks %d of %d connected", totals.racksOk, totals.racks) end
    if totals.nodes > 0 then parts[#parts + 1] = string.format("nodes on %d of %d", totals.nodesOn, totals.nodes) end
    if totals.floor > 0 then parts[#parts + 1] = string.format("rigs on %d of %d", totals.floorOn, totals.floor) end
    if #problems == 0 then parts[#parts + 1] = "nothing missing" end
    line.set(#parts > 0 and table.concat(parts, "  ·  ") or "Nothing built yet.")
    for i = 1, 6 do
      local problem = problems[i]
      if i == 6 and #problems > 6 then rows[i].set(string.format("and %d more", #problems - 5))
      else rows[i].set(problem and (problem.where .. ": " .. problem.what .. ".") or "") end
    end
  end, 1, "buildai.checkLine")
end

BA.parts[#BA.parts + 1] = { id = "check", start = start, want = want, rigs = cards }
end

-- ################ lines 55662-55965 ################
do -- buildai_desert.lua
-- ============================================================================
--  Build an AI   the desert: the land, the architect's blueprints, the crew's seven phases, the hall's technicians
--
--  Read from the game on 2026-12-16 (version 676: Balancing.Core.Build, Architect, Staff, Sites; Shared.Core.Build;
--  Client.Screen.Apps.Sites, World.ArchitectController). NOT run live: the alt was in the small warehouse at Gen 5.
--   * The land (Build.Land): 10,000,000,000, needs Gen 7 (Frontier) shipped and the big warehouse owned.
--     BuildIntent("BuyLand"). The save: Sites.Desert.Owned (a time, 0 = not owned).
--   * The architect (Architect): a 500,000,000 fee, 720 s of work, hired at the drawing table in the big warehouse's
--     control room (Building.ArchitectTable; "Stand at the table": Reach rise 6, flat 12): ArchitectIntent("Hire").
--     Four design choices on the way (exterior, lobby, lights, sign): the hub does not answer those (the call is not
--     known yet); the owner picks at the drawing table. Plans: Sites.Desert.Plans {Hired, Done, Work}.
--   * The build (Build.Phases): seven phases, each paid in materials when it starts (1e9 .. 5e9) and a crew wage of
--     1,000,000 a worker a minute while it runs. Crew 4, 8, 16 or 32: speed 4 x (crew / 4) ^ 0.8 (Shared.Core.Build
--     .Speed), so a bigger crew finishes sooner for a little more in all. BuildIntent(nil, "Crew", n) sets it,
--     BuildIntent(nil, "Start", n) starts the next phase (CanStart: NoLand, Running, NoPlans, CantAfford). Out of
--     cash the crew downs tools; it picks up again when the cash is there.
--   * The hall's technicians (Staff): order a rack set up in a bay, StaffIntent("Order", {Bay, Kind}); kinds
--     Datacenter (N4, 6,400 TF a rack), Liquid (L8, 51,200), GenA (A8, 102,400, fiber), GenB (E8, 204,800, Gen 8).
--     Locked until one node of the kind is switched on by hand in a rack in the hall. Answers {Ok, Text, Code}.
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local D = { wait = {}, land = 0, hired = 0, started = 0, ordered = 0 }
BA.desert = D

local function due(key, seconds)
  local now = os.clock()
  if now < (D.wait[key] or 0) then return false end
  D.wait[key] = now + seconds
  BA.dueHit = { wait = D.wait, key = key }
  return true
end

-- ---------------------------------------------------------------- the save
function D.site()
  local data = BA.data()
  local sites = data and type(data.Sites) == "table" and data.Sites
  return sites and type(sites.Desert) == "table" and sites.Desert or {}
end
function D.owned() return (tonumber(D.site().Owned) or 0) > 0 end
function D.plans()
  local plans = D.site().Plans
  return type(plans) == "table" and plans or {}
end
function D.plansDone() return (tonumber(D.plans().Done) or 0) > 0 or B.LP:GetAttribute("PlansDone") == true end
function D.plansHired() return (tonumber(D.plans().Hired) or 0) > 0 or B.LP:GetAttribute("PlansHired") ~= nil end
function D.build()
  local build = D.site().Build
  return type(build) == "table" and build or {}
end
function D.phases()
  local build = BA.bal("Build")
  return build and type(build.Phases) == "table" and build.Phases or {}
end
function D.phase() return tonumber(D.build().Phase) or 0 end
function D.hallBuilt() return BA.hallBuilt() end

-- ---------------------------------------------------------------- the crew
-- The crew for the next phase: the biggest whose whole wage for that phase, with its materials and "Keep back", the
-- cash covers, up to "Largest crew" (the game's own Build.TotalWage and PhaseSeconds).
function D.crewFor(index, O)
  local core = BA.core("Build")
  local balance = BA.bal("Build")
  local phase = D.phases()[index]
  if not (phase and balance) then return nil end
  local steps = balance.Crew and type(balance.Crew.Steps) == "table" and balance.Crew.Steps or { 4, 8, 16, 32 }
  local spare = BA.cash() * (1 - (O.desertKeep or 10) / 100) - (tonumber(phase.Materials) or 0)
  local best
  for _, crew in ipairs(steps) do
    if crew <= (O.crewMax or 32) then
      local wage = core and tonumber((BA.ask(core.TotalWage, index, crew))) or crew * 1e6 * (phase.CrewMinutes or 60) / (4 * (crew / 4) ^ 0.8)
      if wage <= spare and (not best or crew > best) then best = crew end
    end
  end
  return best
end
function D.minutes(index, crew)
  local core = BA.core("Build")
  local seconds = core and tonumber((BA.ask(core.PhaseSeconds, index, crew)))
  return seconds and seconds / 60 or nil
end

-- ---------------------------------------------------------------- the architect's table
function D.table()
  local lot = BA.lot()
  local building = lot and lot:FindFirstChild("Building")
  local found = building and building:FindFirstChild("ArchitectTable", true)
  return found
end

-- ---------------------------------------------------------------- the hall (the desert plot)
function D.lot()
  local folder = workspace:FindFirstChild("Desert")
  local lots = folder and folder:FindFirstChild("Lots")
  for _, lot in ipairs(lots and lots:GetChildren() or {}) do
    if lot:GetAttribute("OwnerUserId") == B.LP.UserId then return lot end
  end
  return nil
end
-- every bay of the hall, by name, and whether a rack stands in it
function D.bays()
  local lot = D.lot()
  local building = lot and lot:FindFirstChild("Building")
  local folder = building and building:FindFirstChild("RackBays")
  local taken = {}
  local objects = lot and lot:FindFirstChild("Objects")
  for _, model in ipairs(objects and objects:GetChildren() or {}) do
    if model:GetAttribute("Kind") == "Rack" and model:GetAttribute("Bay") then taken[model:GetAttribute("Bay")] = true end
  end
  local out = {}
  for _, part in ipairs(folder and folder:GetChildren() or {}) do
    local bay = part:GetAttribute("Bay")
    if type(bay) == "string" then out[#out + 1] = { bay = bay, row = part:GetAttribute("Row"), pod = tonumber(part:GetAttribute("Pod")),
      circuit = part:GetAttribute("Circuit"), part = part, live = part:GetAttribute("Live") ~= false, taken = taken[bay] == true } end
  end
  table.sort(out, function(a, b) return a.bay < b.bay end)
  return out
end
-- StaffIntent racks live in the desert lot, outside BA.W's street scan.
function D.loopPod()
  local lot = D.lot()
  if not lot then
    if D.hallBuilt() then return nil, "Desert lot is not loaded; check workspace.Desert.Lots and OwnerUserId." end
    return nil
  end
  local W = BA.scan(lot)
  local K = BA.racks
  local bays = D.bays()
  local function usable(bay)
    if not (bay.live and K.bayOk(bay.bay) and not K.rackIn(W, bay.bay)) then return false end
    local drop = K.dropOf(W, bay)
    local plug = drop and W.used[drop.key .. "/" .. drop.id]
    return drop ~= nil and (not plug or (plug.cable and plug.cable.id == "RackCord"))
  end
  -- An empty manual bay still needs its pod's loop ordered first: the electrician
  -- only learns the pod from here, and manualJob will not install a liquid rack
  -- without a live loop. Without this signal the two wait on each other for ever.
  local function manualPod()
    local O = D.O
    if not (O and O.manualInstall and not BA.help) then return nil end
    local bay = D.manualCandidate(W, bays, O.manualShare)
    if not bay then
      for _, entry in ipairs(bays) do
        if entry.pod and entry.pod > 0 and not entry.taken and not K.rackIn(W, entry.bay)
          and (D.manualWork_[entry.bay] or D.manualOwn(entry.bay, bays, O.manualShare))
          and not K.loopLive(W, entry) then bay = entry break end
      end
    end
    -- A missing drop is itself a pod-wiring prerequisite, not a reason to suppress the loop request.
    if not (bay and bay.pod and bay.pod > 0 and not K.rackIn(W, bay.bay) and not K.loopLive(W, bay)) then return nil end
    local kind = D.manualWork_[bay.bay] and D.manualWork_[bay.bay].kind or nil
    local blocked
    if not kind then kind, blocked = D.bestManualKind(W, bay) end
    local recipe = kind and D.manualRecipe(kind)
    if recipe and recipe.liquid then return bay.pod end
    return nil, blocked
  end
  for _, rack in ipairs(W.racks) do
    if rack.liquid and rack.bolted then
      for _, bay in ipairs(bays) do
        if bay.bay == rack.bay and not K.loopLive(W, bay) then
          if bay.pod then return bay.pod end
          return nil, "Desert rack bay " .. tostring(bay.bay) .. " has no Pod attribute; inspect Building.RackBays."
        end
      end
    end
  end
  local waiting, unassigned, assigned = false, false, {}
  for _, rack in ipairs(W.racks) do
    if rack.liquid and not rack.bolted and not rack.enclosed and (rack.state == "Loose" or rack.state == "Held") then
      waiting = true
      if type(rack.bay) == "string" and rack.bay ~= "" then assigned[rack.bay] = true else unassigned = true end
    end
  end
  if not waiting then
    local mpod, mblocked = manualPod()
    if mpod then return mpod end
    return nil, mblocked
  end
  local pod, reason, servedAssigned
  -- StaffIntent gives its rack a Bay before it is bolted; another pod cannot serve it.
  for _, bay in ipairs(bays) do
    if assigned[bay.bay] and usable(bay) then
      if K.loopLive(W, bay) then servedAssigned = true
      elseif bay.pod and bay.pod > 0 then
        if not pod or bay.pod < pod then pod = bay.pod end
      else
        reason = "Desert rack bay " .. tostring(bay.bay) .. " has no Pod attribute; inspect Building.RackBays."
      end
    end
  end
  if pod then return pod end
  if unassigned then
    for _, bay in ipairs(bays) do
      if usable(bay) then
        if K.loopLive(W, bay) then return nil end
        if bay.pod and bay.pod > 0 then
          if not pod or bay.pod < pod then pod = bay.pod end
        else
          reason = "Desert rack bay " .. tostring(bay.bay) .. " has no Pod attribute; inspect Building.RackBays."
        end
      end
    end
  end
  if pod then return pod end
  local mpod, mblocked = manualPod()
  if mpod then return mpod end
  return nil, reason or mblocked or (not servedAssigned and "Desert liquid rack is waiting, but no usable bay/drop was found; inspect Desert Building.Taps and Cables." or nil)
end
-- the strongest rack kind the technicians may set up now (its class built by hand once, the generation shipped)
function D.bestKind()
  local staff = BA.bal("Staff")
  if not staff then return nil end
  local data = BA.data()
  local hand = data and type(data.HandBuilt) == "table" and data.HandBuilt or {}
  local CLASS = { Datacenter = "RackNode", Liquid = "LiquidNode", GenA = "GenANode", GenB = "GenBNode" }
  local best, bestTf
  for _, kind in ipairs(staff.KindOrder or {}) do
    local row = staff.Kinds and staff.Kinds[kind]
    local open = row and hand[CLASS[kind] or ""] and not (D.noKind[kind] and os.clock() - D.noKind[kind] < 600)
    if kind == "GenB" and BA.gen() < 8 then open = false end
    if open and (not best or (row.TF or 0) > bestTf) then best, bestTf = kind, row.TF or 0 end
  end
  return best
end
D.noKind = {}
function D.kindPrice(kind)
  local staff = BA.bal("Staff")
  local row = staff and staff.Kinds and staff.Kinds[kind]
  local total = 0
  for id, count in pairs(row and type(row.Parts) == "table" and row.Parts or {}) do total += BA.price(id) * (tonumber(count) or 1) end
  return total
end
-- Row fiber, encoded in save data Sites.Desert.FiberRows as row letters
-- (Balancing.Core.FiberRows: bay "C1" is row "C"). Fiber kinds (GenA/GenB)
-- only go in rows whose fiber is lit; the server refuses the rest NoFiber.
function D.fiberRow(bay)
  if type(bay) == "table" then
    if type(bay.row) == "string" and bay.row ~= "" then return bay.row end
    if type(bay.bay) == "string" then return string.match(bay.bay, "^(%u)%d+$") end
  elseif type(bay) == "string" then
    return string.match(bay, "^(%u)%d+$")
  end
  return nil
end
function D.fiberLit(W, bay)
  local row = D.fiberRow(bay)
  if not row then return false end
  local data = BA.data()
  local desert = data and type(data.Sites) == "table" and data.Sites.Desert
  local encoded = desert and desert.FiberRows
  if type(encoded) ~= "string" then
    local lot = W and W.lot
    if lot and type(lot.GetAttribute) == "function" then
      local ok, v = pcall(function() return lot:GetAttribute("FiberRows") end)
      if ok then encoded = v end
    end
  end
  return type(encoded) == "string" and string.find(encoded, row, 1, true) ~= nil
end
-- The strongest technician kind this bay may take: hand-built unlocked, not in
-- NoFiber/PartLocked backoff, and (for fiber kinds) in a lit row.
function D.kindForBay(W, bay)
  local staff = BA.bal("Staff")
  if not staff then return nil end
  local data = BA.data()
  local hand = data and type(data.HandBuilt) == "table" and data.HandBuilt or {}
  local CLASS = { Datacenter = "RackNode", Liquid = "LiquidNode", GenA = "GenANode", GenB = "GenBNode" }
  local best, bestTf
  for _, kind in ipairs(staff.KindOrder or {}) do
    local row = staff.Kinds and staff.Kinds[kind]
    local open = row and hand[CLASS[kind] or ""] and not (D.noKind[kind] and os.clock() - D.noKind[kind] < 600)
    if kind == "GenB" and BA.gen() < 8 then open = false end
    if open and row.Fiber and not D.fiberLit(W, bay) then open = false end
    if open and (not best or (row.TF or 0) > bestTf) then best, bestTf = kind, row.TF or 0 end
  end
  return best
end

-- Manual installation owns an evenly spread share of the bay names. Occupancy never changes the partition.
D.manual_, D.manualWork_, D.manualPending_ = {}, {}, {}
D.manualBayWait_, D.manualBoxWait_ = {}, {}
function D.manualOwn(name, bays, share)
  local names = {}
  for _, bay in ipairs(bays or {}) do names[#names + 1] = bay.bay end
  table.sort(names)
  local shareN = math.clamp(tonumber(share) or 0, 0, 100)
  for index, bayName in ipairs(names) do
    -- Evenly spread share (Bresenham), stable while occupancy changes: not one prefix block.
    if bayName == name then return math.floor(index * shareN / 100) > math.floor((index - 1) * shareN / 100) end
  end
  return false
end
function D.manualGuard(name, W)
  local at = D.manual_[name]
  if at and (os.clock() - at < 600 or (W and BA.racks and BA.racks.rackIn(W, name))) then return true end
  D.manual_[name] = nil
  D.manualWork_[name] = nil
  return false
end
function D.manualCandidate(W, bays, share)
  local K = BA.racks
  for _, bay in ipairs(bays) do
    local assigned = false
    for _, rack in ipairs(W.racks or {}) do if rack.bay == bay.bay then assigned = true break end end
    if D.manualOwn(bay.bay, bays, share) and bay.live and not bay.taken and not assigned
      and os.clock() >= (D.manualBayWait_[bay.bay] or 0) and (not K or K.bayOk(bay.bay))
      and not (K and K.rackIn(W, bay.bay)) and not D.manualGuard(bay.bay, W)
      and not (D.ordered_[bay.bay] and os.clock() - D.ordered_[bay.bay] < 300) then return bay end
  end
  return nil
end
-- A manual bay whose rack is already bolted (a reload mid-install loses the in-memory work state):
-- resume it when the best kind's recipe rack is the one standing there. Technicians skip manual
-- bays while manual install is on, so a bolted rack in one is ours to finish, never theirs.
function D.manualResume(W, bays, share)
  local K = BA.racks
  for _, bay in ipairs(bays or {}) do
    if D.manualOwn(bay.bay, bays, share) and bay.live
      and not (D.ordered_[bay.bay] and os.clock() - D.ordered_[bay.bay] < 300) then
      local rack = K and K.rackIn(W, bay.bay)
      if rack then
        local kind = D.bestManualKind(W, bay, rack.id)
        local recipe = kind and D.manualRecipe(kind)
        if recipe and recipe.rack == rack.id then
          local running = 0
          for _, machine in ipairs(W.machines or {}) do
            if machine.racked and machine.bay == bay.bay and machine.running then running += 1 end
          end
          local complete = recipe.nodeCount and running >= recipe.nodeCount and rack.pduLive and (recipe.fiber or rack.uplinked)
          if not complete then return bay, kind end
        end
      end
    end
  end
  return nil
end
-- Staff recipes include ready-built nodes: the manual path buys them whole (never
-- case/socket parts separately). A locked ready-built excludes the kind in
-- bestManualKind via the buyable check on missing parts.
function D.manualRecipe(kind, forceParts)
  local staff = BA.bal("Staff")
  local row = staff and staff.Kinds and staff.Kinds[kind]
  local items = BA.bal("Shop")
  items = items and items.Prebuilt and items.Prebuilt.Items or {}
  if not (row and type(row.Parts) == "table") then return nil, "Staff recipe for " .. tostring(kind) .. " is unavailable" end
  local recipe = { kind = kind, needs = {}, nodeCount = 0, rack = row.Rack }
  local function add(id, count) recipe.needs[id] = (recipe.needs[id] or 0) + count end
  for id, amount in pairs(row.Parts) do
    local count = tonumber(amount)
    if type(id) ~= "string" or not count or count < 1 then return nil, "Invalid Staff recipe for " .. tostring(kind) end
    local item = items[id]
    if item and item.Class then
      -- ready-built node is bought whole and slid in: never buy its case/socket parts separately
      if recipe.nodeItem and recipe.nodeItem ~= id then return nil, "Mixed node classes in " .. tostring(kind) end
      -- The shop SKU is NodeL8Built/NodeBuilt/etc. The delivered model's PartId
      -- is the chassis (Staff.Chassis / Machines.Classes[Class].Case), not the SKU.
      local machines = BA.bal("Machines")
      local class = machines and machines.Classes and machines.Classes[item.Class]
      local chassis = row.Chassis or (class and class.Case)
      if not chassis and BA.classes then
        local known = BA.classes()[item.Class]
        chassis = known and known.case
      end
      if type(chassis) ~= "string" or chassis == "" then return nil, "Missing chassis for " .. tostring(id) end
      recipe.readyItem, recipe.nodeCase = id, chassis
      recipe.nodeCount += count
      -- HandBuilt gates ready-built A8/E8. Build from the actual class parts until unlocked.
      if (forceParts or not BA.buyable(id)) and class and type(class.Parts) == "table" and #class.Parts > 0 then
        recipe.nodeItem, recipe.nodeParts = chassis, class.Parts
        add(chassis, count)
        for _, part in ipairs(class.Parts) do add(part.Part, count) end
      else
        recipe.nodeItem, recipe.nodeParts = id, {}
        add(id, count)
      end
    else
      add(id, count)
      local part = BA.row(id)
      if (part and part.Kind == "Rack") or (not recipe.rack and id ~= "RackCord" and string.match(id, "^Rack")) then recipe.rack = id end
    end
  end
  if not (recipe.rack and recipe.nodeCase and recipe.nodeCount > 0) then
    return nil, "Staff recipe lacks a rack or node class; print Staff.Kinds[" .. tostring(kind) .. "].Parts"
  end
  recipe.liquid = (BA.row(recipe.rack) or {}).Liquid == true
  recipe.fiber = row.Fiber == true
  return recipe
end
function D.bestManualKind(W, bay, rackId)
  local staff = BA.bal("Staff")
  local best, bestTf, blocked, bestStock
  for _, kind in ipairs(staff and staff.KindOrder or {}) do
    local row = staff.Kinds and staff.Kinds[kind]
    local recipe, why = row and D.manualRecipe(kind)
    if why then blocked = blocked or why end
    local open = recipe and (not rackId or recipe.rack == rackId) and (kind ~= "GenB" or BA.gen() >= 8)
    if open and row and row.Fiber and W and bay and not D.fiberLit(W, bay) then
      open = false
      blocked = blocked or ("row " .. tostring(D.fiberRow(bay) or "?") .. " has no fiber yet; lay it from a fiber drum")
    end
    if open and W and bay then
      local missing = D.manualMissing(W, recipe, bay)
      for id in pairs(missing) do
        if not BA.buyable(id) then open = false blocked = blocked or (id .. " is not buyable; print Shop.Items[" .. id .. "]") break end
      end
    end
    local stock = 0
    if open and W and bay then
      for _, machine in ipairs(W.machines or {}) do
        if D.manualNodeMatches(machine, recipe) and (D.manualNodeUnassigned(machine) or machine.bay == bay.bay) then stock += 1 end
      end
    end
    if open and (not best or stock > bestStock or (stock == bestStock and (row.TF or 0) > bestTf)) then
      best, bestTf, bestStock = kind, row.TF or 0, stock
    end
  end
  return best, blocked
end
function D.manualNodeMatches(machine, recipe)
  return (recipe.nodeCase ~= nil and machine.id == recipe.nodeCase) or (recipe.nodeItem ~= nil and machine.id == recipe.nodeItem)
    or (recipe.readyItem ~= nil and machine.id == recipe.readyItem)
end
function D.manualNodeUnassigned(machine)
  return not machine.racked and (machine.bay == nil or machine.bay == "")
end
function D.manualMissing(W, recipe, bay, group)
  local have, missing = {}, {}
  local function owns(name) return name == bay.bay or (group and group[name] == true) end
  local function add(id, count) if id then have[id] = (have[id] or 0) + (count or 1) end end
  local own = {}
  for _, rack in ipairs(W.racks or {}) do
    if rack.bolted and owns(rack.bay) then add(rack.id) own[rack.uid] = true end
    -- Delivered racks may still be inside a truck or wrapped pallet; count
    -- their actual entries, even before they can be picked up.
    if not rack.bolted and (rack.state == "Loose" or rack.state == "Held" or rack.enclosed)
      and (not rack.bay or rack.bay == "" or owns(rack.bay)) then add(rack.id) end
  end
  for _, machine in ipairs(W.machines or {}) do
    if D.manualNodeMatches(machine, recipe) and (owns(machine.bay) or D.manualNodeUnassigned(machine)) then
      -- Convert delivered chassis back to the shop SKU for inventory accounting.
      add(recipe.nodeItem or recipe.nodeCase)
      if owns(machine.bay) then own[machine.uid] = true end
      if #(recipe.nodeParts or {}) > 0 then
        local sockets = {}
        for _, socket in ipairs(BA.sockets(BA.machineOf(machine.model))) do sockets[socket.Path] = socket end
        for _, part in ipairs(recipe.nodeParts or {}) do
          local socket = sockets[part.Socket]
          if socket and socket.Part and (type(socket.Part) ~= "table" or socket.Part.Id == part.Part) then add(part.Part) end
        end
      end
    end
  end
  for _, part in ipairs(W.loose or {}) do if part.state == "Loose" then add(part.id) end end
  for id, count in pairs(BA.packed(W)) do add(id, count) end
  for _, box in ipairs(W.leadBoxes or {}) do
    if not BA.cable(box.contains) then add(box.contains, box.count) end
  end
  for _, cable in ipairs(W.cables or {}) do
    local used = false
    for _, plug in ipairs(cable.ends or {}) do
      local uid = type(plug.port) == "string" and string.match(plug.port, "^([^/]+)/")
      if uid and own[uid] then used = true end
    end
    if used then add(cable.id) end
  end
  for id, count in pairs(recipe.needs or {}) do
    local spare = BA.cable(id) and BA.spareLeads(W, id) or 0
    local need = math.max(0, count - (have[id] or 0) - spare)
    if need > 0 then missing[id] = need end
  end
  local price = 0
  for id, count in pairs(missing) do price += BA.price(id) * count end
  return missing, price
end
-- A rolling order window: buy for up to five compatible bays (20 ready-built
-- servers at four per rack), while reserving/assembling only the current bay.
function D.manualBulkNeed(W, bay, recipe, bays, O)
  if not (recipe.readyItem and recipe.nodeItem == recipe.readyItem and recipe.nodeCount and recipe.nodeCount > 0) then
    local missing, price = D.manualMissing(W, recipe, bay)
    return missing, price, 1
  end
  local group = { [bay.bay] = true }
  local n = 1
  local K = BA.racks
  for _, other in ipairs(bays or {}) do
    if n >= 5 then break end
    if not group[other.bay] and other.live and not other.taken and D.manualOwn(other.bay, bays, O.manualShare)
      and os.clock() >= (D.manualBayWait_[other.bay] or 0) and K.bayOk(other.bay)
      and not D.manualWork_[other.bay] and not D.manual_[other.bay]
      and not (D.ordered_[other.bay] and os.clock() - D.ordered_[other.bay] < 300)
      and (not recipe.fiber or D.fiberLit(W, other)) and not K.rackIn(W, other.bay) then
      local assigned = false
      for _, rack in ipairs(W.racks or {}) do if rack.bay == other.bay then assigned = true break end end
      if not assigned then group[other.bay], n = true, n + 1 end
    end
  end
  local bulk = table.clone(recipe)
  bulk.needs = {}
  for id, count in pairs(recipe.needs or {}) do bulk.needs[id] = count * n end
  local missing, price = D.manualMissing(W, bulk, bay, group)
  return missing, price, n
end
function D.manualAffordable(price, O)
  return price <= BA.cash() * (1 - (O.desertKeep or 10) / 100)
end
local function manualFail(bay, reason)
  D.manualReason = "Bay " .. bay.bay .. ": " .. tostring(reason)
  D.wait.manual = os.clock() + 4
  BA.note("Manual desert install: " .. D.manualReason .. ".")
  return false
end
-- A rejected empty bay must not monopolize the next ten minutes of manual work.
function D.manualDeferBay(bay, reason)
  D.manualBayWait_[bay.bay] = os.clock() + 45
  D.manual_[bay.bay], D.manualWork_[bay.bay], D.manualPending_[bay.bay] = nil, nil, nil
  D.manualReason = "Bay " .. bay.bay .. ": " .. tostring(reason) .. "; trying another bay"
  D.wait.manual = os.clock() + 0.3
  BA.note("Manual desert install: " .. D.manualReason)
  return false
end
-- Open only the outermost, accessible package. An OpenBox can remove the uid or
-- change its children. Never issue a second OpenBox against that same snapshot.
function D.manualDeliveryBox(W, recipe)
  local selected, rank
  for _, box in ipairs(W.boxes or {}) do
    local priority = box.role == "Container" and 3 or box.role == "Pallet" and 2 or (box.contains and recipe.needs[box.contains] and 1 or 0)
    if priority > 0 and not box.enclosed and not (W.covered or {})[box.uid] and not box.open and not box.flat
      and os.clock() >= (D.manualBoxWait_[box.uid] or 0) and (not selected or priority > rank) then
      selected, rank = box, priority
    end
  end
  return selected
end
function D.manualOpenDelivery(W, bay, recipe)
  local box = D.manualDeliveryBox(W, recipe)
  if not box then return false end
  local ok, value, why = BA.openBox(box)
  D.manualBoxWait_[box.uid] = os.clock() + (ok and 2 or 8)
  if ok then
    BA.note("Opened " .. tostring(box.role or "box") .. " for desert bay " .. bay.bay .. "; refreshing stock")
  else
    BA.note("Deferred delivery " .. tostring(box.uid) .. ": " .. tostring(why or value) .. "; refreshing stock")
  end
  D.wait.manual = os.clock() + 0.3
  return true
end
-- Exactly one supported physical step per job. The desert scan remains local and never replaces BA.W.
function D.manualNetKind(W, machine, recipe)
  -- GenA/GenB chassis use a direct FiberLead to the hall FDrop, not rack Ethernet.
  local row = BA.row(machine.id)
  if row and row.NetPort == "Fiber" then return "Fiber" end
  if W.ports and BA.runner.sinkOf(W, machine, "Fiber") then return "Fiber" end
  if W.ports and BA.runner.sinkOf(W, machine, "Net") then return "Net" end
  return recipe.fiber and "Fiber" or "Net"
end
function D.manualBuyLead(bay, id)
  if not id then return false end
  local pending = D.manualLeadPending_ or {}
  D.manualLeadPending_ = pending
  if (BA.coming()[id] or 0) > 0 or (pending[id] and os.clock() - pending[id] < 45) then
    D.manualReason = "Bay " .. bay.bay .. ": waiting for " .. id
    D.wait.manual = os.clock() + 1
    return false
  end
  if not BA.buyable(id) or not D.manualAffordable(BA.price(id), D.O or {}) or BA.orderRoom() < 1 then
    return manualFail(bay, "missing " .. id .. "; shop locked, reserve or order limit")
  end
  D.manualShopWait_ = D.manualShopWait_ or {}
  if os.clock() < (D.manualShopWait_[id] or 0) then
    D.manualReason = "Bay " .. bay.bay .. ": waiting to recheck " .. id .. " delivery stock"
    D.wait.manual = os.clock() + 1
    return false
  end
  local ok, value, why = BA.buy(id, 1)
  if not ok then
    D.manualShopWait_[id] = os.clock() + (value == "Stopped" and 30 or 8)
    return manualFail(bay, "could not order " .. id .. ": " .. tostring(why or value))
  end
  D.manualShopWait_[id] = nil
  pending[id] = os.clock()
  D.manualReason = "Bay " .. bay.bay .. ": ordered " .. id
  D.wait.manual = os.clock() + 1
  return false
end
function D.manualStep(W, bay, recipe, physicalOnly)
  local K, R, G = BA.racks, BA.runner, BA.rigs
  local rack = K.rackIn(W, bay.bay)
  if not rack then
    local loose
    for _, entry in ipairs(W.racks or {}) do
      if entry.id == recipe.rack and not entry.bolted and not entry.enclosed and not (W.covered or {})[entry.uid] and (entry.state == "Loose" or entry.state == "Held")
        and (not entry.bay or entry.bay == "" or entry.bay == bay.bay) then loose = entry break end
    end
    if not loose then
      if physicalOnly then return nil, "waiting for rack delivery" end
      return manualFail(bay, "rack delivery is not on the desert lot")
    end
    local marker
    for _, entry in ipairs(K.bays(W)) do if entry.bay == bay.bay then marker = entry break end end
    if not marker then return D.manualDeferBay(bay, "rack marker is missing") end
    if not marker.live or not K.bayOk(bay.bay) then return D.manualDeferBay(bay, "rack bay is not available") end
    if not K.dropOf(W, marker) then return D.manualDeferBay(bay, "power drop is missing") end
    if recipe.liquid and not K.loopLive(W, marker) then return D.manualDeferBay(bay, "coolant loop is not live") end
    local view = BA.controller("RackView")
    if not view or type(view.BayFor) ~= "function" then return D.manualDeferBay(bay, "RackView.BayFor unavailable") end
    local function valid(spot)
      return type(spot) == "table" and typeof(spot.CFrame) == "CFrame" and (not spot.Bay or spot.Bay == bay.bay)
    end
    local target = marker.part and marker.part.CFrame or CFrame.new(marker.pos)
    local spot, reason = BA.ask(view.BayFor, loose.model, target)
    if not valid(spot) then
      -- RackView can depend on the held model and nearby streamed bay. Retry
      -- after taking the rack and walking to the actual marker, not a guessed frame.
      if not BA.take(loose) then return D.manualDeferBay(bay, "rack would not roll") end
      K.standBy(marker.pos, marker.front, 4)
      spot, reason = BA.ask(view.BayFor, loose.model, target)
      if not valid(spot) then spot, reason = BA.ask(view.BayFor, loose.model, CFrame.new(marker.pos)) end
      if not valid(spot) then
        local size = BA.layout and BA.layout.sizeOf(loose.model) or Vector3.new(4.2, 6.4, 4)
        BA.putDown(K.aside(BA.scan(W.lot), size, nil))
        return D.manualDeferBay(bay, "RackView did not snap (" .. tostring(reason or (type(spot) == "table" and spot.Bay) or "no frame") .. ")")
      end
    end
    if not K.bolt(W, loose, marker, spot, true) then return D.manualDeferBay(bay, "rack bolt refused") end
    D.manualBayWait_[bay.bay] = nil
    return true
  end
  if physicalOnly then return D.manualPlaceNode(W, bay, recipe, rack) end
  if not rack.pduLive then
    local before = K.corded
    K.cordRack(W, rack)
    if K.corded == before then return manualFail(bay, "RackCord failed or is missing") end
    return true
  end
  if rack.liquid and not (W.used or {})[rack.uid .. "/CoolIn"] then
    local before = K.plumbed
    K.plumbRack(W, rack)
    if K.plumbed == before then return manualFail(bay, "coolant hose failed or is missing") end
    return true
  end
  local count, needsEthernet = 0, false
  for _, machine in ipairs(W.machines or {}) do
    if machine.racked and machine.bay == bay.bay then
      count += 1
      if D.manualNetKind(W, machine, recipe) == "Net" then needsEthernet = true end
    end
  end
  if needsEthernet and not rack.uplinked then
    local before = K.uplinked
    local _, why, needed = K.uplink(W, rack.model, rack.uid, { "Up1", "Up2" })
    if K.uplinked == before then
      if needed then return D.manualBuyLead(bay, needed) end
      return manualFail(bay, "rack uplink: " .. tostring(why or "no free/reachable router port"))
    end
    return true
  end
  for _, machine in ipairs(W.machines or {}) do
    if machine.racked and machine.bay == bay.bay then
      for _, kind in ipairs({ "Power", D.manualNetKind(W, machine, recipe) }) do
        local ok, why = R.wire(W, machine, kind)
        if not ok then
          local waiting = R.waiting and R.waiting[machine.uid .. "/" .. kind]
          if why == "nolead" and waiting then return D.manualBuyLead(bay, waiting.id) end
          return manualFail(bay, "node " .. kind .. " lead: " .. tostring(why))
        end
      end
      if not machine.running then
        if not BA.powerOn(machine) then return manualFail(bay, "node power refused; Need=" .. tostring(machine.need)) end
        return true
      end
    end
  end
  if count >= recipe.nodeCount then
    D.manualWork_[bay.bay], D.manualPending_[bay.bay], D.manualReason = nil, nil, nil
    BA.note("Manual desert bay " .. bay.bay .. " is complete.")
    return true
  end
  local placed, reason = D.manualPlaceNode(W, bay, recipe, rack)
  if placed == nil then return manualFail(bay, reason) end
  return placed
end
-- Rack.CanRack only requires a bolted compatible rack and a free rail.
function D.manualPlaceNode(W, bay, recipe, rack)
  local K, G = BA.racks, BA.rigs
  local reason = "waiting for accessible " .. tostring(recipe.nodeCase) .. " chassis"
  for _, machine in ipairs(W.machines or {}) do
    if D.manualNodeMatches(machine, recipe) and not machine.racked and (D.manualNodeUnassigned(machine) or machine.bay == bay.bay)
      and (machine.state == "Loose" or (machine.state == "Held" and machine.owner == B.LP.UserId))
      and not machine.enclosed and not (W.covered or {})[machine.uid] then
      local sockets, incomplete = {}, false
      if #(recipe.nodeParts or {}) > 0 then
        for _, socket in ipairs(BA.sockets(BA.machineOf(machine.model))) do sockets[socket.Path] = socket end
        for _, part in ipairs(recipe.nodeParts) do
          local socket = sockets[part.Socket]
          if socket and (not socket.Part or (type(socket.Part) == "table" and socket.Part.Id ~= part.Part)) then
            incomplete = true
            reason = "waiting for " .. tostring(part.Part) .. " (" .. tostring(part.Socket) .. ")"
            for _, loose in ipairs(W.loose or {}) do
              if loose.id == part.Part and loose.state == "Loose" and not loose.enclosed and not (W.covered or {})[loose.uid] then
                if G.doFit(W, { machine = machine, part = loose, path = part.Socket, out = socket.Part }) then return true end
                return manualFail(bay, "part " .. tostring(part.Part) .. " would not seat")
              end
            end
          elseif not socket then
            incomplete = true
          end
        end
      end
      if not incomplete and K.nodeReady(W, machine) then
        local chosen, rail = K.railFor(W, machine, bay.bay)
        if not chosen and not rack.pduLive and rack.bolted and (rack.liquid == true) == (machine.liquid == true) then
          for i = 1, (rack.railCount or 4) do
            if not (rack.rails or {})[i] then chosen, rail = rack, i break end
          end
        end
        if chosen and rail then
          local before = K.racked
          K.rackNode(W, machine, chosen, rail)
          if K.racked == before then return manualFail(bay, "node would not rack") end
          return true
        end
        reason = "no free compatible rail in " .. bay.bay
      elseif not incomplete then
        reason = "node is not ready; Need=" .. tostring(machine.need)
      end
    end
  end
  return nil, reason
end
function D.manualPhysicalReady(W, bay, recipe)
  local K = BA.racks
  local rack = K.rackIn(W, bay.bay)
  if not rack then
    for _, entry in ipairs(W.racks or {}) do
      if entry.id == recipe.rack and not entry.bolted and not entry.enclosed and not (W.covered or {})[entry.uid] and (entry.state == "Loose" or entry.state == "Held")
        and (not entry.bay or entry.bay == "" or entry.bay == bay.bay) then
        if not K.bayOk(bay.bay) then return false end
        if recipe.liquid and not K.loopLive(W, bay) then return false end
        return K.dropOf(W, bay) ~= nil
      end
    end
  else
    for _, machine in ipairs(W.machines or {}) do
      if D.manualNodeMatches(machine, recipe) and not machine.racked and (D.manualNodeUnassigned(machine) or machine.bay == bay.bay)
        and not machine.enclosed and not (W.covered or {})[machine.uid] then
        if K.nodeReady(W, machine) then return true end
        if #(recipe.nodeParts or {}) > 0 then
          local needs, sockets = {}, {}
          for _, socket in ipairs(BA.sockets(BA.machineOf(machine.model))) do sockets[socket.Path] = socket end
          for _, part in ipairs(recipe.nodeParts) do
            local socket = sockets[part.Socket]
            if socket and (not socket.Part or (type(socket.Part) == "table" and socket.Part.Id ~= part.Part)) then needs[part.Part] = true end
          end
          for _, part in ipairs(W.loose or {}) do
            if needs[part.id] and part.state == "Loose" and not part.enclosed and not (W.covered or {})[part.uid] then return true end
          end
        end
      end
    end
  end
  return false
end
function D.manualUpgradeJob(W, bays, O)
  local K = BA.racks
  local staff = BA.bal("Staff")
  if not staff or not staff.Kinds then return nil end
  local phase = BA.subject():GetAttribute("TrainPhase")
  if phase == "Stretch" or phase == "Test" then return nil end
  local best
  for _, kind in ipairs(staff.KindOrder or {}) do
    local row = staff.Kinds[kind]
    local recipe = (kind ~= "GenB" or BA.gen() >= 8) and D.manualRecipe(kind)
    if row and recipe then
      for _, incoming in ipairs(W.machines or {}) do
        if D.manualNodeMatches(incoming, recipe) and D.manualNodeUnassigned(incoming)
          and incoming.state == "Loose" and not incoming.enclosed and not (W.covered or {})[incoming.uid]
          and K.nodeReady(W, incoming) then
          for _, bay in ipairs(bays) do
            local rack = K.rackIn(W, bay.bay)
            if D.manualOwn(bay.bay, bays, O.manualShare) and rack and rack.id == recipe.rack and rack.pduLive
              and (not recipe.fiber or D.fiberLit(W, bay)) then
              for _, old in ipairs(W.machines or {}) do
                if old.racked and old.bay == bay.bay and not D.manualNodeMatches(old, recipe) then
                  local oldTF = select(1, BA.rate(BA.machineOf(old.model))) or 0
                  local newTF = select(1, BA.rate(BA.machineOf(incoming.model))) or 0
                  if newTF > oldTF and oldTF > 0 and (not best or newTF - oldTF > best.gain) then
                    best = { bay = bay, rack = rack, old = old, new = incoming, recipe = recipe, kind = kind, gain = newTF - oldTF }
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  if not best then return nil end
  return { score = 73, name = "Upgrade manual bay " .. best.bay.bay, run = function()
    BA.noJudge = true
    D.wait.manual = os.clock() + 2
    local before = K.unracked
    K.unrack(W, best.old)
    if K.unracked == before then return manualFail(best.bay, "old node would not leave the rail") end
    D.manual_[best.bay.bay] = os.clock()
    D.manualWork_[best.bay.bay] = { kind = best.kind, recipe = best.recipe }
    task.wait(0.15)
    local fresh = BA.scan(W.lot)
    local replacement = fresh.byUid and fresh.byUid[best.new.uid] or nil
    local rack = K.rackIn(fresh, best.bay.bay)
    if replacement and rack and not replacement.racked then
      local selected, rail = K.railFor(fresh, replacement, best.bay.bay)
      if selected and rail then K.rackNode(fresh, replacement, selected, rail) end
    end
    D.manualReason = "Upgrading " .. best.bay.bay .. " by hand; old node retained"
  end }
end
function D.manualJob(W)
  local O = D.O
  if not (O and O.manualInstall and D.hallBuilt()) or BA.help then return nil end
  local lot = (W and W.lot) or D.lot()
  if not lot then D.manualReason = "Desert lot is not loaded; check owner and Building.RackBays" return nil end
  local at = BA.data() and BA.data().At
  if at and at ~= "Desert" then D.manualReason = "Travel to the desert to install servers by hand" return nil end
  W = W or BA.scan(lot)
  local bays = D.bays()
  local bay
  for _, entry in ipairs(bays) do if D.manualWork_[entry.bay] and D.manualGuard(entry.bay, W) then bay = entry break end end
  if not bay then
    local resumed, resumedKind = D.manualResume(W, bays, O.manualShare)
    if resumed then
      bay = resumed
      D.manual_[bay.bay] = os.clock()
      D.manualWork_[bay.bay] = { kind = resumedKind }
    end
  end
  bay = bay or D.manualCandidate(W, bays, O.manualShare)
  if not bay then
    if os.clock() >= (D.wait.manual or 0) then
      local upgrade = D.manualUpgradeJob(W, bays, O)
      if upgrade then return upgrade end
    end
    D.manualReason = "No free manual bay; waiting for a compatible higher-tier node to upgrade"
    return nil
  end
  local kind, blocked
  local work = D.manualWork_[bay.bay]
  if work then kind = work.kind else kind, blocked = D.bestManualKind(W, bay) end
  local recipe, why = work and work.recipe or (kind and D.manualRecipe(kind))
  if recipe and not (work and work.recipe) and #(recipe.nodeParts or {}) == 0 then
    for _, machine in ipairs(W.machines or {}) do
      if D.manualNodeMatches(machine, recipe) and D.manualNodeUnassigned(machine) and not BA.racks.nodeReady(W, machine) then
        local partsRecipe = D.manualRecipe(kind, true)
        if partsRecipe and #(partsRecipe.nodeParts or {}) > 0 then recipe = partsRecipe end
        break
      end
    end
  end
  if not recipe then D.manualReason = blocked or why or "No manual Staff recipe is available; print Staff.Kinds and Shop.Prebuilt.Items" return nil end
  if recipe.fiber and not D.fiberLit(W, bay) then
    D.manualReason = "Bay " .. bay.bay .. " waits for fiber in row " .. tostring(D.fiberRow(bay) or "?") .. ": lay it from a fiber drum"
    return nil
  end
  local missing, price = D.manualMissing(W, recipe, bay)
  local orderMissing, _, bulkBays = D.manualBulkNeed(W, bay, recipe, bays, O)
  local physical = D.manualPhysicalReady(W, bay, recipe)
  local service = false
  local rackOnBay = BA.racks.rackIn(W, bay.bay)
  if rackOnBay then
    if not rackOnBay.pduLive and BA.spareLeads(W, "RackCord") > 0 then service = true end
    if rackOnBay.pduLive and rackOnBay.liquid and not (W.used or {})[rackOnBay.uid .. "/CoolIn"]
      and BA.racks.loopLive(W, bay) and BA.spareLeads(W, "CoolantHose") > 0 then service = true end
    if rackOnBay.pduLive and (not rackOnBay.liquid or (W.used or {})[rackOnBay.uid .. "/CoolIn"]) then
      for _, machine in ipairs(W.machines or {}) do
        if machine.racked and machine.bay == bay.bay and not machine.running then
          local net = D.manualNetKind(W, machine, recipe)
          if net == "Fiber" and BA.spareLeads(W, "FiberLead") > 0 then service = true break end
        end
      end
    end
  end
  if not physical and not service and not D.manualAffordable(price, O) then
    local budget = BA.cash() * (1 - (O.desertKeep or 10) / 100)
    local canBuy = false
    for id in pairs(missing) do
      if BA.buyable(id) and BA.price(id) <= budget then canBuy = true break end
    end
    if not canBuy then
      D.manualReason = "Bay " .. bay.bay .. " needs " .. BA.cashText(price) .. " in missing parts after Keep back"
      return nil
    end
  end
  if os.clock() < (D.wait.manual or 0) then return nil end
  return { score = (physical or service) and 74 or 30, name = "Install " .. kind .. " in desert bay " .. bay.bay, run = function()
    BA.noJudge = true -- street-only scheduler signature cannot measure desert progress
    D.manual_[bay.bay] = D.manual_[bay.bay] or os.clock()
    D.manualWork_[bay.bay] = { kind = kind, recipe = recipe }
    D.wait.manual = os.clock() + 0.3
    if not physical and D.manualOpenDelivery(W, bay, recipe) then return end
    if physical then
      local progressedAny = false
      for _ = 1, 6 do
        local fresh = BA.scan(W.lot)
        local progressed, reason = D.manualStep(fresh, bay, recipe, true)
        if progressed == false then return end
        if not progressed then
          D.manualReason = "Bay " .. bay.bay .. ": " .. tostring(reason or "waiting for parts")
          break
        end
        progressedAny = true
        D.manualReason = "Bay " .. bay.bay .. ": building by hand"
        task.wait(0.15)
        if not D.manualPhysicalReady(BA.scan(W.lot), bay, recipe) then break end
      end
      if progressedAny then return end -- refresh stock before orders
    end
    if service then
      local worked = D.manualStep(BA.scan(W.lot), bay, recipe)
      if worked or not D.manualWork_[bay.bay] then return end
    end
    local pending = D.manualPending_[bay.bay] or {}
    D.manualPending_[bay.bay] = pending
    for id, record in pairs(pending) do
      if record then
        local nowMissing = (record.bulk and orderMissing[id] or missing[id]) or 0
        local arrived = math.max(0, record.missing - nowMissing)
        record.remaining = math.max(0, (record.remaining or record.missing) - arrived)
        record.missing = nowMissing
        if arrived > 0 then record.at = os.clock() end
        if nowMissing == 0 or record.remaining == 0 then pending[id] = nil
        elseif os.clock() - record.at >= 180 then
          pending[id] = nil
          if missing[id] then return manualFail(bay, "waiting for " .. id .. " on the desert lot; if delivered elsewhere, print Economy.Orders and both lots' Objects") end
        end
      end
    end
    if D.manualOpenDelivery(BA.scan(W.lot), bay, recipe) then return end
    local ids = {}
    for id in pairs(orderMissing) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b)
      if a == recipe.rack then return b ~= recipe.rack end
      if b == recipe.rack then return false end
      if a == recipe.nodeItem then return b ~= recipe.nodeItem end
      if b == recipe.nodeItem then return false end
      return a < b
    end)
    local budget = BA.cash() * (1 - (O.desertKeep or 10) / 100)
    local coming = BA.coming()
    D.manualShopWait_ = D.manualShopWait_ or {}
    for _, id in ipairs(ids) do
      if not pending[id] and os.clock() >= (D.manualShopWait_[id] or 0) then
        local amount = math.min(math.max(0, orderMissing[id] - (coming[id] or 0)), math.floor(budget / math.max(1, BA.price(id))), BA.maxBuyQuantity())
        if amount > 0 and BA.buyable(id) and BA.orderRoom() > 0 then
          local ok, value, text, bought = BA.buy(id, amount)
          bought = ok and (tonumber(bought) or amount) or 0
          if bought <= 0 then
            D.manualShopWait_[id] = os.clock() + (value == "Stopped" and 30 or 8)
            BA.note("Manual shop: " .. id .. " deferred (" .. tostring(text or value) .. "); continuing other supplies.")
          else
            D.manualShopWait_[id] = nil
            budget -= bought * BA.price(id)
            pending[id] = { at = os.clock(), missing = orderMissing[id], remaining = bought, bulk = bulkBays > 1 }
            BA.note(string.format("Manual bulk: bought %d %s for up to %d bays (starting %s).", bought, id, bulkBays, bay.bay))
          end
        end
      end
    end
    if next(missing) ~= nil then
      -- A single bay may be assembled/wired as soon as its own supplies are
      -- available; never wait for every other bay's bulk orders to land.
      D.manualReason = next(pending) and ("Bay " .. bay.bay .. " waiting for deliveries (bulk); mounting available parts") or ("Bay " .. bay.bay .. " waiting for stock, shop unlock or cash")
      D.wait.manual = os.clock() + 1
      return
    end
    D.manualReason = nil
    -- assemble in one run: rescan between steps so each step sees the last one land
    local steps = 0
    while steps < 6 do
      local W2 = BA.scan(W.lot)
      if recipe.liquid and not BA.racks.loopLive(W2, bay) then
        local rack = BA.racks.rackIn(W2, bay.bay)
        if not rack or rack.bolted then
          D.manualReason = "Bay " .. bay.bay .. " waits for desert pod " .. tostring(bay.pod or "?") .. " liquid loop (Electrician)"
          D.wait.manual = os.clock() + 6
          return
        end
      end
      local ok, why = D.manualStep(W2, bay, recipe)
      if not ok then
        if why then manualFail(bay, why) end
        return
      end
      steps += 1
      task.wait(0.15)
      if not D.manualWork_[bay.bay] then break end
    end
  end }
end

-- ---------------------------------------------------------------- the jobs
local function want()
  local O = D.O
  -- (the desert is this player's own: not while helping a mate)
  if not O or BA.help then return nil end
  local phases = D.phases()
  -- 1) the land, the moment it can be had with "Keep back" to spare
  if O.land and not D.owned() and due("land", 10) then
    local build = BA.bal("Build")
    local land = build and build.Land or {}
    local price = tonumber(land.Price) or math.huge
    local tierOk = BA.tierIndex(BA.tier()) >= BA.tierIndex(land.NeedsPremises or "BigWarehouse")
    if tierOk and BA.gen() >= (tonumber(land.NeedsGen) or 7) and BA.cash() * (1 - (O.desertKeep or 10) / 100) >= price then
      return { score = 34, name = "Buy the desert land", run = function()
        local ok, value, text = BA.call("BuildIntent", "BuyLand")
        if ok then
          D.land += 1
          BA.spent = (BA.spent or 0) + price
          BA.note("Bought the desert land for " .. BA.cashText(price) .. ".")
          BA.toast("The desert", "The land is yours. The architect is next.", "map", "ok")
        else
          D.refusal = tostring(text or value)
          D.wait.land = os.clock() + 60
        end
      end }
    end
  end
  -- 2) the architect, hired at the drawing table
  if O.land and D.owned() and not D.plansHired() and not D.plansDone() and due("architect", 10) then
    local architect = BA.bal("Architect")
    local fee = tonumber(architect and architect.Fee) or math.huge
    local spot = D.table()
    if spot and BA.cash() * (1 - (O.desertKeep or 10) / 100) >= fee then
      return { score = 34, name = "Hire the architect", run = function()
        local ok, value, text = BA.reach(BA.pivotOf(spot), "ArchitectIntent", "Hire")
        if ok then
          D.hired += 1
          BA.note("Architect hired: the blueprints take about 12 minutes.")
        else
          D.refusal = tostring(text or value)
          D.wait.architect = os.clock() + 60
        end
      end }
    end
  end
  -- (a design choice waiting: said once, the owner picks it at the drawing table)
  local decision = B.LP:GetAttribute("PlansDecision")
  if type(decision) == "string" and decision ~= "" and D.toldDecision ~= decision then
    D.toldDecision = decision
    BA.note("The architect needs a design choice at the drawing table: " .. decision .. ".")
    BA.toast("The architect", "He needs your choice at the drawing table.", "pencil", "accent")
  end
  -- 3) the next phase, with the biggest crew the cash pays for
  if O.build and D.owned() and D.plansDone() and D.phase() < #phases and due("phase", 8) then
    local index = D.phase() + 1
    local phase = phases[index]
    local core = BA.core("Build")
    local running = false
    if core then
      local ok, why = BA.ask(core.CanStart, D.build(), nil, BA.cash(), D.site(), true)
      running = ok ~= true and why == "Running"
    end
    local crew = not running and D.crewFor(index, O)
    if crew and phase then
      return { score = 33, name = "Start " .. tostring(phase.Name or ("phase " .. index)), run = function()
        if tonumber(D.build().Crew) ~= crew then BA.call("BuildIntent", nil, "Crew", crew) end
        local ok, value, text = BA.call("BuildIntent", nil, "Start", crew)
        if ok then
          D.started += 1
          BA.spent = (BA.spent or 0) + (tonumber(phase.Materials) or 0)
          local minutes = D.minutes(index, crew)
          BA.note(string.format("%s started with a crew of %d%s.", tostring(phase.Name), crew, minutes and string.format(", about %d min", math.ceil(minutes)) or ""))
          BA.toast("The desert", string.format("%s: the crew is on it.", tostring(phase.Name)), "hammer", "ok")
        else
          D.refusal = tostring(text or value)
          D.wait.phase = os.clock() + (value == "Running" and 30 or 60)
        end
      end }
    end
  end
  -- 4) manual bays and technicians share the hall but never the same bay.
  local W
  if O.manualInstall then
    local lot = D.lot()
    W = lot and BA.scan(lot) or nil
  end
  local manual = D.manualJob(W)
  if manual then return manual end
  -- Manual build fork: no StaffIntent Order jobs.
  return nil
end
D.ordered_ = {}

local function start(hub)
  local defaults = { land = false, build = false, technicians = false, manualInstall = false, manualShare = 100, desertKeep = 10, crewMax = 32 }
  local map = {}
  for id, default in pairs(defaults) do
    Config.define("buildai." .. id, default)
    map[id] = "buildai." .. id
  end
  D.O = Config.mirror(map)
  for _, id in ipairs({ "land", "build", "manualInstall" }) do BA.full(id) end
  Config.set("buildai.technicians", false)
  Config.define("buildai.manualPriorityV1", false)
  if Config.get("buildai.manualPriorityV1") ~= true then
    Config.set("buildai.manualShare", 100)
    Config.set("buildai.manualPriorityV1", true)
  end
  -- (2026-12-16: came after Full auto; a farm already on Full auto gets them on once)
  -- ("Auto buy" is the shop part's, which starts after this one: defined here first, or its saved value reads as nil)
  Config.define("buildai.buy", false)
  Config.define("buildai.desertV2", false)
  if Config.get("buildai.desertV2") ~= true then
    if Config.get("buildai.buy") == true then
      for _, id in ipairs({ "land", "build", "manualInstall" }) do Config.set("buildai." .. id, true) end
    end
    Config.set("buildai.desertV2", true)
  end
end

local function cards(page)
  local desert = page:section({ title = "The desert", icon = "map", desc = "The land, the blueprints, the hall, its racks." })
  desert:toggle({ id = "buildai.land", label = "Land and architect", desc = "Buys the land, hires the architect.", default = false })
  desert:toggle({ id = "buildai.build", label = "Build the hall", desc = "Starts each phase with the biggest crew it pays for.", default = false })
  -- Technician orders are intentionally disabled in this manual-build fork.
  desert:toggle({ id = "buildai.manualInstall", label = "Install servers by hand", desc = "Bolts racks, builds and installs nodes as parts arrive; no technician orders.", default = false })
  desert:slider({ id = "buildai.manualShare", label = "Bays done by hand (%)", min = 0, max = 100, step = 1, default = 100, suffix = "%" })
  desert:slider({ id = "buildai.crewMax", label = "Largest crew", min = 4, max = 32, step = 4, default = 32 })
  desert:slider({ id = "buildai.desertKeep", label = "Keep back", desc = "Cash the desert never spends.", min = 0, max = 50, step = 1, default = 10, suffix = "%" })
  local line = desert:note({ icon = "map", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    local parts = {}
    if not D.owned() then
      local build = BA.bal("Build")
      local land = build and build.Land or {}
      parts[#parts + 1] = string.format("Land %s, needs Gen %d and the big warehouse", BA.cashText(tonumber(land.Price) or 0), tonumber(land.NeedsGen) or 7)
    elseif not D.plansDone() then
      parts[#parts + 1] = D.plansHired() and "The architect is drawing" or "The architect is next"
    elseif not D.hallBuilt() then
      local phase = D.phases()[D.phase() + 1]
      parts[#parts + 1] = string.format("Phase %d of %d: %s", D.phase() + 1, #D.phases(), tostring(phase and phase.Name or "?"))
    else
      parts[#parts + 1] = "The hall stands  ·  manual installation only"
    end
    if D.manualReason and D.O and D.O.manualInstall then parts[#parts + 1] = D.manualReason end
    if D.fiberNote then parts[#parts + 1] = D.fiberNote end
    if D.refusal then parts[#parts + 1] = "last: " .. D.refusal end
    line.set(table.concat(parts, "  ·  "))
  end, 2, "buildai.desertLine")
end

BA.parts[#BA.parts + 1] = { id = "desert", start = start, want = want, extra = cards }
end

-- ################ lines 55966-56370 ################
do -- buildai_extra.lua
-- ============================================================================
--  Build an AI   the rewards and the moves: codes, the daily crate, bigger premises, the electrician
--
--  Read from the game (Balancing.Core.Codes, Moving, Contractor, Shop; Client.Screen.Apps.Store.Listing,
--  Services; UI.RobuxShop.ShopBuy), version 397:
--   * Codes (Codes.Definitions): 20KCCU (a graphics card crate), GARAGE (10 min income boost), OVERCLOCK (10 min
--     training boost). RedeemCodeRF(code); a code already used is in the save's RedeemedCodes.
--   * The free daily crate: CrateIntent("Daily", "Daily") once Shop.DailyAt has passed.
--   * Premises (Moving.Prices): the loft 25,000, the small warehouse 750,000, the big warehouse 250,000,000.
--     PremisesIntent("Buy", tier). Refused in a run's final stretch ("RunEnding") and while in debt. Moving day
--     carries every machine over built and unplugs every lead: the run part plugs them back in.
--   * The electrician (Contractor.Jobs, ContractorIntent("Order", job)): the garage's extra outlet (300), a third
--     circuit (2,500), a heavy circuit (6,000); the warehouses' rack drops, pods, chillers. One job at a time,
--     each needs the ones it names first; done jobs are in the save's Premises.Upgrades.
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local X = { codes = 0, crates = 0, moves = 0, hired = 0, contractsSigned = 0, contractsDone = 0, wait = {} }
BA.extra = X

local function due(key, seconds)
  local now = os.clock()
  if now < (X.wait[key] or 0) then return false end
  X.wait[key] = now + seconds
  BA.dueHit = { wait = X.wait, key = key }
  return true
end

-- ---------------------------------------------------------------- codes
function X.codesLeft()
  local codes = BA.bal("Codes")
  local data = BA.data()
  local used = data and type(data.RedeemedCodes) == "table" and data.RedeemedCodes or {}
  local usedSet = {}
  for key, value in pairs(used) do
    if type(key) == "string" then usedSet[string.upper(key)] = true end
    if type(value) == "string" then usedSet[string.upper(value)] = true end
  end
  local out = {}
  for code, row in pairs(codes and type(codes.Definitions) == "table" and codes.Definitions or {}) do
    if type(row) == "table" and row.Enabled ~= false and not usedSet[string.upper(code)] and not X.tried[code] then out[#out + 1] = code end
  end
  table.sort(out)
  return out
end
X.tried = {}

function X.dailyCooldown()
  local shop = BA.bal("RobuxShop")
  for _, list in pairs(shop or {}) do
    if type(list) == "table" then
      for _, crate in ipairs(list) do
        if type(crate) == "table" and crate.Id == "Daily" and tonumber(crate.Cooldown) then return tonumber(crate.Cooldown) end
      end
    end
  end
  return 72000
end

-- ---------------------------------------------------------------- premises
function X.nextTier()
  local order = BA.tiers()
  local index = BA.tierIndex(BA.tier())
  return order[index + 1]
end
function X.movePrice(tier)
  local moving = BA.bal("Moving")
  return tier and moving and type(moving.Prices) == "table" and tonumber(moving.Prices[tier]) or math.huge
end
-- Moves when the cash is there with some to spare, and the room is what holds the farm back (heat, watts, outlets)
-- or nothing better is left to buy; never in a run's final stretch.
function X.shouldMove(O)
  local tier = X.nextTier()
  if not tier then return false end
  -- (the big warehouse only when "Move into the big warehouse too" is on: Full auto turns it on)
  if tier == "BigWarehouse" and not O.moveWarehouse then return false end
  local price = X.movePrice(tier)
  if BA.cash() < price * (1 + (O.moveMargin or 0.1)) then return false end
  local phase = BA.subject():GetAttribute("TrainPhase")
  if phase == "Stretch" or phase == "Test" then return false end
  if O.moveAsap then return true end
  local rigs = BA.rigs
  local limits = rigs and rigs.limits or {}
  local held = (limits.heat or 0) + (limits.power or 0) + (limits.outlets or 0) + (limits.network or 0)
  local best = rigs and rigs.best
  return held > 0 or best == nil
end

-- ---------------------------------------------------------------- the electrician
function X.jobs()
  local contractor = BA.bal("Contractor")
  local data = BA.data()
  local done = {}
  local upgrades = data and type(data.Premises) == "table" and data.Premises.Upgrades or {}
  for key, value in pairs(type(upgrades) == "table" and upgrades or {}) do
    if type(key) == "string" then done[key] = true end
    if type(value) == "string" then done[value] = true end
  end
  -- (the desert hall's own jobs are done to its premises: Sites.Desert.Premises.Upgrades)
  local desert = data and type(data.Sites) == "table" and type(data.Sites.Desert) == "table" and data.Sites.Desert.Premises
  for key, value in pairs(type(desert) == "table" and type(desert.Upgrades) == "table" and desert.Upgrades or {}) do
    if type(key) == "string" then done[key] = true end
    if type(value) == "string" then done[value] = true end
  end
  local out = {}
  local tier = BA.tier()
  local hall = BA.topPremises() == "DesertHall"
  local order = contractor and type(contractor.Order) == "table" and contractor.Order or {}
  local jobs = contractor and type(contractor.Jobs) == "table" and contractor.Jobs or {}
  for _, id in ipairs(order) do
    local job = jobs[id]
    if type(job) == "table" and (job.Premises == tier or (hall and job.Premises == "DesertHall")) and not done[id] then
      local ready = true
      for _, needed in ipairs(type(job.Requires) == "table" and job.Requires or {}) do
        if not done[needed] then ready = false end
      end
      out[#out + 1] = { id = id, job = job, ready = ready, price = tonumber(job.Price) or math.huge }
    end
  end
  return out, done
end
-- The jobs that answer what holds the farm back, in the order they help (Balancing.Core.Contractor.Jobs, version 676):
-- a liquid rack with no pod loop live wants the loop; full bays want the next pod's wiring (or the small warehouse's
-- 144 kW service and row B's drops); heat wants the roof chillers; watts want the bigger service or circuits.
X.ANSWERS = {
  loop = { "Loop1", "Loop2", "Loop3", "DesertLoop1", "DesertLoop2", "DesertLoop3", "DesertLoop4", "DesertLoop5", "DesertLoop6" },
  bays = { "Main144", "DropB1", "DropB2", "DropB3", "DropB4", "Pod2", "Pod3", "DesertPod1", "DesertPod2", "DesertPod3", "DesertPod4", "DesertPod5", "DesertPod6" },
  heat = { "Chiller1", "Chiller2", "Chiller3", "Chiller4", "DesertChiller5", "DesertChiller6", "DesertChiller7", "DesertChiller8" },
  power = { "Outlet5", "Circuit3", "Circuit4", "Main144", "Service4" },
  outlets = { "Outlet5", "Circuit3", "Circuit4" },
  network = { "Outlet5" },
}
-- The next job worth ordering: the first ready one that answers what holds the rigs back, when the cash covers it with
-- "Electrician share" to spare; with "Hire for every job", the cheapest ready one when nothing is held back.
function X.nextJob(O)
  local rigs = BA.rigs
  local limits = rigs and rigs.limits or {}
  local jobs, done = X.jobs()
  local available = {}
  for _, entry in ipairs(jobs) do
    available[entry.id] = entry
  end
  X.savingFor, X.jobBlocked = nil, nil
  -- (a job whose Requires are not done yet resolves to the first ready prerequisite:
  -- the chain is bought in order, never skipped)
  local function readyFor(id, seen)
    local entry = available[id]
    if not entry then return nil end
    if entry.ready then return entry end
    seen = seen or {}
    if seen[id] then return nil end
    seen[id] = true
    for _, needed in ipairs(type(entry.job.Requires) == "table" and entry.job.Requires or {}) do
      local prerequisite = readyFor(needed, seen)
      if prerequisite then return prerequisite end
    end
    return nil
  end
  local share = O.jobShare or 0.5
  local function affordable(entry)
    return entry.price <= BA.cash() and entry.price <= BA.cash() * (1 - share) + entry.price * share
  end
  local function loopByName(wantPod, premises)
    local best, bestPod
    for _, entry in pairs(available) do
      local nm = string.lower(tostring(entry.job.Name or ""))
      if nm:find("liquid loop", 1, true) and (not premises or entry.job.Premises == premises) then
        local n = tonumber(nm:match("pod (%d+)")) or math.huge
        local prerequisite = readyFor(entry.id)
        if prerequisite and (not wantPod or n == wantPod) and (not bestPod or n < bestPod) then best, bestPod = prerequisite, n end
      end
    end
    return best
  end
  -- The first roof chiller gates Big Warehouse heat: when heat is what holds the rigs
  -- back it comes before liquid-loop spending; if Services has no usable chiller
  -- job, say so in the status line instead of idling silently.
  if not BA.manualDesertActive() and BA.tier() == "BigWarehouse" and not (done and done.Chiller1)
    and ((limits.heat or 0) > 0 or (rigs and rigs.heatBlocked)) then
    local firstChiller = readyFor("Chiller1")
    if firstChiller then
      if affordable(firstChiller) then return firstChiller end
      X.savingFor = firstChiller
      return nil
    end
    X.jobBlocked = "Chiller1 is unavailable in Services; check Contractor.Jobs, Requires and Premises.Upgrades."
  end
  -- A street or desert liquid rack needs its own pod's loop and prerequisite wiring.
  local racks, W = BA.racks, BA.W
  local pod, desertBlocked
  local desert = false
  if BA.manualDesertActive() and BA.desert then
    pod, desertBlocked = BA.desert.loopPod()
    desert = pod ~= nil
  else
    pod = racks and W and racks.loopPod(W)
    if not pod and BA.desert then
      pod, desertBlocked = BA.desert.loopPod()
      desert = pod ~= nil
    end
  end
  if pod then
    local ids = desert and { "DesertLoop" .. pod, "DesertPod" .. pod }
      or { "Loop" .. pod, "DesertLoop" .. pod, "Pod" .. pod, "DesertPod" .. pod }
    for _, id in ipairs(ids) do
      local entry = readyFor(id)
      if entry then
        if affordable(entry) then return entry end
        X.savingFor = entry
        return nil
      end
    end
    local byName = loopByName(pod, desert and "DesertHall" or nil)
    if byName then
      if affordable(byName) then return byName end
      X.savingFor = byName
      return nil
    end
    X.jobBlocked = string.format("%s pod %s has no available liquid-loop job; check Services, premises and prerequisites.",
      desert and "Desert" or "Street", tostring(pod))
  elseif desertBlocked then
    X.jobBlocked = desertBlocked
  end
  for _, why in ipairs({ "loop", "bays", "heat", "power", "outlets", "network" }) do
    if (limits[why] or 0) > 0 or (why == "heat" and rigs and rigs.heatBlocked) then
      for _, id in ipairs(X.ANSWERS[why]) do
        local entry = readyFor(id)
        if entry then
          if affordable(entry) then return entry end
          -- (the answer is known and not affordable yet: saved for, nothing cheaper is bought in its place)
          X.savingFor = entry
          return nil
        end
      end
      if why == "loop" then
        local byName = loopByName(nil)
        if byName then
          if affordable(byName) then return byName end
          X.savingFor = byName
          return nil
        end
      end
    end
  end
  if not O.jobsAlways then return nil end
  -- ("Hire for every job" takes a tenth of the cash at most, so never what the next machines are bought with: 2026-12-19
  -- two chillers nobody needed cost ten liquid nodes. All of it only when nothing more can be bought here)
  local waiting = not (rigs and rigs.hold)
  local best
  for id in pairs(available) do
    local entry = readyFor(id)
    if entry and affordable(entry) and (not waiting or entry.price <= BA.cash() * 0.1) and (not best or entry.price < best.price) then best = entry end
  end
  return best
end

-- ---------------------------------------------------------------- the jobs
-- ---------------------------------------------------------------- contracts (Balancing.Core.Deals, Shared.Core.Deals)
-- A contract uses a share of the compute for a while and pays it 1.1 to 1.5 times the model's pay, in full when done:
-- its TF come first from compute past the cap that nobody pays for, then from a run's extra. Two slots free (a third is a
-- pass, never bought). Per slot an hour: Standard 15 % x 1.25, Quick 10 % x 1.5, Long 8 % x 1.1: Standard first.
-- DealIntent("Sign", offer.N), ("Collect", id); a picky client wants a benchmark score ("Score": tried again later).
X.LENGTHS = { "Standard", "Quick", "Long" }
X.dealRefused = {}
function X.deals()
  local data = BA.data()
  local deals = data and type(data.Deals) == "table" and data.Deals or {}
  local active = {}
  for _, deal in pairs(type(deals.Active) == "table" and deals.Active or {}) do
    if type(deal) == "table" then active[#active + 1] = deal end
  end
  return deals, active
end
function X.dealDone(deal)
  local work = tonumber(deal.Work)
  return work ~= nil and work <= (tonumber(deal.Done) or 0)
end
local function contractJob(O)
  local balance = BA.bal("Deals")
  if BA.gen() < (tonumber(balance and balance.UnlockGen) or 2) then return nil end
  -- (contracts are a server experiment, Balancing.Core.Experiments.Contracts: an account outside it has DealsOn false
  -- and every Sign answers BadRequest, measured on the alt 2026-12-16. The game's own mail app hides them the same way.)
  if B.LP:GetAttribute("DealsOn") ~= true then return nil end
  local deals, active = X.deals()
  for _, deal in ipairs(active) do
    if deal.Id ~= nil and X.dealDone(deal) then
      return { score = 36, name = "Collect a contract", run = function()
        local ok, value, text = BA.call("DealIntent", "Collect", deal.Id)
        if ok then
          X.contractsDone += 1
          BA.note("Contract done and collected" .. (type(value) == "number" and (": " .. BA.cashText(value)) or "") .. ".")
        else
          X.dealRefusal = tostring(text or value)
          X.wait.deals = os.clock() + 20
        end
      end }
    end
  end
  local slots = tonumber(balance and balance.Slots and balance.Slots.Free) or 2
  if #active >= slots then return nil end
  local offers = type(deals.Offers) == "table" and deals.Offers or {}
  local now = workspace:GetServerTimeNow()
  for _, length in ipairs(X.LENGTHS) do
    local offer = offers[length]
    local key = type(offer) == "table" and (tostring(offer.N) .. "/" .. tostring(offer.Client)) or nil
    if key and offer.N ~= nil and (tonumber(offer.At) or 0) <= now and not (X.dealRefused[key] and os.clock() - X.dealRefused[key] < 300) then
      return { score = 36, name = "Sign a " .. length .. " contract", run = function()
        local ok, value, text = BA.call("DealIntent", "Sign", offer.N)
        if ok then
          X.contractsSigned += 1
          BA.note(string.format("Signed a %s contract for %s.", string.lower(length), tostring(offer.Client)))
        else
          X.dealRefused[key] = os.clock()
          X.dealRefusal = tostring(text or value)
        end
      end }
    end
  end
  return nil
end

local function want()
  local O = X.O
  if not O then return nil end
  local manualDesert = BA.manualDesertActive()
  if not manualDesert then
  -- (contracts are this player's own: not while helping a mate)
  if O.contracts and not BA.help and due("deals", 4) then
    local job = contractJob(O)
    if job then return job end
  end
  if O.codes and due("codes", 30) then
    local left = X.codesLeft()
    if #left > 0 then
      return { score = 22, name = "Redeem codes", run = function()
        for _, code in ipairs(left) do
          X.tried[code] = true
          local ok, value, text = BA.call("RedeemCodeRF", code)
          if ok then
            X.codes += 1
            BA.note("Redeemed code " .. code .. ".")
          else
            BA.note(string.format("Code %s: %s", code, tostring(text or value)))
          end
        end
      end }
    end
  end
  if O.crate and due("crate", 20) then
    local data = BA.data()
    local at = data and type(data.Shop) == "table" and tonumber(data.Shop.DailyAt) or 0
    local now = workspace:GetServerTimeNow()
    -- (DailyAt is the last claim; the crate comes back RobuxShop's Cooldown later: 72,000 s)
    if at <= 0 or at + X.dailyCooldown() <= now then
      return { score = 22, name = "Claim the daily crate", run = function()
        local ok, value, text = BA.call("CrateIntent", "Daily", "Daily")
        if ok then
          X.crates += 1
          BA.note("Opened the free daily crate.")
          BA.toast("Daily crate", "Claimed.", "gem", "ok")
        else
          X.wait.crate = os.clock() + 300
          X.crateRefusal = tostring(text or value)
        end
      end }
    end
  end
  if O.move and BA.may("Move") and due("move", 5) and X.shouldMove(O) then
    local tier = X.nextTier()
    return { score = 35, name = "Move to the " .. BA.tierName(tier), run = function()
      local ok, value, text = BA.call("PremisesIntent", "Buy", tier)
      if ok then
        BA.spent = (BA.spent or 0) + X.movePrice(tier)
        X.moves += 1
        BA.note(string.format("Bought the %s for %s: moving day.", BA.tierName(tier), BA.cashText(X.movePrice(tier))))
        BA.toast("Moved up", "Welcome to the " .. BA.tierName(tier), "house", "ok")
      else
        X.moveRefusal = tostring(text or value)
        X.wait.move = os.clock() + 30
      end
    end }
  end
  end -- skip street extras while manual desert construction is active
  local requiredPod = manualDesert and BA.desert.loopPod()
  if (O.electrician or requiredPod) and (not manualDesert or requiredPod) and BA.may("Electrician") and due("job", 8) then
    local job = X.nextJob(O)
    if job then
      return { score = 33, name = "Hire the electrician: " .. tostring(job.job.Name or job.id), run = function()
        local ok, value, text = BA.call("ContractorIntent", "Order", job.id)
        if ok then
          BA.spent = (BA.spent or 0) + job.price
          X.hired += 1
          -- (one job at a time: the next one is worked out once this one stands and the room has been looked at again)
          X.wait.job = os.clock() + (tonumber(job.job.Seconds) or 60) + 6
          BA.note(string.format("Electrician hired: %s (%s).", tostring(job.job.Name or job.id), BA.cashText(job.price)))
        else
          X.jobRefusal = tostring(text or value)
          X.wait.job = os.clock() + (value == "Occupied" and 20 or 30)
        end
      end }
    end
  end
  return nil
end

local function start(hub)
  local defaults = { codes = false, crate = false, move = false, moveAsap = false, moveMargin = 0.1, electrician = false, jobsAlways = false, jobShare = 0.5,
    moveWarehouse = false, contracts = false }
  local map = {}
  for id, default in pairs(defaults) do
    Config.define("buildai." .. id, default)
    map[id] = "buildai." .. id
  end
  X.O = Config.mirror(map)
  -- ("Move into the big warehouse too" is in Full auto since 2026-12-18: without it a farm saving at the cap in the small
  -- warehouse saved for a move it was never allowed to make, and bought nothing)
  for _, id in ipairs({ "codes", "crate", "move", "moveWarehouse", "electrician", "contracts" }) do BA.full(id) end
  -- (2026-12-16: contracts came after Full auto; a farm already on Full auto gets them on once)
  -- ("Auto buy" is the shop part's, which starts after this one: defined here first, or its saved value reads as nil)
  Config.define("buildai.buy", false)
  Config.define("buildai.contractsV2", false)
  if Config.get("buildai.contractsV2") ~= true then
    if Config.get("buildai.buy") == true then Config.set("buildai.contracts", true) end
    Config.set("buildai.contractsV2", true)
  end
  -- (a farm already on Full auto gets the big-warehouse move once)
  Config.define("buildai.warehouseV1", false)
  if Config.get("buildai.warehouseV1") ~= true then
    if Config.get("buildai.buy") == true and Config.get("buildai.move") == true then Config.set("buildai.moveWarehouse", true) end
    Config.set("buildai.warehouseV1", true)
  end
end

local function cards(page)
  local work = page:section({ title = "Contracts", icon = "hand-coins", desc = "Paid 1.1 to 1.5x for spare compute." })
  work:toggle({ id = "buildai.contracts", label = "Take contracts", desc = "Signs the best offer, collects when done.", default = false })
  local deals = work:note({ icon = "info", text = "" })
  Motion.every(function()
    if not (deals.frame.Parent and Window.anyOpen()) then return end
    local _, active = X.deals()
    if B.LP:GetAttribute("DealsOn") ~= true then
      deals.set("Contracts are not open on this account (a game experiment).")
      return
    end
    local parts = { string.format("Working %d", #active), string.format("signed %d", X.contractsSigned), string.format("collected %d", X.contractsDone) }
    if X.dealRefusal then parts[#parts + 1] = "last: " .. X.dealRefusal end
    deals.set(table.concat(parts, "  ·  "))
  end, 2, "buildai.dealLine")
  local free = page:section({ title = "Free stuff", icon = "gem", desc = "What the game gives away." })
  free:toggle({ id = "buildai.codes", label = "Redeem codes", desc = "Every code the game knows, once.", default = false })
  free:toggle({ id = "buildai.crate", label = "Daily crate", desc = "The free one, when it is ready.", default = false })
  local line = free:note({ icon = "info", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    local left = X.codesLeft()
    line.set(string.format("Codes left %d  ·  crates %d", #left, X.crates) .. (X.crateRefusal and ("  ·  crate: " .. X.crateRefusal) or ""))
  end, 2, "buildai.freeLine")
  local grow = page:section({ title = "Growing", icon = "house", desc = "Bigger rooms, more power." })
  grow:toggle({ id = "buildai.move", label = "Move up", desc = "Buys the next place when the room holds the farm back.", default = false })
  grow:toggle({ id = "buildai.moveAsap", label = "Move as soon as it can pay", default = false })
  grow:toggle({ id = "buildai.moveWarehouse", label = "Move into the big warehouse too", desc = "Its liquid racks and coolant are built too.", default = false })
  grow:slider({ id = "buildai.moveMargin", label = "Spare after moving", desc = "Cash left over, a share of the price.", min = 0, max = 1, step = 0.05, default = 0.1 })
  grow:toggle({ id = "buildai.electrician", label = "Hire the electrician", desc = "More outlets and circuits when they are short.", default = false })
  grow:toggle({ id = "buildai.jobsAlways", label = "Hire for every job", desc = "Not only when short.", default = false })
  local moving = grow:note({ icon = "house", text = "" })
  Motion.every(function()
    if not (moving.frame.Parent and Window.anyOpen()) then return end
    local tier = X.nextTier()
    local parts = { "Now: " .. BA.tierName(BA.tier()) }
    if tier then parts[#parts + 1] = string.format("next: %s %s", BA.tierName(tier), BA.cashText(X.movePrice(tier))) end
    local jobs = X.jobs()
    if jobs[1] then parts[#parts + 1] = string.format("electrician: %s %s", tostring(jobs[1].job.Name or jobs[1].id), BA.cashText(jobs[1].price)) end
    if X.O and X.O.electrician and X.savingFor then parts[#parts + 1] = string.format("electrician: saving for %s %s", tostring(X.savingFor.job.Name or X.savingFor.id), BA.cashText(X.savingFor.price)) end
    if X.O and X.O.electrician and X.jobBlocked then parts[#parts + 1] = X.jobBlocked end
    if X.O and X.O.electrician and X.jobRefusal then parts[#parts + 1] = "electrician job: " .. X.jobRefusal end
    if X.moveRefusal then parts[#parts + 1] = "move: " .. X.moveRefusal end
    moving.set(table.concat(parts, "  ·  "))
  end, 2, "buildai.moveLine")
end

BA.parts[#BA.parts + 1] = { id = "extra", start = start, want = want, extra = cards }
end

-- ################ lines 56371-56982 ################
do -- buildai_layout.lua
-- ============================================================================
--  Build an AI   the layout: every machine in a neat row, backs to the wall, evenly spaced, all facing the room;
--  nothing set down where it blocks a door, a pad, a rack aisle, the panel or the desks; nothing left in the hands
--
--  Read from the game (Shared.Core.Handling: Settle, Clear, CheckRest; Balancing.Core.Handling: Reach 8,
--  ServerMargin 3), version 397, and measured on the alt (2026-12-10):
--   * Every premises (garage, loft, small and big warehouse) has a Building model with an Origin part (its frame)
--     and a Shell (walls, floors). The rows are worked out from those alone, the same way in every building.
--   * A thing is set down on an exact frame with PutDown(uid, CFrame): Handling.Settle(frame, size, ignore) is the
--     server's own "level and clear" test, CheckRest(rootPos, frame, size, ignore) its reach test (11 studs flat).
--   * A tower is 3 x 3.2 x 1.6 (its width on its X), an open frame 3.2 x 2.6 x 2.2: a slot is 3.4 wide, rows 3.9
--     apart, the back 0.15 off the wall.
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local L = { moved = 0, rescued = 0, wait = {}, cache = nil, building = 0 }
BA.layout = L

L.WIDTH, L.HEIGHT, L.DEPTH, L.PITCH, L.GAP = 3.4, 3.6, 2.4, 3.9, 0.15
-- interactables kept clear of rows (studs from their bounds); doors and the delivery spots get more room
-- (the move-in spot is only used on moving day: not kept; deliveries land on the pad, so its own area stays clear)
L.KEEP = { Panel = 2.5, RecycleBin = 2.5, Router = 2, Monitor = 2.5, Desk = 2, Desks = 2, Kitchen = 1.5, Bench = 1.5, Thermometer = 1,
  DeliveryPad = 1.5, Spawn = 1.5, OwnerSpawn = 1.5, Pallets = 2, Shelves = 1, Pegboard = 1, Coffee = 2, RigShelves = 3 }
L.KEEP_DOOR = 3.5

local function due(key, seconds)
  local now = os.clock()
  if now < (L.wait[key] or 0) then return false end
  L.wait[key] = now + seconds
  BA.dueHit = { wait = L.wait, key = key }
  return true
end

-- ---------------------------------------------------------------- the building's frame
-- the building's own frame (yaw only), its ground floor's height, and its bounds in that frame
function L.frame(lot)
  local building = lot and lot:FindFirstChild("Building")
  local origin = building and building:FindFirstChild("Origin")
  if not (building and origin and origin:IsA("BasePart")) then return nil end
  local look = origin.CFrame.LookVector
  local flat = Vector3.new(look.X, 0, look.Z)
  if flat.Magnitude < 0.1 then flat = Vector3.new(0, 0, -1) end
  local frame = CFrame.lookAt(origin.Position, origin.Position + flat.Unit)
  local shell = building:FindFirstChild("Shell")
  local ok, cf, size = pcall(function()
    if shell then return shell:GetBoundingBox() end
    return building:GetBoundingBox()
  end)
  if not ok then return nil end
  local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
  for _, sx in ipairs({ -1, 1 }) do
    for _, sz in ipairs({ -1, 1 }) do
      local corner = frame:PointToObjectSpace(cf * Vector3.new(sx * size.X / 2, 0, sz * size.Z / 2))
      minX, maxX = math.min(minX, corner.X), math.max(maxX, corner.X)
      minZ, maxZ = math.min(minZ, corner.Z), math.max(maxZ, corner.Z)
    end
  end
  -- (the ground floor: under the spawn, else the origin's height)
  local floorY = origin.Position.Y
  local spawn = building:FindFirstChild("Spawn") or building:FindFirstChild("OwnerSpawn") or building:FindFirstChild("MoveIn")
  if spawn and spawn:IsA("BasePart") then
    local hit = workspace:Raycast(spawn.Position + Vector3.new(0, 2, 0), Vector3.new(0, -12, 0), L.params(lot))
    if hit then floorY = hit.Position.Y end
  end
  return { building = building, frame = frame, floorY = floorY, minX = minX, maxX = maxX, minZ = minZ, maxZ = maxZ }
end
-- the static world only: no machines, boxes, cables, devices or people
function L.ignore(lot)
  local list = {}
  for _, name in ipairs({ "Objects", "Cables" }) do
    local folder = lot and lot:FindFirstChild(name)
    if folder then list[#list + 1] = folder end
  end
  for _, player in ipairs(S.Players:GetPlayers()) do
    if player.Character then list[#list + 1] = player.Character end
  end
  return list
end
function L.params(lot)
  local params = RaycastParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  params.FilterDescendantsInstances = L.ignore(lot)
  params.RespectCanCollide = true
  params.IgnoreWater = true
  return params
end

-- ---------------------------------------------------------------- the rows
-- spots kept clear: each interactable's bounds, grown by its margin (flat), and doors
local function keepBoxes(building, lot)
  local out = {}
  local function add(instance, margin)
    local ok, cf, size = pcall(function()
      if instance:IsA("Model") then return instance:GetBoundingBox() end
      if instance:IsA("BasePart") then return instance.CFrame, instance.Size end
      error("skip")
    end)
    if ok then out[#out + 1] = { cf = cf, half = size / 2, margin = margin } end
  end
  for _, child in ipairs(building:GetChildren()) do
    local margin = L.KEEP[child.Name]
    if child:GetAttribute("Kind") == "Door" or string.find(child.Name, "Door") then margin = L.KEEP_DOOR end
    if margin then add(child, margin) end
  end
  local coffee = lot and lot:FindFirstChild("Coffee")
  if coffee then add(coffee, L.KEEP.Coffee) end
  return out
end
-- inside the building: its roof (or a ceiling of it) overhead; a forecourt or a driveway is not a room
local function indoors(F, at, params)
  local hit = workspace:Raycast(Vector3.new(at.X, F.floorY + 4, at.Z), Vector3.new(0, 60, 0), params)
  return hit ~= nil and hit.Instance:IsDescendantOf(F.building)
end
local function kept(boxes, at, half)
  for _, box in ipairs(boxes) do
    local rel = box.cf:PointToObjectSpace(at)
    if math.abs(rel.X) < box.half.X + box.margin + half and math.abs(rel.Z) < box.half.Z + box.margin + half and rel.Y > -box.half.Y - 4 and rel.Y < box.half.Y + 4 then
      return true
    end
  end
  return false
end
-- Every slot along every wall of the ground floor: { cf (the planning box, facing the room), wall (the point on the
-- wall behind it), back (unit, toward the wall), line, along }. Worked out once per building (a few thousand rays,
-- spread over frames).
function L.build(lot)
  local F = L.frame(lot)
  if not F then return {} end
  local handling = BA.core("Handling")
  local params = L.params(lot)
  local ignore = L.ignore(lot)
  local boxes = keepBoxes(F.building, lot)
  local frame = F.frame
  local dirs = { frame.RightVector, -frame.RightVector, frame.LookVector, -frame.LookVector }
  local reach = L.DEPTH / 2 + 0.7
  local lines = {}
  local count = 0
  for lx = math.floor(F.minX) + 1, math.ceil(F.maxX) - 1 do
    for lz = math.floor(F.minZ) + 1, math.ceil(F.maxZ) - 1 do
      count += 1
      if count % 300 == 0 then task.wait() end
      local p = frame * Vector3.new(lx, 0, lz)
      local floor = workspace:Raycast(Vector3.new(p.X, F.floorY + 3, p.Z), Vector3.new(0, -4.5, 0), params)
      if floor and math.abs(floor.Position.Y - F.floorY) < 0.5 and floor.Normal.Y > 0.95 then
        local base = Vector3.new(p.X, F.floorY + 1.2, p.Z)
        for index, d in ipairs(dirs) do
          local hit = workspace:Raycast(base, d * reach, params)
          if hit and hit.Normal:Dot(d) < -0.9 then
            -- (the wall must run the slot's whole width: rays at both ends meet the same plane)
            local side = Vector3.new(-d.Z, 0, d.X)
            local okSides = true
            for _, s in ipairs({ -1.5, 1.5 }) do
              local other = workspace:Raycast(base + side * s, d * (reach + 0.4), params)
              if not (other and other.Normal:Dot(d) < -0.9 and math.abs((other.Position - hit.Position):Dot(d)) < 0.25) then okSides = false end
            end
            if okSides then
              local wallLocal = frame:PointToObjectSpace(hit.Position)
              local perp = (index <= 2) and wallLocal.X or wallLocal.Z
              local along = (index <= 2) and lz or lx
              local key = index .. ":" .. tostring(math.floor(perp * 4 + 0.5) / 4)
              local line = lines[key]
              if not line then
                line = { index = index, d = d, perp = perp, points = {} }
                lines[key] = line
              end
              line.points[along] = hit.Position
            end
          end
        end
      end
    end
  end
  local slots = {}
  -- (the rig shelves' own spots first, where the building has them: the Loft's eight mats, RIG 1 to 8, on the rig
  -- wall's shelves beside the router and the rig wall's outlet, one per router port. A machine there needs only short
  -- leads; one in a floor row stood 16 studs off the router with long leads across the room. Measured 2026-12-18:
  -- Spot1-4 on the bottom shelf with 3.25 studs over them, Spot5-8 on the top shelf, all facing the room)
  local shelves = F.building:FindFirstChild("RigShelves")
  local spotFolder = shelves and shelves:FindFirstChild("Spots")
  for _, spot in ipairs(spotFolder and spotFolder:GetChildren() or {}) do
    if spot:IsA("Attachment") then
      local cf = spot.WorldCFrame
      local look = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
      look = look.Magnitude > 0.1 and look.Unit or frame.LookVector
      local at = cf.Position
      local centre = at + Vector3.new(0, L.HEIGHT / 2 + 0.05, 0)
      slots[#slots + 1] = { cf = CFrame.lookAt(centre, centre + look), wall = at, back = -look, line = "a:spot",
        along = tonumber(string.match(spot.Name, "%d+")) or #slots, centre = centre, spot = true, at = at, floorY = at.Y, name = spot.Name }
    end
  end
  local size = Vector3.new(L.WIDTH, L.HEIGHT, L.DEPTH)
  for key, line in pairs(lines) do
    local alongs = {}
    for along in pairs(line.points) do alongs[#alongs + 1] = along end
    table.sort(alongs)
    local last = -math.huge
    for _, along in ipairs(alongs) do
      if along >= last + L.PITCH then
        local wall = line.points[along]
        local d = line.d
        local centre = Vector3.new(wall.X, F.floorY, wall.Z) - d * (L.DEPTH / 2 + L.GAP) + Vector3.new(0, L.HEIGHT / 2 + 0.05, 0)
        local cf = CFrame.lookAt(centre, centre - d)
        local clear = handling and BA.ask(handling.Clear, cf, size * 0.98, ignore)
        -- (room in front to work, and the floor there)
        local front = cf * CFrame.new(0, 0, -(L.DEPTH / 2 + 1.3))
        local frontClear = handling and BA.ask(handling.Clear, front, Vector3.new(L.WIDTH, L.HEIGHT, 2.2), ignore)
        local frontFloor = workspace:Raycast(front.Position, Vector3.new(0, -(L.HEIGHT / 2 + 0.6), 0), params)
        local free = clear and frontClear and frontFloor and indoors(F, centre, params) and not kept(boxes, centre, L.WIDTH / 2)
          and not (BA.keepClear and BA.keepClear(centre, size))
        if free then
          slots[#slots + 1] = { cf = cf, wall = wall, back = d, line = key, along = along, centre = centre }
          last = along
        end
      end
    end
  end
  -- (free-standing rows on the building's own grid, all facing the same way, a walkway in front of each: for floor
  -- the walls do not reach, like behind a row of racks in the middle of a warehouse)
  local rowStep = L.DEPTH + 3.6
  local back = -frame.LookVector
  local wallCount = #slots
  local count2 = 0
  -- (the grid first, then the same grid shifted half a slot and half a row: a cluttered room still gets rows that
  -- line up; a slot never overlaps another)
  for _, phase in ipairs({ { 0, 0 }, { L.PITCH / 2, 0 }, { 0, rowStep / 2 }, { L.PITCH / 2, rowStep / 2 } }) do
  for lz = math.floor(F.minZ / rowStep) * rowStep + phase[2], F.maxZ, rowStep do
    for lx = math.floor(F.minX / L.PITCH) * L.PITCH + phase[1], F.maxX, L.PITCH do
      count2 += 1
      if count2 % 200 == 0 then task.wait() end
      local base = frame * Vector3.new(lx, 0, lz)
      local floor = workspace:Raycast(Vector3.new(base.X, F.floorY + 3, base.Z), Vector3.new(0, -4.5, 0), params)
      if floor and math.abs(floor.Position.Y - F.floorY) < 0.5 and floor.Normal.Y > 0.95 then
        local centre = Vector3.new(base.X, F.floorY + L.HEIGHT / 2 + 0.05, base.Z)
        local nearWall = false
        for index = 1, #slots do
          local other = slots[index].centre
          local apart = Vector3.new(other.X - centre.X, 0, other.Z - centre.Z).Magnitude
          if apart < (index <= wallCount and 4.5 or 3.85) then nearWall = true break end
        end
        if not nearWall then
          local cf = CFrame.lookAt(centre, centre - back)
          local clear = handling and BA.ask(handling.Clear, cf, size * 0.98, ignore)
          local front = cf * CFrame.new(0, 0, -(L.DEPTH / 2 + 1.3))
          local frontClear = handling and BA.ask(handling.Clear, front, Vector3.new(L.WIDTH, L.HEIGHT, 2.2), ignore)
          local frontFloor = workspace:Raycast(front.Position, Vector3.new(0, -(L.HEIGHT / 2 + 0.6), 0), params)
          if clear and frontClear and frontFloor and indoors(F, centre, params) and not kept(boxes, centre, L.WIDTH / 2)
            and not (BA.keepClear and BA.keepClear(centre, size)) then
            local wall = centre + back * (L.DEPTH / 2 + L.GAP)
            slots[#slots + 1] = { cf = cf, wall = Vector3.new(wall.X, F.floorY, wall.Z), back = back, line = "g:" .. tostring(lz), along = lx, centre = centre, free = true }
          end
        end
      end
    end
  end
  end
  -- (rows in a steady order: each wall's line, along it)
  table.sort(slots, function(a, b)
    if a.line ~= b.line then return a.line < b.line end
    return a.along < b.along
  end)
  for index, slot in ipairs(slots) do slot.id = index end
  return slots
end
-- the slots of the lot's building now (built again when the building changes)
function L.slots(W)
  local lot = W and W.lot or BA.lot()
  local building = lot and lot:FindFirstChild("Building")
  if not building then return {} end
  if L.cache and L.cache.building == building then return L.cache.slots end
  if L.building == building and L.cache == false then return {} end
  if L.building ~= building then
    L.building = building
    L.cache = false
    task.spawn(function()
      local ok, slots = pcall(L.build, lot)
      B.identity()
      L.cache = { building = building, slots = ok and slots or {}, at = os.clock() }
      if not ok then BA.note("Layout: " .. tostring(slots)) end
    end)
  end
  return {}
end

-- ---------------------------------------------------------------- slots and machines
-- the frame a machine of `size` stands on in a slot: its back `GAP` off the wall, its X along the wall
function L.frameFor(slot, size, floorY)
  local d = slot.back
  local depth = size and size.Z or L.DEPTH
  local height = size and size.Y or L.HEIGHT
  if slot.spot then
    -- (on its shelf mat: centred on the spot, standing on the shelf, facing the room)
    local at = Vector3.new(slot.at.X, slot.floorY + height / 2 + 0.02, slot.at.Z)
    return CFrame.lookAt(at, at - d)
  end
  local wall = slot.wall
  local y = (floorY or (slot.centre.Y - L.HEIGHT / 2 - 0.05)) + height / 2 + 0.02
  local at = Vector3.new(wall.X, y, wall.Z) - d * (depth / 2 + L.GAP)
  return CFrame.lookAt(at, at - d)
end
local function sizeOf(model)
  local ok, size = pcall(function()
    local root = model:FindFirstChild("Root")
    if root and root:IsA("BasePart") then return root.Size end
    return model:GetExtentsSize()
  end)
  return ok and size or Vector3.new(3, 3.2, 1.6)
end
L.sizeOf = sizeOf
-- the slot a thing stands in now (its centre within half a stud, facing the slot's way), or nil
function L.slotOf(W, entry)
  local model = entry.model
  if not (model and model.Parent) then return nil end
  local pivot = model:GetPivot()
  for _, slot in ipairs(L.slots(W)) do
    local want = L.frameFor(slot, sizeOf(model))
    local flat = Vector3.new(pivot.X - want.X, 0, pivot.Z - want.Z).Magnitude
    -- (a shelf spot by its height too: the spot over it on the top shelf has the same X and Z)
    local level = not slot.spot or math.abs(pivot.Y - want.Y) < 1
    if flat < 0.6 and level and pivot.LookVector:Dot(want.LookVector) > 0.97 then return slot end
  end
  return nil
end
-- slots with something in them (a machine, a box, a device near its middle)
function L.taken(W, except)
  local out = {}
  local slots = L.slots(W)
  local function mark(entry)
    if entry == except or not entry.model or not entry.model.Parent then return end
    local p = entry.model:GetPivot().Position
    for _, slot in ipairs(slots) do
      -- (a shelf spot is taken only by what stands on that shelf: the one under it is 3.4 studs lower)
      if Vector3.new(p.X - slot.centre.X, 0, p.Z - slot.centre.Z).Magnitude < 2.4 and math.abs(p.Y - slot.centre.Y) < (slot.spot and 1.6 or 4) then out[slot.id] = true end
    end
  end
  for _, entry in pairs(W.byUid) do
    if entry.top then mark(entry) end
  end
  return out
end
-- The best free slot for a machine drawing `draw`: a free power port with room for it and a free network port both in
-- a lead's reach (12 studs, else a long lead's 24). Fewest long leads first, then next to machines already in a row,
-- then nearest the power. nil and why ("power" / "network" / "reach" / "slots").
function L.pick(W, entry, draw)
  local runner = BA.runner
  local slots = L.slots(W)
  if #slots == 0 then return nil, "slots" end
  if not runner then return nil, "power" end
  local taken = L.taken(W, entry)
  local powers, nets = {}, {}
  for _, port in ipairs(W.ports) do
    if runner.usable(W, port) then
      if port.type == "Power" then
        local room, circuit = runner.room(W, runner.circuitOfPort(W, port))
        if circuit and circuit.live and room >= (draw or 0) then powers[#powers + 1] = port end
      elseif port.type == "Net" then
        nets[#nets + 1] = port
      end
    end
  end
  -- (a machine wired already keeps the ports its own leads are in)
  local reachOf = {}
  for _, kind in ipairs({ "Power", "Net" }) do
    local _, far = runner.leadAt(W, entry, kind)
    if far and far.state == "Plugged" and far.port then
      for _, port in ipairs(W.ports) do
        if port.key .. "/" .. port.id == far.port then
          if kind == "Power" then powers[#powers + 1] = port else nets[#nets + 1] = port end
          -- (its own lead stays in: the slot must be in that lead's reach)
          reachOf[port] = (far.cable and far.cable.length or 12) - 1
        end
      end
    end
  end
  if #powers == 0 then return nil, "power" end
  if #nets == 0 then return nil, "network" end
  -- (a row grows from its neighbours)
  local neighbours = {}
  for id in pairs(taken) do
    neighbours[id - 1] = true
    neighbours[id + 1] = true
  end
  local best, bestScore
  local sizeKey = L.sizeKey(entry.model)
  for _, slot in ipairs(slots) do
    if not taken[slot.id] and not L.isBad(slot, sizeKey) then
      local at = slot.centre
      -- (each port's distance, if in reach: its own lead's length, else a long lead's 23; past 11 needs a long lead)
      local nearP, nearN, longP, longN = math.huge, math.huge, true, true
      for _, port in ipairs(powers) do
        local distance = (port.attachment.WorldPosition - at).Magnitude + 1.2
        if distance <= (reachOf[port] or 23) and distance < nearP then nearP, longP = distance, not reachOf[port] and distance > 11 end
      end
      for _, port in ipairs(nets) do
        local distance = (port.attachment.WorldPosition - at).Magnitude + 1.2
        if distance <= (reachOf[port] or 23) and distance < nearN then nearN, longN = distance, not reachOf[port] and distance > 11 end
      end
      if nearP < math.huge and nearN < math.huge then
        local longs = (longP and 1 or 0) + (longN and 1 or 0)
        -- (a rig shelf spot before any floor row: it is what the room is built for, by the router and the rig outlet)
        local score = -longs * 1000 - nearP - nearN * 0.5 + (neighbours[slot.id] and 25 or 0) + (slot.free and 0 or 8) + (slot.spot and 60 or 0)
        if not best or score > bestScore then best, bestScore = slot, score end
      end
    end
  end
  if best then return best end
  return nil, "reach"
end
-- Sets down what is held on an exact frame: the body stood in front of it, the frame settled and checked the way the
-- server checks it. True when the hands are empty after.
function L.putAt(held, cf, size)
  local handling = BA.core("Handling")
  local root = B.root()
  if not (handling and root and held and held.model) then return false end
  local lot = BA.lot()
  local params = L.params(lot)
  local front = cf.LookVector
  for _, gap in ipairs({ 2.8, 3.6, 2.2 }) do
    local stand = cf.Position + Vector3.new(front.X, 0, front.Z).Unit * (gap + size.Z / 2)
    local hit = workspace:Raycast(stand + Vector3.new(0, 3, 0), Vector3.new(0, -10, 0), params)
    if hit then
      local position = Vector3.new(stand.X, hit.Position.Y + 3, stand.Z)
      root.AssemblyLinearVelocity = Vector3.zero
      root.CFrame = CFrame.lookAt(position, Vector3.new(cf.X, position.Y, cf.Z))
      task.wait(math.max(BA.O and BA.O.settle or 0.12, 0.2))
      local rest = BA.ask(handling.Settle, cf, size, { held.model })
      if typeof(rest) == "CFrame" then
        local fine = BA.ask(handling.CheckRest, root.Position, rest, size, { held.model })
        if fine == true then
          local intent = held.kind == "Plug" and held.plug.intent or held.intent or "PartIntent"
          local ok = BA.call(intent, "PutDown", held.uid, rest, nil)
          if ok then return true end
        end
      end
    end
  end
  return false
end
-- Carries a machine (or a device) to a slot and sets it down there. True when it stands there.
function L.moveTo(W, entry, slot)
  local sizeKey = L.sizeKey(entry.model)
  if not BA.take(entry) then return false end
  local fresh = BA.scan()
  local held = fresh.held[1] or entry
  held.intent = held.intent or entry.intent
  local size = sizeOf(entry.model)
  local F = L.frame(fresh.lot)
  local cf = L.frameFor(slot, size, F and F.floorY)
  if L.putAt(held, cf, size) then return true end
  -- (the exact frame refused: set down near it the game's way, and never left in the hands. A shelf spot that would
  -- not take a machine of this size is not tried for one again for ten minutes: a tall tower under a low shelf)
  if slot.spot then L.bad[slot.id .. ":" .. sizeKey] = os.clock() end
  BA.putDown(slot.spot and (slot.at + slot.back * -3) or slot.centre)
  return false
end
L.bad = {}
function L.sizeKey(model)
  local size = model and sizeOf(model) or Vector3.new(3, 3.2, 1.6)
  return string.format("%d", math.floor(size.Y * 10 + 0.5))
end
function L.isBad(slot, sizeKey)
  local at = L.bad[slot.id .. ":" .. sizeKey]
  return at ~= nil and os.clock() - at < 600
end
-- the middle of the rig shelves' spots, or nil where there are none (a splitter is set down toward them)
function L.spotCentre(W)
  local sum, count = Vector3.zero, 0
  for _, slot in ipairs(L.slots(W)) do
    if slot.spot then
      sum += slot.at
      count += 1
    end
  end
  return count > 0 and sum / count or nil
end

-- ---------------------------------------------------------------- never stuck holding anything
-- When every put-down near the body failed: the open spots of the building (where moving day sets things down, the
-- delivery pad, the spawn) one by one, the game's own hands, then the rest finder. True when the hands are empty.
function L.rescue()
  if L.rescuing then return false end
  L.rescuing = true
  local ok = pcall(function()
    local lot = BA.lot()
    local building = lot and lot:FindFirstChild("Building")
    local spots = {}
    for _, name in ipairs({ "MoveIn", "DeliveryPad", "Spawn", "OwnerSpawn" }) do
      local part = building and building:FindFirstChild(name)
      if part and part:IsA("BasePart") then spots[#spots + 1] = part.Position end
    end
    local drive = lot and lot:FindFirstChild("Driveway")
    if drive and drive:IsA("BasePart") then spots[#spots + 1] = drive.Position end
    for _, spot in ipairs(spots) do
      if not BA.holding() then break end
      for _, offset in ipairs({ Vector3.zero, Vector3.new(4, 0, 0), Vector3.new(-4, 0, 0), Vector3.new(0, 0, 4), Vector3.new(0, 0, -4) }) do
        if not BA.holding() then break end
        BA.putDown(spot + offset)
      end
    end
  end)
  L.rescuing = false
  B.identity()
  local done = BA.holding() == nil
  if done then L.rescued += 1 end
  return ok and done
end

-- ---------------------------------------------------------------- the job: rows kept tidy
local function want()
  local O = L.O
  local W = BA.W
  local G = BA.rigs
  if not (O and O.tidyRows and W and W.lot and G) then return nil end
  if not due("tidy", 2) then return nil end
  -- (not while a run is in its final stretch: a machine carried then drops out of the test)
  local phase = BA.subject():GetAttribute("TrainPhase")
  if phase == "Stretch" or phase == "Test" then return nil end
  local slots = L.slots(W)
  if #slots == 0 then return nil end
  for _, machine in ipairs(W.machines) do
    if machine.placed and not machine.server and not G.retired[machine.uid] and not G.oldMachine(machine) and machine.state == "Loose" and not (L.failed[machine.uid] and os.clock() - L.failed[machine.uid] < 120)
      and not L.slotOf(W, machine) then
      local draw = select(2, BA.rate(BA.machineOf(machine.model))) or 0
      local slot = L.pick(W, machine, draw)
      if slot then
        return { score = 40, name = "Line " .. tostring(machine.title or "a machine") .. " up in its row", run = function()
          if L.moveTo(W, machine, slot) then
            L.moved += 1
            BA.note(string.format("%s lined up in a row.", tostring(machine.title or "A machine")))
          else
            L.failed[machine.uid] = os.clock()
          end
        end }
      end
    end
  end
  -- (a machine in a floor row while a rig shelf spot is free: onto the shelf, one at a time. On the shelves it reaches
  -- the router and the rig outlet with short leads; the long leads it leaves behind serve the next machine)
  local anySpot = false
  for _, slot in ipairs(slots) do
    if slot.spot then
      anySpot = true
      break
    end
  end
  if anySpot and O.useSpots ~= false and due("spots", 5) then
    for _, machine in ipairs(W.machines) do
      if machine.placed and not machine.server and not G.retired[machine.uid] and not G.oldMachine(machine) and machine.state == "Loose" and not (L.failed[machine.uid] and os.clock() - L.failed[machine.uid] < 300) then
        local current = L.slotOf(W, machine)
        if not (current and current.spot) then
          local draw = select(2, BA.rate(BA.machineOf(machine.model))) or 0
          local slot = L.pick(W, machine, draw)
          if slot and slot.spot then
            return { score = 18, name = "Move " .. tostring(machine.title or "a machine") .. " onto the rig shelf", run = function()
              if L.moveTo(W, machine, slot) then
                L.moved += 1
                BA.note(string.format("%s set on the rig shelf (%s).", tostring(machine.title or "A machine"), tostring(slot.name or "a spot")))
              else
                L.failed[machine.uid] = os.clock()
              end
            end }
          end
        end
      end
    end
  end
  return nil
end
L.failed = {}

local function start(hub)
  Config.define("buildai.tidyRows", false)
  Config.define("buildai.useSpots", true)
  L.O = Config.mirror({ tidyRows = "buildai.tidyRows", useSpots = "buildai.useSpots" })
  BA.full("tidyRows")
  -- (2026-12-10: came after Full auto; a farm already on Full auto gets it on once)
  Config.define("buildai.layoutV1", false)
  if Config.get("buildai.layoutV1") ~= true then
    if Config.get("buildai.buy") == true then Config.set("buildai.tidyRows", true) end
    Config.set("buildai.layoutV1", true)
  end
end

local function cards(page)
  local rows = page:section({ title = "Layout", icon = "layout-grid", desc = "Neat rows along the walls, all facing the room." })
  rows:toggle({ id = "buildai.tidyRows", label = "Keep machines in rows", desc = "Lines every machine up, backs to the wall.", default = false })
  rows:toggle({ id = "buildai.useSpots", label = "Use the rig shelves", desc = "Machines on the shelf spots first, by the router.", default = true })
  local line = rows:note({ icon = "info", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    local W = BA.W
    local slots = W and L.slots(W) or {}
    local inRows, spots, onSpots = 0, 0, 0
    for _, slot in ipairs(slots) do
      if slot.spot then spots += 1 end
    end
    for _, machine in ipairs(W and W.machines or {}) do
      local slot = not machine.server and L.slotOf(W, machine)
      if slot then
        inRows += 1
        if slot.spot then onSpots += 1 end
      end
    end
    local shelf = spots > 0 and string.format("  ·  on the shelves %d of %d", onSpots, spots) or ""
    line.set(string.format("Slots %d  ·  in rows %d%s  ·  lined up %d  ·  rescued from the hands %d", #slots, inRows, shelf, L.moved, L.rescued))
  end, 1, "buildai.layoutLine")
end

BA.parts[#BA.parts + 1] = { id = "layout", start = start, want = want, rigs = cards }
end

-- ################ lines 56983-58985 ################
do -- buildai_rack.lua
-- ============================================================================
--  Build an AI   racks, server nodes and the tools that extend a room: drop splitters, power strips, network
--  switches, the computer-room AC; and weak machines retired for strong ones
--
--  Read from the game (Balancing.Core.Racks, Cables, Power, Heat, Machines, Shop.Prebuilt; Shared.Core.Rack,
--  CableGraph; Client.Hands.GrabController, RackView; Client.Power.ThermoController), version 397, and measured on
--  the alt in the small warehouse (2026-12-10):
--   * The warehouse: a 72 kW three-phase main; four rack drops over bays A1..A4 (Power208, 10.8 kW each, one port);
--     three wall sockets (1.8 kW circuits, two ports each, one up on the mezzanine); four HVAC sockets (36 kW) by the
--     AC pads; row B's bays and drops come from the electrician (144 kW service, then a drop per bay).
--   * A rack (RackR4, 8,000) comes in a crate: OpenBox, then Take (it rolls with the body) and
--     PartIntent("PutDown", uid, bayCFrame) with the body within Handling.Reach (8) of the spot: it bolts itself into
--     the bay (Bolted, Bay). RackView.BayFor(rack, cframe) gives the bay's exact CFrame.
--   * Its PDU: a rack cord (RackCord, 8 studs, Power208) from the bay's drop into the rack's PduIn: PduLive,
--     PduCircuit = the drop's circuit. Six PDU sockets (Pdu1..6, Power) and a switch: Net1..6, uplinked through Up1
--     or Up2 to the router (Uplinked).
--   * A server node (NodeN4, Form Server) is built on the floor like any case (BoardTwin, CpuRidge x2, Ram128,
--     PsuHot2400, DriveSled, FanModule, up to four Rack-form cards: the Varro Rackline 400, 400 TF at 500 W), then
--     PartIntent("Rack", nodeUid, rackUid, rail) slides it onto a rail (Rail, RackBay). On a rail only hot-swap
--     bays (supplies, drives) take parts. Patch leads (PatchPower 4 studs, PatchNet 8) from the rack's PDU and switch.
--     A full node: 1,600 TF at 2,119 W (0.76 TF per watt; a tower with an Atelier 110 is 0.27).
--   * Devices live in the lot's Cables folder (not Objects), are taken and set down through PowerIntent, and carry a
--     fixed cord whose one plug feeds them: DropSplitter (Power208 cord 12, four Power sockets), DryerSplitter
--     (Power240 cord 16), PowerStrip (Power cord 6, six sockets), NetSwitch (Power cord 6, four Net ports, an Up
--     port to the router). Cables.Graph.MaxChain 2: a strip may hang off a splitter, not off a strip on a splitter.
--   * The room AC (RoomAC, 45,000, "Gale Glacier 30"): removes 30 kW, draws 9 kW from an HVAC socket (cord 6), rolls
--     onto a cooling pad (RackView.PadFor), starts off: PowerIntent("Switch", uid) (its Switch attribute).
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local K = { bolted = 0, racked = 0, corded = 0, uplinked = 0, placed = 0, plugged = 0, retired = 0, uncovered = 0, bought = 0, unracked = 0, plumbed = 0,
  wait = {}, refused = {}, short = {}, bayBad = {}, cleared = 0, freed = 0 }
BA.racks = K

local function due(key, seconds)
  local now = os.clock()
  if now < (K.wait[key] or 0) then return false end
  K.wait[key] = now + seconds
  BA.dueHit = { wait = K.wait, key = key }
  return true
end
local function later(key, seconds) K.wait[key] = os.clock() + seconds end
local function refusedRecently(uid, seconds)
  local at = K.refused[uid]
  return at ~= nil and os.clock() - at < (seconds or 30)
end

-- ---------------------------------------------------------------- the bays
-- Every bay marker (Building.RackBays): name, row, circuit, live, where, and which way its front faces (toward the
-- aisle between the rows). Cached a few seconds.
local bayCache = { at = -math.huge, list = {} }
function K.bays(W)
  W = W or BA.W
  local lot = W and W.lot or BA.lot()
  if os.clock() - bayCache.at < 3 and bayCache.lot == lot then return bayCache.list end
  local building = lot and lot:FindFirstChild("Building")
  local folder = building and building:FindFirstChild("RackBays")
  local list = {}
  for _, part in ipairs(folder and folder:GetChildren() or {}) do
    if part:IsA("BasePart") and type(part:GetAttribute("Bay")) == "string" then
      list[#list + 1] = { part = part, bay = part:GetAttribute("Bay"), row = part:GetAttribute("Row"), circuit = part:GetAttribute("Circuit"),
        live = part:GetAttribute("Live") ~= false, pos = part.Position }
    end
  end
  -- (each row's front is the game's own: Balancing.Core.Racks.Bays.Rows[row].Face, in the building's frame. Measured
  -- 2026-12-19: it is the way all eight bolted racks of a small warehouse look. The middle of all the bays, the old guess, is
  -- the wrong side for the inner rows of the big warehouse and the desert hall. Without it: the side the middle is on)
  local data = BA.bal("Racks")
  local rows = data and type(data.Bays) == "table" and type(data.Bays.Rows) == "table" and data.Bays.Rows or {}
  local F = #list > 0 and BA.layout and BA.layout.frame(lot) or nil
  local centre = Vector3.zero
  for _, bay in ipairs(list) do centre += bay.pos end
  if #list > 0 then centre /= #list end
  for _, bay in ipairs(list) do
    local along
    for _, other in ipairs(list) do
      if other ~= bay and other.row == bay.row then along = Vector3.new(other.pos.X - bay.pos.X, 0, other.pos.Z - bay.pos.Z) break end
    end
    local front
    local face = type(rows[bay.row]) == "table" and tonumber(rows[bay.row].Face)
    if F and face then
      front = F.frame:VectorToWorldSpace(Vector3.new(0, 0, -face))
    elseif along and along.Magnitude > 0.5 then
      local across = Vector3.new(-along.Z, 0, along.X).Unit
      local toward = Vector3.new(centre.X - bay.pos.X, 0, centre.Z - bay.pos.Z)
      front = toward:Dot(across) >= 0 and across or -across
    else
      local look = bay.part.CFrame.LookVector
      front = Vector3.new(look.X, 0, look.Z).Magnitude > 0.1 and Vector3.new(look.X, 0, look.Z).Unit or Vector3.new(0, 0, -1)
    end
    bay.front = front
  end
  table.sort(list, function(a, b)
    if a.row ~= b.row then return tostring(a.row) < tostring(b.row) end
    return (tonumber(string.match(a.bay, "(%d+)$")) or 0) < (tonumber(string.match(b.bay, "(%d+)$")) or 0)
  end)
  bayCache = { at = os.clock(), lot = lot, list = list }
  return list
end
-- Each bay's power and coolant, worked out once per scan: the big warehouse's and the desert hall's own taps over each bay
-- (TapA1 .., Power208, and CTapA1 .., Coolant, their Bay attribute names the bay: Assets.Premises.BigWarehouse,
-- measured 2026-12-16), else the small warehouse's drops on each bay's circuit.
local function bayPorts(W)
  if W.bayPorts then return W.bayPorts end
  local out = { power = {}, cool = {}, byCircuit = {}, nets = {} }
  for _, port in ipairs(W.ports) do
    if (port.role == "Source" or port.type == "Coolant") and not port.rack and not port.device and port.owner:GetAttribute("HostKind") ~= "Machine" then
      local bay = port.owner:GetAttribute("Bay") or string.match(port.owner.Name, "^C?Tap(%u%d+)$")
      if port.type == "Power208" then
        if bay then out.power[bay] = port
        elseif port.circuit and port.owner:GetAttribute("HostKind") == "Outlet" and not out.byCircuit[port.circuit] then out.byCircuit[port.circuit] = port end
      elseif port.type == "Coolant" and bay then
        out.cool[bay] = port
      elseif port.type == "Net" and port.owner:GetAttribute("HostKind") ~= "Machine" then
        out.nets[#out.nets + 1] = port.attachment.WorldPosition
      end
    end
  end
  W.bayPorts = out
  return out
end
function K.dropOf(W, bay)
  local ports = bayPorts(W)
  return ports.power[bay.bay] or ports.byCircuit[bay.circuit]
end
-- the coolant tap over a bay (on its pod's loop circuit)
function K.coolTapOf(W, bay)
  return bayPorts(W).cool[bay.bay]
end
-- a bay a liquid rack can run in: its coolant tap there and its pod's loop live (the electrician's "Pod n liquid loop")
function K.loopLive(W, bay)
  local tap = K.coolTapOf(W, bay)
  if not tap then return false end
  -- (the game's own mark of a pod with no loop yet, Client.Hands.RackView.BayFor: the tap's Wired is false)
  if tap.owner:GetAttribute("Wired") == false then return false end
  local circuit = tap.circuit and BA.runner and BA.runner.circuit(W, tap.circuit)
  if tap.circuit and not circuit then return false end
  return circuit == nil or circuit.live ~= false
end
-- is any pod's liquid loop running
function K.anyLoop(W)
  if not W then return false end
  if W.anyLoop == nil then
    W.anyLoop = false
    for _, bay in ipairs(K.bays(W)) do
      if K.loopLive(W, bay) then
        W.anyLoop = true
        break
      end
    end
  end
  return W.anyLoop
end
function K.rackIn(W, bayName)
  for _, rack in ipairs(W.racks) do
    if rack.bolted and rack.bay == bayName then return rack end
  end
  return nil
end
-- A bay the server would not take a rack in ("Obstructed", "BayTaken"): left alone for two minutes, then four, eight, up to
-- half an hour, and not counted as room for a rack meanwhile.
function K.badBay(name)
  local bad = K.bayBad[name] or { n = 0 }
  bad.n = math.min(bad.n + 1, 5)
  bad.till = os.clock() + math.min(60 * 2 ^ bad.n, 1800)
  K.bayBad[name] = bad
end
function K.bayOk(name)
  local bad = K.bayBad[name]
  return bad == nil or os.clock() >= bad.till
end
-- What stands in a frame a thing of `size` is to go in (the test the server runs: Shared.Core.Handling.Clear): the lot's own
-- things, each once, and the name of anything else (a wall, someone standing there).
function K.inTheWay(W, cf, size, except)
  local params = OverlapParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  local ignore = { B.LP.Character }
  if except and except.model then ignore[#ignore + 1] = except.model end
  params.FilterDescendantsInstances = ignore
  params.RespectCanCollide = true
  local things, seen, other = {}, {}, nil
  for _, part in ipairs(workspace:GetPartBoundsInBox(cf, size - Vector3.new(0.08, 0.08, 0.08), params)) do
    local found, node = nil, part
    while node and node ~= workspace do
      local uid = node:GetAttribute("Uid")
      local entry = uid and W.byUid[uid]
      if entry and entry.top then found = entry end
      if node:FindFirstChildOfClass("Humanoid") then other = "someone standing there" end
      node = node.Parent
    end
    if found then
      if not seen[found.uid] then
        seen[found.uid] = true
        things[#things + 1] = found
      end
    elseif not part:IsA("Terrain") then
      other = other or part.Name
    end
  end
  return things, other
end
-- Can it be carried out of the way: not a bolted rack or a node in one, nor a loaded pallet or a container.
function K.movable(entry)
  if entry.kind == "Rack" then return entry.bolted ~= true end
  if entry.racked or entry.enclosed then return false end
  if entry.role == "Container" then return false end
  if entry.role == "Pallet" and not entry.flat then return false end
  return true
end
-- The bay for a loose rack: the nearest to the network with nothing in it; else the nearest whose things can be carried out
-- (they come with it); else one only something of the building or a person is in (tried all the same: the server decides).
-- bay, its frame, the things to clear first
function K.bayFor(W, rack)
  local view = BA.controller("RackView")
  if not view then return nil end
  local size = BA.layout and BA.layout.sizeOf(rack.model) or Vector3.new(4.2, 6.4, 4)
  local skip, second, third = {}, nil, nil
  for _ = 1, 60 do
    local bay = K.freeBay(W, skip, rack.liquid)
    if not bay then break end
    skip[bay.bay] = true
    local spot = BA.ask(view.BayFor, rack.model, CFrame.new(bay.pos))
    if type(spot) == "table" and typeof(spot.CFrame) == "CFrame" and (spot.Bay == nil or spot.Bay == bay.bay) then
      local things, other = K.inTheWay(W, spot.CFrame, size, rack)
      if #things == 0 and not other then return bay, spot end
      local can = #things > 0
      for _, entry in ipairs(things) do
        if not K.movable(entry) then can = false end
      end
      if can and not second then second = { bay, spot, things } end
      if #things == 0 and not third then third = { bay, spot } end
    end
  end
  if second then return second[1], second[2], second[3] end
  if third then return third[1], third[2] end
  return nil
end
-- A clear floor spot out of every bay and aisle for a thing of `size`: near `from`, else by the move-in spot, the delivery
-- pad or the spawn. The point above it (as BA.putDown takes it), or nil.
function K.aside(W, size, from)
  local building = W.lot and W.lot:FindFirstChild("Building")
  local nears = {}
  if from then nears[1] = from end
  for _, name in ipairs({ "MoveIn", "DeliveryPad", "Spawn", "OwnerSpawn" }) do
    local part = building and building:FindFirstChild(name)
    if part and part:IsA("BasePart") then nears[#nears + 1] = part.Position + Vector3.new(0, 3, 0) end
  end
  for _, near in ipairs(nears) do
    local spot = BA.floorSpot(near, size + Vector3.new(0.4, 0, 0.4))
    if spot then return spot.Position + Vector3.new(0, 3, 0) end
  end
  return nil
end
-- Every lead out of a device, both ends of each, its own cord last.
function K.unplugAll(W, device)
  for _, port in ipairs(W.ports) do
    local plug = port.key == device.uid and W.used[port.key .. "/" .. port.id]
    if plug then
      for _, plugEnd in ipairs(plug.cable.ends) do
        if plugEnd.state == "Plugged" then
          BA.reach(plugEnd.pos or device.pos, plugEnd.intent or "PowerIntent", "Unplug", plugEnd.uid)
          BA.putDown(device.pos)
        end
      end
    end
  end
  local feed = BA.scan().byUid[device.uid]
  feed = feed and feed.feed
  if feed and feed.state == "Plugged" then
    BA.reach(feed.pos or device.pos, feed.intent or "PowerIntent", "Unplug", feed.uid)
    BA.putDown(device.pos)
  end
end
-- Carries one thing out of a bay: what lies on it first, a device's leads out first (a plugged one cannot be lifted).
function K.clearOut(W, entry, bay)
  for _ = 1, 8 do
    local top = W.covered[entry.uid]
    if not top then break end
    entry = top
  end
  if entry.content and W.byUid[entry.content] then entry = W.byUid[entry.content] end
  local title = tostring(entry.title or entry.kind or "a thing")
  if entry.device then K.unplugAll(W, entry) end
  if not BA.take(entry) then
    K.badBay(bay.bay)
    BA.note(string.format("%s in bay %s would not lift: another bay for the rack.", title, tostring(bay.bay)))
    return false
  end
  local size = BA.layout and BA.layout.sizeOf(entry.model) or Vector3.new(3, 3, 3)
  if BA.putDown(K.aside(W, size, bay.pos + bay.front * 11)) then
    K.cleared += 1
    BA.note(string.format("Moved %s out of bay %s.", title, tostring(bay.bay)))
    return true
  end
  K.badBay(bay.bay)
  return false
end
-- A bay a new rack can go in: live, empty, its power free (or already holding a rack cord), and for a liquid rack its
-- pod's loop in. Nearest the network first (the router, or a pod's network box).
function K.freeBay(W, skip, liquid)
  local best, bestDistance
  local nets = bayPorts(W).nets
  for _, bay in ipairs(K.bays(W)) do
    if bay.live and K.bayOk(bay.bay) and not K.rackIn(W, bay.bay) and not (skip and skip[bay.bay]) and (not liquid or K.loopLive(W, bay)) then
      local drop = K.dropOf(W, bay)
      local plug = drop and W.used[drop.key .. "/" .. drop.id]
      local free = drop ~= nil and (plug == nil or (plug.cable and plug.cable.id == "RackCord"))
      if free then
        local distance = math.huge
        for _, at in ipairs(nets) do distance = math.min(distance, (bay.pos - at).Magnitude) end
        if not best or distance < bestDistance then best, bestDistance = bay, distance end
      end
    end
  end
  return best
end
-- rails a node of this kind can still go on: free rails on racks of its kind (bolted or not), and four for each free
-- bay, less every node of its kind waiting for one or on its way (a ready-built one counts)
function K.freeRails(W, liquid)
  local free, unbolted = 0, 0
  for _, rack in ipairs(W.racks) do
    if (rack.liquid == true) == (liquid == true) then
      local used = 0
      for _ in pairs(rack.rails) do used += 1 end
      free += rack.railCount - used
      if not rack.bolted then unbolted += 1 end
    end
  end
  -- (a rack not bolted yet will take one of the free bays: its rails are counted already)
  local bays = 0
  for _, bay in ipairs(K.bays(W)) do
    if bay.live and K.bayOk(bay.bay) and not K.rackIn(W, bay.bay) and (not liquid or K.loopLive(W, bay)) then
      local drop = K.dropOf(W, bay)
      local plug = drop and W.used[drop.key .. "/" .. drop.id]
      if drop and (plug == nil or (plug.cable and plug.cable.id == "RackCord")) then bays += 1 end
    end
  end
  free += math.max(0, bays - unbolted) * 4
  return free - K.waitingNodes(W, liquid)
end
-- rails free on the racks of a kind already here or on their way, less the nodes waiting for one
function K.railsNow(W, liquid)
  local free = (BA.coming()[liquid and "RackR4L" or "RackR4"] or 0) * 4
  for _, rack in ipairs(W.racks) do
    if (rack.liquid == true) == (liquid == true) then
      free += rack.railCount
      for _ in pairs(rack.rails) do free -= 1 end
    end
  end
  for _, box in ipairs(W.boxes) do
    if box.contains == (liquid and "RackR4L" or "RackR4") then free += 4 end
  end
  return free - K.waitingNodes(W, liquid)
end
-- nodes of a kind not on a rail yet: standing loose, in a box, or ordered
function K.waitingNodes(W, liquid)
  local G = BA.rigs
  local count = 0
  for _, machine in ipairs(W.machines) do
    if machine.server and not machine.racked and (machine.liquid == true) == (liquid == true) and not (G and G.retired[machine.uid]) then count += 1 end
  end
  local function isNode(id)
    local row = BA.row(id)
    if row and row.Kind == "Case" and row.Form == "Server" then return (row.Liquid == true) == (liquid == true) end
    for _, class in pairs(BA.classes()) do
      if class.prebuilt == id then return (class.liquid == true) == (liquid == true) end
    end
    return false
  end
  for _, box in ipairs(W.boxes) do
    if box.contains and box.role ~= "Pallet" and box.role ~= "Container" and isNode(box.contains) then count += math.max(1, box.count) end
  end
  for id, n in pairs(BA.coming()) do
    if isNode(id) then count += n end
  end
  return count
end
-- Kept clear of towers and devices: every bay's footprint and the aisle in front of it (nodes slide out there), and
-- the AC pads.
function K.keepClear(spot, box)
  local half = box and math.max(box.X, box.Z) * 0.5 or 1
  for _, bay in ipairs(K.bays()) do
    local rel = Vector3.new(spot.X - bay.pos.X, 0, spot.Z - bay.pos.Z)
    local side = Vector3.new(-bay.front.Z, 0, bay.front.X)
    local across, depth = rel:Dot(side), rel:Dot(bay.front)
    if math.abs(across) < 2.4 + half and depth > -2.3 - half and depth < 6.5 + half then return true end
  end
  local lot = BA.lot()
  local building = lot and lot:FindFirstChild("Building")
  local pads = building and building:FindFirstChild("CoolingPads")
  for _, pad in ipairs(pads and pads:GetChildren() or {}) do
    if pad:IsA("Attachment") then
      local p = pad.WorldPosition
      -- (an AC is 3.6 by 3 with its cord to the HVAC socket behind: the whole pad stays open)
      if Vector3.new(spot.X - p.X, 0, spot.Z - p.Z).Magnitude < 6 + half then return true end
    end
  end
  return false
end
BA.keepClear = function(spot, box)
  local ok, kept = pcall(K.keepClear, spot, box)
  return ok and kept == true
end

-- ---------------------------------------------------------------- spare things on the lot
-- A lead of a shop id with both ends free (in nobody's port), nearest `near` first.
function K.spareCable(W, id, near, taken)
  local best, bestDistance
  for _, cable in ipairs(W.cables) do
    if cable.id == id and not cable.device and not cable.fixed and not (taken and taken[cable]) then
      local loose = cable.ends[1] ~= nil
      for _, plugEnd in ipairs(cable.ends) do
        if plugEnd.state == "Plugged" then loose = false end
      end
      if loose then
        local distance = near and cable.ends[1].pos and (cable.ends[1].pos - near).Magnitude or 0
        if not best or distance < bestDistance then best, bestDistance = cable, distance end
      end
    end
  end
  return best
end
-- spare leads of a type, of any id (patch leads and long ones included)
function K.spareOfType(W, kind)
  local count = 0
  for _, cable in ipairs(W.cables) do
    if cable.type == kind and not cable.device and not cable.fixed then
      local loose = cable.ends[1] ~= nil
      for _, plugEnd in ipairs(cable.ends) do
        if plugEnd.state == "Plugged" then loose = false end
      end
      if loose then count += 1 end
    end
  end
  -- (and the ones still in their lead boxes)
  for _, box in ipairs(W.leadBoxes) do
    local row = BA.cable(box.contains)
    if row and row.Type == kind then count += box.count end
  end
  return count
end
-- Plugs a free lead between a sink port and a free source port: the end made for the sink first (`held`: the end in the
-- hands already, of one just taken out of its box: the server turns it round when the other end is the one that fits,
-- Shared.Core.CableGraph.EndFor). ok, why
function K.connect(cable, sink, source, held)
  local runner = BA.runner
  local first = held or runner.endFor(cable, "Sink")
  if not BA.take({ uid = first.uid, pos = first.pos, model = first.model, plug = first }) then return false, "take" end
  local ok, other, why = BA.plug(first.uid, sink)
  if not ok then BA.putDown() return false, why end
  if other then
    local done, _, why2 = BA.plug(other, source)
    if not done then BA.putDown() return false, why2 end
  end
  return true
end
-- The same with a lead of a shop id, whichever is here: one lying free, else one out of its box. None: the shop is told
-- ("nolead").
function K.connectId(W, id, sink, source)
  local cable = K.spareCable(W, id, sink.attachment.WorldPosition)
  if cable then return K.connect(cable, sink, source) end
  local lead, _, held = BA.leadFromBox(W, id)
  if lead then return K.connect(lead, sink, source, held) end
  K.short[id] = true
  return false, "nolead"
end
-- A lead with one end in `port` (a drop, a tap) and the other end out: that end goes into `sink`. True when done; false and
-- why when there is none such ("none"), or it would not go in.
function K.finishLead(W, port, sink)
  local plug = W.used[port.key .. "/" .. port.id]
  for _, other in ipairs(plug and plug.cable.ends or {}) do
    if other ~= plug and other.state ~= "Plugged" then
      if not BA.take({ uid = other.uid, pos = other.pos, model = other.model, plug = other }) then return false, "take" end
      local ok, _, why = BA.plug(other.uid, sink)
      if ok then return true end
      BA.putDown()
      return false, why
    end
  end
  return false, "none"
end
-- A port that has to be free for a rack: whatever lead is in it out (a dead one, a splitter's cord).
function K.evict(W, port)
  local plug = W.used[port.key .. "/" .. port.id]
  if not plug then return true end
  local ok = BA.reach(plug.pos or port.attachment.WorldPosition, plug.intent or "PowerIntent", "Unplug", plug.uid)
  BA.putDown()
  return ok
end
-- the free net port nearest `at` a rack switch or a network switch can uplink to: the router's own, or a pod's network
-- box in the big warehouse and the desert hall (NetP1a .., ten Net ports each)
function K.routerPort(W, at, length)
  local best, bestDistance
  for _, port in ipairs(W.ports) do
    if port.type == "Net" and port.role == "Source" and not port.rack and not port.device and port.owner:GetAttribute("HostKind") ~= "Machine"
      and W.used[port.key .. "/" .. port.id] == nil and port.attachment.Parent then
      local distance = (port.attachment.WorldPosition - at).Magnitude
      if distance <= (length or 24) - 0.5 and (not best or distance < bestDistance) then best, bestDistance = port, distance end
    end
  end
  return best, bestDistance
end
-- a port of a host by its id
local function portOn(W, owner, id)
  for _, port in ipairs(W.ports) do
    if port.owner == owner and port.id == id then return port end
  end
  return nil
end
K.portOn = portOn

-- Stands the body `gap` studs in front of (or else behind) a spot, on the floor, looking at it.
function K.standBy(at, front, gap)
  local root = B.root()
  if not root then return false end
  for _, sign in ipairs({ 1, -1 }) do
    local stand = at + front * (gap * sign)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { B.LP.Character, BA.lot() and BA.lot():FindFirstChild("Objects"), BA.lot() and BA.lot():FindFirstChild("Cables") }
    local hit = workspace:Raycast(stand + Vector3.new(0, 4, 0), Vector3.new(0, -12, 0), params)
    if hit then
      local position = Vector3.new(stand.X, hit.Position.Y + 3, stand.Z)
      root.AssemblyLinearVelocity = Vector3.zero
      root.CFrame = CFrame.lookAt(position, Vector3.new(at.X, position.Y, at.Z))
      task.wait(math.max(BA.O and BA.O.settle or 0.12, 0.25))
      return true, sign
    end
  end
  return false
end

-- ---------------------------------------------------------------- the planner's questions
-- What a new node still needs to run, added to the plan (a rack and its cord when no rail of its kind is free, a coolant
-- hose for a liquid rack, patch leads, a lead to uplink the rack): its cost goes into plan.cost; plan.rackSlot says where
-- it goes (nil: no bay). A liquid node goes on a liquid rack only, an air node on an air rack.
function K.planNode(W, plan, drawFn, liquid)
  local runner = BA.runner
  local G = BA.rigs
  if not (runner and G) then return nil end
  local _, nodeDraw = BA.rate(plan.machine)
  liquid = liquid == true
  -- (rails: the free ones on racks of its kind, less the nodes of its kind waiting for one or on their way)
  local waiting = K.waitingNodes(W, liquid)
  local waitingDraw = 0
  for _, machine in ipairs(W.machines) do
    if machine.server and not machine.racked and (machine.liquid == true) == liquid and not G.retired[machine.uid] then
      waitingDraw += select(2, BA.rate(BA.machineOf(machine.model))) or 0
    end
  end
  local slot
  local ordered = {}
  for _, rack in ipairs(W.racks) do
    if (rack.liquid == true) == liquid then ordered[#ordered + 1] = rack end
  end
  -- (fullest rack first: the racks fill one by one)
  table.sort(ordered, function(a, b)
    local fa, fb = 0, 0
    for _ in pairs(a.rails) do fa += 1 end
    for _ in pairs(b.rails) do fb += 1 end
    return fa > fb
  end)
  local left = waiting
  for _, rack in ipairs(ordered) do
    local used = 0
    for _ in pairs(rack.rails) do used += 1 end
    local free = rack.railCount - used
    local take = math.min(free, left)
    left -= take
    free -= take
    if free > 0 and not slot then
      local circuit = rack.circuit
      if not circuit and rack.bolted then
        for _, bay in ipairs(K.bays(W)) do
          if bay.bay == rack.bay then circuit = bay.circuit end
        end
      elseif not circuit then
        local bay = K.freeBay(W, nil, liquid)
        circuit = bay and bay.circuit
      end
      if circuit then
        slot = { rack = rack, circuit = circuit, pending = take > 0 and waitingDraw * take / math.max(waiting, 1) or 0, needUplink = not rack.uplinked }
      end
    end
  end
  if not slot then
    -- (a new rack for it, in a free bay of its kind; nodes still waiting beyond the free rails take the first rails of it)
    local skip = {}
    local need = math.max(0, left)
    local bay
    for _ = 1, 1 + math.floor(need / 4) do
      bay = K.freeBay(W, skip, liquid)
      if not bay then break end
      skip[bay.bay] = true
    end
    if bay then
      slot = { bay = bay, circuit = bay.circuit, pending = 0, needUplink = true, newRack = true }
      plan.cost += drawFn(plan, liquid and "RackR4L" or "RackR4")
      if not K.spareCable(W, "RackCord") then plan.cost += drawFn(plan, "RackCord") end
      if liquid and not K.spareCable(W, "CoolantHose") then plan.cost += drawFn(plan, "CoolantHose") end
    end
  end
  plan.rackSlot = slot
  -- (a liquid node with live bays free but none with its pod's loop in: the electrician's loop is what it waits for)
  if not slot then
    plan.slotWhy = liquid and K.freeBay(W, nil, false) and "loop" or "bays"
    return 0
  end
  -- (its patch leads, and an uplink lead for a rack not uplinked yet: spare ones first)
  local sparePower, spareNet = K.spareOfType(W, "Power"), K.spareOfType(W, "Net")
  if sparePower <= waiting then plan.cost += drawFn(plan, "PatchPower") end
  if spareNet <= waiting + (slot.needUplink and 1 or 0) then plan.cost += drawFn(plan, "PatchNet") end
  if slot.needUplink and spareNet <= waiting + 1 then plan.cost += drawFn(plan, "NetLeadLong") end
  slot.draw = nodeDraw
  return 0
end

-- ---------------------------------------------------------------- devices: where they go
-- The source a device's cord should go in: a splitter in a free drop (never a bay a rack is in or will need), a strip
-- in a free power port with room, a network switch in a power port near a free router port.
function K.splitterDrops(W)
  -- (a drop is the rack's first: a splitter takes one only while at least two other live bays stand empty)
  local out = {}
  local emptyBays = {}
  for _, bay in ipairs(K.bays(W)) do
    -- (a bay a rack can still go in: live, no rack, its drop free)
    local drop = bay.live and not K.rackIn(W, bay.bay) and K.dropOf(W, bay)
    if drop and W.used[drop.key .. "/" .. drop.id] == nil then emptyBays[#emptyBays + 1] = bay end
  end
  local runner = BA.runner
  for _, port in ipairs(W.ports) do
    if (port.type == "Power208" or port.type == "Power240") and port.role == "Source" and not port.rack and not port.device
      and port.owner:GetAttribute("HostKind") == "Outlet" and W.used[port.key .. "/" .. port.id] == nil and port.attachment.Parent then
      local title = tostring(port.owner:GetAttribute("Title") or "")
      local hvac = string.find(title, "HVAC") ~= nil
      -- (the tap over a bay with a rack in it is that rack's: in the big warehouse a whole row shares one circuit)
      local over = port.owner:GetAttribute("Bay")
      if over and K.rackIn(W, over) then hvac = true end
      local bayHere
      for _, bay in ipairs(emptyBays) do
        if bay.circuit == port.circuit then bayHere = bay end
      end
      local reserve = port.type == "Power208" and #emptyBays - (bayHere and 1 or 0) < 2
      local circuit = runner and runner.circuit(W, port.circuit)
      if not hvac and not reserve and circuit and circuit.live then out[#out + 1] = port end
    end
  end
  return out
end
-- A strip, a splitter or a switch serves floor machines: with none here, in a building where nodes are what is built, there
-- is nothing for it to do (it is not set up, and sold)
local FOR_FLOOR = { PowerStrip = true, DropSplitter = true, DryerSplitter = true, NetSwitch = true }
function K.uselessHere(W, device)
  local G = BA.rigs
  if not (FOR_FLOOR[device.kind] and G and G.serverPossible) then return false end
  for _, machine in ipairs(W.machines) do
    if not machine.server then return false end
  end
  return true
end
function K.sourceForDevice(W, device)
  local runner = BA.runner
  local feed = device.feed
  if not (runner and feed) then return nil end
  local kind = device.kind
  if K.uselessHere(W, device) then return nil end
  local length = feed.cable and feed.cable.length or 6
  local from = device.pos or BA.pivotOf(device.model)
  local best, bestScore
  if kind == "DropSplitter" or kind == "DryerSplitter" then
    for _, port in ipairs(K.splitterDrops(W)) do
      if port.type == feed.type then
        local score = -(port.attachment.WorldPosition - from).Magnitude
        if not best or score > bestScore then best, bestScore = port, score end
      end
    end
    return best
  end
  if kind == "RoomAC" then
    for _, port in ipairs(W.ports) do
      if port.type == feed.type and port.role == "Source" and W.used[port.key .. "/" .. port.id] == nil and string.find(tostring(port.owner:GetAttribute("Title") or ""), "HVAC") then
        local score = -(port.attachment.WorldPosition - from).Magnitude
        if not best or score > bestScore then best, bestScore = port, score end
      end
    end
    return best
  end
  for _, port in ipairs(W.ports) do
    -- (a network switch never hangs off a strip or splitter: CableGraph refuses it, "NoChain"; a wall socket only)
    local wallOnly = kind == "NetSwitch" and (port.device or port.rack)
    if port.type == feed.type and not wallOnly and runner.usable(W, port) and port.owner ~= device.model then
      local room, circuit = runner.room(W, runner.circuitOfPort(W, port))
      if circuit and circuit.live and room >= (kind == "NetSwitch" and 50 or 300) then
        -- (a strip is no use on another strip: the chain is two deep at most)
        local onDevice = port.device and W.byUid[port.key]
        local chainOk = not (kind == "PowerStrip" and onDevice and onDevice.kind == "PowerStrip")
        if chainOk then
          local score = math.min(room, 6000) / 100 - (port.attachment.WorldPosition - from).Magnitude
          if kind == "NetSwitch" then
            local router, distance = K.routerPort(W, port.attachment.WorldPosition, 24 + length - 1)
            if router then score = score + 100 - distance else score = -math.huge end
          end
          if score > -math.huge and (not best or score > bestScore) then best, bestScore = port, score end
        end
      end
    end
  end
  return best
end
-- A floor spot for a device whose cord reaches `source` (a cord of `length`), clear of bays and pads.
function K.deviceSpot(W, source, length, size, toward)
  local at = source.attachment.WorldPosition
  local floorY
  local params = RaycastParams.new()
  params.FilterType = Enum.RaycastFilterType.Exclude
  params.FilterDescendantsInstances = { B.LP.Character, W.lot and W.lot:FindFirstChild("Objects"), W.lot and W.lot:FindFirstChild("Cables") }
  local hit = workspace:Raycast(at + Vector3.new(0, 1, 0), Vector3.new(0, -30, 0), params)
  floorY = hit and hit.Position.Y or at.Y - 3
  local drop = at.Y - floorY
  local reach = math.sqrt(math.max(0, (length - 2) ^ 2 - drop ^ 2))
  local best, bestScore
  for ring = 1, 6 do
    local radius = math.min(reach, ring * 1.6)
    for step = 0, 11 do
      local angle = step * math.pi / 6 + ring * 0.2
      local spot = Vector3.new(at.X + math.cos(angle) * radius, floorY + 3, at.Z + math.sin(angle) * radius)
      local found = BA.floorSpot(spot, size)
      if found and (found.Position - at).Magnitude <= length - 1.5 then
        local score = -(toward and (Vector3.new(found.Position.X, 0, found.Position.Z) - Vector3.new(toward.X, 0, toward.Z)).Magnitude or 0)
        if not best or score > bestScore then best, bestScore = found, score end
      end
    end
    if best then break end
  end
  return best
end
-- A tower's power lead in a wall socket near a free router port, whose machine end also reaches a free socket on a
-- strip or splitter with room: { plug (the wall end), to (the device port) }.
function K.wallMove(W)
  local runner = BA.runner
  for _, machine in ipairs(W.machines) do
    if not machine.server then
      local plug, far = runner.leadAt(W, machine, "Power")
      local wall = far and far.state == "Plugged" and far.port and W.ports and (function()
        for _, port in ipairs(W.ports) do
          if port.key .. "/" .. port.id == far.port then return port end
        end
      end)()
      if wall and not wall.device and not wall.rack and wall.owner:GetAttribute("HostKind") == "Outlet" and K.routerPort(W, wall.attachment.WorldPosition, 29) then
        local _, draw = BA.rate(BA.machineOf(machine.model))
        local sink = runner.sinkOf(W, machine, "Power")
        for _, port in ipairs(W.ports) do
          if port.device and port.type == "Power" and runner.usable(W, port) and sink
            and (port.attachment.WorldPosition - sink.attachment.WorldPosition).Magnitude <= plug.cable.length - 1 then
            local room = runner.room(W, runner.circuitOfPort(W, port))
            if room >= draw then return { plug = far, to = port, machine = machine } end
          end
        end
      end
    end
  end
  return nil
end
function K.doWallMove(W, move)
  local far = move.plug
  local ok = BA.reach(far.pos, far.intent or "PowerIntent", "Unplug", far.uid)
  if not ok then K.refused[move.machine.uid] = os.clock() return end
  local done, _, why = BA.plug(far.uid, move.to)
  if done then
    BA.note(string.format("%s moved off the wall onto the %s: the wall socket is free for the switch.", tostring(move.machine.title or "A machine"),
      tostring(move.to.owner:GetAttribute("Title") or "strip")))
  else
    BA.putDown()
    BA.note("Lead move: " .. tostring(why) .. ".")
  end
end
-- which device closes the gap for a machine with no spot (G.needSpot): its shop id, or nil
function K.deviceNeeded(W)
  local G = BA.rigs
  local runner = BA.runner
  local need = G and G.needSpot
  if not (need and runner and os.clock() - need.at < 30) then return nil end
  -- (one of that kind already here and not set up yet: that one first)
  local nets, powers = 0, 0
  for _, port in ipairs(W.ports) do
    if runner.usable(W, port) then
      if port.type == "Net" then nets += 1
      elseif port.type == "Power" then
        local room = runner.room(W, runner.circuitOfPort(W, port))
        if room >= (need.draw or 0) then powers += 1 end
      end
    end
  end
  if nets == 0 then return K.switchPossible(W) and "NetSwitch" or nil end
  if powers == 0 then
    for _, port in ipairs(K.splitterDrops(W)) do
      return port.type == "Power240" and "DryerSplitter" or "DropSplitter"
    end
    return nil
  end
  -- (both kinds free but never in reach of each other: a network switch beside the power, uplinked to the router)
  return K.switchPossible(W) and "NetSwitch" or nil
end
-- a switch could go somewhere: a free wall socket near a free router port, or one a lead move would free
function K.switchPossible(W)
  local runner = BA.runner
  for _, port in ipairs(W.ports) do
    if port.type == "Power" and not port.device and not port.rack and runner.usable(W, port) and K.routerPort(W, port.attachment.WorldPosition, 29) then
      return true
    end
  end
  return K.wallMove(W) ~= nil
end

-- ---------------------------------------------------------------- the jobs
local function want()
  local O = K.O
  local W = BA.W
  local G = BA.rigs
  local runner = BA.runner
  if not (O and W and W.lot and G and runner) then return nil end
  -- 1) a thing standing on a box (a node on its own box, a rack on a crate): lifted off, so the box can open
  if O.racks or O.devices then
    for uid, entry in pairs(G.covered or {}) do
      local box = W.byUid[uid]
      -- (a thing on a box, or a part or box on a loose part: lifted off and set down on clear floor. Never a node on
      -- its rack: a racked node's On names the rack it is in)
      local PARTS = { Motherboard = true, Cpu = true, Cooler = true, Ram = true, Gpu = true, Psu = true, Storage = true, Fan = true }
      local under = box and entry.kind ~= "Rack" and box.kind ~= "Rack" and not (entry.racked or type(entry.model:GetAttribute("Rail")) == "number")
        and entry.kind ~= "Case" and not entry.enclosed
        and ((box.kind == "Box" and entry.kind ~= "Box") or (PARTS[box.kind] and box.state == "Loose" and box.top and (PARTS[entry.kind] or entry.kind == "Box"))
          -- (a part or a box lying on a machine that stands on the floor: a node with one on it cannot be racked)
          or (box.kind == "Case" and box.top and type(box.model:GetAttribute("Rail")) ~= "number" and (PARTS[entry.kind] or entry.kind == "Box")))
      if under and entry.state == "Loose" and not refusedRecently(entry.uid, 30) and due("uncover." .. entry.uid, 5) then
        return { score = 50, name = "Lift " .. tostring(entry.title or "a thing") .. " off a box", run = function()
          if not BA.take(entry) then K.refused[entry.uid] = os.clock() return end
          local from = entry.pos or BA.pivotOf(entry.model)
          local spot = from and BA.floorSpot(from + Vector3.new(4, 0, 0), Vector3.new(3, 3, 3))
          if BA.putDown(spot and spot.Position or nil) then K.uncovered += 1 else K.refused[entry.uid] = os.clock() end
        end }
      end
    end
  end
  if O.racks then
    -- 2) a rack standing loose: rolled into the best free bay and bolted
    for _, rack in ipairs(W.racks) do
      if not rack.bolted and not rack.enclosed and (rack.state == "Loose" or rack.state == "Held") and not refusedRecently(rack.uid, 40) and due("bolt." .. rack.uid, 3) then
        local top = W.covered[rack.uid]
        local bay, spot, things = K.bayFor(W, rack)
        if bay and top then
          return { score = 56, name = "Lift " .. tostring(top.title or "a thing") .. " off a rack", run = function()
            local size = BA.layout and BA.layout.sizeOf(top.model) or Vector3.new(3, 3, 3)
            if not (BA.take(top) and BA.putDown(K.aside(W, size, rack.pos))) then K.refused[rack.uid] = os.clock() end
          end }
        elseif bay and things then
          return { score = 56, name = "Clear bay " .. bay.bay .. " for a rack", run = function() K.clearOut(W, things[1], bay) end }
        elseif bay then
          return { score = 56, name = "Bolt a rack into bay " .. bay.bay, run = function() K.bolt(W, rack, bay, spot) end }
        end
        K.limit = rack.liquid and "loop" or "bays"
      end
    end
    -- 3) a bolted rack with no power: its cord from the bay's drop or tap
    for _, rack in ipairs(W.racks) do
      if rack.bolted and not rack.pduLive and not refusedRecently(rack.uid .. "/cord", 20) and due("cord." .. rack.uid, 3) then
        return { score = 57, name = "Power rack " .. tostring(rack.bay), run = function() K.cordRack(W, rack) end }
      end
    end
    -- 3b) a liquid rack with no coolant: a hose from the coolant tap over its bay into its CoolIn
    for _, rack in ipairs(W.racks) do
      if rack.bolted and rack.liquid and W.used[rack.uid .. "/CoolIn"] == nil and not refusedRecently(rack.uid .. "/cool", 20) and due("cool." .. rack.uid, 3) then
        return { score = 57, name = "Plumb rack " .. tostring(rack.bay), run = function() K.plumbRack(W, rack) end }
      end
    end
    -- 4) a node at its full: onto a free rail of its kind (the rack with power, the fullest first)
    for _, machine in ipairs(W.machines) do
      if machine.server and not machine.racked and machine.state == "Loose" and not machine.enclosed and not W.covered[machine.uid] and not G.retired[machine.uid] and not refusedRecently(machine.uid, 20)
        and due("rack." .. machine.uid, 3) and K.nodeReady(W, machine) then
        local rack, rail = K.railFor(W, machine)
        if rack then
          return { score = 59, name = "Rack a node", run = function() K.rackNode(W, machine, rack, rail) end }
        end
      end
    end
    -- 4b) a node on a rail short of cards or RAM (on a rail only supplies and drives go in) while the parts that bring
    -- it to its full are here: taken off its rail (measured 2026-12-16: Take on a racked node from in front of its
    -- rack slides it out; its patch leads stay in the rack), finished on the floor by the fitter, racked again by 4).
    -- One node at a time, and never in a run's final stretch or test.
    local phase = BA.subject():GetAttribute("TrainPhase")
    if G.O and G.O.fit and phase ~= "Stretch" and phase ~= "Test" and due("refill", 3) then
      local busy = false
      for _, machine in ipairs(W.machines) do
        if machine.server and not machine.racked and machine.state ~= "Held" and not G.retired[machine.uid] and not G.standard(BA.machineOf(machine.model)).ok then busy = true end
      end
      if not busy then
        for _, machine in ipairs(W.machines) do
          if machine.server and machine.racked and not G.retired[machine.uid] and not refusedRecently(machine.uid .. "/off", 90) then
            local m = BA.machineOf(machine.model)
            local std = G.standard(m)
            local hotOnly = not std.boots and std.cards and std.ram and std.air and G.HOT_NEEDS[std.need or ""] == true
            if not std.ok and not hotOnly and K.canFinish(W, m) then
              return { score = 52, name = "Take " .. tostring(machine.title or "a node") .. " off its rail to finish it", run = function() K.unrack(W, machine) end }
            end
          end
        end
      end
    end
    -- 5) a rack with nodes and no uplink: its switch to the router
    for _, rack in ipairs(W.racks) do
      if rack.bolted and not rack.uplinked and next(rack.rails) ~= nil and not refusedRecently(rack.uid .. "/up", 20) and due("up." .. rack.uid, 3) then
        -- (above the wiring: four nodes wait on this one lead, and a port freed for it must not go to a tower first)
        return { score = 72, name = "Uplink rack " .. tostring(rack.bay), run = function() K.uplink(W, rack.model, rack.uid, { "Up1", "Up2" }) end }
      end
    end
  end
  if O.devices then
    -- 6) a device set up: carried within its cord's reach of its source, plugged in, a switch uplinked, an AC on
    for _, device in ipairs(W.devices) do
      local feed = device.feed
      if feed and device.state ~= "Held" and not refusedRecently(device.uid, 30) and due("device." .. device.uid, 3) then
        if feed.state ~= "Plugged" then
          local source = K.sourceForDevice(W, device)
          if source then
            return { score = 54, name = "Set up the " .. tostring(device.title or device.kind), run = function() K.setUp(W, device, source) end }
          end
          -- (a network switch with every wall socket taken: a tower's lead moved off the wall onto a strip or splitter)
          local move = device.kind == "NetSwitch" and K.wallMove(W)
          if move then
            return { score = 53, name = "Move a lead off the wall", run = function() K.doWallMove(W, move) end }
          end
        elseif device.kind == "NetSwitch" and not runner.uplinked(W, device) and not refusedRecently(device.uid .. "/up", 20) then
          return { score = 67, name = "Uplink the network switch", run = function() K.uplink(W, device.model, device.uid, { "Up" }) end }
        elseif device.model:GetAttribute("Switch") == false and (device.kind == "RoomAC" or device.kind == "BoxFan") then
          return { score = 66, name = "Switch the " .. tostring(device.title or device.kind) .. " on", run = function()
            local ok = BA.reach(device.pos, "PowerIntent", "Switch", device.uid)
            if ok then BA.note(tostring(device.title or device.kind) .. " switched on.") else K.refused[device.uid] = os.clock() end
          end }
        end
      end
    end
  end
  -- 7) buying a tool: the device a waiting machine needs, an AC when heat holds the best plan back (each checks that its
  -- own kind is not on its way: before 2026-12-18 nothing was bought while ANY order was, and the planner keeps orders
  -- going, so a switch or a splitter almost never came)
  if O.devices and G.O and G.O.buy and G.O.kinds.Tools and due("tools", 6) then
    local id = K.deviceNeeded(W)
    if id and not K.haveUnset(W, id) and BA.buyable(id) and BA.cash() >= BA.price(id) * 2 and BA.mayBuy(id) then
      return { score = 29, name = "Buy a " .. BA.name(id), run = function()
        if BA.buy(id, 1) then K.bought += 1 BA.note("Bought a " .. BA.name(id) .. ": " .. K.why(id) .. ".") end
      end }
    end
    local ac = K.acWanted(W)
    if ac then
      return { score = 27, name = "Buy a room AC", run = function()
        if BA.buy("RoomAC", 1) then
          K.bought += 1
          BA.note("Bought a room AC: heat held back " .. tostring(ac.label) .. ".")
          BA.toast("Bought", "A computer-room AC: 30 kW more cooling", "snowflake", "accent")
        end
      end }
    end
  end
  -- 8) a rack's cord or uplink lead it waits for (the same: only that lead must not be on its way already)
  if O.racks and G.O and G.O.buy and due("rackLeads", 8) then
    local coming = BA.coming()
    for id, missing in pairs(K.short) do
      if missing and BA.cable(id) and BA.spareLeads(W, id) > 0 then
        -- (one is here, lying free or in its box)
        K.short[id] = nil
      elseif missing and (coming[id] or 0) == 0 and BA.buyable(id) and BA.cash() >= BA.price(id) and BA.mayBuy(id) then
        return { score = 31, name = "Buy a " .. BA.name(id), run = function()
          if BA.buy(id, 1) then K.short[id] = nil BA.note("Bought a " .. BA.name(id) .. ".") end
        end }
      end
    end
  end
  -- 8b) an old case (a Stanza Mini or Mid once the Lattice 6 is for sale) taken apart for the best design: its best
  -- parts go into open frames, the rest and the case are sold. One at a time, never in a run's final stretch or test.
  if O.retire and BA.may("Sell") and due("old", 4) then
    local phase = BA.subject():GetAttribute("TrainPhase")
    if phase ~= "Stretch" and phase ~= "Test" and os.clock() - (G.lastRetireAt or -math.huge) > 12 then
      local victim, why = K.oldWanted(W)
      if victim then
        return { score = 27, name = "Take the old " .. tostring(victim.title or "case") .. " apart", run = function()
          G.lastRetireAt = os.clock()
          K.retire(W, victim, { label = "open frames" }, why)
        end }
      end
    end
  end
  -- 8c) an old rack (air nodes once liquid ones run) sold whole: its bay goes to a rack of the best nodes
  if O.retire and BA.may("Sell") and due("oldRack", 5) then
    local phase = BA.subject():GetAttribute("TrainPhase")
    if phase ~= "Stretch" and phase ~= "Test" and os.clock() - (K.lastRackSold or -math.huge) > 20 then
      local rack, why = K.oldRack(W)
      if rack and not refusedRecently(rack.uid .. "/sell", 120) then
        return { score = 28, name = "Sell the old rack " .. tostring(rack.bay or ""), run = function()
          K.lastRackSold = os.clock()
          K.sellRack(W, rack, why)
        end }
      end
    end
  end
  -- 9) retiring: heat or the room holds back a plan worth far more per watt than the weakest machine standing; a
  -- splitter left with nothing on it gives its drop back to the racks
  if O.retire and O.devices and BA.may("Sell") and due("idleDevice", 6) then
    local device = K.idleDevice(W)
    if device and not refusedRecently(device.uid, 120) then
      return { score = 26, name = "Sell an idle " .. tostring(device.title or device.kind), run = function() K.sellDevice(W, device) end }
    end
  end
  if O.retire and BA.may("Sell") and due("leftover", 5) then
    local machine = K.leftover(W)
    if machine then
      return { score = 26, name = "Sell a retired " .. tostring(machine.title or "machine"), run = function()
        G.retire(machine.uid)
        -- (anything still in it comes out first, then the case)
        local fresh = BA.scan()
        for _, socket in ipairs(BA.sockets(BA.machineOf(machine.model))) do
          local part = socket.Part and fresh.byUid[socket.Part.Uid]
          if part then
            part.pos = part.pos or machine.pos
            if BA.take(part) then G.swapped[part.uid] = true BA.putDown(machine.pos + Vector3.new(0, 0, 5)) end
          end
        end
        if K.sellCase(BA.scan(), machine) then
          BA.note(string.format("Sold the retired %s's case.", tostring(machine.title or "machine")))
        else
          K.refused[machine.uid .. "/sell"] = os.clock()
        end
      end }
    end
  end
  if O.retire and BA.may("Sell") and due("retire", 4) then
    local victim, plan = K.retireWanted(W)
    if victim then
      return { score = 26, name = "Retire " .. tostring(victim.title or "a machine"), run = function() K.retire(W, victim, plan) end }
    end
  end
  return nil
end
-- a device of that kind already on the lot and not set up yet (or on its way)
function K.haveUnset(W, id)
  if (BA.coming()[id] or 0) > 0 then return true end
  for _, box in ipairs(W.leadBoxes) do
    if box.contains == id then return true end
  end
  for _, device in ipairs(W.devices) do
    -- (a network switch is set up only once its Up port is linked to the router too)
    local unset = not (device.feed and device.feed.state == "Plugged")
      or (device.kind == "NetSwitch" and BA.runner and not BA.runner.uplinked(W, device))
    if device.kind == id and unset then return true end
  end
  return false
end
-- leads of a shop id lying free (in nobody's port at either end) or still in a box
function K.spareCount(W, id) return BA.spareLeads(W, id) end
function K.why(id)
  if id == "NetSwitch" then return "four more network ports" end
  if id == "DropSplitter" then return "a rack drop made into four sockets" end
  if id == "DryerSplitter" then return "the dryer outlet made into four sockets" end
  if id == "PowerStrip" then return "six more sockets" end
  return "more room"
end

-- ---------------------------------------------------------------- doing it
-- A node is ready for its rail only at its full: every card slot filled, RAM for its cards, air for its draw (Rigs
-- standard). Only a supply, its spare or a drive may still be missing: those go in on the rail (hot-swap bays). No
-- timeout: a node racked short stays short (cards and RAM cannot go in on a rail), the way 17 of the alt's 32 did.
function K.nodeReady(W, machine)
  local G = BA.rigs
  local m = BA.machineOf(machine.model)
  local std = G.standard(m)
  if not std.ok then
    local hotOnly = not std.boots and std.cards and std.ram and std.air and G.HOT_NEEDS[std.need or ""] == true
    if not hotOnly then return false end
  end
  -- A cosmetic node stays on the floor until its queued RAM and drives have been fitted.
  local cosmetic = G.cosmetic
  if cosmetic and cosmetic.target == machine.uid and G.O and G.O.cosmeticFill
    and os.clock() - cosmetic.since < 300 and next(G.cosmeticNeeds(m)) then return false end
  -- (a part on hand it would still take: that first)
  local fit = G.bestFit(W)
  if fit and fit.machine.uid == machine.uid then return false end
  return true
end
-- a free rail for a node: on a bolted rack of its kind (a liquid node on a liquid rack, an air node on an air rack), the
-- one with power first, then the fullest; its drop must have room
function K.railFor(W, machine, onlyBay)
  local runner = BA.runner
  local _, draw = BA.rate(BA.machineOf(machine.model))
  local best, bestRail, bestScore
  for _, rack in ipairs(W.racks) do
    if rack.bolted and (not onlyBay or rack.bay == onlyBay) and (rack.liquid == true) == (machine.liquid == true) then
      local used, free = 0, nil
      local cosmetic = BA.rigs and BA.rigs.cosmetic
      for rail = 1, rack.railCount do
        local reserved = cosmetic and cosmetic.target and cosmetic.rackUid == rack.uid and cosmetic.rail == rail
        if rack.rails[rail] then used += 1
        elseif not reserved or cosmetic.target == machine.uid then
          if not free or reserved then free = rail end
        end
      end
      if free then
        local room = rack.circuit and runner.room(W, rack.circuit) or 10800 * runner.SHARE
        if room >= draw then
          -- (power first, then network: a node on a rack with no uplink earns nothing)
          local ownRail = cosmetic and cosmetic.target == machine.uid and cosmetic.rackUid == rack.uid and cosmetic.rail == free
          local score = (ownRail and 1000 or 0) + (rack.pduLive and 100 or 0) + (rack.uplinked and 50 or 0) + used
          if not best or score > bestScore then best, bestRail, bestScore = rack, free, score end
        end
      end
    end
  end
  return best, bestRail
end
-- Do the parts lying on the lot now bring this node to its full (every card slot, RAM, air)? Only loose parts count:
-- a node comes off its rail only when it can go back on full at once.
function K.canFinish(W, m)
  local G = BA.rigs
  if not (G and m) then return false end
  local onHand = {}
  for _, part in ipairs(W.loose) do
    if part.state == "Loose" and part.id then onHand[part.id] = (onHand[part.id] or 0) + 1 end
  end
  -- (and what is still in the open packs: each part comes up as the one before it goes)
  for id, count in pairs(BA.packed(W, true)) do onHand[id] = (onHand[id] or 0) + count end
  local plan = { machine = m, cost = 0, buys = {}, stock = onHand, used = {}, out = {}, added = {} }
  -- (a tower card in a rack-card slot comes out too)
  for _, socket in ipairs(BA.sockets(m)) do
    if socket.Kind == "Gpu" and G.wrongCard(socket) then plan.machine = BA.without(plan.machine, socket.Path) or plan.machine end
  end
  local path
  for _, socket in ipairs(BA.sockets(plan.machine)) do
    if socket.Kind == "Gpu" and not socket.Part then path = socket.Path break end
  end
  if path then
    local cards = {}
    for id, count in pairs(onHand) do
      local row = BA.row(id)
      if row and row.Kind == "Gpu" and count > 0 then cards[#cards + 1] = id end
    end
    local card = G.strongestCard(plan.machine, onHand, cards)
    if not card then return false end
    G.fillCards(plan, card)
  end
  G.supportOnHand(plan)
  return next(plan.buys) == nil and G.standard(plan.machine).ok
end
-- Takes a node off its rail (stood in front of its rack, as the game's own hands do) and sets it down on the floor
-- in front of the rack, clear of the aisle.
function K.unrack(W, machine)
  local front
  for _, bay in ipairs(K.bays(W)) do
    if bay.bay == machine.bay then front = bay.front end
  end
  local at = machine.pos or BA.pivotOf(machine.model)
  local why
  for _, gap in ipairs({ 3, 4, 2.2 }) do
    K.standBy(at, front or Vector3.new(0, 0, -1), gap)
    local ok, reason = BA.call("PartIntent", "Take", machine.uid)
    if ok then
      K.unracked += 1
      BA.note(string.format("%s off rail %s of rack %s, to be finished.", tostring(machine.title or "Node"), tostring(machine.rail), tostring(machine.bay)))
      local spot = at + (front or Vector3.new(0, 0, -1)) * 8
      BA.putDown(spot)
      return
    end
    why = reason
    if reason ~= "TooFar" then break end
  end
  K.refused[machine.uid .. "/off"] = os.clock()
  BA.note("Node not taken off its rail: " .. tostring(why) .. ".")
end
-- A coolant hose from the coolant tap over a liquid rack's bay into the rack's CoolIn. A hose already in at one end is
-- finished; else a free one, one out of its box, or the shop is told. No tap over the bay: its pod has no liquid loop yet,
-- which is the electrician's (K.loopPod, the extra part orders it).
function K.plumbRack(W, rack)
  local key = rack.uid .. "/cool"
  local function wait(why)
    K.refused[key] = os.clock()
    if why then BA.note("Coolant hose, rack " .. tostring(rack.bay) .. ": " .. tostring(why) .. ".") end
  end
  local bay
  for _, entry in ipairs(K.bays(W)) do
    if entry.bay == rack.bay then bay = entry end
  end
  local tap = bay and K.coolTapOf(W, bay)
  local inlet = portOn(W, rack.model, "CoolIn")
  if not inlet then return wait("it has no coolant inlet") end
  if not tap then return wait("no coolant tap over its bay yet") end
  local runner = BA.runner
  local function done()
    K.plumbed += 1
    BA.note("Rack " .. tostring(rack.bay) .. " plumbed in.")
  end
  -- (a hose already in the rack with its other end loose: that end into the tap)
  local plug, far = runner.leadAt(W, { uid = rack.uid }, "CoolIn")
  if plug and far and far.state ~= "Plugged" then
    if not BA.take({ uid = far.uid, pos = far.pos, model = far.model, plug = far }) then return wait() end
    local ok, _, why = BA.plug(far.uid, tap)
    if ok then return done() end
    BA.putDown()
    return wait(why)
  end
  if plug then return wait() end
  -- (a hose already in the tap with its other end loose: that end into the rack; one that leads elsewhere out of the way)
  if W.used[tap.key .. "/" .. tap.id] then
    local ok, why = K.finishLead(W, tap, inlet)
    if ok then return done() end
    if why ~= "none" then return wait(why) end
    K.evict(W, tap)
    W = BA.scan(W.lot)
    tap, inlet = K.coolTapOf(W, bay) or tap, portOn(W, rack.model, "CoolIn") or inlet
    if W.used[tap.key .. "/" .. tap.id] then return wait("its tap is taken and would not come free") end
  end
  local ok, why = K.connectId(W, "CoolantHose", inlet, tap)
  if ok then return done() end
  if why == "nolead" then
    BA.noJudge = true
    later("cool." .. rack.uid, 10)
    return
  end
  wait(why)
end
-- The pod whose liquid loop a bolted or waiting liquid rack needs (its coolant tap is not live), or nil
function K.loopPod(W)
  for _, rack in ipairs(W.racks) do
    if rack.bolted and rack.liquid then
      for _, bay in ipairs(K.bays(W)) do
        if bay.bay == rack.bay and not K.loopLive(W, bay) then return tonumber(bay.part:GetAttribute("Pod")) or 1 end
      end
    end
  end
  -- Liquid racks cannot be bolted until a pod loop is live, so also inspect racks waiting on the floor.
  local waiting = false
  for _, rack in ipairs(W.racks) do
    if rack.liquid and not rack.bolted and not rack.enclosed and (rack.state == "Loose" or rack.state == "Held") then waiting = true break end
  end
  if not waiting then return nil end
  local pod
  for _, bay in ipairs(K.bays(W)) do
    if bay.live and K.bayOk(bay.bay) and not K.rackIn(W, bay.bay) then
      local drop = K.dropOf(W, bay)
      local plug = drop and W.used[drop.key .. "/" .. drop.id]
      if drop and (plug == nil or (plug.cable and plug.cable.id == "RackCord")) then
        if K.loopLive(W, bay) then return nil end
        local number = tonumber(bay.part:GetAttribute("Pod"))
        if number and (not pod or number < pod) then pod = number end
      end
    end
  end
  return pod
end
-- Rolls a rack into a bay: taken, the body stood in front of the bay, set down on the bay's own frame (it bolts). Refused
-- there ("Obstructed", "BayTaken", "NoBay"): that bay is left alone a while and, the rack still in the hands, the next one is
-- tried. Before 2026-12-19 it asked for the same bay again every 40 s for ever.
function K.bolt(W, rack, bay, spot, strict)
  if rack.state ~= "Held" and not BA.take(rack) then
    K.refused[rack.uid] = os.clock()
    BA.note("The rack would not roll.")
    return false
  end
  local size = BA.layout and BA.layout.sizeOf(rack.model) or Vector3.new(4.2, 6.4, 4)
  for _ = 1, 4 do
    if not (bay and spot) then break end
    local why
    for _, gap in ipairs({ 4, 3, 5 }) do
      K.standBy(spot.CFrame.Position, bay.front, gap)
      local ok, reason, text = BA.call("PartIntent", "PutDown", rack.uid, spot.CFrame, nil)
      if ok then
        K.bolted += 1
        K.bayBad[bay.bay] = nil
        BA.note(string.format("Rack bolted into bay %s.", tostring(bay.bay)))
        return true
      end
      why = text or reason
      if reason ~= "TooFar" then break end
    end
    K.badBay(bay.bay)
    local fresh = BA.scan(W.lot)
    local things, other = K.inTheWay(fresh, spot.CFrame, size, rack)
    local blocker = things[1] and tostring(things[1].title or things[1].kind) or other
    BA.note(string.format("Bay %s would not take the rack: %s%s%s.", tostring(bay.bay), tostring(why), blocker and (" (" .. blocker .. ")") or "", strict and "" or "; trying another bay"))
    if strict then break end
    local clearFirst
    bay, spot, clearFirst = K.bayFor(fresh, fresh.byUid[rack.uid] or rack)
    if clearFirst then break end
  end
  -- (no bay now: the rack out of the aisles, so it stands in nobody's way)
  K.refused[rack.uid] = os.clock()
  BA.putDown(K.aside(BA.scan(W.lot), size, nil))
  return false
end
-- A rack cord from the bay's drop into the rack's PDU. A cord already hanging from the drop is used; a splitter's cord in
-- the drop comes out (the rack is worth far more than what hangs off the splitter).
function K.cordRack(W, rack)
  local key = rack.uid .. "/cord"
  local function wait(why)
    K.refused[key] = os.clock()
    if why then BA.note("Rack cord, rack " .. tostring(rack.bay) .. ": " .. tostring(why) .. ".") end
  end
  local bay
  for _, entry in ipairs(K.bays(W)) do
    if entry.bay == rack.bay then bay = entry end
  end
  local drop = bay and K.dropOf(W, bay)
  local inlet = portOn(W, rack.model, "PduIn")
  if not inlet then return wait("it has no power inlet") end
  if not drop then return wait("no power over its bay yet") end
  local runner = BA.runner
  local function done()
    K.corded += 1
    BA.note("Rack " .. tostring(rack.bay) .. " has power.")
  end
  -- (a cord already in the PDU with its other end loose: that end into the drop)
  local plug, far = runner.leadAt(W, { uid = rack.uid }, "PduIn")
  if plug and far and far.state ~= "Plugged" then
    if not BA.take({ uid = far.uid, pos = far.pos, model = far.model, plug = far }) then return wait() end
    local ok, _, why = BA.plug(far.uid, drop)
    if ok then return done() end
    BA.putDown()
    return wait(why)
  end
  -- (in at both ends and still dead: out, then in again. A breaker that is off is the run part's)
  if plug and far then
    local circuit = runner.circuit(W, drop.circuit)
    if circuit and (not circuit.on or not circuit.live) then return wait() end
    BA.reach(far.pos or rack.pos, far.intent or "PowerIntent", "Unplug", far.uid)
    BA.putDown()
    return wait("plugged in but dead, plugging it in again")
  end
  if W.used[drop.key .. "/" .. drop.id] then
    local ok, why = K.finishLead(W, drop, inlet)
    if ok then return done() end
    if why ~= "none" then return wait(why) end
    -- (taken by something else: out, and the rack's cord goes in at once. Left for the next round, a splitter plugged itself
    -- into the same tap again in between, 2026-12-19)
    K.evict(W, drop)
    W = BA.scan(W.lot)
    drop, inlet = K.dropOf(W, bay) or drop, portOn(W, rack.model, "PduIn") or inlet
    if W.used[drop.key .. "/" .. drop.id] then return wait("its tap is taken and would not come free") end
  end
  local ok, why = K.connectId(W, "RackCord", inlet, drop)
  if ok then return done() end
  if why == "nolead" then
    BA.noJudge = true
    later("cord." .. rack.uid, 10)
    return
  end
  wait(why)
end
-- A node slid onto a rack's rail: taken, the body stood in front of the rack.
function K.rackNode(W, machine, rack, rail)
  if not BA.take(machine) then K.refused[machine.uid] = os.clock() return end
  local front
  for _, bay in ipairs(K.bays(W)) do
    if bay.bay == rack.bay then front = bay.front end
  end
  local at = rack.pos or BA.pivotOf(rack.model)
  local why
  for _, gap in ipairs({ 4.5, 3.5, 5.5 }) do
    K.standBy(at, front or Vector3.new(0, 0, -1), gap)
    local ok, value, text = BA.call("PartIntent", "Rack", machine.uid, rack.uid, rail)
    if ok then
      K.racked += 1
      BA.note(string.format("%s on rail %d of rack %s.", tostring(machine.title or "Node"), tonumber(value) or rail, tostring(rack.bay)))
      return
    end
    why = text or value
    if value ~= "TooFar" then break end
  end
  K.refused[machine.uid] = os.clock()
  BA.note("Node not racked: " .. tostring(why) .. ".")
  BA.putDown()
end
-- the router's own ports and the pods' network boxes: what a switch may uplink into
local function netRoot(port)
  return port ~= nil and port.type == "Net" and port.role == "Source" and not port.rack and not port.device and port.owner:GetAttribute("HostKind") ~= "Machine"
end
-- A network lead in a router port with its other end loose, long enough to reach `at` from there: its loose end, or nil.
-- (Measured 2026-12-19 on a full small warehouse: router ports 7 and 8 each held one such lead; the last two racks, eight
-- nodes, had no network for it, and the old uplink only looked for free ports.)
function K.danglingUplink(W, at)
  local best, bestDistance
  for _, cable in ipairs(W.cables) do
    if cable.type == "Net" and not cable.device and not cable.fixed then
      local port, loose
      for _, plugEnd in ipairs(cable.ends) do
        if plugEnd.state == "Plugged" then
          local found = plugEnd.port and BA.runner.portOf(W, plugEnd.port)
          if netRoot(found) then port = found end
        else
          loose = plugEnd
        end
      end
      if port and loose then
        local distance = (port.attachment.WorldPosition - at).Magnitude
        if distance <= cable.length - 0.5 and (not best or distance < bestDistance) then best, bestDistance = loose, distance end
      end
    end
  end
  return best
end
-- The lead to pull out of a router port for a rack with nodes and no uplink when every port is taken: one that is loose at
-- its other end, a rack's second uplink, the uplink of a rack with no nodes or of a network switch nothing hangs off, then a
-- tower's or a frame's (it can go on a rack's spare ports), then a network switch's. The plug in the router, and what it is.
function K.routerSpare(W, rackUid)
  local best, bestRank, bestWhat
  local runner = BA.runner
  for _, plug in ipairs(W.plugs) do
    local port = plug.state == "Plugged" and plug.port and runner.portOf(W, plug.port)
    if port and netRoot(port) then
      local far
      for _, other in ipairs(plug.cable.ends) do
        if other ~= plug then far = other end
      end
      local rank, what = nil, nil
      local host = far and far.state == "Plugged" and far.port and string.match(far.port, "^([^/]+)/")
      local entry = host and W.byUid[host]
      if not host then rank, what = 1, "a lead going nowhere"
      elseif entry and entry.kind == "Rack" and host ~= rackUid then
        if next(entry.rails) == nil then rank, what = 3, "an empty rack's uplink"
        else
          for _, id in ipairs({ "Up1", "Up2" }) do
            local second = W.used[host .. "/" .. id]
            if second and second.cable ~= plug.cable then
              for _, other in ipairs(second.cable.ends) do
                if other ~= second and other.state == "Plugged" then rank, what = 2, "a rack's second uplink" end
              end
            end
          end
        end
      elseif entry and entry.device then
        local used = false
        for _, other in ipairs(W.ports) do
          if other.key == host and other.role == "Source" and W.used[other.key .. "/" .. other.id] then used = true end
        end
        rank, what = used and 6 or 4, "the network switch"
      elseif entry and entry.model:GetAttribute("HostKind") == "Machine" then
        rank, what = 5, tostring(entry.title or "a tower")
      end
      if rank and (not best or rank < bestRank) then best, bestRank, bestWhat = plug, rank, what end
    end
  end
  return best, bestWhat
end
-- A switch's uplink (a rack's Up1/Up2, a network switch's Up) to the router, or to its pod's network box: a lead already in
-- it first; one hanging from the router; a free lead and a free port; for a rack with every port taken, the port of
-- whatever needs it least.
function K.uplink(W, owner, uid, inlets)
  local runner = BA.runner
  local key = uid .. "/up"
  local function done()
    K.uplinked += 1
    K.refused[key] = nil
    BA.note("Uplinked to the router.")
  end
  local function wait(why, needed)
    K.refused[key] = os.clock()
    if why then BA.note("Uplink: " .. tostring(why) .. ".") end
    return false, why, needed
  end
  for pass = 1, 2 do
    local sink, stuck
    for _, id in ipairs(inlets) do
      local port = portOn(W, owner, id)
      local plug, far
      if port then plug, far = runner.leadAt(W, { uid = uid }, id) end
      if port and plug and far and far.state == "Plugged" then
        -- (in at both ends and still not uplinked: it went into something that is not the router. Out, then afresh)
        stuck = far
      elseif port and plug and far then
        local router = K.routerPort(W, port.attachment.WorldPosition, plug.cable.length)
        if router then
          if not BA.take({ uid = far.uid, pos = far.pos, model = far.model, plug = far }) then return wait() end
          local ok, _, why = BA.plug(far.uid, router)
          if ok then return done() end
          BA.putDown()
          return wait(why)
        end
        -- (too short for any free port, or none is free: out of the inlet, a longer one or a freed port serves it)
        BA.reach(plug.pos or port.attachment.WorldPosition, plug.intent or "PowerIntent", "Unplug", plug.uid)
        BA.putDown()
        sink = sink or port
      elseif port and not plug then
        sink = sink or port
      end
    end
    if stuck then
      BA.reach(stuck.pos, stuck.intent or "PowerIntent", "Unplug", stuck.uid)
      BA.putDown()
      return wait("the lead did not lead to the router, doing it again")
    end
    if not sink then return wait() end
    W = BA.scan(W.lot)
    sink = portOn(W, owner, sink.id) or sink
    local at = sink.attachment.WorldPosition
    local hanging = K.danglingUplink(W, at)
    if hanging then
      if not BA.take({ uid = hanging.uid, pos = hanging.pos, model = hanging.model, plug = hanging }) then return wait() end
      local ok, _, why = BA.plug(hanging.uid, sink)
      if ok then return done() end
      BA.putDown()
      return wait(why)
    end
    local _, distance = K.routerPort(W, at, 24)
    if distance then
      local best, bestRouter
      for _, cable in ipairs(W.cables) do
        if cable.type == "Net" and not cable.device and not cable.fixed then
          local loose = cable.ends[1] ~= nil
          for _, plugEnd in ipairs(cable.ends) do
            if plugEnd.state == "Plugged" then loose = false end
          end
          if loose then
            local router = K.routerPort(W, at, cable.length)
            if router and (not best or cable.length < best.length) then best, bestRouter = cable, router end
          end
        end
      end
      local ok, why
      if best then
        ok, why = K.connect(best, sink, bestRouter)
      else
        for _, id in ipairs({ "PatchNet", "NetLead", "NetLeadLong" }) do
          local row = BA.cable(id)
          local router = K.routerPort(W, at, tonumber(row and row.Length) or 0)
          if router and BA.spareLeads(W, id) > 0 then
            ok, why = K.connectId(W, id, sink, router)
            break
          end
        end
        if ok == nil then
          local needed = distance <= 11 and "NetLead" or "NetLeadLong"
          K.short[needed] = true
          BA.noJudge = true
          return wait("missing reachable cable " .. needed, needed)
        end
      end
      if ok then return done() end
      return wait(why)
    end
    -- (no free port in reach: for a rack, the one that is needed least is freed, then it goes round once more)
    local rack = W.byUid[uid]
    if pass == 2 or not (rack and rack.kind == "Rack") then return wait("no free router port in reach") end
    local spare, what = K.routerSpare(W, uid)
    if not spare then return wait("every router port serves a rack") end
    local ok = BA.reach(spare.pos, spare.intent or "PowerIntent", "Unplug", spare.uid)
    BA.putDown()
    if not ok then return wait() end
    K.freed += 1
    BA.note("Freed a router port from " .. tostring(what) .. " for rack " .. tostring(rack.bay) .. ".")
    W = BA.scan(W.lot)
  end
end
-- A device carried within its cord's reach of its source (an AC onto its pad), then its cord plugged in.
function K.setUp(W, device, source)
  local feed = device.feed
  local length = feed.cable and feed.cable.length or 6
  local at = source.attachment.WorldPosition
  local here = device.pos or BA.pivotOf(device.model)
  if device.kind == "RoomAC" then
    if not K.padAC(W, device) then K.refused[device.uid] = os.clock() return end
  elseif not here or (here - at).Magnitude > length - 2 then
    -- (toward the rig shelves where the building has them: the machines its sockets feed stand there)
    local toward = BA.layout and BA.layout.spotCentre and BA.layout.spotCentre(W) or BA.roomMiddle()
    local spot = K.deviceSpot(W, source, length, device.model:GetExtentsSize(), toward)
    if not spot then
      K.refused[device.uid] = os.clock()
      BA.note(tostring(device.title or device.kind) .. ": no clear floor in its cord's reach.")
      return
    end
    if not BA.take(device) then K.refused[device.uid] = os.clock() return end
    -- (set square to the building, on the exact spot; the game's own hands only if that is refused)
    local layout = BA.layout
    local F = layout and layout.frame(W.lot)
    local placed = false
    if F then
      local size = layout.sizeOf(device.model)
      local at = Vector3.new(spot.Position.X, F.floorY + size.Y / 2 + 0.02, spot.Position.Z)
      local held = BA.scan().held[1]
      if held then
        held.intent = held.intent or "PowerIntent"
        placed = layout.putAt(held, CFrame.new(at) * F.frame.Rotation, size)
      end
    end
    if not placed and not BA.putDown(spot.Position) then K.refused[device.uid] = os.clock() return end
    K.placed += 1
    task.wait(0.2)
  end
  local fresh = BA.scan()
  local entry = fresh.byUid[device.uid]
  local plugEnd = entry and entry.feed
  if not plugEnd then return end
  if (plugEnd.pos - at).Magnitude > length + 4 then
    K.refused[device.uid] = os.clock()
    return
  end
  if not BA.take({ uid = plugEnd.uid, pos = plugEnd.pos, model = plugEnd.model, plug = plugEnd }) then K.refused[device.uid] = os.clock() return end
  local ok, _, why = BA.plug(plugEnd.uid, source)
  if ok then
    K.plugged += 1
    BA.note(string.format("%s plugged into %s.", tostring(device.title or device.kind), tostring(source.owner:GetAttribute("Title") or source.key)))
  else
    BA.putDown()
    K.refused[device.uid] = os.clock()
    BA.note(tostring(device.title or device.kind) .. ": " .. tostring(why) .. ".")
  end
end
-- The room AC rolled onto a free cooling pad (RackView.PadFor gives the pad's frame).
function K.padAC(W, device)
  local lot = W.lot
  local building = lot and lot:FindFirstChild("Building")
  local pads = building and building:FindFirstChild("CoolingPads")
  local view = BA.controller("RackView")
  if not (pads and view) then return false end
  local taken = {}
  for _, other in ipairs(W.devices) do
    if other ~= device and other.kind == "RoomAC" and other.pos then taken[#taken + 1] = other.pos end
  end
  local size = device.model:GetExtentsSize()
  for _, pad in ipairs(pads:GetChildren()) do
    if pad:IsA("Attachment") then
      local free = true
      for _, pos in ipairs(taken) do
        if Vector3.new(pos.X - pad.WorldPosition.X, 0, pos.Z - pad.WorldPosition.Z).Magnitude < 2 then free = false end
      end
      local here = device.pos
      if here and Vector3.new(here.X - pad.WorldPosition.X, 0, here.Z - pad.WorldPosition.Z).Magnitude < 1 then return true end
      if free then
        local spot = BA.ask(view.PadFor, device.model, CFrame.new(pad.WorldPosition), size)
        if typeof(spot) == "CFrame" then
          if device.state ~= "Held" and not BA.take(device) then return false end
          local look = spot.LookVector
          K.standBy(spot.Position, Vector3.new(look.X, 0, look.Z).Magnitude > 0.1 and Vector3.new(look.X, 0, look.Z).Unit or Vector3.new(0, 0, 1), 4)
          local ok, why = BA.call("PowerIntent", "PutDown", device.uid, spot, nil)
          if ok then K.placed += 1 BA.note("Room AC rolled onto its pad.") return true end
          BA.note("Room AC: " .. tostring(why) .. ".")
          BA.putDown()
          return false
        end
      end
    end
  end
  return false
end

-- ---------------------------------------------------------------- heat: an AC, or retiring the weakest
-- An AC is worth buying when heat holds back a plan, an HVAC socket and a pad are free, and the cash covers it with
-- the plan still in sight.
function K.acWanted(W)
  local G = BA.rigs
  local plan = G and G.heatBlocked
  if not plan or not BA.buyable("RoomAC") then return nil end
  if (BA.coming().RoomAC or 0) > 0 then return nil end
  for _, device in ipairs(W.devices) do
    if device.kind == "RoomAC" and not G.deviceOn(device) then return nil end
  end
  local socket
  for _, port in ipairs(W.ports) do
    if port.role == "Source" and W.used[port.key .. "/" .. port.id] == nil and string.find(tostring(port.owner:GetAttribute("Title") or ""), "HVAC") then socket = port end
  end
  if not socket then return nil end
  local runner = BA.runner
  local room = runner.room(W, socket.circuit)
  local heat = BA.bal("Heat")
  local row = heat and heat.Cooling and heat.Cooling.RoomAC
  if room < (tonumber(row and row.Draws) or 9000) then return nil end
  if BA.cash() < BA.price("RoomAC") * 1.2 then return nil end
  return plan
end
-- a machine first seen less than ten minutes ago (by this hub: a reload starts the count again)
K.seen = {}
function K.young(machine)
  local at = K.seen[machine.uid]
  if not at then
    at = os.clock()
    K.seen[machine.uid] = at
  end
  return os.clock() - at < 600
end
-- The old case to take apart now (G.oldMachine), the weakest first, and why; nil while none should go yet. It goes
-- when it pays: it earns nothing (a bare case, one that does not boot); a machine of the best design here would buy a
-- part it holds; heat or the room holds back a plan of the best parts; or the cash covers the next new machine of the
-- best design (an open frame), with what the old one gives back counted in.
function K.oldWanted(W)
  local G = BA.rigs
  if not (G and G.bestMode()) then return nil end
  local olds = {}
  for _, machine in ipairs(W.machines) do
    if machine.placed and machine.state ~= "Held" and not G.retired[machine.uid] and G.oldMachine(machine) and not BA.locked(machine) then
      olds[#olds + 1] = { machine = machine, tf = (BA.rate(BA.machineOf(machine.model))) or 0 }
    end
  end
  if #olds == 0 then return nil end
  table.sort(olds, function(a, b) return a.tf < b.tf end)
  local weakest = olds[1].machine
  if olds[1].tf <= 0 then return weakest, "earns nothing" end
  -- (a part a best-design machine would otherwise buy)
  local stock = G.stock(W)
  local needs = {}
  for _, machine in ipairs(W.machines) do
    if machine.placed and not machine.server and not G.retired[machine.uid] and not G.oldMachine(machine) then
      local m = BA.machineOf(machine.model)
      local plan = m and G.target(m, stock, true)
      for id, count in pairs(plan and plan.buys or {}) do needs[id] = (needs[id] or 0) + count end
    end
  end
  for _, entry in ipairs(olds) do
    for _, socket in ipairs(BA.sockets(BA.machineOf(entry.machine.model))) do
      if socket.Part and (needs[socket.Part.Id] or 0) > 0 then return entry.machine, "its parts for an open frame" end
    end
  end
  if G.heatBlocked then return weakest, "heat" end
  if G.roomBlocked and not G.roomBlocked.server then return weakest, "room" end
  local ahead = G.frameAhead
  if ahead and ahead.cost <= G.budget(G.O) then return weakest, "an open frame" end
  return nil
end
-- The old rack to sell now, and why; nil while it earns its place. Old: every node in it is of a design the best one makes
-- twice as much as (G.oldNode), or it is empty and takes only such. The weakest first:
--   an empty one at once (nothing that goes in it is bought any more);
--   when the best nodes are held back by bays, watts or heat and the cash for one is there: its bay is worth eight times more;
--   when it is under 4 % of the farm: it only holds a bay, watts and a router port.
-- Never one with a crate's exclusive card or a locked part in it.
function K.oldRack(W)
  local G = BA.rigs
  if not (G and G.bestMode()) then return nil end
  local best, _, liquid = G.bestNode()
  if not best or (liquid and not K.anyLoop(W)) then return nil end
  local total = 0
  for _, machine in ipairs(W.machines) do total += machine.tf or 0 end
  local pick, pickTf
  for _, rack in ipairs(W.racks) do
    if not rack.enclosed and rack.state ~= "Held" and (rack.liquid == true) ~= liquid and not BA.locked(rack) and K.waitingNodes(W, rack.liquid) == 0 then
      local old, tf = true, 0
      for _, node in pairs(rack.rails) do
        if not G.oldNode(node.id, W) or BA.locked(node) then old = false end
        for _, socket in ipairs(BA.sockets(BA.machineOf(node.model))) do
          local part = socket.Part
          if part and ((BA.row(part.Id) or {}).Exclusive or BA.locked(W.byUid[part.Uid])) then old = false end
        end
        tf += node.tf or 0
      end
      if old and (not pick or tf < pickTf) then pick, pickTf = rack, tf end
    end
  end
  if not pick then return nil end
  if next(pick.rails) == nil then return pick, "empty, and nothing goes in it any more" end
  -- (the best nodes must be running here first: the old ones pay for them until then)
  local running = false
  for _, machine in ipairs(W.machines) do
    if machine.server and machine.running and not G.oldNode(machine.id, W) then running = true end
  end
  if not running then return nil end
  for _, plan in ipairs({ G.bayBlocked or false, G.roomBlocked or false, G.heatBlocked or false }) do
    if plan and plan.server and not plan.lesser and plan.cost <= G.budget(G.O) then return pick, "its bay for the best nodes" end
  end
  if pickTf < total * 0.04 then return pick, "under 4% of the farm" end
  return nil
end
-- Sells a rack whole: its nodes switched off, then ShopIntent "Sell" on the rack takes it, the nodes, their parts and the
-- leads to the room (Shared.Core.SellList.Wholes; "Switch its nodes off first"). A lead the server names goes out first. When
-- it is refused the nodes are simply switched on again by the run part.
function K.sellRack(W, rack, why)
  local tf, nodes = 0, 0
  for _, node in pairs(rack.rails) do
    tf += node.tf or 0
    nodes += 1
    if node.model:GetAttribute("Running") == true then
      local ok, state = BA.reach(BA.pivotOf(node.model), "PartIntent", "Power", node.uid)
      if ok and state == "On" then BA.call("PartIntent", "Power", node.uid) end
    end
  end
  task.wait(0.2)
  local ok, value, text = BA.reach(rack.pos, "ShopIntent", "Sell", rack.uid)
  if not ok and value ~= "Locked" then
    -- (every lead of the rack's own out, then once more)
    K.unplugAll(BA.scan(), rack)
    ok, value, text = BA.reach(rack.pos, "ShopIntent", "Sell", rack.uid)
  end
  if ok then
    K.retired += 1
    K.racksSold = (K.racksSold or 0) + 1
    BA.note(string.format("Sold the old rack %s%s for %s: %s.", tostring(rack.bay or ""), nodes > 0 and string.format(" with %d nodes (%s TF)", nodes, BA.short(tf)) or "",
      type(value) == "number" and BA.cashText(value) or "its sale price", tostring(why)))
  else
    K.refused[rack.uid .. "/sell"] = os.clock()
    BA.note(string.format("Old rack %s not sold: %s.", tostring(rack.bay or ""), tostring(text or value)))
  end
  return ok
end
-- The weakest machine (compute per watt) worth retiring for the plan heat holds back: only when that plan is at least
-- twice as good per watt, and the cash for it is there.
function K.retireWanted(W)
  local G = BA.rigs
  -- (heat first: an AC would do that without losing anything, so that first while one can be had; then whatever
  -- else the room lacks for a far better machine: a router port for a rack's uplink, a drop, a socket)
  local plan = G and G.heatBlocked
  if plan and K.O.devices and G.O.kinds.Tools and K.acWanted(W) then plan = nil end
  plan = plan or (G and G.roomBlocked)
  if not plan or plan.cost > G.budget(G.O) then return nil end
  local planPerWatt = plan.perWatt or 0
  local runner = BA.runner
  -- (which machine frees what the plan lacks: a router port, a socket on a drop's splitter; else any)
  local function frees(machine)
    local why = plan.why
    if why ~= "network" and why ~= "power" and why ~= "bays" then return true end
    local _, far = runner.leadAt(W, machine, why == "network" and "Net" or "Power")
    if not (far and far.state == "Plugged" and far.port) then return why ~= "network" end
    local host = string.match(far.port, "^([^/]+)/")
    local owner = W.byUid[host]
    if why == "network" then return host == "Router" or (owner == nil and string.find(far.port, "Router") ~= nil) end
    return owner ~= nil and owner.device == true
  end
  local worst, worstPerWatt
  for _, pass in ipairs({ true, false }) do
    for _, machine in ipairs(W.machines) do
      -- (not one the planner just bought parts for: they are on their way to it; not one first seen under ten minutes
      -- ago, it may still be being built; and with "Only the best parts" only an old case, or a floor machine for a rack
      -- node. 2026-12-18: a new open frame still being built read 0 TF, counted as "the weakest of all", and was taken
      -- apart for another frame's cards)
      local planned = G.planFor and G.planFor[machine.uid] and os.clock() - G.planFor[machine.uid] < 600
      local worse = not G.bestMode() or G.oldMachine(machine) or plan.server == true
      if machine.placed and not machine.server and not G.retired[machine.uid] and not planned and worse and not K.young(machine)
        and (not pass or frees(machine)) then
        local tf, draw = BA.rate(BA.machineOf(machine.model))
        -- (one that cannot run where it stands and has nowhere to go is the weakest of all)
        local perWatt = (tf <= 0 and not G.placedWell(W, machine)) and 0 or tf / math.max(draw, 1)
        if (tf > 0 or perWatt == 0) and (not worst or perWatt < worstPerWatt) then worst, worstPerWatt = machine, perWatt end
      end
    end
    if worst then break end
  end
  if worst and planPerWatt >= worstPerWatt * 2 then return worst, plan end
  return nil
end
-- Sells a retired machine's case: whatever lies on it lifted off first. True when sold.
function K.sellCase(W, machine)
  for _ = 1, 3 do
    local ok, why = BA.reach(machine.pos, "ShopIntent", "Sell", machine.uid)
    if ok then return true end
    if why ~= "Covered" then return false end
    -- (the thing on it: its On names the case)
    local fresh = BA.scan()
    local top
    for _, entry in pairs(fresh.byUid) do
      if entry.top and entry.model and entry.model:GetAttribute("On") == machine.uid then top = entry end
    end
    if not (top and BA.take(top)) then return false end
    BA.putDown(machine.pos and machine.pos + Vector3.new(5, 0, 0) or nil)
  end
  return false
end
-- A retired machine still standing (its sale refused before, or retired before a reload), or a bare case (no board,
-- no card) in a room where server nodes are built: sold.
function K.leftover(W)
  local G = BA.rigs
  for _, machine in ipairs(W.machines) do
    if not machine.server and machine.state == "Loose" and not refusedRecently(machine.uid .. "/sell", 120) then
      if G.retired[machine.uid] then return machine end
      if G.serverPossible and machine.need == "NoBoard" then
        local bare = true
        for _, socket in ipairs(BA.sockets(BA.machineOf(machine.model))) do
          if socket.Part and (socket.Kind == "Motherboard" or socket.Kind == "Gpu") then bare = false end
        end
        if bare then return machine end
      end
    end
  end
  return nil
end
-- A device nothing is plugged into any more, holding what a rack needs: a splitter or strip on a drop while racks want
-- bays, or a network switch on a router port while a rack waits for its uplink (measured 2026-12-16: a rack cannot uplink
-- into a network switch, the game says NoChain; the router's eight ports are the racks'). Its plugs out and it is sold.
function K.idleDevice(W)
  local G = BA.rigs
  local wantBays = G and (G.bayBlocked or (G.roomBlocked and G.roomBlocked.server)) and not K.freeBay(W)
  local wantUplink = false
  for _, rack in ipairs(W.racks) do
    if rack.bolted and not rack.uplinked and next(rack.rails) ~= nil then wantUplink = true end
  end
  if wantUplink then
    for _, port in ipairs(W.ports) do
      if port.type == "Net" and port.role == "Source" and port.owner:GetAttribute("HostKind") == "Router" and W.used[port.key .. "/" .. port.id] == nil then wantUplink = false end
    end
  end
  -- (a device this building has nothing to plug into: a dryer splitter carried over to a warehouse; a room AC in the big
  -- warehouse, which has no HVAC sockets or pads: its cooling is the electrician's roof chillers)
  for _, device in ipairs(W.devices) do
    local useless = K.uselessHere(W, device)
    if device.feed and (device.feed.state ~= "Plugged" or useless) and device.state ~= "Held" then
      local any = false
      for _, port in ipairs(W.ports) do
        if port.type == device.feed.type and port.role == "Source" and port.owner ~= device.model
          and (device.kind ~= "RoomAC" or string.find(tostring(port.owner:GetAttribute("Title") or ""), "HVAC")) then any = true end
        if useless then any = false end
      end
      local key = device.uid .. "/none"
      if any then K.idleSince[key] = nil
      else
        K.idleSince[key] = K.idleSince[key] or os.clock()
        if os.clock() - K.idleSince[key] > 60 then return device end
      end
    end
  end
  for _, device in ipairs(W.devices) do
    local fits = ((device.kind == "DropSplitter" or device.kind == "PowerStrip") and wantBays) or (device.kind == "NetSwitch" and wantUplink)
    if fits and device.feed and device.feed.state == "Plugged" then
      -- (a lead whose far end lies loose serves nothing)
      local used = false
      for _, port in ipairs(W.ports) do
        local plug = port.key == device.uid and port.role == "Source" and W.used[port.key .. "/" .. port.id]
        if plug then
          for _, other in ipairs(plug.cable.ends) do
            if other ~= plug and other.state == "Plugged" then used = true end
          end
        end
      end
      -- (idle a whole minute: one just set up for a machine on its way is left alone)
      if used then
        K.idleSince[device.uid] = nil
      else
        K.idleSince[device.uid] = K.idleSince[device.uid] or os.clock()
        if os.clock() - K.idleSince[device.uid] > 60 then return device end
      end
    end
  end
  return nil
end
K.idleSince = {}
function K.sellDevice(W, device)
  -- (everything plugged into it out first, both ends of each lead, its cord last: "Unplug what is plugged into it first";
  -- its uplink's far end holds the router port the rack needs)
  K.unplugAll(W, device)
  local ok, _, text = BA.reach(device.pos, "ShopIntent", "Sell", device.uid)
  if ok then BA.note(string.format("Sold the idle %s: what it held is free for a rack.", tostring(device.title or device.kind)))
  else K.refused[device.uid] = os.clock() BA.note("Not sold: " .. tostring(text) .. ".") end
end
-- Retiring: its cards taken out and sold (they count as swapped out), its leads unplugged for the racks to use.
function K.retire(W, machine, plan, why)
  local G = BA.rigs
  G.retire(machine.uid)
  -- (its parts go down a few studs off, never on the case: a covered case cannot be sold)
  local aside = machine.pos and (machine.pos + Vector3.new(0, 0, 5)) or nil
  -- (its leads out first: the far ends come back as spare leads, the router port frees up for a rack)
  local runner = BA.runner
  for _, kind in ipairs({ "Power", "Net" }) do
    local _, far = runner.leadAt(BA.scan(), machine, kind)
    if far and far.state == "Plugged" then
      BA.reach(far.pos or machine.pos, far.intent or "PowerIntent", "Unplug", far.uid)
      BA.putDown()
    end
  end
  -- (every part out, the cards first, the ones on the board before the board: each is sold as a swapped-out part)
  local m = BA.machineOf(machine.model)
  local order = {}
  for _, socket in ipairs(BA.sockets(m)) do
    if socket.Part then order[#order + 1] = socket end
  end
  table.sort(order, function(a, b)
    local ga, gb = a.Kind == "Gpu" and 0 or 1, b.Kind == "Gpu" and 0 or 1
    if ga ~= gb then return ga < gb end
    local da, db = select(2, string.gsub(a.Path, "/", "")), select(2, string.gsub(b.Path, "/", ""))
    return da > db
  end)
  for _, socket in ipairs(order) do
    local uid = socket.Part.Uid
    local fresh = BA.scan()
    local entry = fresh.byUid[uid]
    if entry then
      entry.pos = entry.pos or machine.pos
      if BA.take(entry) then
        G.swapped[uid] = true
        BA.putDown(aside)
      end
    end
  end
  -- (the empty case sold too; anything that ended up on it lifted off first)
  local ok = K.sellCase(BA.scan(), machine)
  K.retired += 1
  BA.note(string.format("Retired %s for %s (%s)%s.", tostring(machine.title or "a machine"), tostring(plan and plan.label or "a better machine"),
    tostring(why or "heat"), ok and ", its case sold" or ""))
end

-- ---------------------------------------------------------------- the page
local function start(hub)
  local defaults = { racks = false, devices = false, retire = false }
  local map = {}
  for id, default in pairs(defaults) do
    Config.define("buildai." .. id, default)
    map[id] = "buildai." .. id
  end
  K.O = Config.mirror(map)
  for _, id in ipairs({ "racks", "devices", "retire" }) do BA.full(id) end
  -- (2026-12-10: these came after Full auto; a farm already on Full auto gets them on once)
  Config.define("buildai.racksV1", false)
  if Config.get("buildai.racksV1") ~= true then
    if Config.get("buildai.buy") == true then
      for _, id in ipairs({ "racks", "devices", "retire" }) do Config.set("buildai." .. id, true) end
    end
    Config.set("buildai.racksV1", true)
  end
end

local function cards(page)
  local racks = page:section({ title = "Racks and tools", icon = "server", desc = "Racks, server nodes, strips, splitters, switches, AC." })
  racks:toggle({ id = "buildai.racks", label = "Build racks and nodes", desc = "Bolts racks, cords them, slides nodes in.", default = false })
  racks:toggle({ id = "buildai.devices", label = "Set up tools", desc = "Strips, splitters, switches and the AC, plugged in.", default = false })
  racks:toggle({ id = "buildai.retire", label = "Retire weak machines", desc = "When heat is full, for far better ones.", default = false })
  local line = racks:note({ icon = "info", text = "" })
  local bays = racks:note({ icon = "server", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    line.set(string.format("Bolted %d  ·  racked %d  ·  refilled %d  ·  corded %d  ·  plumbed %d  ·  uplinked %d  ·  tools %d  ·  retired %d", K.bolted, K.racked,
      K.unracked, K.corded, K.plumbed, K.uplinked, K.plugged, K.retired))
    local W = BA.W
    if not W then return end
    local parts = {}
    for _, bay in ipairs(K.bays(W)) do
      local rack = K.rackIn(W, bay.bay)
      local used = 0
      if rack then for _ in pairs(rack.rails) do used += 1 end end
      parts[#parts + 1] = string.format("%s %s", bay.bay, not bay.live and "off" or rack and string.format("%d/%d", used, rack.railCount) or "empty")
    end
    bays.set(#parts > 0 and ("Bays: " .. table.concat(parts, "  ·  ")) or "No rack bays here.")
  end, 1, "buildai.rackLine")
end

BA.parts[#BA.parts + 1] = { id = "rack", start = start, want = want, rigs = cards }
end

-- ################ lines 58986-61114 ################
do -- buildai_rig.lua
-- ============================================================================
--  Build an AI   the rigs and the shop: every part in its best place, every dollar on the most compute
--
--  Read from the game (Balancing.Core.Hardware, Economy, Heat; Shared.Core.Machine, Economy), version 397, and
--  measured on the alt:
--   * Parts come boxed to the driveway in 20 to 60 s (Economy.Delivery). OpenBox leaves the part loose where the
--     box lay; Flatten on the empty box clears it away. Buy(id, count, nil) answers the order {At, Price, ...}.
--   * A part is fitted by its socket path ("Board/Gpu1"). Machine.Sockets lists them, Machine.Seat / Remove
--     answer the machine after, and Machine.Compute / Draw / BootCheck say what the server will make of it: the
--     planner tries every move on the game's own machine first and only does the ones that gain.
--   * Compute is halved when the cards need more RAM than is fitted, and halved again when the draw is over the
--     fans' airflow; a supply too small or missing parts stop the boot (Machines.BootNeeds).
--   * A part sells back for half its price (Economy.SellBack 0.5): a swap's old part is sold when asked.
--   * The rooms: a garage sheds 1000 W (2000 with its door open) and has two 1800 W circuits; the shop's bigger
--     parts open with each generation shipped (Gen 1: Surge 12, Gen 2: Apex 40) and each move (the loft:
--     Atelier 110, open frames, 64 GB sticks).
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local G = { fits = 0, opened = 0, tidied = 0, sold = 0, moved = 0, bought = 0, wait = {}, refused = {}, plan = nil, limits = {}, placeTries = {} }
BA.rigs = G

local function due(key, seconds)
  local now = os.clock()
  if now < (G.wait[key] or 0) then return false end
  G.wait[key] = now + seconds
  BA.dueHit = { wait = G.wait, key = key }
  return true
end
local function later(key, seconds) G.wait[key] = os.clock() + seconds end

local FIT = { Motherboard = true, Cpu = true, Cooler = true, Ram = true, Gpu = true, Psu = true, Storage = true, Fan = true }
local SUPPORT = { Psu = true, Ram = true, Fan = true, Cooler = true }
-- each kind's own measure of "better"
local MEASURE = { Gpu = "Compute", Ram = "RamGB", Psu = "CapacityWatts", Fan = "Airflow", Storage = "StorageGB" }
local function measure(id)
  local row = BA.row(id)
  if not row then return 0 end
  local field = MEASURE[row.Kind]
  return tonumber(field and row[field]) or tonumber(row.Price) or 0
end
G.measure = measure

-- ---------------------------------------------------------------- best-class parts
-- The kinds whose strength counts: a card's compute, a stick's GB, a supply's watts, a fan's air. A drive, a CPU, a
-- cooler, a board or a case adds nothing by being dearer: those are bought cheapest.
G.BEST_KINDS = { Gpu = true, Ram = true, Psu = true, Fan = true }
-- (the game's own rule, Shared.Core.Machine.Fits / CanSeat: the socket's form, or a part whose Fits names it)
local function formFits(socketForm, row)
  if row.Form == socketForm then return true end
  if socketForm ~= nil and type(row.Fits) == "table" then
    for _, form in ipairs(row.Fits) do
      if form == socketForm then return true end
    end
  end
  return false
end
G.formFits = formFits
local bestCache = { key = nil, list = {} }
-- (what the shop sells changes with the generation, the premises and the hand-built classes)
local function shopKey()
  local data = BA.data()
  local hand = 0
  for _ in pairs(data and type(data.HandBuilt) == "table" and data.HandBuilt or {}) do hand += 1 end
  return string.format("%d|%s|%d", BA.gen(), tostring(BA.topPremises()), hand)
end
-- The strongest part of a kind the shop sells this save now for a socket of `form`.
function G.bestFor(kind, form)
  local key = shopKey()
  if bestCache.key ~= key then bestCache = { key = key, list = {} } end
  local slot = kind .. "|" .. tostring(form)
  local hit = bestCache.list[slot]
  if hit ~= nil then return hit or nil end
  local best, bestMeasure
  for id, row in pairs(BA.rows()) do
    if row.Kind == kind and formFits(form, row) and BA.buyable(id) then
      local m = measure(id)
      if not best or m > bestMeasure or (m == bestMeasure and BA.price(id) < BA.price(best)) then best, bestMeasure = id, m end
    end
  end
  bestCache.list[slot] = best or false
  return best
end
-- A part fit to keep for a socket of `form`: at least as strong as the shop's best for it (an exclusive crate card
-- too), a kind whose strength does not count, or one the planner bought for a plan in the last ten minutes. Anything
-- else is junk: never fitted, never planned around, sold.
function G.bestClass(id, form)
  local row = BA.row(id)
  if not row then return false end
  if not G.BEST_KINDS[row.Kind] then return true end
  local best = G.bestFor(row.Kind, form)
  if not best or measure(id) >= measure(best) then return true end
  local at = G.boughtAt and G.boughtAt[id]
  return at ~= nil and os.clock() - at < 600
end
function G.bestMode()
  return not (G.O and G.O.bestOnly == false)
end

-- ---------------------------------------------------------------- old designs
-- A floor machine (a tower or an open frame, not a rack node) whose case holds fewer cards than the best floor case the
-- shop sells now is old: once the Loft opens the Stanza Lattice 6 (six cards on a Plinth Hex), a Stanza Mini or Mid (two
-- at most) is never bought, never given a part, and is taken apart: its best parts go into open frames, its case and
-- the rest are sold (the owner, 2026-12-18: "get rid of the old pc cases ... never use anything old"). An exclusive
-- case (a Borealis from a crate or Robux) is never old.
local designCache = { key = nil, cards = {} }
local function designs()
  local key = shopKey()
  if designCache.key ~= key then designCache = { key = key, cards = {} } end
  return designCache
end
-- the most card slots a case can have with a board the shop sells now
function G.caseCards(caseId)
  local cache = designs()
  local hit = cache.cards[caseId]
  if hit then return hit end
  local M = BA.core("Machine")
  local empty = M and BA.ask(M.New, caseId)
  local most = 0
  if type(empty) == "table" then
    most = G.cardSlots(empty)
    for id, row in pairs(BA.rows()) do
      if row.Kind == "Motherboard" and BA.buyable(id) then
        local after = BA.with(empty, "Board", id)
        if after then most = math.max(most, G.cardSlots(after)) end
      end
    end
  end
  cache.cards[caseId] = most
  return most
end
-- the floor case (no form: not a rack node) with the most card slots the shop sells now, and how many
function G.floorBest()
  local cache = designs()
  if cache.best == nil then
    local best, cards
    for id, row in pairs(BA.rows()) do
      if row.Kind == "Case" and not row.Form and BA.buyable(id) then
        local n = G.caseCards(id)
        if not best or n > cards or (n == cards and BA.price(id) < BA.price(best)) then best, cards = id, n end
      end
    end
    cache.best, cache.bestCards = best or false, cards or 0
  end
  return cache.best or nil, cache.bestCards or 0
end
function G.oldCase(caseId)
  if not G.bestMode() then return false end
  local row = BA.row(caseId)
  if not (row and row.Kind == "Case") or row.Form or row.Exclusive then return false end
  local _, cards = G.floorBest()
  return cards > 0 and G.caseCards(caseId) < cards
end
function G.oldMachine(machine)
  return machine ~= nil and not machine.server and machine.id ~= nil and G.oldCase(machine.id)
end

-- The planner's worth of a machine: one that boots beats any that does not, then compute, then parts in place.
local function value(machine)
  if not machine then return -math.huge, 0, 0, false end
  local tf, draw, boots = BA.rate(machine)
  local count = 0
  for _, socket in ipairs(BA.sockets(machine)) do
    if socket.Part then count += 1 end
  end
  return (boots and (1e6 + tf * 1000) or 0) + count * 10, tf, draw, boots
end
G.value = value

-- A machine at its full: every card slot holds a card, it boots, and nothing slows it (RAM for its cards, air for its
-- draw; a machine with no fan sockets is cooled another way). Measured on the alt 2026-12-16: 17 of 32 racked nodes
-- were short (1 or 2 cards of 4, or one RAM stick of the three their cards need: half speed), racked by the old
-- two-minute fallback. One table: ok, cards (all slots full), boots, ram, air, need (the boot need's id).
-- (the boot needs a node's hot-swap bays answer on its rail: a supply, its spare, a drive)
G.HOT_NEEDS = { NoPsu = true, PsuShort = true, PsuTooSmall = true, NoSpare = true, NoStorage = true }
function G.wrongCard(socket)
  if not (socket.Form and socket.Part) then return false end
  local row = BA.row(socket.Part.Id)
  return row ~= nil and row.Form ~= socket.Form
end
function G.standard(m)
  local out = { ok = false, cards = true, boots = false, ram = true, air = true }
  if not m then return out end
  local _, _, boots, need = BA.rate(m)
  out.boots = boots
  out.need = type(need) == "table" and need.Id or nil
  local fans = 0
  for _, socket in ipairs(BA.sockets(m)) do
    if socket.Kind == "Gpu" and not socket.Part then out.cards = false end
    -- (a tower card in a node's rack-card slot: it runs, but holds that slot at a quarter of a rack card)
    if socket.Kind == "Gpu" and socket.Part and G.wrongCard(socket) then out.cards = false out.wrong = socket end
    if socket.Kind == "Fan" then fans += 1 end
  end
  local summary = BA.summary(m)
  out.ram = (tonumber(summary.RamNeedGB) or 0) <= (tonumber(summary.RamGB) or 0)
  out.air = fans == 0 or summary.Fanless == true or (tonumber(summary.Draw) or 0) <= (tonumber(summary.Airflow) or 0)
  out.ok = out.cards and out.boots and out.ram and out.air
  return out
end
-- the shortfall a support part can close: RAM short of what the cards need, airflow short of the draw
local function shortOf(m)
  local summary = BA.summary(m)
  return math.max(0, (tonumber(summary.RamNeedGB) or 0) - (tonumber(summary.RamGB) or 0)),
    summary.Fanless and 0 or math.max(0, (tonumber(summary.Draw) or 0) - (tonumber(summary.Airflow) or 0))
end
G.shortOf = shortOf

-- ---------------------------------------------------------------- the room's limits
-- the room's thermometer (Building.Thermometer: HeatWatts it is given, CoolWatts it sheds now), when it says so
function G.thermometer(W)
  local building = W.lot and W.lot:FindFirstChild("Building")
  local thermo = building and building:FindFirstChild("Thermometer")
  if thermo and tonumber(thermo:GetAttribute("HeatWatts")) and tonumber(thermo:GetAttribute("CoolWatts")) then return thermo end
  return nil
end
-- watts the room can shed now (its own, plus every cooling door, open or not: the run part opens them)
function G.heatRoom(W)
  -- (the game's own number, with the doors counted open, when the thermometer has it)
  local thermo = G.thermometer(W)
  if thermo then
    local cool = tonumber(thermo:GetAttribute("CoolWatts")) or 0
    local heat = BA.bal("Heat")
    for _, door in ipairs(W.doors or {}) do
      if BA.runner and BA.runner.cooling(door) and door:GetAttribute("Owner") == BA.ownerId() and door:GetAttribute("Open") ~= true then
        local row = heat and heat.Cooling and heat.Cooling[door.Name]
        cool += tonumber(row and row.Removes) or 0
      end
    end
    return cool
  end
  local heat = BA.bal("Heat")
  local tier = BA.tier()
  local room = heat and type(heat.Rooms) == "table" and heat.Rooms[tier]
  local shed = tonumber(room and room.Shed) or 1000
  local runner = BA.runner
  for _, door in ipairs(W.doors or {}) do
    if runner and runner.cooling(door) and door:GetAttribute("Owner") == BA.ownerId() then
      local row = heat.Cooling[door.Name]
      shed += tonumber(row and row.Removes) or 0
    end
  end
  -- (a room AC with its cord in and switched on: Heat.Cooling.RoomAC removes 30 kW)
  for _, device in ipairs(W.devices or {}) do
    local row = heat and type(heat.Cooling) == "table" and heat.Cooling[device.kind]
    if row and (row.Draws or 0) > 0 and G.deviceOn(device) then shed += tonumber(row.Removes) or 0 end
  end
  return shed
end
-- a switched device that is fed and on (Client.Power.ThermoController: its Switch attribute, and Powered)
function G.deviceOn(device)
  if not (device.feed and device.feed.state == "Plugged") then return false end
  local model = device.model
  return model:GetAttribute("Switch") == true and model:GetAttribute("Powered") ~= false
end
function G.siteDraw(W)
  local total = 0
  for _, circuit in ipairs(BA.runner and BA.runner.circuits(W) or {}) do
    -- (the main breaker carries every other circuit: counted once, in them; cooling is not heat)
    local label = tostring(circuit.label or "")
    if not (circuit.capacity >= 50000 and string.find(label, "Main")) and not G.coolingCircuit(W, circuit.id) then total += circuit.watts end
  end
  return total
end
-- a circuit that only feeds cooling (the HVAC feed): its watts are the AC's own, not the machines' heat
function G.coolingCircuit(W, circuitId)
  local hasPort, onlyCooling = false, true
  for _, port in ipairs(W.ports) do
    if port.circuit == circuitId and port.role == "Source" and not port.rack and not port.device then
      hasPort = true
      if not string.find(tostring(port.owner:GetAttribute("Title") or ""), "HVAC") then onlyCooling = false end
    end
  end
  return hasPort and onlyCooling
end
-- the most room on any live circuit that still has a free outlet port a tower may use
function G.bestRoom(W)
  local runner = BA.runner
  local best = 0
  for _, port in ipairs(W.ports) do
    if port.type == "Power" and runner and runner.usable(W, port) then
      local room, circuit = runner.room(W, runner.circuitOfPort(W, port))
      if circuit and circuit.live then best = math.max(best, room) end
    end
  end
  return best
end
function G.freePorts(W, kind)
  local runner = BA.runner
  local count = 0
  for _, port in ipairs(W.ports) do
    if port.type == kind and (runner and runner.usable(W, port) or (not runner and port.role == "Source" and W.used[port.key .. "/" .. port.id] == nil)) then count += 1 end
  end
  return count
end

-- ---------------------------------------------------------------- where machines stand
-- A machine stands well when a free outlet and a free network port are both in a lead's reach of it (or it is
-- wired already).
G.misplaced = {}
function G.placedWell(W, machine)
  local runner = BA.runner
  if not runner then return true end
  if os.clock() - (G.misplaced[machine.uid] or -math.huge) < 60 then return false end
  -- (a server node stands well on a rack's rail: the racks part puts it there)
  if machine.server then return machine.racked == true end
  local wiredPower = W.used[machine.uid .. "/Power"] ~= nil
  local wiredNet = W.used[machine.uid .. "/Net"] ~= nil
  if wiredPower and wiredNet then return true end
  local sinkPower = runner.sinkOf(W, machine, "Power")
  local sinkNet = runner.sinkOf(W, machine, "Net")
  if not (sinkPower and sinkNet) then return true end
  -- (a long lead reaches 24 studs: the shop buys one when only that would do. The outlet must carry its draw: a 1,905 W
  -- open frame by a 1,800 W wall socket is not placed well, it waits for a splitter's socket)
  local draw = select(2, BA.rate(BA.machineOf(machine.model))) or 0
  local okPower = wiredPower or runner.sourceFor(W, "Power", sinkPower.attachment.WorldPosition, 24, draw) ~= nil
  local okNet = wiredNet or runner.sourceFor(W, "Net", sinkNet.attachment.WorldPosition, 24, 0) ~= nil
  return okPower and okNet
end
-- A spot on the floor for a machine drawing `draw` watts: a free power port with room for it and a free network port
-- both in a lead's reach of it (12 studs, else a long lead's 24), on the same floor. The pair needing the fewest long
-- leads wins, then the most room. nil and why ("power" / "network") when there is none: the racks part then buys
-- and sets down the device that makes one (a strip, a splitter, a switch).
function G.homeSpot(W, size, draw)
  local runner = BA.runner
  if not runner then return nil, "power" end
  draw = draw or 0
  local powers, nets = {}, {}
  for _, port in ipairs(W.ports) do
    if runner.usable(W, port) then
      if port.type == "Power" then
        local room, circuit = runner.room(W, runner.circuitOfPort(W, port))
        if circuit and circuit.live and room >= draw then powers[#powers + 1] = { port = port, room = room } end
      elseif port.type == "Net" then
        nets[#nets + 1] = { port = port }
      end
    end
  end
  if #powers == 0 then return nil, "power" end
  if #nets == 0 then return nil, "network" end
  local best, bestScore
  for _, power in ipairs(powers) do
    local p = power.port.attachment.WorldPosition
    for _, net in ipairs(nets) do
      local n = net.port.attachment.WorldPosition
      local apart = (n - p).Magnitude
      if apart <= 46 then
        -- (points along the line between them, nearer the power port first: a machine's ports are ~1.5 studs off it)
        for _, share in ipairs({ 0.5, 0.3, 0.7, 0.15, 0.85, 0 }) do
          local mid = p:Lerp(n, share)
          local spot = BA.floorSpot(Vector3.new(mid.X, math.min(p.Y, n.Y), mid.Z), size or Vector3.new(2.6, 4, 4.4))
          if spot then
            local at = spot.Position + Vector3.new(0, 1, 0)
            local toPower, toNet = (at - p).Magnitude + 1.5, (at - n).Magnitude + 1.5
            if toPower <= 23 and toNet <= 23 then
              local longs = (toPower > 11 and 1 or 0) + (toNet > 11 and 1 or 0)
              local score = -longs * 1000 + math.min(power.room, 4000) / 20 - (toPower + toNet)
              if not best or score > bestScore then best, bestScore = spot, score end
              break
            end
          end
        end
      end
    end
  end
  if best then return best end
  -- (no pair in reach of each other: the racks part works out which device closes the gap)
  return nil, "reach"
end

-- ---------------------------------------------------------------- fitting what is owned
-- The best single move with a part already on the lot: into an empty socket, or in place of a weaker part.
function G.bestFit(W)
  local found
  local best = G.bestMode()
  for _, machine in ipairs(W.machines) do
    -- (a node is built on the floor before it goes on a rail; once racked only its hot-swap bays take parts. A machine
    -- not wired yet is still built up: a part on hand goes in wherever it gains most)
    -- (never a part into an old case: it is taken apart for open frames)
    if machine.placed and not G.retired[machine.uid] and not (best and G.oldMachine(machine)) then
      local m = BA.machineOf(machine.model)
      if m then
        local base = value(m)
        local sockets = BA.sockets(m)
        local fullNode
        for _, part in ipairs(W.loose) do
          local refusedAt = G.refused[part.uid]
          -- (a part with something on it waits until that is lifted off)
          if part.state == "Loose" and FIT[part.kind] and part.id and not (refusedAt and os.clock() - refusedAt < 30) and not (G.covered or {})[part.uid] then
            -- (a node's cards are rack cards only: a spare tower card would hold a slot for good)
            local partRow = BA.row(part.id)
            local wrongCard = machine.server and part.kind == "Gpu" and not (partRow and partRow.Form)
            for _, socket in ipairs(wrongCard and {} or sockets) do
              -- (only the best: a weaker part fitted now is taken out again later. Measured 2026-12-18 on the published
              -- build: a Surge 12 went in beside an Atelier 110, a new tower was built round two Pulse 4s)
              if socket.Kind == part.kind and (not machine.racked or socket.HotSwap == true) and (not best or G.bestClass(part.id, socket.Form)) then
                local after, out
                if socket.Part then
                  -- (a board is never swapped: everything on it, CPU, RAM, cooler, cards, would come out with it; nothing is
                  -- swapped into a node at its full, nor into an old design: 2026-12-19 the two supplies of a new liquid node
                  -- landed before its case, went into an air node over its own, and were bought a second time)
                  if fullNode == nil then fullNode = machine.server == true and (G.oldNode(machine.id, W) or G.standard(m).ok) end
                  if part.kind ~= "Motherboard" and not fullNode and measure(part.id) > measure(socket.Part.Id) then
                    local emptied = BA.without(m, socket.Path)
                    after = emptied and BA.with(emptied, socket.Path, part.id)
                    out = socket.Part
                  end
                else
                  after = BA.with(m, socket.Path, part.id)
                end
                if after then
                  local gain = value(after) - base
                  -- (a stronger supply, more RAM, more airflow gains nothing alone but lets a card in next: a small
                  -- step up, never a step down)
                  if gain >= 0 and gain <= 0.5 and out and SUPPORT[part.kind] then gain = 0.6 end
                  -- (a machine that runs takes a part into an empty socket only for more compute: a spare drive in
                  -- a node's fourth bay is one a node being built then lacks. But a stick of RAM or a fan that
                  -- closes part of a shortfall is a step: the second of the three sticks a node's cards need gains
                  -- nothing alone, and without it the third never went in; four nodes stood at half speed for it)
                  if not out and base >= 1e6 and gain < 1000 then
                    local ramBefore, airBefore = shortOf(m)
                    local ramAfter, airAfter = shortOf(after)
                    if SUPPORT[part.kind] and gain >= 0 and (ramAfter < ramBefore or airAfter < airBefore) then gain = 0.7 else gain = 0 end
                  end
                  if gain > 0.5 and (not found or gain > found.gain) then
                    found = { gain = gain, machine = machine, part = part, path = socket.Path, out = out }
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  return found
end
-- A part a fit was refused for waits longer each time (30 s, 2 min, 8 min, then 15 min): one the server will not seat is
-- never carried back and forth for ever.
G.fails = {}
function G.refuse(uid)
  local count = (G.fails[uid] or 0) + 1
  G.fails[uid] = count
  G.refused[uid] = os.clock() + math.min(30 * 4 ^ (count - 1), 900) - 30
end
function G.doFit(W, fit)
  if fit.out then
    local old = W.byUid[fit.out.Uid] or { uid = fit.out.Uid, pos = fit.machine.pos }
    old.pos = old.pos or fit.machine.pos
    if not BA.take(old) then
      G.refuse(fit.part.uid)
      return false
    end
    G.swapped[fit.out.Uid] = true
    BA.putDown(fit.machine.pos)
  end
  -- (the old part goes back in when the new one cannot: a machine is never left short by a swap)
  local function putBack()
    if not fit.out then return end
    G.swapped[fit.out.Uid] = nil
    local back = BA.scan(W.lot).byUid[fit.out.Uid]
    if back and back.state == "Loose" and BA.take(back) then
      if not BA.seat(fit.out.Uid, fit.machine, fit.path) then BA.putDown(fit.machine.pos) end
    end
  end
  if not BA.take(fit.part) then
    G.refuse(fit.part.uid)
    putBack()
    return false
  end
  local ok, why = BA.seat(fit.part.uid, fit.machine, fit.path)
  if not ok then
    G.refuse(fit.part.uid)
    BA.putDown(fit.machine.pos)
    BA.note(string.format("Could not fit %s: %s.", BA.name(fit.part.id), tostring(why)))
    putBack()
    return false
  end
  G.fits += 1
  BA.note(string.format("Fitted %s (%s).", BA.name(fit.part.id), fit.path))
  return true
end

-- ---------------------------------------------------------------- the planner
-- What is on hand or on its way, by id.
function G.stock(W)
  local out = BA.coming()
  for _, part in ipairs(W.loose) do
    if part.id and part.state == "Loose" then out[part.id] = (out[part.id] or 0) + 1 end
  end
  -- (what is in boxes and packs, all of it: a pack of four cards counted as one before 2026-12-19, so the other three were
  -- bought again)
  for id, count in pairs(BA.packed(W)) do out[id] = (out[id] or 0) + count end
  for _, box in ipairs(W.leadBoxes) do out[box.contains] = (out[box.contains] or 0) + box.count end
  return out
end
-- Every part of a kind the planner may use: bought or on hand. With "Only the best parts" (on), only best-class parts
-- (G.bestClass, each for its own form), the strongest first, one on hand before a bought one of the same strength: a
-- supply, a stick or a fan is bought for the machine's full build once, never stepped up later (2026-12-18: the cheapest
-- that fixed today's need was bought, then swapped and sold at half each time a card grew). `any`: every part, cheapest
-- first (the old way; the card loops use it and mark the weaker ones "lesser" themselves).
local function options(kind, stock, allow, any)
  local strongest = not any and G.bestMode() and G.BEST_KINDS[kind]
  local out = {}
  for id, row in pairs(BA.rows()) do
    if row.Kind == kind and ((stock[id] or 0) > 0 or (allow and BA.buyable(id))) and (not strongest or G.bestClass(id, row.Form)) then
      out[#out + 1] = id
    end
  end
  table.sort(out, function(a, b)
    if strongest then
      local ma, mb = measure(a), measure(b)
      if ma ~= mb then return ma > mb end
      local sa, sb = (stock[a] or 0) > 0, (stock[b] or 0) > 0
      if sa ~= sb then return sa end
    end
    return BA.price(a) < BA.price(b)
  end)
  return out
end
G.options = options
-- A copy of the stock a plan draws from (so one plan does not count one part twice).
local function draw(plan, id)
  if (plan.stock[id] or 0) > 0 then
    plan.stock[id] -= 1
    plan.used[id] = (plan.used[id] or 0) + 1
    return 0
  end
  plan.buys[id] = (plan.buys[id] or 0) + 1
  return BA.price(id)
end
-- (a part this same plan put in, taken out again: not bought after all, or back in the stock)
local function undraw(plan, id)
  if (plan.buys[id] or 0) > 0 then
    plan.buys[id] -= 1
    if plan.buys[id] == 0 then plan.buys[id] = nil end
    return BA.price(id)
  end
  if (plan.used[id] or 0) > 0 then
    plan.used[id] -= 1
    plan.stock[id] = (plan.stock[id] or 0) + 1
  end
  return 0
end
-- puts the part `id` in the first empty socket of its kind, or over the weakest (when that gains), in `plan.machine`
local function place(plan, id)
  local row = BA.row(id)
  if not row then return false end
  local machine = plan.machine
  local weakest, weakestMeasure
  for _, socket in ipairs(BA.sockets(machine)) do
    if socket.Kind == row.Kind then
      if not socket.Part then
        local after = BA.with(machine, socket.Path, id)
        if after then
          plan.machine = after
          plan.cost += draw(plan, id)
          plan.added = plan.added or {}
          plan.added[socket.Path] = id
          return true
        end
      elseif row.Kind ~= "Motherboard" and measure(socket.Part.Id) < measure(id) and (not weakest or measure(socket.Part.Id) < weakestMeasure) then
        weakest, weakestMeasure = socket, measure(socket.Part.Id)
      end
    end
  end
  if weakest then
    local emptied = BA.without(machine, weakest.Path)
    local after = emptied and BA.with(emptied, weakest.Path, id)
    if after then
      plan.machine = after
      plan.cost += draw(plan, id)
      plan.added = plan.added or {}
      if plan.added[weakest.Path] then
        plan.cost -= undraw(plan, plan.added[weakest.Path])
      else
        plan.out[#plan.out + 1] = weakest.Part.Id
      end
      plan.added[weakest.Path] = id
      return true
    end
  end
  return false
end
-- (Balancing.Core.Machines.BootNeeds: the supply ones name no kind; NoSpare is a server node's second supply)
local NEED_KIND = { NoBoard = "Motherboard", NoCpu = "Cpu", HalfCpu = "Cpu", NoCooler = "Cooler", NoRam = "Ram", NoGpu = "Gpu",
  NoStorage = "Storage", NoPsu = "Psu", PsuShort = "Psu", PsuTooSmall = "Psu", NoSpare = "Psu", NoFan = "Fan" }
-- Makes the plan's machine boot at full speed: the cheapest parts that fix each need, the RAM the cards ask, the
-- airflow the draw asks. False when it cannot.
local function support(plan, allow)
  -- (a server node takes about eleven steps: two CPUs, three sticks, a drive, two supplies, three fan walls)
  for _ = 1, 20 do
    local machine = plan.machine
    local _, _, boots, need = BA.rate(machine)
    local summary = BA.summary(machine)
    local kind
    if not boots then
      kind = type(need) == "table" and NEED_KIND[need.Id]
      if not kind then return false end
    elseif (tonumber(summary.RamNeedGB) or 0) > (tonumber(summary.RamGB) or 0) then
      kind = "Ram"
    elseif not summary.Fanless and (tonumber(summary.Draw) or 0) > (tonumber(summary.Airflow) or 0) then
      kind = "Fan"
    else
      return true
    end
    local fixed = false
    local choices = (kind == "Gpu" and plan.gpu) and { plan.gpu } or options(kind, plan.stock, allow)
    -- (a server node's card slots take rack cards only: the strongest of them)
    if kind == "Gpu" and not plan.gpu and G.isServer(machine) then
      local strongest = G.strongestCard(machine, plan.stock, (function()
        local rackCards = {}
        for _, id in ipairs(choices) do
          local row = BA.row(id)
          if row and row.Form then rackCards[#rackCards + 1] = id end
        end
        return rackCards
      end)())
      choices = strongest and { strongest } or {}
    end
    for _, id in ipairs(choices) do
      local before = plan.machine
      local cost, buys = plan.cost, table.clone(plan.buys)
      local stock, used, out, added = table.clone(plan.stock), table.clone(plan.used), table.clone(plan.out), table.clone(plan.added or {})
      if place(plan, id) then
        local _, _, boots2, need2 = BA.rate(plan.machine)
        local summary2 = BA.summary(plan.machine)
        local better
        if kind == "Ram" then better = (tonumber(summary2.RamGB) or 0) > (tonumber(summary.RamGB) or 0)
        elseif kind == "Fan" then better = (tonumber(summary2.Airflow) or 0) > (tonumber(summary.Airflow) or 0)
        else better = boots2 or not (type(need2) == "table" and need2.Id == need.Id) end
        if better then
          fixed = true
          break
        end
      end
      plan.machine, plan.cost, plan.buys, plan.stock, plan.used, plan.out, plan.added = before, cost, buys, stock, used, out, added
    end
    if not fixed then return false end
  end
  return false
end
local function newPlan(machine, stock)
  return { machine = machine, cost = 0, buys = {}, stock = table.clone(stock), used = {}, out = {}, added = {} }
end
G.draw = draw
G.newPlan = newPlan
-- (what the parts on hand alone make of a plan's machine: the racks part asks before taking a node off its rail)
function G.supportOnHand(plan) return support(plan, false) end

-- ---------------------------------------------------------------- a machine's target
-- The card for a slot of `form`: the strongest best-class one on hand (an exclusive crate card beats the shop's), else
-- the shop's best when buying is allowed.
function G.cardFor(plan, form, allow)
  local pick, pickMeasure
  for id, count in pairs(plan.stock) do
    local row = BA.row(id)
    if count > 0 and row and row.Kind == "Gpu" and formFits(form, row) and G.bestClass(id, form) and (not pick or measure(id) > pickMeasure) then
      pick, pickMeasure = id, measure(id)
    end
  end
  local shop = allow and G.bestFor("Gpu", form)
  if shop and (not pick or measure(shop) > pickMeasure) then return shop end
  return pick
end
-- What a machine is built toward: a bare case gets the board with the most card slots it takes; every card slot the
-- strongest card it can have, weaker cards out; then what those cards need (supply, RAM, air) in best-class parts, the
-- strongest first. The planner buys toward it, the fitter fits toward it, the seller keeps only the loose parts some
-- target takes. (2026-12-18, the published build live on a Loft: a spare case was built into a tower round two Pulse 4
-- cards and a 300 W supply, a Surge 12 went in beside an Atelier 110, and junk was kept for machines that never took it.)
-- plan.supported: false when what it needs cannot be had.
function G.target(m, stock, allow)
  local plan = newPlan(m, stock)
  for _, socket in ipairs(BA.sockets(m)) do
    if socket.Kind == "Motherboard" and not socket.Part then
      local best, bestCards, bestRam
      for _, id in ipairs(options("Motherboard", plan.stock, allow)) do
        local after = BA.with(plan.machine, socket.Path, id)
        if after then
          local cards, ram = 0, 0
          for _, inner in ipairs(BA.sockets(after)) do
            if inner.Kind == "Gpu" then cards += 1 elseif inner.Kind == "Ram" then ram += 1 end
          end
          if not best or cards > bestCards or (cards == bestCards and ram > bestRam) then best, bestCards, bestRam = id, cards, ram end
        end
      end
      if best then
        plan.machine = BA.with(plan.machine, socket.Path, best)
        plan.cost += draw(plan, best)
        plan.added[socket.Path] = best
      end
    end
  end
  local slots = {}
  for _, socket in ipairs(BA.sockets(plan.machine)) do
    if socket.Kind == "Gpu" then slots[#slots + 1] = socket.Path end
  end
  for _, path in ipairs(slots) do
    local current
    for _, socket in ipairs(BA.sockets(plan.machine)) do
      if socket.Path == path then current = socket end
    end
    local want = current and G.cardFor(plan, current.Form, allow)
    if want and not (current.Part and measure(current.Part.Id) >= measure(want)) then
      local base = current.Part and BA.without(plan.machine, path) or plan.machine
      local after = base and BA.with(base, path, want)
      if after then
        if current.Part then
          if plan.added[path] then plan.cost -= undraw(plan, plan.added[path]) else plan.out[#plan.out + 1] = current.Part.Id end
        end
        plan.machine = after
        plan.cost += draw(plan, want)
        plan.added[path] = want
      end
    end
  end
  plan.supported = support(plan, allow)
  return plan
end
-- What a rack node of a case makes full, with the strongest card the shop sells for it now (0: not a node, or no card)
function G.nodeTf(caseId)
  local cache = designs()
  cache.nodes = cache.nodes or {}
  local hit = cache.nodes[caseId]
  if hit then return hit end
  local M = BA.core("Machine")
  local row = BA.row(caseId)
  local empty = row and row.Form == "Server" and M and BA.ask(M.New, caseId)
  local slots, form = 0, nil
  for _, socket in ipairs(type(empty) == "table" and BA.sockets(empty) or {}) do
    if socket.Kind == "Gpu" then
      slots += 1
      form = socket.Form
    end
  end
  local card = slots > 0 and G.bestFor("Gpu", form)
  local tf = card and slots * measure(card) or 0
  cache.nodes[caseId] = tf
  return tf
end
-- the strongest node the shop sells the case and a card of now, what it makes, and whether it is liquid-cooled
function G.bestNode()
  local cache = designs()
  if cache.node == nil then
    local best, bestTf
    for id, row in pairs(BA.rows()) do
      if row.Kind == "Case" and row.Form == "Server" and BA.buyable(id) then
        local tf = G.nodeTf(id)
        if tf > 0 and (not best or tf > bestTf) then best, bestTf = id, tf end
      end
    end
    cache.node, cache.nodeTf = best or false, bestTf or 0
  end
  if not cache.node then return nil, 0, false end
  return cache.node, cache.nodeTf, (BA.row(cache.node) or {}).Liquid == true
end
-- A node design the best one makes at least twice as much as, once that one can run here (a liquid node: a pod's loop is
-- live). Then no more of the old one are bought, and its racks go as the new ones need their bays (the racks part). The big
-- warehouse: a Corbel N4 makes 1,600 TF, a Corbel L8 12,800 on the same rail.
function G.oldNode(caseId, W)
  if not G.bestMode() then return false end
  local row = BA.row(caseId)
  if not (row and row.Form == "Server") or row.Exclusive then return false end
  local best, tf, liquid = G.bestNode()
  if not best or best == caseId then return false end
  if liquid and not (BA.racks and BA.racks.anyLoop(W or BA.W)) then return false end
  return G.nodeTf(caseId) * 2 <= tf
end
-- The case of the next new machine the room builds: the rack node with the most compute where nodes are built, else the
-- best floor case (the Lattice 6 from the Loft on)
function G.nextCase()
  if G.serverPossible then
    local M = BA.core("Machine")
    local best, bestTf
    for id, row in pairs(BA.rows()) do
      if row.Kind == "Case" and row.Form == "Server" and BA.buyable(id) then
        local empty = M and BA.ask(M.New, id)
        local slots, form = 0, nil
        for _, socket in ipairs(type(empty) == "table" and BA.sockets(empty) or {}) do
          if socket.Kind == "Gpu" then
            slots += 1
            form = socket.Form
          end
        end
        local card = G.bestFor("Gpu", form)
        local tf = card and slots * measure(card) or 0
        if tf > 0 and (not best or tf > bestTf) then best, bestTf = id, tf end
      end
    end
    if best then return best end
  end
  return (G.floorBest())
end
-- A new machine of a case (the best floor case when none is named), built from what is here and the shop's best: its
-- target from an empty case (nil when none can be had)
function G.newDesign(stock, caseId)
  local case = caseId or G.floorBest()
  local M = BA.core("Machine")
  local empty = case and M and BA.ask(M.New, case)
  if type(empty) ~= "table" then return nil end
  local plan = G.target(empty, stock, true)
  plan.cost += draw(plan, case)
  plan.case = case
  return plan.supported and plan or nil
end
-- Building a machine to its full from the parts lying here, in an order that gets there: a fourth card in a node that
-- has three fans drops it to half speed until the fourth fan is in, and the fan alone gains nothing, so one-step moves
-- never did either (measured 2026-12-16: 910 TF -> 655 TF with the card first). The target is worked out on the game's
-- own machine (every empty card slot with the strongest card on hand, then the supply, RAM and air those need, from what
-- is on hand); its next step is fitted: supports first, then the rest, cards last.
local STEP_ORDER = { Motherboard = 1, Cpu = 2, Cooler = 3, Psu = 4, Ram = 5, Fan = 6, Storage = 7, Gpu = 8 }
function G.bestBuild(W)
  local onHand, byId = {}, {}
  local bestOnly = G.bestMode()
  for _, part in ipairs(W.loose) do
    local refusedAt = G.refused[part.uid]
    local row = BA.row(part.id)
    if part.state == "Loose" and part.id and FIT[part.kind] and not (refusedAt and os.clock() - refusedAt < 30) and not (G.covered or {})[part.uid]
      and (not bestOnly or (row and G.bestClass(part.id, row.Form))) then
      onHand[part.id] = (onHand[part.id] or 0) + 1
      byId[part.id] = byId[part.id] or {}
      table.insert(byId[part.id], part)
    end
  end
  if not next(onHand) then return nil end
  -- (the rest of an open pack counts too: each part comes up as the one before it goes in)
  for id, count in pairs(BA.packed(W, true)) do
    if byId[id] then onHand[id] += count end
  end
  local best
  for _, machine in ipairs(W.machines) do
    if machine.placed and not machine.racked and not G.retired[machine.uid] and not (bestOnly and G.oldMachine(machine)) then
      local m = BA.machineOf(machine.model)
      if m and not G.standard(m).ok then
        local base = value(m)
        local plan = newPlan(m, onHand)
        local path
        for _, socket in ipairs(BA.sockets(m)) do
          if socket.Kind == "Gpu" and not socket.Part then path = socket.Path break end
        end
        if path then
          local cards = {}
          for id, count in pairs(onHand) do
            local row = BA.row(id)
            -- (a node's slots take rack cards only: a spare tower card would hold one for good)
            if row and row.Kind == "Gpu" and count > 0 and (not machine.server or row.Form) then cards[#cards + 1] = id end
          end
          local card = G.strongestCard(m, onHand, cards)
          if card then G.fillCards(plan, card) end
        end
        support(plan, false)
        local gain = value(plan.machine) - base
        local swap
        if gain <= 0.5 then
          -- (a tower card in a node's slot: swapped for the strongest rack card on hand, with what that then needs)
          local wrong = G.standard(m).wrong
          if wrong then
            local cards = {}
            for id, count in pairs(onHand) do
              local row = BA.row(id)
              if row and row.Kind == "Gpu" and count > 0 and row.Form == wrong.Form then cards[#cards + 1] = id end
            end
            local emptied = BA.without(m, wrong.Path)
            local card = emptied and G.strongestCard(emptied, onHand, cards)
            local after = card and BA.with(emptied, wrong.Path, card)
            if after then
              plan = newPlan(after, onHand)
              plan.stock[card] -= 1
              support(plan, false)
              gain = value(plan.machine) - base
              swap = { part = byId[card][1], path = wrong.Path, out = wrong.Part }
            end
          end
        end
        if next(plan.buys) == nil and gain > 0.5 then
          local step
          for target, id in pairs(plan.added or {}) do
            local current
            for _, socket in ipairs(BA.sockets(m)) do
              if socket.Path == target then current = socket end
            end
            local row = BA.row(id)
            local part = byId[id] and byId[id][1]
            if current and not current.Part and part and row then
              local rank = STEP_ORDER[row.Kind] or 9
              if not step or rank < step.rank then step = { rank = rank, part = part, path = target } end
            end
          end
          if step and (not best or gain > best.gain) then
            best = { gain = gain, machine = machine, part = step.part, path = step.path }
          elseif swap and (not best or gain > best.gain) then
            best = { gain = gain, machine = machine, part = swap.part, path = swap.path, out = swap.out }
          end
        end
      end
    end
  end
  return best
end
-- the card slots a machine has (a tower 1 or 2, an open frame 6, a node 4)
function G.cardSlots(machine)
  local count = 0
  for _, socket in ipairs(BA.sockets(machine)) do
    if socket.Kind == "Gpu" then count += 1 end
  end
  return count
end
-- Puts `id` in up to `count` empty card slots of the plan's machine (all of them when nil). How many went in.
function G.fillCards(plan, id, count)
  local placed = 0
  for _, socket in ipairs(BA.sockets(plan.machine)) do
    if count and placed >= count then break end
    if socket.Kind == "Gpu" and not socket.Part then
      local after = BA.with(plan.machine, socket.Path, id)
      if after then
        plan.machine = after
        plan.cost += draw(plan, id)
        plan.added[socket.Path] = id
        placed += 1
      end
    end
  end
  return placed
end
-- a server node's machine table: its card slots are rack-form
function G.isServer(machine)
  for _, socket in ipairs(BA.sockets(machine)) do
    if socket.Kind == "Gpu" and socket.Form == "Rack" then return true end
  end
  return false
end
-- the strongest card of `ids` a machine's first card slot takes
function G.strongestCard(machine, stock, ids)
  local path
  for _, socket in ipairs(BA.sockets(machine)) do
    if socket.Kind == "Gpu" and not socket.Part then path = socket.Path break end
  end
  if not path then return nil end
  local best, bestMeasure
  for _, id in ipairs(ids) do
    if BA.with(machine, path, id) and (not best or measure(id) > bestMeasure) then best, bestMeasure = id, measure(id) end
  end
  return best
end
-- what the racks and the tools are, for "May buy"
G.RACK_IDS = { RackR4 = true, RackR4L = true, RackCord = true, PatchPower = true, PatchNet = true, NodeBuilt = true, NodeL8Built = true,
  NodeGenABuilt = true, NodeGenBBuilt = true, CoolantHose = true, FiberLead = true }
G.TOOL_IDS = { PowerStrip = true, DropSplitter = true, DryerSplitter = true, NetSwitch = true, RoomAC = true, BoxFan = true, CableClamp = true }
-- machines taken apart for better ones (heat or watts were short): never refitted
G.retired = {}
function G.retire(uid)
  if G.retired[uid] then return end
  G.retired[uid] = true
  local list = {}
  for _, old in ipairs(Config.get("buildai.retiredList") or {}) do
    if old ~= uid then list[#list + 1] = old end
  end
  list[#list + 1] = uid
  while #list > 60 do table.remove(list, 1) end
  Config.set("buildai.retiredList", list)
end
-- Every way to add compute: a better card in one socket of a machine standing (with what it then needs), a machine
-- finished or refilled to its full, or a new machine (the parts to boot it, every card slot full, its leads), or a
-- ready-built node. Each says what it gains, what it costs, and whether it is "best-class": every card it buys is the
-- strongest the shop sells for that socket now. The others are "lesser": bought only when saving for the best would
-- take longer than "Longest wait" (a weaker card bought now is swapped out later at half its price).
-- the strongest card the shop sells now for a socket of a machine (the socket emptied first), or nil
function G.strongestBuyable(machine, path)
  local best, bestMeasure
  for id, row in pairs(BA.rows()) do
    if row.Kind == "Gpu" and BA.buyable(id) and (not best or measure(id) > bestMeasure) and BA.with(machine, path, id) then
      best, bestMeasure = id, measure(id)
    end
  end
  return best
end
-- the classes worth a ready-built order now: bought ready-built when its markup over the parts costs less than
-- "Ready-built within" minutes of income (it comes built in a minute; by hand it is sixteen boxes and fifteen fits)
function G.prebuiltWanted(O)
  local out = {}
  if not (O.prebuilt and O.kinds.Racks) then return out end
  local income = BA.economy().incomePerMin
  for id, class in pairs(BA.classes()) do
    if class.prebuilt and class.server and BA.buyable(class.prebuilt) and BA.classBuyable(class) then
      local markup = BA.price(class.prebuilt) - class.price
      -- ("Always ready-built": whenever the shop sells one, whatever its markup)
      if O.prebuiltAlways or markup <= income * (O.prebuiltMinutes or 5) then out[id] = class end
    end
  end
  return out
end
function G.candidates(W, O)
  local stock = G.stock(W)
  local out = {}
  local sellBack = (O.sell and 0.5) or 0
  local allowGpu, allowRam, allowPsu, allowFan, allowCore = O.kinds.Gpu, O.kinds.Ram, O.kinds.Psu, O.kinds.Fan, O.kinds.Core
  local function allowed(id)
    local row = BA.row(id)
    if G.RACK_IDS[id] then return O.kinds.Racks end
    if G.TOOL_IDS[id] then return O.kinds.Tools end
    if not row then return true end
    local kind = row.Kind
    if kind == "Rack" then return O.kinds.Racks end
    if kind == "Gpu" then return allowGpu end
    if kind == "Ram" then return allowRam end
    if kind == "Psu" then return allowPsu end
    if kind == "Fan" then return allowFan end
    return allowCore
  end
  local function finish(plan, label, base, machineEntry, extra, flags)
    local tf, draw = select(2, value(plan.machine))
    local gain = tf - base.tf
    if gain <= 0 then return end
    -- (everything already on hand: the fitter's work, not the shop's)
    if next(plan.buys) == nil then return end
    for id in pairs(plan.buys) do
      if not allowed(id) or not BA.buyable(id) then return end
    end
    local cost = plan.cost + (extra or 0)
    for _, id in ipairs(plan.out) do cost -= BA.price(id) * sellBack end
    local candidate = { label = label, gain = gain, cost = math.max(cost, 1), buys = plan.buys, machine = machineEntry,
      draw = draw - base.draw, perDollar = gain / math.max(cost, 1), new = machineEntry == nil, server = plan.server, slot = plan.rackSlot,
      perWatt = gain / math.max(draw - base.draw, 1) }
    candidate.slotWhy = plan.slotWhy
    for key, flag in pairs(flags or {}) do candidate[key] = flag end
    out[#out + 1] = candidate
  end
  -- (1) machines standing: a better card in the weakest socket, a machine slowed or short brought to its full, a node on
  -- a rail refilled (it comes off its rail for that: the racks part does it once the parts are here)
  for _, machine in ipairs(W.machines) do
    -- (a racked node short of a drive or a supply only: finished through its hot-swap bays)
    local hotOnly, refill = false, false
    if machine.racked and not G.retired[machine.uid] then
      local std = G.standard(BA.machineOf(machine.model))
      hotOnly = not std.boots and std.cards and std.ram and std.air and G.HOT_NEEDS[std.need or ""] == true
      refill = not std.ok and not hotOnly
    end
    -- (nothing is bought for an old case: it is taken apart for open frames)
    local usable = machine.placed and not G.retired[machine.uid] and not G.oldMachine(machine) and (not machine.racked or hotOnly or refill)
      and (G.placedWell(W, machine) or machine.server)
    local m = usable and BA.machineOf(machine.model)
    if m and hotOnly then
      local plan = newPlan(m, stock)
      local before = select(2, value(m))
      if support(plan, true) then finish(plan, "Finish " .. tostring(machine.title or "a node") .. " on its rail", { tf = before, draw = select(3, value(m)) }, machine, nil, { repair = true }) end
      m = nil
    end
    if m and machine.server then
      -- (a node: every card slot filled with the strongest rack card it takes, then what those need. On a rail it
      -- cannot take cards or RAM: those plans carry `unrack`)
      local std = G.standard(m)
      if not std.ok then
        local _, baseTf, baseDraw = value(m)
        local plan = newPlan(m, stock)
        -- (tower cards in its rack-card slots come out first: sold, or kept for a tower)
        for _, socket in ipairs(BA.sockets(m)) do
          if socket.Kind == "Gpu" and G.wrongCard(socket) then
            local emptied = BA.without(plan.machine, socket.Path)
            if emptied then
              plan.machine = emptied
              plan.out[#plan.out + 1] = socket.Part.Id
            end
          end
        end
        local path
        for _, socket in ipairs(BA.sockets(plan.machine)) do
          if socket.Kind == "Gpu" and not socket.Part then path = socket.Path break end
        end
        local card = path and G.strongestBuyable(plan.machine, path)
        if card then G.fillCards(plan, card) end
        if support(plan, true) and G.standard(plan.machine).ok then
          finish(plan, (machine.racked and "Refill " or "Finish ") .. tostring(machine.title or "a node"), { tf = baseTf, draw = baseDraw }, machine, nil,
            { unrack = machine.racked or nil, repair = true })
        end
      end
      m = nil
    end
    if m then
      local baseValue, baseTf, baseDraw = value(m)
      local base = { tf = baseTf, draw = baseDraw }
      local bestOnly = G.bestMode()
      -- (its target in one plan: every card slot with the best card, junk cards out, the supply, RAM and air those need.
      -- A machine down or slowed is a repair: it holds a place and an outlet and earns little for them)
      if bestOnly then
        local plan = G.target(m, stock, true)
        if plan.supported then
          local std = G.standard(m)
          finish(plan, "Build " .. tostring(machine.title or "a machine") .. " to its best", base, machine, nil,
            { repair = (baseValue < 1e6 or not (std.ram and std.air)) or nil, target = true })
        end
      end
      -- (the card sockets are alike: only the emptiest or weakest one is tried)
      local weakest, weakestMeasure
      for _, socket in ipairs(BA.sockets(m)) do
        if socket.Kind == "Gpu" then
          local current = socket.Part and measure(socket.Part.Id) or 0
          if not weakest or current < weakestMeasure then weakest, weakestMeasure = socket, current end
        end
      end
      if weakest then
        local emptied = weakest.Part and BA.without(m, weakest.Path) or m
        local strongest = emptied and G.strongestBuyable(emptied, weakest.Path)
        for _, id in ipairs(options("Gpu", stock, true, true)) do
          if measure(id) > weakestMeasure then
            local plan = newPlan(m, stock)
            local after = emptied and BA.with(emptied, weakest.Path, id)
            if after then
              if weakest.Part then plan.out[#plan.out + 1] = weakest.Part.Id end
              plan.machine = after
              plan.cost += draw(plan, id)
              if support(plan, true) then
                -- (lesser: a card weaker than the best, bought only past "Longest wait"; a junk card on hand is lesser too)
                local lesser
                if bestOnly then lesser = id ~= strongest and not G.bestClass(id, weakest.Form)
                else lesser = id ~= strongest and (stock[id] or 0) == 0 end
                finish(plan, string.format("%s in %s", BA.name(id), machine.title or "a machine"), base, machine, nil, { lesser = lesser or nil })
              end
            end
          end
        end
      end
      -- (a machine that boots but runs slowed: its cards want more RAM, or its draw more airflow, than it has)
      if baseValue >= 1e6 then
        local std = G.standard(m)
        if not (std.ram and std.air) then
          local plan = newPlan(m, stock)
          if support(plan, true) then finish(plan, "Tune " .. tostring(machine.title or "a machine") .. " to full speed", base, machine, nil, { repair = true }) end
        end
      end
      -- (a machine that does not boot yet, all its cards the best: only what it lacks to run. One with a weaker card is
      -- brought up by its target, never finished round the junk)
      if baseValue < 1e6 and bestOnly then
        local hasCard, junk = false, false
        for _, socket in ipairs(BA.sockets(m)) do
          if socket.Kind == "Gpu" and socket.Part then
            hasCard = true
            if not G.bestClass(socket.Part.Id, socket.Form) then junk = true end
          end
        end
        if hasCard and not junk then
          local plan = newPlan(m, stock)
          if support(plan, true) then finish(plan, "Get " .. tostring(machine.title or "a machine") .. " running", base, machine, nil, { repair = true }) end
        end
      end
      -- (the old way, "Only the best parts" off: what it is missing, with the strongest card it takes when it has none)
      if baseValue < 1e6 and not bestOnly then
        local hasCard, path = false, nil
        for _, socket in ipairs(BA.sockets(m)) do
          if socket.Kind == "Gpu" and socket.Part then hasCard = true end
          if socket.Kind == "Gpu" and not socket.Part and not path then path = socket.Path end
        end
        local cards = { false }
        if not hasCard then
          cards = {}
          local strongest = path and G.strongestBuyable(m, path)
          for _, id in ipairs(options("Gpu", stock, true)) do
            if id == strongest or (stock[id] or 0) > 0 then cards[#cards + 1] = id end
          end
        end
        for _, gpuId in ipairs(cards) do
          local plan = newPlan(m, stock)
          plan.gpu = gpuId or nil
          if support(plan, true) then
            finish(plan, "Finish " .. tostring(machine.title or "a machine") .. (gpuId and (" with " .. BA.name(gpuId)) or ""), base, machine, nil, { repair = true })
          end
        end
      end
    end
  end
  -- (2) a new machine: each case and board the shop has, every card slot filled with the strongest card it takes (and,
  -- for towers and frames, with other cards too, as lesser options). Worked out again every 20 s, or when the
  -- generation, the building, the stock or the unlocks change.
  local data = BA.data()
  local handBuilt = 0
  for _ in pairs(data and type(data.HandBuilt) == "table" and data.HandBuilt or {}) do handBuilt += 1 end
  local readyBuilt = G.prebuiltWanted(O)
  local readyKey = {}
  for id in pairs(readyBuilt) do readyKey[#readyKey + 1] = id end
  table.sort(readyKey)
  local signature = string.format("%d|%s|%d|%d|%d|%s|%s|%s", BA.gen(), BA.tier(), #W.loose, #W.boxes, handBuilt, table.concat(readyKey, ","), tostring(O.fullBuilds),
    tostring(BA.racks ~= nil and BA.racks.anyLoop(W)))
  -- (no new machine while one already bought still does not boot: it is finished first)
  local unfinished = false
  -- (two minutes at most for each: one machine stuck short of a part never holds every other plan back)
  G.unfinishedSince = G.unfinishedSince or {}
  for _, machine in ipairs(W.machines) do
    -- (only one that can run once built: a node, or a machine its leads reach)
    local m = not G.retired[machine.uid] and not G.oldMachine(machine) and (machine.server or G.placedWell(W, machine)) and BA.machineOf(machine.model)
    if m and select(4, value(m)) == false then
      G.unfinishedSince[machine.uid] = G.unfinishedSince[machine.uid] or os.clock()
      if os.clock() - G.unfinishedSince[machine.uid] < 120 then unfinished = true end
    else
      G.unfinishedSince[machine.uid] = nil
    end
  end
  G.unfinished = unfinished
  -- (nor in the two minutes after one was bought: its parts are counted as stock until its case lands, and a second
  -- one would be planned on them)
  if os.clock() - (G.newBoughtAt or -math.huge) < 120 then unfinished = true end
  if unfinished then
    -- (nothing new while one is still being built)
  elseif G.newCache and G.newCache.signature == signature and os.clock() - G.newCache.at < 20 then
    for _, candidate in ipairs(G.newCache.list) do out[#out + 1] = candidate end
  elseif O.newMachines and allowCore then
    -- (the stock a new machine may count as free: what the machines here will not take for their own builds. Before
    -- 2026-12-18 a third open frame was planned on four Ateliers the second frame was about to take)
    local free = table.clone(stock)
    -- (a ready-built node on its way is a machine of its own, waiting for its rail: never the "free part" of the next one.
    -- 2026-12-19: with eight on the way no node seemed left to buy, so open frames were planned for the big warehouse)
    for _, class in pairs(BA.classes()) do
      if class.prebuilt then free[class.prebuilt] = nil end
    end
    if G.bestMode() then
      for _, machine in ipairs(W.machines) do
        local m = machine.placed and not G.retired[machine.uid] and not G.oldMachine(machine) and BA.machineOf(machine.model)
        if m then
          for id, count in pairs(G.target(m, stock, true).used) do free[id] = math.max(0, (free[id] or 0) - count) end
        end
      end
    end
    local first = #out + 1
    local M = BA.core("Machine")
    local racks = BA.racks
    for _, caseId in ipairs(options("Case", free, true)) do
      local caseRow = BA.row(caseId)
      -- (towers and open frames stand on the floor; a server node goes on a rack's rail: the racks part says where,
      -- and what it still needs for it: a rack, its cord, patch leads, an uplink lead, a coolant hose)
      local server = caseRow ~= nil and caseRow.Form == "Server"
      -- (never an old case: a Stanza Mini or Mid once the Lattice 6 is for sale)
      if caseRow and (not caseRow.Form or (server and racks and O.kinds.Racks)) and not G.oldCase(caseId) and not (server and G.oldNode(caseId, W)) then
        local empty = M and BA.ask(M.New, caseId)
        if type(empty) == "table" then
          for _, boardId in ipairs(options("Motherboard", free, true)) do
            local withBoard = BA.with(empty, "Board", boardId)
            if withBoard then
              local slots = G.cardSlots(withBoard)
              local firstPath, firstForm
              for _, socket in ipairs(BA.sockets(withBoard)) do
                if socket.Kind == "Gpu" and not socket.Part then
                  firstPath, firstForm = socket.Path, socket.Form
                  break
                end
              end
              local strongest = firstPath and G.strongestBuyable(withBoard, firstPath)
              -- (a ready-built one of this class is ordered instead: the hand-built one is not offered)
              local readyClass
              for _, class in pairs(readyBuilt) do
                if class.case == caseId and class.card == strongest then readyClass = class end
              end
              -- ("Only the best parts": only best-class cards, never a weaker one in a new machine)
              for _, gpuId in ipairs(readyClass and {} or options("Gpu", free, true, not G.bestMode())) do
                -- (enough of a card on hand fills a new machine for free, but only a best-class one: a junk card in a new
                -- machine holds its place for good)
                local best = gpuId == strongest or ((free[gpuId] or 0) >= slots and (not G.bestMode() or G.bestClass(gpuId, firstForm)))
                -- (a node's rail and its cards are for good once racked: only full, only the strongest card)
                local counts
                if server then counts = best and { slots } or {}
                elseif G.bestMode() then
                  -- (the full machine, and with fewer cards for when heat or the cash holds the full one back: best parts
                  -- all the same, its target fills the empty slots later)
                  counts = {}
                  for n = slots, 1, -1 do counts[#counts + 1] = n end
                elseif best or O.fullBuilds == false then counts = slots > 1 and (O.fullBuilds == false and { 1, slots } or { slots }) or { 1 }
                else counts = { slots } end
                for _, count in ipairs(counts) do
                  local plan = newPlan(withBoard, free)
                  plan.cost += draw(plan, caseId) + draw(plan, boardId)
                  if count > 0 and G.fillCards(plan, gpuId, count) >= count and support(plan, true) then
                    local label = string.format("New %s with %s%s", BA.name(caseId), count > 1 and (count .. "x ") or "", BA.name(gpuId))
                    local flags = { lesser = (not best) or nil, liquid = caseRow.Liquid == true or nil, case = caseId }
                    if server then
                      local extra = racks.planNode(W, plan, draw, caseRow.Liquid == true)
                      if extra then
                        plan.server = true
                        finish(plan, label, { tf = 0, draw = 0 }, nil, extra, flags)
                      end
                    else
                      -- (its leads: spare ones first)
                      local leads = 0
                      local runner = BA.runner
                      if not (runner and runner.spareLead(W, "Power")) then plan.buys.PowerLead = (plan.buys.PowerLead or 0) + 1 leads += BA.price("PowerLead") end
                      if not (runner and runner.spareLead(W, "Net")) then plan.buys.NetLead = (plan.buys.NetLead or 0) + 1 leads += BA.price("NetLead") end
                      finish(plan, label, { tf = 0, draw = 0 }, nil, leads, flags)
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
    -- (3) ready-built nodes: one shop item, built and tested; it needs a rail like any node
    for id, class in pairs(readyBuilt) do
      local machine = M and BA.ask(M.New, class.case)
      for _, row in ipairs(machine and class.parts or {}) do
        if machine then machine = BA.with(machine, row.Socket, row.Part) end
      end
      if machine and racks and not G.oldNode(class.case, W) then
        local plan = newPlan(machine, free)
        plan.cost += draw(plan, class.prebuilt)
        local extra = racks.planNode(W, plan, draw, class.liquid)
        if extra then
          plan.server = true
          finish(plan, "Ready-built " .. tostring(class.name), { tf = 0, draw = 0 }, nil, extra, { prebuilt = id, liquid = class.liquid or nil })
        end
      end
    end
    local list = {}
    for index = first, #out do list[#list + 1] = out[index] end
    G.newCache = { signature = signature, at = os.clock(), list = list }
  end
  table.sort(out, function(a, b) return a.perDollar > b.perDollar end)
  return out
end
-- The share of a liquid node's draw that stays in the room: its pod's loop carries the rest out (Balancing.Core.Heat.Loop
-- Share 0.9). Counted whole before 2026-12-19: seven liquid nodes and the big warehouse was "too hot" for the next one.
function G.heatOf(draw, liquid)
  if not liquid then return draw end
  local heat = BA.bal("Heat")
  local share = heat and type(heat.Loop) == "table" and tonumber(heat.Loop.Share) or 0.9
  return draw * (1 - share)
end
-- The room's limits on a candidate: watts on the circuits, heat, free ports. ok, why not
function G.fits_(W, candidate)
  local runner = BA.runner
  local pending, pendingHeat = G.pendingDraw(W)
  local thermo = G.thermometer(W)
  local site = (thermo and tonumber(thermo:GetAttribute("HeatWatts")) or G.siteDraw(W)) + pendingHeat
  if site + G.heatOf(candidate.draw, candidate.liquid) > G.heatRoom(W) * (G.O.heatShare or 0.95) then return false, "heat" end
  -- (a main breaker over the whole site, the warehouse's 72 kW: everything on it, the AC too)
  local main = G.mainCircuit(W)
  if main and runner and main.capacity * runner.SHARE - main.watts - pending < candidate.draw then return false, "power" end
  if candidate.new and candidate.server then
    -- (a rail on a rack with room on its drop, or a bay for a new rack: the racks part worked it out with the plan)
    local slot = candidate.slot
    if not slot then return false, candidate.slotWhy or "bays" end
    local room = runner and runner.room(W, slot.circuit) or 0
    if room - (slot.pending or 0) < candidate.draw then return false, "power" end
    if slot.needUplink and G.freePorts(W, "Net") < 1 then return false, "network" end
  elseif candidate.new then
    -- (the free ports, less the ones machines already standing unwired will take)
    local waiting = 0
    for _, machine in ipairs(W.machines) do
      if not machine.server and not G.retired[machine.uid] and W.used[machine.uid .. "/Power"] == nil then waiting += 1 end
    end
    if G.freePorts(W, "Net") - waiting < 1 then return false, "network" end
    local noOutlet = G.freePorts(W, "Power") - waiting < 1
    if noOutlet or G.bestRoom(W) < candidate.draw then
      -- (no outlet that carries it: a free dryer outlet or rack drop made into four sockets by a splitter, bought with
      -- the plan. The Loft's 1,905 W open frame fits no 1,800 W wall circuit, only the 7,200 W dryer outlet: before
      -- 2026-12-18 it was held back for "power" for good)
      local via = G.splitterFor(W, candidate.draw)
      if via then return true, nil, via end
      return false, noOutlet and "outlets" or "power"
    end
  elseif candidate.machine and runner then
    local circuitId = runner.machineCircuit(W, candidate.machine)
    local room, circuit = runner.room(W, circuitId)
    if circuit and room < candidate.draw then return false, "power" end
  end
  return true
end
-- A free dryer outlet or rack drop with room for `draw` that a splitter makes into four sockets: { id, port, free }
-- (free: one of that splitter is here or on its way already, not set up). nil when there is none, or tools may not be
-- bought.
function G.splitterFor(W, draw)
  local K = BA.racks
  local runner = BA.runner
  if not (K and runner and G.O and G.O.kinds.Tools) then return nil end
  for _, port in ipairs(K.splitterDrops(W)) do
    local id = port.type == "Power240" and "DryerSplitter" or "DropSplitter"
    if runner.room(W, port.circuit) >= draw then
      local have = K.haveUnset(W, id)
      if have or BA.buyable(id) then return { id = id, port = port, free = have } end
    end
  end
  return nil
end
-- the main breaker, where there is one (it carries every other circuit)
function G.mainCircuit(W)
  for _, circuit in ipairs(BA.runner and BA.runner.circuits(W) or {}) do
    if circuit.capacity >= 50000 and string.find(tostring(circuit.label or ""), "Main") then return circuit end
  end
  return nil
end
-- the watts of what is built but not running yet (a node waiting for its rail, a machine waiting for a lead): the heat
-- is coming, so it is counted now
function G.pendingDraw(W)
  local total, heat = 0, 0
  for _, machine in ipairs(W.machines) do
    if not machine.running and not G.retired[machine.uid] then
      local _, draw, boots = BA.rate(BA.machineOf(machine.model))
      if boots then
        total += draw or 0
        heat += G.heatOf(draw or 0, machine.liquid)
      end
    end
  end
  return total, heat
end
-- The plan now. Only best-class plans (the strongest parts the shop sells: nothing bought now is swapped out later),
-- the most compute per dollar first; the best one the cash covers is bought. When none is covered it waits and saves,
-- unless saving would take longer than "Longest wait": then the best lesser plan the cash covers. Nothing that only adds
-- compute is bought while the paid TF is at the model's cap and the next model cannot train here (it would earn
-- nothing): the cash goes to the move. Repairs that restore an incomplete machine stay eligible.
function G.choose(W, O)
  local candidates = G.candidates(W, O)
  -- (where a server node can be built, no new tower or frame: a node gives more per place, per watt of heat, and per
  -- router port)
  local serverPossible = false
  for _, candidate in ipairs(candidates) do
    if candidate.server then serverPossible = true break end
  end
  -- (nor in any building with rack bays while the shop sells a node, whatever holds the next node back just now)
  if not serverPossible and O.kinds.Racks and BA.racks and G.bestNode() and #BA.racks.bays(W) > 0 then serverPossible = true end
  G.serverPossible = serverPossible
  if serverPossible then
    local kept = {}
    for _, candidate in ipairs(candidates) do
      if candidate.server or not candidate.new then kept[#kept + 1] = candidate end
    end
    candidates = kept
  end
  -- (the cap: compute past it earns only while a run trains it, or in a contract)
  local econ = BA.economy()
  local waits, waitsFor = BA.nextWaits()
  G.hold = nil
  if O.holdAtCap ~= false and waits and econ.cap > 0 and econ.paid >= econ.cap * 0.999 then
    G.hold = waitsFor
    -- Repairs still restore missing cards, RAM or boot parts; only expansion waits for the move.
    local repairs = {}
    for _, candidate in ipairs(candidates) do
      if candidate.repair then repairs[#repairs + 1] = candidate end
    end
    candidates = repairs
  end
  local limits = {}
  local heatBlocked, bayBlocked, roomBlocked
  local fitting = {}
  for _, candidate in ipairs(candidates) do
    local ok, why, via = G.fits_(W, candidate)
    if ok and not G.planOk(W, candidate) then
      limits["bought already"] = (limits["bought already"] or 0) + 1
    elseif ok then
      -- (it fits through a splitter still to buy: the splitter is in the plan, its price in the cost. A copy: the new
      -- machines' list is cached)
      if via and not via.free then
        local copy = table.clone(candidate)
        copy.buys = table.clone(candidate.buys)
        copy.buys[via.id] = (copy.buys[via.id] or 0) + 1
        copy.cost = candidate.cost + BA.price(via.id)
        copy.perDollar = copy.gain / math.max(copy.cost, 1)
        copy.label = candidate.label .. " + " .. BA.name(via.id)
        candidate = copy
      end
      fitting[#fitting + 1] = candidate
    else
      limits[why] = (limits[why] or 0) + 1
      -- (the best of what only heat holds back: the racks part weighs an AC or retiring a weak machine for it; the
      -- best held back by anything the room lacks: retiring a weak machine may free it. Never a lesser plan: on
      -- 2026-12-18 a tower was retired, its upgrade just bought, for an open frame of Apex 40s)
      local worthIt = not (G.bestMode() and candidate.lesser)
      if why == "heat" and worthIt and (not heatBlocked or candidate.gain > heatBlocked.gain) then heatBlocked = candidate end
      if why == "bays" and not bayBlocked then bayBlocked = candidate end
      if (why == "network" or why == "power" or why == "bays" or why == "outlets") and candidate.new and worthIt and (not roomBlocked or candidate.gain > roomBlocked.gain) then
        roomBlocked = candidate
        roomBlocked.why = why
      end
    end
  end
  G.heatBlocked, G.bayBlocked, G.roomBlocked = heatBlocked, bayBlocked, roomBlocked
  G.limits = limits
  G.candidateCount = #candidates
  -- (new machines: only the design that gives the most compute in one place, among the ones the room takes; a smaller
  -- one would hold that place for good)
  local topNew = 0
  for _, candidate in ipairs(fitting) do
    if candidate.new and not candidate.lesser then topNew = math.max(topNew, candidate.gain) end
  end
  -- (a far stronger design that only waits for its pod's liquid loop, which the electrician fits in minutes: the bays
  -- and the cash are kept for it, not filled with air nodes at an eighth of its compute)
  local waitingFor = 0
  for _, candidate in ipairs(candidates) do
    if candidate.new and not candidate.lesser and candidate.slotWhy == "loop" then waitingFor = math.max(waitingFor, candidate.gain) end
  end
  if waitingFor > topNew * 1.5 then topNew = waitingFor end
  G.waitingForLoop = waitingFor > 0 and waitingFor or nil
  -- (the next new machine of the best floor design, fitting or held back: the racks part takes old cases apart for it)
  G.frameAhead = nil
  if G.bestMode() then
    local design = G.floorBest()
    for _, candidate in ipairs(candidates) do
      if candidate.new and not candidate.server and not candidate.lesser and candidate.case == design and (not G.frameAhead or candidate.gain > G.frameAhead.gain) then
        G.frameAhead = candidate
      end
    end
  end
  local best, lesser = {}, {}
  for _, candidate in ipairs(fitting) do
    local smallNew = candidate.new and candidate.gain < topNew * 0.75
    -- ("Only the best parts": a plan with a weaker part is never bought, not even past "Longest wait": the owner,
    -- 2026-12-18, "never use anything old". A smaller machine of best parts is: it waits behind the best ones)
    if candidate.lesser and G.bestMode() then
      -- (dropped)
    elseif candidate.lesser or smallNew then lesser[#lesser + 1] = candidate else best[#best + 1] = candidate end
  end
  -- (a machine down or slowed holds a place and earns nothing for it: its repair first, then the most per dollar)
  table.sort(best, function(a, b)
    if (a.repair == true) ~= (b.repair == true) then return a.repair == true end
    return a.perDollar > b.perDollar
  end)
  table.sort(lesser, function(a, b) return a.perDollar > b.perDollar end)
  local budget = G.budget(O)
  G.waitMinutes = nil
  if O.bestOnly == false then
    -- (the old way: the most compute per dollar, any part)
    local all = table.clone(best)
    for _, candidate in ipairs(lesser) do all[#all + 1] = candidate end
    table.sort(all, function(a, b) return a.perDollar > b.perDollar end)
    for _, candidate in ipairs(all) do
      if candidate.cost <= budget then return candidate, all[1] end
    end
    return nil, all[1]
  end
  local top = best[1]
  for _, candidate in ipairs(best) do
    if candidate.cost <= budget then return candidate, top end
  end
  if top then
    -- (saving for it: how long at today's income)
    local perSecond = math.max(BA.rateNow or 0, econ.incomePerMin / 60, 0.01)
    G.waitMinutes = math.max(0, top.cost - budget) / perSecond / 60
    if (O.maxWait or 10) > 0 and G.waitMinutes > (O.maxWait or 10) then
      for _, candidate in ipairs(lesser) do
        if candidate.cost <= budget and not (G.waitingForLoop and candidate.new) then return candidate, top end
      end
    end
    return nil, top
  end
  -- (no best-class plan at all: the best lesser one, when the cash covers it; never a weak new machine while a far
  -- stronger one only waits for its loop)
  for _, candidate in ipairs(lesser) do
    if candidate.cost <= budget and not (G.waitingForLoop and candidate.new) then return candidate, lesser[1] end
  end
  return nil, lesser[1]
end
-- What stands built here: parts in sockets, machines, bolted racks. A plan bought three times in ten minutes while this did
-- not grow is not bought again for fifteen: its parts are here or on their way, something else keeps them from going in.
function G.installed(W)
  local count = #W.machines
  for _, entry in pairs(W.byUid) do
    if not entry.top then count += 1 end
  end
  for _, rack in ipairs(W.racks) do
    if rack.bolted then count += 1 end
  end
  for _, machine in ipairs(W.machines) do
    if machine.racked then count += 1 end
  end
  return count
end
G.planLog = {}
function G.planOk(W, candidate)
  local log = G.planLog[candidate.label]
  if not log then return true end
  local now = os.clock()
  if log.till then
    if now < log.till then return false end
    G.planLog[candidate.label] = nil
    return true
  end
  if now - log.at > 600 or G.installed(W) > log.installed then
    G.planLog[candidate.label] = nil
    return true
  end
  if log.n >= 3 then
    log.till = now + 900
    BA.note(string.format("Bought %s %d times and nothing went in: not again for 15 min.", candidate.label, log.n))
    return false
  end
  return true
end
function G.budget(O)
  return BA.cash() * (1 - (O.reserve or 0) / 100)
end
function G.buyPlan(plan)
  local spent = 0
  -- (machines and racks first, leads last: one the shop will not take now is ordered by the wiring when it is needed)
  local ids = {}
  for id in pairs(plan.buys) do ids[#ids + 1] = id end
  table.sort(ids, function(a, b)
    local la, lb = BA.cable(a) ~= nil, BA.cable(b) ~= nil
    if la ~= lb then return lb end
    return BA.price(a) > BA.price(b)
  end)
  for _, id in ipairs(ids) do
    local left = plan.buys[id]
    while left > 0 do
      local batch = math.min(left, 50)
      local ok, why, text, got = BA.buy(id, batch)
      -- (a lead it stopped buying, or part of a batch the shop had room for: the rest of the plan goes on, the wiring and
      -- the racks part order what is still missing)
      if not ok and (why == "Stopped" or BA.cable(id)) then break end
      if ok and got and got < batch then batch, left = got, got end
      if ok then
        G.boughtAt[id] = os.clock()
        G.recent[#G.recent + 1] = { id = id, count = batch, at = os.clock() }
        while #G.recent > 60 do table.remove(G.recent, 1) end
      end
      if not ok then
        BA.note(string.format("The shop said no to %s: %s", BA.name(id), tostring(text)))
        return spent > 0
      end
      spent += BA.price(id) * batch
      left -= batch
    end
  end
  G.bought += 1
  G.lastPlan = plan
  local log = G.planLog[plan.label]
  if log then log.n += 1 else G.planLog[plan.label] = { n = 1, at = os.clock(), installed = G.installed(BA.W or BA.scan()) } end
  -- (what was bought, kept with the settings for ten minutes: a reload must not forget it and sell the parts as junk.
  -- 2026-12-18: a whole open-frame kit was sold right after a reload and bought again for $20K)
  local now = os.time()
  local keep = {}
  for _, buy in ipairs(Config.get("buildai.recentBuys") or {}) do
    if type(buy) == "table" and now - (tonumber(buy.t) or 0) < 600 then keep[#keep + 1] = buy end
  end
  for id, count in pairs(plan.buys) do keep[#keep + 1] = { id = id, n = count, t = now } end
  while #keep > 80 do table.remove(keep, 1) end
  Config.set("buildai.recentBuys", keep)
  -- (a machine a plan was just bought for is not retired while its parts are on the way)
  if plan.machine and plan.machine.uid then G.planFor[plan.machine.uid] = os.clock() end
  -- (a ready-built one leaves no parts lying to be counted twice)
  if plan.new and not plan.prebuilt then G.newBoughtAt = os.clock() end
  BA.note(string.format("Bought for %s: %s (+%s TF).", BA.cashText(spent), plan.label, BA.short(plan.gain)))
  if spent >= BA.cash() * 0.3 then BA.toast("Bought", plan.label, "shopping-cart", "accent") end
  return true
end

-- ---------------------------------------------------------------- selling spares
-- A loose part that no machine standing can use and no plan wants: sold (Sell(uid), half its price back).
-- The parts the machines short of their full still take (each one's full build: every card slot with the strongest
-- card, the RAM, air and supply those need), by id: never sold. A refill's cards and fans were bought and then sold
-- 30 s later as "no machine gains from one alone" (2026-12-16, 24 plans bought, 25 parts sold).
function G.reserved(W)
  local out = {}
  local stock = G.stock(W)
  for _, machine in ipairs(W.machines) do
    local m = machine.placed and not G.retired[machine.uid] and BA.machineOf(machine.model)
    if m and not G.standard(m).ok then
      local plan = newPlan(m, stock)
      local path
      for _, socket in ipairs(BA.sockets(m)) do
        if socket.Kind == "Gpu" and (not socket.Part or G.wrongCard(socket)) then path = socket.Path break end
      end
      local emptied = path and (BA.without(m, path) or m)
      local card = emptied and G.strongestBuyable(emptied, path)
      if card then
        out[card] = true
        G.fillCards(plan, card)
      end
      support(plan, true)
      for _, id in pairs(plan.added or {}) do out[id] = true end
      for id in pairs(plan.buys) do out[id] = true end
      for id in pairs(plan.used) do out[id] = true end
    end
  end
  return out
end
function G.spare(W, O)
  local stockFit = G.bestFit(W)
  local wanted = G.reserved(W)
  local cosmeticWanted = G.cosmeticWanted(W)
  local cosmeticKept = {}
  if G.lastPlan then
    for id in pairs(G.lastPlan.buys) do wanted[id] = true end
  end
  -- (anything the planner bought in the last ten minutes was bought for a reason)
  for id, at in pairs(G.boughtAt) do
    if os.clock() - at < 600 then wanted[id] = true end
  end
  for _, part in ipairs(W.loose) do
    -- (a part it swapped out, after "Sell after"; any other part lying unused two minutes, the same way: the floor
    -- is kept clear)
    -- (a locked part, from a test, a gift or Robux, cannot be sold: Balancing.Core.SellLock)
    local cosmeticProtected = part.id and not wanted[part.id] and part.state == "Loose"
      and (cosmeticKept[part.id] or 0) < (cosmeticWanted[part.id] or 0)
    if cosmeticProtected then cosmeticKept[part.id] = (cosmeticKept[part.id] or 0) + 1 end
    if part.state == "Loose" and part.id and FIT[part.kind] and O.sellKinds[part.kind] and not wanted[part.id]
      and not cosmeticProtected and not part.locked then
      local seen = G.firstLoose[part.uid]
      local wait = G.swapped[part.uid] and (O.sellAfter or 12) or math.max(O.sellIdle or 30, O.sellAfter or 12)
      if not seen then
        G.firstLoose[part.uid] = os.clock()
      elseif os.clock() - seen > wait and not (stockFit and stockFit.part.uid == part.uid) then
        -- (still unused after a while the fitter had every chance: kept only if some machine would gain compute from
        -- it, or would boot with it; a stick of RAM no card needs is sold)
        local useful = false
        for _, machine in ipairs(W.machines) do
          local m = machine.placed and not G.retired[machine.uid] and BA.machineOf(machine.model)
          if m and not useful then
            local base = value(m)
            for _, socket in ipairs(BA.sockets(m)) do
              -- (a board only into an empty board socket: never as a swap)
              if socket.Kind == part.kind and (part.kind ~= "Motherboard" or not socket.Part) and (not socket.Part or measure(socket.Part.Id) < measure(part.id)) then
                local emptied = socket.Part and BA.without(m, socket.Path) or m
                local after = emptied and BA.with(emptied, socket.Path, part.id)
                if after and (value(after) - base >= 1000 or (base < 1e6 and value(after) >= 1e6)) then useful = true end
                -- (a stick or a fan that closes part of a machine's shortfall: the first of the two sticks a half-speed
                -- node needs gains nothing alone, and was sold for it on 2026-12-16)
                if after and not useful and SUPPORT[part.kind] then
                  local ramBefore, airBefore = shortOf(m)
                  local ramAfter, airAfter = shortOf(after)
                  if ramAfter < ramBefore or airAfter < airBefore then useful = true end
                end
              end
            end
          end
        end
        if not useful then return part end
      end
    end
  end
  return nil
end
-- With "Only the best parts" (on): what the machines' targets still take from the parts lying here, by id and COUNT
-- (G.target: best-class parts only), and what the planner bought in the last ten minutes. 2026-12-18: kept by id
-- before, so one short machine kept every stick of the cheapest RAM on the floor, and parts were kept for machines the
-- fitter would never put them in: the floor filled up.
function G.wanted(W)
  local stock = G.stock(W)
  local out = {}
  for _, machine in ipairs(W.machines) do
    local m = machine.placed and not G.retired[machine.uid] and not G.oldMachine(machine) and BA.machineOf(machine.model)
    if m then
      local plan = G.target(m, stock, true)
      for _, id in pairs(plan.added) do out[id] = (out[id] or 0) + 1 end
    end
  end
  -- (one kit for the next new machine the room builds, an open frame in the Loft, a rack node where nodes go: the parts
  -- an old case gives back, or a new machine's parts landing before its case, wait for it instead of being sold at half
  -- and bought again)
  local plan = G.newDesign(stock, G.nextCase())
  for _, id in pairs(plan and plan.added or {}) do out[id] = (out[id] or 0) + 1 end
  -- Keep RAM and drives destined for empty server sockets while the cosmetic option is on.
  for id, count in pairs(G.cosmeticWanted(W)) do out[id] = (out[id] or 0) + count end
  -- (and what was bought in the last ten minutes, kept with the settings so a reload does not forget it)
  local now = os.time()
  for _, buy in ipairs(Config.get("buildai.recentBuys") or {}) do
    if type(buy) == "table" and type(buy.id) == "string" and now - (tonumber(buy.t) or 0) < 600 then
      out[buy.id] = (out[buy.id] or 0) + (tonumber(buy.n) or 1)
    end
  end
  return out
end
-- Every loose part to sell now: beyond what the targets take, swapped out "Sell after" ago (junk the moment a better
-- one went in), any other "Sell idle" ago. The ones kept are the ones not swapped out.
function G.spares(W, O)
  local list = {}
  for _, part in ipairs(W.loose) do
    -- (a locked part, from a test, a gift or Robux, cannot be sold: Balancing.Core.SellLock)
    if part.state == "Loose" and part.id and FIT[part.kind] and O.sellKinds[part.kind] and not part.locked and not (G.covered or {})[part.uid] then
      list[#list + 1] = part
    end
  end
  if #list == 0 then return list end
  local wanted = G.wanted(W)
  table.sort(list, function(a, b) return (G.swapped[a.uid] and 1 or 0) < (G.swapped[b.uid] and 1 or 0) end)
  local kept, out = {}, {}
  local now = os.clock()
  for _, part in ipairs(list) do
    local id = part.id
    if (kept[id] or 0) < (wanted[id] or 0) then
      kept[id] = (kept[id] or 0) + 1
    else
      local seen = G.firstLoose[part.uid]
      if not seen then
        seen = now
        G.firstLoose[part.uid] = now
      end
      local wait = G.swapped[part.uid] and (O.sellAfter or 3) or (O.sellIdle or 15)
      if now - seen >= wait then out[#out + 1] = part end
    end
  end
  return out
end
G.recent = {}
G.planFor = {}
G.firstLoose = {}
G.boughtAt = {}
-- (the parts the fitter took out of a machine for a better one: the only ones ever sold)
G.swapped = {}

-- Optional cosmetic maintenance: one complete server at a time, after gainful work.
-- These parts fill unused slots but do not add compute to a node already at its RAM requirement.
G.cosmetic = { target = nil, rackUid = nil, rail = nil, since = 0, fitted = 0, ordered = 0, wait = 0, failed = {} }
local COSMETIC_PARTS = { Ram = "Ram128", Storage = "DriveSled" }
local COSMETIC_ORDER = { "Ram128", "DriveSled" }
local cosmeticCache = setmetatable({}, { __mode = "k" })
function G.cosmeticNeeds(m)
  if not m then return {} end
  local cached = cosmeticCache[m]
  if cached then return cached end
  local needs = {}
  for _, socket in ipairs(BA.sockets(m)) do
    local id = COSMETIC_PARTS[socket.Kind]
    if id and not socket.Part and BA.with(m, socket.Path, id) then
      needs[id] = (needs[id] or 0) + 1
    end
  end
  cosmeticCache[m] = needs
  return needs
end
function G.cosmeticWanted(W)
  local wanted = {}
  if not (G.O and G.O.cosmeticFill) then return wanted end
  for _, machine in ipairs(W.machines) do
    if machine.server and not G.retired[machine.uid] then
      for id, count in pairs(G.cosmeticNeeds(BA.machineOf(machine.model))) do
        wanted[id] = (wanted[id] or 0) + count
      end
    end
  end
  return wanted
end
local function cosmeticHand(W)
  local have = BA.packed(W, true)
  for _, part in ipairs(W.loose) do
    if part.state == "Loose" and part.id then have[part.id] = (have[part.id] or 0) + 1 end
  end
  return have
end
local function cosmeticMissing(needs)
  for _, count in pairs(needs) do if count > 0 then return true end end
  return false
end
local function cosmeticNeedsRail(m)
  for _, socket in ipairs(BA.sockets(m)) do
    local id = COSMETIC_PARTS[socket.Kind]
    if id and not socket.Part and socket.HotSwap ~= true and BA.with(m, socket.Path, id) then return true end
  end
  return false
end
local function cosmeticFit(W, machine, m)
  for _, socket in ipairs(BA.sockets(m)) do
    local id = COSMETIC_PARTS[socket.Kind]
    if id and not socket.Part and (not machine.racked or socket.HotSwap == true) and BA.with(m, socket.Path, id) then
      for _, part in ipairs(W.loose) do
        local refused = G.refused[part.uid]
        if part.id == id and part.state == "Loose" and not (G.covered or {})[part.uid]
          and not (refused and os.clock() - refused < 30) then
          return { score = 54, name = "Fill an empty server slot with " .. BA.name(id), run = function()
            if G.doFit(W, { machine = machine, part = part, path = socket.Path }) then G.cosmetic.fitted += 1 end
          end }
        end
      end
    end
  end
end
function G.cosmeticWant(W, O)
  local C = G.cosmetic
  local machine = C.target and W.byUid[C.target]
  if not O.cosmeticFill then
    if machine and machine.server and not machine.racked and BA.racks then
      local rack, rail = BA.racks.railFor(W, machine)
      if rack then
        return { score = 59, name = "Return the server to its rack", run = function()
          BA.racks.rackNode(W, machine, rack, rail)
        end }
      end
      return nil
    end
    C.target = nil
    return nil
  end
  if C.target and not (machine and machine.server and machine.placed and not G.retired[C.target]) then C.target = nil C.rackUid = nil C.rail = nil machine = nil end
  if not machine then
    for _, entry in ipairs(W.machines) do
      if entry.server and entry.racked and entry.running and not G.retired[entry.uid]
        and not (C.failed[entry.uid] and os.clock() < C.failed[entry.uid]) then
        local m = BA.machineOf(entry.model)
        if G.standard(m).ok and cosmeticMissing(G.cosmeticNeeds(m)) then machine = entry break end
      end
    end
  end
  if not machine then return nil end
  local m = BA.machineOf(machine.model)
  local needs = G.cosmeticNeeds(m)
  local age = C.target == machine.uid and os.clock() - C.since or 0
  if C.target == machine.uid and machine.racked and age > 300 then
    C.failed[machine.uid], C.target = os.clock() + 600, nil
    return nil
  end
  local K = BA.racks
  if C.target == machine.uid and not machine.racked and (not cosmeticMissing(needs) or age > 300) then
    local rack, rail
    if K then rack, rail = K.railFor(W, machine) end
    if rack then
      return { score = 59, name = "Return the finished server to its rack", run = function()
        K.rackNode(W, machine, rack, rail)
        if age > 300 and cosmeticMissing(needs) then C.failed[machine.uid] = os.clock() + 600 end
      end }
    end
    return nil
  end
  if C.target == machine.uid and machine.racked and not cosmeticMissing(needs) then
    if machine.running then C.target = nil return nil end
    if machine.need == "" then
      return { score = 61, name = "Switch the finished server on", run = function()
        BA.powerOn(machine)
      end }
    end
    if age > 300 then C.failed[machine.uid] = os.clock() + 600 C.target = nil end
    return nil
  end
  local stock, hand = G.stock(W), cosmeticHand(W)
  for _, id in ipairs(COSMETIC_ORDER) do
    local short = (needs[id] or 0) - (stock[id] or 0)
    if short > 0 and BA.buyable(id) and BA.may("Order") and BA.orderRoom() > 0
      and BA.cash() * (1 - (O.reserve or 0) / 100) >= BA.price(id) * short and os.clock() >= C.wait then
      return { score = C.target and not machine.racked and 60 or 12, name = "Order " .. BA.name(id) .. " for empty server slots", run = function()
        local ok, _, _, got = BA.buy(id, math.min(short, 50))
        if ok then C.ordered += got or 0 else C.wait = os.clock() + 30 end
      end }
    end
  end
  for _, id in ipairs(COSMETIC_ORDER) do
    if (needs[id] or 0) > (hand[id] or 0) then
      for _, box in ipairs(W.boxes) do
        if box.contains == id and box.state == "Loose" and not box.enclosed and not (G.covered or {})[box.uid] then
          return { score = C.target and not machine.racked and 60 or 18, name = "Open cosmetic server parts", run = function() BA.openBox(box) end }
        end
      end
      return nil
    end
  end
  if machine.racked and cosmeticNeedsRail(m) then
    local phase = BA.subject():GetAttribute("TrainPhase")
    if phase == "Stretch" or phase == "Test" then return nil end
    if K and not (K.refused[machine.uid .. "/off"] and os.clock() - K.refused[machine.uid .. "/off"] < 90) then
      return { score = 18, name = "Take one server out to fill its slots", run = function()
        C.target, C.since = machine.uid, os.clock()
        C.rackUid, C.rail = machine.rack and machine.rack.uid, machine.rail
        K.unrack(W, machine)
      end }
    end
    return nil
  end
  if not C.target then
    C.target, C.since = machine.uid, os.clock()
    C.rackUid, C.rail = nil, nil
  end
  return cosmeticFit(W, machine, m)
end

-- ---------------------------------------------------------------- the jobs
local function want()
  local O = G.O
  local W = BA.W
  if not (O and W and W.lot) then return nil end
  G.covered = W.covered
  -- a delivery: opened where it landed
  -- (a box with another thing on it is opened after that thing is off it: the top one first. What stands on a pallet or in
  -- a container does not cover it: that is cut open first, BA.scan)
  local covered = W.covered
  G.covered = covered
  if O.open then
    for _, box in ipairs(W.boxes) do
      local refusedAt = G.refused[box.uid]
      if box.state == "Loose" and not box.enclosed and not covered[box.uid] and not (refusedAt and os.clock() - refusedAt < 20) and due("open." .. box.uid, 1) then
        return { score = 45, name = "Open " .. tostring(box.title or "a delivery"), run = function()
          local ok, why = BA.openBox(box)
          if ok then G.opened += 1 BA.note("Opened " .. tostring(box.title or "a box") .. ".") else G.refused[box.uid] = os.clock() BA.note("Box: " .. tostring(why)) end
        end }
      end
    end
  end
  -- a machine standing out of a lead's reach: carried to a spot by a free outlet and router port
  if O.place then
    for _, machine in ipairs(W.machines) do
      local refusedAt = G.refused[machine.uid]
      if machine.placed and not machine.server and not G.retired[machine.uid] and not G.oldMachine(machine) and not (refusedAt and os.clock() - refusedAt < 30)
        and not G.placedWell(W, machine) and due("place." .. machine.uid, 4) then
        local drawn = select(2, BA.rate(BA.machineOf(machine.model))) or 0
        -- (a slot in a neat row first: the layout part; a free floor spot only where the building has no rows)
        local layout = BA.layout
        local slot, slotWhy
        if layout then slot, slotWhy = layout.pick(W, machine, drawn) end
        local spot, why
        if slot then spot = slot
        elseif slotWhy == "slots" or slotWhy == "reach" then spot, why = G.homeSpot(W, nil, drawn)
        else why = slotWhy end
        if not spot then
          -- (no spot with a free outlet and network port in reach: the racks part buys the strip, splitter or switch
          -- that makes one; the machine waits for it)
          G.needSpot = { why = why, draw = drawn, at = os.clock(), uid = machine.uid }
          G.limits.outlets = (G.limits.outlets or 0) + 1
        else
        return { score = 58, name = "Carry a machine into place", run = function()
          -- (three tries, then it waits two minutes: a room with no free outlet in reach is the shop's to solve)
          G.placeTries[machine.uid] = (G.placeTries[machine.uid] or 0) + 1
          if G.placeTries[machine.uid] > 3 then
            G.placeTries[machine.uid] = 0
            G.refused[machine.uid] = os.clock() + 90
            G.limits.outlets = (G.limits.outlets or 0) + 1
            BA.note((machine.title or "A machine") .. ": no spot in a lead's reach of a free outlet.")
            return
          end
          if slot then
            if layout.moveTo(W, machine, slot) then G.moved += 1 BA.note((machine.title or "A machine") .. " set down in its row.")
            else G.refused[machine.uid] = os.clock() end
            return
          end
          if not BA.take(machine) then G.refused[machine.uid] = os.clock() return end
          -- (no row in reach: a free spot, still set square to the building)
          local ok = false
          local F = layout and layout.frame(W.lot)
          local held = BA.scan().held[1]
          if F and held then
            local size = layout.sizeOf(machine.model)
            ok = layout.putAt(held, CFrame.new(spot.Position.X, F.floorY + size.Y / 2 + 0.02, spot.Position.Z) * F.frame.Rotation, size)
          end
          ok = ok or BA.putDown(spot.Position)
          if ok then G.moved += 1 BA.note((machine.title or "A machine") .. " set down by the outlets.") else G.refused[machine.uid] = os.clock() end
        end }
        end
      end
    end
  end
  -- a part on hand that a machine can use
  if O.fit and due("fit", 0.5) then
    local fit = G.bestFit(W) or G.bestBuild(W)
    if fit then
      return { score = 55, name = "Fit " .. BA.name(fit.part.id), run = function() G.doFit(BA.scan(), fit) end }
    end
  end
  -- Complete an active cosmetic job after gainful fitting has had its turn.
  if G.cosmetic.target then
    local urgent = G.cosmeticWant(W, O)
    if urgent and urgent.score >= 50 then return urgent end
  end
  -- spares sold, a batch at a time, before any buying: a part swapped out is junk the moment the better one is in
  -- (2026-12-18: one part every 5 s at the lowest score, offered after buying, so parts piled up on the floor)
  if O.sell and BA.may("Sell") and due("sell", 3) then
    local parts
    if G.bestMode() then
      parts = G.spares(W, O)
    else
      local part = G.spare(W, O)
      parts = part and { part } or {}
    end
    if #parts > 0 then
      return { score = 27, name = string.format("Sell %d spare part%s", #parts, #parts == 1 and "" or "s"), run = function()
        for index, part in ipairs(parts) do
          -- (a mate's lot that refuses this helper's sales stops the batch at the first "Not yours")
          if index > 8 or not B.alive or not BA.may("Sell") then break end
          local ok, _, text = BA.call("ShopIntent", "Sell", part.uid)
          if ok then
            G.sold += 1
            G.swapped[part.uid] = nil
            BA.note("Sold a spare " .. BA.name(part.id) .. ".")
          else
            G.firstLoose[part.uid] = os.clock() + 600
            BA.note("Not sold: " .. tostring(text))
          end
        end
      end }
    end
  end
  -- leads machines are waiting for: as many as are waiting, in one order (2026-12-18: one at a time, one delivery each,
  -- while the machines stood without network)
  if O.buy and O.kinds.Leads and BA.runner and BA.may("Order") and due("leads", 4) then
    -- (counted against every one here, lying free or in a lead box, and on its way: a user's farm bought patch leads for 30
    -- minutes because the boxes they came in were not counted)
    local runner = BA.runner
    local counts = {}
    local now = os.clock()
    for key, entry in pairs(runner.waiting or {}) do
      local uid, kind = string.match(key, "^(.+)/(%a+)$")
      local machine = uid and W.byUid[uid]
      if now - entry.at < 120 and machine and not runner.inBoth(W, machine, kind) then counts[entry.id] = (counts[entry.id] or 0) + 1
      else runner.waiting[key] = nil end
    end
    local coming = BA.coming()
    for id, count in pairs(counts) do
      local need = math.min(count - (coming[id] or 0) - BA.spareLeads(W, id), 8)
      if need > 0 and BA.orderRoom() > 0 and BA.buyable(id) and BA.cash() >= BA.price(id) * need and BA.mayBuy(id) then
        return { score = 30, name = string.format("Buy %d %s", need, BA.name(id)), run = function()
          if BA.buy(id, need) then BA.note(string.format("Bought %d %s for machines waiting on them.", need, BA.name(id))) end
        end }
      end
    end
  end
  -- shopping: a few orders on their way at once (the planner counts what is coming as stock, so nothing is bought twice;
  -- one at a time left the warehouse waiting a delivery per node)
  if O.buy and BA.may("Order") and due("plan", 2) then
    -- (orders under way: leads not counted, and four nodes ordered one by one are one order)
    local orders, kinds = 0, {}
    for _, order in pairs(BA.orders()) do
      local id = type(order) == "table" and order.Id or false
      if not (id and (BA.cable(id) or kinds[id])) then orders += 1 end
      if id then kinds[id] = true end
    end
    local plan, best = G.choose(W, O)
    G.plan, G.best = plan, best
    if plan and orders < (O.inFlight or 3) and BA.orderRoom() >= 7 then
      return { score = 25, name = "Buy " .. plan.label, run = function()
        -- (ready-built nodes: as many as there are free rails and cash for, in one order)
        if plan.prebuilt and BA.racks and BA.racks.freeRails then
          local class = BA.classes()[plan.prebuilt]
          local id = class and class.prebuilt
          local each = id and BA.price(id) or math.huge
          local more = math.min(BA.racks.freeRails(W, plan.liquid) - 1, math.floor((G.budget(O) - plan.cost) / each), (O.batch or 8) - 1)
          -- (with every rack they need: a batch past the rails here brings its own racks, cords and hoses)
          local rackId = plan.liquid and "RackR4L" or "RackR4"
          local kit = { rackId, "RackCord", "NetLeadLong", plan.liquid and "CoolantHose" or nil }
          local kitPrice = 0
          for _, part in ipairs(kit) do kitPrice += BA.price(part) end
          local rails = BA.racks.railsNow(W, plan.liquid)
          local function racksFor(count) return math.max(0, math.ceil((count + 1 - rails) / 4) - (plan.buys[rackId] or 0)) end
          -- (room kept for the cords, hoses and leads the racks here still ask for: 2026-12-19 nodes filled all twelve orders
          -- and a rack waited a delivery for its cord)
          more = math.min(more, BA.orderRoom() - 7)
          while more > 0 and more * each + racksFor(more) * kitPrice > G.budget(O) - plan.cost do more -= 1 end
          local extra = id and more > 0 and racksFor(more) or 0
          for _, part in ipairs(extra > 0 and kit or {}) do plan.buys[part] = (plan.buys[part] or 0) + extra end
          if id and more > 0 then
            plan.buys[id] = (plan.buys[id] or 0) + more
            -- (and their patch leads with them, less the spare ones: ordered once the nodes stood there, they ran 30 s later)
            for _, lead in ipairs({ "PatchPower", "PatchNet" }) do
              local short = more + 1 - BA.spareLeads(W, lead) - (BA.coming()[lead] or 0)
              if short > (plan.buys[lead] or 0) then plan.buys[lead] = short end
            end
            plan.label = string.format("%dx %s", more + 1, plan.label)
            plan.gain *= more + 1
          end
        end
        G.buyPlan(plan)
        -- (the save shows the new orders a moment later: not planned on before that)
        G.wait.plan = os.clock() + 5
      end }
    end
  end
  -- tidy: an empty box flattened, a flattened one carried to the recycling bin
  if O.tidy and #W.empties > 0 and due("tidy", 0.5) then
    local target
    for _, box in ipairs(W.empties) do
      local refusedAt = G.refused[box.uid]
      -- (a flattened box goes in the bin: on a mate's lot only where they allow binning)
      if box.state == "Loose" and not (refusedAt and os.clock() - refusedAt < 30) and ((W.bin and BA.may("Bin")) or not box.flat) and not (G.covered or {})[box.uid] then
        -- (an empty box lying on a full one goes first)
        if not target or (box.on and not target.on) then target = box end
      end
    end
    if target then
      -- (above the codes and the crate: at 10 it waited behind everything and the flattened boxes piled up)
      return { score = 22, name = target.flat and "Recycle a flattened box" or "Flatten an empty box", run = function()
        if not target.flat then
          local ok, why = BA.flatten(target)
          -- (an empty lead box or pack that will not flatten is sold)
          if not ok and why ~= "AlreadyFlat" and why ~= "TooFar" and target.role and BA.may("Sell") then ok = BA.call("ShopIntent", "Sell", target.uid) end
          if not ok and why ~= "AlreadyFlat" then G.refused[target.uid] = os.clock() end
          return
        end
        if not BA.take(target) then
          G.refused[target.uid] = os.clock()
          return
        end
        local ok, why = BA.reach(BA.pivotOf(W.bin), "PartIntent", "Recycle")
        if ok then
          G.tidied += 1
        else
          G.refused[target.uid] = os.clock()
          BA.putDown()
          -- (too big for the bin: the Sell page takes it, Balancing.Core.Handling.Text.BinTooBig)
          if not (BA.may("Sell") and BA.call("ShopIntent", "Sell", target.uid)) then BA.note("Recycling: " .. tostring(why)) end
        end
      end }
    end
  end
  return G.cosmeticWant(W, O)
end

G.KINDS = { { "Gpu", "Graphics cards" }, { "Ram", "Memory" }, { "Psu", "Power supplies" }, { "Fan", "Fans" },
  { "Core", "Cases, boards, CPUs, coolers, drives" }, { "Leads", "Power and network leads" },
  { "Racks", "Racks, server nodes, rack cords" }, { "Tools", "Power strips, splitters, switches, AC" } }
G.KINDS_DEFAULT = { "Gpu", "Ram", "Psu", "Fan", "Core", "Leads", "Racks", "Tools" }
G.SELL_KINDS = { { "Gpu", "Graphics cards" }, { "Ram", "Memory" }, { "Psu", "Power supplies" }, { "Fan", "Fans" }, { "Storage", "Drives" },
  { "Cpu", "CPUs" }, { "Cooler", "Coolers" }, { "Motherboard", "Boards" } }

local function start(hub)
  local defaults = { open = false, tidy = false, fit = false, place = false, buy = false, newMachines = true, sell = false, reserve = 3, patience = 0.75,
    heatShare = 0.95, sellAfter = 3, bestPart = true, bestOnly = true, maxWait = 10, prebuilt = true, prebuiltMinutes = 5, fullBuilds = true,
    holdAtCap = true, inFlight = 3, batch = 8, sellIdle = 15, prebuiltAlways = false, cosmeticFill = false }
  local map = {}
  for id, default in pairs(defaults) do
    Config.define("buildai." .. id, default)
    map[id] = "buildai." .. id
  end
  Config.define("buildai.buyKinds", table.clone(G.KINDS_DEFAULT))
  Config.define("buildai.sellKinds", { "Gpu", "Ram", "Psu", "Fan", "Storage", "Cpu", "Cooler", "Motherboard" })
  -- (2026-12-10: racks and tools joined the list; a list saved before then gets them once)
  Config.define("buildai.kindsV2", false)
  if Config.get("buildai.kindsV2") ~= true then
    local list = table.clone(Config.get("buildai.buyKinds") or {})
    local have = {}
    for _, id in ipairs(list) do have[id] = true end
    for _, id in ipairs({ "Racks", "Tools" }) do
      if not have[id] then list[#list + 1] = id end
    end
    Config.set("buildai.buyKinds", list)
    Config.set("buildai.kindsV2", true)
  end
  map.buyKinds = "buildai.buyKinds"
  map.sellKindsList = "buildai.sellKinds"
  local mirror = Config.mirror(map)
  -- (machines taken apart for better ones, remembered across reloads: never rebuilt)
  Config.define("buildai.retiredList", {})
  for _, uid in ipairs(Config.get("buildai.retiredList") or {}) do G.retired[uid] = true end
  -- (the multi-selects as sets, re-read each time)
  G.O = setmetatable({}, { __index = function(_, key)
    if key == "kinds" then
      local set = {}
      for _, id in ipairs(mirror.buyKinds or {}) do set[id] = true end
      return set
    elseif key == "sellKinds" then
      local set = {}
      for _, id in ipairs(mirror.sellKindsList or {}) do set[id] = true end
      return set
    end
    return mirror[key]
  end })
  for _, id in ipairs({ "open", "tidy", "fit", "place", "buy", "sell" }) do BA.full(id) end
end

local function rigCards(page)
  local rigs = page:section({ title = "Building", icon = "hammer", desc = "Every part in its best place." })
  rigs:toggle({ id = "buildai.open", label = "Open deliveries", desc = "Each box as it lands.", default = false })
  rigs:toggle({ id = "buildai.fit", label = "Fit parts", desc = "Into empty sockets, or over weaker parts.", default = false })
  rigs:toggle({ id = "buildai.place", label = "Set machines by the outlets", desc = "Carries a new one where its leads reach.", default = false })
  rigs:toggle({ id = "buildai.tidy", label = "Clear empty boxes", default = false })
  local line = rigs:note({ icon = "info", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    line.set(string.format("Fitted %d  ·  opened %d  ·  moved %d  ·  cleared %d  ·  sold %d", G.fits, G.opened, G.moved, G.tidied, G.sold))
  end, 1, "buildai.rigLine")
  local list = page:section({ title = "Your machines", icon = "server" })
  local rows = {}
  for i = 1, 8 do rows[i] = list:note({ icon = "cpu", text = "" }) end
  Motion.every(function()
    if not (rows[1].frame.Parent and Window.anyOpen()) then return end
    local machines = BA.W and BA.W.machines or {}
    for i = 1, 8 do
      local machine = machines[i]
      if machine then
        local m = BA.machineOf(machine.model)
        local tf, draw = BA.rate(m)
        rows[i].set(string.format("%s  ·  %s TF  ·  %d W  ·  %d C  ·  %s", tostring(machine.title or "Machine"), BA.short(machine.tf), math.floor(draw),
          math.floor(machine.temp or 0), machine.running and "on" or (machine.need ~= "" and machine.need or "off")))
      else
        rows[i].set("")
      end
    end
  end, 1, "buildai.machines")
end

local function shopCards(page)
  local buy = page:section({ title = "Buying", icon = "shopping-cart", desc = "The most compute per dollar, first. Never Robux." })
  buy:toggle({ id = "buildai.buy", label = "Auto buy", desc = "Cards, the parts they need, new machines.", default = false })
  buy:multi({ id = "buildai.buyKinds", label = "May buy", desc = "What the planner can spend on.", options = G.KINDS, default = G.KINDS_DEFAULT, empty = "Nothing" })
  buy:toggle({ id = "buildai.newMachines", label = "Build new machines", desc = "When a new one beats another upgrade.", default = true })
  buy:toggle({ id = "buildai.bestOnly", label = "Only the best parts", desc = "Strongest card it can buy; saves up for it.", default = true })
  buy:slider({ id = "buildai.maxWait", label = "Longest wait", desc = "Past this, buys the best it can pay now. 0: always wait.", min = 0, max = 60, step = 1, default = 10, suffix = " min" })
  buy:toggle({ id = "buildai.fullBuilds", label = "Full machines only", desc = "Every card slot filled on a new machine.", default = true })
  buy:toggle({ id = "buildai.prebuilt", label = "Buy nodes ready-built", desc = "Built and tested, in a minute.", default = true })
  buy:toggle({ id = "buildai.prebuiltAlways", label = "Always ready-built", desc = "Every node it can, ready-built, whatever the markup.", default = false })
  buy:slider({ id = "buildai.prebuiltMinutes", label = "Ready-built within", desc = "When its markup is under this much income.", min = 0, max = 30, step = 1, default = 5, suffix = " min" })
  buy:toggle({ id = "buildai.holdAtCap", label = "Save at the cap", desc = "Pause expansion at the cap; repairs still run.", default = true })
  buy:toggle({ id = "buildai.cosmeticFill", label = "Fill empty server RAM and drives", desc = "Appearance only: buys 128 GB ECC RAM and drives, one server at a time. No extra TF.", default = false })
  buy:slider({ id = "buildai.inFlight", label = "Orders at once", min = 1, max = 10, step = 1, default = 3 })
  buy:slider({ id = "buildai.reserve", label = "Keep back", desc = "Cash never spent (the power bill comes out of it).", min = 0, max = 90, step = 1, default = 3, suffix = "%" })
  buy:slider({ id = "buildai.heatShare", label = "Heat used", desc = "Share of what the room sheds.", min = 0.5, max = 1.2, step = 0.05, default = 0.95 })
  local line = buy:note({ icon = "info", text = "" })
  local next_ = buy:note({ icon = "rocket", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    local best = G.best
    if G.hold and not (best and best.repair) then
      next_.set(string.format("Saving for the %s: the model is paid in full here.", BA.tierName(G.hold == "max" and BA.tier() or G.hold)))
    elseif best then
      local saving = G.plan == nil and G.waitMinutes and string.format(", saving ~%s", util.duration and util.duration(G.waitMinutes * 60) or (math.ceil(G.waitMinutes) .. " min")) or ""
      next_.set(string.format("Best: %s, %s for +%s TF%s", best.label, BA.cashText(best.cost), BA.short(best.gain), saving))
    else
      next_.set("Best: nothing the room allows now.")
    end
    local limits = {}
    for why, count in pairs(G.limits or {}) do limits[#limits + 1] = string.format("%s %d", why, count) end
    line.set(string.format("Bought %d plans  ·  cosmetic RAM/drives %d fitted, %d ordered  ·  options %d", G.bought, G.cosmetic.fitted, G.cosmetic.ordered, G.candidateCount or 0) .. (#limits > 0 and ("  ·  held back by " .. table.concat(limits, ", ")) or ""))
  end, 1, "buildai.shopLine")
  local sell = page:section({ title = "Selling", icon = "coins", desc = "Half the price back for parts nothing uses." })
  sell:toggle({ id = "buildai.sell", label = "Sell what it swaps out", desc = "A better part goes in, the old one is sold.", default = false })
  sell:slider({ id = "buildai.sellAfter", label = "Sell after", desc = "Unless another machine's best build takes it.", min = 0, max = 120, step = 1, default = 3, suffix = " s" })
  sell:multi({ id = "buildai.sellKinds", label = "May sell", options = G.SELL_KINDS, default = { "Gpu", "Ram", "Psu", "Fan", "Storage", "Cpu", "Cooler", "Motherboard" }, empty = "Nothing" })
end

BA.parts[#BA.parts + 1] = { id = "rig", start = start, want = want, rigs = rigCards, shop = shopCards }
end

-- ################ lines 61115-61848 ################
do -- buildai_run.lua
-- ============================================================================
--  Build an AI   the run and the room: training, glitches, breakers, heat, power buttons, every lead
--
--  Read from the game (Balancing.Core.Training, Power, Heat, Premises; Client.Power.PanelController,
--  Screen.Apps.Terminal*; Shared.Core.Training), version 397, and measured on the alt:
--   * A run is StartRun; a generation ships by itself at the end of its test. 0 to Gen 1 in about 2 min on 4 TF.
--     From Gen 2 half the compute serves while the other half trains (Training.Split 0.5).
--   * Grades: a run with no glitch tests at B. A glitch fires in the final stretch: LooseCord (a network lead
--     pops out) or PowerBlip (a breaker drops, GlitchTarget = its circuit). Fixed inside 25 s it is "Solid", one
--     more right answer: an A (1.1x pay instead of 1x). The hub fixes it the moment it shows.
--   * The panel (Building.Panel) says per circuit: Breaker<n>On, Watts, Capacity, Warn, Live. A breaker over its
--     capacity trips in 4 s; over 80 % for 300 s it trips too. BreakerIntent(n, true) puts it back.
--   * Heat: a room sheds its own (Garage 1000 W, Loft 2500 W, ...), an open door sheds as much again. Over 40 C
--     machines run at half, at 45 C they stop. Doors are opened when the room warms.
--   * A plug's Port attribute names where it is: "<host uid or name>/<port id>". A machine takes Power and Net.
--     Outlets give Power ("Outlet1/2"), the router Net ("Router/1"..8). A lead reaches its Length in studs.
-- ============================================================================
local B = B or ...
local S, Config, Window, Motion, util = B.S, B.Config, B.Window, B.Motion, B.util
local BA = B.BuildAI

local R = { shipped = 0, fixed = 0, resets = 0, wired = 0, powered = 0, doors = 0, trips = {}, wait = {} }
BA.runner = R

local function due(key, seconds)
  local now = os.clock()
  if now < (R.wait[key] or 0) then return false end
  R.wait[key] = now + seconds
  BA.dueHit = { wait = R.wait, key = key }
  return true
end
local function later(key, seconds) R.wait[key] = os.clock() + seconds end

-- ---------------------------------------------------------------- the panel
-- every circuit: { id, on, live, watts, capacity, warn }
function R.circuits(W)
  W = W or BA.W
  local panel = W and W.panel
  local out = {}
  if not panel then return out end
  local count = tonumber(panel:GetAttribute("Circuits")) or 0
  for id = 1, math.max(count, 24) do
    local on = panel:GetAttribute("Breaker" .. id .. "On")
    if on ~= nil then
      out[#out + 1] = {
        id = id, on = on == true, live = panel:GetAttribute("Breaker" .. id .. "Live") ~= false,
        watts = tonumber(panel:GetAttribute("Breaker" .. id .. "Watts")) or 0, capacity = tonumber(panel:GetAttribute("Breaker" .. id .. "Capacity")) or 1800,
        warn = panel:GetAttribute("Breaker" .. id .. "Warn") == true, label = panel:GetAttribute("Breaker" .. id .. "Label"),
      }
    end
  end
  return out
end
function R.circuit(W, id)
  for _, circuit in ipairs(R.circuits(W)) do
    if circuit.id == tonumber(id) then return circuit end
  end
  return nil
end

-- ---------------------------------------------------------------- where each machine is plugged
local function portOf(W, key)
  for _, port in ipairs(W.ports) do
    if port.key .. "/" .. port.id == key then return port end
  end
  return nil
end
R.portOf = portOf
-- the plug in a machine's port of a type, and the other end of its lead
function R.leadAt(W, machine, portId)
  local plug = W.used[machine.uid .. "/" .. portId]
  if not plug then return nil end
  for _, other in ipairs(plug.cable.ends) do
    if other ~= plug then return plug, other end
  end
  return plug, nil
end
-- The circuit a power source port is on (an outlet's own, a live rack PDU's, or the circuit of the source a device's
-- cord is plugged into: a strip in a splitter in a drop is on the drop's circuit).
function R.circuitOfPort(W, port, depth)
  if not port then return nil end
  if port.circuit then return port.circuit end
  if (depth or 0) > 3 then return nil end
  local device = W.byUid[port.key]
  if device and device.device then
    local feed = device.feed
    if feed and feed.state == "Plugged" and feed.port then return R.circuitOfPort(W, portOf(W, feed.port), (depth or 0) + 1) end
    return nil
  end
  -- a device's own inlet: what feeds it
  for _, other in ipairs(W.ports) do
    if other.owner == port.owner and other.role == "Sink" and other.type == port.type then
      local plug, far = R.leadAt(W, { uid = other.key }, other.id)
      if far and far.port then return R.circuitOfPort(W, portOf(W, far.port), (depth or 0) + 1) end
    end
  end
  return nil
end
function R.machineCircuit(W, machine)
  local _, far = R.leadAt(W, machine, "Power")
  if not (far and far.port) then return nil end
  return R.circuitOfPort(W, portOf(W, far.port))
end

-- What each circuit will carry: the panel's watts, or every machine plugged into it at its full draw, on or off (a
-- machine switched on later is counted now: wiring several while they are off put them all on one circuit, and it
-- tripped the moment they came on).
function R.expected(W, circuitId)
  W.expected = W.expected or {}
  local cached = W.expected[circuitId]
  if cached then return cached end
  local total = 0
  for _, machine in ipairs(W.machines) do
    if R.machineCircuit(W, machine) == circuitId then
      local _, draw = BA.rate(BA.machineOf(machine.model))
      total += draw
    end
  end
  local circuit = R.circuit(W, circuitId)
  total = math.max(total, circuit and circuit.watts or 0)
  W.expected[circuitId] = total
  return total
end

-- ---------------------------------------------------------------- choosing a port
R.blocked = {}
local function free(W, port)
  local key = port.key .. "/" .. port.id
  return W.used[key] == nil and os.clock() - (R.blocked[key] or -math.huge) > 60
end
-- (a plug refused with "no room there": that port set aside a minute; a machine's own port: the machine is moved)
local function noRoom(port, why)
  if why ~= "NoRoom" or not port then return end
  R.blocked[port.key .. "/" .. port.id] = os.clock()
  if port.role == "Sink" and BA.rigs then BA.rigs.misplaced[port.key] = os.clock() end
end
-- A circuit is loaded to this share of its capacity at most (the panel warns at 80 % and trips after 5 minutes over it).
-- (0.79 before 2026-12-19: ten full liquid racks are 79.3 % of their row's rail, so the fortieth node was never plugged in)
R.SHARE = 0.795
function R.room(W, circuitId)
  local circuit = circuitId and R.circuit(W, circuitId)
  if not circuit then return 0, nil end
  return circuit.capacity * R.SHARE - R.expected(W, circuit.id), circuit
end
-- A source port a machine may use: a rack's PDU and switch ports for its own nodes only (`opts.only`), never for
-- towers; a device's ports once its cord is in (a power source needs a circuit it can be traced to).
function R.fiberSourceMatches(port, opts)
  if not (opts and opts.fiberBay) then return true end
  if port.type ~= "Fiber" or port.rack then return false end
  local bay = port.owner:GetAttribute("Bay") or string.match(port.owner.Name or "", "^FDrop(%u%d+)$")
  return bay == nil or bay == opts.fiberBay
end
function R.usable(W, port, opts)
  if not (port.role == "Source" and free(W, port) and port.attachment.Parent) then return false end
  if not R.fiberSourceMatches(port, opts) then return false end
  if opts and opts.only ~= nil then
    -- (false: a node not on a rail yet, nothing to plug into)
    if port.owner ~= opts.only then return false end
  elseif port.rack then
    -- (a rack's switch has six ports for four rails: what its free rails will not need, a tower may use; its PDU's
    -- watts are the nodes' own)
    if port.type ~= "Net" then return false end
    return R.spareRackNets(W, port.key) > 0
  end
  if port.device then
    local device = W.byUid[port.key]
    if not (device and device.feed and device.feed.state == "Plugged") or device.state == "Held" then return false end
    -- (a network switch gives network only once its Up port is linked to the router: "Link its Up port to the router",
    -- Balancing.Core.Cables.SwitchText. A machine plugged into one that is not stood without network for good)
    if port.type == "Net" and device.kind == "NetSwitch" and not R.uplinked(W, device) then return false end
  end
  if port.type ~= "Net" and port.type ~= "Fiber" and not R.circuitOfPort(W, port) then return false end
  return true
end
-- a network switch whose Up port has a lead in it, plugged at the far end too
function R.uplinked(W, device)
  local plug = W.used[device.uid .. "/Up"]
  for _, other in ipairs(plug and plug.cable.ends or {}) do
    if other ~= plug and other.state == "Plugged" then return true end
  end
  return false
end
-- a rack's free switch ports beyond one for each free rail (and for each node waiting to be racked)
function R.spareRackNets(W, rackUid)
  local rack = W.byUid[rackUid]
  if not (rack and rack.kind == "Rack" and rack.bolted and rack.uplinked) then return 0 end
  W.spareNets = W.spareNets or {}
  local cached = W.spareNets[rackUid]
  if cached then return cached end
  local freeNets = 0
  for _, port in ipairs(W.ports) do
    if port.key == rackUid and port.type == "Net" and port.role == "Source" and free(W, port) then freeNets += 1 end
  end
  local used = 0
  for _ in pairs(rack.rails or {}) do used += 1 end
  local waiting = 0
  for _, machine in ipairs(W.machines) do
    if machine.server and not machine.racked then waiting += 1 end
  end
  local spare = freeNets - math.max(0, (rack.railCount or 4) - used) - waiting
  W.spareNets[rackUid] = spare
  return spare
end
-- The best free source port for a lead from `from` (a position) of `kind` ("Power" / "Net" / "Power208"), reachable
-- by a lead of `length`: on a live circuit with room for `draw` watts, the most room first, then the nearest.
function R.sourceFor(W, kind, from, length, draw, opts)
  local best, bestScore
  for _, port in ipairs(W.ports) do
    if port.type == kind and R.usable(W, port, opts) then
      local distance = (port.attachment.WorldPosition - from).Magnitude
      if distance <= (length or 12) - 0.5 then
        local score = -distance
        if kind ~= "Net" and kind ~= "Fiber" then
          local room, circuit = R.room(W, R.circuitOfPort(W, port))
          if circuit then
            -- (never onto a circuit that cannot carry it: it trips the moment the machine comes on. The machine waits
            -- for a source with room, or is carried to one; before 2026-12-18 it was plugged in anyway)
            if not circuit.live and circuit.on then score = -math.huge
            elseif room < (draw or 0) then score = -math.huge
            else score = score + math.min(room, 4000) / 40 end
          end
        end
        if score > -math.huge and (not best or score > bestScore) then best, bestScore = port, score end
      end
    end
  end
  return best
end
-- what a machine may plug into: a node its own rack only
function R.optsFor(machine, kind)
  if kind == "Fiber" then return { fiberBay = machine and machine.bay } end -- direct hall fiber drop, not rack switch
  if machine and machine.server then
    return { only = machine.rack and machine.rack.model or false }
  end
  return nil
end
-- a machine's own sink port of a kind
function R.sinkOf(W, machine, kind)
  for _, port in ipairs(W.ports) do
    if port.key == machine.uid and port.type == kind and port.role == "Sink" then return port end
  end
  return nil
end

-- ---------------------------------------------------------------- wiring one machine
-- A lead not doing anything: both ends loose (or one held). Nearest to `near` first.
local function spareLead(W, kind, near)
  local best, bestDistance
  for _, cable in ipairs(W.cables) do
    if cable.type == kind and not cable.fixed then
      local loose = true
      for _, plug in ipairs(cable.ends) do
        if plug.state == "Plugged" then loose = false end
      end
      if loose and cable.ends[1] then
        local distance = cable.ends[1].pos and near and (cable.ends[1].pos - near).Magnitude or 0
        if not best or distance < bestDistance then best, bestDistance = cable, distance end
      end
    end
  end
  return best
end
R.spareLead = spareLead
-- Wires a machine's `kind` port ("Power" or "Net"). True when it is in at both ends.
-- the end of a lead that goes into a port of `role` first (a cord's ends are made for one side each)
function R.endFor(cable, role)
  for _, plugEnd in ipairs(cable.ends) do
    if plugEnd.state ~= "Plugged" and (plugEnd.fits == role or plugEnd.fits == nil or plugEnd.fits == "Any") then return plugEnd end
  end
  return cable.ends[1]
end
-- The shop ids of the leads that fit a machine's port, the shortest first: a node's patch lead, then a plain lead; a
-- tower's lead, then the long one.
local LEADS = { Power = { true, "PatchPower", "PowerLead" }, Net = { true, "PatchNet", "NetLead" } }
local FLOOR_LEADS = { Power = { "PowerLead", "PowerLeadLong" }, Net = { "NetLead", "NetLeadLong" } }
local function leadIds(machine, kind)
  if kind == "Fiber" then return { "FiberLead" } end
  if machine.server then return { LEADS[kind][2], LEADS[kind][3] } end
  return FLOOR_LEADS[kind]
end
local LENGTHS = { PatchPower = 4, PatchNet = 8, PowerLead = 12, NetLead = 12, PowerLeadLong = 24, NetLeadLong = 24, FiberLead = 9 }
local function lengthOf(id)
  local row = BA.cable(id)
  return tonumber(row and row.Length) or LENGTHS[id] or 12
end
-- (the machines waiting for a lead from the shop, "<uid>/<kind>" -> { id, at }: the shop part buys one for each)
R.waiting = {}
-- (a lead the server said does not reach for a machine's port, "TooShort": a lead clipped into cable clamps runs along
-- them (Shared.Core.ClampRoute), so its reach is that route, not the straight line. Measured 2026-12-18 on a mate's
-- garage: a 12-stud lead 7.3 studs from the port refused for ever, retried every 6 s. Not offered to that port again for
-- ten minutes)
R.noReach = {}
local function reachKey(cable, machine, kind) return tostring(cable.uid) .. "|" .. tostring(machine.uid) .. "|" .. kind end
local function reachBad(cable, machine, kind)
  local at = R.noReach[reachKey(cable, machine, kind)]
  return at ~= nil and os.clock() - at < 600
end
-- (and an id the server said is too short there, an unclipped lead of it: the next longer one is used or bought instead,
-- never the same one again)
R.idBad = {}
local function idBad(machine, kind, id)
  local at = R.idBad[machine.uid .. "|" .. kind .. "|" .. id]
  return at ~= nil and os.clock() - at < 600
end
-- a lead clipped into cable clamps (its Via): it runs along them, so it reaches less than its length
local function clipped(cable)
  local via = cable.model and cable.model:GetAttribute("Via")
  return type(via) == "string" and via ~= ""
end
local function tooShort(cable, machine, kind, why)
  if why ~= "TooShort" or not cable then return end
  R.noReach[reachKey(cable, machine, kind)] = os.clock()
  if cable.id and not clipped(cable) then R.idBad[machine.uid .. "|" .. kind .. "|" .. cable.id] = os.clock() end
end
local wireOnce
function R.wire(W, machine, kind)
  local ok, why = wireOnce(W, machine, kind)
  if ok or why == "nosource" then R.waiting[machine.uid .. "/" .. kind] = nil end
  return ok, why
end
function wireOnce(W, machine, kind)
  local sink = R.sinkOf(W, machine, kind)
  if not sink then return false, "noport" end
  local draw = select(2, BA.rate(BA.machineOf(machine.model))) or 0
  local opts = R.optsFor(machine, kind)
  local plug, far = R.leadAt(W, machine, sink.id)
  if plug and far and far.state == "Plugged" then return true end
  if plug and far then
    -- (one end in the machine, the other loose: put the far end in a source)
    local source = R.sourceFor(W, kind, sink.attachment.WorldPosition, plug.cable.length, draw, opts)
    if not source then
      -- (its lead is too short for any free source: the machine is carried to a spot that has one, never retried
      -- here for ever)
      if BA.rigs and not machine.server then BA.rigs.misplaced[machine.uid] = os.clock() end
      -- (a node on its rail: a longer lead would reach a socket of its rack; this one out, so that one goes in)
      if machine.server and R.sourceFor(W, kind, sink.attachment.WorldPosition, 12, draw, opts) then
        BA.reach(plug.pos or machine.pos, plug.intent or "PowerIntent", "Unplug", plug.uid)
        BA.putDown()
        R.noReach[reachKey(plug.cable, machine, kind)] = os.clock()
        return false, "TooShort"
      end
      return false, "nosource"
    end
    if reachBad(plug.cable, machine, kind) then
      -- (this lead does not reach from here: out of the machine, so a spare or a bought one goes in instead)
      BA.reach(plug.pos or machine.pos, plug.intent or "PowerIntent", "Unplug", plug.uid)
      BA.putDown()
      return false, "TooShort"
    end
    if not BA.take({ uid = far.uid, pos = far.pos, model = far.model, plug = far }) then return false, "take" end
    local ok, _, why = BA.plug(far.uid, source)
    if not ok then
      noRoom(source, why)
      tooShort(plug.cable, machine, kind, why)
      BA.putDown()
      return false, why
    end
    return true
  end
  -- (a lead with one end still in a source and the other loose: a cord that popped out. Its loose end comes here.)
  local popped, poppedDistance
  for _, lead in ipairs(W.cables) do
    if lead.type == kind then
      local inSource, loose
      for _, plugEnd in ipairs(lead.ends) do
        if plugEnd.state == "Plugged" and plugEnd.port then
          local port = portOf(W, plugEnd.port)
          if port and port.role == "Source" and R.fiberSourceMatches(port, opts) and (not opts or opts.only == nil or port.owner == opts.only) and (opts or not port.rack) then inSource = plugEnd end
        elseif plugEnd.state == "Loose" or plugEnd.state == "Held" then
          loose = plugEnd
        end
      end
      if inSource and loose and not reachBad(lead, machine, kind) then
        local distance = (inSource.pos and (inSource.pos - sink.attachment.WorldPosition).Magnitude) or 0
        if distance <= lead.length and (not popped or distance < poppedDistance) then popped, poppedDistance = loose, distance end
      end
    end
  end
  if popped then
    if not BA.take({ uid = popped.uid, pos = popped.pos, model = popped.model, plug = popped }) then return false, "take" end
    local ok, _, why = BA.plug(popped.uid, sink)
    if not ok then
      noRoom(sink, why)
      tooShort(popped.cable, machine, kind, why)
      BA.putDown()
      return false, why
    end
    return true
  end
  -- (the shortest spare lead that reaches a free source from here; none: the shop is told which lead would)
  local at = sink.attachment.WorldPosition
  local cable, source
  for _, lead in ipairs(W.cables) do
    if lead.type == kind and not lead.fixed then
      local loose = lead.ends[1] ~= nil
      for _, plugEnd in ipairs(lead.ends) do
        if plugEnd.state == "Plugged" then loose = false end
      end
      if loose and not reachBad(lead, machine, kind) then
        local reach = R.sourceFor(W, kind, at, lead.length, draw, opts)
        if reach and (not cable or lead.length < cable.length) then cable, source = lead, reach end
      end
    end
  end
  local first
  if not cable then
    -- (none lying free: one out of a lead box here, else the shop is told which id reaches)
    R.short = R.short or {}
    local want, reachable
    for _, id in ipairs(leadIds(machine, kind)) do
      if not idBad(machine, kind, id) then
        local port = R.sourceFor(W, kind, at, lengthOf(id), draw, opts)
        if port then
          reachable = true
          for _, box in ipairs(W.leadBoxes) do
            if box.contains == id and not cable then
              local lead, _, heldEnd = BA.leadFromBox(W, id)
              if lead then cable, source, first = lead, port, heldEnd end
            end
          end
          if cable then break end
          want = want or id
        end
      end
    end
    if not cable then
      if not want then return false, reachable and "take" or "nosource" end
      R.short[kind] = want
      R.waiting[machine.uid .. "/" .. kind] = { id = want, at = os.clock() }
      return false, "nolead"
    end
  end
  -- (a lead just out of its box is in the hands already; the server turns it round when the other end is the one that fits)
  first = first or R.endFor(cable, "Sink")
  if not BA.take({ uid = first.uid, pos = first.pos, model = first.model, plug = first }) then return false, "take" end
  local ok, other, why = BA.plug(first.uid, sink)
  if not ok then
    noRoom(sink, why)
    tooShort(cable, machine, kind, why)
    BA.putDown()
    return false, why
  end
  if other then
    local done, _, why2 = BA.plug(other, source)
    if not done then
      noRoom(source, why2)
      tooShort(cable, machine, kind, why2)
      BA.putDown()
      return false, why2
    end
  end
  return true
end

-- A lead out at both ends of a machine's port (its source end first) and that source port left alone a minute: for one that
-- is in at both ends and still gives nothing. The wiring then plugs it in afresh, elsewhere.
function R.unplug(W, machine, kind)
  local plug, far = R.leadAt(W, machine, kind)
  if not plug then return false end
  for _, plugEnd in ipairs({ far or plug, far and plug or nil }) do
    if plugEnd.state == "Plugged" then
      if plugEnd == far and plugEnd.port then R.blocked[plugEnd.port] = os.clock() end
      local ok = BA.reach(plugEnd.pos or machine.pos, plugEnd.intent or "PowerIntent", "Unplug", plugEnd.uid)
      BA.putDown()
      if not ok then return false end
    end
  end
  return true
end
-- a machine's port with a lead in it whose other end is in a port too
function R.inBoth(W, machine, kind)
  local plug, far = R.leadAt(W, machine, kind)
  return plug ~= nil and far ~= nil and far.state == "Plugged"
end
-- a machine by where it stands: "rack B2 rail 3", or its title
function R.where(machine)
  if machine.racked then return string.format("rack %s rail %s", tostring(machine.bay), tostring(machine.rail)) end
  return tostring(machine.title or "a machine")
end
-- Something to do for a machine's `kind` port: a lead already in it, a popped lead near, or a free source in reach.
function R.wireable(W, machine, kind)
  local sink = R.sinkOf(W, machine, kind)
  if not sink then return false end
  -- (a machine standing out of reach, or whose own port had no room, is carried first)
  if BA.rigs and not BA.rigs.placedWell(W, machine) then return false end
  local plug = R.leadAt(W, machine, sink.id)
  if plug then return true end
  local opts = R.optsFor(machine, kind)
  local at = sink.attachment.WorldPosition
  for _, lead in ipairs(W.cables) do
    if lead.type == kind and not lead.device then
      local inSource, loose = false, false
      for _, plugEnd in ipairs(lead.ends) do
        if plugEnd.state == "Plugged" and plugEnd.pos and (plugEnd.pos - at).Magnitude <= lead.length then
          local port = portOf(W, plugEnd.port or "")
          if port and port.role == "Source" and ((opts and opts.only ~= nil and port.owner == opts.only) or (not opts and not port.rack)) then inSource = true end
        end
        if plugEnd.state ~= "Plugged" then loose = true end
      end
      if inSource and loose then return true end
    end
  end
  return R.sourceFor(W, kind, at, machine.server and 12 or 24, 0, opts) ~= nil
end

-- ---------------------------------------------------------------- the jobs
local NEEDS_POWER = { NoPower = true, NoPowerLead = true, Unplugged = true }
local NEEDS_NET = { NoNetwork = true, NoNet = true }
-- What the run part wants most now.
local function want()
  local O = R.O
  local W = BA.W
  if not (O and W and W.lot) then return nil end
  -- (the player the lot serves: this one, or the mate helped: their run, their glitch, their doors)
  local lp = BA.subject()
  -- 1) a breaker down (a trip, a blip): back on, unless it keeps tripping (then the rigs shed load first)
  if O.breakers then
    -- (a glitch's power blip names its circuit: that one first, at once)
    local blip = tonumber(lp:GetAttribute("GlitchTarget"))
    local circuits = R.circuits(W)
    table.sort(circuits, function(a, b) return (a.id == blip and 0 or 1) < (b.id == blip and 0 or 1) end)
    for _, circuit in ipairs(circuits) do
      if not circuit.on and due("breaker" .. circuit.id, 1.5) then
        local trips = R.trips[circuit.id] or {}
        local recent = 0
        for _, at in ipairs(trips) do if os.clock() - at < 90 then recent += 1 end end
        return { score = 100, name = "Reset breaker " .. circuit.id, run = function()
          if recent >= 2 and R.expected(W, circuit.id) > circuit.capacity * 0.95 then
            R.shed(W, circuit.id)
          end
          local ok = BA.breaker(circuit.id)
          if ok then
            R.resets += 1
            trips[#trips + 1] = os.clock()
            R.trips[circuit.id] = trips
            BA.note(string.format("Breaker %d back on.", circuit.id))
          end
        end }
      end
    end
  end
  -- 2) a glitch in the run: a lead popped out (the cable keeper below puts it back, first of everything)
  local glitch = lp:GetAttribute("Glitch")
  if O.glitches and type(glitch) == "string" and glitch ~= "" then
    R.glitchAt = R.glitchAt or os.clock()
  else
    if R.glitchAt then
      R.fixed += 1
      BA.note(string.format("Glitch fixed in %.1f s.", os.clock() - R.glitchAt))
    end
    R.glitchAt = nil
  end
  -- 3) the hands: anything left in them from a job that stopped half way
  if #W.held > 0 and due("hands", 1) then
    return { score = 90, name = "Put down what is held", run = function() BA.putDown() end }
  end
  -- 4) machines: wired, then switched on (a machine out of every lead's reach is the rigs part's to carry first)
  local retired = BA.rigs and BA.rigs.retired or {}
  for _, machine in ipairs(W.machines) do
    if machine.placed and not retired[machine.uid] then
      local need = machine.need
      local urgent = R.glitchAt and 98 or 70
      -- (a lead in at both ends is done: a node with no network because its rack has no uplink is the racks part's;
      -- offering it again every 3 s held the worker on nothing, 2026-12-16)
      local powerIn, netIn = R.inBoth(W, machine, "Power"), R.inBoth(W, machine, "Net")
      -- (power only once it has every part it boots with: its draw is then its full one, and the outlet chosen carries
      -- it. A half-built open frame plugged into a wall socket tripped it once its six cards were in)
      local booted = need == "" or NEEDS_POWER[need] or NEEDS_NET[need] or need == "NoCoolant"
      if O.wire and booted and not powerIn and (NEEDS_POWER[need] or not W.used[machine.uid .. "/Power"]) and R.wireable(W, machine, "Power") and due("wire.p." .. machine.uid, 3) then
        return { score = urgent, name = "Plug in power: " .. R.where(machine), run = function()
          local ok, why = R.wire(W, machine, "Power")
          if why == "nolead" then BA.noJudge = true end
          if ok then R.wired += 1 BA.note("Power lead plugged in.") else later("wire.p." .. machine.uid, why == "nolead" and 15 or 6) end
        end }
      end
      if O.wire and not netIn and (NEEDS_NET[need] or not W.used[machine.uid .. "/Net"]) and R.wireable(W, machine, "Net") and due("wire.n." .. machine.uid, 3) then
        return { score = urgent, name = "Plug in network: " .. R.where(machine), run = function()
          local ok, why = R.wire(W, machine, "Net")
          if why == "nolead" then BA.noJudge = true end
          if ok then R.wired += 1 BA.note("Network lead plugged in.") else later("wire.n." .. machine.uid, why == "nolead" and 15 or 6) end
        end }
      end
      local shed = R.shedUid == machine.uid and os.clock() - (R.shedAt or 0) < 120
      if O.powerOn and not machine.running and need == "" and not shed and due("power." .. machine.uid, 2) then
        return { score = 75, name = "Switch a machine on", run = function()
          if BA.powerOn(machine) then R.powered += 1 BA.note((machine.title or "A machine") .. " switched on.") end
        end }
      end
    end
  end
  -- 5) the run: started, resumed
  if O.train then
    local run = BA.run()
    if run.Active and run.Paused and due("resume", 3) then
      return { score = 80, name = "Resume the run", run = function() BA.call("TrainingIntent", "PauseRun", false) end }
    end
    if not run.Active and (tonumber(lp:GetAttribute("SiteCompute")) or 0) > 0 and due("startRun", 4) then
      return { score = 80, name = "Start a training run", run = function()
        local before = BA.gen()
        local ok, value, text = BA.call("TrainingIntent", "StartRun", nil)
        if ok then
          BA.note(string.format("Training Gen %d.", (tonumber(value) or before + 1)))
        else
          R.cantTrain = tostring(text or value)
          later("startRun", (value == "MaxGen" or value == "Waits") and 60 or 8)
        end
      end }
    end
  end
  -- 6) heat: doors open when the room warms (and shut again when cool, if asked)
  if O.doors and #W.doors > 0 and due("doors", 2) then
    local hottest = 0
    for _, machine in ipairs(W.machines) do hottest = math.max(hottest, machine.temp or 0) end
    local warm = hottest >= (O.hotAt or 30) or O.doorsAlways
    for _, door in ipairs(W.doors) do
      if door.Parent and door:GetAttribute("Owner") == lp.UserId and R.cooling(door) then
        local open = door:GetAttribute("Open") == true
        if warm and not open then
          return { score = 65, name = "Open a door to cool the room", run = function()
            if BA.door(door, true) then R.doors += 1 BA.note(string.format("Opened the %s: the room is %d C.", tostring(door:GetAttribute("Title") or "door"), hottest)) end
          end }
        elseif not warm and open and O.shutWhenCool and hottest < (O.hotAt or 30) - 8 then
          return { score = 15, name = "Shut a door", run = function() BA.door(door, false) end }
        end
      end
    end
  end
  return nil
end
-- (a door that cools a room: the ones Balancing.Core.Heat.Cooling names)
local coolingDoors
function R.cooling(door)
  if not coolingDoors then
    coolingDoors = {}
    local heat = BA.bal("Heat")
    for id, row in pairs(heat and type(heat.Cooling) == "table" and heat.Cooling or {}) do
      if type(row) == "table" and (row.Draws or 0) == 0 then coolingDoors[id] = true end
    end
  end
  return coolingDoors[door.Name] == true
end
-- A circuit that keeps tripping: the machine on it worth least per watt is switched off (the rigs part moves or
-- trims it later).
function R.shed(W, circuitId)
  local worst, worstValue
  for _, machine in ipairs(W.machines) do
    if R.machineCircuit(W, machine) == circuitId then
      local compute, draw = BA.rate(BA.machineOf(machine.model))
      local value = compute / math.max(draw, 1)
      if not worst or value < worstValue then worst, worstValue = machine, value end
    end
  end
  if worst then
    -- (its power lead out of that circuit: the wiring plugs it in again on a circuit with room)
    local plug = W.used[worst.uid .. "/Power"]
    local far
    for _, other in ipairs(plug and plug.cable.ends or {}) do
      if other ~= plug then far = other end
    end
    if far and far.state == "Plugged" then
      local ok = BA.reach(far.pos or worst.pos, far.intent or "PowerIntent", "Unplug", far.uid)
      BA.putDown()
      if ok then
        R.blockedCircuit = { id = circuitId, at = os.clock() }
        BA.note("Circuit " .. circuitId .. " kept tripping: moved a machine's lead to another circuit.")
        return
      end
    end
    BA.goNear(worst.pos, 3)
    local ok, state = BA.call("PartIntent", "Power", worst.uid)
    if ok and state == "On" then BA.call("PartIntent", "Power", worst.uid) end
    R.shedUid, R.shedAt = worst.uid, os.clock()
    BA.note("Circuit " .. circuitId .. " kept tripping: switched one machine off.")
  end
end

-- ---------------------------------------------------------------- ships and grades
local lastGen
local function watchShips()
  while B.alive do
    local gen = BA.gen()
    if lastGen and gen > lastGen then
      R.shipped += 1
      local generations = BA.bal("Training")
      local row = generations and type(generations.Generations) == "table" and generations.Generations[gen + 1]
      local name = row and row.Name or ("Gen " .. gen)
      BA.note(string.format("Shipped Gen %d, %s, grade %s.", gen, name, tostring(BA.training().Grade)))
      BA.toast("Model shipped", string.format("Gen %d %s, grade %s", gen, name, tostring(BA.training().Grade)), "brain", "ok")
    end
    lastGen = gen
    task.wait(1)
  end
end

local function start(hub)
  local defaults = { train = false, glitches = false, breakers = false, wire = false, powerOn = false, doors = false, doorsAlways = false,
    shutWhenCool = false, hotAt = 30 }
  local map = {}
  for id, default in pairs(defaults) do
    Config.define("buildai." .. id, default)
    map[id] = "buildai." .. id
  end
  R.O = Config.mirror(map)
  for _, id in ipairs({ "train", "glitches", "breakers", "wire", "powerOn", "doors" }) do BA.full(id) end
  task.spawn(B.safe("buildai.ships", watchShips))
end

local function cards(page)
  local run = page:section({ title = "Training", icon = "brain", desc = "Keeps a run going, fixes what breaks." })
  run:toggle({ id = "buildai.train", label = "Auto train", desc = "Starts the next generation, resumes a paused run.", default = false })
  run:toggle({ id = "buildai.glitches", label = "Fix glitches at once", desc = "Loose leads and power blips: an A grade.", default = false })
  run:toggle({ id = "buildai.breakers", label = "Reset breakers", desc = "Flips a tripped breaker back on.", default = false })
  local line = run:note({ icon = "info", text = "" })
  Motion.every(function()
    if not (line.frame.Parent and Window.anyOpen()) then return end
    local parts = { string.format("Shipped %d", R.shipped), string.format("glitches fixed %d", R.fixed), string.format("breakers %d", R.resets) }
    if R.cantTrain then parts[#parts + 1] = "last refusal: " .. R.cantTrain end
    line.set(table.concat(parts, "  ·  "))
  end, 1, "buildai.runLine")
  local room = page:section({ title = "Power and heat", icon = "zap", desc = "Every machine plugged in, on, and cool." })
  room:toggle({ id = "buildai.wire", label = "Plug in leads", desc = "Power and network, to the outlet with the most room.", default = false })
  room:toggle({ id = "buildai.powerOn", label = "Switch machines on", desc = "Presses the button when nothing is missing.", default = false })
  room:toggle({ id = "buildai.doors", label = "Open doors when warm", desc = "An open door sheds as much heat as the room.", default = false })
  room:slider({ id = "buildai.hotAt", label = "Warm at", desc = "Machines slow at 40 C.", min = 20, max = 39, step = 1, default = 30, suffix = " C" })
  room:toggle({ id = "buildai.doorsAlways", label = "Keep doors open", default = false })
  room:toggle({ id = "buildai.shutWhenCool", label = "Shut doors when cool", default = false })
  local power = room:note({ icon = "zap", text = "" })
  Motion.every(function()
    if not (power.frame.Parent and Window.anyOpen()) then return end
    local parts = {}
    for _, circuit in ipairs(R.circuits(BA.W)) do
      parts[#parts + 1] = string.format("C%d %s/%s W%s", circuit.id, BA.short(circuit.watts), BA.short(circuit.capacity), circuit.on and "" or " OFF")
    end
    local hottest = 0
    for _, machine in ipairs(BA.W and BA.W.machines or {}) do hottest = math.max(hottest, machine.temp or 0) end
    parts[#parts + 1] = string.format("%d C", hottest)
    power.set(table.concat(parts, "  ·  "))
  end, 1, "buildai.powerLine")
end

BA.parts[#BA.parts + 1] = { id = "run", start = start, want = want, farm = cards }
end


-- ---------------------------------------------------------------- start
if not B.spec then
  warn("[Build an AI] the farm did not register itself: nothing was started.")
  stopImpl()
  return
end

-- (the stop handle was registered at the top of the file, before the first yield: __BuildAIRayfield.stop
-- already points at this instance's stopImpl through that forwarding closure)

B.try("buildai.tabs", B.spec.tabs, hub)

-- what the farm needs from the executor, said once
local missing = {}
if type(require) ~= "function" then missing[#missing + 1] = "require" end
if type(firesignal) ~= "function" and type(getconnections) ~= "function" then missing[#missing + 1] = "firesignal/getconnections (pop-ups will not close)" end
if #missing > 0 then
  Window.toast({ title = "Your executor lacks some functions", text = table.concat(missing, ", "), time = 8 })
else
  Window.toast({ title = "Build an AI is ready", text = "Open the Farm tab and press Full auto.", time = 6 })
end
