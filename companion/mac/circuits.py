"""Allow only typed circuit settings and observed signals across the model boundary."""

import re

SIGNAL = re.compile(r"(?:item:|fluid:|virtual:)?[A-Za-z0-9_-]{1,100}(?:@[A-Za-z0-9_-]{1,24})?\Z")
KEY = re.compile(r"[A-Za-z][A-Za-z0-9_-]{0,47}\Z")
COMPARE = ("<", ">", "=", "!=", "<=", ">=", "≠", "≤", "≥")
NETWORK = ("red", "green", "both")
ARITHMETIC = ("+", "-", "*", "/", "%", "^", "<<", ">>", "AND", "OR", "XOR")


def check(ok):
    if not ok:
        raise ValueError("Invalid circuit parameters")


def integer(v):
    return type(v) is int and -(2**31) <= v < 2**31


def identifier(v):
    return type(v) is int and 0 < v < 2**53


def sig(v):
    return isinstance(v, str) and SIGNAL.fullmatch(v)


def key(v):
    return isinstance(v, str) and KEY.fullmatch(v)


def condition(c, arithmetic=False):
    check(isinstance(c, dict))
    check(sig(c.get("left")) or arithmetic and integer(c.get("left")))
    check(sig(c.get("right")) or integer(c.get("right")))
    check(c.get("op") in (ARITHMETIC if arithmetic else COMPARE))
    check(all(c.get(k, "both") in NETWORK for k in ("left_net", "right_net")))


def validate_logic(a):
    check(isinstance(a, dict))
    fields = a.keys() - {"kind"}
    kind = a.get("kind")
    if kind == "arithmetic":
        check(not fields - {"left", "right", "op", "out", "left_net", "right_net"} and sig(a.get("out")))
        condition(a, True)
    elif kind == "constant":
        check(not fields - {"signals", "enabled"} and type(a.get("enabled", True)) is bool)
        rows = a.get("signals")
        check(isinstance(rows, list) and 1 <= len(rows) <= 100)
        for v in rows:
            check(
                isinstance(v, dict)
                and set(v) == {"signal", "count"}
                and sig(v["signal"])
                and integer(v["count"])
            )
    elif kind == "decider":
        check(not fields - {"conditions", "outputs", "otherwise"})
        for k in ("conditions", "outputs", "otherwise"):
            rows = a.get(k, [])
            check(isinstance(rows, list) and (k == "otherwise" or rows) and len(rows) <= 32)
            for v in rows:
                check(isinstance(v, dict))
                if k == "conditions":
                    check(not v.keys() - {"left", "right", "op", "join", "left_net", "right_net"})
                    check(v.get("join", "or") in ("and", "or"))
                    condition(v)
                else:
                    check(not v.keys() - {"signal", "count", "copy", "net"} and sig(v.get("signal")))
                    check(type(v.get("copy", True)) is bool and v.get("net", "both") in NETWORK)
                    check("count" not in v or integer(v["count"]) and not v.get("copy"))
    elif kind == "selector":
        op = a.get("op")
        if op == "select":
            check(
                not fields - {"op", "index", "max", "compare"}
                and type(a.get("max", True)) is bool
                and a.get("compare", "=") in COMPARE
            )
            check(sig(a.get("index")) or integer(a.get("index", 0)) and a.get("index", 0) >= 0)
        elif op == "time":
            check(
                fields != {"op"}
                and not fields - {"op", "out", "day", "length"}
                and all(sig(a[k]) for k in fields - {"op"})
            )
        elif op == "quality-filter":
            check(
                not fields - {"op", "compare", "quality"}
                and key(a.get("quality"))
                and a.get("compare", "=") in COMPARE
            )
        elif op == "quality-transfer":
            check(
                sig(a.get("out"))
                and (
                    (fields == {"op", "out", "left"} and sig(a.get("left")))
                    or (fields == {"op", "out", "quality"} and key(a.get("quality")))
                )
            )
        elif op == "count":
            check(fields == {"op", "out"} and sig(a["out"]))
        elif op == "random":
            check(fields == {"op", "interval"} and integer(a["interval"]) and a["interval"] > 0)
        elif op == "quality-select":
            check(not fields - {"op", "max"} and type(a.get("max", True)) is bool)
        else:
            check(fields == {"op"} and op in ("stack-size", "rocket-capacity"))
    else:
        check(kind == "gate" and fields and not fields - {"left", "op", "right", "read"})
        if fields - {"read"}:
            condition(a)
        check(a.get("read", "off") in ("hold", "pulse", "off"))


