use csp_white_glove_migration::{Request, Store};
use serde_json::json;
use std::{
    io::{self, Read},
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};
fn run() -> Result<serde_json::Value, String> {
    let a: Vec<_> = std::env::args_os().collect();
    if a.len() != 4 || a[1] != "--synthetic-only" {
        return Err("usage: csp_white_glove_migration --synthetic-only init|execute PATH".into());
    }
    let path = Path::new(&a[3]);
    if a[2] == "init" {
        Store::initialize(path).map_err(|e| format!("{e:?}"))?;
        return Ok(
            json!({"status":"initialized","contract":"wg-a.v1","synthetic_only":true,"clinical_writes":false}),
        );
    }
    if a[2] != "execute" {
        return Err("invalid command".into());
    }
    let mut input = Vec::new();
    io::stdin()
        .take(16385)
        .read_to_end(&mut input)
        .map_err(|_| "input error")?;
    if input.len() > 16384 {
        return Err("input too large".into());
    }
    let req: Request = serde_json::from_slice(&input).map_err(|_| "invalid request")?;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "clock error")?
        .as_secs()
        .try_into()
        .map_err(|_| "clock error")?;
    Store::open(path)
        .and_then(|mut s| s.execute(&req, now))
        .map_err(|e| format!("{e:?}"))
}
fn main() {
    match run() {
        Ok(v) => println!("{v}"),
        Err(e) => {
            println!("{}", json!({"status":"hold","error":e}));
            std::process::exit(2)
        }
    }
}
