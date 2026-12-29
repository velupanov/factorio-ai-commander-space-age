"""Translate a bounded blueprint edit vocabulary. Encoded designs stay in Factorio."""

import json
import math
import re

import circuits

NAME = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9:_-]{0,99}\Z")


def part(name):
    return isinstance(name, str) and NAME.fullmatch(name)


def integer(value, lo=1, hi=2**31 - 1):
    return type(value) is int and lo <= value <= hi


def number(value):
    return type(value) in (float, int) and abs(value) < 1000000


def check(ok):
    if not ok:
        raise ValueError("Invalid blueprint arguments")


def validate_id(draft):
    check(draft == "latest" or integer(draft))


def validate(a, b, preview):
    check(b.get("editable"))
    circuits_ok = b.get("circuits") is True
    if "blank" in a:
        check(
            circuits_ok
            and preview
            and a["blank"] is True
            and "slot" not in a
            and "draft" not in a
            and a.get("edits")
        )
    if "draft" in a:
        validate_id(a["draft"])
        check("slot" not in a)
    if "slot" in a:
        check(integer(a["slot"]) and any(row["slot"] == a["slot"] for row in b["slots"]))
    fields = a.keys() - {"slot", "draft"}
    if not preview:
        check(integer(a.get("offset", 0), 0))
        check(
            not fields
            - ({"offset", "circuit_only", "wire_offset", "name", "id"} if circuits_ok else {"offset"})
        )
        check(integer(a.get("wire_offset", 0), 0) and type(a.get("circuit_only", False)) is bool)
        check("id" not in a or circuits.identifier(a["id"]))
        check("name" not in a or part(a["name"]))
        return
    check(not fields - {"profile", "edits", "rotation", "x", "y", "relocate", "blank", "wires"})
    if "wires" in a:
        check(circuits_ok)
        circuits.wires(a["wires"])
    check(a.get("profile", "fit") in ("fit", "upgrade", "economy"))
    check(("x" in a) == ("y" in a) and all(number(a.get(k, 0)) for k in ("x", "y")))
    check(type(a.get("relocate", False)) is bool)
    check(integer(a.get("rotation", 0), 0, 12) and a.get("rotation", 0) % 4 == 0)
    edits = a.get("edits", [])
    check(isinstance(edits, list) and (circuits_ok or len(edits) <= 64))
    for e in edits:
        check(isinstance(e, dict))
        changes = e.keys() - {"direction", "recipe", "logic"}
        if "logic" in e:
            check(circuits_ok)
            circuits.validate_logic(e["logic"])
        if "omit" in e:
            check(set(e) == {"id", "omit"} and e["omit"] is True and integer(e.get("id")))
        elif "add" in e:
            check(
                changes - {"key", "belt_end", "quality"} == {"add", "x", "y"}
                and all(number(e[k]) for k in ("x", "y"))
            )
            check("quality" not in e or circuits_ok and part(e["quality"]))
            check("key" not in e or circuits_ok and circuits.key(e["key"]))
            check("belt_end" not in e or circuits_ok and e["belt_end"] in ("input", "output"))
        else:
            check(not changes - {"id", "replace", "dx", "dy"} and integer(e.get("id")) and len(e) > 1)
            check(all(integer(e.get(k, 0), -32, 32) for k in ("dx", "dy")))
        check(integer(e.get("direction", 0), 0, 12) and e.get("direction", 0) % 4 == 0)
        check(all(part(e[k]) for k in ("replace", "add", "recipe") if k in e))


