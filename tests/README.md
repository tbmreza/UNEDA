# Smoke test

`make smoke` builds the core library (TCL + DTL + SML + CAR) and runs
`tests/smoke.c`, an end-to-end check of the public DTL API.

It is meant to be kept for the lifetime of the project, including across a
reimplementation of the core (e.g. in Haskell behind the same C ABI), so:

- it calls only documented API functions from `DTL_source/DTL.h`;
- every expected number is derived by hand in the comments (expected-utility
  arithmetic and interval-hull extremes), never copied from program output;
- it covers the three layers an app touches first: single-criterion precise
  input, interval input (hull min/max), and multi-criteria weighting, plus a
  clean `DTL_init`/`DTL_exit` lifecycle (no leaks, no trace entries).

Exit status 0 = pass. CI runs it with gcc and clang at -O0/-O2 and under
ASan+UBSan (`.github/workflows/smoke.yml`).

Do not loosen an expectation to make it pass; a change in these numbers is a
change in decision-analytic semantics.
