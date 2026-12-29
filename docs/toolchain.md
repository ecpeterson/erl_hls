# Standalone compiler toolchain

Use OTP 28 and rebar3 3.24 to build and package the compiler:

```sh
rebar3 release -n erl_hls
_build/default/rel/erl_hls/bin/hlsc --help
_build/default/rel/erl_hls/bin/hlsc emit apps/erl_hls/src/examples/regsvc/regsvc.erl --output /path/to/fresh-bundle
```

Move the whole `_build/default/rel/erl_hls/` directory to install it elsewhere with a compatible OTP runtime. The command uses packaged BEAM files, headers and support libraries; it needs neither rebar, Python nor this checkout at runtime. It does not start the compiler application, the `hls_runtime` application or a distributed Erlang node. Runtime BEAM files remain available on the code path because source types can use pure runtime-owned providers such as `hls_gs:from()`; loading those value/codec callbacks does not start `hls_runtime_sup` or another service. Rebar's standard `compile`, `eunit`, `dialyzer` and `release` commands remain the development interface; there is no custom provider or dependency-bootstrap script.

`hlsc emit SOURCE --output DIRECTORY` lowers one supported `hls_gs` or `hls_statem` actor through `hls_compile:actor/3` and the `xls_parse:to_artifact/2` path. It writes annotated `actor.x`, its `actor.x.json` runtime failure-codebook sidecar and a source bundle. Fabric placement, gateways, shared execution and application presets belong to downstream frontends.

Options take separate arguments:

