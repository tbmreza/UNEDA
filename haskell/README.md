# UNEDA core in Haskell

A faithful port of the UNEDA core, checked case by case against the C
reference build. Plan and milestones: `../Docs/haskell-rewrite-plan.md`.

| Package | What |
|---|---|
| `uneda-core` | The pure port. No C, no IO. |
| `uneda-oracle` | Test suite only: FFI bindings to `../build/libuneda.a` and QuickCheck properties that require identical return codes and bit-identical numbers from both implementations. |

Status: **M0, M1 and M2 done.**

| Module | Ports | C origin |
|---|---|---|
| `Uneda.Types` | limits, tolerances, return codes | DTLparameters.h, TCL.h, DTL.h |
| `Uneda.Tree` | PS flat/tree frame creation | DTLframe.c, TCLframe.c |
| `Uneda.Index` | load-time pre-order check, A1/A2/B1/B2 index maps | TCLframe.c `init_global_tree`, `tree_end` |
| `Uneda.PBase` | P base: statements, box, midpoint box, consistency, local/global hull and mhull, with C rollback semantics | TCLpbase.c `load_P` stages 1-2, TCLpframe.c |

## Running

Needs [stack](https://docs.haskellstack.org) (the resolver pins GHC 9.6.6) and
`libgmp-dev`.

```bash
make build/libuneda.a
```

```bash
cd haskell && stack test uneda-core
```

```bash
cd haskell && UNEDA_DIFF_TESTS=50000 stack test uneda-oracle
```

`UNEDA_DIFF_TESTS` is the number of cases per property (default 2000). CI
runs 50,000. 200,000 per property takes about 45 s locally.

## How the differential tests work

- **M1 flat frames:** random consequence counts, including every error path.
  Checks the create and load return codes, plus `TCL_get_real_index` and
  `TCL_get_tot_index` over the whole index range.
- **M1 tree frames:** random event/decision trees in pre-order, plus
  mutations: wrong node counts, relabelled nodes, and retyped nodes,
  biased towards intermediate nodes. Checks the same things as for flat
  frames.
- **M2 P base:** random sequences of `DTL_set_P_box`, `DTL_set_P_mbox` and
  `DTL_add_P_statement` around a hidden probability point. Every operation's
  return code must match. Afterwards, the local and global hulls from
  `DTL_get_P_hull` must be equal with `==` (bit-identical, not
  within a tolerance). Some boxes are built so that a sibling group sums to
  exactly 1 ± d, with d straddling the `EPS` (1e-8) and `EPS100` (1e-6)
  tolerances.

The suite was validated by injecting faults into the port. Each of these
made it fail:
- a floating-point reordering that is algebraically equal but rounds
  differently;
- the wrong tolerance;
- removing a C rollback quirk;
- accepting decision nodes directly under decision nodes.

The oracle disables the FP traps that `DTL_init` enables (they are
per-thread and the GHC runtime must not run with them). This affects
crash behaviour only, not results.

## C behaviours found while porting (kept, faithfully)

- `TCL_set_P_box` failing on an inconsistent box leaves the base with **no
  box**, not the previous one (TCLpframe.c:422).
- The pre-order numbering of a tree is checked only when the frame is
  **loaded** (`tree_end`), not when it is created.
- A single real child under an event node is accepted, unless it is the
  alternative's last node. Only then does `TCL_create_tree_frame`'s
  `max_next` check reject it.
- Too few alternatives give `-91` (TOO_FEW_ALTS) for flat frames but `-98`
  (INPUT_ERROR) for tree frames.

Inputs where the C result is undefined or depends on history are not
generated, and the port gives a defined answer instead:
- Cyclic user trees: C recurses forever. The port returns DTL_TREE_ERROR.
- Unvisited node numbers: C reads stale values from static arrays that are
  never cleared, so earlier frames affect the result.
- `n_terms > 2`: the arrays overflow in `load_PV_stmt`.
