-module(router_binding_tests).
-moduledoc "Ordered native collectives with controlled replies, failures and replacements.".
-include_lib("eunit/include/eunit.hrl").

%% A single commissioned roster serves the named commands and bound reads.
%% Starting both branches before waiting lets a control role release a worker.
-spec named_role_test() -> ok.
named_role_test() ->
    Owner = self(),
    [Left, Right, Control] = Pids = [spawn_link(fun() -> relay(Owner) end) || _ <- lists:seq(1, 3)],
    Workers = #{{0,0} => Left, {4,0} => Right},
    Roles = #{workers => {native, Workers}, control => {native, #{{1,0} => Control}}},
    {ok, Root} = router:start_link(0, 0, 4, 0, Roles),
    try
        {ok, Bank} = router:binding(workers),
        {error, unbound} = router:binding(uncommissioned),
        Left = router:lookup(workers, {0,0}),
        Right = router:lookup(Bank, {4,0}),
        undefined = router:lookup(Bank, {1,0}),
        Workers = maps:from_list(router:members(Bank)),
        ok = router:broadcast(all, workers, prepare),
        ok = router:submit(span(0,1), workers, {write, 10}),
        Check = #{request => sync, reply => ok, timeout => infinity},
        Wait = router:barrier_request(all, workers, Check),
        Start = router:barrier_request(all, control, Check),
        {'$gen_cast', prepare} = next(Left),
        {'$gen_cast', {write,10}} = next(Left),
        {'$gen_cast', prepare} = next(Right),
        Pending = call(Left, sync),
        gen_server:reply(call(Right, sync), ok),
        gen_server:reply(call(Control, sync), ok),
        {reply, ok} = gen_server:receive_response(Start, 1000),
        timeout = gen_server:wait_response(Wait, 0),
        gen_server:reply(Pending, ok),
        {reply, ok} = gen_server:receive_response(Wait, 1000),
        Plan = #{request => count, identity => 0, timeout => infinity,
                 project => fun(_, N) -> {ok,N} end, combine => fun erlang:'+'/2},
        {ok,0} = router:reduce([], Bank, Plan),
        Count = async(fun() -> router:reduce([all,span(4,4)], Bank, Plan) end),
        gen_server:reply(call(Left, count), 1),
        gen_server:reply(call(Right, count), 1),
        {ok,2} = result(Count),
        {ok, Ticket} = router:submit(all, Bank, {finish}),
        [{'$gen_cast', {finish}} = next(Pid) || Pid <- [Left,Right]],
        retire(Right),
        ok = router:barrier(span(1,3), workers, Check),
        ?assertMatch({error,_}, router:barrier(span(4,4), workers, Check)),
        ?assertMatch({error,{uncertain,_}}, result(fence([Ticket])))
    after
        router:stop(Root),
        [Pid ! stop || Pid <- Pids]
    end.

