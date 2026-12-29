-module(hls_domain_fence_tests).
-moduledoc "Checked rectangle call admission on a named target.".
-include_lib("eunit/include/eunit.hrl").

%% The two targets accept the same tags, but bind different recipient masks.
-spec config() -> map().
config() ->
    #{sources => [{"apps/hls_fabric/test/hls_domain_fence_fixture.erl", []}],
      topology => {hls_domain_fence_fixture, topology, []}, actor_limit => 3, control => rectangle}.

%% Keep the normal public writer in the test. Its bundle must serve both endpoints.
-spec binding_test_() -> term().
binding_test_() -> {timeout, 120, fun binding/0}.

%% Recover the retained host interface and issue a checked call to a peer using
%% a representative outside the selected area. The other target stays point-only.
-spec binding() -> ok.
binding() ->
    Root = filename:join("_build", "fence-" ++ integer_to_list(erlang:system_time(nanosecond))),
    try
        Opts = #{rectangle_fence => {pair, status, installed, refused}},
        #{} = hls_protocol_domain:write_stream(config(), Root, Opts),
        #{actors := #{a := A, b := B, c := C}, fence := #{size := 2, capacity := 1, error_bits := 11}} =
            hls_domain_wire:load(filename:join(Root, "domain/interface.etf")),
        [begin
            #{ingress := #{status := #{fence := {3, 1}}, release := #{rectangle := {3, 1}}}} = Actor,
            {_, Replies} = hls_domain_wire:request(Actor, {fence, {2, 0, 2, 0}}, {status}, 1, 1, 1, 0),
            ?assertEqual([installed, refused], lists:sort(Replies))
        end || Actor <- [A, C]],
        ?assertError({unsupported_rectangle_fence, status},
            hls_domain_wire:request(B, {fence, {2, 0, 2, 0}}, {status}, 1, 1, 1, 0)),
        {_, _} = hls_domain_wire:request(B, call, {status}, 1, 1, 1, 0),
        ok
    after
        file:del_dir_r(Root)
    end.

