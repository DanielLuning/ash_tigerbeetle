# ash_tigerbeetle benchmark harness

The harness of design.md section 8. It is a separate Mix project: the library does not
depend on it. Report only, run by hand; no gate.

## Requirements

* Podman with a running machine on macOS (`podman machine start`), or Podman on Linux.
* Postgres, as for the library tests.

Each run starts its own TigerBeetle 0.17.9 replica in a container labelled
`ash-tb-bench=<run id>`, on a new volume, **without `--development`**, so one request takes
8189 events (a `--development` replica takes 253). The container runs with
`--security-opt seccomp=unconfined` (TigerBeetle needs io_uring) and
`--security-opt label=disable` (SELinux in the Podman VM blocks the format).

The preflight needs at least 10 GB free disk and 4 GiB free memory where the containers
run, and stops when two or more other TigerBeetle replicas run. It names them and never
stops them.

## Commands

    cd bench
    mix deps.get
    DEVELOPER_DIR=/nonexistent mix deps.compile tigerbeetlex   # macOS only, once
    mix bench.replica    # start a replica, measure its batch size, remove it
    mix bench.cleanup    # remove what a crashed run left (label ash-tb-bench only)

A run removes its container and volume at the end. After a crash, the next run removes the
leftovers. One run at a time: `bench.lock` holds the OS pid of the live run.

Results go to `bench/results/`, which git ignores.
