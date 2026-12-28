"""Translate a bounded blueprint edit vocabulary. Encoded designs stay in Factorio."""

import re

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
    if "draft" in a:
        validate_id(a["draft"])
        check("slot" not in a)
    if "slot" in a:
        check(integer(a["slot"]) and any(row["slot"] == a["slot"] for row in b["slots"]))
    fields = a.keys() - {"slot", "draft"}
    if not preview:
        check(not fields - {"offset"} and integer(a.get("offset", 0), 0, 499))
        return
    check(not fields - {"profile", "edits", "rotation", "x", "y", "relocate"})
    check(a.get("profile", "fit") in ("fit", "upgrade", "economy"))
    check(("x" in a) == ("y" in a) and all(number(a.get(k, 0)) for k in ("x", "y")))
    check(type(a.get("relocate", False)) is bool)
    check(integer(a.get("rotation", 0), 0, 12) and a.get("rotation", 0) % 4 == 0)
    edits = a.get("edits", [])
    check(isinstance(edits, list) and len(edits) <= 64)
    for e in edits:
        check(isinstance(e, dict))
        changes = e.keys() - {"direction", "recipe"}
        if "omit" in e:
            check(set(e) == {"id", "omit"} and e["omit"] is True and integer(e.get("id")))
        elif "add" in e:
            check(changes == {"add", "x", "y"} and all(number(e[k]) and abs(e[k]) <= 127 for k in ("x", "y")))
        else:
            check(not changes - {"id", "replace", "dx", "dy"} and integer(e.get("id")) and len(e) > 1)
            check(all(integer(e.get(k, 0), -32, 32) for k in ("dx", "dy")))
        check(integer(e.get("direction", 0), 0, 12) and e.get("direction", 0) % 4 == 0)
        check(all(part(e[k]) for k in ("replace", "add", "recipe") if k in e))


def read(name, args, game, b):
    validate(args, b, name == "blueprint_preview")
    raw = game(name, args)

    def numbers(r, keys):
        return {k: r[k] for k in keys if number(r.get(k))}

    if "error" in raw:
        return {
            "error": raw["error"]
            if raw["error"] in ("blueprint", "draft_edit", "draft_changed", "draft_site", "blueprint_size")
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
            "open_arms",
            "open_belts",
        ),
    )
    for key in ("need", "by_name", "locked", "saved", "added"):
        values = raw.get(key, {})
        if not isinstance(values, dict):
            values = {}
        report[key] = {k: n for k, n in values.items() if part(k) and (integer(n) or n is True)}
    report["rows"] = []
    for r in raw.get("rows", []):
        if not isinstance(r, dict) or not part(r.get("name")):
            continue
        row = numbers(r, ("id", "x", "y", "direction", "pickup", "drop", "forward"))
        row.update({k: r[k] for k in ("name", "recipe") if part(r.get(k))})
        row["choices"] = [s for s in r.get("choices", []) if part(s)][:10]
        report["rows"].append(row)
        if len(report["rows"]) == 64:
            break
    return report


def shortcut(text, game, b, review):
    aliases = {
        "адаптируй чертеж": "fit",
        "улучши чертеж": "upgrade",
        "упрости чертеж": "economy",
        "изучи чертеж": "inspect",
        "поставь измененный чертеж": "mark draft",
        "построй измененный чертеж": "build draft",
    }
    op = aliases.get(text.replace("ё", "е"))
    cmd = "blueprint " + op if op else text
    match = re.fullmatch(r"blueprint (mark|build) draft(?: (\d+))?", cmd)
    if match:
        draft = int(match[2]) if match[2] else "latest"
        validate_id(draft)
        res = game("propose", {"action": "blueprint", "op": match[1], "draft": draft})
        if op and res.get("started"):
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
