use csp_white_glove_migration::{intake, mapping, sandbox, Request, Store};
use serde_json::json;
use std::{
    io::{self, Read},
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};
fn run() -> Result<serde_json::Value, String> {
    let a: Vec<_> = std::env::args_os().collect();
    if a.len() != 4 || a[1] != "--synthetic-only" {
        return Err("usage: csp_white_glove_migration --synthetic-only init|execute|enable-intake|intake|enable-mapping|enable-clinical-mapping|mapping|enable-sandbox|sandbox|domain-handoff PATH".into());
    }
    let path = Path::new(&a[3]);
    if a[2] == "init" {
        Store::initialize(path).map_err(|e| format!("{e:?}"))?;
        return Ok(
            json!({"status":"initialized","contract":"wg-a.v1","synthetic_only":true,"clinical_writes":false}),
        );
    }
    if a[2] == "enable-intake" {
        Store::open(path)
            .and_then(|mut s| s.enable_intake())
            .map_err(|e| format!("{e:?}"))?;
        return Ok(json!({"status":"enabled_synthetic_intake","clinical_writes":false}));
    }
    if a[2] == "enable-mapping" {
        Store::open(path)
            .and_then(|mut s| s.enable_mapping())
            .map_err(|e| format!("{e:?}"))?;
        return Ok(json!({"status":"enabled_synthetic_mapping","clinical_writes":false}));
    }
    if a[2] == "enable-clinical-mapping" {
        Store::open(path)
            .and_then(|mut s| s.enable_clinical_mapping())
            .map_err(|e| format!("{e:?}"))?;
        return Ok(json!({"status":"enabled_synthetic_clinical_mapping","clinical_writes":false}));
    }
    if a[2] == "enable-sandbox" {
        Store::open(path)
            .and_then(|mut s| s.enable_sandbox())
            .map_err(|e| format!("{e:?}"))?;
        return Ok(json!({"status":"enabled_synthetic_sandbox","clinical_writes":false}));
    }
    let is_handoff = a[2] == "domain-handoff";
    let is_sandbox = a[2] == "sandbox";
    let is_mapping = a[2] == "mapping";
    let is_intake = a[2] == "intake";
    if a[2] != "execute" && !is_intake && !is_mapping && !is_sandbox && !is_handoff {
        return Err("invalid command".into());
    }
    let limit = if is_intake || is_mapping || is_sandbox || is_handoff {
        65536
    } else {
        16384
    };
    let mut input = Vec::new();
    io::stdin()
        .take(limit + 1)
        .read_to_end(&mut input)
        .map_err(|_| "input error")?;
    if input.len() > limit as usize {
        return Err("input too large".into());
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "clock error")?
        .as_secs()
        .try_into()
        .map_err(|_| "clock error")?;
    if is_handoff {
        // Deliberately not a regular sandbox action or network API. Only the
        // synthetic test process may consume this bounded stdout handoff.
        if std::env::var("CSP_WG_D2B_SYNTHETIC_PIPE").as_deref() != Ok("1") {
            return Err("synthetic pipe disabled".into());
        }
        let req: sandbox::DomainHandoffRequest =
            serde_json::from_slice(&input).map_err(|_| "invalid handoff request")?;
        let v = std::env::var("CSP_WG_SYNTHETIC_KEY_BASE64")
            .map_err(|_| "synthetic key unavailable")?;
        let key = intake::Key::from_base64(&v).map_err(|e| format!("{e:?}"))?;
        return Store::open(path)
            .and_then(|mut s| s.domain_handoff(&req, &key, now))
            .map_err(|e| format!("{e:?}"));
    }
    if is_sandbox {
        let req: sandbox::Request =
            serde_json::from_slice(&input).map_err(|_| "invalid sandbox request")?;
        let v = std::env::var("CSP_WG_SYNTHETIC_KEY_BASE64")
            .map_err(|_| "synthetic key unavailable")?;
        let key = intake::Key::from_base64(&v).map_err(|e| format!("{e:?}"))?;
        return Store::open(path)
            .and_then(|mut s| s.execute_sandbox(&req, &key, now))
            .map_err(|e| format!("{e:?}"));
    }
    if is_mapping {
        let req: mapping::Request =
            serde_json::from_slice(&input).map_err(|_| "invalid mapping request")?;
        let v = std::env::var("CSP_WG_SYNTHETIC_KEY_BASE64")
            .map_err(|_| "synthetic key unavailable")?;
        let key = intake::Key::from_base64(&v).map_err(|e| format!("{e:?}"))?;
        return Store::open(path)
            .and_then(|mut s| s.execute_mapping(&req, &key, now))
            .map_err(|e| format!("{e:?}"));
    }
    if is_intake {
        let req: intake::Request =
            serde_json::from_slice(&input).map_err(|_| "invalid intake request")?;
        let v = std::env::var("CSP_WG_SYNTHETIC_KEY_BASE64")
            .map_err(|_| "synthetic key unavailable")?;
        let key = intake::Key::from_base64(&v).map_err(|e| format!("{e:?}"))?;
        return Store::open(path)
            .and_then(|mut s| s.execute_intake(&req, &key, now))
            .map_err(|e| format!("{e:?}"));
    }
    let req: Request = serde_json::from_slice(&input).map_err(|_| "invalid request")?;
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
