# Plan: rewriting the UNEDA core in Haskell

Status: approved direction (decisions in §6). **M0, M1, M2 done**
(2026-11-28): see `haskell/README.md`. M1/M2 pass 200,000 differential cases
per property with identical return codes and bit-identical hulls. Baseline: UNEDA 7.21.1 (C),
built by the root `Makefile`, guarded by `tests/smoke.c`.

## 1. What "core" means here

The survey of the C sources (about 14k non-comment lines) shows a clear core:

| Layer | Lines | Role |
|---|---|---|
| TCL | 2.8k | numerical kernel: trees, P/V bases, hulls, mass points, EV optimisation, moments |
| DTL | 8.9k | public API, frames, multi-criteria, belief mass, tornado, dominance, autoscale, file IO, logging |
| CAR | 1.1k | ranking-to-interval generators on top of DTL |
| SML | 1.1k | API wrapper for stakeholders; **compiled out by default** (`noC_SML`, `DTL.h`) |

Key facts that shape the plan:

- **There is no LP solver.** TCL rejects statements with more than one term
  (`TCLpbase.c:466`, `TCLvbase.c:156`). Every hull and optimum is closed-form
  or greedy over the tree (`calc_tree_hull`, `eval_P1_max/min`). That makes
  the core small and well suited to pure functions.
- **Results are deterministic.** The core has no randomness, so the C library
  can act as an exact oracle for differential testing.
- **State is global and one-at-a-time.** There is one "loaded" frame, one
  TCL-attached criterion, process-global index maps (`t2f`, `at2f`, and
  others) rebuilt on attach, and file-static hull arrays. In Haskell these
  become immutable per-frame derived data.
- **Runtime machinery a port does not need:** setjmp/longjmp asserts, the
  `_smx_*` busy semaphore, FP traps plus a SIGFPE handler (the code depends on
  guarded divisions trapping; see the clang note in the `Makefile`), and the
  eval cache. Replace them with total functions, `Either`, and laziness.

**Phase 1 scope (the rewrite proper), about 1.6k C lines:**
TCLframe, TCLpbase, TCLwarp, TCLvbase, TCLevalp, TCLevaluate, plus
`evaluate_frame` and `evaluate_frameset` from DTLeval.c and the API surface
that creates and fills PS/DM/PM frames.

## 2. Strategy: same ABI, differential oracle, port faithfully first

1. **Keep the C ABI as the contract.** The Haskell library exports the
   `DTL_*` Phase-1 subset with `foreign export ccall`, using the same
   signatures and return codes as `DTL_source/DTL.h`. Then `tests/smoke.c`
   (unchanged) and existing C, C#, Java or Python callers link against either
   implementation (`make smoke UNEDA_LIB=hs`).
2. **Use the C library as the oracle.** A QuickCheck harness generates random
   valid frames (trees, interval boxes, midpoints, weights), runs them through
   the C build via `foreign import` and through the pure Haskell API, and
   compares every output (hulls, mass points, EV triples, error codes) within
   `1e-9`. This is the main correctness mechanism; the smoke test is the floor.
3. **Port faithfully, then make it idiomatic.** Milestone code mirrors the C
   algorithms, including summation order, tolerances (`EPS 1e-8`,
   `EPS100 1e-6`, `DTL_EPS 1e-5`) and the `TDL_COMPAT` warp limits (12
   dimensions, cutoff at 8). Each function cites its C origin (`-- C:
   TCLpbase.c:198`). Refactor only once the differential suite is green.
4. **Strangler order.** Work bottom-up through TCL. Each milestone is useful
   and testable alone because it is compared against the matching C call.

## 3. Haskell architecture

```
uneda-core/                 pure library, no IO
  Uneda.Types               Frame, Alt, Node, Interval, Stmt, DtlError (mirrors rcodes)
  Uneda.Tree                tree validation (TCLframe), pre-order invariants
  Uneda.Index               per-frame index maps (replace global t2f/at2f/...)
  Uneda.PBase               consistency, local/global hull, mhull     (TCLpbase)
  Uneda.Warp                N_DoF mass point + vertex warp            (TCLwarp)
  Uneda.VBase               V hull, V mass point                      (TCLvbase)
  Uneda.Optimise            greedy EV min/max over trees              (TCLevalp)
  Uneda.Eval                Omega/Psi/Delta/Gamma/Digamma             (TCLevaluate)
  Uneda.MultiCrit           weight tree composition, stand-ins        (DTLeval)
uneda-capi/                 FFI shim: IORef'd "loaded frame" state machine,
                            hsc2hs for h_matrix/e_matrix layouts, rcode mapping,
                            hs_init in DTL_init / hs_exit in DTL_exit
uneda-oracle/               foreign import of build/libuneda.a + QuickCheck generators
```

Design rules:

