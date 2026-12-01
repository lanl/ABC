#!/usr/bin/env python3
"""Populate phase-1 LINPACK tasks with deterministic hidden test runners.

This script compiles small reference Fortran shared libraries for the three
phase-1 families (`sg`, `sp`, `ss`), calls the original routines through
`ctypes`, and snapshots concrete input/output cases for each benchmark.

Each task gets:
- `verification/oracle.json`: machine-readable oracle data
- `verification/test_runner.rs`: Rust hidden checker with embedded cases
- `verification/verify_solution.sh`: runner build/execute script
"""

from __future__ import annotations

import ctypes as ct
import json
import math
import os
import re
import subprocess
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path


TASK_GROUP_DIR = Path(__file__).resolve().parent
LINPACK_DIR = TASK_GROUP_DIR / "linpack"
CHK_DIR = LINPACK_DIR / "chk"
VISIBLE_ROUTINE_NAME = "kernel"

LDA_DENSE = 15
LDAB_SG = 43
LDAB_SP = 15
FLOAT_TOL = 1e-5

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

SG_ROUTINES = {"sgeco", "sgefa", "sgesl", "sgedi", "sgbco", "sgbfa", "sgbsl", "sgbdi"}
SP_ROUTINES = {"spoco", "spofa", "sposl", "spodi", "sppco", "sppfa", "sppsl", "sppdi", "spbco", "spbfa", "spbsl", "spbdi"}
SS_ROUTINES = {"ssico", "ssifa", "ssisl", "ssidi", "sspco", "sspfa", "sspsl", "sspdi"}

COMPARE_OVERRIDES = {
    "sgedi": {0, 4, 6},
    "spodi": {0, 3, 4},
    "sppdi": {0, 3, 4},
    "sgbdi": {6},
    "spbdi": {4},
    "ssidi": {4, 5, 7},
    "sspdi": {3, 4, 6},
}

SMACH_SOURCE = """
      real function smach(i)
      integer i
      if (i .eq. 1) smach = 1.1920929e-07
      if (i .eq. 2) smach = 1.1754944e-38
      if (i .eq. 3) smach = 3.4028235e+38
      return
      end
"""


@dataclass
class ArgSpec:
    name: str
    kind: str
    compare: bool = True


@dataclass
class OracleCase:
    name: str
    args_in: list
    args_out: list


def extract_subroutine(text: str, name: str) -> str:
    match = re.search(rf"(?ims)^\s*subroutine\s+{re.escape(name)}\b.*?^\s*end\s*$", text)
    if not match:
        raise ValueError(f"Could not extract subroutine {name}")
    return match.group(0)


def family_for_routine(routine: str) -> str:
    if routine in SG_ROUTINES:
        return "sg"
    if routine in SP_ROUTINES:
        return "sp"
    if routine in SS_ROUTINES:
        return "ss"
    raise ValueError(f"Unknown routine family: {routine}")


def build_family_library(temp_root: Path, family: str) -> Path:
    family_dir = temp_root / family
    family_dir.mkdir(parents=True, exist_ok=True)
    sources: list[tuple[str, str]] = [("smach.f", SMACH_SOURCE)]

    if family == "sg":
        driver_text = (CHK_DIR / "sg.f").read_text()
        sources.append(("sgexx.f", extract_subroutine(driver_text, "sgexx")))
        routine_names = sorted(SG_ROUTINES)
    elif family == "sp":
        driver_text = (CHK_DIR / "sp.f").read_text()
        sources.append(("spoxx.f", extract_subroutine(driver_text, "spoxx")))
        routine_names = sorted(SP_ROUTINES)
    elif family == "ss":
        driver_text = (CHK_DIR / "ss.f").read_text()
        sources.append(("ssixx.f", extract_subroutine(driver_text, "ssixx")))
        routine_names = sorted(SS_ROUTINES)
    else:
        raise ValueError(family)

    for name in routine_names:
        sources.append((f"{name}.f", (LINPACK_DIR / f"{name}.f").read_text()))

    source_paths = []
    for filename, content in sources:
        path = family_dir / filename
        path.write_text(content)
        source_paths.append(path)

    lib_path = family_dir / f"lib{family}.so"
    command = [
        "gfortran",
        "-shared",
        "-fPIC",
        *[str(path) for path in source_paths],
        "-lblas",
        "-o",
        str(lib_path),
    ]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(f"Failed building {family} oracle library:\n{result.stderr}")
    return lib_path


