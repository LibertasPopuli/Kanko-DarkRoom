//! LibRaw'ı kaynaktan derleyip motora statik olarak ekler.
use std::path::{Path, PathBuf};

fn collect(dir: &Path, out: &mut Vec<PathBuf>) {
    for e in std::fs::read_dir(dir).expect("LibRaw yok: git submodule update --init") {
        let p = e.unwrap().path();
        if p.is_dir() {
            collect(&p, out);
        } else if p.extension().is_some_and(|e| e == "cpp")
            // *_ph.cpp: LibRaw'ın bazı özellikleri kapatmak için sunduğu boş karşılıklar.
            && !p.file_stem().unwrap().to_str().unwrap().ends_with("_ph")
        {
            out.push(p);
        }
    }
}

fn main() {
    let root = Path::new("vendor/LibRaw");
    println!("cargo:rerun-if-changed=cpp");
    println!("cargo:rerun-if-changed=vendor/LibRaw/src");
    let mut files = vec![PathBuf::from("cpp/shim.cpp")];
    collect(&root.join("src"), &mut files);
    files.sort();

    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    let mut b = cc::Build::new();
    b.cpp(true)
        .std("c++14")
        .include(root)
        .define("LIBRAW_NODLL", None)
        .opt_level(3)
        .warnings(false)
        .files(files);
    if os == "windows" {
        b.define("WIN32", None).define("_CRT_SECURE_NO_WARNINGS", None);
    }
    if os == "android" {
        b.cpp_link_stdlib("c++_static");
    }
    b.compile("negatif_libraw");
    match os.as_str() {
        "android" => println!("cargo:rustc-link-lib=c++abi"),
        "windows" => println!("cargo:rustc-link-lib=ws2_32"),
        _ => {}
    }
}
