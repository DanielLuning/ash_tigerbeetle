# ash_tigerbeetle benchmark harness

The harness measures the added cost of the extension over the same Ash action without
TigerBeetle, as a ratio k to the same TigerBeetle work through the client alone (raw
`create_transfers` at the same N, or the same read). It is a separate Mix project: the
library does not depend on it. Report only, run by hand; no gate.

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
    mix bench.run --smoke   # one smoke case through the whole pipeline
    mix bench.run           # every case, two runs
    mix test                # runner tests (no replica needed)

## How a run measures

Each case has up to three variants: with TigerBeetle, the same action without it, and raw:
the same TigerBeetle requests or read through the client. One warm-up call of each, then
5 rounds of 5 calls of each, alternating, with the order rotated from call to call. Each call runs in a fresh BEAM
process; setup and teardown are not timed. A round's added cost is the median "with" time
minus the median "without" time; k is the median added cost over the median raw time. The
whole run happens twice, and the report says whether the two runs order the cases the
same way.

Each result records the machine, the load, the versions, the measured batch size and the
round trip of one small request. On macOS every request crosses Podman's port forwarder
into the VM, so that round trip is part of each TigerBeetle call. A busy loop runs in the
Podman VM during a run (macOS), and a crashed run's loop is stopped by the next run or by
`mix bench.cleanup`.

A run removes its container and volume at the end. After a crash, the next run removes the
leftovers. One run at a time: `bench.lock` holds the OS pid of the live run.

Results go to `bench/results/`, which git ignores.
