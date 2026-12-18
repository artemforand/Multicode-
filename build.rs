// Собирает Lua 5.4 (C, third_party/lua) в статическую библиотеку без внешних крейтов.
// Компилятор: переменная CC (или cc), архиватор: AR (или ar).
use std::env;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=third_party/lua");
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=CC");
    println!("cargo:rerun-if-env-changed=AR");

    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    let cc = env::var("CC").unwrap_or_else(|_| "cc".into());
    let ar = env::var("AR").unwrap_or_else(|_| "ar".into());
    let mut objs = Vec::new();
    let mut files: Vec<_> = std::fs::read_dir("third_party/lua")
        .expect("нет third_party/lua")
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().map_or(false, |x| x == "c"))
        .collect();
    files.sort();
    for src in files {
        let name = src.file_stem().unwrap().to_string_lossy().to_string();
        if name == "lua" || name == "luac" {
            continue;
        }
        let obj = out.join(format!("{name}.o"));
        let st = Command::new(&cc)
            .args(["-O2", "-fPIC", "-w", "-DLUA_USE_POSIX", "-c"])
            .arg(&src)
            .arg("-o")
            .arg(&obj)
            .status()
            .unwrap_or_else(|e| panic!("не удалось запустить компилятор `{cc}`: {e}"));
        assert!(st.success(), "ошибка компиляции {}", src.display());
        objs.push(obj);
    }
    let lib = out.join("libpn_lua.a");
    let _ = std::fs::remove_file(&lib);
    let st = Command::new(&ar).arg("crs").arg(&lib).args(&objs).status().unwrap_or_else(|e| panic!("не удалось запустить `{ar}`: {e}"));
    assert!(st.success(), "ar не сработал");
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=pn_lua");
    println!("cargo:rustc-link-lib=m");
}
