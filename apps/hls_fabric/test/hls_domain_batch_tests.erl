-module(hls_domain_batch_tests).
-moduledoc "A release can follow one consumed rectangle while all sample replies remain pending.".
-include_lib("eunit/include/eunit.hrl").

%% Two retained samples use the full call budget of both endpoints.
-spec samples_test_() -> [term()].
samples_test_() ->
    [?_test(samples(Outcome)) || Outcome <- [ready, refused, stale, stalled, lost]].

%% An endpoint publishes a local address and a finite cast lane for the marker.
-spec endpoint(pid(), atom(), non_neg_integer(), pos_integer(), pos_integer()) -> pid().
endpoint(Backend, Name, Epoch, Target, X) ->
    Address = #{x => X, y => 2, target => Target, rectangle => {8, 4}},
    {ok, Pid} = hls_domain_endpoint:start(Backend, Name, Epoch,
        #{cast => 1, call => 1, addresses => #{sync => Address},
          markers => #{sync => #{selector => case Name of other -> 6; _ -> 5 end}}}),
    Pid.

%% Run the caller independently of the backend controlling the receipt order.
-spec samples(atom()) -> ok.
samples(Outcome) ->
    A = endpoint(self(), left, 5, 1, 4),
    B = endpoint(self(), right, 5, 1, 1),
    Owner = self(),
    {Caller, Monitor} = spawn_monitor(fun() -> client(Owner, A, B, Outcome) end),
    try
        Left = point(A, 1),
        Right = point(B, 2),
        B ! {domain_admitted, self(), Right},
        case Outcome of
            lost -> gen_server:stop(A);
            refused -> A ! {domain_result, self(), Left, {error, busy}};
            stalled ->
                receive {Caller, expired} -> ok after 1500 -> error(no_timeout) end,
                A ! {domain_admitted, self(), Left},
                A ! {domain_result, self(), Left, {answer, 10}},
                _ = sys:get_status(A),
                Caller ! inspect;
            _ ->
                A ! {domain_admitted, self(), Left},
                fence(Outcome, A, Left, B, Right)
        end,
        receive {'DOWN', Monitor, process, Caller, Reason} -> ?assertEqual(normal, Reason)
        after 2000 -> error(no_result) end,
        receive {'$gen_cast', _} -> error(extra_request) after 0 -> ok end
    after [gen_server:stop(P) || P <- [A, B], is_process_alive(P)] end.

%% The caller must receive the original request IDs, in order, without a proxy.
-spec client(pid(), pid(), pid(), atom()) -> ok.
client(Owner, A, B, Outcome) ->
    Timeout = case Outcome of stalled -> 200; _ -> 1000 end,
    try hls_domain_batch:send([{A, {sample, 1}}, {B, {sample, 2}}], {sync}, Timeout) of
        [R1, R2] ->
            ready = Outcome,
            Owner ! ready,
            {reply, {answer, 10}} = gen_server:receive_response(R1, 1000),
            {reply, {answer, 20}} = gen_server:receive_response(R2, 1000)
    catch
        error:{not_admitted, A, busy} when Outcome =:= refused -> ok;
        error:{not_admitted, A, normal} when Outcome =:= lost -> ok;
        error:{fence_failed, stale} when Outcome =:= stale -> ok;
        error:timeout when Outcome =:= stalled ->
            Owner ! {self(), expired},
            receive inspect -> ok after 1000 -> error(no_inspection) end
    end,
    {monitors, []} = process_info(self(), monitors),
    receive Any -> error({leak, Any}) after 0 -> ok end.

%% Both calls leave the caller before the first admission.
-spec point(pid(), integer()) -> reference().
point(P, Value) ->
    receive {'$gen_cast', {application, P, Ref, _, 5, call, {sample, Value}}} -> Ref
    after 1000 -> error(no_point) end.

%% A marker refusal prevents release even after both admissions.
-spec fence(atom(), pid(), reference(), pid(), reference()) -> ok.
fence(Outcome, A, Left, B, Right) ->
    receive
        {'$gen_cast', {application, Anchor, Ref, _, 5, {rectangle, {1, 2, 4, 2}, consumed}, {sync}}} ->
            receive ready -> error(early_release) after 0 -> ok end,
            case Outcome of
                stale -> Anchor ! {domain_result, self(), Ref, {error, stale}};
                ready ->
                    Anchor ! {domain_result, self(), Ref, ok},
                    receive ready -> ok after 1000 -> error(no_release) end,
                    A ! {domain_result, self(), Left, {answer, 10}},
                    B ! {domain_result, self(), Right, {answer, 20}}
            end
    after 1000 -> error(no_marker) end,
    ok.

%% Equal physical coordinates cannot make two namespaces interchangeable.
-spec identity_test() -> ok.
identity_test() ->
    Other = spawn_link(fun() -> receive stop -> ok end end),
    Anchor = endpoint(self(), left, 5, 1, 4),
    Bad = [endpoint(Other, right, 5, 1, 1), endpoint(self(), right, 6, 1, 1),
           endpoint(self(), right, 5, 2, 1), endpoint(self(), other, 5, 1, 1)],
    try
        lists:foreach(fun(P) ->
            ?assertError(mixed_target, hls_domain_batch:send([{Anchor, {sample, 1}}, {P, {sample, 2}}], {sync}, 1000))
        end, Bad),
        receive {'$gen_cast', _} -> error(partial_delivery) after 0 -> ok end
    after
        [gen_server:stop(P) || P <- [Anchor | Bad]],
        Other ! stop
    end.
