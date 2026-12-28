"""Offline network geometry and the small subset of survey facts safe for chat."""

import json
import math
import re
import subprocess
import tempfile
from pathlib import Path

BINARY = Path(__file__).resolve().parents[2] / "rust/target/debug/fai-mcp"
ALLOWED = {"roboport", "medium-electric-pole", "small-electric-pole", "big-electric-pole"}
OPTIONS = {
    "status": set(),
    "cover": {"radius"},
    "optimize": {"radius"},
    "extend": {"item"},
    "fleet": {"construction", "logistic"},
    "load": {"construction", "logistic"},
    "defend": {"radius", "item", "count"},
    "request": {"item", "count"},
}


def validate(a):
    op = a.get("op")
    if op not in OPTIONS or set(a) - OPTIONS[op] - {"op", "x", "y"} or ("x" in a) != ("y" in a):
        raise ValueError("Invalid robot network arguments")
    for k in ("x", "y"):
        if k in a and (type(a[k]) not in (int, float) or not abs(a[k]) < 1000000):
            raise ValueError("Invalid position")
    for k, low, high in (
        ("construction", 0, 2000),
        ("logistic", 0, 2000),
        ("radius", 4, 300),
        ("count", 1, 500),
    ):
        if k in a and (type(a[k]) is not int or not low <= a[k] <= high):
            raise ValueError("Invalid robot network quantity")
    if "item" in a and (
        not isinstance(a["item"], str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,100}", a["item"])
    ):
        raise ValueError("Invalid item")
    if op == "request" and not {"item", "x", "y", "count"} <= set(a):
        raise ValueError("Specify chest, item and amount")
    if op == "extend" and ("x" in a) == ("item" in a):
        raise ValueError("Specify a deposit or coordinates")
    if op == "load" and not (a.get("construction") or a.get("logistic")):
        raise ValueError("Specify robots")
    return a


def solve(terrain, binary=None):
    if not terrain:
        return []
    with tempfile.TemporaryDirectory() as work:
        result = subprocess.run(
            [binary or BINARY, "--robonet"],
            input=json.dumps(terrain, allow_nan=False, separators=(",", ":")),
            env={"HOME": work},
            cwd=work,
            capture_output=True,
            check=True,
            text=True,
            timeout=35,
        )
    data = json.loads(result.stdout)
    if "error" in data:
        raise ValueError("No robot route")
    rows = data["placements"]
    if (
        not isinstance(rows, list)
        or len(rows) > 1000
        or not all(
            isinstance(row, list)
            and len(row) == 3
            and row[0] in ALLOWED
            and all(type(n) in (float, int) and math.isfinite(n) and abs(n) < 1000000 for n in row[1:])
            for row in rows
        )
    ):
        raise ValueError("Invalid robot route")
    return rows


def metrics(raw):
    def stats(r):
        return {
            k: v
            for k, v in r.items()
            if k
            in (
                "ports",
                "networks",
                "construction",
                "logistic",
                "free_construction",
                "free_logistic",
                "charging",
                "waiting",
                "offline",
                "repair_packs",
                "x",
                "y",
                "average",
                "streak",
                "id",
                "online",
                "requester_chests",
                "target_construction",
                "target_logistic",
            )
            and type(v) in (float, int, bool)
        }

    result = stats(raw)
    if isinstance(raw.get("hot"), dict):
        result["hot"] = stats(raw["hot"])
    result["rows"] = [stats(r) for r in raw.get("rows", []) if isinstance(r, dict)][:64]
    return result


def dispatch(args, game, ctx, *, execute=False):
    if not ctx.get("teammate", {}).get("robonet"):
        raise ValueError("Upgrade the game mod")
    validate(args)
    if execute and args["op"] == "status":
        raise ValueError("Status is read only")
    report = game("robot_survey", args)
    if report.get("error"):
        return {"error": report["error"]}
    if args["op"] == "status":
        return metrics(report)
    terrain = report.get("terrain")
    for _ in range(4):
        try:
            layout = solve(terrain)
        except (ValueError, KeyError, subprocess.SubprocessError, OSError):
            break
        result = game(
            "propose" if execute else "robot_preview",
            {"action": "network", "id": report["id"], "layout": layout},
        )
        if result.get("error") != "robot_retry":
            return result
        blocked = result.get("blocked")
        if not terrain or not isinstance(blocked, list) or not blocked:
            break
        terrain["blocked"] = (terrain.get("blocked") or []) + blocked
    return {"error": "robot_route"}