%% Reject unknown targets, casts, data-carrying success records and divergent
%% slot allocations before an invalid ABI can be bound into hardware.
-spec validation_test() -> ok.
validation_test() ->
    Build = hls_protocol_transport:plan(config()),
    #{ingress := Ingress} = Descriptor = hls_protocol_transport:descriptor(Build),
    #{actors := Actors = #{c := C}} = Plan = hls_domain_stream:bind(Descriptor),
    ?assertEqual(Plan, hls_domain_fence:enable(#{}, Ingress, Plan)),
    Pair = #{rectangle_fence => {pair, status, installed, refused}},
    BoundPair = hls_domain_fence:enable(Pair#{fence_capacity => 2}, Ingress, Plan),
    %% Each lane needs two members, three status bits, a one-bit key, two
    %% two-bit indices and eleven diagnostic bits regardless of frame width.
    ?assertEqual(42, hls_domain_fence:storage(BoundPair)),
    [?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
        hls_domain_fence:enable(Pair#{fence_capacity => N}, Ingress, Plan)) || N <- [0, 3, 1.5]],
    Reject = fun(Decl, Bound) ->
        ?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
            hls_domain_fence:enable(#{rectangle_fence => Decl}, Ingress, Bound))
    end,
    Reject([], Plan),
    Reject([bad], Plan),
    Reject([{pair, status, installed, refused}, {pair, status, installed, refused}], Plan),
    Reject([{pair, status, installed, refused}, {single, release, installed, refused}], Plan),
    Reject({unknown, status, installed, refused}, Plan),
    %% A release-only target may share a selector and actors with the status
    %% target. Its name cannot authorize collection of the other's replies.
    #{targets := Targets} = Ingress,
    [PairTarget] = [T || T = #{id := pair} <- Targets],
    Alias = PairTarget#{id := owner, schemas := [release]},
    Shared = Ingress#{targets := [Alias, PairTarget#{schemas := [status]} | Targets -- [PairTarget]]},
    ?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
        hls_domain_fence:enable(#{rectangle_fence => {owner, status, installed, refused}}, Shared, Plan)),
    Reject({pair, release, installed, refused}, Plan),
    Reject({pair, status, refused, installed}, Plan),
    Reject({pair, status, installed, refused},
        Plan#{actors := Actors#{c := C#{pending_calls := 2}}}).

%% Keep both nine-bit address ranges. Only target membership changes the mask.
-spec wide_target_test_() -> term().
wide_target_test_() ->
    {timeout, 120, fun() ->
        ?assertEqual(70, storage([0, 256])),
        ?assertEqual(580, storage(lists:seq(0, 256)))
    end}.

%% Inspect source storage before materializing any clocked network.
-spec storage([0..256]) -> non_neg_integer().
storage(Columns) ->
    Config = (config())#{topology := {hls_domain_fence_fixture, wide, [Columns]}, actor_limit := 257},
    Build = hls_protocol_transport:plan(Config),
    #{ingress := Ingress} = Descriptor = hls_protocol_transport:descriptor(Build),
    Options = #{rectangle_fence => {workers, status, installed, refused}, fence_capacity => 2},
    Stream = hls_domain_fence:enable(Options, Ingress, hls_domain_stream:bind(Descriptor)),
    hls_domain_fence:storage(Stream).

%% Three requests share three physical members and five call slots. Both
%% checks on the singleton must be interchangeable at the return port.
-spec mixed_test_() -> term().
mixed_test_() -> {timeout, 120, fun mixed/0}.

%% Derived widths and independent host schemas must survive the public writer.
-spec mixed() -> ok.
mixed() ->
    Root = filename:join("_build", "fence-" ++ integer_to_list(erlang:system_time(nanosecond))),
    #{sources := Pair} = Config = config(),
    Mixed = Config#{sources := [{"apps/hls_fabric/test/hls_domain_audit_fixture.erl", []} | Pair],
                   topology := {hls_domain_fence_fixture, mixed, []}},
    Calls = [{pair, status, installed, refused}, {single, audit, passed, violation},
             {single, recheck, passed, violation}],
    Opts = #{rectangle_fence => Calls, fence_capacity => 5},
    try
        #{units := [#{module := <<"owner_actor_0">>}, #{module := <<"owner_actor_1">>},
                    #{module := <<"domain_stream_core">>}]} =
            hls_protocol_domain:write_stream(Mixed, Root, Opts#{actor_compilation => separate}),
        #{actors := #{a := A, b := B, c := C}, fence :=
          #{size := 3, capacity := 5, error_bits := 37, key_bits := 2,
            replies := #{0 := #{bits := 11, port := 0}, 1 := #{bits := 37, port := 1},
                         2 := #{bits := 11, port := 0}}}} = Bound =
            hls_domain_wire:load(filename:join(Root, "domain/interface.etf")),
        ?assertEqual(250, hls_domain_fence:storage(Bound)),
        ?assertEqual([status], checks(A)),
        ?assertEqual([audit, recheck], checks(B)),
        ?assertEqual([status], checks(C)),
        [begin
            {_, Replies} = hls_domain_wire:request(B, {fence, {0, 0, 2, 0}}, {Tag}, 1, 1, 1, 2),
            ?assertEqual([passed, violation], lists:sort(Replies))
        end || Tag <- [audit, recheck]],
        incompatible(Mixed, Opts)
    after
        file:del_dir_r(Root)
    end.

%% Inspect the addresses available to each endpoint, including unselected peers.
-spec checks(map()) -> [atom()].
checks(#{ingress := Ins}) -> lists:sort([Tag || Tag := #{fence := _} <- Ins]).

%% One additional request on B cannot create three new slots or give the
%% same sender a second format which the collector would have to remember.
-spec incompatible(map(), map()) -> ok.
incompatible(Mixed, Opts) ->
    #{ingress := Ingress} = Descriptor =
        hls_protocol_transport:descriptor(hls_protocol_transport:plan(Mixed)),
    #{actors := Actors = #{b := B}} = Plan = hls_domain_stream:bind(Descriptor),
    ?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
        hls_domain_fence:enable(Opts#{fence_capacity := 6}, Ingress, Plan)),
    #{contract := Contract = #{calls := Calls}, schemas := Schemas = #{passed := Passed}} = B,
    Changed = B#{contract := Contract#{calls := Calls#{recheck := [different, violation]}},
                 schemas := Schemas#{different => Passed#{selector := 99}}},
    ?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
        hls_domain_fence:enable(Opts#{rectangle_fence := [{single, audit, passed, violation},
                                                          {single, recheck, different, violation}]},
                                Ingress, Plan#{actors := Actors#{b := Changed}})).