- **Frames are values.** `addPStatement :: Crit -> Stmt -> Frame -> Either
  DtlError Frame` replaces the load-and-rollback logic in TCLpframe.c.
  Derived data (index maps, hulls, mass points) sits in lazy record fields, so
  the eval cache comes for free.
- **Storage:** unboxed `Data.Vector.Unboxed` indexed per alternative, sized to
  the actual frame rather than `MAX_*`. `MAX_*` limits are enforced only in
  the C shim, which keeps ABI parity.
- **Numerics:** use `Double` throughout (not `Rational`), so results can match
  the C within ulps. Port every guarded division as an explicit branch.
- **Errors:** `DtlError` is a sum type with a total `toRcode` function. The
  shim reproduces `DTL_BUSY`, `DTL_FRAME_NOT_LOADED` and similar state errors.
- **Sorting:** the greedy optimiser's ties don't change the EV, so a stable
  sort is fine. The `DTL_EPS` bubble sort for rankings (Phase 2) must be
  ported exactly, because rank output depends on it.

## 4. Milestones

Each milestone is done when its differential properties pass 10k cases in CI
and the C smoke test still passes. Use the default `MAX_*` configuration only;
BIGFOOT is out of scope for now.

| # | Deliverable | Acceptance |
|---|---|---|
| M0 | stack project (`stack.yaml` pinned to a Stackage LTS), CI job, oracle linking `build/libuneda.a` | the oracle can call `DTL_init`/`DTL_exit` from Haskell |
| M1 | `Types`, `Tree`, `Index` | tree validation error codes match `DTL_new_PS_tree_frame` on random (including invalid) trees |
| M2 | `PBase`: consistency + hull + mhull | `DTL_get_P_hull` (local and global) matches; consistent/inconsistent verdicts match `DTL_set_P_box` |
| M3 | `Warp`: mass point | `mid` from `DTL_get_P_hull` matches for 1–30 siblings, including the 8–12 cutoff band (**highest risk**) |
| M4 | `VBase` | `DTL_get_V_hull` matches |
| M5 | `Optimise` + `Eval`, PS frames | `DTL_evaluate_frame` matches for all four rules on flat and tree frames |
| M6 | `MultiCrit`: PM/DM frames, W base, stand-ins for empty criteria | `DTL_evaluate_frame(crit=0, ...)` matches |
| M7 | `uneda-capi` shim | **`tests/smoke.c` passes unchanged against the Haskell library**; it also passes the C smoke test under ASan with the Haskell lib |
| M8 | idiomatic refactor + benchmarks (criterion) | still green; within 3x of C on 100-alternative frames |

**Phase 2** (separate plan once M7 lands): NEMO moments (TCLmoments), B-normal
belief mass and support (DTLbnormal: A&S approximations, Owen's T), compare,
rank, daisy and pie, security level, and `.dmc` read/write. Each gets the same
oracle treatment.

**Phase 3:** tornado, dominance, autoscale (DURENO-I), CAR generators, and SML
if needed.

## 5. Risks and mitigations

- **Vertex warp (TCLwarp.c)** is the least documented, most intricate
  algorithm (recursion over hyper-pyramid vertices, phased in from 8 to 12
  siblings). Mitigation: port it literally, then add exhaustive differential
  tests at each dimension and keep fixtures captured from the C build.
- **Floating-point drift** from a different summation order. Mitigation: keep
  the C order during the faithful phase, use a `1e-9` tolerance, and treat
  any real divergence as a bug in one of the two implementations.
- **ABI layout.** `h_matrix`/`e_matrix` sizes depend on `MAX_*` and BIGFOOT.
  Mitigation: generate the layouts with hsc2hs from `DTLparameters.h`. Only
  the default configuration is built for now; BIGFOOT can be added later as a
  second shim build.
- **GHC runtime inside foreign hosts** (JVM/.NET callers, threads, signals).
  Mitigation: `hs_init` and `hs_exit` in `DTL_init`/`DTL_exit`, a
  non-threaded RTS by default, and no RTS signal handlers (`-rtsopts=none`,
  `--install-signal-handlers=no`).
- **Silent semantic drift in the C reference itself.** Mitigation: the smoke
  test's hand-derived expectations are independent of both implementations.

## 6. Decisions (maintainer, 2026-11-28)

1. **Keep the C ABI:** yes. M7 is a production shim that existing apps link
   against, not a test-only one.
2. **Toolchain:** stack, with a resolver pinned to a Stackage LTS in
   `stack.yaml`.
3. **BIGFOOT (3000 alternatives):** not yet. Target the default `MAX_*`
   configuration only, and keep sizes data-driven inside the pure core so
   that adding BIGFOOT later only touches the shim.
4. **The C core stays maintained** alongside the Haskell version as the
   reference oracle, so the C build, `tests/smoke.c`, and its CI stay in
   place indefinitely.
