# router: rectangular multicast

`router` is an OTP library application. Its only dependencies are Kernel and STDLIB. The owner starts one registered root with `router:start_link(MinX, MinY, MaxX, MaxY, Routes)` under its supervisor, after its endpoints are ready. Omit `Routes` when every target resolves its own sites. Coordinates are inclusive and can be negative.

Each entry in `Routes` names a native role or a managed bank. An unconfigured target is a module implementing `whereis({X,Y}) -> pid() | undefined`. Empty sites are skipped. Leaves send ordinary casts unless that module implements `deliver(Site, Pid, Message)`.

- `broadcast/3` queues a send at the root.
- `submit/3` confirms native forwarding or reports managed admission.
- `barrier/3` collects the expected replies from selected sites. A managed bank can use consumption of an inert marker when that is sufficient to acknowledge the request. An empty selection succeeds. Failure or timeout can follow partial delivery.

Use `barrier_request/3` to issue several routed barriers before waiting for their replies with `gen_server:receive_response/2`. Each router can forward releases while waiting. Barriers and bound queries normally time out after five seconds. Set `timeout => infinity` to wait as long as the endpoints live. A dead endpoint still fails the request. Timing out cannot cancel work already sent.

## Named native roles

Commission a role once for the lifetime of the root. Its leaves, point lookups and reductions share the same roster. The role needs no callbacks or application registry.

```erlang
Routes = #{workers => {native, #{{0, 0} => Left, {2, 0} => Right}}},
{ok, Root} = router:start_link(0, 0, 2, 0, Routes),
{ok, Bank} = router:binding(workers),
Left = router:lookup(Bank, {0, 0}),
ok = router:submit(all, workers, {write, 17}),
ok = router:barrier(all, workers, #{request => status, reply => installed}).
```

`lookup/2` reads a binding directly. A role name first fetches the binding from the registered root. Omitted sites return `undefined`. A dead endpoint retains its PID and still owes a reply. Use `members/1` on a current binding for diagnostics.

Routed native sends, barriers and reductions follow the same path and sender order at each site. A direct call to a PID follows that caller's direct signals. Switching between these paths introduces another sender.

## Checked managed calls

A `router:fabric_route()` declares the bank extent, cast tags and request builder. Include `sites` for point fallback. Omit it when the bank handles all commands and checks as rectangles. In that case an unsupported point barrier returns `{error, unsupported_point_route}`. The deployment owns address translation and endpoint lifetimes.

A deployment can supply `checks` in its route. Each key is a request record tag. Its builder takes the clipped bounds, request and expected reply and returns the ordinary `{Endpoint, Call, Expected}` triple. The bank must check the same sites and incarnation as the preceding casts.

```erlang
ok = router:barrier(Region, workers,
                    #{request => {status}, reply => {installed}, checked => true}).
```

A matching builder issues one aggregate call. Use a separate inert marker only when consumption is sufficient. Rectangle ingress and point proxies can be different senders. Before switching from a rectangle write to a point query, await admission via `submit/3` and ensure the bank orders the query behind admitted work.

## Bound native sites

For a replaceable roster, a commissioning process supplies the occupied footprint and stays alive for its lifetime. A binding fixes the root PID and each site's identity. Sites receive ordinary OTP casts and calls.

```erlang
{ok, Bank} = router:bind(Root, #{{0, 0} => Left, {2, 0} => Right}),
{ok, Write} = router:submit(all, Bank, {write, 17}),
ok = router:fence([Write], #{request => status, reply => installed}).
```

A receipt means the root forwarded a cast. Another worker can call `router:reduce(Receipts, Plan)` to query their exact union through the original root. Overlap counts once. An empty list returns `{ok, Identity}`. Receipts from different bindings return `{error, mixed_bindings}` before any query.

`fence/2` specializes this reduction to check for an expected reply. It returns `ok` or `{error, {uncertain, Reason}}`. Handing off the receipts establishes that the submissions preceded the query. Neither operation orders independent writers. Concurrent work can affect the answer.

Sender order guarantees delivery order. A site can still postpone an earlier command. Supply a status that covers the whole prefix, including postponed work. A later successful write must not conceal an earlier failure.

`router:reduce(Region, Bank, Plan)` takes one selection or a list and sends one `request` per member of their union. The plan's `project(Site, Reply)` yields `{ok, Value}` or `{error, Reason}`. Its `combine(A, B)` must be associative and commutative with `identity` as neutral element. Both functions run inside forwarding processes and must be pure, bounded and nonblocking. Empty selections return the identity. Every selected member owes a reply, including idle members. Queries sample different instants.

On a member's `DOWN`, the binding owner calls `ok = router:withdraw(Bank, Site)`. Submissions touching that site now fail before issue. Once a replacement is ready, the owner publishes `{ok, Next} = router:rebind(Bank, Site, NewPid)` using its latest binding. Old selections disjoint from the change still work. No old command or fence can reach the new member. A new root needs a new binding.

A rejected submission had no effect. A failure racing withdrawal, a timeout or a failed fence can leave partial effects. Never replay automatically.
