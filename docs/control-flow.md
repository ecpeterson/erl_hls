# Control flow and failures

Supported `case` and `if` expressions try clauses in source order. A catch-all clause is optional. If no clause matches, the selected expression fails with `case_clause` or `if_clause`, respectively. A guarded final variable pattern is still conditional. Supported patterns are integer/Boolean/enum literals, variables, aliases, tuples, homogeneous records, and fixed-array list patterns; guards accept semicolon-separated alternatives, each containing comma-separated Boolean tests from the supported guard subset. Bound Boolean variables and Boolean record fields may also appear directly as guards. Heterogeneous tagged alternatives and general Erlang exceptions remain outside this subset.

An unguarded `case` on two or more distinct integer literals or encoded enum members emits a flat DSLX `match`. An explicit final `_` supplies its default. When the source omits the default, the generated wildcard checks the final literal and reports `case_clause` on a miss. Guards, repeated literals and binding patterns keep their source-ordered tests.

```erlang
-spec nonzero(hls_nums:u32()) -> hls_nums:u32().
nonzero(Value) ->
    if Value =/= 0 -> Value end.
```

The helper succeeds with its argument when nonzero and fails with `if_clause` when zero. It may be called from initializers, callbacks, or other typed local helpers. Names bound in every successful arm may be used after the expression. Names bound in only some arms remain unsafe, even if the expression can also fail.

## List and vector patterns

Values represented by fixed DSLX arrays can be destructured with complete lists (`[A, B, C]`), prefixes (`[Head | _]`), and bound tails (`[Head | Tail]`). These patterns work in callback heads, typed helper heads, `case` clauses, and assignments, including inside tuples and record fields. Nested lists, aliases such as `Whole = [A | Rest = [B, C]]`, and repeated variables retain their Erlang meaning. Assigning to an already-bound variable checks equality and preserves its earlier value.

```erlang
-spec select(hls_vec:vector(hls_nums:u32(), 3)) -> hls_nums:u32().
select([0, Second | _]) -> Second;
select([Head | _]) -> Head.
```

The array length is fixed by the surrounding type. A complete-list pattern checks that exact length; a prefix checks its minimum length. A shorter or longer complete pattern can fail and select a later clause. These checks become constants in hardware; they do not introduce variable-length storage. Elements still have the array's homogeneous type, and bound tails retain their element order. `[]` can appear as a pattern, although the current XLS release cannot carry empty array values.

A bound tail must have a positive compile-time length. An empty or overlong bound-tail projection is rejected by the `hls_patterns::tail` constant assertion, including in an otherwise unselected clause; use `_` when the remainder is discarded. The pinned XLS release also has a [generic type-name mangling defect](../apps/erl_hls/test_data/xls_collection_type_repro.x): bound tails whose element type contains a parameterized struct, such as `APFloat`, currently fail IR parsing. Complete-list and discarded-tail patterns use direct element projections and do not have this generic-helper limitation. Improper-list tails, variable-length lists, and heterogeneous list elements are outside this representation.

