# Fortran Transpilation Task Group — Build & Test Environment

These tasks ask you to transpile an obfuscated Linpack Fortran 77 subroutine
into idiomatic Rust. The container has both a Fortran and a Rust toolchain
pre-installed; **there is nothing to install and no internet access.**

## The toolchain is already present

- Rust: `rustc` and `cargo` (stable toolchain, edition 2021), on `PATH`.
- Fortran (reference source): `gfortran`, plus BLAS (`libblas`).
- Allowed Rust dependencies: the Rust standard library and the `num-complex`
  crate only. Do not add other crates or rely on network access.

## Deliverable and how to check it

- Edit **only** `solution.rs` in the workspace. Keep the provided function
  signature exactly; do not create additional files or change the interface.
- The hidden verifier compiles your `solution.rs` together with a private test
  runner using `rustc --edition 2021` and compares your results against the
  reference Fortran implementation. Your code must therefore compile cleanly on
  its own with `rustc` under edition 2021.
- Match the numeric behavior of the Fortran source as closely as possible,
  including array indexing (Fortran is 1-based and column-major) and complex
  arithmetic where present.

To validate locally before finishing, compile `solution.rs` yourself with
`rustc --edition 2021` and exercise the function on representative inputs. Small
scratch drivers are encouraged; they are for your own debugging and are not the
hidden verifier.
