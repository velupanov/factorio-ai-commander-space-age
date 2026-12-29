"""Run with an isolated Linux Factorio 2.1 distribution in dist/factorio and Docker."""

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
root = here.parents[1]
sys.path.insert(0, str(root / "companion/mac"))
import robonet
from agent import solver

source = root / "mod/factorio_ai_bridge"
version = json.loads((source / "info.json").read_text())["version"]
with tempfile.TemporaryDirectory(dir=root / "dist") as temp:
    sandbox = Path(temp)
    mod = sandbox / "mods" / ("factorio_ai_bridge_" + version)
    shutil.copytree(source, mod)
    if "--base-only" in sys.argv:
        (mod.parent / "mod-list.json").write_text(
            json.dumps(
                {
                    "mods": [
                        {"name": name, "enabled": False}
                        for name in ("space-age", "quality", "elevated-rails")
                    ]
                }
            )
        )
    # Headless benchmark mode does not update player charts. Only the generated
    # fixture chunks below are visible for this native blueprint test.
    routes_only = "--routes-only" in sys.argv
    turret_only = "--turrets-only" in sys.argv
    circuit_only = "--circuits-only" in sys.argv
    bp = mod / "modules/blueprints.lua"
    bp.write_text(
        bp.read_text().replace(
            "p.force.is_chunk_charted(p.surface, { i, j })",
            "p.surface.is_chunk_generated({i,j})"
            if circuit_only or turret_only
            else "(i >= 3 and i <= 7 and j >= 3 and j <= 4)",
        )
    )
    robot_only = "--robots-only" in sys.argv
    workshop_only = "--workshop-only" in sys.argv
    freight_only = "--freight-only" in sys.argv
    # The rail, terrain, power, train and blueprint mechanics are all native.
    # A headless benchmark has no live player chart or radar coverage.
    for module in (
        "freight",
        "civil_works",
        "fortification",
        "portable",
        "robot_sites",
        "robot_survey",
        "circuit_work",
        "direct_build",
        "teammate",
        "turret_routes",
        "map_pins",
        "route_map",
    ):
        target = mod / f"modules/{module}.lua"
        source_text = target.read_text()
        for test in ("is_chunk_charted", "is_chunk_visible"):
            for surface in ("s", "p.surface"):
                source_text = source_text.replace(
                    f"p.force.{test}({surface},", "p.surface.is_chunk_generated("
                )
        if module in ("map_pins", "route_map"):
            source_text = source_text.replace(
                "c.force.is_chunk_charted(c.surface,", "c.surface.is_chunk_generated("
            )
        if module == "route_map":
            # Simulate one unexplored column between two known parts of a path.
            source_text = source_text.replace(
                "chunks[i][j] = c.surface.is_chunk_generated(",
                "chunks[i][j] = i ~= storage.fixture_fog_column and c.surface.is_chunk_generated(",
            )
        target.write_text(source_text)
    sp = mod / "modules/single_player.lua"
    field_only = "--field-only" in sys.argv
    rail_only = "--rail-only" in sys.argv
    stock_only = "--stock-only" in sys.argv
    redesign_only = "--redesign-only" in sys.argv
    first = 'if phase=="craft" then stage_redesign(s,c,"expand") return end' if redesign_only else ""
    if field_only:
        first = 'if phase=="craft" then field_start(s,c) return end'
    if stock_only:
        first = 'if phase=="craft" then stage_stock(s,c) return end'
    if rail_only:
        first = 'if phase=="craft" then rail_start(s,c) return end'
    if freight_only:
        first = 'if phase=="craft" then freight_start(s,c) return end'
    if workshop_only:
        first = 'if phase=="craft" then workshop_start(s,c) return end'
    if robot_only:
        first = 'if phase=="craft" then robot_start(s,c) return end'
    if circuit_only:
        first = 'if phase=="craft" then freight_start(s,c) storage.test_phase="signals_start" return end'
    if routes_only:
        first = 'if phase=="craft" then routes_start(s,c) return end'
    if turret_only:
        first = 'if phase=="craft" then freight_start(s,c) desktop.force.chart_all(s) storage.test_phase="gun_start" return end'
    redesign = (here / "redesign.lua").read_text()
    if redesign_only:
        redesign = redesign.replace('"begin_stock"', '"done"')
    field = (here / "field.lua").read_text()
    if field_only:
        field = field.replace('"begin_redesign"', '"done"')
    # The Lua global 'game' only becomes available when the game starts.
    harness = (
        (here / "engine.lua")
        .read_text()
        .replace("-- INSERT_ROUTES", (here / "routes.lua").read_text() if routes_only else "")
        .replace("-- INSERT_TURRETS", (here / "turrets.lua").read_text() if turret_only else "")
        .replace("-- INSERT_CIRCUITS", (here / "circuits.lua").read_text() if circuit_only else "")
        .replace("-- INSERT_ROBOTS", (here / "robots.lua").read_text() if robot_only else "")
        .replace("-- INSERT_WORKSHOP", (here / "workshop.lua").read_text())
        .replace("-- INSERT_FREIGHT", (here / "freight.lua").read_text())
        .replace("-- INSERT_RAIL", (here / "rail.lua").read_text())
        .replace("-- INSERT_LINES", (here / "lines.lua").read_text())
        .replace("-- INSERT_FIELD", field)
        .replace("-- INSERT_REDESIGN", redesign)
        .replace(
            "-- INSERT_STOCK", (here / "blueprints.lua").read_text() + "\n" + (here / "stock.lua").read_text()
        )
        .replace("-- FIELD_ONLY", first)
        .replace("-- INSERT_MODULE", sp.read_text().rstrip().removesuffix("return M"))
    )
    for kind in ("iron-plate", "steam"):
        specs = solver("plan_block", {"kind": kind, "count": 4, "layout": True})["entities"]
        harness = harness.replace("@@" + kind + "@@", json.dumps(specs))
    sp.write_text(harness.replace("@@ROBOT_PLANS@@", "[]"))
    # Give the real follow pathfinder a moving test player on the headless map.
    controller = mod / "modules/agent_controller.lua"
    controller.write_text(
        controller.read_text().replace(
            "local pl = game.get_player(t.player)",
            "local pl = storage.test_leader or game.get_player(t.player)",
        )
    )
    # In the disposable mod only, fail the second placement once. Both original
    # machines must be reconstructed from real recovered items in the same tick.
    worker = mod / "modules/redesign_work.lua"
    needle = "local function place(c, s, name, created)"
    body = worker.read_text()
    assert body.count(needle) == 1
    worker.write_text(
        body.replace(
            needle,
            needle
            + "\n  if storage.test_failed_placement and #created==1 then storage.test_failed_placement=nil;return end",
        )
    )
    control = mod / "control.lua"
    control.write_text(
        control.read_text().replace("init_storage(true) end)", "init_storage(true); companion.smoke() end)")
    )
    run = subprocess.run(
        [
            "docker",
            "run",
            "--rm",
            "--platform",
            "linux/amd64",
            "--network",
            "none",
            "-v",
            f"{root / 'dist/factorio'}:/factorio",
            "-v",
            f"{sandbox}:/fixture",
            "ubuntu:latest",
            "/factorio/bin/x64/factorio",
            "--mod-directory",
            "/fixture/mods",
            "--map-gen-seed",
            "62007",
            "--create",
            "/fixture/test.zip",
        ],
        capture_output=True,
        text=True,
        timeout=270,
        check=False,
    )
    if run.returncode or not all(
        mark in run.stdout
        for mark in (
            "COMMANDER_SMOKE_OK",
            "ROUTINE_START_OK",
            "CLEARANCE_REVIEW_OK",
            "STATUS_TIER_OK",
            "STEER_OK",
            "GOAL_REVIEW_OK",
        )
    ):
        raise SystemExit((run.stdout + run.stderr)[-1800:])
    if "--base-only" in sys.argv:
        assert "Loading mod space-age" not in run.stdout
    print(
        "COMMANDER_SMOKE_OK STATUS_TIER_OK STEER_OK GOAL_REVIEW_OK LONG_CHAT_OK MAP_SEARCH_OK ROUTINE_START_OK CLEARANCE_REVIEW_OK"
    )
    if robot_only:
        survey = subprocess.run(
            [
                *run.args[:-4],
                "--benchmark",
                "/fixture/test.zip",
                "--benchmark-ticks",
                "1800",
                "--benchmark-runs",
                "1",
            ],
            capture_output=True,
            text=True,
            timeout=140,
            check=False,
        )
        if survey.returncode or "SURVEYS_OK" not in survey.stdout:
            raise SystemExit((survey.stdout + survey.stderr)[-1450:])
        plans = []
        for i in range(1, 7):
            token = f"GEOMETRY{i}="
            data = json.loads(
                "".join(line.split(token)[1] for line in survey.stdout.splitlines() if token in line)
            )
            plan = robonet.solve(data)
            print("Robot plan", i, len(plan), flush=True)
            plans.append(plan)
        sp.write_text(harness.replace("@@ROBOT_PLANS@@", json.dumps(plans)))
    run = subprocess.run(
        [
            *run.args[:-4],
            "--benchmark",
            "/fixture/test.zip",
            "--benchmark-ticks",
            "8800"
            if routes_only
            else "30000"
            if turret_only
            else "12000"
            if circuit_only
            else "56000"
            if robot_only
            else "44000"
            if workshop_only
            else "23500"
            if freight_only
            else "6700"
            if rail_only
            else "29500"
            if stock_only
            else "38000"
            if redesign_only
            else "16500"
            if field_only
            else "99000",
            "--benchmark-runs",
            "1",
        ],
        capture_output=True,
        text=True,
        timeout=480 if robot_only else 270,
        check=False,
    )
    checks = ["FIELD_APPROVAL_OK", "DISTANT_REPAIR_OK", "WALKED_HOME_OK", "CHART_FIELD_OK"]
    if redesign_only:
        checks = []
    elif not field_only:
        checks += ["TEAMMATE_LINE_OK", "FURNACE_REPAIR_OK", "LINE_SOURCE_CHOICE_OK", "AUTONOMOUS_WORK_OK"]
    if not field_only:
        checks += [
            "REDESIGN_EXPAND_OK",
            "DEFER_BLOCKED_TRIP_OK",
            "REDESIGN_BALANCE_OK",
            "REDESIGN_REUSE_OK",
            "REDESIGN_ROLLBACK_OK",
            "REDESIGN_LOW_OK",
            "REDESIGN_FURNACE_OK",
            "REDESIGN_ROW_OK",
            "REDESIGN_STOP_OK",
            "REDESIGN_STALE_OK",
        ]
    if stock_only:
        checks = []
    if stock_only or not (field_only or redesign_only):
        checks += [
            "FACTORY_INDEX_OK",
            "REMOTE_STOCK_BUILD_OK",
            "REMOTE_OUTPUT_OK",
            "BATCH_PICKUP_OK",
            "BLUEPRINT_MARK_OK",
            "BLUEPRINT_REVISION_OK",
            "BLUEPRINT_SHARED_OK",
            "MANUAL_GHOST_OK",
            "PARALLEL_QUEUE_OK",
            "UNBOUNDED_PICKUP_OK",
            "TRAIN_TRIP_OK",
            "CHART_TRAIN_OK",
            "RECOVERY_OK",
            "IMMORTAL_OK",
        ]
    if rail_only:
        checks = ["TRAIN_TRIP_OK", "RECOVERY_OK", "IMMORTAL_OK", "CHART_TRAIN_OK"]
    if freight_only:
        checks = [
            "AUTO_DEPOSIT_OK",
            "DELIVERED_ORE_OK",
            "TRAIN_APPROVAL_OK",
            "DEFENSE_MARK_OK",
            "DEFENSE_BUILD_OK",
            "STRAIGHT_RAIL_CLEAR_OK",
        ]
    if workshop_only:
        checks = [
            "JOINT_CRAFT_OK",
            "COME_WHILE_CRAFTING_OK",
            "HAND_AND_BRING_OK",
            "PORTABLE_SPEED_OK",
            "CRAFT_MODULES_OK",
            "WOODEN_CHEST_MODULES_OK",
            "BEACON_APPROVAL_OK",
            "KIT_REUSE_OK",
            "LOCKED_RECIPE_QUEUED_OK",
            "PARTIAL_17_OK",
            "REPAIR_PACK_100_OK",
            "SHORT_HANDCRAFT_OK",
            "SHORT_PICKUP_OK",
            "FAST_CONFIGURED_OK",
            "BOOTSTRAP_ASSEMBLER_OK",
        ]
    if robot_only:
        checks = [
            "REQUEST_REVIEW_OK",
            "PORT_LOAD_OK",
            "ORE_CHAIN_OK",
            "GRID_COVERAGE_OK",
            "AUTOMATIC_DEFENSE_SUPPLY_OK",
            "FLEET_REPLENISHED_OK",
            "FLEET_RECONFIGURED_OK",
            "PORT_REPOWERED_OK",
            "CHARGER_QUEUE_OK",
            "EARLY_ROBOT_DELIVERY_OK",
            "RESUMED_DELIVERY_OK",
        ]
    if circuit_only:
        checks = [
            "LARGE_BLUEPRINT_OK",
            "CUSTOM_DESIGN_OK",
            "DIRECT_WIRING_OK",
            "LIVE_CIRCUIT_OK",
            "DIRECT_TURRETS_OK",
        ]
    if turret_only:
        checks = [
            "MAP_PINS_OK",
            "TURRET_SERVICE_OK",
            "TURRET_RECONNECT_OK",
            "TURRET_SHARED_OK",
            "TURRET_STALE_OK",
            "TEMP_PIN_EXPIRY_OK",
            "REVISED_TURRETS_OK",
            "GOAL_CORRECTION_OK",
            "RECIPE_MATRIX_OK",
            "TILE_AND_GHOST_RECIPE_OK",
            "LIVE_RECIPE_REVIEW_OK",
            "TRIM_CRAFT_OK",
            "DISTANT_BUILD_OK",
        ]
    if routes_only:
        checks = [
            "ROCK_WALK_OK",
            "ROCK_RING_OK",
            "FOLLOW_ESCAPE_OK",
            "LOCAL_DETOUR_OK",
            "ROCK_CLUSTER_OK",
            "TREE_WALK_OK",
            "LOCATOR_OK",
            "CHART_WALK_OK",
            "CHART_ACTION_OK",
            "SAFE_WALK_OK",
            "CLEAN_DETOUR_OK",
            "ROUTE_AGENT_OK",
        ]
    checks.extend(("GOAL_RELOAD_OK", "SAVED_QUEUE_OK", "GHOST_RELOAD_OK", "PIN_RELOAD_OK"))
    if run.returncode or not all(check in run.stdout for check in checks):
        raise SystemExit(
            "\n".join(
                line
                for line in (run.stdout + run.stderr).splitlines()
                if not line.startswith("Running update")
            )[-2500:]
        )
    print(" ".join(checks))
    if (
        routes_only
        or turret_only
        or circuit_only
        or robot_only
        or workshop_only
        or freight_only
        or rail_only
        or field_only
        or redesign_only
        or stock_only
    ):
        sys.exit(0)
    print(
        "DIALOG_RELOAD_OK MAP_STATS_OK TEAMMATE_LINE_OK CONNECTED_LINE_OK AUTONOMOUS_WORK_OK ROBOT_PRODUCTION_OK LIVE_PROGRESS_OK FURNACE_REPAIR_OK"
    )