Reduction contributions may destructure message fields without losing their message provenance. Destructuring actor data does not make it an admissible source for a contribution or key. Fixed source types determine list-pattern shapes; see [source type discovery](source-context.md#logical-type-shapes).

## Guards and failures

Guard sequences are exception boundaries. A zero divisor rejects the entire sequence, even when the failing expression is the left operand of `orelse`. A later semicolon alternative can still succeed:

```erlang
if
    (X div Y > 0) orelse true -> First;
    X rem Y =:= 0; Y =:= 0 -> Second;
    true -> Third
end
```

With `Y =:= 0`, this selects `Second`. Within a sequence, `andalso` and `orelse` still short-circuit: `Y =:= 0 orelse X div Y > 0` succeeds without selecting the division. In an ordinary body, `(X div Y > 0) orelse true` fails with `badarith` when `Y` is zero. These rules apply to callback heads, `case`, and `if`; they do not make helpers or arbitrary calls legal in guards. Integer operands retain XLS's fixed widths, as described in the [numeric contract](numeric-contract.md).

Expressions and helpers carry their value with a sixteen-bit `hls_failure::Code`. The first selected failure in Erlang evaluation order wins: arguments precede the helper body, a case subject precedes clause selection, and earlier expressions precede later expressions. A failed assignment pattern contributes `MATCH_FAILURE`, including a literal, repeated variable, or list-length mismatch. A failed final clause selection takes precedence over anything in that unselected body. An unselected `case`, `if`, `andalso`, or `orelse` arm contributes no failure. Guard mismatch selects the next clause; failure in a selected body does not.

| Consumer | Failure behavior |
| --- | --- |
| Hardware initializer | Reject compilation through the initializer's constant assertion. |
| Immediate `hls_gs` hardware callback | Preserve prior application state and latch the complete first failure code. Later requests receive that same terminal status without callback execution until reset. |
| Retained-call `hls_gs` callback | Preserve previous application state, latch failure and emit an error for every outstanding call; reject later work until reset. See [retained replies](retained-replies.md#capacity-and-failure). |
| `hls_statem` cast, reduction-completion handler, or entry | Retain the selected failure code. A failed entry preserves incoming data/reduction state and emits no effects, including any computed prefix. |
| Pure reduction combiner | Retain the first missed-clause or body failure as an absorbing reduction result; drain the remaining valid contributions before failing the destination actor. |
| ERTS | Raise the usual Erlang exception. |

GS wire errors retain one payload word. Bit 31 marks terminal actor failure; bit 30 says the low sixteen bits contain the complete finite source code. Terminal runtime faults leave bit 30 clear and carry their runtime reason instead, so source code 17 cannot alias reply-handle exhaustion. Bits 16–29 are zero. Unmarked statuses reject a request without retiring the actor: unknown operation (1), request length (3), or bounded caller fullness (16). A valid operation whose callback clauses do not match is a marked source `function_clause`, not an admission rejection. Request-length rejection preserves state. An `hls_gs` [reply-contract violation](service-contracts.md) reports code 15 after body evaluation and follows the callback-failure state rule. State machines retain the first selected code until reset. Verified actor [debug queries](debug-targets.md) decode its reason and originating Erlang file and line from the generated source map. Neither hardware path reports the unmatched value or an Erlang stack trace. The actor proxy terminates on a marked fault, causing pending synchronous calls to exit; low-level diagnostic decoding may still return the status as data. Expected application rejection remains an ordinary typed reply.

XLS needs a concrete result type even on a failed path. A non-matching final clause therefore supplies an invalid placeholder value and any joined bindings. Its failure code prevents consumers from committing that value. The same rule applies to normalized entry action lists: a missing branch cannot publish its placeholder effects. This is a semantic selection guarantee; it does not imply that unselected combinational circuits stop switching. Explicit `hls_float` operations contribute `BADARITH` for nonfinite operands or results, including overflow. Integer `div` and `rem` contribute `BADARITH` for a zero divisor. Other arithmetic-domain errors, explicit `throw`/`exit`, and general exception catching are not implemented by this carrier.

Run `bash tools/test_patterns.sh XLS_ROOT` for list-pattern and guarded-helper agreement across BEAM, DSLX/JIT, and generated RTL. The actor-debug regression additionally checks included-file assignment, helper-head, and case failure origins through public queries.

Run `bash tools/test_control_failures.sh XLS_ROOT` for BEAM-derived failure/value vectors, DSLX/JIT comparison, constant-initializer rejection, and generated application RTL at three pipeline schedules. `bash tools/test_entry_outcomes.sh XLS_ROOT` exercises dedicated state-machine entries with blocked output and nonexhaustive action choices.

Failure codes use their low four bits for the reason and their upper twelve for an actor-local source-site identity; zero is success. The compiler numbers only sites referenced after lowering, densely from 1, then combines each number with its reason. Unused source positions consume no codes; the 4095-site limit applies to the retained set per actor module, independently of other modules and actor instances. Irrefutable callback heads need no fallthrough error, and literal `consume`/`postpone` conclusions need no failure-site check. The source map assigns deterministic codes to file/line/reason origins, including helpers defined in headers. `case_clause` and `if_clause` identify the expression; a bad match identifies its pattern; an explicit `fail` identifies its returned conclusion; an integer arithmetic failure identifies the operator; a float arithmetic failure identifies the provider call. Unmatched callback groups identify the first clause of that group. Two occurrences with the same file, line, and reason share a code. Codes are local to the artifact and can change when source locations or the retained set change. Lowerers create structured failure references, including fallible provider calls; allocation visits the final module structure without parsing DSLX. BEAM interface extraction records source positions without predicting failure kinds or executing providers. The emitted artifact binds bytes and allocated sites under one digest. Debug builders verify that binding, canonical numbering and source positions before publishing the codebook; build-time catalog construction checks the source interface, while runtime binding checks retained logical identities and the verified RTL manifest without compiler modules. These checks establish consistency inside the trusted build, not authenticity if someone replaces both source and manifests. Trusted downstream composition may retain an owner's codebook while adding wrappers or imports; it must bind the final bytes and imported owner in its build manifest.

Protocol errors without a selected source expression, such as malformed input or an invalid reduction reopen, carry a generic reason without a fabricated file or line. Guard failures remain selection predicates, not latched actor errors. Reduction contribution matching retains the [reduction admission rules](actor-reductions.md); a failed reduction still waits for all valid contributions, without evaluating further combines or running its successful completion callback.

## Resumable bounded queues

`hls_ring:ring(Element, Capacity)` holds circular storage with a cursor. `rewind/1`, `at_end/1`, `current/1`, `replace/2` and `next/1` let an actor supply its own search condition without storing a function. `begin_insert/1` reserves a free slot before the cursor; each `insert_step/2` moves one suffix entry, returning `{false, Ring}`, until a final `{true, Ring}` installs the value. Put each step behind a continuation when movement should take separate clocks. These library calls themselves are combinational and introduce no scheduling boundary.

`front/1` and `pop/1` retire only the head. Popping invalidates traversal; rewind before another search. Empty/exhausted access, insertion into a full ring and reading an unfinished insertion raise `badarg` on BEAM and propagate a source-located failure in generated code. The application decides capacity-exhaustion policy; check `full/1` before insertion when it should reject a request rather than fail. Storage has exactly Capacity elements plus four 32-bit cursor words, with nested codecs delegated to `hls_type`. This is a logical width, not a physical cost estimate.

Run `python3 tools/run_regression.py XLS_ROOT --cases ring` for the same finite BEAM/DSLX/JIT/RTL cursor traces selected by CI. Native list-model histories additionally check logical order, wraparound and the number of incremental moves. Neither is an all-input proof or a timing qualification.
