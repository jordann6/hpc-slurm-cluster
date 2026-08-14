/*
 * 2D heat equation by Jacobi iteration with 1D row decomposition.
 *
 * This is a real stencil code rather than an MPI hello-world, because the
 * thing worth demonstrating is halo exchange: every iteration each rank has
 * to trade its boundary rows with its neighbours before it can compute. That
 * communication pattern is what makes interconnect latency show up in wall
 * clock time, and it is why the same binary run over EFA and over ENA
 * produces different numbers.
 *
 * Build:  mpicc -O3 -o heat2d heat2d.c -lm
 * Run:    srun ./heat2d <grid> <iterations>
 */

#include <math.h>
#include <mpi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define IDX(i, j, ncols) ((i) * (ncols) + (j))

int main(int argc, char **argv) {
	MPI_Init(&argc, &argv);

	int rank, nranks;
	MPI_Comm_rank(MPI_COMM_WORLD, &rank);
	MPI_Comm_size(MPI_COMM_WORLD, &nranks);

	int n = (argc > 1) ? atoi(argv[1]) : 4096;
	int iters = (argc > 2) ? atoi(argv[2]) : 500;

	if (n % nranks != 0) {
		if (rank == 0) {
			fprintf(stderr, "grid %d must divide evenly by %d ranks\n", n, nranks);
		}
		MPI_Abort(MPI_COMM_WORLD, 1);
	}

	/* Each rank owns a horizontal slab, plus one ghost row above and below
	 * to hold the neighbour's boundary values. */
	int local_rows = n / nranks;
	int rows_with_halo = local_rows + 2;

	double *cur = calloc((size_t)rows_with_halo * n, sizeof(double));
	double *next = calloc((size_t)rows_with_halo * n, sizeof(double));
	if (!cur || !next) {
		fprintf(stderr, "rank %d: allocation failed\n", rank);
		MPI_Abort(MPI_COMM_WORLD, 2);
	}

	/* Hot top edge on rank 0, everything else cold. */
	if (rank == 0) {
		for (int j = 0; j < n; j++) {
			cur[IDX(1, j, n)] = 100.0;
			next[IDX(1, j, n)] = 100.0;
		}
	}

	int above = (rank == 0) ? MPI_PROC_NULL : rank - 1;
	int below = (rank == nranks - 1) ? MPI_PROC_NULL : rank + 1;

	MPI_Barrier(MPI_COMM_WORLD);
	double t0 = MPI_Wtime();
	double comm_time = 0.0;

	for (int it = 0; it < iters; it++) {
		double c0 = MPI_Wtime();

		/* Halo exchange. Sendrecv rather than separate Send/Recv: with
		 * blocking sends in lockstep, every rank would post its send at the
		 * same moment and deadlock once the message exceeds the eager
		 * threshold and the transport stops buffering. */
		MPI_Sendrecv(&cur[IDX(1, 0, n)], n, MPI_DOUBLE, above, 0,
		             &cur[IDX(local_rows + 1, 0, n)], n, MPI_DOUBLE, below, 0,
		             MPI_COMM_WORLD, MPI_STATUS_IGNORE);

		MPI_Sendrecv(&cur[IDX(local_rows, 0, n)], n, MPI_DOUBLE, below, 1,
		             &cur[IDX(0, 0, n)], n, MPI_DOUBLE, above, 1,
		             MPI_COMM_WORLD, MPI_STATUS_IGNORE);

		comm_time += MPI_Wtime() - c0;

		for (int i = 1; i <= local_rows; i++) {
			for (int j = 1; j < n - 1; j++) {
				next[IDX(i, j, n)] = 0.25 * (cur[IDX(i - 1, j, n)] +
				                             cur[IDX(i + 1, j, n)] +
				                             cur[IDX(i, j - 1, n)] +
				                             cur[IDX(i, j + 1, n)]);
			}
		}

		/* Re-pin the boundary condition; the stencil would otherwise diffuse
		 * it away and the answer would drift toward zero everywhere. */
		if (rank == 0) {
			for (int j = 0; j < n; j++) {
				next[IDX(1, j, n)] = 100.0;
			}
		}

		double *swap = cur;
		cur = next;
		next = swap;
	}

	double elapsed = MPI_Wtime() - t0;

	/* Sum of the field, used purely as a correctness check: the same grid and
	 * iteration count must produce the same total on any rank count. */
	double local_sum = 0.0;
	for (int i = 1; i <= local_rows; i++) {
		for (int j = 0; j < n; j++) {
			local_sum += cur[IDX(i, j, n)];
		}
	}

	double total_sum = 0.0, max_comm = 0.0;
	MPI_Reduce(&local_sum, &total_sum, 1, MPI_DOUBLE, MPI_SUM, 0, MPI_COMM_WORLD);
	MPI_Reduce(&comm_time, &max_comm, 1, MPI_DOUBLE, MPI_MAX, 0, MPI_COMM_WORLD);

	if (rank == 0) {
		printf("ranks=%d grid=%d iters=%d\n", nranks, n, iters);
		printf("wall_seconds=%.3f\n", elapsed);
		printf("max_comm_seconds=%.3f\n", max_comm);
		printf("comm_fraction=%.1f%%\n", 100.0 * max_comm / elapsed);
		printf("checksum=%.6e\n", total_sum);
		/* The interesting number. On a slow interconnect this climbs and the
		 * cluster stops scaling; that is the whole argument for EFA. */
	}

	free(cur);
	free(next);
	MPI_Finalize();
	return 0;
}
