//! Small, deterministic what-if tools. These never open a game connection.
use super::registry::Parsed;
use crate::core::{Error, Json, Result};
use crate::execution::Runtime;
use crate::geometry::{
    solver::{solve, Assembler, SolveRequest},
    templates::solar::{build_solar, cells_for, solar_spec_for_kw, sustain_kw, Sun, SUBSTATION},
    upgrade_math::{power_capacity_w, STEAM_ENGINE_PER_BOILER},
};
use crate::rules::gamedata::bundled;
use serde_json::json;

pub(super) fn compare(_: &Runtime, args: &Parsed) -> Result<Json> {
    let product = args.get("product").as_str().unwrap();
    let rate = args.get("rate").as_f64().unwrap();
    let max_tier = args.get("max_tier").as_i64().unwrap();
    let budget = args.get("budget_kw").as_f64().unwrap();
    let belt = args.get("belt").as_f64().unwrap();
    let minimize = args.get("minimize").as_str().unwrap();
    if !matches!(minimize, "power" | "machines") || ![15., 30., 45.].contains(&belt) {
        return Err(Error::Command(
            "Choose power or machines and a 15, 30 or 45 item/s belt".into(),
        ));
    }
    let data = bundled();
    let mut ranked = Vec::new();
    let mut unavailable = Vec::new();
    for tier in 1..=max_tier {
        let mut req = SolveRequest::new(product, rate);
        req.assembler = Assembler::Name(format!("assembling-machine-{tier}"));
        req.inputs = ["iron-plate", "copper-plate"]
            .into_iter()
            .filter(|s| *s != product)
            .map(String::from)
            .collect();
        req.surface = Some("nauvis".into());
        req.belt = belt;
        req.use_sa_machines = false;
        match solve(&req, &data) {
            // The upstream solver may promote a fluid recipe to a higher tier.
            // Never score such a promotion as a viable lower-tier alternative.
            Ok(r)
                if r.steps.iter().any(|s| {
                    s.machine
                        .strip_prefix("assembling-machine-")
                        .and_then(|v| v.parse::<i64>().ok())
                        .is_some_and(|required| required > tier)
                }) =>
            {
                unavailable.push(tier);
            }
            Ok(r) => {
                let machines: i64 = r.total_machines.values().sum();
                let over = budget > 0. && r.power_kw > budget + 1e-8;
                let belts: Vec<_> = r
                    .belts
                    .iter()
                    .filter(|b| b.over)
                    .map(|b| json!({"item": b.item, "belts": b.belts_needed}))
                    .collect();
                ranked.push((over, machines, r.power_kw, tier, json!({
                    "tier": tier, "fits_power": !over, "machines": r.total_machines,
                    "count": machines, "kw": r.power_kw, "inputs_per_s": r.raw_inputs,
                    "fuel_per_s": r.fuel, "parallel_belts": belts, "warnings": r.warnings,
                    "steps": r.steps.iter().map(|s| json!([s.recipe, s.machine, s.machines])).collect::<Vec<_>>(),
                })));
            }
            Err(_) => unavailable.push(tier),
        }
    }
    if ranked.is_empty() {
        return Err(Error::Command(
            "No solution with the selected tiers and vanilla recipes".into(),
        ));
    }
    ranked.sort_by(|a, b| {
        a.0.cmp(&b.0).then_with(|| {
            let power = a.2.total_cmp(&b.2);
            let count = a.1.cmp(&b.1);
            if minimize == "power" {
                power.then(count)
            } else {
                count.then(power)
            }
        })
    });
    let best = (!ranked[0].0).then_some(ranked[0].3);
    Ok(json!({
        "product":product, "rate":rate, "best_tier":best, "unavailable_tiers":unavailable,
        "assumptions":"Vanilla Nauvis, iron/copper plates supplied for intermediates, stone furnaces, no modules. Check technology, belts and auxiliary loads separately.",
        "options":ranked.into_iter().map(|r| r.4).collect::<Vec<_>>()
    }))
}

