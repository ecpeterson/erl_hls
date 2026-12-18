# Phase-entry outcomes

An `hls_statem` entry callback returns `{NextData, Actions}`. The complete callback must succeed before any action can be emitted.

An unselected `andalso`, `orelse`, `case`, or `if` expression branch contributes no failure.

## Branching and storage

An entry may choose its complete `{NextData, Actions}` result or an action-list segment with nested `case`/`if` expressions. Complete results and segments may be named and aliased; returning a named result uses the data and payloads captured when it was constructed. Arms may contain local computations and return different ports, message schemas, or list lengths. Lists use literal cons cells, `[]`, `++` over supported segments, or the finite comprehensions described below. Tuple destructuring may bind ordinary values and segments together using fresh variables or `_`, including from a named result. Refutable patterns in these segment bindings are unsupported. Recursive list construction, function-produced lists, ports without a statically known name in each alternative, and matching an already-bound segment are rejected. Each port may occur once per selected path. See the shared [callback result binding rules](local-helpers.md#callback-result-bindings).

```erlang
running(enter, _OldPhase, Data) ->
    {NextStep, Reports} = case Data#state.send_status of
        true -> {Data#state.step + 1,
            [{cast, status, #status{value = Data#state.value}}]};
        false -> {Data#state.step, []}
    end,
    {Data#state{step = NextStep},
        Reports ++ [{cast, next, #request{step = NextStep}}]}.
```

The selected list retains Erlang source order. Returned data is evaluated before the action list; common list prefixes precede a branching tail. A failure in any selected computation invalidates the whole entry, including effects preceding that failure. Branches preserve selection semantics, not a guarantee that unselected combinational circuitry stops switching. Values and named segments computed before a branch are still eager. A segment captures its payloads when bound; aliases and later uses do not evaluate them again. Even an unused segment retains its selected failure checks.

At most 256 expanded paths per entry and 256 distinct effect encodings per actor are supported; excessive expansion is diagnosed. Each message must fit the [selected frame payload capacity](toolchain.md#ordinary-actor-frames), defaulting to 96 packed bits, and is padded to whole 32-bit transport words. Reservation capacity follows the largest selected list. Repeated fields captured from the same value may share internal storage; constant fields need none. This does not change evaluation, failure checks, message order or the wire format.

A phase can open the same reduction site in several alternatives or leave it unopened. Its opening alternatives must agree on name, population, key expression, and identity; existing data-relative key and constant-identity restrictions apply. An unopened alternative preserves an existing reduction. An opening alternative fails if a reduction is already active.

Interface inference records the conservative union of possible effects at each ordered position. A common effect is marked unconditional only when all paths contain it there. Routing checks every possible schema; reservation capacity follows the largest selected list.

## Static neighbor lists

Entry callbacks may construct actions with one ordinary list generator over a literal proper list containing at most 256 atoms, integers or nested tuples of those values. A generator accepts variables, `_`, tuples and literal patterns; unmatched elements are skipped and repeated variables within one pattern must agree. For example:

```erlang
{Cell, [{cast, Port, #report{value = Cell#state.value}}
        || Port <- [east, west]]}
```

The compiler expands the literal domain before interface analysis and expected-type propagation, so each resulting port remains static. Macro-expanded literal tables work too. Body evaluation follows list order, once for each matching element; an empty domain evaluates no body. Generator variables shadow outer names, body-local bindings remain private to each iteration, and constructed segment aliases keep their usual eager failure behavior.

Computed domains, filters, multiple generators, and nested comprehensions or closures are not supported. Other body expressions retain the ordinary callback restrictions; a returned action must still expose its constructor, port and message schema. Expansion adds no actor state or scheduling boundary. Existing effect, duplicate-port and path limits apply to the expanded entry.

## Selecting one set member

A phase entry can select a port from a [finite set](type-providers.md#sets-of-finite-atoms) by matching the head of the Erlang ordset. For a field of type `hls_set:set(permission())` with `-type permission() :: write | audit | read.`, declare all three ports in `-hls_outputs`.

```erlang
active(enter, _, Cell) ->
    case Cell#cell.both of
        [] -> {Cell, []};
        [Port | Rest] ->
            {Cell#cell{both = Rest}, [{cast, Port, #report{permission = Port}}]}
    end.
```

The first member follows Erlang term order, so `audit` precedes `write` even though `write` occupies bit zero. The compiler specializes the nonempty arm once per member. Only the selected arm runs, and the tail commits when the cast is accepted. To drain the remaining set, arrange another entry in the usual way.

Match the record field directly in an entry callback. Both arms must be present and unguarded, in either order. Use fresh variables or `_` for the head and tail. The existing entry path and output limits apply after expansion.

## Execution contract

A failed entry preserves incoming data and reduction state, emits nothing, clears entry pending and latches failure. Success emits effects in source order and commits data/reduction after the last effect; an empty entry commits without requiring output readiness. While output stalls, the service retains the current effect index. Accepted effects are not rolled back, and another mailbox message cannot dispatch while entry remains pending.

Callbacks must remain pure: an entry may be reevaluated while waiting for output space.

## Failure scope

Hardware latches failure until reset; ERTS terminates with an Erlang exception. The committed code retains the first selected reason and source location, available through verified actor debug queries; it does not emit an exception packet. Earlier successful entries are not rolled back. A cast that successfully transitions into a failing entry has already selected the new phase and incoming entry data; those values are preserved.

This contract covers supported match, clause-selection and arithmetic/provider failures. It does not cover general Erlang exceptions. Entry heads and action lists must belong to the bounded subset; a missing branch invalidates the entry just as a failed match does. See [control-flow failures](control-flow.md). Initialization and reset do not follow the entry contract.

## Validation

`bash tools/test_entry_outcomes.sh XLS_ROOT` compares BEAM outcomes with dedicated-actor DSLX, JIT and RTL, including branches, named segments, shared nested fields, reductions and stalled egress.
