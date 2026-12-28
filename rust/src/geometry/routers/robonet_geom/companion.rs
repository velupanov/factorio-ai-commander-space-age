//! Offline adapter. Only the game provides terrain, coordinates and live power.
//! Reuse the grid, obstacle-aware chain and electric routers without an RCON client.
use super::*;
use crate::rules::gamedata::bundled;
type Point = (f64, f64);
type Bounds = (i64, i64, i64, i64);
fn invalid() -> Error {
    Error::Value("Invalid robot survey".into())
}
fn decode<T: serde::de::DeserializeOwned>(v: &Json) -> Result<T> {
    serde_json::from_value(v.clone()).map_err(|_| invalid())
}
fn rows<T: serde::de::DeserializeOwned>(v: &Json) -> Result<Vec<T>> {
    if v.is_null() || v.as_object().is_some_and(|o| o.is_empty()) {
        return Ok(vec![]);
    }
    decode(v)
}
fn rect(p: Point, h: f64) -> FBox {
    (p.0 - h, p.1 - h, p.0 + h, p.1 + h)
}
fn inside(b: Bounds, p: Point) -> bool {
    p.0 >= b.0 as f64 && p.1 >= b.1 as f64 && p.0 < b.2 as f64 && p.1 < b.3 as f64
}
fn obstacles(v: &Json, b: Bounds) -> Result<HashSet<Tile>> {
    let mut set = HashSet::new();
    for (x, y, r, d) in rows::<Bounds>(v)? {
        for j in y.max(b.1)..d.min(b.3) {
            for i in x.max(b.0)..r.min(b.2) {
                set.insert((i, j));
            }
        }
        if set.len() > 600000 {
            return Err(invalid());
        }
    }
    Ok(set)
}
struct Network<'a> {
    data: &'a GameData,
    bounds: Bounds,
    occupied: HashSet<Tile>,
    poles: Vec<Entity>,
    cells: Vec<Point>,
    placements: Vec<Json>,
    bridge: Option<&'static str>,
    pole: &'static str,
}
impl Network<'_> {
    fn emit(&mut self, e: Entity) -> Result<()> {
        if self.placements.len() >= 1000
            || e.tiles().any(|(x, y)| {
                !inside(self.bounds, (x as f64, y as f64)) || self.occupied.contains(&(x, y))
            })
        {
            return Err(invalid());
        }
        let (x, y) = e.center();
        self.occupied.extend(e.tiles());
        self.placements.push(json!([e.name, x, y]));
        if e.name == ROBOPORT {
            self.cells.push((x, y));
        } else {
            self.poles.push(e);
        }
        Ok(())
    }
    fn power(&mut self, box_: FBox) -> Result<()> {
        let poles = power_for_ex(
            self.data,
            box_,
            &self.occupied,
            &self.poles,
            self.pole,
            self.bridge,
            Some(self.bounds),
            true,
        )?
        .ok_or_else(invalid)?;
        for e in poles {
            self.emit(e)?
        }
        Ok(())
    }
    fn covered(&self, q: Point) -> bool {
        self.cells
            .iter()
            .any(|&p| covers(p, rect(q, 0.), ROBOPORT_RANGE as f64))
    }
    fn closest(&self, q: Point) -> Option<Point> {
        self.cells
            .iter()
            .copied()
            .min_by(|&p, &r| dist(q, p).total_cmp(&dist(q, r)))
    }
    fn join(&mut self, q: Point, port: bool) -> Result<()> {
        if let Some(start) = self.closest(q) {
            let mut links = vec![];
            if port {
                links.push(q)
            }
            if (port
                && self
                    .cells
                    .iter()
                    .any(|&p| linked(p, q, ROBOPORT_LINK as f64)))
                || (!port && self.covered(q))
            {
                return Ok(());
            }
            let chain = roboport_chain_ex(
                self.data,
                &self.occupied,
                &self.poles,
                start,
                rect(q, 0.),
                self.pole,
                self.bridge,
                8,
                96,
                &links,
                Some(self.bounds),
            )?
            .ok_or_else(invalid)?;
            for e in chain {
                self.emit(e)?
            }
        }
        Ok(())
    }
    fn add(&mut self, e: Entity) -> Result<()> {
        let q = e.center();
        self.occupied.extend(e.tiles());
        self.join(q, true)?;
        self.power(rect(q, 2.))?;
        for t in e.tiles() {
            self.occupied.remove(&t);
        }
        self.emit(e)
    }
}
pub fn plan(v: &Json) -> Result<Json> {
    let b: Bounds = decode(&v["bounds"])?;
    if [b.0, b.1, b.2, b.3]
        .into_iter()
        .any(|n| n.unsigned_abs() > 1100000)
        || b.2 <= b.0
        || b.3 <= b.1
        || (b.2 - b.0) * (b.3 - b.1) > 4500000
    {
        return Err(invalid());
    }
    let data = bundled();
    let mut occ = obstacles(&v["blocked"], b)?;
    let water = obstacles(&v["water"], b)?;
    occ.extend(water.iter().copied());
    let mut poles = vec![];
    for (name, x, y) in rows::<(String, f64, f64)>(&v["poles"])? {
        if !inside(b, (x, y)) || !data.poles.contains_key(&name) {
            continue;
        }
        let (w, h) = data.size_of(&name)?;
        let e = make(
            &data,
            &name,
            (x - w as f64 / 2.).round() as i64,
            (y - h as f64 / 2.).round() as i64,
            N,
        )?;
        occ.extend(e.tiles());
        poles.push(e);
    }
    if poles.is_empty() {
        return Ok(json!({"error":"grid"}));
    }
    let mut net = Network {
        data: &data,
        bounds: b,
        occupied: occ,
        poles,
        cells: rows(&v["ports"])?,
        placements: vec![],
        bridge: (v["big"] == true).then_some("big-electric-pole"),
        pole: if v["small"] == true {
            "small-electric-pole"
        } else {
            "medium-electric-pole"
        },
    };
    let targets: Vec<Point> = rows(&v["goals"])?;
    let fixed: Vec<Point> = rows(&v["anchors"])?;
    if targets.len() > 65536
        || fixed.len() > 128
        || targets
            .iter()
            .chain(&fixed)
            .chain(&net.cells)
            .any(|&p| !inside(b, p))
    {
        return Err(invalid());
    }
    for &p in &fixed {
        net.join(p, true)?;
        net.cells.push(p);
    }
    for (x, y, h) in rows::<(f64, f64, f64)>(&v["loads"])? {
        if !inside(b, (x, y)) || !(0.25..=5.).contains(&h) {
            return Err(invalid());
        }
        net.power(rect((x, y), h))?;
    }
    if !v["grid"].is_null() && targets.iter().any(|&p| !net.covered(p)) {
        let (l, t, r, d): Bounds = decode(&v["grid"])?;
        if l < b.0
            || t < b.1
            || r > b.2
            || d > b.3
            || l >= r
            || t >= d
            || (r - l) * (d - t) > 400000
        {
            return Err(invalid());
        }
        let grid = build_robonet_grid(
            (l as f64, t as f64, r as f64, d as f64),
            &net.occupied,
            &[],
            &data,
            "nauvis",
            &water,
            net.pole,
            42,
            0,
            0,
            0.15,
            16,
            Some(false),
        )?;
        let mut candidates: Vec<_> = grid
            .layout
            .entities
            .into_iter()
            .filter(|e| e.name == ROBOPORT)
            .collect();
        while !candidates.is_empty() {
            let mut best = (f64::INFINITY, 0);
            for (i, e) in candidates.iter().enumerate() {
                let q = e.center();
                let score = net.closest(q).map_or_else(
                    || {
                        net.poles
                            .iter()
                            .map(|p| dist(p.center(), q))
                            .fold(f64::INFINITY, f64::min)
                    },
                    |p| dist(p, q),
                );
                if score < best.0 {
                    best = (score, i)
                }
            }
            let e = candidates.swap_remove(best.1);
            if e.tiles().any(|t| net.occupied.contains(&t)) {
                continue;
            }
            if targets
                .iter()
                .any(|&p| covers(e.center(), rect(p, 0.), 25.) && !net.covered(p))
            {
                net.add(e)?
            }
        }
    }
    for q in targets.iter().copied() {
        if net.covered(q) {
            continue;
        }
        if net.cells.is_empty() {
            let (x, y) = find_free_slot(
                q.0.round() as i64 - 2,
                q.1.round() as i64 - 2,
                4,
                4,
                &net.occupied,
                b,
                18,
                None,
                None,
            )
            .ok_or_else(invalid)?;
            net.add(make(&data, ROBOPORT, x, y, N)?)?;
        }
        if !net.covered(q) {
            net.join(q, false)?
        }
        if !net.covered(q) {
            return Err(invalid());
        }
    }
    // Complete the power route before placing the first consumer.
    net.placements.sort_by_key(|r| r[0] == ROBOPORT);
    Ok(json!({"placements":net.placements,"covered":targets.len()}))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn routes_from_real_power_and_reuses_coverage() {
        let mut v = json!({"bounds":[-48,-32,185,76],"poles":[["substation",0,0]],"big":true,"ports":[[6,0]],"goals":[[15,5]]});
        assert_eq!(plan(&v).unwrap()["placements"], json!([]));
        v["goals"] = json!([[152, 15]]);
        v["blocked"] = json!([[42, -6, 52, 10]]);
        let res = plan(&v).unwrap();
        let rows = res["placements"].as_array().unwrap();
        assert!(rows.iter().filter(|e| e[0] == "roboport").count() >= 3);
        assert!(rows.iter().any(|e| e[0] == "big-electric-pole"));
        v["grid"] = json!([-8, -14, 170, 54]);
        v["goals"] = json!([[4, 4], [85, 32], [151, 31]]);
        assert_eq!(plan(&v).unwrap()["covered"], 3);
        v["bounds"] = json!([-999999, -999999, 999999, 999999]);
        assert!(plan(&v).is_err());
    }
}
