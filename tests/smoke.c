/*
 *   UNEDA smoke test
 *
 *   A small, end-to-end check of the public DTL API that should stay valid for
 *   the lifetime of the project (including across a reimplementation of the
 *   core): it only uses documented API calls and only asserts numbers that can
 *   be derived by hand from expected-utility theory.
 *
 *   Scenarios
 *     1. Flat PS frame, precise input   -> exact expected values, delta rule
 *     2. Flat PS frame, interval input  -> EV hull (min/max) from LP extremes
 *     3. Flat DM frame, 2 criteria      -> weighted multi-criteria EV
 *     4. Lifecycle                      -> init/exit with no leaks or errors
 *
 *   Exit code 0 = pass, 1 = at least one check failed.
 *   Build & run:  make smoke
 */

#include <stdio.h>
#include <math.h>
#include <string.h>
#include "DTL.h"

#define TOL 1.0E-6

static int n_checks = 0, n_fail = 0;

static void check_rc(const char *what, rcode rc) {
	n_checks++;
	if (rc != DTL_OK) {
		n_fail++;
		printf("FAIL  %-44s rc=%d (%s)\n", what, rc, DTL_get_errtxt(rc));
		}
	}

static void check_eq(const char *what, double got, double want) {
	n_checks++;
	if (fabs(got - want) > TOL) {
		n_fail++;
		printf("FAIL  %-44s got %.9f want %.9f\n", what, got, want);
		}
	else
		printf("ok    %-44s %.6f\n", what, got);
	}

static void check_le(const char *what, double lo, double x, double hi) {
	n_checks++;
	if (x < lo - TOL || x > hi + TOL) {
		n_fail++;
		printf("FAIL  %-44s %.9f not in [%.9f, %.9f]\n", what, x, lo, hi);
		}
	else
		printf("ok    %-44s %.6f in [%.6f, %.6f]\n", what, x, lo, hi);
	}

/* Large API matrices: keep off the stack */
static h_matrix plo, pup, vlo, vup;
static h_vector wlo, wup;
static e_matrix er;

static void clear_boxes(void) {
	memset(plo, 0, sizeof(plo)); memset(pup, 0, sizeof(pup));
	memset(vlo, 0, sizeof(vlo)); memset(vup, 0, sizeof(vup));
	}

static void set_p(int a, int c, double lo, double up) { plo[a][c] = lo; pup[a][c] = up; }
static void set_v(int a, int c, double lo, double up) { vlo[a][c] = lo; vup[a][c] = up; }

static double ev(int crit, int method, int ai, int aj, int row) {
	char what[64];
	sprintf(what, "evaluate crit=%d m=%d A%d/A%d", crit, method, ai, aj);
	check_rc(what, DTL_evaluate_frame(crit, method, ai, aj, er));
	return er[row][0];
	}

/* 1. Flat PS frame, precise probabilities and values.
 *    A1: p=(0.3,0.7)     v=(1.0,0.2)      EV = 0.30+0.14      = 0.44
 *    A2: p=(0.5,0.5)     v=(0.6,0.4)      EV = 0.30+0.20      = 0.50
 *    A3: p=(.2,.3,.5)    v=(0.0,0.5,0.9)  EV = 0.00+0.15+0.45 = 0.60
 *    Delta(A3,A1) = 0.16 */
static void scenario_precise(void) {
	int n_cons[MAX_ALTS+1] = {0, 2, 2, 3};
	printf("-- 1. PS flat frame, precise input\n");
	check_rc("new PS flat frame", DTL_new_PS_flat_frame(1, 3, n_cons));
	check_rc("load frame", DTL_load_frame(1));
	clear_boxes();
	set_p(1,1,.3,.3); set_p(1,2,.7,.7);
	set_p(2,1,.5,.5); set_p(2,2,.5,.5);
	set_p(3,1,.2,.2); set_p(3,2,.3,.3); set_p(3,3,.5,.5);
	set_v(1,1,1.,1.); set_v(1,2,.2,.2);
	set_v(2,1,.6,.6); set_v(2,2,.4,.4);
	set_v(3,1,0.,0.); set_v(3,2,.5,.5); set_v(3,3,.9,.9);
	check_rc("set P box", DTL_set_P_box(1, plo, pup));
	check_rc("set V box", DTL_set_V_box(1, vlo, vup));
	check_eq("psi A1 mid", ev(1, E_PSI, 1, 0, E_MID), 0.44);
	check_eq("psi A2 mid", ev(1, E_PSI, 2, 0, E_MID), 0.50);
	check_eq("psi A3 mid", ev(1, E_PSI, 3, 0, E_MID), 0.60);
	check_eq("psi A3 min (precise => min=mid)", er[E_MIN][0], 0.60);
	check_eq("psi A3 max (precise => max=mid)", er[E_MAX][0], 0.60);
	check_eq("delta A3-A1 mid", ev(1, E_DELTA, 3, 1, E_MID), 0.16);
	check_eq("delta A1-A3 mid (antisymmetric)", ev(1, E_DELTA, 1, 3, E_MID), -0.16);
	check_eq("number of alternatives", DTL_nbr_of_alts(), 3);
	check_rc("unload frame", DTL_unload_frame());
	check_rc("dispose frame", DTL_dispose_frame(1));
	}

