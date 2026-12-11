//! The grammar/assist core stays network-free: no socket API in its sources (dependency bans are in deny.toml).

#[test]
fn core_sources_use_no_socket_api() {
    let source_dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    for entry in std::fs::read_dir(source_dir).unwrap() {
        let path = entry.unwrap().path();
        if path.extension().is_some_and(|extension| extension == "rs") {
            let source = std::fs::read_to_string(&path).unwrap();
            assert!(!source.contains("std::net") && !source.contains("TcpStream"), "{path:?} uses a socket API");
        }
    }
}
