"""Narrow, versioned updates and recipe selectors. No arbitrary game commands."""

from drafts import check, integer, number, part, physical

MAX_ID = 2**53 - 1
QUANTITIES = {
    "id",
    "version",
    "count",
    "maximum",
    "requested",
    "built",
    "surplus",
    "remaining",
    "released",
    "previous",
}
RECIPE_ERRORS = {
    "no_ghost_type": "This entity has no ghost form. Use physical placement on suitable ground or load robots into a roboport.",
    "platform_hub": "This structure needs space platform creation.",
    "machine_unknown": "No such machine on this installation. Look up blueprint_parts.",
    "recipe_unknown": "Unknown recipe ID. Look it up by product in recipe_catalog.",
    "recipe_machine": "Incompatible machine category. Look up compatible machines in recipe_catalog.",
    "recipe_fixed": "Automatic or fixed recipe. For a furnace supply the appropriate input.",
    "recipe_locked": "Research is required to select this recipe on a live machine. A ghost can plan it.",
    "recipe_busy": "Wait until the machine is idle.",
    "recipe_stock": "Check the machine's input, output and modules before changing the recipe.",
    "recipe_fluids": "The machine still contains fluid. Avoid losing it by draining first.",
    "recipe_controlled": "A circuit sets this recipe. Check the control signal.",
    "recipe_target": "The selected machine or ghost changed or is protected. Inspect again.",
    "recipe_rejected": "The native recipe readback differs. Check machine type and fluid ports.",
    "quality_unknown": "Unknown quality for this installation.",
    "draft_grid": "Align centers to the tile grid. Use .5 for odd dimensions and integers for even ones.",
    "uncharted": "This site is outside the charted area.",
}


def numbers(row, keys):
    return {k: row[k] for k in keys if integer(row.get(k), 0, MAX_ID)}


def target(row):
    return {
        **numbers(row, sorted(QUANTITIES)),
        **{k: row[k] for k in ("active", "updated") if type(row.get(k)) is bool},
        **{k: row[k] for k in ("x", "y") if number(row.get(k))},
        **{k: row[k] for k in ("item", "action") if part(row.get(k))},
    }


def materials(values):
    return [
        {
            "name": v["name"],
            "type": v["type"],
            **{k: v[k] for k in ("amount", "min", "max", "probability") if number(v.get(k))},
        }
        for v in values
        if isinstance(v, dict) and part(v.get("name")) and v.get("type") in ("fluid", "item")
    ]


def inspect(name, args, game, ctx):
    tasks = name == "task_targets"
    check(ctx.get("task_changes" if tasks else "recipe_tools") is True)
    check(integer(args.get("offset", 0), 0))
    check(not args.keys() - ({"offset"} if tasks else {"machine", "product", "query", "offset"}))
    check(all(part(args[k]) for k in args if k != "offset"))
    data = game(name, args)
    if "error" in data:
        return {
            "error": RECIPE_ERRORS.get(data["error"], "Check the selected machine."),
            **({"fixed": data["fixed"]} if part(data.get("fixed")) else {}),
        }
    rows = []
    for row in data.get("rows", []):
        if not isinstance(row, dict):
            continue
        if tasks:
            rows.append(target(row))
        elif part(row.get("name")):
            rows.append(
                {
                    "name": row["name"],
                    "enabled": row.get("enabled") is True,
                    "hidden": row.get("hidden") is True,
                    "machines": [v for v in row.get("machines", []) if part(v)],
                    "ingredients": materials(row.get("ingredients", [])),
                    "products": materials(row.get("products", [])),
                }
            )
    return {**numbers(data, ("total", "next_offset")), "rows": rows}


def revise(args, game, ctx, targets):
    check(ctx.get("task_changes") is True and args.keys() == {"id", "item", "version", "count"})
    check(all(integer(args[k], 1, MAX_ID) for k in ("id", "version", "count")) and part(args["item"]))
    if (args["id"], args["version"], args["item"]) not in targets:
        return {"error": "Read task_targets on this turn first. Do not guess task IDs or versions."}
    data = game("revise_task", args)
    if data.get("updated") is True:
        return target(data)
    msg = {
        "task_range": "Total outside the editable range. A larger layout needs additional positions.",
        "task_changed": "Task changed or finished. Read task_targets again.",
    }.get(data.get("error"), "No current request for edits.")
    return {"error": msg, **numbers(data, ("maximum", "built"))}


def recipe(args, game, ctx):
    check(ctx.get("recipe_tools") is True and args.keys() == {"id", "x", "y", "ghost", "recipe"})
    check(integer(args["id"], 1, MAX_ID) and type(args["ghost"]) is bool and part(args["recipe"]))
    check(number(args["x"]) and number(args["y"]))
    return game("propose", {"action": "set_recipe", **args})


def ghosts(args, game, ctx):
    check(ctx.get("recipe_tools") is True and type(args.get("build", False)) is bool)
    spec = physical({k: v for k, v in args.items() if k != "build"}, ctx["blueprints"])
    preview = game(
        "blueprint_preview", {"blank": True, **{k: v for k, v in spec.items() if k not in ("op", "action")}}
    )
    if preview.get("error"):
        return preview
    if preview.get("site_required") or not integer(preview.get("draft")):
        return {"error": "draft_site"}
    return game(
        "propose",
        {"action": "blueprint", "op": "build" if args.get("build") else "mark", "draft": preview["draft"]},
    )
