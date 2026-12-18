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
        #{actors := #{a := A, b := B, c := C}, fence := #{size := 2, capacity := 1, error_bits := 16}} =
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
    %% two-bit indices and sixteen diagnostic bits regardless of frame width.
    ?assertEqual(52, hls_domain_fence:storage(BoundPair)),
    [?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
        hls_domain_fence:enable(Pair#{fence_capacity => N}, Ingress, Plan)) || N <- [0, 3, 1.5]],
    Reject = fun(Decl, Bound) ->
        ?assertError({hls_diagnostic, #{code := invalid_rectangle_fence}},
            hls_domain_fence:enable(#{rectangle_fence => Decl}, Ingress, Bound))
    end,
    Reject({unknown, status, installed, refused}, Plan),
    Reject({pair, release, installed, refused}, Plan),
    Reject({pair, status, refused, installed}, Plan),
    Reject({pair, status, installed, refused},
        Plan#{actors := Actors#{c := C#{pending_calls := 2}}}).

%% Keep both nine-bit address ranges. Only target membership changes the mask.
-spec wide_target_test_() -> term().
wide_target_test_() ->
    {timeout, 120, fun() ->
        ?assertEqual(80, storage([0, 256])),
        ?assertEqual(590, storage(lists:seq(0, 256)))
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
