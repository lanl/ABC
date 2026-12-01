#!/usr/bin/env python3
"""Generate phase-1 LINPACK Fortran-to-Rust transpilation tasks.

This script is intentionally conservative.

It generates real task directories with:
- an obfuscated Fortran source file for the target routine
- a generic prompt
- a Rust solution stub with the same argument structure
- a build script that compiles the reference Fortran object
- a verification scaffold containing deterministic test metadata

The verification scaffold is sufficient to inspect and iterate on the hidden
test strategy, but it does not yet synthesize a fully working Rust/Fortran FFI
checker for every routine family. That final step should be done once the case
schema is validated on a small subset.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path


TASK_GROUP_DIR = Path(__file__).resolve().parent
LINPACK_DIR = TASK_GROUP_DIR / "linpack"
CHK_DIR = LINPACK_DIR / "chk"


PROMPT_TEXT = """# Task: Fortran to Rust Transpilation

Implement a Rust function that matches the behavior of the Fortran source in this workspace.

Requirements:
- Modify only `solution.rs`
- Keep the provided function signature
- Use only the Rust standard library and `num-complex`
- Match the source behavior as closely as possible

Your solution will be checked against a hidden test suite.
"""


VISIBLE_ROUTINE_NAME = "kernel"
EXTERNAL_PROCEDURE_NAMES = (
    "isamax",
    "sasum",
    "saxpy",
    "sdot",
    "sscal",
)


PHASE1_ROUTINES = [
    "sgeco",
    "sgefa",
    "sgesl",
    "sgedi",
    "sgbco",
    "sgbfa",
    "sgbsl",
    "sgbdi",
    "spoco",
    "spofa",
    "sposl",
    "spodi",
    "sppco",
    "sppfa",
    "sppsl",
    "sppdi",
    "spbco",
    "spbfa",
    "spbsl",
    "spbdi",
    "ssico",
    "ssifa",
    "ssisl",
    "ssidi",
    "sspco",
    "sspfa",
    "sspsl",
    "sspdi",
]


@dataclass(frozen=True)
class TaskSpec:
    routine: str
    family: str
    driver: str
    generator: str
    max_kase: int
    machine_dependent_kases: tuple[int, ...] = ()


TASK_SPECS: dict[str, TaskSpec] = {
    "sgeco": TaskSpec("sgeco", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgefa": TaskSpec("sgefa", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgesl": TaskSpec("sgesl", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgedi": TaskSpec("sgedi", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgbco": TaskSpec("sgbco", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgbfa": TaskSpec("sgbfa", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgbsl": TaskSpec("sgbsl", "sg", "sg", "SGEXX", 16, (15, 16)),
    "sgbdi": TaskSpec("sgbdi", "sg", "sg", "SGEXX", 16, (15, 16)),
    "spoco": TaskSpec("spoco", "sp", "sp", "SPOXX", 13, (12, 13)),
    "spofa": TaskSpec("spofa", "sp", "sp", "SPOXX", 13, (12, 13)),
    "sposl": TaskSpec("sposl", "sp", "sp", "SPOXX", 13, (12, 13)),
    "spodi": TaskSpec("spodi", "sp", "sp", "SPOXX", 13, (12, 13)),
    "sppco": TaskSpec("sppco", "sp", "sp", "SPOXX", 13, (12, 13)),
    "sppfa": TaskSpec("sppfa", "sp", "sp", "SPOXX", 13, (12, 13)),
    "sppsl": TaskSpec("sppsl", "sp", "sp", "SPOXX", 13, (12, 13)),
    "sppdi": TaskSpec("sppdi", "sp", "sp", "SPOXX", 13, (12, 13)),
    "spbco": TaskSpec("spbco", "sp", "sp", "SPOXX", 13, (12, 13)),
    "spbfa": TaskSpec("spbfa", "sp", "sp", "SPOXX", 13, (12, 13)),
    "spbsl": TaskSpec("spbsl", "sp", "sp", "SPOXX", 13, (12, 13)),
    "spbdi": TaskSpec("spbdi", "sp", "sp", "SPOXX", 13, (12, 13)),
    "ssico": TaskSpec("ssico", "ss", "ss", "SSIXX", 18, (17, 18)),
    "ssifa": TaskSpec("ssifa", "ss", "ss", "SSIXX", 18, (17, 18)),
    "ssisl": TaskSpec("ssisl", "ss", "ss", "SSIXX", 18, (17, 18)),
    "ssidi": TaskSpec("ssidi", "ss", "ss", "SSIXX", 18, (17, 18)),
    "sspco": TaskSpec("sspco", "ss", "ss", "SSIXX", 18, (17, 18)),
    "sspfa": TaskSpec("sspfa", "ss", "ss", "SSIXX", 18, (17, 18)),
    "sspsl": TaskSpec("sspsl", "ss", "ss", "SSIXX", 18, (17, 18)),
    "sspdi": TaskSpec("sspdi", "ss", "ss", "SSIXX", 18, (17, 18)),
}


DIRECT_HELPERS: dict[str, list[str]] = {
    "sgeco": ["sgefa"],
    "sgbco": ["sgbfa"],
    "spoco": ["spofa"],
    "sppco": ["sppfa"],
    "spbco": ["spbfa"],
    "ssico": ["ssifa"],
    "sspco": ["sspfa"],
}


PROCEDURE_SKIP_NAMES = {
    "amax1",
    "abs",
    "float",
    "iabs",
    "max0",
    "min0",
    "mod",
    "sign",
    "saxpy",
    "sasum",
    "scopy",
    "sdot",
    "sscal",
    "sswap",
    "isamax",
}


LOGICAL_OPERATOR_SKIP_NAMES = {
    "eq",
    "ne",
    "lt",
    "le",
    "gt",
    "ge",
    "and",
    "or",
    "not",
}


RUST_TYPE_MAP = {
    "REAL": "f32",
    "DOUBLE PRECISION": "f64",
    "INTEGER": "i32",
    "LOGICAL": "bool",
    "COMPLEX": "Complex32",
    "DOUBLE COMPLEX": "Complex64",
}


CALL_GRAPH_INPUTS: dict[str, list[str]] = {
    "sgeco": ["matrix_a"],
    "sgefa": ["matrix_a"],
    "sgesl": ["factor_from_sgefa_or_sgeco", "rhs_b", "job"],
    "sgedi": ["factor_from_sgefa_or_sgeco", "job"],
    "sgbco": ["band_matrix_abd"],
    "sgbfa": ["band_matrix_abd"],
    "sgbsl": ["band_factor_from_sgbfa_or_sgbco", "rhs_b", "job"],
    "sgbdi": ["band_factor_from_sgbfa_or_sgbco"],
    "spoco": ["matrix_a"],
    "spofa": ["matrix_a"],
    "sposl": ["factor_from_spofa_or_spoco", "rhs_b"],
    "spodi": ["factor_from_spofa_or_spoco", "job"],
    "sppco": ["packed_matrix_ap"],
    "sppfa": ["packed_matrix_ap"],
    "sppsl": ["packed_factor_from_sppfa_or_sppco", "rhs_b"],
    "sppdi": ["packed_factor_from_sppfa_or_sppco", "job"],
    "spbco": ["band_matrix_abd", "m"],
    "spbfa": ["band_matrix_abd", "m"],
    "spbsl": ["band_factor_from_spbfa_or_spbco", "rhs_b"],
    "spbdi": ["band_factor_from_spbfa_or_spbco", "m"],
    "ssico": ["matrix_a"],
    "ssifa": ["matrix_a"],
    "ssisl": ["factor_from_ssifa_or_ssico", "rhs_b"],
    "ssidi": ["factor_from_ssifa_or_ssico", "job"],
    "sspco": ["packed_matrix_ap"],
    "sspfa": ["packed_matrix_ap"],
    "sspsl": ["packed_factor_from_sspfa_or_sspco", "rhs_b"],
    "sspdi": ["packed_factor_from_sspfa_or_sspco", "job"],
}


def phase1_list() -> list[str]:
    return PHASE1_ROUTINES.copy()


def parse_subroutine(source_text: str):
    from fparser import api

    tree = api.parse(source_text, isfree=False, isstrict=False)
    for node in tree.content:
        if node.__class__.__name__ == "Subroutine":
            return node
    raise ValueError("No subroutine found")


def extract_signature(source_text: str) -> tuple[object, str, list[tuple[str, str, bool]]]:
    sub = parse_subroutine(source_text)
    variables = sub.a.variables
    args: list[tuple[str, str, bool]] = []
    for arg in sub.args:
        var = variables[arg]
        type_name = str(var.typedecl).strip().upper()
        is_array = bool(var.bounds)
        args.append((arg.lower(), type_name, is_array))
    return sub, sub.name.lower(), args


def strip_inline_comment(line: str) -> str:
    in_string = False
    idx = 0
    while idx < len(line):
        char = line[idx]
        if char == "'":
            if in_string and idx + 1 < len(line) and line[idx + 1] == "'":
                idx += 2
                continue
            in_string = not in_string
        elif not in_string and char == "!":
            return line[:idx]
        idx += 1
    return line


def is_fixed_form_comment_line(line: str) -> bool:
    return bool(line) and line[0] in {"c", "C", "*", "!"}


def fixed_form_prefix(line: str) -> tuple[str, str]:
    if len(line) <= 6:
        return line, ""
    return line[:6], line[6:]


def tokenize_code_segment(segment: str) -> list[str]:
    tokens: list[str] = []
    idx = 0
    while idx < len(segment):
        char = segment[idx]
        if char == "'":
            idx += 1
            while idx < len(segment):
                if segment[idx] == "'":
                    if idx + 1 < len(segment) and segment[idx + 1] == "'":
                        idx += 2
                        continue
                    idx += 1
                    break
                idx += 1
            continue
        if char.isalpha() or char == "_":
            start = idx
            idx += 1
            while idx < len(segment) and (segment[idx].isalnum() or segment[idx] == "_"):
                idx += 1
            tokens.append(segment[start:idx].lower())
            continue
        idx += 1
    return tokens


def tokenize_fortran_identifiers(source_text: str) -> list[str]:
    tokens: list[str] = []
    for raw_line in source_text.splitlines():
        if is_fixed_form_comment_line(raw_line):
            continue
        _, statement = fixed_form_prefix(raw_line)
        tokens.extend(tokenize_code_segment(strip_inline_comment(statement)))
    return tokens


def compute_obfuscation_map(subroutine, signature_args: list[str]) -> dict[str, str]:
    variables = subroutine.a.variables
    names = sorted(name.lower() for name in variables if name.lower() != subroutine.name.lower())
    mapping: dict[str, str] = {}
    scalar_counter = 1
    index_counter = 1
    array_counter = 1
    signature_arg_set = set(signature_args)
    for name in names:
        if name in signature_arg_set:
            continue
        if name in PROCEDURE_SKIP_NAMES or name in LOGICAL_OPERATOR_SKIP_NAMES:
            continue
        var = variables[name]
        type_name = str(var.typedecl).strip().upper()
        is_array = bool(var.bounds)
        if type_name == "INTEGER":
            mapping[name] = f"i{index_counter}"
            index_counter += 1
        elif is_array:
            mapping[name] = f"a{array_counter}"
            array_counter += 1
        else:
            mapping[name] = f"v{scalar_counter}"
            scalar_counter += 1
    for idx, arg in enumerate(signature_args, start=1):
        mapping[arg] = f"p{idx}"
    return mapping


def external_name_map(source_text: str, routine: str) -> dict[str, str]:
    mapping = {routine: VISIBLE_ROUTINE_NAME}
    proc_counter = 1
    identifiers = set(tokenize_fortran_identifiers(source_text))
    for name in [*DIRECT_HELPERS.get(routine, []), *EXTERNAL_PROCEDURE_NAMES]:
        if name.lower() not in identifiers:
            continue
        if name in mapping:
            continue
        mapping[name] = f"op{proc_counter}"
        proc_counter += 1
    return mapping


def rewrite_code_segment(segment: str, mapping: dict[str, str]) -> str:
    lowered_mapping = {original.lower(): replacement for original, replacement in mapping.items()}
    pieces: list[str] = []
    idx = 0
    while idx < len(segment):
        char = segment[idx]
        if char == "'":
            start = idx
            idx += 1
            while idx < len(segment):
                if segment[idx] == "'":
                    if idx + 1 < len(segment) and segment[idx + 1] == "'":
                        idx += 2
                        continue
                    idx += 1
                    break
                idx += 1
            pieces.append(segment[start:idx])
            continue
        if char.isalpha() or char == "_":
            start = idx
            idx += 1
            while idx < len(segment) and (segment[idx].isalnum() or segment[idx] == "_"):
                idx += 1
            token = segment[start:idx]
            pieces.append(lowered_mapping.get(token.lower(), token))
            continue
        pieces.append(char)
        idx += 1
    return "".join(pieces)


def compact_fixed_form_statement(statement: str) -> str:
    compacted = re.sub(r"\s+", " ", statement.strip())
    compacted = re.sub(r"\s*,\s*", ",", compacted)
    compacted = re.sub(r"\s*\(\s*", "(", compacted)
    compacted = re.sub(r"\s*\)\s*", ")", compacted)
    return compacted


def obfuscate_fixed_form_source(source_text: str, mapping: dict[str, str], *, strip_comment_lines: bool = True) -> str:
    output_lines: list[str] = []
    for raw_line in source_text.splitlines():
        if is_fixed_form_comment_line(raw_line):
            if not strip_comment_lines:
                output_lines.append(raw_line)
            continue
        prefix, statement = fixed_form_prefix(raw_line)
        code = strip_inline_comment(statement)
        rewritten = rewrite_code_segment(code, mapping)
        compacted = compact_fixed_form_statement(rewritten)
        if compacted:
            output_lines.append(f"{prefix}{compacted}")
    return "\n".join(output_lines) + "\n"


def compile_fortran_source(source_text: str, source_name: str) -> tuple[bool, str]:
    compiler = os.environ.get("FC", "gfortran")
    with tempfile.TemporaryDirectory(prefix="abc-runner-fortran-validate-") as tmpdir:
        tmp_path = Path(tmpdir)
        src_path = tmp_path / source_name
        obj_path = tmp_path / "out.o"
        src_path.write_text(source_text)
        proc = subprocess.run(
            [compiler, "-ffixed-line-length-none", "-c", str(src_path), "-o", str(obj_path)],
            capture_output=True,
            text=True,
            check=False,
        )
    return proc.returncode == 0, proc.stderr


def validate_obfuscated_source(source_text: str, obfuscated_text: str, routine: str) -> None:
    parse_subroutine(source_text)
    parse_subroutine(obfuscated_text)
    original_ok, original_stderr = compile_fortran_source(source_text, f"{routine}_original.f")
    if not original_ok:
        raise RuntimeError(f"Original source failed validation compile for {routine}:\n{original_stderr}")
    obfuscated_ok, obfuscated_stderr = compile_fortran_source(obfuscated_text, f"{routine}_obfuscated.f")
    if not obfuscated_ok:
        raise RuntimeError(f"Obfuscated source failed validation compile for {routine}:\n{obfuscated_stderr}")


def rust_arg_decl(arg_name: str, type_name: str, is_array: bool) -> str:
    rust_type = RUST_TYPE_MAP.get(type_name, "f32")
    if rust_type == "bool":
        rust_type = "i32"
    if is_array:
        return f"{arg_name}: &mut [{rust_type}]"
    return f"{arg_name}: &mut {rust_type}"


def make_solution_stub(args: list[tuple[str, str, bool]], mapping: dict[str, str]) -> str:
    use_num_complex = any(RUST_TYPE_MAP.get(type_name, "") in {"Complex32", "Complex64"} for _, type_name, _ in args)
    params = [rust_arg_decl(mapping[name], type_name, is_array) for name, type_name, is_array in args]
    lines = []
    if use_num_complex:
        lines.append("use num_complex::{Complex32, Complex64};")
        lines.append("")
    lines.append(f"pub fn {VISIBLE_ROUTINE_NAME}({', '.join(params)}) {{")
    lines.append("    unimplemented!()")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def verification_metadata(spec: TaskSpec, args: list[tuple[str, str, bool]]) -> dict:
    return {
        "routine": spec.routine,
        "family": spec.family,
        "driver": spec.driver,
        "generator": spec.generator,
        "kase_range": list(range(1, spec.max_kase + 1)),
        "machine_dependent_kases": list(spec.machine_dependent_kases),
        "inputs_required": CALL_GRAPH_INPUTS.get(spec.routine, []),
        "signature": [
            {
                "name": name,
                "fortran_type": type_name,
                "is_array": is_array,
            }
            for name, type_name, is_array in args
        ],
        "strategy_notes": [
            "Reference outputs should be generated from the original Fortran routine.",
            "Solve/inverse routines require factorization outputs from companion routines.",
            "Machine-dependent cases should use relaxed tolerances or be excluded initially.",
        ],
    }


def verification_readme(spec: TaskSpec) -> str:
    return f"""# Verification Scaffold

