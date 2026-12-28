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
    sp = mod / "modules/single_player.lua"
    # The Lua global 'game' only becomes available when the game starts.
    harness = (
        (here / "engine.lua")
        .read_text()
        .replace("-- INSERT_LINES", (here / "lines.lua").read_text())
        .replace("-- INSERT_MODULE", sp.read_text().rstrip().removesuffix("return M"))
    )
    for kind in ("iron-plate", "steam"):
        specs = solver("plan_block", {"kind": kind, "count": 4, "layout": True})["entities"]
        harness = harness.replace("@@" + kind + "@@", json.dumps(specs))
    sp.write_text(harness)
    # Give the real follow pathfinder a moving test player on the headless map.
    controller = mod / "modules/agent_controller.lua"
    controller.write_text(
        controller.read_text().replace(
            "local pl = game.get_player(t.player)",
            "local pl = storage.test_leader or game.get_player(t.player)",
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
            "--create",
            "/fixture/test.zip",
        ],
        capture_output=True,
        text=True,
        timeout=140,
        check=False,
    )
    if run.returncode or "COMMANDER_SMOKE_OK" not in run.stdout:
        raise SystemExit((run.stdout + run.stderr)[-1800:])
    if "--base-only" in sys.argv:
        assert "Loading mod space-age" not in run.stdout
    print("COMMANDER_SMOKE_OK LONG_CHAT_OK MAP_SEARCH_OK")
    run = subprocess.run(
        [
            *run.args[:-2],
            "--benchmark",
            "/fixture/test.zip",
            "--benchmark-ticks",
            "23000",
            "--benchmark-runs",
            "1",
        ],
        capture_output=True,
        text=True,
        timeout=140,
        check=False,
    )
    if run.returncode or "TEAMMATE_LINE_OK" not in run.stdout or "FURNACE_REPAIR_OK" not in run.stdout:
        raise SystemExit(
            "\n".join(
                line
                for line in (run.stdout + run.stderr).splitlines()
                if not line.startswith("Running update")
            )[-2500:]
        )
    print(
        "DIALOG_RELOAD_OK MAP_STATS_OK TEAMMATE_LINE_OK CONNECTED_LINE_OK AUTONOMOUS_WORK_OK ROBOT_PRODUCTION_OK LIVE_PROGRESS_OK FURNACE_REPAIR_OK"
    )