def expand(args, b):
    if "array" not in args:
        return args
    check(args.get("blank") is True and b.get("circuits"))
    cell = args.copy()
    grid = cell.pop("array")
    validate(cell, b, True)
    check(isinstance(grid, dict) and set(grid) == {"columns", "rows", "dx", "dy"})
    columns, rows, dx, dy = (grid[k] for k in ("columns", "rows", "dx", "dy"))
    check(integer(columns) and integer(rows))
    check(integer(dx, -999999, 999999) and integer(dy, -999999, 999999))
    check((columns == 1 or dx) and (rows == 1 or dy))
    # Bound expanded transport size before allocating a large repeated layout.
    edits = cell["edits"]
    edges = cell.get("wires", [])
    check(columns * rows * len(json.dumps([edits, edges], separators=(",", ":")).encode()) <= 10_000_000)
    ids = {}
    for i, e in enumerate(edits, 1):
        check("add" in e)
        if "key" in e:
            check(e["key"] not in ids)
            ids[e["key"]] = i
    check(all(w[k] in ids for w in edges for k in ("from", "to")))
    parts: list[dict] = []
    links = []
    for y in range(rows):
        for x in range(columns):
            base = len(parts)
            for e in edits:
                part_spec = {k: v for k, v in e.items() if k != "key"}
                part_spec.update(x=e["x"] + x * dx, y=e["y"] + y * dy)
                parts.append(part_spec)
            for w in edges:
                links.append({**w, "from": base + ids[w["from"]], "to": base + ids[w["to"]]})
    return {**cell, "edits": parts, "wires": links}


def physical(args, b):
    check(
        b.get("circuits")
        and not args.keys() - {"entities", "wires", "x", "y", "rotation", "relocate", "array"}
    )
    entities = args.get("entities")
    check(isinstance(entities, list) and len(entities) > 0)
    edits = []
    for e in entities:
        check(isinstance(e, dict) and "name" in e and "add" not in e)
        entry = e.copy()
        entry["add"] = entry.pop("name")
        edits.append(entry)
    spec = {k: v for k, v in args.items() if k != "entities"}
    spec["edits"] = edits
    spec = expand({**spec, "blank": True}, b)
    validate(spec, b, True)
    spec.pop("blank")
    return {"action": "blueprint", "op": "direct", **spec}


def read(name, args, game, b):
    if name in ("blueprint_parts", "circuit_scan"):
        check(b.get("circuits") and integer(args.get("offset", 0), 0))
        if name == "blueprint_parts":
            check(not args.keys() - {"query", "offset"} and ("query" not in args or part(args["query"])))
        else:
            check(
                not args.keys() - {"x", "y", "radius", "name", "id", "offset", "connected", "signal_offset"}
            )
            check(integer(args.get("signal_offset", 0), 0))
            check(("x" in args) == ("y" in args) and all(number(args.get(k, 0)) for k in ("x", "y")))
            check("id" not in args or circuits.identifier(args["id"]))
            check("name" not in args or part(args["name"]))
            check(integer(args.get("radius", 24), 1, 64) and type(args.get("connected", False)) is bool)
    else:
        if name == "blueprint_preview":
            args = expand(args, b)
        validate(args, b, name == "blueprint_preview")
    raw = game(name, args)

    def numbers(r, keys):
        return {k: r[k] for k in keys if number(r.get(k)) or integer(r.get(k), 0, 2**53 - 1)}

    if "error" in raw:
        return {
            "error": raw["error"]
            if raw["error"]
            in (
                "blueprint",
                "draft_edit",
                "draft_grid",
                "no_ghost_type",
                "platform_hub",
                "quality_unknown",
                "direct_part",
                "recipe_fixed",
                "recipe_rejected",
                "recipe_unknown",
                "recipe_machine",
                "recipe_stock",
                "draft_changed",
                "draft_site",
                "blueprint_size",
                "circuit_reach",
                "circuit_logic",
                "circuit_wire",
                "circuit_scan",
                "range",
            )
            else "blueprint"
        }
    report: dict = numbers(
        raw,
        (
            "total",
            "next_offset",
            "draft",
            "changed",
            "x",
            "y",
            "rotation",
            "tried",
            "circuit_count",
            "wire_count",
            "matched",
            "wires_added",
            "wires_removed",
            "next_wire_offset",
            "open_arms",
            "open_belts",
        ),
    )
    for key in ("need", "by_name", "locked", "saved", "added"):
        values = raw.get(key, {})
        if not isinstance(values, dict):
            values = {}
        report[key] = {k: n for k, n in values.items() if part(k) and (integer(n) or n is True)}
    if b.get("circuits"):
        report["wires"] = circuits.read_edges(raw.get("wires"))
        report["custom"] = raw.get("custom") is True
        if raw.get("site_required") is True:
            report["site_required"] = True
    report["rows"] = []
    for r in raw.get("rows", []):
        if not isinstance(r, dict) or not part(r.get("name")):
            continue
        row = numbers(r, ("id", "x", "y", "direction", "pickup", "drop", "forward"))
        row.update({k: r[k] for k in ("name", "recipe", "quality") if part(r.get(k))})
        if b.get("circuits"):
            row.update(numbers(r, ("width", "height", "reach", "count")))
            row.update(circuits.read_logic(r.get("logic")))
            if "ports" in r:
                row["ports"] = circuits.read_ports(r["ports"])
            for k in ("managed", "locked", "direct", "ghost"):
                if type(r.get(k)) is bool:
                    row[k] = r[k]
            if part(r.get("item")):
                row["item"] = r["item"]
        row["choices"] = [s for s in r.get("choices", []) if part(s)][:10]
        report["rows"].append(row)
        if len(report["rows"]) == 64:
            break
    return report


