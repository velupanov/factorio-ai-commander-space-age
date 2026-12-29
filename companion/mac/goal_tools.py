"""A bounded objective in the game save. Never replay actions from chat history."""

from drafts import check, integer

FIELDS = {
    "start": {"title", "steps"},
    "update": {"steps"},
    "work": set(),
    "pause": {"reason"},
    "resume": set(),
    "advance": {"evidence"},
}
ERRORS = {
    "goal_exists": "An unfinished goal exists. Update its remaining steps or ask the player to clear it.",
    "goal_busy": "This step has outstanding work. Wait for it before verification.",
    "goal_unavailable": "Check goal status, current surface and pending local review.",
    "goal_changed": "The saved goal changed. Use the latest player update.",
    "goal_fields": "Use 1-24 short steps, plain text only. Verify just one step per turn.",
    "no_request": "No current request or an order has already been submitted.",
}


def plain(v):
    return (
        isinstance(v, str)
        and v.strip()
        and len(v.encode()) <= 480
        and all(ord(c) >= 32 and c not in "[]\x7f" for c in v)
    )


def snapshot(raw):
    if not isinstance(raw, dict) or not plain(raw.get("title")):
        return None
    if not all(integer(raw.get(k), 1, 2**53 - 1) for k in ("id", "version", "step", "surface")):
        return None
    steps = raw.get("steps")
    if not isinstance(steps, list) or not raw["step"] <= len(steps) <= 24 or not all(plain(v) for v in steps):
        return None
    if raw.get("status") not in ("active", "paused", "review", "done"):
        return None
    data = {k: raw[k] for k in ("id", "version", "step", "title", "surface", "status", "steps")}
    for k in ("running", "here"):
        data[k] = raw.get(k) is True
    for k, n in (("completed", 24), ("updates", 24), ("reports", 6)):
        data[k] = [v for v in raw[k][:n] if plain(v)] if isinstance(raw.get(k), list) else []
    for key in ("reason", "current_limit"):
        if plain(raw.get(key)):
            data[key] = raw[key]
    return data


def edit(args, game, ctx, automatic):
    check(ctx.get("goals") is True)
    op = args.get("op")
    check(isinstance(op, str) and op in FIELDS and args.keys() == FIELDS[op] | {"op"})
    check(not automatic or op in ("work", "pause", "advance"))
    for k in FIELDS[op]:
        if k == "steps":
            check(isinstance(args[k], list) and 1 <= len(args[k]) <= 24 and all(plain(v) for v in args[k]))
        else:
            check(plain(args[k]))
    old = ctx.get("goal")
    check(old or op == "start")
    version = {k: old[k] for k in ("id", "version")} if old else {}
    result = game("goal_plan", {**args, **version})
    goal = snapshot(result.get("goal"))
    if not goal:
        return {"error": ERRORS.get(result.get("error"), "Check the saved plan.")}
    ctx["goal"] = goal
    return {"goal": goal}
