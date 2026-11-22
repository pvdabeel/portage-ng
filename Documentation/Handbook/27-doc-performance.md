# Performance and Profiling

portage-ng loads on the order of **32,000 ebuilds** into memory and reasons
about their dependencies with **formal proof search**. That combination is
easy to make slow: naive parsing, interpreted queries, imperative
undo stacks, exponential backtracking, and repeated failed branches can each
dominate runtime on their own. The design question is not “which single trick
wins?” but **how we stack complementary strategies** so the whole pipeline
stays responsive.

The answer is **the five pillars of portage-ng performance**: compiled
knowledge (qcompiled cache), compile-time query expansion, persistent AVL
structures for proof state, prescient proving that avoids redundant work, and
incremental learning that narrows the search after failures. Together they
explain why the tree can load with sub-second queries and why a full prove
across all packages can finish in under a minute on a strong multi-core
machine—while leaving room for profiling and targeted optimization.

This chapter walks those pillars in order, then covers **instrumentation**
(the sampler), **bulk testing**, and a **pm-bench performance comparison**
across emerge, pkgcore, Paludis, and portage-ng IPC.


## Pillar 1: Compiled knowledge (qcompiled `.qlf` files)

The Portage tree is **not** parsed from scratch on every startup. During
`--sync`, metadata is read and the knowledge base is written in a form that
SWI-Prolog can **qcompile** into a binary load unit—`Knowledge/kb.qlf` (source
facts live in `Knowledge/kb.raw`). The next time the application starts, it
loads that **binary** representation instead of re-parsing large textual
artifacts.

That is the **largest single speedup** in the system: startup drops from
**tens of seconds** of parsing and assertion to **under a second** for the
compiled cache, after which reasoning works directly over in-memory facts.
Everything else in this chapter assumes that this first pillar is in place;
without it, no amount of clever proving would feel fast enough.

**Companion caches.**  `Knowledge/profile.qlf` (profile tree data, built by
`--sync`) and `Knowledge/preference.qlf` (materialized preference state after
`preference:init/0`, built on first startup and invalidated by `--sync` or input
changes) further reduce startup work.  After `kb.qlf` loads, `knowledgebase:load/0`
also primes the (entry, key) JIT index on `cache:entry_metadata/4` in a
background thread.  Start-up waits for that thread before the first request, and
`preference:init/0` waits for it before a rebuild, so no query overlaps the index
build: a query that does makes SWI-Prolog build a second index of its own, which
costs seconds and about 75 MB on a full tree.

**Compiled modules.**  The application's own source files are cached the same
way: `Source/loader.pl` compiles each one to a `.qlf` file under `Build/qlf/` on
its first load and loads that file afterwards.  Loading the standalone modules
drops from about 0.77 s to about 0.25 s.  See "Compiled module cache" in
[Chapter 4: Architecture](04-doc-architecture.md) for when files are recompiled
and when the cache is off.


## Pillar 2: Goal expansion macros

High-level queries in the knowledge layer are written for clarity; at
**compile time** they are rewritten into **direct cache access**, so the
runtime path never pays for meta-interpretation over generic search.

