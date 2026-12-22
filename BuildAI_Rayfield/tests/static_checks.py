#!/usr/bin/env python3
"""Static architecture/security checks on the shipped BuildAI_Rayfield.lua.

These complement the simulated runtime tests (run_tests.py): they pin the
invariants that must never regress — the Rayfield loader stays pinned to one
commit, the farm's remote whitelist and rate limits are byte-identical to the
original, no new executor-privileged APIs were introduced, the never-sent
remote names appear only in comments, and the six marked farm fixes are
present. Run: python3 BuildAI_Rayfield/tests/static_checks.py
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = (ROOT / "BuildAI_Rayfield.lua").read_text()
LINES = SRC.splitlines()

failures = []


def check(cond, label):
    print(("PASS " if cond else "FAIL ") + label)
    if not cond:
        failures.append(label)


def code_only(line):
    """Line with its trailing -- comment removed (good enough for these greps:
    none of the searched tokens occur inside string literals in this file,
    except where a check says so explicitly)."""
    if line.lstrip().startswith("--"):
        return ""
    idx = line.find("--")
    return line[:idx] if idx >= 0 else line


# --- single-file delivery and modular structure preserved -------------------
check(len(SRC) < 1_000_000, f"single file stays paste-able (<1 MiB, actual {len(SRC)} bytes)")
parts = re.findall(r"^do -- (buildai\w*\.lua)", SRC, flags=re.M)
check(
    parts == [
        "buildai.lua", "buildai_check.lua", "buildai_desert.lua", "buildai_extra.lua",
        "buildai_layout.lua", "buildai_rack.lua", "buildai_rig.lua", "buildai_run.lua",
    ],
    f"eight farm parts present in original order (got {parts})",
)
for marker in ("local B = B or ...", "BA.parts[#BA.parts + 1]", "B.game({"):
    check(marker in SRC, f"farm registration preserved: {marker!r}")

# --- pinned, validated Rayfield loader --------------------------------------
check(
    "https://raw.githubusercontent.com/SiriusSoftwareLtd/Rayfield/" in SRC
    and re.search(r'RAYFIELD_COMMIT = "[0-9a-f]{40}"', SRC) is not None,
    "Rayfield loads from a pinned 40-char commit URL",
)
check(SRC.count("game:HttpGet") == 1, "exactly one HttpGet in the whole file (the Rayfield loader)")
check("https://sirius.menu" not in SRC, "no moving-branch Rayfield URL remains (a historical mention in a comment is fine)")
check("RAYFIELD_ANALYTICS = false" in SRC, "Rayfield usage analytics are opted out before load")
check("RAYFIELD_ANALYTICS == nil" in SRC, "a user's own analytics setting is respected")
check("type(lib.CreateWindow)" in SRC and "type(lib.Notify)" in SRC and "type(lib.Destroy)" in SRC,
      "loaded Rayfield shape is validated before use")

# --- remote whitelist + rate limits unchanged --------------------------------
expected_rates = [
    "PartIntent = { 24, 3 }", "PowerIntent = { 24, 3 }", "BreakerIntent = { 6, 3 }",
    "TrainingIntent = { 10, 4 }", "ShopIntent = { 7, 4 }", "PremisesIntent = { 2, 3 }",
    "ContractorIntent = { 3, 3 }", "CoffeeIntent = { 10, 4 }", "CrateIntent = { 3, 4 }",
    "RedeemCodeRF = { 3, 4 }", "BuildIntent = { 3, 1 }", "ArchitectIntent = { 3, 1 }",
    "StaffIntent = { 3, 1 }", "DealIntent = { 6, 4 }", "DoorIntent = { 6, 3 }",
]
for entry in expected_rates:
    check(entry in SRC, f"rate limit unchanged: {entry}")
check("if not limit then return false" in SRC, "invoke/fire still refuse names outside the whitelist")

never_sent = [
    "ResetProgressRF", "ShopTestBuy", "AdminAnnounce", "QATeleport", "LiveEvent",
    "AccessIntent", "SkinIntent", "OwnsGamepassViaGems", "SkipTarget", "TesterIntent",
    "DealerIntent", "SaveSlotRF", "GiftIntent", "CompanyRF",
]
for name in never_sent:
    in_code = any(name in code_only(l) for l in LINES)
    check(not in_code, f"never-sent remote {name} appears only in comments")

# --- no new executor-privileged APIs -----------------------------------------
forbidden = [
    "queue_on_teleport", "setclipboard", "gethui", "fireclickdetector", "hookfunction",
    "hookmetamethod", "setreadonly", "setfpscap", "KRNL", "syn.", "fluxus",
]
for token in forbidden:
    check(token not in SRC, f"no new privileged API introduced: {token!r} absent")

# The revision must not use MORE of the pre-existing optional executor APIs
# than the original did (they stay optional and guarded).
orig_counts = {"setthreadidentity": 3, "firesignal": 5, "getconnections": 5, "loadstring": 1, "writefile": 2, "readfile": 2}
for token, baseline in orig_counts.items():
    # count call sites for loadstring (the revision adds a type() guard mention, not a new call)
    now = SRC.count("loadstring(") if token == "loadstring" else SRC.count(token)
    if token == "loadstring":
        baseline = 1
    check(now <= baseline, f"{token}: {now} occurrences (original baseline {baseline})")

# --- revision invariants -------------------------------------------------------
markers = {
    "single-instance early registration": "prev.token ~= RUN_TOKEN",
    "visibility gating via pinned Rayfield": "Rayfield.IsVisible",
    "config size cap": "SAVE_MAX_BYTES = 256 * 1024",
    "config schema sanitizer": "sanitizeValue",
    "save-after-stop guard": "gen ~= saveGen",
    "Motion dedupe registry": "jobsByScope",
    "Motion backoff": "2 ^ math.min(errors, 3)",
    "real note frame": "local frame = { Parent = false }",
    "building flag guaranteed reset": "building = false -- guaranteed reset",
    "test hook is opt-in": "genv.BUILDAI_TEST_HOOKS == true",
}
for label, needle in markers.items():
    check(needle in SRC, f"revision present: {label}")

farm_fixes = {
    "S1 subject nil-player guard": "return (help and help.player) or B.LP",
    "S2 refusal-reason cap": "reasonsCount < 256",
    "S3 invoke circuit breaker": "netDownUntil = os.clock() + 5",
    "S4 helpOrders pruning": "table.remove(BA.helpOrders, index)",
    "S5 machineCache FIFO eviction": "machineOrder[#machineOrder + 1] = json",
    "S6 BA.tries sweep": "sweepTries()",
}
for label, needle in farm_fixes.items():
    check(needle in SRC, f"farm fix present: {label}")

check('"buildai.antiAfk"' in SRC and "CaptureController" in SRC and "ClickButton2(Vector2.new())" in SRC,
      "anti-AFK: config + pulso via VirtualUser (serviço padrão do Roblox) presentes")
check('on its rail", { tf = before, draw = select(3, value(m)) }, machine, nil, { repair = true }' in SRC,
      "cap repairs: hot-swap node finish on its rail carries the repair flag")
check("return out, done" in SRC,
      "electrician: X.jobs returns its done set (Chiller1 gate needs it)")
check("Liquid racks cannot be bolted until a pod loop is live" in SRC,
      "liquid loop: waiting (unbolted) liquid racks also trigger loopPod")
check("Chiller1 is unavailable in Services" in SRC and "has no available liquid-loop job" in SRC,
      "electrician: blocked reasons for chiller/loop are surfaced, not silent")
check("loopByName" in SRC and "liquid loop" in SRC,
      "liquid loop: fallback to the listing name when hardcoded job ids miss")
check("electrician: saving for %s %s" in SRC and "electrician job: " in SRC,
      "liquid loop: saving/refusal surfaced in the Growing status line")
check("if G.hold and not (best and best.repair) then" in SRC,
      "cap repairs: shop status does not mask a repair plan as Saving")
check("cosmeticFill = false" in SRC and 'label = "Fill empty server RAM and drives"' in SRC,
      "cosmetic fill: opt-in toggle, default off")
check("C.rackUid, C.rail = nil, nil" in SRC,
      "cosmetic fill: stale rail reservation cleared when a new target is picked")
check("buildai.antiAfk" in SRC and 'label = "Anti idle kick"' in SRC,
      "anti-AFK: toggle visível na seção Session")
check("Open another" not in SRC.split("CrateRevealController")[1].split("}")[0] if "CrateRevealController" in SRC else False,
      "crate reveal still only ever presses Done (never the Robux 'Open another')")

print(f"---- static checks: {len(failures)} failures")
sys.exit(1 if failures else 0)
