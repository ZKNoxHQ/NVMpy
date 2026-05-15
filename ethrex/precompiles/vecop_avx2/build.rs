//! Build script for ethrex-levm.
//!
//! When the `vecop_avx2` feature is enabled, compiles `c/precompile_fast.c`
//! (the same C source used by the NVMpy geth fork) into a static library
//! linked into ethrex-levm.
//!
//! NOTE: this build.rs is a no-op when the feature is off, which is the
//! default. Ethrex's `cargo build` performance is unaffected unless you
//! explicitly opt in with `--features vecop_avx2`.

fn main() {
    // Always re-run if this script itself changes.
    println!("cargo:rerun-if-changed=build.rs");

    #[cfg(feature = "vecop_avx2")]
    {
        use std::path::PathBuf;

        let c_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("c");
        let c_source = c_dir.join("precompile_fast.c");

        if !c_source.exists() {
            panic!(
                "vecop_avx2 feature is on but {} is missing.\n\
                 Run `./create_vecop_fork_ethrex_avx2.sh` from the NVMpy \
                 repo to copy precompile_fast.c into place.",
                c_source.display(),
            );
        }

        println!("cargo:rerun-if-changed={}", c_source.display());

        cc::Build::new()
            .file(&c_source)
            .flag("-mavx2")
            .flag("-O3")
            .flag("-Wno-unused-parameter")
            .flag("-Wno-unused-function")
            .warnings(false)
            // Symbols vecop_simple / vecop_where / vecop_precompile_avx2 are
            // already declared `extern` in the C source — no extra flags needed.
            .compile("vecop_avx2");

        // Confirm to the user (visible with `cargo build -vv`) that AVX2 is on.
        println!("cargo:rustc-cfg=vecop_avx2_compiled");
    }
}
