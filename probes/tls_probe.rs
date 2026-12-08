use std::time::Instant;

#[tokio::main]
async fn main() {
    for url in std::env::args().skip(1) {
        for round in 1..=3 {
            let t = Instant::now();
            let client = match reqwest::Client::builder().build() {
                Ok(client) => client,
                Err(e) => {
                    println!("client: BUILD FAILED {e:?}");
                    continue;
                }
            };
            let built = t.elapsed().as_millis();
            let t = Instant::now();
            match client.get(&url).send().await {
                Ok(r) => println!(
                    "GET {url} round {round}: {}, client {built} ms, request {} ms",
                    r.status(),
                    t.elapsed().as_millis()
                ),
                Err(e) => println!("GET {url} round {round}: err {e:?}"),
            }
        }
    }
}