A module-local `query:goal_expansion/2` hook in
`Source/Knowledge/query.pl` performs this rewrite (deliberately *not*
`user:goal_expansion/2`, so only code compiled inside the `query` module
is affected — portage-ng#59).  It expands `search(Query, Repo://Id)`
goals at compile time: `compile_query_list/3` / `compile_query_compound/3`
translate each query term into direct indexed cache lookups such as
`cache:ordered_entry/5` conjunctions.

The expanded code calls the indexed predicate **directly**. SWI-Prolog’s
**first-argument indexing** on `cache:entry/5` (and related entry predicates)
makes those lookups **O(1) amortized** in typical use: the prover’s inner loop
sees plain deterministic cache reads, not a slow interpretive layer.

For how the knowledge base and query surface fit together, see
[Chapter 6: Knowledge Base and Cache](06-doc-knowledgebase.md).


## Pillar 3: Persistent AVL trees

Proof search maintains large associative structures—proof literals, models,
constraints, triggers—using **`library(assoc)` AVL trees**. Lookups and
updates are **O(log n)**; for about **32,000** entries that is on the order
of **fifteen comparisons** per operation, which is cheap enough to live in
the inner loop of dependency proving.

The deeper win is **persistence**: AVL trees in Prolog are **immutable
structures** threaded through the search. **Backtracking** automatically
restores the previous tree without hand-written save/restore stacks or
explicit undo logs—the kind of machinery imperative resolvers often maintain
by hand. That keeps the prover’s control flow simple while remaining safe
under deep choicepoints.

**Practical caveat:** Proof and Model AVLs still **grow with proof size**.
Algorithms should avoid **full traversals** when a more local structure
suffices; the Triggers AVL (see the next pillar) exists partly so reverse
lookups do not devolve into scanning the entire proof tree. That trade-off
shows up again in practice when proof trees grow large.


## Pillar 4: Prescient proving (avoiding backtracking)

Naive proof search can exhibit **O(2ⁿ)** behaviour in the worst case: each
wrong choice is explored and then undone by backtracking. portage-ng pushes
hard in the other direction by **merging proof context** when the same
literal is encountered again with **refined constraints**—via mechanisms such
as **feature term unification**—so the system does not blindly re-prove from scratch
every time the dependency graph revisits a head under slightly different
assumptions.

In practice, for most real packages, that style of **prescient** handling
yields **O(n) amortized** proof steps rather than exponential churn. The
**Triggers AVL** complements this: it supports **efficient identification of
affected heads** when something downstream changes, instead of linear scans
over the whole proof.

The sampler’s **`ctx_union` sampling** (documented later in this chapter)
exists precisely to spot **hot merge paths**—a sign that context merging is
working harder than it should and that some literals may still be reproved
more often than necessary.


## Pillar 5: Incremental learning (avoiding repeated failures)

When a proof attempt fails, portage-ng does not always forget what went
wrong. **Learned constraints** from failed branches can **persist across
reprove retries**, **narrowing domains** so the same conflict is not hit twice
the same way. Together with a **reject set** that records candidates already
ruled out, the prover avoids thrashing on the same dead ends.

That closes the loop with [Chapter 8: The Prover](08-doc-prover.md): reprove
and learning are part of the same story as performance. If retries explode
without narrowing behaviour improving, runtime suffers.


## Sampler module

The sampler (`Source/Application/Performance/sampler.pl`) is the main place
to **measure** whether the pillars above are behaving as intended in
production-like runs.

### Hook performance

```prolog
sampler:phase_walltime(-T)
```

Captures a wall-clock snapshot.  The pipeline takes three snapshots —
before resolving, between resolving and ordering, and after ordering.

```prolog
sampler:phase_record(T0, T1, T2)
```

Computes and records the per-phase deltas (resolve ms, order ms) from
the three snapshots for later retrieval.

### Test statistics

```prolog
resolver:test_stats(Repository)
resolver:test_stats_pkgs(Repository, PackageList)
```

Run the resolver across all packages (or a specific list) in a repository
and collect aggregate statistics:

- Totals: entries processed, proved, failed
- Share of entries with domain assumptions and with cycle breaks
  (as percentages)
- Failure and assumption-type breakdowns
- Slowest entries and packages

### Feature term unification sampling

The sampler tracks feature term unification operations to identify hot paths in
context merging. Excessive merges can indicate redundant re-proving.


## Bulk testing workflow

The standard performance testing workflow uses the `--shell` here-doc
pattern:

```bash
./Source/Application/Wrapper/portage-ng-dev --mode standalone --shell --timeout 60 <<'PL'
resolver:test_stats(portage).
halt.
PL
```

For specific packages:

```bash
./Source/Application/Wrapper/portage-ng-dev --mode standalone --shell <<'PL'
resolver:test_stats_pkgs(portage, ['kde-apps'-'kde-apps-meta']).
halt.
PL
```


## Performance comparison: package managers (pm-bench)

The numbers below are **process wall-clock** times for a cold
`--pretend` / resolve-only invocation of each tool — how long it takes
to produce a merge plan, not how long builds take.  They were measured
on `vm-linux.local` with `Source/Application/Wrapper/pm-bench` against
an identical Portage tree, VDB, and `/etc/portage` for every engine.

The measurement dates from November 2026: a 32-core x86-64 Linux
machine, the Portage tree of 20 November 2026 (19,473 packages), 666
installed packages, SWI-Prolog 11.1.0, Portage 3.0.83, pkgcore 0.12.50
and Paludis 3.0.0.  Every package was run once per tool, one run at a
time, with a limit of 120 seconds per run.  emerge, pmerge and cave
were measured in one pass over the tree, the two IPC tools in a pass of
their own afterwards, on the same machine with nothing else running.

| **Tool** | **Invocation** |
| :--- | :--- |
| emerge | `emerge -vp <pkg>` |
| pmerge | `pmerge -vp <pkg>` (pkgcore) |
| cave | `cave resolve --lazy <pkg>` (Paludis) |
| ng-ipc | `portage-ng-dev --mode ipc --pretend <pkg>` (SWI-Prolog client: loads only `ipclient.pl`, not the application) |
| ng-ipc-cpp | `ipcclient --mode ipc --pretend <pkg>` (native C++ client, no SWI-Prolog) |

portage-ng IPC uses a **warm daemon** (knowledge base already loaded);
the timed sample is client connect + prove + print.  Standalone
portage-ng (full process boot + `kb.qlf` load each time) is much slower
and is not included in this table.

The two IPC rows differ only in the client program.  Both send the same
request to the same daemon and print the same plan (see
[Chapter 15](15-doc-cli.md), "IPC").


### Packages where emerge produced a plan

**16,355** packages where `emerge -vp` exited 0 (an actual plan).
Median speedup is `emerge_median / tool_median`; total speedup is
`emerge_total / tool_total`.  Total is the sum of per-package wall
times (serial equivalent).

| **Tool** | **Median** | **Average** | **Total** | **Median speedup** | **Total speedup** |
| :--- | ---: | ---: | ---: | ---: | ---: |
| emerge | 941 ms | 1,031 ms | 4.69 hours | 1.0× | 1.0× |
| cave | 521 ms | 1,852 ms | 8.41 hours | 1.8× | 0.6× |
| pmerge | 265 ms | 316 ms | 1.44 hours | 3.6× | 3.3× |
| ng-ipc | 39 ms | 58 ms | 15.8 minutes | **24.1×** | **17.8×** |
| ng-ipc-cpp | 11 ms | 31 ms | 8.4 minutes | **85.5×** | **33.3×** |

The C++ IPC client is about **27 ms** faster than the SWI `ipclient`
for every package (same daemon; the gap is client process boot).  Both
IPC tools finished every package in this set with exit code 0; pmerge
exited non-zero for 80 of them and cave for 2,577.  Cave's average and
total are inflated by the time limit: 162 of its runs in this set were
stopped after 120 seconds.

The previous measurement on this machine (August 2026, SWI-Prolog 10,
16,313 packages, before the IPC clients and the daemon request path
were reworked) gave a median of 82 ms and a total of 32.4 minutes for
ng-ipc, and 55 ms and 25.0 minutes for ng-ipc-cpp.


### All packages in the tree

Across all **19,473** packages of the tree (including those where
emerge exited non-zero):

| **Tool** | **Median** | **Average** | **Total** | **Median speedup** |
| :--- | ---: | ---: | ---: | ---: |
| emerge | 946 ms | 1,108 ms | 5.99 hours | 1.0× |
| cave | 540 ms | 2,373 ms | 12.83 hours | 1.8× |
| pmerge | 269 ms | 322 ms | 1.74 hours | 3.5× |
| ng-ipc | 42 ms | 84 ms | 27.1 minutes | **22.5×** |
| ng-ipc-cpp | 14 ms | 56 ms | 18.3 minutes | **67.6×** |

Both IPC tools ended every one of the 19,473 requests with exit code 0.
emerge exited non-zero for 3,118 packages, pmerge for 2,272 and cave
for 5,121, of which 271 were stopped by the time limit.

The average is well above the median for both IPC tools because a few
very large packages take seconds: the slowest 5% of the packages
account for a third of the ng-ipc total and almost half of the
ng-ipc-cpp total.  The slowest request of either tool took 3.9 seconds
(`kde-apps/kde-apps-meta`, a plan of about 2,000 actions).


### IPC clients on Apple Silicon

Both IPC tools were run once over the whole tree (19,461 packages, one
sample per package) on `macbook-pro.local` (arm64 macOS) against one
warm daemon, at commit `fa2cfbbe`.  Every request ended with exit code
0.  No other package manager was measured on this machine, and because
the machines differ these numbers cannot be compared with the tables
above.

| **Tool** | **Median** | **Average** | **Total** |
| :--- | ---: | ---: | ---: |
| ng-ipc | 55 ms | 111 ms | 36.0 minutes |
| ng-ipc-cpp | 22 ms | 77 ms | 24.9 minutes |

The gap between the two is the time the client program needs to start:
the SWI-Prolog client has to start `swipl` and load two libraries, the
native client only the system C library.  The time the daemon spends
proving and printing is the same for both, so the gap is about 30 ms
whatever the size of the package.  For the median package that is more
than half of the total time; for a package that takes seconds to prove
it does not matter.


### Why portage-ng IPC is faster

The gap is not primarily “Prolog vs Python.”  It comes from
architectural differences that compound across thousands of packages:

| **Factor** | **Traditional PMs** | **portage-ng (daemon + IPC)** |
| :--- | :--- | :--- |
| Startup cost | Interpreter + imports + metadata load each invoke | KB loaded once in the daemon; thin client (~3–30 ms) |
| Graph construction | Build full graph, then check for conflicts | Single-pass proof — no separate graph phase |
| Conflict recovery | Discard / restart large parts of the search | Retry the affected subtree with learned constraints |
| Repeated queries | Each pretend starts cold | In-memory facts persist across IPC requests |
| Parallelism | Sequential graph walk | Ordering pass identifies parallel waves |

The largest single factor for interactive use is the **resident
daemon** plus **qcompiled cache** (Pillar 1): once loaded, ebuilds are
indexed Prolog facts and queries hit first-argument indexing directly.
The second factor is **single-pass proving** (Pillar 4): for over 99%
of packages, portage-ng needs no backtracking at all.