def shortcut(text):
    if text in (
        "robots",
        "robots status",
        "сеть дронов",
        "статус сети дронов",
        "проверь сеть дронов",
        "почему дроны долго стоят на зарядке",
    ):
        return {"op": "status"}
    if text in (
        "robots cover",
        "покрой всю базу логистической сетью",
        "покрой базу сетью дронов",
        "построй сеть дронов",
    ):
        return {"op": "cover"}
    if text in ("robots optimize", "оптимизируй сеть дронов", "оптимизируй логистическую сеть"):
        return {"op": "optimize"}
    if text in ("robots defend", "организуй доставку боеприпасов на периметр и автоматический ремонт"):
        return {"op": "defend"}
    if text in (
        "robots fleet",
        "обеспечь автоматическое производство и пополнение дронов",
        "наладь производство дронов",
    ):
        return {"op": "fleet"}
    if text in ("протяни сеть дронов до железного месторождения", "протяни сеть до железной руды"):
        return {"op": "extend", "item": "iron-ore"}
    parts = text.split()
    if len(parts) < 3 or parts[0] != "robots":
        return None
    op = parts[1]
    if op == "extend" and len(parts) == 3:
        return {"op": "extend", "item": parts[2]}
    names = {
        "extend": ["x", "y"],
        "fleet": ["construction", "logistic", "x", "y"],
        "load": ["construction", "logistic", "x", "y"],
        "request": ["item", "count", "x", "y"],
        "defend": ["x", "y", "radius"],
        "cover": ["x", "y", "radius"],
        "optimize": ["x", "y", "radius"],
        "status": ["x", "y"],
    }
    if (
        op not in names
        or len(parts) > 2 + len(names[op])
        or (op in ("fleet", "load") and len(parts) not in (4, 6))
    ):
        return None
    try:
        return {
            "op": op,
            **{
                k: (v if k == "item" else float(v) if k in ("x", "y") else int(v))
                for k, v in zip(names[op], parts[2:])
            },
        }
    except ValueError:
        return None


def describe(data, ru):
    if "error" in data:
        return None
    if "ports" in data and "networks" in data:
        if ru:
            msg = f"Сетей {data['networks']}, дронстанций {data['ports']}, неактивных {data['offline']}. Строительных дронов {data['construction']}, свободно {data['free_construction']}. Транспортных {data['logistic']}, свободно {data['free_logistic']}. На зарядке {data['charging']}, ждут {data['waiting']}. Ремкомплектов {data['repair_packs']}."
        else:
            msg = f"{data['networks']} networks, {data['ports']} ports, {data['offline']} offline. Construction {data['construction']} ({data['free_construction']} free), logistics {data['logistic']} ({data['free_logistic']} free). Charging {data['charging']}, waiting {data['waiting']}. Repair packs {data['repair_packs']}."
        if h := data.get("hot"):
            msg += (
                f" Очередь у ({h['x']}, {h['y']}) — {h['waiting']}. Можно добавить зарядные места."
                if ru
                else f" Queue of {h['waiting']} at ({h['x']}, {h['y']}). Consider adding charging capacity."
            )
        return msg
    if data.get("approval"):
        return (
            "Проверь изменения на карте и напиши «одобряю»."
            if ru
            else "Review the highlighted changes and approve in game."
        )
    if data.get("queued"):
        return "Добавил в очередь." if ru else "Queued."
    if data.get("started"):
        msg = (
            f"Начинаю. Новых дронстанций — {data.get('ports', 0)}. Всего размещений — {data.get('placements', 0)}."
            if ru
            else f"Started. {data.get('ports', 0)} new ports, {data.get('placements', 0)} placements."
        )
        if data.get("missing"):
            msg += (
                (" Пока не хватает " if ru else " Still needed ")
                + ", ".join(f"{n} {k}" for k, n in data["missing"].items())
                + "."
            )
        return msg
    return None
