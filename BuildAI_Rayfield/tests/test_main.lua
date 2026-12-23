-- ============================================================================
--  BuildAI_Rayfield tests (run by run_tests.py, which concatenates:
--  harness_mocks.lua + a wrapper that binds the mocks as locals around
--  BuildAI_Rayfield.lua + this file). Everything here runs against simulated
--  APIs only: no game process, no network, no executor privileges.
--  Timing assertions use the harness's virtual clock and are exact, not
--  wall-clock measurements. On-device CPU/memory numbers are NOT claimed
--  here; see benchmarks/results/BENCHMARKS.md for what was measured and how.
-- ============================================================================

local PINNED_URL = "https://raw.githubusercontent.com/SiriusSoftwareLtd/Rayfield/c1971c5ea990544b07dbad91a9f1cd753089291b/source.lua"
local PINNED_COMMIT = "c1971c5ea990544b07dbad91a9f1cd753089291b"

local function loadFresh(opts)
  local env = freshScenario(opts)
  loadInto(env, __runRevised)
  return env, env.genv.__BuildAIRayfieldInternals, env.rayfields[1]
end
local function noThreadErrors()
  if #THREAD_ERRORS > 0 then error("background thread errors: " .. table.concat(THREAD_ERRORS, " | ")) end
end

test("json codec round-trips (harness sanity)", function()
  local src = { a = { 1, 2.5, true, "x\ny\"z" }, b = "plain", c = { nested = { deep = 3 } } }
  local back = jsonDecode(jsonEncode(src))
  eq(back.a[1], 1) eq(back.a[2], 2.5) eq(back.a[3], true) eq(back.a[4], "x\ny\"z")
  eq(back.b, "plain") eq(back.c.nested.deep, 3)
end)