@contextmanager
def silence_fortran_output():
    stdout_fd = os.dup(1)
    stderr_fd = os.dup(2)
    devnull = os.open(os.devnull, os.O_WRONLY)
    try:
        os.dup2(devnull, 1)
        os.dup2(devnull, 2)
        yield
    finally:
        os.dup2(stdout_fd, 1)
        os.dup2(stderr_fd, 2)
        os.close(stdout_fd)
        os.close(stderr_fd)
        os.close(devnull)


def c_float_scalar(value: float = 0.0) -> ct.c_float:
    return ct.c_float(float(value))


def c_int_scalar(value: int = 0) -> ct.c_int:
    return ct.c_int(int(value))


def c_float_array(values: list[float]) -> ct.Array:
    return (ct.c_float * len(values))(*[float(v) for v in values])


def c_int_array(values: list[int]) -> ct.Array:
    return (ct.c_int * len(values))(*[int(v) for v in values])


def to_py_value(value):
    if isinstance(value, ct.Array):
        if value._type_ is ct.c_float:
            return [float(x) for x in value]
        if value._type_ is ct.c_int:
            return [int(x) for x in value]
    if isinstance(value, ct.c_float):
        return float(value.value)
    if isinstance(value, ct.c_int):
        return int(value.value)
    raise TypeError(type(value))


def arg_kind(value) -> str:
    if isinstance(value, ct.Array):
        if value._type_ is ct.c_float:
            return "f32_array"
        if value._type_ is ct.c_int:
            return "i32_array"
    if isinstance(value, ct.c_float):
        return "f32_scalar"
    if isinstance(value, ct.c_int):
        return "i32_scalar"
    raise TypeError(type(value))


def clone_value(value):
    kind = arg_kind(value)
    data = to_py_value(value)
    if kind == "f32_array":
        return c_float_array(data)
    if kind == "i32_array":
        return c_int_array(data)
    if kind == "f32_scalar":
        return c_float_scalar(data)
    if kind == "i32_scalar":
        return c_int_scalar(data)
    raise TypeError(kind)


def call_subroutine(lib, name: str, args: list):
    symbol = getattr(lib, f"{name.lower()}_")
    call_args = []
    for arg in args:
        if isinstance(arg, (ct.c_float, ct.c_int)):
            call_args.append(ct.byref(arg))
        else:
            call_args.append(arg)
    with silence_fortran_output():
        symbol(*call_args)


def col_major_index(i: int, j: int, lda: int) -> int:
    return i + j * lda


def dense_matrix_case(lib, generator: str, kase: int) -> tuple[list[float], int]:
    a = c_float_array([0.0] * (LDA_DENSE * LDA_DENSE))
    lda = c_int_scalar(LDA_DENSE)
    n = c_int_scalar(0)
    kase_arg = c_int_scalar(kase)
    lunit = c_int_scalar(6)
    call_subroutine(lib, generator, [a, lda, n, kase_arg, lunit])
    used = [float(a[idx]) for idx in range(LDA_DENSE * n.value)]
    return used, n.value


def xexact(n: int) -> list[float]:
    values = []
    for idx in range(n):
        if idx == 0:
            values.append(1.0)
        elif idx == 1:
            values.append(0.0)
        else:
            values.append(-values[idx - 2])
    return values


def dense_matvec(a: list[float], lda: int, n: int, x: list[float]) -> list[float]:
    out = [0.0] * n
    for i in range(n):
        total = 0.0
        for j in range(n):
            total += a[col_major_index(i, j, lda)] * x[j]
        out[i] = total
    return out


def dense_transpose_matvec(a: list[float], lda: int, n: int, x: list[float]) -> list[float]:
    out = [0.0] * n
    for i in range(n):
        total = 0.0
        for j in range(n):
            total += a[col_major_index(j, i, lda)] * x[j]
        out[i] = total
    return out


def pack_upper(a: list[float], lda: int, n: int) -> list[float]:
    packed: list[float] = []
    for j in range(n):
        for i in range(j + 1):
            packed.append(a[col_major_index(i, j, lda)])
    return packed


