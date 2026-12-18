# router: rectangular multicast

`router` is an OTP library application. Its only dependencies are Kernel and STDLIB. The owner starts one registered root with `router:start_link(MinX, MinY, MaxX, MaxY, Routes)` under its supervisor, after its endpoints are ready. Omit `Routes` for an Erlang-only tree. Coordinates are inclusive and can be negative.

For a native target module, implement `whereis({X,Y}) -> pid() | undefined`. Empty sites are skipped. Leaves send ordinary casts unless the target implements `deliver(Site, Pid, Message)`. For a managed bank, supply enrolled sites, an extent, cast tags and a request builder in a `router:fabric_route()`. The deployment owns address translation and endpoint lifetimes.

- `broadcast/3` queues a send at the root.
- `submit/3` confirms native forwarding or reports managed admission.
- `barrier/3` collects the expected replies from selected sites. A managed bank can use consumption of an inert marker when that is sufficient to acknowledge the request. An empty selection succeeds. Failure or timeout can follow partial delivery.

A routed barrier follows earlier routed sends from the same caller. A barrier addressed directly to a PID follows that caller’s direct signals to the PID. Switching between a router and a direct sender introduces a second sender with its own ordering.

## Checked managed calls

A deployment can supply `checks` in its route. Each key is a request record tag. Its builder takes the clipped bounds, request and expected reply and returns the ordinary `{Endpoint, Call, Expected}` triple. The bank must check the same sites and incarnation as the preceding casts.

```erlang
ok = router:barrier(Region, workers,
                    #{request => {status}, reply => {installed}, checked => true}).
```

A matching builder issues one aggregate call. Other routes collect point replies. Supply a sticky status that reports earlier rejection even after a later success. Use a separate inert marker only when consumption is sufficient.

## Bound native sites

The commissioning process supplies the entire occupied footprint and stays alive for its lifetime. A binding fixes the root PID and each site's identity. Omitted coordinates are holes. Sites receive ordinary OTP casts and calls.

```erlang
{ok, Bank} = router:bind(Root, #{{0, 0} => Left, {2, 0} => Right}),
{ok, Write} = router:submit(all, Bank, {write, 17}),
ok = router:fence([Write], #{request => status, reply => installed}).
```

A receipt means the root forwarded a cast. Another worker can fence receipts from the same binding. The fence queries their exact union once per member, in sender order after the covered casts. Use a sticky status that covers the whole prefix. A later successful write must not conceal an earlier failure. Concurrent work can also affect the answer.

`router:reduce(Region, Bank, Plan)` sends one `request` to each selected site. The plan's `project(Site, Reply)` yields `{ok, Value}` or `{error, Reason}`. Its `combine(A, B)` must be associative and commutative with `identity` as neutral element. Both functions run inside forwarding processes and must be pure, bounded and nonblocking. Empty selections return the identity. Every selected member owes a reply, including idle members. Queries sample different instants.

On a member's `DOWN`, the binding owner calls `ok = router:withdraw(Bank, Site)`. Submissions touching that site now fail before issue. Once a replacement is ready, the owner publishes `{ok, Next} = router:rebind(Bank, Site, NewPid)` using its latest binding. Old selections disjoint from the change still work. No old command or fence can reach the new member. A new root needs a new binding.

A rejected submission had no effect. A failure racing withdrawal, a timeout or a failed fence can leave partial effects. Never replay automatically. The router sends monitored requests and keeps forwarding while replies are pending. Timeouts release the local wait. They cannot cancel work already sent. Keep the process that can release a pending query free to act.
