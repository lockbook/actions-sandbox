use std::time::Instant;

use reqwest::{Certificate, Client};

#[tokio::main]
async fn main() {
    let t = Instant::now();
    let loaded = rustls_native_certs::load_native_certs();
    let ms = t.elapsed().as_millis();
    let roots = match loaded {
        Ok(roots) => {
            println!("load: ok, {} roots, {ms} ms", roots.len());
            roots
        }
        Err(e) => {
            println!("load: err {e}, {ms} ms");
            vec![]
        }
    };
    let certs: Vec<Certificate> = roots
        .iter()
        .filter_map(|root| Certificate::from_der(&root.0).ok())
        .collect();

    let rejected = certs
        .iter()
        .filter(|cert| {
            Client::builder()
                .add_root_certificate((*cert).clone())
                .build()
                .is_err()
        })
        .count();
    println!("roots rejected one at a time: {rejected}");

    let t = Instant::now();
    let with = certs
        .iter()
        .cloned()
        .fold(Client::builder(), |b, cert| b.add_root_certificate(cert))
        .build();
    println!(
        "client with system roots: {}, {} ms",
        if with.is_ok() { "ok" } else { "BUILD FAILED" },
        t.elapsed().as_millis()
    );
    let t = Instant::now();
    let without = Client::new();
    println!("client without: {} ms", t.elapsed().as_millis());

    for url in std::env::args().skip(1) {
        for (name, client) in [("without", Some(&without)), ("with", with.as_ref().ok())] {
            let Some(client) = client else { continue };
            let t = Instant::now();
            match client.get(&url).send().await {
                Ok(r) => println!("GET {url} {name}: {}, {} ms", r.status(), t.elapsed().as_millis()),
                Err(e) => println!("GET {url} {name}: err {e:?}"),
            }
        }
    }
}
