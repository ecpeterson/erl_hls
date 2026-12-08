# Retained replies and continuation steps

A bounded `hls_gs` server can accept a call now and reply after later input. Opt in with `-hls_pending_calls(N)` and implement `handle_call(Request, From, State)` instead of `handle_call/2`. `N` is 1–255. Declare each call's allowed reply records as usual in [service contracts](service-contracts.md).

`From` has type `hls_gs:from()`: save it in typed state and return it unchanged when completing the call. It belongs to one activation and is not a PID or wire transaction ID. A completed handle is never reissued in that activation; another reply to it is ignored. Caller timeout abandons interest, but keeps the service slot occupied until completion. Reset requires a coordinated transport/session reset; restarting a host proxy alone does not cancel device work.

## Bounded iteration

Declare finite names with `-hls_continuations([drain, ...])`. A callback may return `{noreply, State, {continue, drain}}`; `handle_continue(drain, State)` then executes before any later external request. Put iteration arguments and progress in typed state. Each step may finish one caller and schedule another step:

```erlang
{noreply, NextState, [{reply, SavedFrom, #result{value = Value}},
                     {continue, drain}]}
```

The action list contains at most one reply followed by at most one continuation. Either may be omitted; `{noreply, State}` finishes the step without either action. Ordinary `{reply, Reply, State}` and `{reply, Reply, State, {continue, Name}}` finish the current call immediately. Actions must have statically known list/tuple structure; their values may be computed. The same result forms execute on ERTS through `hls_gs`.

Output backpressure can suspend a step. Later input cannot overtake the continuation sequence, so do not use a continuation to await an external message: return plain `noreply` and resume from a later callback instead. An endless continuation sequence starves this server's external requests. Other servers and independently connected debug services can continue.

## State machines

`hls_statem` uses the same `From` type, capacity declaration and reply contract. The compiler supplies a logical output named `reply`. Route it to the requesting host in the topology. An actor that only replies can omit `-hls_outputs(...)`. Callbacks receive `Phase({call, From}, Request, Data)`. Call the CPU adapter with `hls_statem:call/2,3` or ordinary `gen_server` request functions. Hardware uses the generated service contract and existing fabric proxy. A synchronous request must target exactly one actor.

Consume the request and save `From` in typed data, or reply immediately:

```erlang
{waiting, NextData, consume, [{reply, From, #result{value = Value}}]}
```

Iteration uses OTP's [`{next_event, internal, Name}`](https://www.erlang.org/doc/apps/stdlib/gen_statem.html#t:action/0), with the same `-hls_continuations` declaration:

```erlang
{draining, NextData, consume,
 [{reply, SavedFrom, #result{value = Value}}, {next_event, internal, drain}]}
```

This invokes `draining(internal, drain, Data)`. Phase entry runs first, then the inserted event, then postponed retries and later input. An internal step creates no phase boundary unless it changes phase or returns `repeat_phase`. A reply precedes any resulting entry effects. The whole step waits if its reply cannot be accepted; callbacks without replies can still progress.

Ordinary cast/call and named internal callbacks may append at most one reply followed by one event to a consuming conclusion. A call returning `{CurrentPhase, CurrentData, postpone}` keeps its mailbox position and original caller. It emits no reply or effects and consumes no reply slot. A phase boundary retries it in arrival order. Changing phase or data while postponing a call fails the actor. Alternatively, a consuming callback can save `From` for later completion. Entry and reduction-completion callbacks retain their existing result forms. This is a bounded subset of OTP actions: one statically named pending event, with arguments in application data.

## Capacity and failure

Applications hold reply handles in their own state. The runtime additionally records live caller ownership to reject duplicates, ignore stale completions and fail all waiting callers if the actor fails. This bounded table is a runtime policy, not a requirement of XLS. ERTS monitors provide failure notification independently of application state; hardware currently needs this ownership record. Retained calls consume one slot each. With all slots occupied, a new call receives `{error, {remote_error, busy}}` before its callback runs. Casts need no slot and can release existing calls. Reserve extra capacity if inspection calls must work while application storage is full.

Callback exceptions and valid-handle reply-contract violations terminate the CPU adapter. Hardware latches failure, emits an error for every outstanding call and rejects subsequent work until reset. Callback exceptions and invalid replies preserve the previous application state; an explicit `hls_statem` `fail` conclusion retains its returned diagnostic data. Immediate and retained servers share this [terminal failure policy](control-flow.md#guards-and-failures). The hardware proxy retires its incarnation endpoint and pending synchronous calls exit; diagnostic decoding remains a separate operation. `hls_gs` reports failed casts on the reserved cast transaction ID; `hls_statem` reports failures to calls and exposes its latched actor failure through debug observation. No successful action from the failing step commits.

A server callback may end a selected branch with `erlang:error(Reason)`, where `Reason` is a literal atom. ERTS raises that reason; hardware terminates with `explicit_fail` and the source site, preserving the incoming state and committing no effects. Hardware does not carry the atom reason. This is a narrow callback-tail form: errors in helper/value expressions and unqualified calls to a potentially shadowed `error/1` are not supported by this normalization. Use an ordinary typed error reply when callers must distinguish an application reason across both deployments.

Unmarked code 16 means transient `busy`. Terminal runtime reasons 17 and 18 mean `reply_handle_exhausted` and `duplicate_transaction`; they carry bit 31, without the source-code bit 30. Callback failures carry both flags and the complete sixteen-bit source code. Handle exhaustion terminates the activation instead of wrapping. Immediate and retained `hls_gs` reject malformed lengths and unknown operation tags before callback execution, leaving the incarnation live. Duplicate live wire transaction IDs and calls using the reserved cast ID are protocol errors; normal fabric proxies prevent both.

Input and output routing must progress independently. Use the fabric ingress/egress modules; a request/reply-serializing adapter such as `hls_debug_route` cannot carry a service that needs later input to finish an earlier call.

## Cost and validation

Storage grows with the declared reply capacity and application state, not the number of replies in one drain. Draining trades that storage for serial callback steps and can delay later requests. The `hls_gs` generated driver requires at least two pipeline stages and initiation interval two; use `--pipeline-stages 2 --initiation-interval 2` with `tools/compile_xls.py`. Callback logic may require a slower schedule. Immediate `handle_call/2` servers do not allocate caller slots; they retain one terminal-status word. State machines without these declarations do not allocate caller ownership. State-machine iteration adds eight private state bits. Retained calls additionally add `96 + 72*N` ownership bits per actor, plus application-held handles/data and reply logic. Shared actors store these private fields in their existing state RAM rows.

`rebar3 eunit` checks CPU ordering, bounded admission, abandoned callers, stale handles and failure. `bash tools/test_deferred_replies.sh XLS_ROOT` checks generated RTL at two schedules with long reply stalls, slot reuse, failure draining, reset and combinational-loop checks. `bash tools/test_statem_replies.sh XLS_ROOT` also checks internal-event priority and singleton/two-actor topology RTL at two pipeline depths.

A failure in initialization or a continuation is also observable when no caller is retained. The hardware emits one terminal error frame with the reserved cast transaction ID (`255`) on the failing transition. This lets the host endpoint terminate without a subsequent request; it does not invent a call completion. Retained callers, when present, receive their own terminal completions instead.