def shortcut(text, game, b, review):
    # Literal single-part commands work even when inference is offline.
    place = re.fullmatch(
        r"(?:place|поставь) ([a-z0-9_]+(?:-[a-z0-9_]+)*)(?: (-?\d+(?:\.5)?) (-?\d+(?:\.5)?)(?: (0|4|8|12))?)?",
        text,
    )
    if place and b.get("circuits"):
        rows = read("blueprint_parts", {"query": place[1]}, game, b).get("rows", [])
        entry = next((v for v in rows if v["name"] == place[1]), None)
        if not entry:
            return None
        direction = int(place[4] or 0)
        w, h = entry["width"], entry["height"]
        if direction % 8 == 4:
            w, h = h, w
        x, y = (float(place[2]), float(place[3])) if place[2] else (w % 2 / 2, h % 2 / 2)
        spec: dict = {"entities": [{"name": place[1], "x": x % 1, "y": y % 1, "direction": direction}]}
        if place[2]:
            if (x - w / 2) % 1 or (y - h / 2) % 1:
                return f"Use a {w} x {h} center aligned to the tile grid."
            spec.update(x=math.floor(x), y=math.floor(y))
        return review(game("propose", physical(spec, b)))
    aliases = {
        "адаптируй чертеж": "fit",
        "улучши чертеж": "upgrade",
        "упрости чертеж": "economy",
        "изучи чертеж": "inspect",
        "поставь измененный чертеж": "mark draft",
        "построй измененный чертеж": "build draft",
        "сохрани чертеж": "save draft",
        "построй по проекту": "direct draft",
        "построй без призраков": "direct draft",
    }
    op = aliases.get(text.replace("ё", "е"))
    cmd = "blueprint " + op if op else text
    match = re.fullmatch(r"blueprint (mark|build|save|direct) draft(?: (\d+))?", cmd)
    if match:
        if match[1] in ("save", "direct") and not b.get("circuits"):
            return None
        draft = int(match[2]) if match[2] else "latest"
        validate_id(draft)
        res = game("propose", {"action": "blueprint", "op": match[1], "draft": draft})
        if op and res.get("started"):
            if res.get("copied"):
                return "Скопировал чертёж в курсор."
            if res.get("direct"):
                return "Начал строить по проекту без призраков."
            return (
                f"Разметил построек — {res['marked']}."
                if res.get("marked")
                else "Начал сборку по изменённому чертежу."
            )
        return review(res)
    match = re.fullmatch(r"blueprint (inspect|fit|economy|upgrade)(?: (-?\d+) (-?\d+))?", cmd)
    if not match:
        return None
    args: dict = {}
    preview = match[1] != "inspect"
    if preview:
        args["profile"] = match[1]
        if match[2]:
            args.update(x=int(match[2]), y=int(match[3]))
    elif match[2]:
        return None
    data = read("blueprint_preview" if preview else "blueprint_inspect", args, game, b)
    if data.get("error"):
        return review(data)
    bill = ", ".join(f"{n} {k}" for k, n in list(data["need"].items())[:12])
    if not preview:
        return (f"В чертеже {data['total']} построек. " if op else f"{data['total']} buildings. ") + bill
    did = data["draft"]
    site = f"({data['x']}, {data['y']})"
    prefix = (
        f"Вариант {did} у {site}. Изменено построек — {data['changed']}. "
        if op
        else f"Draft {did} at {site}. {data['changed']} changed. "
    )
    return prefix + bill + f". blueprint mark draft {did} / blueprint build draft {did}"