def sg_band_shape(a: list[float], lda: int, n: int) -> tuple[int, int]:
    ml = 0
    mu = 0
    for j in range(n):
        for i in range(n):
            value = a[col_major_index(i, j, lda)]
            if value == 0.0:
                continue
            if i < j:
                mu = max(mu, j - i)
            elif i > j:
                ml = max(ml, i - j)
    return ml, mu


def sg_pack_band(a: list[float], lda: int, n: int, ml: int, mu: int) -> list[float]:
    band = [0.0] * (LDAB_SG * n)
    m = ml + mu + 1
    for j in range(n):
        i1 = max(0, j - mu)
        i2 = min(n - 1, j + ml)
        for i in range(i1, i2 + 1):
            k = i - j + m - 1
            band[col_major_index(k, j, LDAB_SG)] = a[col_major_index(i, j, lda)]
    return band


def sp_band_width(a: list[float], lda: int, n: int) -> int:
    width = 0
    for j in range(n):
        for i in range(n):
            value = a[col_major_index(i, j, lda)]
            if value != 0.0:
                width = max(width, j - i)
    return width


def sp_pack_band(a: list[float], lda: int, n: int, m: int) -> list[float]:
    band = [0.0] * (LDAB_SP * n)
    for j in range(n):
        i1 = max(0, j - m)
        for i in range(i1, j + 1):
            k = i - j + m
            band[col_major_index(k, j, LDAB_SP)] = a[col_major_index(i, j, lda)]
    return band


def default_compare_flags(routine: str, arity: int) -> list[bool]:
    if routine in COMPARE_OVERRIDES:
        compare_set = COMPARE_OVERRIDES[routine]
        return [index in compare_set for index in range(arity)]
    return [True] * arity


def make_case(name: str, args_in_snapshot: list, args_out_values: list, compare_flags: list[bool]) -> tuple[OracleCase, list[ArgSpec]]:
    args_in = [to_py_value(clone_value(arg)) for arg in args_in_snapshot]
    args_out = [to_py_value(arg) for arg in args_out_values]
    specs = [ArgSpec(f"arg{idx + 1}", arg_kind(arg), compare_flags[idx]) for idx, arg in enumerate(args_out_values)]
    return OracleCase(name=name, args_in=args_in, args_out=args_out), specs


def snapshot_args(args: list) -> list:
    return [clone_value(arg) for arg in args]