def wires(rows, live=False):
    check(isinstance(rows, list) and (not live or len(rows) <= 64))
    for w in rows:
        check(isinstance(w, dict) and not w.keys() - {"from", "to", "source", "target", "color", "remove"})
        check(w.get("color") in ("red", "green") and type(w.get("remove", False)) is bool)
        for k in ("from", "to"):
            check(identifier(w.get(k)) or not live and key(w.get(k)))
        check(all(w.get(k, "in") in ("in", "out") for k in ("source", "target")))


def live(a):
    check(not a.keys() - {"edits", "wires"} and (a.get("edits") or a.get("wires")))
    wires(a.get("wires", []), True)
    rows = a.get("edits", [])
    check(isinstance(rows, list) and len(rows) <= 32)
    for e in rows:
        check(isinstance(e, dict) and set(e) == {"id", "logic"} and identifier(e["id"]))
        validate_logic(e["logic"])
    return {"action": "circuit", **a}


def series(v):
    return v if isinstance(v, list) else []


def read_edges(raw):
    result = []
    for w in series(raw):
        if not isinstance(w, dict):
            continue
        row = {k: w[k] for k in ("from", "to", "source", "target", "color") if k in w}
        try:
            wires([row], True)
        except ValueError:
            continue
        result.append(row)
    return result


def read_signals(rows):
    return [
        {"signal": r["signal"], "count": r["count"]}
        for r in series(rows)
        if isinstance(r, dict) and sig(r.get("signal")) and integer(r.get("count"))
    ][:100]


def read_logic(a):
    # Existing designs can use unmanaged settings outside the editing vocabulary.
    if not isinstance(a, dict) or a.get("kind") not in (
        "constant",
        "arithmetic",
        "decider",
        "selector",
        "gate",
    ):
        return {}

    def fields(r):
        out = {}
        if r.get("compare") in COMPARE:
            out["compare"] = r["compare"]
        for k in ("left", "right", "signal", "out", "index", "day", "length", "quality"):
            if integer(r.get(k)) or sig(r.get(k)):
                out[k] = r[k]
        for k in ("left_net", "right_net", "net"):
            if r.get(k) in NETWORK:
                out[k] = r[k]
        for k in ("enabled", "max", "copy", "managed", "truncated"):
            if type(r.get(k)) is bool:
                out[k] = r[k]
        for k in ("count", "interval"):
            if integer(r.get(k)):
                out[k] = r[k]
        if r.get("op") in COMPARE + ARITHMETIC + (
            "select",
            "count",
            "time",
            "random",
            "quality-select",
            "stack-size",
            "rocket-capacity",
            "quality-filter",
            "quality-transfer",
        ):
            out["op"] = r["op"]
        if r.get("join") in ("and", "or"):
            out["join"] = r["join"]
        if r.get("read") in ("hold", "pulse", "off"):
            out["read"] = r["read"]
        return out

    out = {"kind": a["kind"], **fields(a)}
    if "signals" in a:
        out["signals"] = read_signals(a["signals"])
    for k in ("conditions", "outputs", "otherwise"):
        if k in a:
            out[k] = [fields(v) for v in series(a[k])[:64] if isinstance(v, dict)]
    return {"logic": out}


def read_ports(rows):
    out = []
    for p in series(rows)[:4]:
        if (
            not isinstance(p, dict)
            or p.get("color") not in ("red", "green")
            or p.get("side") not in ("in", "out")
            or not identifier(p.get("network"))
        ):
            continue
        out.append(
            {
                "color": p["color"],
                "side": p["side"],
                "network": p["network"],
                "signals": read_signals(p.get("signals")),
                "truncated": p.get("truncated") is True,
            }
        )
    return out
