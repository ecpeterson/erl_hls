# Compiler regressions and CI

After installing the [toolchain prerequisites](toolchain.md), run complete routine CI coverage locally from the repository root:

```sh
python3 tools/check.py /path/to/xls
```

The command runs source contracts, formatting, Dialyzer and package boundaries; EUnit and installed compiler/bundle checks; all routine DSLX/JIT/RTL feature cases; differential compiler checks; VPI, debug and formal checks; and both closed/ingress mixed-topology placements. It uses installed local tools, never a remote host. CI invokes these same `quality`, `test` and `topology` recipes, with its existing change-based feature selection and per-placement jobs. Linux jobs fetch RTL packages from the signed Ubuntu Noble archives. If index refresh or package download fails, the installer retries through the kernel.org Ubuntu mirror with the same suites, components and signing key. Each source gets up to one minute for indexes and two minutes for packages. EUnit remains a useful quick iteration, but is not compiler qualification. Tool versions still matter: local success with another XLS build does not establish success with CI's pinned Linux build.

Checks run serially and stop on failure. A unique `_build/checks/` directory holds `regression.json`, per-command logs and timing records for each group, plus generated simulation/source-map/feature inputs. Commands inherit the existing executor's process-group timeouts; they do not impose a total memory limit. Keep memory-intensive work serial and use a host memory guard when needed. Missing local tools reject before compilation. `--stage DIR` selects an explicit output root; each selected group directory must be fresh. There is no silent reuse of a previous success.

```sh
python3 tools/check.py /path/to/xls --dry-run # list the exact commands without writes
python3 tools/check.py --group quality       # no XLS needed
python3 tools/check.py /path/to/xls --group test
python3 tools/check.py /path/to/xls --group topology
```

Use `--base REV` for the source-contract comparison. CI's `--cases-json` only narrows compiler feature cases; packaging, differential, transport and debug checks still run. The default includes every routine feature, even those unrelated to the current diff. Local-only experiments remain available through the narrower feature runner:

```sh
python3 tools/run_regression.py /path/to/xls --cases comparisons helpers
python3 tools/run_regression.py /path/to/xls --changed-since origin/main --dry-run
python3 tools/run_regression.py /path/to/xls --changed-since origin/main
```

When selected cases need Erlang fixtures, the runner compiles them once before executing the cases serially. Fixture writers still produce DSLX and BEAM-derived expectations. The shared external executor handles commands, process-group timeouts and per-step diagnostics; case recipes specify conversions, schedules, simulations, expected compiler diagnostics and SAT checks. An expected rejection must fail with its specified diagnostic: a crash or unrelated tool error is not a passing negative test.

Without a stage argument, each case creates a fresh run directory below its inventory's `_build/` directory. An explicit stage is used directly for one case, or contains one subdirectory per case when several are selected. Each selected case directory must be absent or empty. Fresh directories prevent stale generated files from satisfying a later check and retain failed runs for inspection. The existing `tools/test_*.sh XLS_ROOT [STAGE]` entry points delegate to the same runner. Use `--list` for the inventory and `--all` for every case, including explicitly local-only cases. This feature runner alone does not replace the complete `tools/check.py` qualification.

Add a localized regression by keeping its Erlang fixture/oracle writer, defining a case in `tools/regression_cases.py` with the shared execution primitives, and recording its name, default stage, CI group and exact fixture dependencies in `tools/regression_inventory.json`. Do not copy a shell pipeline or add another CI command. A dependency may narrow selection only when every affected case is listed; shared compiler inputs and unknown paths require full coverage.

## Selection and retained diagnostics

Draft pull requests skip automatic jobs. Mark a PR **Ready for review** to start CI, Fabric's software tier and Source quality on the current revision. Subsequent pushes run those checks while the PR is ready. Converting it back to draft supersedes in-flight automatic runs through the existing PR concurrency groups. Manual runs from the Actions tab are available in either state.

Pull requests compare their checked-out integration tree with the target branch. Pushes to `main` compare with the preceding commit. Markdown and rendered documentation alone skip compilation and RTL jobs after an exact-input qualification record is found; a missing record reruns every routine case. Source-contract and Dialyzer checks still run. The local runner and CI use the same inventory to select cases for known fixture changes. Shared sources, dependencies, workflows, unknown paths and unavailable history select every routine case. Local-only cases remain outside routine CI. Independent checks within a selected CI job still run.

Successful CI runs retain a small qualification record keyed by all tracked non-documentation content, including tests, dependency pins and workflows. An exact match skips repeated integration jobs on report-only follow-ups. Failed or cancelled runs cannot create that record. Missing or evicted records simply cause testing again. GitHub's branch cache isolation applies; a PR record does not qualify a later `main` build.

Manual workflow dispatch always runs tests. The selector's Git-history tests cover renames, deletions, executable prose and input changes. Save important measurements outside CI; its artifacts are disposable diagnostics.

Successful jobs upload no artifacts by default. Failures retain diagnostics for two days; manual dispatch can request them with **diagnostics**. Failed regression records and their failing step logs take precedence over completed steps. Each bundle contains at most 4 MiB of file data: up to 256 files, 256 KiB each. Large logs retain their tails; oversized structured files and generated Yosys netlists are omitted, with omissions listed in the bundle index. Job summaries report compressed upload sizes. Compiler caches and successful-input qualification records are unaffected.

## XLS selector and state-update checks

`python3 tools/run_regression.py /path/to/xls --cases selection_equivalence state_updates` runs the generic XLS witnesses promoted from the early fabric experiments. `selection_equivalence` compares indexed, direct one-hot and early-valid selectors at 19 and 22 inputs. Its four combinational SAT miters quantify over all pending masks, 32-bit cursors and payload bits, including the empty-grant `values[0]` result. The grant producer establishes the at-most-one-hot precondition; this does not establish equivalence for arbitrary multi-hot selectors or prove a whole controller. The trust boundary is the selected DSLX converter, optimizer, RTL generator and Yosys SAT interpretation of the generated circuits.

`state_updates` simulates six 32-bit rows written with eight-bit values using the selected XLS optimizer and two-stage code generation. The finite witness checks 8,192 replies: all three-bit index/eight-bit value pairs, repeated-row hazards, output stalls and a drained reset. Reads at indices 6 and 7 clamp to the last row; writes at those indices leave state unchanged. The runner requires the final completion message and retains the optimized IR, RTL and simulation logs. It does not select a historical optimizer patch or pipeline.

The state case also writes `state_updates.census.json`. Run `python3 tools/xls_ir_census.py optimized.ir --include '^proc_name$' --output census.json` for an independent report. The diagnostic counts selected procs' state-read identities, operation nodes and access-result bits in the current line-oriented XLS IR format; it does not parse a complete IR grammar or estimate area, timing or profitability. Counts are retained evidence, never a pass/fail cost threshold. `python3 tools/test_xls_ir_census.py` checks nested type accounting and state-read deduplication.