%% The issuer can pass its receipts to a different process. Overlap contributes
%% once. A site between the rectangles can complete a separate fence meanwhile.
-spec receipt_union_test() -> ok.
receipt_union_test() ->
    run(fun(Root, [Left, Middle, Right]) ->
        {ok, Bank} = router:bind(Root, #{{0, 0} => Left, {2, 0} => Middle, {4, 0} => Right}),
        {ok, A} = router:submit(span(0, 1), Bank, {write, a}),
        {ok, B} = router:submit(span(3, 4), Bank, {write, b}),
        {ok, C} = router:submit(span(0, 0), Bank, {write, c}),
        Fence = fence([A, B, C]),
        {'$gen_cast', {write, a}} = next(Left),
        {'$gen_cast', {write, c}} = next(Left),
        {'$gen_cast', {write, b}} = next(Right),
        LeftCall = call(Left, fence),
        RightCall = call(Right, fence),
        {ok, Side} = router:submit(span(2, 2), Bank, {write, d}),
        Nested = fence([Side]),
        {'$gen_cast', {write, d}} = next(Middle),
        gen_server:reply(call(Middle, fence), ok),
        ok = result(Nested),
        {ok, _} = router:submit(all, Bank, {release}),
        [{'$gen_cast', {release}} = next(Pid) || Pid <- [Left, Middle, Right]],
        gen_server:reply(RightCall, ok),
        gen_server:reply(LeftCall, ok),
        ok = result(Fence)
    end).

%% Hand the work to a reader without passing the binding or enumerating any sites.
%% A second binding covering the same coordinates cannot join this collection.
-spec receipt_reduction_test() -> ok.
receipt_reduction_test() ->
    run(fun(Root, [Left, Middle, Right]) ->
        Sites = #{{0, 0} => Left, {2, 0} => Middle, {4, 0} => Right},
        {ok, Bank} = router:bind(Root, Sites),
        {ok, Other} = router:bind(Root, Sites),
        {ok, A} = router:submit(span(0, 1), Bank, {write, a}),
        {ok, B} = router:submit(span(3, 4), Bank, {write, b}),
        {ok, C} = router:submit(span(2, 2), Other, {write, c}),
        Plan = #{request => total, identity => 0, timeout => infinity,
                 project => fun(_, N) -> {ok, N} end, combine => fun erlang:'+'/2},
        {ok, 0} = router:reduce([], Plan),
        {error, mixed_bindings} = router:reduce([A, B, C], Plan),
        Pending = async(fun() -> router:reduce([A, A, B], Plan) end),
        {'$gen_cast', {write, a}} = next(Left),
        {'$gen_cast', {write, b}} = next(Right),
        {'$gen_cast', {write, c}} = next(Middle),
        gen_server:reply(call(Right, total), 7),
        gen_server:reply(call(Left, total), 4),
        {ok, 11} = result(Pending),
        {ok, _} = router:submit(all, Bank, {release}),
        [{'$gen_cast', {release}} = next(Pid) || Pid <- [Left, Middle, Right]],
        ok
    end).

