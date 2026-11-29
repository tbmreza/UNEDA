/*
 * Thin C shim over the reference DTL API for the Haskell differential tests.
 *
 * Keeps the large fixed-size API matrices (h_matrix, tt_tree) on the C side
 * and exposes flat arrays, ordered by alternative then node (= B1 order),
 * to Haskell. Always works on user frame number 1, criterion 1 (PS frames).
 */

#include <fenv.h>
#include <string.h>
#include "DTL.h"

/* TCL index helpers (TCLframe.c), valid for the currently attached frame */
int TCL_get_real_index(int alt, int cons);
int TCL_get_tot_index(int alt, int cons);

#define UF 1

static h_matrix lo_m, mid_m, up_m;
static tt_tree xt;
static int created = 0, loaded = 0;

int orc_init(void) {
	int rc = DTL_init();
	/* DTL_init enables FP traps for this thread; the GHC runtime must not
	 * run with them. Results do not depend on the traps. */
	fedisableexcept(FE_ALL_EXCEPT);
	return rc;
}

void orc_cleanup(void) {
	if (loaded)
		DTL_unload_frame();
	if (created)
		DTL_dispose_frame(UF);
	loaded = created = 0;
}

int orc_new_flat(int n_alts, const int *n_cons) {
	int i, rc, nc[MAX_ALTS+2];

	memset(nc, 0, sizeof(nc));
	for (i = 1; i <= n_alts && i <= MAX_ALTS+1; i++)
		nc[i] = n_cons[i-1];
	rc = DTL_new_PS_flat_frame(UF, n_alts, nc);
	if (rc == DTL_OK)
		created = 1;
	return rc;
}

/* Node k (1-based) of alternative i (1-based) is at offs[i-1]+k-1. */
int orc_new_tree(int n_alts, const int *n_nodes, const int *offs,
		const char *types, const int *nexts, const int *downs) {
	int i, k, len, rc, nn[MAX_ALTS+2];

	memset(xt, 0, sizeof(xt));
	memset(nn, 0, sizeof(nn));
	for (i = 1; i <= n_alts && i <= MAX_ALTS; i++) {
		nn[i] = n_nodes[i-1];
		len = offs[i] - offs[i-1];
		for (k = 1; k <= len && k <= MAX_NOPA; k++) {
			xt[i][k].type = types[offs[i-1]+k-1];
			xt[i][k].next = nexts[offs[i-1]+k-1];
			xt[i][k].down = downs[offs[i-1]+k-1];
		}
	}
	rc = DTL_new_PS_tree_frame(UF, n_alts, nn, xt);
	if (rc == DTL_OK)
		created = 1;
	return rc;
}

int orc_load(void) {
	int rc = DTL_load_frame(UF);
	if (rc >= 0)
		loaded = 1;
	return rc;
}

int orc_real_index(int alt, int cons) { return TCL_get_real_index(alt, cons); }
int orc_tot_index(int alt, int cons) { return TCL_get_tot_index(alt, cons); }

static void fill(h_matrix m, int n_alts, const int *tot, const double *v) {
	int i, j, k = 0;
	for (i = 1; i <= n_alts; i++)
		for (j = 1; j <= tot[i-1]; j++)
			m[i][j] = v[k++];
}

static void drain(h_matrix m, int n_alts, const int *tot, double *v) {
	int i, j, k = 0;
	for (i = 1; i <= n_alts; i++)
		for (j = 1; j <= tot[i-1]; j++)
			v[k++] = m[i][j];
}

int orc_set_P_box(int n_alts, const int *tot, const double *lo, const double *up) {
	fill(lo_m, n_alts, tot, lo);
	fill(up_m, n_alts, tot, up);
	return DTL_set_P_box(1, lo_m, up_m);
}

int orc_set_P_mbox(int n_alts, const int *tot, const double *lo, const double *up) {
	fill(lo_m, n_alts, tot, lo);
	fill(up_m, n_alts, tot, up);
	return DTL_set_P_mbox(1, lo_m, up_m);
}

int orc_add_P_stmt(int n_terms, const int *alt, const int *cons, const int *sign,
		double lo, double up) {
	struct user_stmt_rec s;
	int i;

	memset(&s, 0, sizeof(s));
	s.n_terms = n_terms;
	for (i = 0; i < n_terms && i < MAX_TERMS; i++) {
		s.alt[i+1] = alt[i];
		s.cons[i+1] = cons[i];
		s.sign[i+1] = sign[i];
	}
	s.lobo = lo;
	s.upbo = up;
	return DTL_add_P_statement(1, &s);
}

int orc_get_P_hull(int global, int n_alts, const int *tot, double *lo, double *mid, double *up) {
	int rc = DTL_get_P_hull(1, global, lo_m, mid_m, up_m);
	if (rc == DTL_OK) {
		drain(lo_m, n_alts, tot, lo);
		drain(mid_m, n_alts, tot, mid);
		drain(up_m, n_alts, tot, up);
	}
	return rc;
}
