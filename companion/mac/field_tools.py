"""Chart tags and turret supply. Only typed fields cross the local bridge."""

import math
import re

GUNS = ("laser-turret", "flamethrower-turret")
FUELS = ("crude-oil", "light-oil", "heavy-oil")


def require(ok):
    if not ok:
        raise ValueError("Invalid field tool arguments")


def number(v):
    return type(v) in (float, int) and math.isfinite(v)


def site(args):
    return all(number(args.get(key)) and abs(args[key]) < 1000000 for key in ("x", "y"))


def page(args):
    n = args.get("offset", 0)
    require(type(n) is int and 0 <= n < 2**31)


def label(text):
    return (
        isinstance(text, str)
        and text.strip()
        and len(text.encode()) <= 96
        and not re.search(r"[\[\]\x00-\x1f\x7f]", text)
    )


def selection(args, ctx, read=False):
    require(ctx.get("turret_service") is True)
    allowed = {"x", "y", "radius", "id", "name"}
    if read:
        page(args)
        allowed.add("offset")
    require(not args.keys() - allowed)
    require(not (args.keys() & {"x", "y"}) or site(args))
    require("name" not in args or args["name"] in GUNS)
    if "id" in args:
        require(type(args["id"]) is int and 0 < args["id"] < 2**53)
    if "radius" in args:
        require(number(args["radius"]) and 1 <= args["radius"] <= 256)
    return args


def safe_numbers(data, keys):
    return {k: data[k] for k in keys if number(data.get(k))}


def route(data):
    result = safe_numbers(data, ("x", "y", "goal_x", "goal_y", "detours", "id"))
    result.update(walking=data.get("walking") is True, clearing=data.get("clearing") is True)
    options = data.get("options")
    if type(result.get("id")) is int and isinstance(options, list):
        result["options"] = [
            safe_numbers(row, ("choice", "x", "y", "steps"))
            for i, row in enumerate(options[:4], 1)
            if isinstance(row, dict) and site(row) and type(row.get("choice")) is int and row["choice"] == i
        ]
    return result


def reroute(args, game, exits):
    require(set(args) == {"id", "choice"} and all(type(v) is int for v in args.values()))
    require((args["id"], args["choice"]) in exits)
    data = game("route_via", args)
    if data.get("rerouted") is True:
        return {"rerouted": True, **safe_numbers(data, ("x", "y"))}
    return {"error": "Route changed. Inspect the active walk again."}


def marker(data):
    pin = safe_numbers(data, ("id", "x", "y", "removed"))
    if label(data.get("label")):
        pin.update(label=data["label"], temporary=data.get("temporary") is True)
    if data.get("error") in ("invalid_pin", "pin_unavailable", "uncharted", "no_request"):
        pin["error"] = data["error"]
    return pin


def change(args, game, ctx):
    require(ctx.get("map_pins") is True)
    op = args.get("op")
    if op == "add":
        require(
            not args.keys() - {"op", "x", "y", "label"} and site(args) and label(args.get("label", "Site"))
        )
    elif op == "remove":
        require(set(args) == {"op", "id"} and type(args["id"]) is int and 0 < args["id"] < 2**53)
    else:
        require(args == {"op": "clear"})
    return marker(game("map_pin", args))


def inspect(name, args, game, ctx):
    if name == "map_pins":
        require(ctx.get("map_pins") is True and not args.keys() - {"offset"})
        page(args)
    else:
        require(name == "turret_scan")
        selection(args, ctx, True)
    data = game(name, args)
    rows = []
    for raw in (data.get("rows") or [])[:32]:
        if not isinstance(raw, dict):
            continue
        if name == "map_pins":
            rows.append(marker(raw))
        elif raw.get("name") in GUNS:
            row = safe_numbers(raw, ("id", "x", "y", "energy", "stored", "buffer"))
            row["name"] = raw["name"]
            if raw.get("fuel") in FUELS:
                row["fuel"] = raw["fuel"]
            for k in ("powered", "ready", "connected", "disabled"):
                if type(raw.get(k)) is bool:
                    row[k] = raw[k]
            rows.append(row)
    return {**safe_numbers(data, ("total", "ready", "next_offset")), "rows": rows}


def shortcut(question, game, ctx):
    """Exact local commands also work without a configured model."""
    parts = question.strip().split(maxsplit=3)
    if not parts:
        return None
    cmd = parts[0].lower()
    ru = cmd in ("метки", "метка", "сними")
    if ctx.get("map_pins"):
        if (
            cmd in ("pin", "метка")
            and len(parts) >= 3
            and all(re.fullmatch(r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)", v) for v in parts[1:3])
        ):
            pin = change(
                {
                    "op": "add",
                    "x": float(parts[1]),
                    "y": float(parts[2]),
                    "label": parts[3] if len(parts) == 4 else ("Место" if ru else "Site"),
                },
                game,
                ctx,
            )
            if "id" not in pin:
                return (
                    "Не удалось поставить метку на открытой карте."
                    if ru
                    else "Unable to mark that location on the chart."
                )
            return f"#{pin['id']}  {pin['label']}  ({pin['x']:g}, {pin['y']:g})"
        if cmd in ("pins", "метки") and (len(parts) == 1 or len(parts) == 2 and parts[1].isdigit()):
            result = inspect("map_pins", {"offset": int(parts[1]) if len(parts) > 1 else 0}, game, ctx)
            entries = [f"#{r['id']}  {r['label']}  ({r['x']:g}, {r['y']:g})" for r in result["rows"]]
            if "next_offset" in result:
                entries.append(f"{cmd} {result['next_offset']}")
            return "\n".join(entries) or ("Моих меток здесь нет." if ru else "No engineer pins here.")
        fields = question.lower().split()
        if ru and fields[:2] == ["сними", "метку"]:
            fields = ["unpin", *fields[2:]]
        if fields == ["сними", "метки"]:
            fields = ["unpin", "all"]
        if (
            len(fields) == 2
            and fields[0] == "unpin"
            and (fields[1] == "all" or fields[1].removeprefix("#").isdigit())
        ):
            op = (
                {"op": "clear"}
                if fields[1] == "all"
                else {"op": "remove", "id": int(fields[1].removeprefix("#"))}
            )
            n = change(op, game, ctx).get("removed", 0)
            return (
                f"Снято моих меток на этой карте — {n}."
                if ru
                else f"Removed {n} engineer pins on this surface."
            )
    if (
        cmd == "turrets"
        and ctx.get("turret_service")
        and len(parts) in (2, 4)
        and parts[1] in ("check", "connect")
    ):
        args = {"x": float(parts[2]), "y": float(parts[3])} if len(parts) == 4 else {}
        if parts[1] == "check":
            r = inspect("turret_scan", args, game, ctx)
            return f"Power and fuel verified for {r['ready']} of {r['total']} turrets."
        r = game("propose", {"action": "blueprint", "op": "connect", **selection(args, ctx)})
        if r.get("started"):
            return f"Checking supply for {r['targets']} turrets."
        return "No turret job started. Check the area and connection."
    return None
