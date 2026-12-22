-- ============================================================================
--  BuildAI_Rayfield benchmarks (simulated; see BENCHMARKS.md for method)
--  Runs the ORIGINAL and the REVISED chunk through identical mock scenarios
--  on a virtual clock and prints "RESULT <key> <value>" lines for the runner.
--  Numbers are scheduler-exact under simulation; they measure logic (ticks,
--  writes, cache misses, guarded recomputes), NOT on-device milliseconds.
-- ============================================================================

local function result(key, value) print("RESULT " .. key .. " " .. tostring(value)) end

local function loadWith(runner, opts)
  local env = freshScenario(opts)
  loadInto(env, runner)
  return env
end

-- ---------------------------------------------------------------- BM1: recompute while the window is hidden
-- Proxy for "expensive status recompute": LocalPlayer:FindFirstChild calls,
-- which every data/status path makes via BA.data()/clientFolder(). The
-- pop-up/sample loop (unguarded, identical in both) is part of both numbers;
-- the visible-minus-hidden difference isolates the guarded status jobs.
local function measureHidden(runner, label)
  local env = loadWith(runner)
  local R = env.rayfields[1]
  step(2)
  local f0 = env.player._findCount
  step(10)
  local visibleDelta = env.player._findCount - f0
  R._visible = false
  local f1 = env.player._findCount
  step(10)
  local hiddenDelta = env.player._findCount - f1
  result("hidden_" .. label .. "_visible_finds_10s", visibleDelta)
  result("hidden_" .. label .. "_hidden_finds_10s", hiddenDelta)
  result("hidden_" .. label .. "_guarded_finds_avoided", visibleDelta - hiddenDelta)
end
measureHidden(__runRevised, "rev")
if HAS_ORIG then measureHidden(__runOrig, "orig") end

