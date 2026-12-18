-module(router_barrier_tests).
-moduledoc "Receipt and sender-order checks over multiple native routing branches.".
-include_lib("eunit/include/eunit.hrl").
-export([whereis/1]).

-doc "Resolve the two occupied leaves in the test registry.".
-spec whereis(router:position()) -> pid() | undefined.
whereis(Site) -> ets:lookup_element(?MODULE, Site, 2, undefined).

%% A held receipt must not stop a later routed message from reaching the same site.
-spec convergecast_test() -> ok.
convergecast_test() ->
    ets:new(?MODULE, [named_table]),
    Owner = self(),
    A = spawn_link(fun() -> site(Owner) end),
    B = spawn(fun() -> site(Owner) end),
    ets:insert(?MODULE, [{{0, 0}, A}, {{0, 3}, B}]),
    {ok, Root} = router:start_link(0, 0, 0, 3),
    try
        ok = router:broadcast(all, ?MODULE, first),
        Both = request(all),
        FromA = ordered_call(A),
        FromB = ordered_call(B),
        gen_server:reply(FromA, ok),
        One = request(router:rectangle(0,0,0,0)),
        receive {A, {'$gen_call', Next, fence}} -> gen_server:reply(Next, ok) after 1000 -> error(stalled) end,
        ?assertEqual({reply, ok}, gen_server:receive_response(One, 1000)),
        ?assertEqual(timeout, gen_server:wait_response(Both, 0)),
        ok = router:broadcast(all, ?MODULE, release),
        receive {B, {'$gen_cast', release}} -> gen_server:reply(FromB, ok) after 1000 -> error(blocked) end,
        ?assertEqual({reply, ok}, gen_server:receive_response(Both, 1000)),
        Failure = request(all),
        receive {B, {'$gen_call', _, fence}} -> B ! stop after 1000 -> error(missing_call) end,
        ?assertMatch({reply, {error, {normal, B}}}, gen_server:receive_response(Failure, 1000)),
        receive {A, {'$gen_call', Late, fence}} -> gen_server:reply(Late, ok) after 1000 -> error(missing_call) end,
        ?assertEqual(ok, router:barrier(router:rectangle(0,1,0,2), ?MODULE, #{request => fence, reply => ok}))
    after
        router:stop(Root),
        A ! stop,
        B ! stop,
        ets:delete(?MODULE)
    end.

%% Observe a barrier asynchronously so the test can release individual sites.
-spec request(router:selection()) -> gen_server:request_id().
request(Rect) ->
    router:barrier_request(Rect, ?MODULE, #{request => fence, reply => ok}).

%% The leaf must deliver the earlier cast before the point call; both originate at that leaf.
-spec ordered_call(pid()) -> gen_server:from().
ordered_call(Pid) ->
    receive {Pid, Message} -> ?assertEqual({'$gen_cast', first}, Message) after 1000 -> error(missing_cast) end,
    receive {Pid, {'$gen_call', From, fence}} -> From after 1000 -> error(missing_call) end.

%% Expose actual OTP messages to let the test control reply order and site death.
-spec site(pid()) -> ok.
site(Owner) ->
    receive
        stop -> ok;
        Message -> Owner ! {self(), Message}, site(Owner)
    end.

%% A single translated call covers a sparse range, including a selected hole.
%% Hold that call while a later command through the same root makes progress.
-spec checked_rectangle_test() -> ok.
checked_rectangle_test() ->
    Owner = self(),
    Bank = spawn_link(fun() -> site(Owner) end),
    Route = #{sites => [{{0, 0}, Bank}, {{2, 0}, Bank}], casts => [write, marker], extent => {0, 0, 2, 0},
              request => fun(B, M, Mode) -> {Bank, {Mode, B, M}, ok} end,
              checks => #{status => fun(B, M, R) -> {Bank, {checked, B, M}, R} end}},
    {ok, Root} = router:start_link(0, 0, 2, 0, #{?MODULE => Route}),
    try
        Query = #{request => {status}, reply => installed, checked => true},
        Ref = router:barrier_request(router:rectangle(1,0,4,2), ?MODULE, Query),
        Held = receive {Bank, {'$gen_call', F, {checked,{1,0,2,0},{status}}}} -> F
               after 1000 -> error(no_check) end,
        %% A hole-only inert marker can complete locally while the port is held.
        Empty = #{request => {sync}, reply => ok, marker => {marker}},
        EmptyRef = router:barrier_request(router:rectangle(1,0,1,0), ?MODULE, Empty),
        {reply,ok} = gen_server:receive_response(EmptyRef,1000),
        Next = gen_server:send_request(Root, {broadcast, all, ?MODULE, {write}}),
        receive
            {Bank, {'$gen_call', Release, {admitted,{0,0,2,0},{write}}}} ->
                gen_server:reply(Release, ok)
        after 1000 -> error(blocked) end,
        {reply,ok} = gen_server:receive_response(Next,1000),
        gen_server:reply(Held, {err, late}),
        {reply,{error,{unexpected_reply,{err,late}}}} = gen_server:receive_response(Ref,1000),
        ok = router:barrier(router:rectangle(4,0,5,0),?MODULE,Query)
    after
        router:stop(Root),
        Bank ! stop
    end.

%% The bank decodes its own membership. An undeclared point request cannot
%% succeed vacuously just because the host has no endpoint list.
-spec rectangle_only_test() -> ok.
rectangle_only_test() ->
    Bank = self(),
    Route = #{casts => [write], extent => {0, 0, 2, 0},
              request => fun(B, M, Mode) -> {Bank, {Mode, B, M}, ok} end,
              checks => #{status => fun(B, M, R) -> {Bank, {checked, B, M}, R} end}},
    {ok, Root} = router:start_link(0, 0, 2, 0, #{bank => Route}),
    try
        ok = router:broadcast(all, bank, {write}),
        Query = #{request => {status}, reply => installed},
        Check = router:barrier_request(all, bank, Query#{checked => true}),
        receive {'$gen_call', A, {admitted,{0,0,2,0},{write}}} -> gen_server:reply(A, ok)
        after 1000 -> error(no_admission) end,
        receive {'$gen_call', F, {checked,{0,0,2,0},{status}}} -> gen_server:reply(F, installed)
        after 1000 -> error(no_check) end,
        {reply,ok} = gen_server:receive_response(Check, 1000),
        {error, unsupported_point_route} = router:barrier(all, bank, Query),
        ok = router:barrier(router:rectangle(3,0,4,0), bank, Query),
        Marker = router:barrier_request(all, bank, Query#{marker => {marker}}),
        receive {'$gen_call', M, {consumed,{0,0,2,0},{marker}}} -> gen_server:reply(M, ok)
        after 1000 -> error(no_marker) end,
        {reply,ok} = gen_server:receive_response(Marker, 1000)
    after
        router:stop(Root)
    end.
