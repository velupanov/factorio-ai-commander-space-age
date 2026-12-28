fn main() -> std::io::Result<()> {
    if std::env::args().nth(1).as_deref() == Some("--robonet") {
        let input = serde_json::from_reader(std::io::stdin().lock())?;
        let plan = fai::geometry::routers::robonet_geom::companion::plan(&input)
            .unwrap_or_else(|_| serde_json::json!({"error":"robot_route"}));
        return Ok(serde_json::to_writer(std::io::stdout().lock(), &plan)?);
    }
    fai::interface::mcp::serve(std::io::stdin().lock(), std::io::stdout().lock())
}