pub(super) fn power(_: &Runtime, args: &Parsed) -> Result<Json> {
    let kw = args.get("kw").as_f64().unwrap();
    let reserve = args.get("reserve_pct").as_f64().unwrap();
    let target = kw * (1. + reserve / 100.);
    let data = bundled();
    let sun = Sun::on("nauvis", &data);
    let solar = solar_spec_for_kw(target, SUBSTATION, sun)?;
    let (a, b) = cells_for(solar.panels, solar.accumulators);
    let engines = (target / 900.).ceil() as i64;
    let boilers = (engines + STEAM_ENGINE_PER_BOILER - 1) / STEAM_ENGINE_PER_BOILER;
    let steam = power_capacity_w(
        &json!({"generators":{"steam-engine":{
        "n":engines, "w": engines * 900000}}, "boilers":boilers}),
        &data,
        Some("nauvis"),
    );
    let mut result = json!({
        "target_kw":target,
        "steam":{"steam-engine":engines,"boiler":boilers,"capacity_kw":steam / 1000.},
        "solar":{"solar-panel":solar.panels,"accumulator":solar.accumulators,
            "substation":a+b+1,"sustained_kw":sustain_kw(solar.panels,solar.accumulators,sun)},
        "assumptions":"Vanilla Nauvis. Solar includes a link substation. Steam requires water, fuel and connections. Counts exclude existing supply."
    });
    if args.get("layout").as_bool() == Some(true) {
        if solar.panels + solar.accumulators + a + b + 1 > 500 {
            return Err(Error::Command(
                "Split the field into smaller blocks (500 entities per proposal)".into(),
            ));
        }
        let layout = build_solar(&solar, &data)?;
        result["entities"] = json!(layout
            .entities
            .iter()
            .map(|e| e.to_spec())
            .collect::<Vec<_>>());
    }
    Ok(result)
}

pub(super) fn grid(_: &Runtime, args: &Parsed) -> Result<Json> {
    let budget = args.get("budget");
    let surface = args.get("surface").as_str();
    let data = bundled();
    let demand = budget["use_w"]
        .as_f64()
        .filter(|n| *n >= 0.0)
        .ok_or_else(|| Error::Command("Missing nonnegative use_w in power budget".into()))?;
    // Factorio encodes an empty Lua table as [] on some builds.
    if !budget["generators"].is_object()
        && !budget["generators"]
            .as_array()
            .is_some_and(|a| a.is_empty())
    {
        return Err(Error::Command("Missing generator table".into()));
    }
    let supply = power_capacity_w(budget, &data, surface);
    Ok(json!({
        "estimated_capacity_kw": supply/1000., "full_load_kw": demand/1000.,
        "headroom_kw": (supply-demand)/1000.,
        "additional_kw_for_15_percent_reserve": (1.15*demand-supply).max(0.)/1000.,
        "assumptions":"Whole surface, fuel and water supplied, generators connected. A surplus can hide isolated networks. Check samples and fuel first."
    }))
}

/// Use the same belt, inserter and power templates as the native construction planner.
pub(super) fn block(_: &Runtime, args: &Parsed) -> Result<Json> {
    use crate::geometry::templates::production::{smelting, steam, Smelting, Steam, Tiers};
    let data = bundled();
    let kind = args.get("kind").as_str().unwrap();
    let count = args.get("count").as_i64().unwrap();
    let layout = match kind {
        "steam" => steam(
            Steam {
                boilers: count,
                fuel: "coal".into(),
                tiers: Tiers::default(),
            },
            &data,
        )?,
        "iron-plate" | "copper-plate" => smelting(
            Smelting {
                product: kind.into(),
                furnaces: count,
                furnace: "stone-furnace".into(),
                fuel: "coal".into(),
                modules: vec![],
                beacons: false,
                beacon_modules: vec![],
                bus_inputs: false,
                shared_inlet: false,
                one_side: false,
                tiers: Tiers::default(),
            },
            &data,
        )?,
        _ => {
            return Err(Error::Command(
                "Choose steam, iron-plate or copper-plate".into(),
            ))
        }
    };
    let mut bill = std::collections::BTreeMap::new();
    for entity in &layout.entities {
        *bill.entry(&entity.name).or_insert(0_u32) += 1;
    }
    let mut result = json!({"kind":kind,"materials":bill,"bounds":layout.bbox(),"ports":layout.ports,
    "performance":layout.info,"warnings":layout.warnings, "assumptions": if kind=="steam" {
        "North-facing shore required at origin. Connect coal, water and grid. Prime inserters."
    }else{
        "Stone furnaces. Feed mixed ore and coal, connect power and output."
    }});
    if args.get("layout").as_bool() == Some(true) {
        result["entities"] = json!(layout
            .entities
            .iter()
            .map(|e| e.to_spec())
            .collect::<Vec<_>>());
    }
    Ok(result)
}