def sg_cases_for(lib, routine: str) -> tuple[list[OracleCase], list[ArgSpec]]:
    cases: list[OracleCase] = []
    specs: list[ArgSpec] | None = None
    for kase in range(1, 15):
        a_values, n_value = dense_matrix_case(lib, "sgexx", kase)
        x = xexact(n_value)
        lda = c_int_scalar(LDA_DENSE)
        n = c_int_scalar(n_value)
        if routine == "sgefa":
            args = [c_float_array(a_values), lda, n, c_int_array([0] * n_value), c_int_scalar(0)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "sgeco":
            args = [c_float_array(a_values), lda, n, c_int_array([0] * n_value), c_float_scalar(0.0), c_float_array([0.0] * n_value)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "sgesl":
            fact_a = c_float_array(a_values)
            ipvt = c_int_array([0] * n_value)
            info = c_int_scalar(0)
            call_subroutine(lib, "sgefa", [fact_a, c_int_scalar(LDA_DENSE), c_int_scalar(n_value), ipvt, info])
            if info.value != 0:
                continue
            b0 = c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x))
            args0 = [clone_value(fact_a), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), clone_value(ipvt), b0, c_int_scalar(0)]
            args0_in = snapshot_args(args0)
            call_subroutine(lib, routine, args0)
            case0, specs = make_case(f"kase_{kase}_job_0", args0_in, args0, default_compare_flags(routine, len(args0)))
            cases.append(case0)
            b1 = c_float_array(dense_transpose_matvec(a_values, LDA_DENSE, n_value, x))
            args1 = [clone_value(fact_a), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), clone_value(ipvt), b1, c_int_scalar(1)]
            args1_in = snapshot_args(args1)
            call_subroutine(lib, routine, args1)
            case1, specs = make_case(f"kase_{kase}_job_1", args1_in, args1, default_compare_flags(routine, len(args1)))
            cases.append(case1)
        elif routine == "sgedi":
            fact_a = c_float_array(a_values)
            ipvt = c_int_array([0] * n_value)
            info = c_int_scalar(0)
            call_subroutine(lib, "sgefa", [fact_a, c_int_scalar(LDA_DENSE), c_int_scalar(n_value), ipvt, info])
            if info.value != 0:
                continue
            args = [clone_value(fact_a), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), clone_value(ipvt), c_float_array([0.0, 0.0]), c_float_array([0.0] * n_value), c_int_scalar(11)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine in {"sgbfa", "sgbco", "sgbsl", "sgbdi"}:
            ml, mu = sg_band_shape(a_values, LDA_DENSE, n_value)
            band_values = sg_pack_band(a_values, LDA_DENSE, n_value, ml, mu)
            if routine == "sgbfa":
                args = [c_float_array(band_values), c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), c_int_array([0] * n_value), c_int_scalar(0)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sgbco":
                args = [c_float_array(band_values), c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), c_int_array([0] * n_value), c_float_scalar(0.0), c_float_array([0.0] * n_value)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sgbsl":
                abd = c_float_array(band_values)
                ipvt = c_int_array([0] * n_value)
                info = c_int_scalar(0)
                call_subroutine(lib, "sgbfa", [abd, c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), ipvt, info])
                if info.value != 0:
                    continue
                args0 = [clone_value(abd), c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), clone_value(ipvt), c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x)), c_int_scalar(0)]
                args0_in = snapshot_args(args0)
                call_subroutine(lib, routine, args0)
                case0, specs = make_case(f"kase_{kase}_job_0", args0_in, args0, default_compare_flags(routine, len(args0)))
                cases.append(case0)
                args1 = [clone_value(abd), c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), clone_value(ipvt), c_float_array(dense_transpose_matvec(a_values, LDA_DENSE, n_value, x)), c_int_scalar(1)]
                args1_in = snapshot_args(args1)
                call_subroutine(lib, routine, args1)
                case1, specs = make_case(f"kase_{kase}_job_1", args1_in, args1, default_compare_flags(routine, len(args1)))
                cases.append(case1)
            elif routine == "sgbdi":
                abd = c_float_array(band_values)
                ipvt = c_int_array([0] * n_value)
                info = c_int_scalar(0)
                call_subroutine(lib, "sgbfa", [abd, c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), ipvt, info])
                if info.value != 0:
                    continue
                args = [clone_value(abd), c_int_scalar(LDAB_SG), c_int_scalar(n_value), c_int_scalar(ml), c_int_scalar(mu), clone_value(ipvt), c_float_array([0.0, 0.0])]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
    if specs is None:
        raise RuntimeError(f"No oracle cases generated for {routine}")
    return cases, specs