test("happy-path load: window, tabs, ready toast, deduped status line", function()
  local env, internals, R = loadFresh()
  check(internals ~= nil, "test hooks exposed")
  check(env.genv.__BuildAIRayfield and type(env.genv.__BuildAIRayfield.stop) == "function", "stop handle present")
  eq(#env.httpGetUrls, 1)
  eq(env.httpGetUrls[1], PINNED_URL, "Rayfield must load from the pinned commit, not a moving branch")
  eq(env.genv.RAYFIELD_ANALYTICS, false, "analytics opted out before Rayfield loads")
  eq(internals.rayfieldCommit, PINNED_COMMIT)
  eq(#R.windows, 1)
  check(#R.windows[1].tabs >= 4, "farm page plus part pages built (got " .. #R.windows[1].tabs .. ")")
  local ready = false
  for _, n in ipairs(R.notifies) do if string.find(n.Title, "ready", 1, true) then ready = true end end
  check(ready, "ready toast shown when executor functions are present")
  local statusPara = findElement(R, 1, 1, "paragraph", "Status")
  check(statusPara ~= nil, "status paragraph exists")
  step(3)
  eq(statusPara.setCount, 0, "unchanged status text must not re-render at all (creation paints directly, ticks dedupe)")
  eq(statusPara.Content, "Waiting for the game's data.")
  noThreadErrors()
end)

test("production load (test hooks off): no internals exposed, script still works", function()
  local env = freshScenario({ noTestHooks = true })
  loadInto(env, __runRevised)
  eq(env.genv.__BuildAIRayfieldInternals, nil, "internals must not be exposed unless BUILDAI_TEST_HOOKS=true")
  check(env.genv.__BuildAIRayfield and type(env.genv.__BuildAIRayfield.stop) == "function")
  eq(#env.rayfields, 1)
  step(2)
  env.genv.__BuildAIRayfield.stop()
  eq(env.rayfields[1]._destroyed, 1)
  noThreadErrors()
end)

test("util.comma / util.duration edge cases", function()
  local _, internals = loadFresh()
  local u = internals.util
  eq(u.comma(0), "0") eq(u.comma(999), "999") eq(u.comma(1000), "1,000")
  eq(u.comma(1234567), "1,234,567") eq(u.comma(-1234), "-1,234", "original reverse-gsub left a trailing comma on negatives")
  eq(u.comma(1e15), "1,000,000,000,000,000")
  eq(u.comma(math.huge), "0") eq(u.comma(0 / 0), "0") eq(u.comma("junk"), "0")
  eq(u.duration(0), "0s") eq(u.duration(65), "1m 05s") eq(u.duration(3661), "1h 01m") eq(u.duration(-5), "0s")
end)

test("config: stored numbers are clamped/snapped when the owning control defines its schema", function()
  local env, internals = loadFresh({ saveJson = '{"t.num":1000000,"buildai.hotAt":1000000,"buildai.popupDelay":99,"buildai.yieldFor":1,"buildai.settle":0.9}' })
  local C = internals.Config
  eq(C.get("buildai.hotAt"), 39, "slider range 20..39 applied over the farm's schema-less first define")
  eq(C.get("buildai.popupDelay"), 3)
  eq(C.get("buildai.yieldFor"), 2)
  approx(C.get("buildai.settle"), 0.5, 1e-9)
  C.define("t.num", 30)
  eq(C.get("t.num"), 1000000, "no schema yet: finite stored number kept as-is")
  C.define("t.num", 30, { min = 20, max = 39, step = 1 })
  eq(C.get("t.num"), 39, "second define with schema sanitizes the already-loaded value")
  C.set("t.num", 25.6)
  eq(C.get("t.num"), 26, "snapped to step")
  C.set("t.num", math.huge)
  eq(C.get("t.num"), 30, "non-finite falls back to the default")
  C.set("t.num", "abc")
  eq(C.get("t.num"), 30)
  C.set("t.num", 5)
  eq(C.get("t.num"), 20, "clamped to min")
  -- mirrors created before the schema arrives must be refreshed by the define that brings it:
  -- the farm mirrors BA.O/R.O in start(), before the slider/multi specs define their schemas
  local BA = internals.B.BuildAI
  eq(BA.runner.O.hotAt, 39, "run part mirror sees the sanitized hotAt, not the stored 1000000")
  eq(BA.O.popupDelay, 3, "core mirror sees the sanitized popupDelay")
  eq(BA.O.yieldFor, 2, "core mirror sees the sanitized yieldFor")
  approx(BA.O.settle, 0.5, 1e-9, "core mirror sees the sanitized settle")
end)

test("config: bool/list/string/generic validation and copy isolation", function()
  local _, internals = loadFresh({ saveJson = '{"buildai.closeWindows":["MonitorController","Bogus","MonitorController",42],"buildai.buyKinds":["Gpu","Nope"],"buildai.closePopups":"yes","t.lst2":["c","x"]}' })
  local C = internals.Config
  listEq(C.get("buildai.closeWindows"), { "MonitorController" }, "unknown + duplicate + non-string ids dropped")
  listEq(C.get("buildai.buyKinds"), { "Gpu", "Racks", "Tools" }, "the farm one-time kindsV2 migration adds Racks+Tools; the unknown id is filtered by the multi schema")
  eq(C.get("buildai.closePopups"), true, "non-boolean stored value falls back to the default")
  C.define("t.lst2", { "a" }, { options = { "a", "b", "c" } })
  listEq(C.get("t.lst2"), { "c" })
  C.define("t.lst", { "a" }, { options = { "a", "b", "c" } })
  C.set("t.lst", { "b", "b", "zzz", 42 })
  listEq(C.get("t.lst"), { "b" })
  local G = internals.B.BuildAI.rigs
  check(G ~= nil and G.O ~= nil, "rigs mirror available")
  eq(G.O.kinds.Nope, nil, "rigs kinds set built from the sanitized mirror: unknown id gone")
  eq(G.O.kinds.Gpu, true)
  C.define("t.flag", true)
  C.set("t.flag", "x")
  eq(C.get("t.flag"), true)
  C.define("t.rec", {})
  C.set("t.rec", { { id = "Gpu", n = math.huge, t = 5 }, 7 })
  eq(C.get("t.rec")[1].n, 0, "non-finite nested number neutralised")
  eq(C.get("t.rec")[2], 7)
  local srcList = { { id = "Ram", n = 1 } }
  C.set("t.rec", srcList)
  srcList[1].n = 999
  eq(C.get("t.rec")[1].n, 1, "stored value is a copy, later mutation of the source cannot reach it")
  C.define("t.str", "hi")
  C.set("t.str", 123)
  eq(C.get("t.str"), "hi")
  C.set("t.str", string.rep("y", 300))
  eq(#C.get("t.str"), 256, "strings capped")
end)

test("config: listeners fire once per actual change; unsubscribe works", function()
  local _, internals = loadFresh()
  local C = internals.Config
  C.define("t.cnt", 0)
  local calls, other = {}, 0
  C.on("t.cnt", function(v, old) calls[#calls + 1] = { v, old } end)
  C.set("t.cnt", 1)
  C.set("t.cnt", 1)
  C.set("t.cnt", 2)
  eq(#calls, 2, "unchanged scalar set is a no-op")
  eq(calls[1][1], 1) eq(calls[1][2], 0) eq(calls[2][1], 2) eq(calls[2][2], 1)
  local off = C.on("t.cnt", function() other += 1 end)
  off()
  C.set("t.cnt", 3)
  eq(other, 0, "unsubscribed listener not called")
end)

test("Motion.every: same scope replaces (no stacked duplicate loops), cancel stops", function()
  local _, internals = loadFresh()
  local ticks = 0
  local job1 = internals.Motion.every(function() ticks += 1 end, 2, "t.dedupe")
  local job2 = internals.Motion.every(function() ticks += 1 end, 2, "t.dedupe")
  step(2.5) -- hz=2 -> ticks at 0, .5, 1, 1.5, 2, 2.5 for ONE job
  check(ticks >= 5 and ticks <= 7, "one job's worth of ticks, got " .. ticks)
  job1.cancel() -- already replaced: must not kill job2
  local before = ticks
  step(1)
  check(ticks > before, "second job still running after cancelling the replaced one")
  job2.cancel()
  before = ticks
  step(2)
  eq(ticks, before, "cancelled job never ticks again")
  job2.cancel() -- idempotent
end)

test("Motion.every: start-to-start scheduling (no drift)", function()
  local _, internals = loadFresh()
  local starts = {}
  internals.Motion.every(function()
    starts[#starts + 1] = VIRTUAL.now
    TASK.wait(0.2) -- simulate 0.2 s of work inside the tick
  end, 2, "t.drift")
  step(2.6)
  check(#starts >= 5, "ticks at 0,.5,1,1.5,2,2.5 expected, got " .. #starts)
  for i = 2, math.min(5, #starts) do
    approx(starts[i] - starts[i - 1], 0.5, 0.03, "period stays at the interval, work time is absorbed")
  end
end)

test("Motion.every: repeated failure backs off, success restores the rate", function()
  local env, internals = loadFresh()
  local failing, ticks = true, 0
  internals.Motion.every(function()
    ticks += 1
    if failing then error("boom") end
  end, 1, "t.backoff")
  step(20)
  check(ticks >= 3 and ticks <= 5, "backed-off ticks at ~0,2,6,14 expected, got " .. ticks)
  local warnCount = 0
  for _, w in ipairs(env.warns) do if string.find(w, "t.backoff", 1, true) then warnCount += 1 end end
  check(warnCount <= 3, "fault logging stays throttled, got " .. warnCount)
  failing = false
  local before = ticks
  step(5.2) -- the already-scheduled backoff wait (to ~t=22) still applies; then 1 s ticks resume
  check(ticks - before >= 3, "healthy ticks resume at the requested rate")
end)

test("Motion.every: hz is clamped so a bad rate cannot spin", function()
  local _, internals = loadFresh()
  local ticks = 0
  internals.Motion.every(function() ticks += 1 end, 1000, "t.clamp")
  step(1)
  check(ticks <= 12 and ticks >= 8, "1000 Hz clamped to 10 Hz: ~11 ticks in 1 s, got " .. ticks)
end)

test("Window.anyOpen follows Rayfield visibility; status job recomputes only while visible", function()
  local env, internals, R = loadFresh()
  eq(internals.Window.anyOpen(), true)
  local doing = findElement(R, 1, 1, "paragraph", "Now")
  check(doing ~= nil, "doing paragraph exists")
  R._visible = false
  eq(internals.Window.anyOpen(), false)
  internals.B.BuildAI.status = "MARKER-HIDDEN"
  step(2)
  check(not string.find(doing.Content or "", "MARKER-HIDDEN", 1, true), "job body skipped while hidden")
  R._visible = true
  step(2.5) -- the status job runs at 0.5 Hz (2 s period)
  check(string.find(doing.Content or "", "MARKER-HIDDEN", 1, true) ~= nil, "job resumes when visible again")
end)

test("Window.anyOpen degrades to true when Rayfield has no IsVisible (older builds)", function()
  local _, internals, R = loadFresh({ noIsVisible = true })
  R._visible = false
  eq(internals.Window.anyOpen(), true)
end)

test("hub elements: toggle/slider/multi/note through the real shim, with pinned Set semantics", function()
  local env, internals, R = loadFresh()
  local captured
  internals.hub:page({ id = "testpage", title = "TestPage", build = function(page)
    local s = page:section({ title = "S" })
    s:toggle({ id = "t.tgl", label = "Tgl", default = true })
    s:slider({ id = "t.sld", label = "Sld", min = 0, max = 10, step = 2, default = 4 })
    s:slider({ id = "t.bad", label = "Bad", min = 10, max = 5, step = 0, default = 3 })
    s:multi({ id = "t.mlt", label = "Mlt", options = { { "a", "Alpha" }, { "b", "Beta" }, { "a2", "Alpha" } }, default = { "b" } })
    captured = s:note({ icon = "info", text = "hello" })
  end })
  local window = R.windows[1]
  local tab = window.tabs[#window.tabs]
  local function find(kind, name)
    for _, el in ipairs(tab.elements) do if el.kind == kind and el.Name == name then return el end end
    return nil
  end
  local tgl, sld, bad, mlt = find("toggle", "Tgl"), find("slider", "Sld"), find("slider", "Bad"), find("dropdown", "Mlt")
  check(tgl and sld and bad and mlt, "all elements created")
  eq(tgl.CurrentValue, true)
  eq(sld.CurrentValue, 4) eq(sld.Increment, 2)
  listEq(bad.Range, { 10, 110 }, "bad spec range (min>=max) falls back to min..min+100 instead of breaking element creation")
  eq(bad.Increment, 1, "step 0 would divide by zero in Rayfield's drag math: guarded to 1")
  listEq(mlt.Options, { "Alpha", "Beta" }, "duplicate label option skipped")
  -- note handle lifecycle
  eq(captured.frame.Parent, true)
  local para = captured.element
  eq(para.setCount, 0, "creation paints directly; no Set yet")
  captured.set("hello")
  eq(para.setCount, 0, "same text: no re-render")
  captured.set("world")
  eq(para.setCount, 1)
  captured.set("world")
  eq(para.setCount, 1)
  para._failNext = true
  captured.set("boom1")
  eq(para.setCount, 2)
  captured.set("boom1")
  eq(para.setCount, 3, "failed Set is retried on the next tick, not marked as shown")
  eq(para.Content, "boom1")
  -- toggle: user click -> config; programmatic set -> element, without callback loops
  local listenerCalls = 0
  internals.Config.on("t.tgl", function() listenerCalls += 1 end)
  tgl._cb(false) -- what pinned Rayfield fires on click
  eq(internals.Config.get("t.tgl"), false) eq(listenerCalls, 1)
  internals.Config.set("t.tgl", true)
  eq(internals.Config.get("t.tgl"), true)
  eq(tgl.CurrentValue, true)
  eq(listenerCalls, 2, "push Set fires the callback inside Rayfield; the pushing guard must absorb it")
  -- slider snap + callback clamp
  internals.Config.set("t.sld", 7)
  eq(internals.Config.get("t.sld"), 8, "step 2 snap")
  eq(sld.CurrentValue, 8)
  sld._cb(999)
  eq(internals.Config.get("t.sld"), 10, "out-of-range callback value clamped by config validation")
  -- multi pick + push
  mlt:_pick({ "Alpha" })
  listEq(internals.Config.get("t.mlt"), { "a" })
  local mltCalls = 0
  internals.Config.on("t.mlt", function() mltCalls += 1 end)
  internals.Config.set("t.mlt", { "b", "zzz", "b" })
  listEq(internals.Config.get("t.mlt"), { "b" })
  listEq(mlt.CurrentOption, { "Beta" })
  eq(mltCalls, 1, "dropdown push must not loop back into config")
end)

test("hub:page survives bad specs and a throwing build; `building` always resets", function()
  local _, internals, R = loadFresh()
  internals.hub:page(nil)
  internals.hub:page({ id = "nobuild" })
  internals.hub:page({ id = "thrower", title = "Thrower", build = function(page)
    local s = page:section({ title = "P" })
    s:toggle({ id = "t.partial", label = "Partial", default = false })
    error("build boom")
  end })
  local window = R.windows[1]
  local tab = window.tabs[#window.tabs]
  eq(tab._name, "Thrower", "partial page still gets its tab")
  local el
  for _, e in ipairs(tab.elements) do if e.kind == "toggle" then el = e end end
  check(el ~= nil, "element created before the throw exists")
  el._cb(true) -- if `building` stayed true, this callback would be swallowed for ever
  eq(internals.Config.get("t.partial"), true, "building flag reset after a throwing build")
end)

test("stop(): cancels jobs, detaches handles, disconnects input, destroys window once, blocks pending save", function()
  local env, internals, R = loadFresh()
  local C = internals.Config
  C.define("t.x", 0)
  step(1.5) -- flush load-time saves
  local ticks = 0
  internals.Motion.every(function() ticks += 1 end, 2, "t.stopjob")
  step(1)
  check(ticks >= 2, "job ticking before stop")
  C.set("t.x", 6) -- schedules a save 1 s out
  internals.stop()
  eq(R._destroyed, 1)
  eq(countKeys(internals.jobsByScope), 0, "job registry cleared")
  eq(#internals.noteHandles, 0, "note handles detached")
  eq(C.get("t.x"), nil, "config tables cleared")
  eq(env.uis.InputBegan._conns[1]._disc, true, "input connection disconnected")
  local writesAtStop, ticksAtStop = #env.writes, ticks
  step(3)
  eq(#env.writes, writesAtStop, "pending save of a stopped instance never writes")
  eq(ticks, ticksAtStop, "no job ticks after stop")
  internals.stop()
  eq(R._destroyed, 1, "stop is idempotent")
  noThreadErrors()
end)

test("double load without explicit stop replaces the first instance (incl. save race)", function()
  local env = freshScenario()
  loadInto(env, __runRevised)
  local internals1 = env.genv.__BuildAIRayfieldInternals
  local ticks1 = 0
  internals1.Motion.every(function() ticks1 += 1 end, 2, "t.once")
  internals1.Config.define("t.inst", "")
  step(1)
  check(ticks1 >= 2, "first instance job ticking")
  internals1.Config.set("t.inst", "one") -- save scheduled 1 s out on instance 1
  local writesMark = #env.writes
  loadInto(env, __runRevised) -- second execution: must stop the first BEFORE it can write
  eq(env.rayfields[1]._destroyed, 1, "first Rayfield destroyed by the second load")
  eq(#env.rayfields, 2)
  check(env.genv.__BuildAIRayfieldInternals ~= internals1)
  local frozen = ticks1
  step(2)
  eq(ticks1, frozen, "first instance jobs are dead")
  for i = writesMark + 1, #env.writes do
    check(not string.find(env.writes[i].text, '"one"', 1, true), "stale instance must not overwrite the save file")
  end
  env.genv.__BuildAIRayfield.stop()
  eq(env.rayfields[2]._destroyed, 1)
  noThreadErrors()
end)

test("config save: rapid sets coalesce into one write with the latest value", function()
  local env, internals = loadFresh()
  step(1.5)
  local mark = #env.writes
  internals.Config.define("t.n", 0)
  internals.Config.set("t.n", 1)
  internals.Config.set("t.n", 2)
  internals.Config.set("t.n", 3)
  step(1.5)
  eq(#env.writes - mark, 1, "debounced to a single write")
  eq(jsonDecode(env.writes[#env.writes].text).t_n, nil, "keys are dotted ids, sanity below")
  eq(jsonDecode(env.writes[#env.writes].text)["t.n"], 3)
end)

test("config load: oversized or invalid save file falls back to defaults without hanging", function()
  local _, internals = loadFresh({ saveJson = string.rep("x", 300000) })
  eq(internals.Config.get("buildai.hotAt"), 30)
  local _, internals2 = loadFresh({ saveJson = "{oops not json" })
  eq(internals2.Config.get("buildai.hotAt"), 30)
end)

test("Rayfield loader fails closed: 404 body, wrong shape, exploding chunk, wrong place", function()
  for _, mode in ipairs({ "404", "badlib", "errorlib" }) do
    local env = freshScenario({ httpGetMode = mode })
    local ok = pcall(loadInto, env, __runRevised)
    check(ok, "chunk must return cleanly on Rayfield failure (" .. mode .. "), not throw")
    eq(#env.rayfields, 0, mode .. ": no Rayfield module accepted")
    eq(env.genv.__BuildAIRayfield, nil, mode .. ": own handle cleared so a retry starts clean")
  end
  local env = freshScenario({ placeId = 999, gameId = 999 })
  local ok = pcall(loadInto, env, __runRevised)
  check(ok)
  eq(#env.httpGetUrls, 0, "wrong place: nothing is even downloaded")
  eq(env.genv.__BuildAIRayfield, nil)
end)

test("tab creation without an icon falls back to a plain tab", function()
  local _, _, R = loadFresh({ failTabIcon = true })
  check(#R.windows[1].tabs >= 3, "tabs still created via the icon-less fallback path")
end)

test("no executor privileges: script loads, identity() no-ops, missing functions are reported once", function()
  local env, internals, R = loadFresh({ noRequire = true, noFiresignal = true })
  check(internals.B.BuildAI ~= nil, "farm registered")
  internals.B.identity() -- setthreadidentity absent in this env: must be a safe no-op
  local said = false
  for _, n in ipairs(R.notifies) do if string.find(n.Title, "executor lacks", 1, true) then said = true end end
  check(said, "missing-functions toast shown")
  noThreadErrors()
end)

test("farm fixes: subject() nil-player guard, refused-reason cap, helpOrders pruning", function()
  local env, internals = loadFresh()
  local BA = internals.B.BuildAI
  local lot = newInstance("Folder")
  lot._attrs.HelpPending = 0
  BA.help = { lot = lot, owner = 2, player = nil }
  eq(BA.subject(), internals.B.LP, "mate left (player nil): subject falls back to the local player instead of nil")
  BA.help = nil
  BA.reasons = {}
  for i = 1, 300 do BA.refusedFor("ShopIntent", "Reason" .. i) end
  eq(countKeys(BA.reasons), 256, "distinct refusal reasons capped")
  eq(BA.refused, 300, "the refused total still counts every refusal")
  BA.help = { lot = lot, owner = 2, player = env.player }
  BA.helpOrders = { { at = VIRTUAL.now - 200, id = 1, count = 1 }, { at = VIRTUAL.now - 10, id = 2, count = 1 }, { at = VIRTUAL.now - 500, id = 3, count = 1 } }
  BA.orders()
  eq(#BA.helpOrders, 1, "expired help orders pruned in place")
  eq(BA.helpOrders[1].id, 2)
  BA.help = nil
end)

test("farm fixes: machineCache evicts FIFO instead of clear-all", function()
  local env, internals = loadFresh()
  local BA = internals.B.BuildAI
  local machineNode = newInstance("ModuleScript")
  buildGameTree(env, { sharedCore = { Machine = machineNode } })
  env.modules[machineNode] = {
    Deserialise = function(raw) return { tag = raw.n } end,
  }
  local models, refs = {}, {}
  for i = 1, 450 do
    local m = newInstance("Model")
    m._attrs.MachineJson = jsonEncode({ n = i })
    models[i] = m
    refs[i] = BA.machineOf(m)
    check(refs[i] ~= nil, "machine " .. i .. " deserialised")
  end
  eq(BA.machineOf(models[450]), refs[450], "newest entry still cached")
  eq(BA.machineOf(models[100]), refs[100], "entry 100 survived the bounded eviction")
  check(BA.machineOf(models[1]) ~= refs[1], "oldest entry was evicted (re-deserialised), cache stayed bounded without a clear-all")
end)

test("farm fixes: invoke timeout circuit breaker prevents thread pile-up", function()
  local env, internals = loadFresh()
  local BA = internals.B.BuildAI
  local remote = newInstance("RemoteFunction")
  local tree = buildGameTree(env, { remotes = { ["RF/TrainingIntent"] = remote } })
  remote.Parent = tree.net
  env.invokeCalls = 0
  remote.InvokeServer = function(_self, ...)
    env.invokeCalls += 1
    TASK.wait(100) -- a server that never answers in time
    return true
  end
  local res
  TASK.spawn(function() res = table.pack(BA.call("TrainingIntent", "StartRun", nil)) end)
  step(11)
  check(res ~= nil and res[1] == false and res[2] == "Timeout", "first call times out")
  eq(env.invokeCalls, 1)
  local res2
  TASK.spawn(function() res2 = table.pack(BA.call("TrainingIntent", "StartRun", nil)) end)
  step(1)
  check(res2 ~= nil and res2[1] == false and res2[2] == "Unloaded", "breaker rejects immediately during cooldown")
  eq(env.invokeCalls, 1, "no second unanswered invoke was spawned")
  step(5) -- cooldown (5 s from the timeout at ~t=10) expires
  local res3
  TASK.spawn(function() res3 = table.pack(BA.call("TrainingIntent", "StartRun", nil)) end)
  step(0.5)
  eq(env.invokeCalls, 2, "after cooldown, invokes flow again")
  eq(res3, nil, "third invoke still in flight (its server is silent)")
end)

test("farm fixes: BA.tries sweep bounds growth, retryAll resets the counter", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  if BA.stopped == nil then BA.stopped = {} end
  if BA.ledger == nil then BA.ledger = {} end
  for i = 1, 600 do BA.judge({ name = "job" .. i, score = 10 }, "sig") end
  local n = countKeys(BA.tries)
  check(n <= 512 and n >= 380, "tries table bounded by the sweep, got " .. n)
  BA.retryAll()
  eq(countKeys(BA.tries), 0)
end)


test("anti-AFK: ligado por padrão; pulsa só após 50 s sem input; respeita o toggle", function()
  local env = freshScenario()
  local vu = { captures = 0, clicks = 0 }
  function vu:CaptureController() self.captures += 1 end
  function vu:ClickButton2(v) self.clicks += 1 check(v ~= nil and v.X == 0, "pulso com Vector2") end
  env.services.VirtualUser = vu
  loadInto(env, __runRevised)
  local internals = env.genv.__BuildAIRayfieldInternals
  eq(internals.Config.get("buildai.antiAfk"), true, "anti-AFK ligado por padrão")
  eq(internals.B.BuildAI.O.antiAfk, true, "espelho BA.O reflete o padrão")
  step(6)
  eq(vu.clicks, 1, "sem nenhum input: primeiro pulso no primeiro tick")
  eq(vu.captures, 1)
  step(50)
  eq(vu.clicks, 2, "segundo pulso após o cooldown de 55 s")
  -- jogador mexeu (toque): touched atualiza e o pulso é adiado
  env.uis.InputBegan:Fire({ UserInputType = ENUM.UserInputType.Touch }, false)
  step(30)
  eq(vu.clicks, 2, "com input recente, nenhum pulso")
  -- desligado pelo toggle: mesmo idle há muito tempo, nada acontece
  internals.B.BuildAI.touched = VIRTUAL.now - 200
  internals.Config.set("buildai.antiAfk", false)
  step(10)
  eq(vu.clicks, 2, "toggle desligado: sem pulsos")
  -- religado: volta a pulsar assim que o cooldown de 55s do pulso anterior
  -- (t=55) vence, no tick de t=110
  internals.Config.set("buildai.antiAfk", true)
  step(20)
  eq(vu.clicks, 3, "toggle religado: pulso volta")
  noThreadErrors()
end)

test("anti-AFK: sem VirtualUser fica quieto (sem erros de thread)", function()
  local env = freshScenario({ noVirtualUser = true })
  loadInto(env, __runRevised)
  step(12)
  eq(env.genv.__BuildAIRayfieldInternals.Config.get("buildai.antiAfk"), true)
  noThreadErrors()
end)


test("liquid loop: live-loop bay with occupied drop does not block the next pod", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  local K = BA.racks
  check(K ~= nil, "racks part exposed")
  local function fakePart(pod)
    return { GetAttribute = function(_, k) return k == "Pod" and pod or nil end }
  end
  K.bayOk = function() return true end
  K.rackIn = function() return nil end
  K.loopLive = function(_, bay) return bay._live == true end
  K.dropOf = function(_, bay) return bay._drop end
  local bays = {
    { bay = "A1", live = true, part = fakePart(1), _live = true, _drop = { key = "drop1", id = "P1" } },
    { bay = "A2", live = true, part = fakePart(2), _live = false, _drop = { key = "drop2", id = "P1" } },
  }
  K.bays = function() return bays end
  -- original behaviour first: a bolted liquid rack in a dead-loop bay names its pod
  eq(K.loopPod({ racks = { { liquid = true, bolted = true, bay = "A2" } }, used = {} }), 2, "bolted rack path unchanged")
  -- a liquid rack cannot bolt until a loop is live: it waits on the floor. Bay A1 has a
  -- live loop but its drop is occupied by a non-RackCord plug, so it cannot take the rack;
  -- the next pod without a loop is the one that must be ordered.
  local W = { racks = { { liquid = true, bolted = false, enclosed = false, state = "Loose" } },
    used = { ["drop1/P1"] = { cable = { id = "PatchPower" } } } }
  eq(K.loopPod(W), 2, "occupied drop on the live-loop bay is skipped, next pod wins")
  -- drop free: the waiting rack can bolt into A1, so no loop order is needed at all
  W.used["drop1/P1"] = nil
  eq(K.loopPod(W), nil, "usable live-loop bay: no loop to order")
  noThreadErrors()
end)

test("electrician: Requires chain resolves, missing Chiller1 is explained, done chiller stays quiet", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  local X = BA.extra
  check(X ~= nil and X.nextJob ~= nil, "extra part exposed")
  local cash = 10000000
  BA.cash = function() return cash end
  BA.tier = function() return "BigWarehouse" end
  BA.topPremises = function() return "BigWarehouse" end
  BA.W = BA.W or {}
  BA.racks.loopPod = function() return 2 end
  BA.rigs.limits = { heat = 1 }
  BA.rigs.heatBlocked = nil
  local function setup(contractor, upgrades)
    BA.bal = function() return contractor end
    BA.data = function() return { Premises = { Tier = "BigWarehouse", Upgrades = upgrades or {} } } end
  end
  -- Chiller1 exists in Services but for the wrong premises, so X.jobs filters it out.
  -- Heat is blocked: the farm must say so via jobBlocked, and still order the loop chain
  -- (Loop2 Requires Pod2 -> the ready prerequisite Pod2 is returned, never skipped).
  setup({ Order = { "Chiller1", "Pod2", "Loop2" }, Jobs = {
    Chiller1 = { Name = "Roof chiller 1", Premises = "SmallWarehouse", Price = 5000000, Requires = {} },
    Pod2 = { Name = "Pod 2 wiring", Premises = "BigWarehouse", Price = 100, Requires = {} },
    Loop2 = { Name = "Pod 2 liquid loop", Premises = "BigWarehouse", Price = 200, Requires = { "Pod2" } },
  }})
  local job = X.nextJob({ jobShare = 0.5 })
  check(job ~= nil and job.id == "Pod2", "Requires chain resolves to the ready prerequisite")
  check(X.jobBlocked ~= nil and string.find(X.jobBlocked, "Chiller1", 1, true) ~= nil,
    "missing Chiller1 service is explained in jobBlocked, not silent")
  eq(X.savingFor, nil, "nothing is being saved for while a prerequisite returns")
  -- Chiller1 done: the gate goes quiet (regression: X.jobs must return its done set).
  setup({ Order = { "Chiller1", "Pod2", "Loop2" }, Jobs = {
    Chiller1 = { Name = "Roof chiller 1", Premises = "BigWarehouse", Price = 5000000, Requires = {} },
    Pod2 = { Name = "Pod 2 wiring", Premises = "BigWarehouse", Price = 100, Requires = {} },
    Loop2 = { Name = "Pod 2 liquid loop", Premises = "BigWarehouse", Price = 200, Requires = { "Pod2" } },
  }}, { Chiller1 = true })
  job = X.nextJob({ jobShare = 0.5 })
  check(job ~= nil and job.id == "Pod2", "chain still resolves after the chiller")
  eq(X.jobBlocked, nil, "done Chiller1 sets no blocked reason")
  -- prerequisite unaffordable: savingFor names it (shown in Growing since LOOP1).
  cash = 50
  setup({ Order = { "Chiller1", "Pod2", "Loop2" }, Jobs = {
    Chiller1 = { Name = "Roof chiller 1", Premises = "SmallWarehouse", Price = 5000000, Requires = {} },
    Pod2 = { Name = "Pod 2 wiring", Premises = "BigWarehouse", Price = 100, Requires = {} },
    Loop2 = { Name = "Pod 2 liquid loop", Premises = "BigWarehouse", Price = 200, Requires = { "Pod2" } },
  }})
  eq(X.nextJob({ jobShare = 0.5 }), nil, "unaffordable prerequisite: nothing ordered")
  check(X.savingFor ~= nil and X.savingFor.id == "Pod2", "savingFor names the prerequisite")
  noThreadErrors()
end)

test("desert liquid rack requests its own pod loop through Requires", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  local D, K, X = BA.desert, BA.racks, BA.extra
  local street = { lot = nil, racks = {} }
  BA.W = street
  BA.scan({ FindFirstChild = function() return nil end })
  eq(BA.W, street, "inspecting a desert lot must preserve the street scan")
  local lot = {}
  local desertRack = { liquid = true, bolted = false, state = "Loose" }
  D.lot = function() return lot end
  D.bays = function() return { { bay = "C1", pod = 3, live = true, circuit = 9 } } end
  BA.scan = function(actual)
    eq(actual, lot)
    return { lot = lot, racks = { desertRack }, used = {} }
  end
  K.bayOk = function() return true end
  K.rackIn = function() return nil end
  K.dropOf = function() return { key = "tap", id = "Power" } end
  K.loopLive = function() return false end
  BA.tier = function() return "BigWarehouse" end
  BA.rigs = { limits = {} }
  BA.cash = function() return 1000000000 end
  X.jobs = function() return {
    { id = "DesertLoop3", ready = false, price = 750000000, job = { Name = "Pod 3 liquid loop", Premises = "DesertHall", Requires = { "DesertPod3" } } },
    { id = "DesertPod3", ready = true, price = 100000000, job = { Name = "Pod 3 wiring", Premises = "DesertHall", Requires = {} } },
  }, {} end
  local job = X.nextJob({ jobShare = 0.5, jobsAlways = false })
  eq(job and job.id, "DesertPod3", "the desert pod's prerequisite must be ordered")
  desertRack.bolted, desertRack.bay = true, "C1"
  eq(D.loopPod(), 3, "a bolted liquid rack still identifies its own desert pod")
end)

test("desert technician rack keeps its assigned bay despite another live pod", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.lot = function() return {} end
  D.bays = function() return {
    { bay = "A1", pod = 1, live = true },
    { bay = "C1", pod = 3, live = true },
  } end
  BA.scan = function() return { racks = { { liquid = true, bolted = false, state = "Loose", bay = "C1" } }, used = {} } end
  K.bayOk = function() return true end
  K.rackIn = function() return nil end
  K.dropOf = function(_, bay) return { key = bay.bay, id = "Power" } end
  K.loopLive = function(_, bay) return bay.bay == "A1" end
  eq(D.loopPod(), 3, "a live loop in A1 cannot serve a rack assigned to C1")
end)

test("desert live loop with a free drop does not request a loop", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  local D, K, X = BA.desert, BA.racks, BA.extra
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", pod = 1, live = true, circuit = 1 } } end
  BA.scan = function() return { racks = { { liquid = true, bolted = false, state = "Loose" } }, used = {} } end
  K.bayOk = function() return true end
  K.rackIn = function() return nil end
  K.dropOf = function() return { key = "tap", id = "Power" } end
  K.loopLive = function() return true end
  BA.W = { racks = {} }
  BA.rigs = { limits = {} }
  BA.tier = function() return "BigWarehouse" end
  X.jobs = function() return { { id = "DesertLoop1", ready = true, price = 1, job = { Name = "Pod 1 liquid loop", Premises = "DesertHall", Requires = {} } } }, {} end
  eq(X.nextJob({ jobsAlways = false }), nil, "a usable live loop needs no order")
end)

test("street Loop1 and desert name fallback remain available", function()
  local _, internals = loadFresh()
  local BA, X = internals.B.BuildAI, internals.B.BuildAI.extra
  BA.W = { racks = {} }
  BA.rigs = { limits = {} }
  BA.cash = function() return 1000000000 end
  BA.tier = function() return "BigWarehouse" end
  BA.racks.loopPod = function() return 1 end
  BA.desert.loopPod = function() error("street loop must not scan the desert") end
  X.jobs = function() return { { id = "Loop1", ready = true, price = 1, job = { Name = "Pod 1 liquid loop", Premises = "BigWarehouse", Requires = {} } } }, {} end
  eq(X.nextJob({ jobsAlways = false }).id, "Loop1")
  BA.racks.loopPod = function() return nil end
  BA.desert.loopPod = function() return 3 end
  X.jobs = function() return { { id = "RenamedLoop", ready = true, price = 1, job = { Name = "Pod 3 liquid loop", Premises = "DesertHall", Requires = {} } } }, {} end
  eq(X.nextJob({ jobsAlways = false }).id, "RenamedLoop", "desert fallback must use the job's name")
end)

test("empty street scan explains distance while remote jobs remain eligible", function()
  local env, internals, R = loadFresh()
  local BA, B = internals.B.BuildAI, internals.B
  local doing = findElement(R, 1, 1, "paragraph", "Now")
  BA.W = { lot = nil, racks = {}, machines = {}, hosts = {} }
  BA.status = nil
  BA.lot = function() return nil end
  env.player:SetAttribute("DataLoaded", true)
  B.humanoid = function() return { Health = 100 } end
  B.root = function() return {} end
  eq(BA.ready(), true, "remote desert and electrician jobs must not require the street lot")
  step(2.2)
  check(string.find(doing.Content or "", "street lot", 1, true) ~= nil, "the status must explain the missing street scan")
  check(string.find(doing.Content or "", "Idle", 1, true) == nil, "the status must not be silent Idle")
end)

test("DesertHall gate agrees across premises, technicians and electrician without Build balancing", function()
  local _, internals = loadFresh()
  local BA, D, X = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.extra
  BA.data = function() return { Sites = { Desert = { Build = { Phase = 7 }, Premises = { Upgrades = {} } } }, Premises = { Upgrades = {} } } end
  BA.bal = function(name)
    if name == "Contractor" then return { Order = { "DesertLoop1" }, Jobs = { DesertLoop1 = { Premises = "DesertHall", Price = 1, Requires = {} } } } end
    return nil
  end
  BA.tier = function() return "BigWarehouse" end
  eq(D.hallBuilt(), true)
  eq(BA.topPremises(), "DesertHall")
  eq(X.jobs()[1].id, "DesertLoop1")
end)

test("manual-only desert preset uses all bays and never technicians", function()
  local _, internals = loadFresh()
  local BA, C = internals.B.BuildAI, internals.Config
  eq(C.get("buildai.manualInstall"), false)
  eq(C.get("buildai.manualShare"), 100)
  BA.preset(true)
  eq(C.get("buildai.manualInstall"), true)
  eq(C.get("buildai.technicians"), false)
  C.set("buildai.manualInstall", true)
  BA.preset(false)
  eq(C.get("buildai.manualInstall"), false, "Stop disables the opt-in switch")
end)

test("manual bay partition stays stable and technician orders are disabled", function()
  local _, internals = loadFresh()
  local BA, D = internals.B.BuildAI, internals.B.BuildAI.desert
  local bays = { { bay = "C2", live = true }, { bay = "A1", live = true }, { bay = "B1", live = true }, { bay = "A2", live = true } }
  eq(D.manualOwn("A1", bays, 50), false, "share spreads evenly, not a prefix block")
  eq(D.manualOwn("A2", bays, 50), true)
  eq(D.manualOwn("B1", bays, 50), false)
  eq(D.manualOwn("C2", bays, 50), true)
  eq(D.manualOwn("A1", bays, 0), false)
  eq(D.manualOwn("A1", bays, 100), true)
  D.O = { technicians = true, manualInstall = true, manualShare = 50, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return bays end
  D.bestKind = function() return "Liquid" end
  D.kindForBay = function() return "Liquid" end
  D.kindPrice = function() return 1 end
  BA.cash = function() return 100 end
  BA.scan = function() return { racks = { { bay = "B1", bolted = false } }, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  D.manual_["C2"] = os.clock()
  local part
  for _, p in ipairs(BA.parts) do if p.id == "desert" then part = p end end
  local job = part.want()
  check(job == nil or not string.find(job.name, "Order a", 1, true), "saved technician setting cannot create an order")
end)

test("LOOP4 manual candidate excludes taken, ordered and assigned bays", function()
  local _, internals = loadFresh()
  local D = internals.B.BuildAI.desert
  local bays = { { bay = "A1", live = true, taken = true }, { bay = "A2", live = true }, { bay = "A3", live = true } }
  D.ordered_.A3 = os.clock()
  local W = { racks = { { bay = "A2", bolted = false } } }
  eq(D.manualCandidate(W, bays, 100), nil)
  D.ordered_.A3 = nil
  eq(D.manualCandidate(W, bays, 100).bay, "A3")
end)

test("LOOP4 manual purchase respects cash reserve and only missing stock", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  BA.price = function(id) return id == "Rack" and 40 or 20 end
  BA.cash = function() return 100 end
  local recipe = { needs = { Rack = 1, Case = 2 } }
  local W = { racks = {}, machines = {}, loose = { { id = "Case", state = "Loose" } }, boxes = {}, packs = {}, leadBoxes = {} }
  local missing, price = D.manualMissing(W, recipe, { bay = "A1" })
  eq(missing.Rack, 1) eq(missing.Case, 1) eq(price, 60)
  eq(D.manualAffordable(price, { desertKeep = 50 }), false)
  eq(D.manualAffordable(price, { desertKeep = 40 }), true)
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 50 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "Datacenter" end
  D.manualRecipe = function() return recipe end
  BA.scan = function() return W end
  K.rackIn = function() return nil end
  local buys = 0
  BA.buy = function() buys += 1 return true end
  BA.cash = function() return 10 end
  eq(D.manualJob(), nil, "insufficient spendable cash for even one item yields no job")
  eq(buys, 0, "insufficient cash never reaches ShopIntent")
  check(string.find(D.manualReason or "", "Keep back", 1, true) ~= nil)
end)

test("LOOP4 liquid manual buys before loop, assembles after loop live", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "C1", pod = 3, live = true } } end
  D.manualRecipe = function() return { kind = "Liquid", liquid = true, needs = { Rack = 1 } } end
  D.bestManualKind = function() return "Liquid" end
  local W = { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} }
  BA.scan = function() return W end
  K.rackIn = function() return nil end
  K.loopLive = function() return false end
  BA.cash = function() return 100 end
  BA.price = function() return 1 end
  BA.buyable = function() return true end
  local bought, stepped = 0, false
  BA.buy = function() bought += 1 return true end
  D.manualStep = function(_, bay) stepped = true D.manualWork_[bay.bay] = nil return true end
  local job = D.manualJob()
  check(job ~= nil, "buying proceeds before the loop is live")
  job.run()
  eq(bought, 1, "rack is bought up front")
  eq(stepped, false, "assembly waits for the loop")
  W.loose = { { id = "Rack", uid = "r1", state = "Loose" } }
  K.loopLive = function() return true end
  D.wait.manual = 0
  local job2 = D.manualJob()
  check(job2 ~= nil)
  job2.run()
  eq(stepped, true, "live loop unblocks manual assembly")
end)

test("LOOP4 empty manual liquid bay signals its pod loop (no circular wait)", function()
  local _, internals = loadFresh()
  local BA, D, K, X = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks, internals.B.BuildAI.extra
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "C1", pod = 3, live = true } } end
  D.bestManualKind = function() return "Liquid" end
  D.manualRecipe = function() return { kind = "Liquid", liquid = true, needs = { Rack = 1 } } end
  BA.scan = function() return { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  K.rackIn = function() return nil end
  K.bayOk = function() return true end
  K.dropOf = function() return { key = "tap", id = "Power" } end
  K.loopLive = function() return false end
  BA.cash = function() return 1000000000 end
  BA.price = function() return 1 end
  BA.W = { racks = {} }
  BA.rigs = { limits = {} }
  BA.tier = function() return "BigWarehouse" end
  X.jobs = function() return {
    { id = "DesertLoop3", ready = false, price = 750000000, job = { Name = "Pod 3 liquid loop", Premises = "DesertHall", Requires = { "DesertPod3" } } },
    { id = "DesertPod3", ready = true, price = 100000000, job = { Name = "Pod 3 wiring", Premises = "DesertHall", Requires = {} } },
  }, {} end
  eq(D.loopPod(), 3, "empty manual liquid bay must signal its pod to the electrician")
  check(D.manualJob() ~= nil, "manual buying proceeds while the loop is ordered")
  local job = X.nextJob({ jobShare = 0.5, jobsAlways = false })
  eq(job and job.id, "DesertPod3", "electrician receives the pod prerequisite order")
  D.O.manualInstall = false
  eq(D.loopPod(), nil, "toggle off: no manual signal")
  D.O.manualInstall = true
  D.bestManualKind = function() return "Datacenter" end
  D.manualRecipe = function() return { kind = "Datacenter", liquid = false, needs = { Rack = 1 } } end
  eq(D.loopPod(), nil, "non-liquid manual kind needs no loop order")
end)

test("LOOP4 manual resume retakes a bolted rack bay after reload", function()
  local _, internals = loadFresh()
  local BA, D = internals.B.BuildAI, internals.B.BuildAI.desert
  local bays = { { bay = "A1", live = true }, { bay = "A2", live = true, taken = true } }
  local W = { racks = { { id = "RackR4L", uid = "r1", bolted = true, bay = "A2" } },
    machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, cables = {}, used = {} }
  D.manualRecipe = function(kind) return { kind = kind, rack = "RackR4L", needs = { RackR4L = 1 } } end
  D.bestManualKind = function() return "GenA" end
  local bay, kind = D.manualResume(W, bays, 100)
  check(bay and bay.bay == "A2", "bolted rack bay is resumed")
  eq(kind, "GenA")
  eq(D.manualResume(W, bays, 0), nil, "no manual share, no resume")
  W.racks[1].id = "OtherRack"
  eq(D.manualResume(W, bays, 100), nil, "a foreign rack is not resumed")
  eq(BA.racks.rackIn(W, "A2").id, "OtherRack")
end)

test("BA.holding sees the held item on the desert lot", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  local STREET, DESERT = {}, {}
  BA.scan = function(lot)
    if lot == DESERT then return { held = { { uid = "cord1" } } } end
    return { held = {} }
  end
  BA.desertLot = function() return DESERT end
  BA.data = function() return { At = "Desert" } end
  local held = BA.holding()
  check(held and held.uid == "cord1", "desert scan reports the held cord end")
  BA.data = function() return { At = "Street" } end
  eq(BA.holding(), nil, "away from the desert the street scan still rules")
end)

test("LOOP4 manual recipe buys ready-built node whole when on sale", function()
  local _, internals = loadFresh()
  local BA, D = internals.B.BuildAI, internals.B.BuildAI.desert
  BA.bal = function(name)
    if name == "Staff" then return { KindOrder = { "GenA" }, Kinds = { GenA = { TF = 102400, Fiber = true, Parts = { RackR4L = 1, NodeGenABuilt = 4, CoolantHose = 1, RackCord = 1, PatchPower = 4, FiberLead = 4 } } } } end
    if name == "Shop" then return { Prebuilt = { Items = { NodeGenABuilt = { Class = "GenANode", Price = 40300000 } } } } end
    return nil
  end
  BA.classes = function() return { GenANode = { case = "NodeGenA", parts = { { Part = "RAMX", Socket = "S1" } } } } end
  BA.buyable = function(id) return id == "NodeGenABuilt" end
  local recipe = D.manualRecipe("GenA")
  check(recipe ~= nil)
  eq(recipe.nodeItem, "NodeGenABuilt", "ready-built node is bought whole")
  eq(recipe.nodeCase, "NodeGenA", "the delivered model uses its chassis ID")
  eq(recipe.needs.NodeGenABuilt, 4)
  eq(recipe.needs.NodeGenA, nil, "case is not bought separately")
  eq(recipe.nodeParts[1], nil, "no socket parts to assemble")
  eq(recipe.rack, "RackR4L")
  eq(recipe.fiber, true)
  BA.buyable = function() return false end
  local locked = D.manualRecipe("GenA")
  eq(locked.nodeItem, "NodeGenABuilt", "recipe still buys the ready-built whole")
  eq(locked.nodeCase, "NodeGenA")
  eq(locked.needs.NodeGenABuilt, 4)
  eq(locked.needs.NodeGenA, nil, "never buys case and socket parts separately")
  BA.data = function() return { Sites = { Desert = { FiberRows = "A" } } } end
  local W = { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} }
  eq(D.bestManualKind(W, { bay = "A1", row = "A" }), nil, "locked ready-built excludes the kind instead of assembling parts")
end)

test("LOOP4 manual buys every missing item in one run", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "GenA" end
  D.manualRecipe = function() return { kind = "GenA", liquid = false, rack = "RackR4L", nodeItem = "NodeGenABuilt", nodeCase = "NodeGenA", nodeCount = 4, needs = { RackR4L = 1, NodeGenABuilt = 4 } } end
  BA.scan = function() return { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  K.rackIn = function() return nil end
  BA.cash = function() return 1000000000 end
  BA.price = function() return 1 end
  BA.buyable = function() return true end
  local buys = {}
  BA.buy = function(id, count) buys[id] = count return true end
  local job = D.manualJob()
  check(job ~= nil)
  job.run()
  eq(buys.RackR4L, 1, "rack bought in the same run")
  eq(buys.NodeGenABuilt, 4, "all missing nodes bought in the same run, not one delivery at a time")
  check(D.manualPending_.A1.RackR4L ~= nil and D.manualPending_.A1.NodeGenABuilt ~= nil, "every bought id is pending together")
end)

test("LOOP4 manual assembles in a loop within one run", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "Datacenter" end
  D.manualRecipe = function() return { kind = "Datacenter", liquid = false, rack = "Rack", needs = {} } end
  BA.scan = function() return { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  K.rackIn = function() return nil end
  BA.cash = function() return 100 end
  BA.price = function() return 1 end
  local calls = 0
  D.manualStep = function(_, bay)
    calls += 1
    if calls == 3 then D.manualWork_[bay.bay] = nil end
    return true
  end
  local job = D.manualJob()
  check(job ~= nil)
  job.run()
  eq(calls, 3, "steps loop inside one run until the bay completes")
end)

test("LOOP4 fiber kinds only go to lit rows (technicians and manual)", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  BA.data = function() return { At = "Street", HandBuilt = { LiquidNode = true, GenANode = true }, Sites = { Desert = { FiberRows = "A" } } } end
  BA.bal = function(name)
    if name == "Staff" then return { KindOrder = { "Liquid", "GenA" }, Kinds = { Liquid = { TF = 51200, Parts = {} }, GenA = { TF = 102400, Fiber = true, Parts = {} } } } end
    return nil
  end
  eq(D.fiberRow({ bay = "C12" }), "C")
  eq(D.fiberLit(nil, { bay = "A1", row = "A" }), true)
  eq(D.fiberLit(nil, { bay = "B1", row = "B" }), false)
  eq(D.kindForBay(nil, { bay = "A1", row = "A" }), "GenA", "lit row takes the fiber kind")
  eq(D.kindForBay(nil, { bay = "B1", row = "B" }), "Liquid", "dark row falls back to the non-fiber kind")
  D.O = { technicians = true, manualInstall = false, manualShare = 50, desertKeep = 0 }
  D.kindPrice = function() return 1 end
  BA.cash = function() return 100 end
  BA.scan = function() return { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  K.rackIn = function() return nil end
  local part
  for _, p in ipairs(BA.parts) do if p.id == "desert" then part = p end end
  D.bays = function() return { { bay = "A1", pod = 1, live = true, row = "A" }, { bay = "B1", pod = 2, live = true, row = "B" } } end
  local job = part.want()
  eq(job, nil, "technician orders disabled even on a lit row")
  D.bays = function() return { { bay = "B1", pod = 2, live = true, row = "B" } } end
  D.wait.order = nil
  job = part.want()
  eq(job, nil, "technician orders disabled on dark rows too")
  D.manualRecipe = function(kind) return { kind = kind, liquid = kind == "Liquid", fiber = kind == "GenA", needs = { Rack = 1 } } end
  BA.buyable = function() return true end
  BA.price = function() return 1 end
  local W = { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} }
  eq(D.bestManualKind(W, { bay = "A1", row = "A" }), "GenA")
  eq(D.bestManualKind(W, { bay = "B1", row = "B" }), "Liquid", "manual skips GenA on a dark row")
end)

test("LOOP4 manual delivery pending polls short, then fails late", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "Datacenter" end
  D.manualRecipe = function() return { kind = "Datacenter", liquid = false, rack = "Rack", needs = { Rack = 2 } } end
  BA.scan = function() return { racks = {}, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  K.rackIn = function() return nil end
  BA.cash = function() return 100 end
  BA.price = function() return 1 end
  BA.buyable = function() return true end
  local bought
  BA.buy = function(id, count) bought = { id = id, count = count } return true end
  local job = D.manualJob()
  check(job ~= nil)
  job.run()
  eq(bought and bought.count, 2, "buys the full missing count at once")
  D.wait.manual = 0
  local job2 = D.manualJob()
  check(job2 ~= nil)
  job2.run()
  check(D.wait.manual < os.clock() + 45, "fresh pending delivery polls short")
  check(string.find(D.manualReason or "", "waiting for deliveries", 1, true) ~= nil, "fresh pending delivery polls short")
  D.manualPending_.A1.Rack.at = os.clock() - 999
  D.wait.manual = 0
  local job3 = D.manualJob()
  check(job3 ~= nil)
  job3.run()
  check(string.find(D.manualReason or "", "delivered elsewhere", 1, true) ~= nil, "stale pending delivery fails with backoff")
end)

test("LOOP4 manual failure backs off and keeps its bay guarded", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "Datacenter" end
  D.manualRecipe = function() return { kind = "Datacenter", liquid = false, rack = "Rack", needs = { Rack = 1 } } end
  BA.scan = function() return { lot = {}, racks = {}, machines = {}, loose = { { id = "Rack", uid = "r1", state = "Loose" } }, boxes = {}, packs = {}, leadBoxes = {}, used = {} } end
  K.rackIn = function() return nil end
  BA.cash = function() return 100 end
  BA.price = function() return 1 end
  K.bolt = function() return false end
  D.manualStep = function() return false, "mock bolt refused" end
  local job = D.manualJob()
  check(job ~= nil)
  job.run()
  check(D.manual_.A1 ~= nil)
  check(string.find(D.manualReason or "", "mock bolt refused", 1, true) ~= nil)
  eq(D.manualJob(), nil, "failed step waits before retry")
end)

test("LOOP4 manual assembly uses bolt, cord, fit, rail, leads and power in order", function()
  local _, internals = loadFresh()
  local BA, D, K, R, G = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks,
    internals.B.BuildAI.runner, internals.B.BuildAI.rigs
  local order = {}
  local looseRack = { uid = "r1", state = "Loose", model = {} }
  local bay = { bay = "A1" }
  K.standBy = function() end
  BA.take = function() return true end
  BA.call = function(_, action)
    eq(action, "PutDown")
    order[#order + 1] = "bolt"
    return true
  end
  BA.note = function() end
  check(K.bolt({ lot = {} }, looseRack, bay, { CFrame = { Position = {} } }, true))
  local rack = { uid = "r1", id = "Rack", bolted = true, bay = "A1", pduLive = false, uplinked = false, liquid = false }
  local machine = { uid = "m1", id = "Case", state = "Loose", racked = false, running = false, model = {} }
  local part = { uid = "p1", id = "Cpu", state = "Loose" }
  local socket = { Path = "Board/Cpu", Part = nil }
  local W = { racks = { rack }, machines = { machine }, loose = { part }, used = {}, covered = {} }
  local recipe = { rack = "Rack", nodeCase = "Case", nodeCount = 1, nodeParts = { { Socket = "Board/Cpu", Part = "Cpu" } } }
  K.rackIn = function() return rack end
  K.cordRack = function() order[#order + 1] = "cord" K.corded += 1 rack.pduLive = true end
  K.uplink = function() order[#order + 1] = "uplink" K.uplinked += 1 rack.uplinked = true end
  BA.machineOf = function() return {} end
  BA.sockets = function() return { socket } end
  G.doFit = function() order[#order + 1] = "fit" socket.Part = true return true end
  K.nodeReady = function() return true end
  K.railFor = function(_, _, onlyBay) eq(onlyBay, "A1") return rack, 1 end
  K.rackNode = function() order[#order + 1] = "rail" K.racked += 1 machine.racked = true machine.bay = "A1" end
  R.wire = function(_, _, kind) order[#order + 1] = kind return true end
  BA.powerOn = function() order[#order + 1] = "power" machine.running = true return true end
  for _ = 1, 5 do check(D.manualStep(W, bay, recipe)) end
  listEq(order, { "bolt", "cord", "fit", "rail", "uplink", "Power", "Net", "power" })
end)

test("manual ready-built delivery uses chassis, not SKU, for stock and rail", function()
  local _, internals = loadFresh()
  local BA, D, K, R = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks, internals.B.BuildAI.runner
  BA.bal = function(name)
    if name == "Staff" then return { Kinds = { Liquid = { Rack = "RackR4L", Chassis = "NodeL8", Parts = { RackR4L = 1, NodeL8Built = 4 } } } } end
    if name == "Shop" then return { Prebuilt = { Items = { NodeL8Built = { Class = "LiquidNode" } } } } end
    return nil
  end
  BA.row = function(id) return id == "RackR4L" and { Kind = "Rack", Liquid = true } or {} end
  BA.price = function() return 1 end
  BA.machineOf = function() return {} end
  BA.sockets = function() return {} end
  local recipe = D.manualRecipe("Liquid")
  eq(recipe.nodeItem, "NodeL8Built")
  eq(recipe.nodeCase, "NodeL8")
  local bay = { bay = "A1", live = true, taken = true }
  local rack = { uid = "rack", id = "RackR4L", bay = "A1", bolted = true, pduLive = true, liquid = false, uplinked = true }
  local W = { racks = { rack }, machines = {}, loose = {}, boxes = {}, packs = {}, leadBoxes = {}, cables = {}, used = {}, covered = {} }
  for i = 1, 4 do
    W.machines[i] = { id = "NodeL8", uid = "node" .. i, state = "Loose", racked = false, model = {}, bay = "" }
  end
  local missing = D.manualMissing(W, recipe, bay)
  eq(missing.NodeL8Built, nil, "four delivered chassis count as four purchased nodes")
  eq(missing.NodeL8, nil, "chassis never appears as a purchase")
  K.nodeReady = function() return true end
  K.railFor = function(_, machine, name) eq(name, "A1") return rack, 1 end
  local installed
  K.rackNode = function(_, machine) installed = machine.uid K.racked += 1 end
  check(D.manualStep(W, bay, recipe), "delivered chassis reaches the rack action")
  eq(installed, "node1")
end)

test("manual pending stock remembers each partially delivered node", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "Liquid" end
  D.manualRecipe = function() return { kind = "Liquid", nodeItem = "NodeL8Built", nodeCase = "NodeL8", needs = { NodeL8Built = 4 }, nodeCount = 4 } end
  local W = { racks = {}, machines = {}, loose = {}, packs = {}, boxes = {}, leadBoxes = {}, cables = {}, used = {} }
  BA.scan = function() return W end
  BA.machineOf = function() return {} end
  BA.sockets = function() return {} end
  K.rackIn = function() return nil end
  BA.cash = function() return 1000 end
  BA.price = function() return 1 end
  BA.buyable = function() return true end
  local bought = 0
  BA.buy = function(_, count) bought += count return true, nil, nil, count end
  D.manualStep = function(_, bay) D.manualWork_[bay.bay] = nil return true end
  D.manualJob().run()
  eq(bought, 4)
  for i = 1, 3 do
    W.machines[i] = { id = "NodeL8", uid = "node" .. i, state = "Loose", model = {} }
    D.wait.manual = 0
    D.manualJob().run()
    eq(bought, 4, "in-flight units must not be purchased twice")
    eq(D.manualPending_.A1.NodeL8Built.remaining, 4 - i)
  end
  W.machines[4] = { id = "NodeL8", uid = "node4", state = "Loose", model = {} }
  D.wait.manual = 0
  D.manualJob().run()
  eq(bought, 4)
  eq(D.manualPending_.A1.NodeL8Built, nil)
end)

test("manual priority mounts delivered hardware while another order is pending", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  D.O = { manualInstall = true, manualShare = 100, desertKeep = 0 }
  D.hallBuilt = function() return true end
  D.lot = function() return {} end
  D.bays = function() return { { bay = "A1", live = true } } end
  D.bestManualKind = function() return "GenA" end
  local recipe = { kind = "GenA", rack = "RackR4L", nodeItem = "NodeGenABuilt", nodeCase = "NodeGenA", nodeCount = 4,
    needs = { RackR4L = 1, NodeGenABuilt = 4, CoolantHose = 1 } }
  D.manualRecipe = function() return recipe end
  local W = { racks = {}, machines = {}, loose = {}, packs = {}, boxes = {}, leadBoxes = {}, cables = {}, used = {} }
  BA.scan = function() return W end
  K.rackIn = function() return nil end
  BA.cash = function() return 1000 end
  BA.price = function() return 1 end
  BA.buyable = function() return true end
  D.manualPhysicalReady = function() return true end
  D.manualPending_.A1 = { CoolantHose = { at = os.clock(), missing = 1, remaining = 1 } }
  local mounted, bought = 0, 0
  D.manualStep = function(_, _, _, physicalOnly)
    check(physicalOnly, "physical path selected before pending check")
    mounted += 1
    D.manualPhysicalReady = function() return false end
    return true
  end
  BA.buy = function() bought += 1 return true end
  local job = D.manualJob()
  eq(job.score, 74)
  job.run()
  eq(mounted, 1)
  eq(bought, 0)
  check(D.manualPending_.A1.CoolantHose ~= nil)
end)

test("A8 and E8 manual recipes build locked chassis from actual class parts", function()
  local _, internals = loadFresh()
  local BA, D = internals.B.BuildAI, internals.B.BuildAI.desert
  BA.bal = function(name)
    if name == "Staff" then return { Kinds = {
      GenA = { Rack = "RackR4L", Chassis = "NodeGenA", Parts = { RackR4L = 1, NodeGenABuilt = 4 } },
      GenB = { Rack = "RackR4L", Chassis = "NodeGenB", Parts = { RackR4L = 1, NodeGenBBuilt = 4 } }
    } } end
    if name == "Shop" then return { Prebuilt = { Items = { NodeGenABuilt = { Class = "GenANode" }, NodeGenBBuilt = { Class = "GenBNode" } } } } end
    if name == "Machines" then return { Classes = {
      GenANode = { Case = "NodeGenA", Parts = { { Socket = "Gpu1", Part = "GpuGenA" } } },
      GenBNode = { Case = "NodeGenB", Parts = { { Socket = "Gpu1", Part = "GpuGenB" } } },
    } } end
    return nil
  end
  BA.buyable = function(id) return id ~= "NodeGenABuilt" and id ~= "NodeGenBBuilt" end
  local a, b = D.manualRecipe("GenA"), D.manualRecipe("GenB")
  eq(a.nodeItem, "NodeGenA")
  eq(a.needs.GpuGenA, 4)
  eq(b.nodeItem, "NodeGenB")
  eq(b.needs.GpuGenB, 4)
  BA.buyable = function() return true end
  b = D.manualRecipe("GenB")
  eq(b.nodeItem, "NodeGenBBuilt")
  eq(b.needs.GpuGenB, nil, "ready built does not purchase GPUs again")
end)

test("fiber A8 and E8 use direct hall fiber rather than rack Ethernet uplink", function()
  local _, internals = loadFresh()
  local BA, D, K, R = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks, internals.B.BuildAI.runner
  BA.row = function(id) return { NetPort = "Fiber" } end
  local rack = { uid = "rack", id = "RackR4L", bay = "A1", bolted = true, pduLive = true, liquid = true, uplinked = false }
  local node = { uid = "node", id = "NodeGenA", bay = "A1", racked = true, running = false, model = {} }
  local W = { racks = { rack }, machines = { node }, used = { ["rack/CoolIn"] = true } }
  K.rackIn = function() return rack end
  K.uplink = function() error("fiber node must not trigger Ethernet uplink") end
  local wired = {}
  R.wire = function(_, _, kind) wired[#wired + 1] = kind return true end
  BA.powerOn = function() node.running = true return true end
  check(D.manualStep(W, { bay = "A1" }, { fiber = true, nodeCount = 1 }))
  listEq(wired, { "Power", "Fiber" })
  check(node.running)
  eq(R.optsFor(node, "Fiber").fiberBay, "A1", "fiber uses the corresponding hall drop")
end)

test("manual missing uplink lead is ordered once, not delegated to street shop", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  local rack = { uid = "rack", bay = "A1", bolted = true, pduLive = true, liquid = false, uplinked = false }
  local node = { uid = "node", id = "NodeN4", bay = "A1", racked = true, running = false, model = {} }
  local W = { racks = { rack }, machines = { node }, used = {} }
  K.rackIn = function() return rack end
  K.uplink = function() return false, "missing cable", "NetLeadLong" end
  BA.buyable = function() return true end
  BA.price = function() return 1 end
  BA.cash = function() return 100 end
  BA.coming = function() return {} end
  BA.orderRoom = function() return 12 end
  local bought = 0
  BA.buy = function(id, n) eq(id, "NetLeadLong") bought += n return true end
  D.O = { desertKeep = 10 }
  D.manualStep(W, { bay = "A1" }, { fiber = false, nodeCount = 1 })
  D.manualStep(W, { bay = "A1" }, { fiber = false, nodeCount = 1 })
  eq(bought, 1)
end)

test("server orders batch twenty ready-built nodes in one shop request", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  BA.mayBuy = function() return true end
  BA.orderRoom = function() return 12 end
  BA.maxBuyQuantity = function() return 50 end
  BA.price = function() return 1 end
  local quantities = {}
  BA.call = function(remote, action, id, qty)
    eq(remote, "ShopIntent")
    eq(action, "Buy")
    eq(id, "NodeGenABuilt")
    quantities[#quantities + 1] = qty
    return true, "order"
  end
  local ok, _, _, bought = BA.buy("NodeGenABuilt", 20)
  check(ok)
  eq(bought, 20)
  listEq(quantities, { 20 })
  quantities = {}
  BA.orderRoom = function() return 2 end
  ok, _, _, bought = BA.buy("NodeGenABuilt", 120)
  check(ok)
  eq(bought, 100, "honors both the per-order cap and pending slots")
  listEq(quantities, { 50, 50 })
  quantities = {}
  BA.orderRoom = function() return 12 end
  ok, _, _, bought = BA.buy("NodeGenABuilt", 53)
  check(ok)
  eq(bought, 53)
  listEq(quantities, { 50, 3 })
end)

test("manual bulk plans twenty ready-built nodes for five eligible bays without double counting stock", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  BA.price = function() return 1 end
  BA.cable = function() return nil end
  K.rackIn = function() return nil end
  D.fiberLit = function(_, bay) return bay.bay ~= "A6" end
  local bays = {}
  for i = 1, 7 do bays[i] = { bay = "A" .. i, live = true } end
  local recipe = { kind = "GenA", fiber = true, rack = "RackR4L", readyItem = "NodeGenABuilt", nodeItem = "NodeGenABuilt",
    nodeCase = "NodeGenA", nodeParts = {}, nodeCount = 4, needs = { RackR4L = 1, NodeGenABuilt = 4 } }
  local W = { racks = {}, machines = {}, loose = {}, packs = {}, boxes = {}, leadBoxes = {}, cables = {} }
  local missing, _, n = D.manualBulkNeed(W, bays[1], recipe, bays, { manualShare = 100 })
  eq(n, 5)
  eq(missing.NodeGenABuilt, 20)
  eq(missing.RackR4L, 5)
  W.machines = { { uid = "loose", id = "NodeGenA", state = "Loose" }, { uid = "installed", id = "NodeGenA", state = "Racked", racked = true, bay = "A2" } }
  W.racks = { { uid = "enclosed", id = "RackR4L", state = "Loose", enclosed = true } }
  missing, _, n = D.manualBulkNeed(W, bays[1], recipe, bays, { manualShare = 100 })
  eq(n, 5)
  eq(missing.NodeGenABuilt, 18)
  eq(missing.RackR4L, 4)
end)

test("bulk fiber in boxes is accounted for before any node is wired", function()
  local _, internals = loadFresh()
  local BA = internals.B.BuildAI
  local lot = {}
  local W = { lot = lot, cables = {}, devices = {}, leadBoxes = {}, boxes = {}, packs = {} }
  BA.activeLot = function() return lot end
  BA.scan = function() return W end
  BA.shop = function() return {} end
  BA.cable = function(id) return id == "FiberLead" end
  BA.coming = function() return {} end
  local ok, log = BA.mayBuy("FiberLead", 20)
  check(ok)
  for i = 1, 20 do log.times[i] = log.at - 100 end
  W.leadBoxes = { { contains = "FiberLead", count = 20 } }
  eq(BA.purchaseStock(W, "FiberLead"), 20)
  check(BA.mayBuy("FiberLead", 1), "unused bulk stock must not trip the old installation-ratio guard")
  W.leadBoxes = { { contains = "FiberLead", count = 19 } }
  W.cables = { { id = "FiberLead", ends = { { state = "Plugged" }, { state = "Loose" } } } }
  eq(BA.purchaseStock(W, "FiberLead"), 20, "partially connected fiber is still inventory")
  W.leadBoxes, W.cables = {}, {}
  local allowed = BA.mayBuy("FiberLead", 1)
  eq(allowed, false, "unaccounted shipments still trigger the purchase safeguard")
  W.leadBoxes = { { contains = "FiberLead", count = 20 } }
  check(BA.mayBuy("FiberLead", 1), "visible late delivery releases the local hold")
end)

test("manual deliveries open container before enclosed pallets and refresh between requests", function()
  local _, internals = loadFresh()
  local BA, D = internals.B.BuildAI, internals.B.BuildAI.desert
  local truck = { uid = "truck", role = "Container" }
  local pallet = { uid = "pallet", role = "Pallet", enclosed = truck }
  local crate = { uid = "crate", role = "Crate", contains = "NodeGenA", enclosed = pallet }
  local W = { boxes = { crate, pallet, truck }, covered = {} }
  local recipe = { needs = { NodeGenA = 4 } }
  local opened = {}
  BA.openBox = function(box) opened[#opened + 1] = box.uid return true end
  check(D.manualOpenDelivery(W, { bay = "I3" }, recipe))
  listEq(opened, { "truck" })
  check(not D.manualOpenDelivery(W, { bay = "I3" }, recipe), "stale scan must not reopen truck or enclosed boxes")
  W.boxes, pallet.enclosed = { crate, pallet }, nil
  check(D.manualOpenDelivery(W, { bay = "I3" }, recipe))
  listEq(opened, { "truck", "pallet" })
  W.boxes, crate.enclosed = { crate }, nil
  check(D.manualOpenDelivery(W, { bay = "I3" }, recipe))
  listEq(opened, { "truck", "pallet", "crate" })
end)

test("invalid empty bay releases work and does not block next bay", function()
  local _, internals = loadFresh()
  local BA, D, K = internals.B.BuildAI, internals.B.BuildAI.desert, internals.B.BuildAI.racks
  local bays = { { bay = "I3", live = true }, { bay = "I4", live = true } }
  local W = { racks = {} }
  K.rackIn = function() return nil end
  D.manual_.I3, D.manualWork_.I3, D.manualPending_.I3 = 1, { kind = "GenA" }, {}
  eq(D.manualDeferBay(bays[1], "no frame"), false)
  eq(D.manualWork_.I3, nil)
  eq(D.manualCandidate(W, bays, 100).bay, "I4")
  D.manualBayWait_.I3 = 0
  eq(D.manualCandidate(W, bays, 100).bay, "I3")
end)

runTests()
