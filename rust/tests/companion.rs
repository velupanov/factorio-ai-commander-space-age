use serde_json::{json, Value};
use std::io::Write;
use std::process::{Command, Stdio};

#[test]
fn companion_math_works_offline_and_enforces_bounds() {
    let dir = std::env::temp_dir().join(format!("fai-companion-{}", std::process::id()));
    let mut child = Command::new(env!("CARGO_BIN_EXE_fai-mcp"))
        .env("FAI_CONFIG", dir.join("config.toml"))
        .env("FAI_STATE_FILE", dir.join("state.json"))
        .env("FAI_RCON_HOST", "127.0.0.1")
        .env("FAI_RCON_PORT", "1")
        .env("FAI_RCON_PASSWORD", "offline")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    let cases = [
        (
            "compare_production",
            json!({"product":"electronic-circuit","rate":1}),
        ),
        (
            "compare_production",
            json!({"product":"electronic-circuit","rate":1,"budget_kw":1}),
        ),
        (
            "compare_production",
            json!({"product":"electronic-circuit","rate":1,"max_tier":2,"minimize":"machines"}),
        ),
        (
            "size_power",
            json!({"kw":1800,"layout":true,"reserve_pct":0}),
        ),
        (
            "assess_grid",
            json!({"budget":{"use_w":2200000,"generators":{"steam-engine":{"n":4,"w":3600000}},"boilers":1}}),
        ),
        (
            "plan_block",
            json!({"kind":"steam","count":2,"layout":true}),
        ),
        ("plan_block", json!({"kind":"iron-plate","count":6})),
        ("size_power", json!({"kw":80000,"layout":true})),
        ("plan_block", json!({"kind":"rocket-silo","count":2})),
        ("size_power", json!({"kw":0})),
        ("size_power", json!({"kw":80001,"layout":true})),
        (
            "compare_production",
            json!({"product":"iron-plate","rate":1,"max_tier":4}),
        ),
    ];
    for (id, (name, arguments)) in cases.iter().enumerate() {
        writeln!(input,"{}",json!({"jsonrpc":"2.0","id":id,"method":"tools/call","params":{"name":name,"arguments":arguments}})).unwrap();
    }
    drop(input);
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    let replies: Vec<Value> = String::from_utf8(output.stdout)
        .unwrap()
        .lines()
        .map(|line| {
            let response: Value = serde_json::from_str(line).unwrap();
            let data = &response["result"];
            if data["isError"] == true {
                return json!({"error":true});
            }
            serde_json::from_str(data["structuredContent"]["result"].as_str().unwrap()).unwrap()
        })
        .collect();
    assert_eq!(replies.len(), cases.len());
    assert_eq!(replies[0]["best_tier"], 1);
    assert_eq!(
        replies[0]["options"][0]["inputs_per_s"]["copper-plate"],
        1.5
    );
    assert!(replies[1]["best_tier"].is_null());
    assert_eq!(replies[2]["best_tier"], 2);
    let power = &replies[3];
    assert_eq!(power["steam"]["boiler"], 1);
    assert_eq!(power["steam"]["steam-engine"], 2);
    assert!(power["solar"]["sustained_kw"].as_f64().unwrap() >= 1799.99);
    for item in ["solar-panel", "substation", "accumulator"] {
        assert_eq!(
            power["entities"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|e| e["n"] == item)
                .count() as u64,
            power["solar"][item].as_u64().unwrap()
        );
    }
    assert_eq!(replies[4]["estimated_capacity_kw"], 1800.);
    assert_eq!(replies[4]["additional_kw_for_15_percent_reserve"], 730.);
    assert_eq!(replies[5]["materials"]["steam-engine"], 4);
    assert_eq!(replies[5]["materials"]["boiler"], 2);
    assert_eq!(replies[5]["performance"]["max_mw"], 3.6);
    assert_eq!(replies[6]["materials"]["stone-furnace"], 6);
    assert!(replies[6].get("entities").is_none());
    assert!(replies[7]["entities"].as_array().unwrap().len() > 500);
    for invalid in &replies[8..] {
        assert!(invalid.get("error").is_some());
    }
}