This task currently includes deterministic verification metadata for `{spec.routine}`.

Planned hidden-test implementation:
- build a small Rust checker binary
- link the original Fortran object compiled from `workspace/fortran_source.f`
- generate deterministic inputs from `{spec.generator}` in `linpack/chk/{spec.driver}.f`
- compare the model's Rust implementation against the reference Fortran implementation

The metadata in `cases.json` describes the intended benchmark inputs for this routine.
"""


def verify_script_text() -> str:
    return """#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKSPACE="${ABC_RUNNER_WORKSPACE:-${RUN_ROOT}/workspace}"

if [[ ! -f "${WORKSPACE}/solution.rs" ]]; then
  echo "FAIL"
  echo "Missing solution.rs" >&2
  exit 1
fi

if [[ -f "${SCRIPT_DIR}/test_runner.rs" ]]; then
  RUNNER_BIN="${SCRIPT_DIR}/test_runner_bin"

  if ! rustc --edition 2021 "${SCRIPT_DIR}/test_runner.rs" -o "${RUNNER_BIN}" 2>"${RUN_ROOT}/verify_compile.log"; then
    echo "FAIL"
    echo "Hidden test runner compilation failed" >&2
    exit 1
  fi

  if "${RUNNER_BIN}" >"${RUN_ROOT}/verify_runtime.log" 2>&1; then
    echo "PASS"
  else
    cat "${RUN_ROOT}/verify_runtime.log" >&2 || true
    echo "FAIL"
    exit 1
  fi

  exit 0