%% Fail a collective while another member is silent. Its late reply cannot
%% satisfy the next fence, even when that fence addresses the very same site.
-spec failed_fence_test() -> ok.
failed_fence_test() ->
    run(fun(Root, [A, B, _]) ->
        {ok, Bank} = router:bind(Root, #{{0, 0} => A, {1, 0} => B}),
        {ok, Work} = router:submit(all, Bank, {write, first}),
        First = fence([Work]),
        [{'$gen_cast', {write, first}} = next(Pid) || Pid <- [A, B]],
        Late = call(A, fence),
        gen_server:reply(call(B, fence), {error, rejected}),
        {error, {uncertain, _}} = result(First),
        {ok, More} = router:submit(span(0, 0), Bank, {write, second}),
        Second = fence([More]),
        {'$gen_cast', {write, second}} = next(A),
        Current = call(A, fence),
        gen_server:reply(Late, {error, stale}),
        gen_server:reply(Current, ok),
        ok = result(Second)
    end).

%% An idle clock is a real answer. A hole requires no answer. An inactive
%% member's duplicate cannot stand in for the late, larger sample.
-spec latest_test() -> ok.
latest_test() ->
    run(fun(Root, [A, B, C]) ->
        {ok, Bank} = router:bind(Root, #{{0, 0} => A, {1, 0} => B, {4, 0} => C}),
        Query = #{
            request => read,
            identity => none,
            project => fun
                (_, idle) -> {ok, none};
                ({X, 0}, {sample, X, Tick}) when is_integer(Tick) -> {ok, Tick};
                (_, _) -> {error, bad_sample}
            end,
            combine => fun
                (none, Value) -> Value;
                (Value, none) -> Value;
                (X, Y) -> max(X, Y)
            end
        },
        {ok, none} = router:reduce(span(2, 3), Bank, Query),
        Survey = async(fun() -> router:reduce(all, Bank, Query) end),
        Left = call(A, read),
        Idle = call(B, read),
        Right = call(C, read),
        gen_server:reply(Idle, idle),
        gen_server:reply(Idle, idle),
        gen_server:reply(Left, {sample, 0, -2}),
        gen_server:reply(Right, {sample, 4, -1}),
        {ok, -1} = result(Survey),
        Invalid = async(fun() -> router:reduce(span(0, 0), Bank, Query) end),
        gen_server:reply(call(A, read), {sample, 4, 9}),
        ?assertMatch({error, _}, result(Invalid))
    end).

%% Cut over while a disjoint fence is pending. No new incarnation may
%% receive the old command, supply an old receipt or reopen the old route.
-spec replacement_test() -> ok.
replacement_test() ->
    run(fun(Root, [Old, Stable, New]) ->
        {ok, Bank} = router:bind(Root, #{{0, 0} => Old, {4, 0} => Stable}),
        {ok, Before} = router:submit(span(0, 0), Bank, {before}),
        {ok, Other} = router:submit(span(4, 4), Bank, {unrelated}),
        Pending = fence([Before]),
        Waiting = fence([Other]),
        {'$gen_cast', {before}} = next(Old),
        _ = call(Old, fence),
        {'$gen_cast', {unrelated}} = next(Stable),
        Held = call(Stable, fence),
        retire(Old),
        {error, {uncertain, _}} = result(Pending),
        {ok, Updated} = router:rebind(Bank, {0, 0}, New),
        ?assertError({lost, {0, 0}}, router:lookup(Bank, {0, 0})),
        ?assertError(stale_binding, router:members(Bank)),
        Stable = router:lookup(Bank, {4, 0}),
        New = router:lookup(Updated, {0, 0}),
        {error, {uncertain, _}} = result(fence([Before])),
        {error, {rejected, _}} = router:submit(all, Bank, {stale}),
        {ok, _} = router:submit(span(4, 4), Bank, {release}),
        {'$gen_cast', {release}} = next(Stable),
        gen_server:reply(Held, ok),
        ok = result(Waiting),
        {ok, Fresh} = router:submit(span(0, 0), Updated, {fresh}),
        {error, {uncertain, _}} = result(fence([Other, Fresh])),
        Final = fence([Fresh]),
        {'$gen_cast', {fresh}} = next(New),
        gen_server:reply(call(New, fence), ok),
        ok = result(Final)
    end).

%% Before DOWN reaches the owner, a sibling may have acted. After withdrawal
%% the same selection fails before issue. Reopening one site preserves other outages.
-spec withdrawal_test() -> ok.
withdrawal_test() ->
    run(fun(Root, [Old, Live, New]) ->
        {ok, Bank} = router:bind(Root, #{{0, 0} => Old, {4, 0} => Live}),
        {error, still_live} = router:withdraw(Bank, {0, 0}),
        retire(Old),
        {ok, InFlight} = router:submit(all, Bank, {racing}),
        {'$gen_cast', {racing}} = next(Live),
        Lost = fence([InFlight]),
        Held = call(Live, fence),
        {error, {uncertain, _}} = result(Lost),
        ok = router:withdraw(Bank, {0, 0}),
        {error, {rejected, {lost, {0, 0}}}} = router:submit(all, Bank, {too_late}),
        {ok, _} = router:submit(span(4, 4), Bank, {release}),
        {'$gen_cast', {release}} = next(Live),
        gen_server:reply(Held, ok),
        retire(Live),
        ok = router:withdraw(Bank, {4, 0}),
        {ok, Updated} = router:rebind(Bank, {0, 0}, New),
        {error, stale_binding} = router:withdraw(Bank, {0, 0}),
        {error, {rejected, {lost, {4, 0}}}} = router:submit(all, Updated, {premature}),
        {ok, _} = router:submit(span(0, 0), Updated, {new}),
        {'$gen_cast', {new}} = next(New),
        ok
    end).

%% Binding fixes the holes. Replacement is an owner operation and cannot
%% count one live endpoint at two sites, even while awaiting a new member.
-spec membership_test() -> ok.
membership_test() ->
    run(fun(Root, [Old, Stable, New]) ->
        {error, _} = router:bind(Root, #{{0, 0} => Old, {1, 0} => Old}),
        {error, _} = router:bind(Root, #{{5, 0} => New}),
        {ok, Bank} = router:bind(Root, #{{0, 0} => Old, {4, 0} => Stable}),
        {error, _} = router:rebind(Bank, {1, 0}, New),
        {error, _} = router:rebind(Bank, {0, 0}, New),
        retire(Old),
        {error, _} = router:rebind(Bank, {0, 0}, Stable),
        {error, _} = result(async(fun() -> router:rebind(Bank, {0, 0}, New) end)),
        {ok, _} = router:rebind(Bank, {0, 0}, New),
        ?assertMatch({error, _}, router:rebind(Bank, {0, 0}, New))
    end).

%% A departed owner cannot turn its whole roster into a successful empty fence.
-spec retired_owner_test() -> ok.
retired_owner_test() ->
    run(fun(Root, [Site | _]) ->
        Owner = self(),
        Issuer = spawn_link(fun() ->
            {ok, Bank} = router:bind(Root, #{{0, 0} => Site}),
            {ok, Receipt} = router:submit(all, Bank, {first}),
            Owner ! {self(), {Bank, Receipt}},
            receive
                stop -> ok
            end
        end),
        {Retired, Work} = next(Issuer),
        {'$gen_cast', {first}} = next(Site),
        retire(Issuer),
        ?assertError({lost, {0, 0}}, router:lookup(Retired, {0, 0})),
        ?assertError(retired, router:members(Retired)),
        ?assertMatch({error, {uncertain, _}}, result(fence([Work])))
    end).

%% A registered router name can outlive the root that accepted a submission.
-spec root_replacement_test() -> ok.
root_replacement_test() ->
    run(fun(Root, [Old, New, _]) ->
        {ok, Bank} = router:bind(Root, #{{0, 0} => Old}),
        {ok, Before} = router:submit(all, Bank, {before}),
        {'$gen_cast', {before}} = next(Old),
        ok = router:stop(Root),
        {ok, Next} = router:start_link(0, 0, 4, 0),
        try
            {ok, Updated} = router:bind(Next, #{{0, 0} => New}),
            {error, {uncertain, _}} = result(fence([Before])),
            {error, _} = router:submit(all, Bank, {stale}),
            {ok, _} = router:submit(all, Updated, {fresh}),
            {'$gen_cast', {fresh}} = next(New),
            ok
        after
            router:stop(Next)
        end
    end).

%% One row with enough columns to force a join across router branches.
-spec span(integer(), integer()) -> router:rectangle().
span(First, Last) -> router:rectangle(First, 0, Last, 0).

%% Use ordinary OTP recipients. Tests choose when to release each reply.
-spec run(fun((pid(), [pid()]) -> ok)) -> ok.
run(Test) ->
    Owner = self(),
    Sites = [spawn_link(fun() -> relay(Owner) end) || _ <- lists:seq(1, 3)],
    {ok, Root} = router:start_link(0, 0, 4, 0),
    try
        Test(Root, Sites)
    after
        case is_process_alive(Root) of
            true -> router:stop(Root);
            false -> ok
        end,
        [Pid ! stop || Pid <- Sites]
    end.

%% Await actual termination before mutating the binding.
-spec retire(pid()) -> ok.
retire(Pid) ->
    Monitor = monitor(process, Pid),
    Pid ! stop,
    receive
        {'DOWN', Monitor, process, Pid, normal} -> ok
    after 1000 -> error(still_alive)
    end.

%% Preserve the mailbox order of each site when reporting to the test.
-spec relay(pid()) -> ok.
relay(Owner) ->
    receive
        stop ->
            ok;
        Message ->
            Owner ! {self(), Message},
            relay(Owner)
    end.

%% Inspect the next envelope, including any unsolicited extra deliveries.
-spec next(pid()) -> term().
next(Pid) ->
    receive
        {Pid, Message} -> Message
    after 1000 -> error({stalled, Pid})
    end.

%% Capture a reply handle without releasing the monitored call.
-spec call(pid(), atom()) -> gen_server:from().
call(Pid, Request) ->
    {'$gen_call', From, Request} = next(Pid),
    From.

%% Fence from another process once the issuer has obtained the receipts.
-spec fence([router:receipt()]) -> reference().
fence(Receipts) ->
    async(fun() -> router:fence(Receipts, #{request => fence, reply => ok}) end).

%% Keep the driver free to deliver messages that unblock a collective.
-spec async(fun(() -> term())) -> reference().
async(Fun) ->
    Owner = self(),
    Ref = make_ref(),
    spawn_link(fun() -> Owner ! {Ref, Fun()} end),
    Ref.

%% Expire before the router timeout so silence cannot count as a refusal.
-spec result(reference()) -> term().
result(Ref) ->
    receive
        {Ref, Answer} -> Answer
    after 1000 -> error(no_result)
    end.
