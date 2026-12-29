-module(hls_protocol_arithmetic_tests).
-moduledoc "Fresh-source sharing checks reject ambiguous ownership and unsupported source families before emission.".
-include_lib("eunit/include/eunit.hrl").

%% Only the ungrouped site can use the original module's tick ABI.
-spec separate_actors_test_() -> term().
separate_actors_test_() ->
    {timeout, 60, fun() ->
        Config = #{sources => [{"apps/hls_fabric/test/hls_protocol_arithmetic_fixture.erl", []}],
                   topology => {hls_protocol_arithmetic_fixture, topology, [3]}, actor_limit => 3},
        Program = hls_protocol_transport:prepare(Config),
        Place = fun(Members) ->
            Build = hls_protocol_transport:plan(Program, #{arithmetic_groups => [Members]}),
            hls_protocol_transport:separate_actors(Build)
        end,
        {_, AllShared} = Place([0, 1, 2]),
        ?assertEqual(#{}, AllShared),
        {Mixed, Owners} = Place([0, 1]),
        ?assertEqual(#{<<"actors/actor_0.x">> => <<"owner_actor_0">>}, Owners),
        #{files := Files} = hls_protocol_transport:emit(Mixed),
        ?assertEqual(["actors/receiver_2.x"], [Path || {Path, Data} <- maps:to_list(Files),
            binary:match(iolist_to_binary(Data), <<"import actor_0.binding as actor_tick;">>) =/= nomatch])
    end}.

%% Plans originate in an actual ordinary source compilation; indices follow the whole topology.
-spec source_bound_groups_test() -> ok.
source_bound_groups_test() ->
    A = hls_local_actor:prepare("apps/hls_fabric/test/hls_protocol_arithmetic_fixture.erl", []),
    M = hls_protocol_arithmetic_fixture,
    Bundle = #{topology => #{actors => [#{id => I, module => M} || I <- [a,b,c]]}, modules => #{M => A}},
    [#{members := [2,0], cursor_bits := 1}] = hls_protocol_arithmetic:plan([[c,a]], Bundle, [0,1,2]),
    [#{cursor_bits := 2}] = hls_protocol_arithmetic:plan([[a,b,c]], Bundle, [0,1,2]),
    ?assertEqual([], hls_protocol_arithmetic:plan([], Bundle, [0,1,2])),
    ?assertError({hls_diagnostic, #{stage := arithmetic, code := arithmetic_group_size,
        context := #{group := 0, actors := [a]}}},
        hls_protocol_arithmetic:plan([[a]], Bundle, [0,1,2])),
    ?assertError({hls_diagnostic, #{code := overlapping_arithmetic_groups,
        context := #{conflicts := [#{actor := a, groups := [0,0]}]}}},
        hls_protocol_arithmetic:plan([[a,a]], Bundle, [0,1,2])),
    ?assertError({hls_diagnostic, #{code := overlapping_arithmetic_groups,
        context := #{conflicts := [#{actor := b, groups := [0,1]}]}}},
        hls_protocol_arithmetic:plan([[a,b],[b,c]], Bundle, [0,1,2])),
    ?assertError({hls_diagnostic, #{code := arithmetic_member_not_native, context := #{actor := c, group := 0}}},
        hls_protocol_arithmetic:plan([[a,c]], Bundle, [0,1])),
    ?assertError({hls_diagnostic, #{code := arithmetic_member_not_native, context := #{actor := missing, group := 0}}},
        hls_protocol_arithmetic:plan([[a,missing]], Bundle, [0,1,2])),
    ?assertError({hls_diagnostic, #{code := invalid_arithmetic_groups, context := #{value := all}}},
        hls_protocol_arithmetic:plan(all, Bundle, [0,1,2])),
    Other = hls_local_actor:prepare("apps/hls_fabric/test/hls_local_actor_fixture.erl", []),
    Mixed = Bundle#{topology := #{actors => [#{id => a,module => M},#{id => b,module => other}]}, modules := #{M => A,other => Other}},
    ?assertError({hls_diagnostic, #{code := incompatible_arithmetic_group, context := #{actors := [a,b]}}},
        hls_protocol_arithmetic:plan([[a,b]], Mixed, [0,1])),
    Unsupported = Bundle#{modules := #{M => Other}},
    ?assertError({hls_diagnostic, #{code := unsupported_shared_completion, context := #{module := M, group := 0}}},
        hls_protocol_arithmetic:plan([[a,b]], Unsupported, [0,1,2])),
    Groups = hls_protocol_arithmetic:plan([[a,b]], Bundle, [0,1,2]),
    ?assertEqual(A, hls_protocol_arithmetic:select(2, Groups, A)),
    #{completion := #{mode := shared, group := 0}} = hls_protocol_arithmetic:select(0, Groups, A),
    ok.