/* 2. Flat PS frame, interval input.
 *    A1: p1 in [.2,.4], p2 in [.6,.8], v1 in [.8,1], v2 in [0,.2]
 *        min EV: v at lower bounds, minimise .8 p1     -> p1=.2: 0.16
 *        max EV: v at upper bounds, maximise p1+.2 p2  -> p1=.4: 0.40+0.12 = 0.52
 *    A2: precise p=(.5,.5), v=(.5,.5) -> 0.50 */
static void scenario_interval(void) {
	int n_cons[MAX_ALTS+1] = {0, 2, 2};
	double lo, mid, hi;
	printf("-- 2. PS flat frame, interval input\n");
	check_rc("new PS flat frame", DTL_new_PS_flat_frame(2, 2, n_cons));
	check_rc("load frame", DTL_load_frame(2));
	clear_boxes();
	set_p(1,1,.2,.4); set_p(1,2,.6,.8);
	set_p(2,1,.5,.5); set_p(2,2,.5,.5);
	set_v(1,1,.8,1.); set_v(1,2,0.,.2);
	set_v(2,1,.5,.5); set_v(2,2,.5,.5);
	check_rc("set P box", DTL_set_P_box(1, plo, pup));
	check_rc("set V box", DTL_set_V_box(1, vlo, vup));
	mid = ev(1, E_PSI, 1, 0, E_MID);
	lo = er[E_MIN][0]; hi = er[E_MAX][0];
	check_eq("psi A1 min", lo, 0.16);
	check_eq("psi A1 max", hi, 0.52);
	check_le("psi A1 mid within hull", lo, mid, hi);
	check_eq("psi A2 mid", ev(1, E_PSI, 2, 0, E_MID), 0.50);
	/* Delta hull: [0.16-0.50, 0.52-0.50] */
	ev(1, E_DELTA, 1, 2, E_MID);
	check_eq("delta A1-A2 min", er[E_MIN][0], -0.34);
	check_eq("delta A1-A2 max", er[E_MAX][0], 0.02);
	check_rc("unload frame", DTL_unload_frame());
	check_rc("dispose frame", DTL_dispose_frame(2));
	}

/* 3. Flat DM frame, 2 criteria, precise weights w=(0.6,0.4).
 *    crit1: A1=0.9 A2=0.3   crit2: A1=0.2 A2=0.8
 *    MC EV: A1 = .54+.08 = 0.62, A2 = .18+.32 = 0.50 */
static void scenario_multicrit(void) {
	printf("-- 3. DM flat frame, two criteria\n");
	check_rc("new DM flat frame", DTL_new_DM_flat_frame(3, 2, 2));
	check_rc("load frame", DTL_load_frame(3));
	check_eq("number of criteria", DTL_nbr_of_crit(), 2);
	memset(wlo, 0, sizeof(wlo)); memset(wup, 0, sizeof(wup));
	wlo[1] = wup[1] = 0.6; wlo[2] = wup[2] = 0.4;
	check_rc("set W box", DTL_set_W_box(wlo, wup));
	clear_boxes();
	set_v(1,1,.9,.9); set_v(2,1,.3,.3);
	check_rc("set V box crit 1", DTL_set_V_box(1, vlo, vup));
	clear_boxes();
	set_v(1,1,.2,.2); set_v(2,1,.8,.8);
	check_rc("set V box crit 2", DTL_set_V_box(2, vlo, vup));
	check_eq("crit 1 psi A1", ev(1, E_PSI, 1, 0, E_MID), 0.90);
	check_eq("crit 2 psi A2", ev(2, E_PSI, 2, 0, E_MID), 0.80);
	check_eq("MC psi A1", ev(0, E_PSI, 1, 0, E_MID), 0.62);
	check_eq("MC psi A2", ev(0, E_PSI, 2, 0, E_MID), 0.50);
	check_eq("MC delta A1-A2", ev(0, E_DELTA, 1, 2, E_MID), 0.12);
	check_rc("unload frame", DTL_unload_frame());
	check_rc("dispose frame", DTL_dispose_frame(3));
	}

int main(void) {
	char rel[80];
	rcode rc;

	check_rc("DTL_init", DTL_init());
	DTL_get_release(rel, sizeof(rel));
	printf("UNEDA release: %s\n", rel);

	scenario_precise();
	scenario_interval();
	scenario_multicrit();

	printf("-- 4. Lifecycle\n");
	rc = DTL_exit();
	n_checks++;
	if (rc != DTL_OK) {
		n_fail++;
		printf("FAIL  DTL_exit rc=%d (leak or trace entries)\n", rc);
		}
	else
		printf("ok    DTL_exit clean\n");

	printf("\n%d checks, %d failed: %s\n", n_checks, n_fail, n_fail ? "SMOKE FAILED" : "SMOKE PASSED");
	return n_fail ? 1 : 0;
	}