def sp_cases_for(lib, routine: str) -> tuple[list[OracleCase], list[ArgSpec]]:
    cases: list[OracleCase] = []
    specs: list[ArgSpec] | None = None
    for kase in range(1, 12):
        a_values, n_value = dense_matrix_case(lib, "spoxx", kase)
        x = xexact(n_value)
        if routine == "spofa":
            args = [c_float_array(a_values), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), c_int_scalar(0)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "spoco":
            args = [c_float_array(a_values), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), c_float_scalar(0.0), c_float_array([0.0] * n_value), c_int_scalar(0)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "sposl":
            fact = c_float_array(a_values)
            info = c_int_scalar(0)
            call_subroutine(lib, "spofa", [fact, c_int_scalar(LDA_DENSE), c_int_scalar(n_value), info])
            if info.value != 0:
                continue
            args = [clone_value(fact), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x))]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "spodi":
            fact = c_float_array(a_values)
            info = c_int_scalar(0)
            call_subroutine(lib, "spofa", [fact, c_int_scalar(LDA_DENSE), c_int_scalar(n_value), info])
            if info.value != 0:
                continue
            args = [clone_value(fact), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), c_float_array([0.0, 0.0]), c_int_scalar(11)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine in {"sppfa", "sppco", "sppsl", "sppdi"}:
            packed = pack_upper(a_values, LDA_DENSE, n_value)
            if routine == "sppfa":
                args = [c_float_array(packed), c_int_scalar(n_value), c_int_scalar(0)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sppco":
                args = [c_float_array(packed), c_int_scalar(n_value), c_float_scalar(0.0), c_float_array([0.0] * n_value), c_int_scalar(0)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sppsl":
                fact = c_float_array(packed)
                info = c_int_scalar(0)
                call_subroutine(lib, "sppfa", [fact, c_int_scalar(n_value), info])
                if info.value != 0:
                    continue
                args = [clone_value(fact), c_int_scalar(n_value), c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x))]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sppdi":
                fact = c_float_array(packed)
                info = c_int_scalar(0)
                call_subroutine(lib, "sppfa", [fact, c_int_scalar(n_value), info])
                if info.value != 0:
                    continue
                args = [clone_value(fact), c_int_scalar(n_value), c_float_array([0.0, 0.0]), c_int_scalar(11)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
        elif routine in {"spbfa", "spbco", "spbsl", "spbdi"}:
            m = sp_band_width(a_values, LDA_DENSE, n_value)
            band = sp_pack_band(a_values, LDA_DENSE, n_value, m)
            if routine == "spbfa":
                args = [c_float_array(band), c_int_scalar(LDAB_SP), c_int_scalar(n_value), c_int_scalar(m), c_int_scalar(0)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "spbco":
                args = [c_float_array(band), c_int_scalar(LDAB_SP), c_int_scalar(n_value), c_int_scalar(m), c_float_scalar(0.0), c_float_array([0.0] * n_value), c_int_scalar(0)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "spbsl":
                fact = c_float_array(band)
                info = c_int_scalar(0)
                call_subroutine(lib, "spbfa", [fact, c_int_scalar(LDAB_SP), c_int_scalar(n_value), c_int_scalar(m), info])
                if info.value != 0:
                    continue
                args = [clone_value(fact), c_int_scalar(LDAB_SP), c_int_scalar(n_value), c_int_scalar(m), c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x))]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "spbdi":
                fact = c_float_array(band)
                info = c_int_scalar(0)
                call_subroutine(lib, "spbfa", [fact, c_int_scalar(LDAB_SP), c_int_scalar(n_value), c_int_scalar(m), info])
                if info.value != 0:
                    continue
                args = [clone_value(fact), c_int_scalar(LDAB_SP), c_int_scalar(n_value), c_int_scalar(m), c_float_array([0.0, 0.0])]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
    if specs is None:
        raise RuntimeError(f"No oracle cases generated for {routine}")
    return cases, specs


def ss_cases_for(lib, routine: str) -> tuple[list[OracleCase], list[ArgSpec]]:
    cases: list[OracleCase] = []
    specs: list[ArgSpec] | None = None
    for kase in range(1, 17):
        a_values, n_value = dense_matrix_case(lib, "ssixx", kase)
        x = xexact(n_value)
        if routine == "ssifa":
            args = [c_float_array(a_values), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), c_int_array([0] * n_value), c_int_scalar(0)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "ssico":
            args = [c_float_array(a_values), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), c_int_array([0] * n_value), c_float_scalar(0.0), c_float_array([0.0] * n_value)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "ssisl":
            fact = c_float_array(a_values)
            kpvt = c_int_array([0] * n_value)
            rcond = c_float_scalar(0.0)
            z = c_float_array([0.0] * n_value)
            call_subroutine(lib, "ssico", [fact, c_int_scalar(LDA_DENSE), c_int_scalar(n_value), kpvt, rcond, z])
            if abs(rcond.value) <= 0.0:
                continue
            args = [clone_value(fact), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), clone_value(kpvt), c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x))]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine == "ssidi":
            fact = c_float_array(a_values)
            kpvt = c_int_array([0] * n_value)
            rcond = c_float_scalar(0.0)
            z = c_float_array([0.0] * n_value)
            call_subroutine(lib, "ssico", [fact, c_int_scalar(LDA_DENSE), c_int_scalar(n_value), kpvt, rcond, z])
            job = 111 if rcond.value > 0.0 else 110
            args = [clone_value(fact), c_int_scalar(LDA_DENSE), c_int_scalar(n_value), clone_value(kpvt), c_float_array([0.0, 0.0]), c_int_array([0, 0, 0]), c_float_array([0.0] * n_value), c_int_scalar(job)]
            args_in = snapshot_args(args)
            call_subroutine(lib, routine, args)
            case, specs = make_case(f"kase_{kase}_job_{job}", args_in, args, default_compare_flags(routine, len(args)))
            cases.append(case)
        elif routine in {"sspfa", "sspco", "sspsl", "sspdi"}:
            packed = pack_upper(a_values, LDA_DENSE, n_value)
            if routine == "sspfa":
                args = [c_float_array(packed), c_int_scalar(n_value), c_int_array([0] * n_value), c_int_scalar(0)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sspco":
                args = [c_float_array(packed), c_int_scalar(n_value), c_int_array([0] * n_value), c_float_scalar(0.0), c_float_array([0.0] * n_value)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sspsl":
                fact = c_float_array(packed)
                kpvt = c_int_array([0] * n_value)
                rcond = c_float_scalar(0.0)
                z = c_float_array([0.0] * n_value)
                call_subroutine(lib, "sspco", [fact, c_int_scalar(n_value), kpvt, rcond, z])
                if abs(rcond.value) <= 0.0:
                    continue
                args = [clone_value(fact), c_int_scalar(n_value), clone_value(kpvt), c_float_array(dense_matvec(a_values, LDA_DENSE, n_value, x))]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
            elif routine == "sspdi":
                fact = c_float_array(packed)
                kpvt = c_int_array([0] * n_value)
                rcond = c_float_scalar(0.0)
                z = c_float_array([0.0] * n_value)
                call_subroutine(lib, "sspco", [fact, c_int_scalar(n_value), kpvt, rcond, z])
                job = 111 if rcond.value > 0.0 else 110
                args = [clone_value(fact), c_int_scalar(n_value), clone_value(kpvt), c_float_array([0.0, 0.0]), c_int_array([0, 0, 0]), c_float_array([0.0] * n_value), c_int_scalar(job)]
                args_in = snapshot_args(args)
                call_subroutine(lib, routine, args)
                case, specs = make_case(f"kase_{kase}_job_{job}", args_in, args, default_compare_flags(routine, len(args)))
                cases.append(case)
    if specs is None:
        raise RuntimeError(f"No oracle cases generated for {routine}")
    return cases, specs


def cases_for_routine(lib, routine: str) -> tuple[list[OracleCase], list[ArgSpec]]:
    family = family_for_routine(routine)
    if family == "sg":
        return sg_cases_for(lib, routine)
    if family == "sp":
        return sp_cases_for(lib, routine)
    if family == "ss":
        return ss_cases_for(lib, routine)
    raise ValueError(family)


def rust_float(value: float) -> str:
    if math.isnan(value):
        return "f32::NAN"
    if math.isinf(value):
        return "f32::INFINITY" if value > 0 else "f32::NEG_INFINITY"
    return f"{value:.9e}_f32"


def rust_int(value: int) -> str:
    return str(int(value))


def rust_literal(kind: str, value) -> str:
    if kind == "f32_scalar":
        return rust_float(value)
    if kind == "i32_scalar":
        return rust_int(value)
    if kind == "f32_array":
        return f"vec![{', '.join(rust_float(v) for v in value)}]"
    if kind == "i32_array":
        return f"vec![{', '.join(rust_int(v) for v in value)}]"
    raise ValueError(kind)


def serialize_oracle(cases: list[OracleCase], specs: list[ArgSpec]) -> dict:
    return {
        "args": [spec.__dict__ for spec in specs],
        "cases": [
            {
                "name": case.name,
                "args_in": case.args_in,
                "args_out": case.args_out,
            }
            for case in cases
        ],
    }


def runner_source(routine: str, cases: list[OracleCase], specs: list[ArgSpec]) -> str:
    lines = [
        '#[path = "../workspace/solution.rs"]',
        'mod solution;',
        '',
        'fn approx_eq(a: f32, b: f32) -> bool {',
        f'    (a - b).abs() <= {FLOAT_TOL:.8e}_f32',
        '}',
        '',
        'fn check_f32_slice(name: &str, got: &[f32], expected: &[f32]) -> Result<(), String> {',
        '    if got.len() != expected.len() {',
        '        return Err(format!("{} length mismatch: {} != {}", name, got.len(), expected.len()));',
        '    }',
        '    for (index, (g, e)) in got.iter().zip(expected.iter()).enumerate() {',
        '        if !approx_eq(*g, *e) {',
        '            return Err(format!("{}[{}] mismatch: got={} expected={}", name, index, g, e));',
        '        }',
        '    }',
        '    Ok(())',
        '}',
        '',
        'fn check_i32_slice(name: &str, got: &[i32], expected: &[i32]) -> Result<(), String> {',
        '    if got != expected {',
        '        return Err(format!("{} mismatch: got={:?} expected={:?}", name, got, expected));',
        '    }',
        '    Ok(())',
        '}',
        '',
        'fn check_f32(name: &str, got: f32, expected: f32) -> Result<(), String> {',
        '    if !approx_eq(got, expected) {',
        '        return Err(format!("{} mismatch: got={} expected={}", name, got, expected));',
        '    }',
        '    Ok(())',
        '}',
        '',
        'fn check_i32(name: &str, got: i32, expected: i32) -> Result<(), String> {',
        '    if got != expected {',
        '        return Err(format!("{} mismatch: got={} expected={}", name, got, expected));',
        '    }',
        '    Ok(())',
        '}',
        '',
        'fn main() {',
    ]

    for case in cases:
        lines.append(f'    {{ // {case.name}')
        for index, spec in enumerate(specs):
            lines.append(f'        let mut arg{index + 1} = {rust_literal(spec.kind, case.args_in[index])};')
            if spec.compare:
                lines.append(f'        let expected_arg{index + 1} = {rust_literal(spec.kind, case.args_out[index])};')
        args_call = ', '.join(
            f'&mut arg{index + 1}' for index in range(len(specs))
        )
        lines.append(f'        solution::{VISIBLE_ROUTINE_NAME}({args_call});')
        for index, spec in enumerate(specs):
            if not spec.compare:
                continue
            name = f"{case.name}:{spec.name}"
            if spec.kind == "f32_array":
                lines.append(f'        if let Err(message) = check_f32_slice("{name}", &arg{index + 1}, &expected_arg{index + 1}) {{ panic!("{{}}", message); }}')
            elif spec.kind == "i32_array":
                lines.append(f'        if let Err(message) = check_i32_slice("{name}", &arg{index + 1}, &expected_arg{index + 1}) {{ panic!("{{}}", message); }}')
            elif spec.kind == "f32_scalar":
                lines.append(f'        if let Err(message) = check_f32("{name}", arg{index + 1}, expected_arg{index + 1}) {{ panic!("{{}}", message); }}')
            elif spec.kind == "i32_scalar":
                lines.append(f'        if let Err(message) = check_i32("{name}", arg{index + 1}, expected_arg{index + 1}) {{ panic!("{{}}", message); }}')
        lines.append('    }')
    lines.extend([
        '    println!("PASS");',
        '}',
        '',
    ])
    return "\n".join(lines)


def verify_script_source() -> str:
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
"""


def write_task_verification(routine: str, cases: list[OracleCase], specs: list[ArgSpec]) -> None:
    task_dir = TASK_GROUP_DIR / f"linpack-{routine}"
    verification_dir = task_dir / "verification"
    verification_dir.mkdir(parents=True, exist_ok=True)
    (verification_dir / "oracle.json").write_text(json.dumps(serialize_oracle(cases, specs), indent=2) + "\n")
    (verification_dir / "test_runner.rs").write_text(runner_source(routine, cases, specs))
    verify_path = verification_dir / "verify_solution.sh"
    verify_path.write_text(verify_script_source())
    verify_path.chmod(0o755)


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="abc-runner-phase1-oracle-") as temp_dir_str:
        temp_dir = Path(temp_dir_str)
        libs = {
            family: ct.CDLL(str(build_family_library(temp_dir, family)))
            for family in ("sg", "sp", "ss")
        }
        for routine in PHASE1_ROUTINES:
            lib = libs[family_for_routine(routine)]
            cases, specs = cases_for_routine(lib, routine)
            write_task_verification(routine, cases, specs)
            print(f"Populated verification for linpack-{routine} ({len(cases)} cases)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