- Repeat `-I DIRECTORY` for include paths, `-D NAME` or `-D 'NAME=TERM'` for macros, and `--dslx-path DIRECTORY` for application DSLX imports. Quote Erlang literal macro values for your shell.
- `--source-options FILE` reads one trusted Erlang list of [source options](source-context.md), including feature toggles. Its options precede command-line includes/macros; paths are relative to the invoking working directory, not the options file. The installed compiler's include directory is appended.
- `--frame-payload-words N` selects the ordinary actor payload capacity; see [frame layout](#ordinary-actor-frames).
- `--direct-actor-debug` requests the existing dedicated state-machine observation interface.
- `--pipeline-stages N` selects the optional XLS recipe's positive stage count (default two, unit delay model). This is a scheduling choice, not a target frequency or physical result.

Later scalar options take precedence, including `--output`, `--pipeline-stages`, `--frame-payload-words`, `--source-options` and `--diagnostics`. Flags may repeat. Include/import paths accumulate in command-line order; macros use the last definition of each name, with explicit `-D` overriding options-file defaults. Unknown options and missing values fail. `--diagnostics text|json` selects error output on standard error; the default is text. Owned diagnostics identify their `stage`, stable `code`, human `message` and structured `context`. Source preprocessing errors include each originating file, location, formatter module, raw reason and rendered message. For example, an oversized actor message reports its record, source/include location, actual width and the selected frame-payload limit. `HLS_DEBUG=1` adds the original stack, including as a `stack` field in JSON mode. Unexpected exceptions always expose their original class, reason and stack rather than being relabeled as invalid configuration. Existing output is rejected; later failures preserve partial output.

Compiler and downstream owners raise `hls_diagnostic:raise/4`; a caller can add defaults with `with_context/2`. Specific inner context wins, and the original stack is retained. The helper catches only tagged diagnostics: unrelated errors, throws and exits remain unchanged. JSON preserves numbers and UTF-8 binary text; every proper Erlang list remains an array, so numeric index lists never change schema based on their values. Owners use binaries for textual context; compound Erlang evidence uses explicit representations (`$tuple`, `$map` key/value pairs, `$binary_hex` for non-UTF-8 bytes, and `$term` for runtime-only values). This keeps actor identifiers and non-string map keys distinct from display text.

## Communicating topologies

```sh
_build/default/rel/erl_hls/bin/hlsc topology \
  --config apps/erl_hls/src/examples/telemetry/topology.config --output /tmp/telemetry-build
```

`hls_compile:topology(ConfigOrFilename, Output)` is the equivalent Erlang API. The logical graph remains an application module's `topology/0` callback; the build file names its source closure and dedicated-actor compilation policy:

```erlang
#{sources => [{"calibrator.erl", []}, {"window.erl", []}, {"project_topology.erl", []}],
  topology => project_topology,
  profile => #{name => project_top, channel_depth => 1, actor_egress_depth => burst},
  pipeline_stages => 2}.
```

Sources are `{Filename, SourceOptions}` pairs, ordered with providers/dependencies before consumers. Every actor and the topology module must be declared; source helpers can be resolved through the existing source-closure rules. This is trusted source compilation: it loads modules and executes their topology/type callbacks in the compiler VM, so use a build process, not a running application. It requires no running application processes, fabric configuration or board shell.

Source files, `-I` include directories and optional `dslx_path` directories are relative to the build file; map configurations use the caller's directory. Each source gets its own include/macro/feature options. The compiler's includes are appended. `profile` has the [dedicated topology options](mixed-topologies.md), including optional frame width and direct observation; `pipeline_stages` defaults to two. Later `--config` and `--output` arguments win. Unknown fields, invalid options, missing actor declarations and existing output paths reject.

The command lowers each actor with the topology's derived requirements and emits `topology.x`, `actors/` with annotated actor/helper modules and runtime failure metadata, support libraries and `source-build.json`. Its recipe compiles `Top` to the profile's module name with a unit-delay model and initiation interval one. The bundle is relocatable; the original Erlang project is not required for XLS execution. This schedule is not a physical timing claim. Fabric shared execution, placement and deployment policy remain downstream.

## Ordinary actor frames

`hlsc emit SOURCE --output DIRECTORY --frame-payload-words N` selects the ordinary actor payload capacity in 32-bit words (`1..255`, default `3`). The Erlang API uses `hls_compile:actor(Source, #{frame_payload_words => N}, Output)`. Every declared message must fit; a smaller capacity does not truncate source records. The four-byte header and scalar wire codecs are unchanged. Debug replies, hashes and explicitly sized `axis::FrameN` adapter envelopes have independent widths.

`hls_frame_layout` owns the typed header schema, payload capacity, stream/numeric conversion and canonical padding. `axis::Frame` remains a `FrameN` alias whose capacity comes from the bundle's generated `frame_config.x`. The generated actor checks that imported support matches its selected ABI. Differently sized builds therefore coexist without changing installed compiler libraries. Host consumers must use the matching layout; source identity alone does not identify a frame interface.

## Bundle contract

`hls_artifact_bundle` is the target-owned shared packaging API. Clients emit sources into a fresh directory, call `snapshot/2` for their support trees and `finish/3` with typed compilation units. Planned builds use `finish/4` to retain their exact logical-system, implementation-plan and checked target-projection identities; `finish/3` marks an ordinary bundle `unplanned`. `hls_compile:support/2` supplies this compiler's libraries and additional DSLX import trees with the default frame capacity; `support/3` accepts a checked `hls_frame_layout`. Clients that snapshot libraries directly call `configure_support/2` on the fresh copy before publication. This replaces only the copied frame configuration before hashes are frozen; never reconfigure a published bundle. `support_layout/1` describes the same sources and bundle-relative import directories without copying them. A client chooses its own entry points, roles, schedules and RTL adapters; the compiler does not know fabric builder kinds or deployment policies.

Version 2 of `source-build.json` contains:

| Field | Meaning |
| --- | --- |
| `provenance` | Either exact `unplanned` status or lowercase SHA-256 identities for the logical system, proposed plan and checked target projection |
| `metadata` | Emitter-owned descriptive data, such as `kind`; cannot override schema fields |
| `units` | `role`, `directory`, `source`, `top`, `module`, `output`, `dslx_path`, literal `codegen_flags`, and complete `rtl` paths for each compilation unit |
| `rtl` | Ordered RTL file list per role, derived from units |
| `inputs` | Relative filename and SHA-256 for every emitted/copied input before the manifest is written |
| `eligible`, `native_measured` | Both false; emission grants neither admission nor physical qualification |

Paths stay inside the bundle; each unit has a distinct intermediate directory. Generated outputs appear in RTL lists before they exist. DSLX and RTL support files are copied with their relative hierarchy into `support/`. The bundle can move before external compilation. `request.erl` retains the original source/options for inspection; it is not a portable source-recompilation recipe. Input hashes bind emitted artifacts, not an exhaustive provenance inventory of original Erlang headers or the compiler binary. The manifest and source configuration are trusted local build records, not untrusted execution formats.

## Optional XLS invocation

Consume the manifest from another build system, or invoke the packaged standard-library Python driver:

```sh
_build/default/rel/erl_hls/bin/compile-source-build /path/to/xls /path/to/emitted-bundle
compiled=$(cd /path/to/emitted-bundle/compiled && pwd -P)
```

Add `--dry-run` to print a JSON preview without writing files or starting any XLS process:

```sh
_build/default/rel/erl_hls/bin/compile-source-build --dry-run /path/to/xls /path/to/emitted-bundle
```

The preview verifies frozen input hashes, resolved executable paths and their hashes, standard-library contents, source paths and import directories. It includes every unit's entry point, literal schedule flags and the same argument vectors consumed by execution. Relative arguments, outputs and logs refer to a future private source snapshot, not the caller's working directory. Preview also works after successful or failed compilation. It establishes the command plan, not XLS acceptance, successful scheduling or hardware behavior.

For detached use, copy both packaged `bin/compile-source-build` and `bin/compile_xls.py` into the same directory. The driver may be renamed; its companion must remain `compile_xls.py`. They require Python 3.12+ and XLS's `ir_converter_main`, `opt_main`, `codegen_main` and DSLX standard library, with no Erlang/rebar dependency. Each stage has a 300-second default deadline; `--timeout` changes it, and `--cache` selects a shared stage cache.

Set `HLS_XLS_MEMORY_MIB` to a positive integer to stop an XLS stage when its tool exceeds that many MiB. The executor samples the direct child about every 20 ms, counting resident memory plus swap on Linux or the larger of resident memory and physical footprint on macOS. Short peaks and subprocesses can escape the sample. Concurrent jobs each have their own allowance. A stopped stage leaves the previous release selected. Changing the allowance preserves cached results.

If binary decision diagrams consume too much memory during optimization, try `--skip-bdd` on the same source bundle. This excludes `bdd_cse`, `bdd_simp`, `cond_spec(Bdd)`, `select_lifting` and `collapse_select_chains` from every `opt_main` invocation. Check `--dry-run` for the exact commands. The resulting RTL can be larger, so repeat any hardware measurements. The option preserves the emitter's schedule and selects a distinct build request. Both requests can reuse conversion results.

If XLS spends too long inferring ranges for proc state, `--skip-proc-state-narrow` omits that pass. To skip only the ternary narrowing pass, use `--skip-ternary-narrow` (`narrow(Ternary)`). Either option can be used alone, together or with `--skip-bdd`. Each combination can reuse conversion and has its own build identity. Registers and datapaths can be wider, so rerun simulation and check area and timing before deployment.

Use `--opt-level 1` to try less optimization in a simulation build. The driver accepts levels 1, 2 and 3. Omitting the option leaves the level up to XLS. Each explicit level selects a separate build and can reuse the converted IR. Compare total build time because a smaller optimizer budget can increase work in code generation and simulation.

The driver leaves `source-build.json` and every frozen source input unchanged. It snapshots their relative hierarchy, runs or reuses conversion/optimization/codegen for every unit, then publishes one complete immutable release through the default `SOURCE/compiled` symlink. `--output` selects another managed symlink; the Python `compile_build(...)` API returns the resolved release path. Resolve the symlink once, as above, before consuming several files. The release retains frozen source metadata, inputs, per-unit IR/RTL and `commands.json`, logs, `compiled.json` and a `files.f` per role. Each `files.f` entry is relative to that listing's parent directory; `compiled.json` RTL paths are relative to the release root.

`compiled.json` separates three identities. The build request binds the source-recipe digest, host class, exact XLS tools and standard library, unit commands and RTL inventory without predicting tool output. The product identity binds the exact generated-product inventory. The realized-implementation identity binds that request, product set and source-recipe provenance. None is a timing, semantic-refinement, eligibility or native-measurement claim.

With `--cache`, the executor retains a checked first implementation for each request. A warm hit revalidates the current recipe, tools and standard library, checks the selected implementation receipt and the complete cached release inventory, then copies it into the output-local release namespace without running XLS. Changed bytes, malformed records and links are rejected and retained under damaged names for diagnosis; a request selector cannot substitute another request's implementation. Relocation preserves a hit when every content identity and command is unchanged. This is trusted local reuse under the filesystem/tool trust boundary, not producer authentication or hardware qualification.

Generated DSLX carries readable Erlang origins in a right-hand comment column, including origins in included files and imported source helpers:

```dslx
  let next = value + u32:1;                                                      // @erl "actor.erl":23
```

The XLS executor reads those comments and appends `Erlang source: file:line` to the original diagnostic. No compile-time mapping sidecar is required. A single origin covers the code on that line; lines with several origins use explicit one-based, half-open byte-column ranges and aligned `@erl+` continuation comments. Continuations belong only to the immediately preceding annotated code line; origins never carry into subsequent unannotated code. Filenames use quoted-string escaping and describe the original source tree, without implying that Erlang sources were copied into the bundle. The separate `actor.x.json` runtime failure codebook remains unchanged.

Unmapped support code and diagnostics without a source position retain only the original tool error. Annotations are descriptive generated comments, not protection against deliberate or accidental source edits: transformations must preserve their association with the code. Because they are part of the generated source, annotation changes participate in normal source hashes and compiler cache keys.

A later-unit failure leaves the previous release selected and retains the failed attempt's inputs, commands, logs and partial products. Retrying the same frozen bundle reuses completed stages after checking their hashes; an unchanged successful invocation keeps the same release. `<output>.run.json` beside the symlink records current cache hits and execution costs, separately from the immutable producing evidence. Source-bundle and prepared-flat-directory drivers share the [same stage executor and publication rules](incremental-xls-builds.md). They preserve their emitters' literal schedules and backend policies. The downstream fabric frontend owns its build-profile policy; this executor does not choose or retime a backend.

The relocation tests use real Erlang lowering and mock external executables. They establish packaging/invocation behavior, not hardware semantics; RTL simulation and physical measurement remain separate evidence.

The [telemetry example](../apps/erl_hls/src/examples/telemetry/README.md) shows a complete communicating project built with these APIs: actor sources and shared records, a logical topology, CPU execution, portable source packaging and public-port RTL simulation. It needs no Fabric communication plan or deployed device session.