fi

if ! rustc --edition 2021 --crate-type=lib "${WORKSPACE}/solution.rs" -o "${RUN_ROOT}/solution.rlib" 2>"${RUN_ROOT}/verify_compile.log"; then
  echo "FAIL"
  echo "Rust compilation failed" >&2
  exit 1
fi

# Verification scaffold only. A full hidden checker should replace this script
# once the per-family FFI harness is finalized.
echo "FAIL"
echo "Verification scaffold present but hidden checker not implemented yet" >&2
exit 1
"""


def build_env_text() -> str:
    return """#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${ABC_RUNNER_WORKSPACE:-}" ]]; then
  cd "${ABC_RUNNER_WORKSPACE}"
fi

# Generated sources stay in fixed-form .f syntax after obfuscation. Allow
# long fixed-form lines so valid LINPACK statements do not get truncated.
TASK_BUILD_DIR="${ABC_RUNNER_TASK_BUILD_DIR:-${TMPDIR:-/tmp}/abc-runner-fortran-build}"
mkdir -p "${TASK_BUILD_DIR}"
gfortran -ffixed-line-length-none -c fortran_source.f -o "${TASK_BUILD_DIR}/fortran_source.o"
rustc --version
cargo --version
"""


def write_task(spec: TaskSpec, force: bool) -> None:
    source_path = LINPACK_DIR / f"{spec.routine}.f"
    source_text = source_path.read_text()
    subroutine, _, args = extract_signature(source_text)
    arg_names = [name for name, _, _ in args]
    mapping = compute_obfuscation_map(subroutine, arg_names)
    mapping.update(external_name_map(source_text, spec.routine))
    obfuscated = obfuscate_fixed_form_source(source_text, mapping)
    validate_obfuscated_source(source_text, obfuscated, spec.routine)

    task_dir = TASK_GROUP_DIR / f"linpack-{spec.routine}"
    if task_dir.exists() and not force:
        raise FileExistsError(f"Task already exists: {task_dir}")
    task_dir.mkdir(parents=True, exist_ok=True)
    workspace_dir = task_dir / "workspace"
    verification_dir = task_dir / "verification"
    workspace_dir.mkdir(exist_ok=True)
    verification_dir.mkdir(exist_ok=True)
    for stale_helper in workspace_dir.glob("reference_*.f"):
        stale_helper.unlink()

    (task_dir / "prompt.md").write_text(PROMPT_TEXT)
    build_env_path = task_dir / "build_env.sh"
    build_env_path.write_text(build_env_text())
    build_env_path.chmod(0o755)

    (workspace_dir / "fortran_source.f").write_text(obfuscated)
    (workspace_dir / "solution.rs").write_text(make_solution_stub(args, mapping))

    (verification_dir / "cases.json").write_text(json.dumps(verification_metadata(spec, args), indent=2) + "\n")
    (verification_dir / "README.md").write_text(verification_readme(spec))
    verify_path = verification_dir / "verify_solution.sh"
    verify_path.write_text(verify_script_text())
    verify_path.chmod(0o755)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--routine", action="append", default=[])
    parser.add_argument("--phase1", action="store_true")
    parser.add_argument("--force", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    selected = args.routine or ([] if not args.phase1 else phase1_list())
    if not selected:
        print("No routines selected. Use --phase1 or --routine.", file=sys.stderr)
        return 1
    missing = [routine for routine in selected if routine not in TASK_SPECS]
    if missing:
        print(f"Unknown routines: {', '.join(missing)}", file=sys.stderr)
        return 1
    for routine in selected:
        write_task(TASK_SPECS[routine], force=args.force)
        print(f"Generated linpack-{routine}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