-- ---------------------------------------------------------------- BM2: delayed save firing after stop()
-- Identical trigger for both chunks: press Full auto (fires ~50 Config.set
-- calls, debounced), stop 0.2 s later, then watch for writes.
local function measureSaveAfterStop(runner, label)
  local env = loadWith(runner)
  local R = env.rayfields[1]
  step(1.5) -- flush load-time saves
  local tab = R.windows[1].tabs[1]
  local btn
  for _, el in ipairs(tab.elements) do if el.kind == "button" and el.Name == "Full auto" then btn = el end end
  check(btn ~= nil, "Full auto button found")
  local mark = #env.writes
  btn._cb()
  step(0.2)
  env.genv.__BuildAIRayfield.stop()
  step(2)
  result("saveafterstop_" .. label .. "_writes", #env.writes - mark)
end
measureSaveAfterStop(__runRevised, "rev")
if HAS_ORIG then measureSaveAfterStop(__runOrig, "orig") end

-- ---------------------------------------------------------------- BM3: Motion.every semantics, original vs revised
-- The original Motion.every copied verbatim (supplied file lines 108-122,
-- B replaced by a fixture table). Same scheduler, same virtual clock.
local OrigB = { alive = true, faults = 0 }
local function origTrace(err) return debug.traceback(tostring(err), 2) end
function OrigB.fault(_scope, _err) OrigB.faults += 1 end
function OrigB.try(scope, fn, ...)
  local ok, a, b, c = xpcall(fn, origTrace, ...)
  if not ok then OrigB.fault(scope, a) return nil end
  return a, b, c
end
local OrigMotion = {}
function OrigMotion.every(fn, hz, scope) -- verbatim structure of the original
  local job = { dead = false }
  local interval = hz and hz > 0 and 1 / hz or nil
  function job.cancel() job.dead = true end
  TASK.spawn(function()
    local last = os.clock()
    while OrigB.alive and not job.dead do
      local now = os.clock()
      OrigB.try(scope or "job", fn, now - last)
      last = now
      if interval then TASK.wait(interval) else TASK.wait() end
    end
  end)
  return job
end

local function measureMotion(kind)
  -- kind: "drift" | "dedupe" | "fail"; returns tick stats string for the impl given
  resetScheduler()
  local starts, ticks = {}, 0
  local every
  if kind.impl == "orig" then every = OrigMotion.every else every = kind.motionEvery end
  if kind.mode == "drift" then
    every(function() starts[#starts + 1] = VIRTUAL.now TASK.wait(0.2) end, 2, "bench.drift")
    step(4.1)
    if #starts < 2 then return 0 end
    local total = starts[#starts] - starts[1]
    return string.format("%.3f", total / (#starts - 1))
  elseif kind.mode == "dedupe" then
    every(function() ticks += 1 end, 2, "bench.dedupe")
    every(function() ticks += 1 end, 2, "bench.dedupe")
    step(2.5)
    return ticks
  else -- fail
    every(function() ticks += 1 error("boom") end, 1, "bench.fail")
    step(20)
    return ticks
  end
end

local function loadFreshForBench()
  local env = loadWith(__runRevised)
  return env.genv.__BuildAIRayfieldInternals
end

do
  local env = loadFreshForBench()
  local motion = env.Motion.every
  result("motion_drift_orig_mean_period", measureMotion({ impl = "orig", mode = "drift" }))
  result("motion_drift_rev_mean_period", measureMotion({ impl = "rev", motionEvery = motion, mode = "drift" }))
  result("motion_dedupe_orig_ticks_2_5s", measureMotion({ impl = "orig", mode = "dedupe" }))
  result("motion_dedupe_rev_ticks_2_5s", measureMotion({ impl = "rev", motionEvery = motion, mode = "dedupe" }))
  result("motion_fail_orig_ticks_20s", measureMotion({ impl = "orig", mode = "fail" }))
  result("motion_fail_rev_ticks_20s", measureMotion({ impl = "rev", motionEvery = motion, mode = "fail" }))
end

-- ---------------------------------------------------------------- BM4: machineCache behaviour
-- Original logic copied verbatim (clear-all at >400). Revised: the real
-- BA.machineOf from the loaded chunk. Pass = re-request 450 machines after
-- inserting them; count fresh Deserialise calls (cache misses).
local function makeOrigMachineCache(counter)
  local cache, count = {}, 0
  local function machineOf(json)
    local hit = cache[json]
    if hit then return hit end
    counter.n += 1
    local machine = { json = json }
    count += 1
    if count > 400 then cache, count = {}, 0 end
    cache[json] = machine
    return machine
  end
  return machineOf
end

local function measureMachineCache(label, order)
  resetScheduler()
  local jsons = {}
  for i = 1, 450 do jsons[i] = jsonEncode({ n = i }) end
  if label == "orig" then
    local counter = { n = 0 }
    local machineOf = makeOrigMachineCache(counter)
    for i = 1, 450 do machineOf(jsons[i]) end
    counter.n = 0
    if order == "forward" then
      for i = 1, 450 do machineOf(jsons[i]) end
    else
      for i = 450, 1, -1 do machineOf(jsons[i]) end
    end
    return counter.n
  else
    local env = loadWith(__runRevised)
    local BA = env.genv.__BuildAIRayfieldInternals.B.BuildAI
    local machineNode = newInstance("ModuleScript")
    buildGameTree(env, { sharedCore = { Machine = machineNode } })
    local counter = { n = 0 }
    env.modules[machineNode] = {
      Deserialise = function(raw) counter.n += 1 return { tag = raw.n } end,
    }
    local models = {}
    for i = 1, 450 do
      local m = newInstance("Model")
      m._attrs.MachineJson = jsons[i]
      models[i] = m
      BA.machineOf(m)
    end
    counter.n = 0
    if order == "forward" then
      for i = 1, 450 do BA.machineOf(models[i]) end
    else
      for i = 450, 1, -1 do BA.machineOf(models[i]) end
    end
    return counter.n
  end
end
result("machine_orig_forward_deser", measureMachineCache("orig", "forward"))
result("machine_rev_forward_deser", measureMachineCache("rev", "forward"))
result("machine_orig_reverse_deser", measureMachineCache("orig", "reverse"))
result("machine_rev_reverse_deser", measureMachineCache("rev", "reverse"))

-- ---------------------------------------------------------------- BM5: out-of-range saved slider value
do
  local saveJson = '{"buildai.hotAt":1000000}'
  local envR = loadWith(__runRevised, { saveJson = saveJson })
  result("config_hotAt_rev_config_value", envR.genv.__BuildAIRayfieldInternals.Config.get("buildai.hotAt"))
  if HAS_ORIG then
    local envO = loadWith(__runOrig, { saveJson = saveJson })
    local slider
    for _, tab in ipairs(envO.rayfields[1].windows[1].tabs) do
      for _, el in ipairs(tab.elements) do if el.kind == "slider" and el.Name == "Warm at" then slider = el end end
    end
    result("config_hotAt_orig_element_value", slider and slider.CurrentValue or "not-found")
    local wFound = false
    for _, tab in ipairs(envO.rayfields[1].windows[1].tabs) do
      for _, el in ipairs(tab.elements) do if el.Name == "Warm at" then wFound = true end end
    end
    result("config_hotAt_orig_element_found", wFound and 1 or 0)
  end
end

print("BENCHMARKS DONE threadErrors=" .. #THREAD_ERRORS)
