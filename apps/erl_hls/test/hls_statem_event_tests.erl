-module(hls_statem_event_tests).
-moduledoc "Checks internal-step priority and private scheduler storage.".
-include_lib("eunit/include/eunit.hrl").

%% A phase change must enter first, run the whole burst, then retry old input.
-spec phase_entry_and_internal_events_precede_postponed_input_test() -> ok.
phase_entry_and_internal_events_precede_postponed_input_test() ->
    {ok, Pid} = hls_statem:start_link(hls_statem_event_fixture, [], [{mailbox_capacity, 4}]),
    try
        hls_statem:cast(Pid, {later, 99}),
        hls_statem:cast(Pid, {start, 3}),
        ok = hls_statem:connect(Pid, #{out => self()}),
        ?assertEqual([1, 2, 3, 99], [receive {'$gen_cast', {value, V}} -> V after 1000 -> timeout end || _ <- lists:seq(1, 4)]),
        #{data := {cell, 0, 99}, postponed := 0} = hls_statem:info(Pid),
        ok
    after hls_statem:stop(Pid) end.

%% The event name occupies private state without altering the record's wire codec.
-spec generated_event_storage_test() -> ok.
generated_event_storage_test() ->
    Interface = hls_actor_interface:from_module(hls_statem_event_fixture),
    ?assertEqual(8, maps:get(continuation_width, Interface)),
    Generated = iolist_to_binary(xls_parse:to_xls("apps/erl_hls/test/hls_statem_event_fixture.erl")),
    ?assertNotEqual(nomatch, binary:match(Generated, <<"next_event: u8">>)),
    ok.

%% The packed interface exposes the reply route even for actors without ordinary outputs.
-spec implicit_reply_interface_test() -> ok.
implicit_reply_interface_test() ->
    #{outputs := [reply]} = hls_actor_interface:from_module(hls_statem_reply_fixture),
    #{outputs := [out, reply]} = hls_actor_interface:from_module(hls_domain_actor_fixture),
    #{outputs := [out]} = hls_actor_interface:from_module(hls_statem_event_fixture),
    ok.

%% Two postponed reads survive several phase entries without using either bounded caller handle.
-spec postponed_calls_retry_in_order_test() -> ok.
postponed_calls_retry_in_order_test() ->
    {ok, Pid} = hls_statem:start_link(hls_statem_reply_fixture, [], [{mailbox_capacity, 4}, {outputs, #{reply => self()}}]),
    try
        First = gen_server:send_request(Pid, {read, 1}),
        Second = gen_server:send_request(Pid, {read, 1}),
        #{postponed := 2} = hls_statem:info(Pid),
        ?assertEqual(timeout, gen_server:wait_response(First, 0)),
        ?assertEqual(timeout, gen_server:wait_response(Second, 0)),
        Held = gen_server:send_request(Pid, {wait, 12}),
        ok = hls_statem:admit_cast(Pid, {release, 0}),
        ?assertEqual({reply, {report, 12}}, gen_server:receive_response(Held, 1000)),
        ?assertEqual({reply, {report, 12}}, gen_server:receive_response(First, 1000)),
        ?assertEqual({reply, {report, 12}}, gen_server:receive_response(Second, 1000))
    after hls_statem:stop(Pid) end.

%% The shared action vocabulary rejects queues and undeclared names on both adapters.
-spec bounded_action_vocabulary_test() -> ok.
bounded_action_vocabulary_test() ->
    ?assertError({undeclared_hls_continuation, missing},
        hls_callback_actions:split([{next_event, internal, missing}], statem, [drain])),
    ?assertError({invalid_hls_callback_actions, statem, _},
        hls_callback_actions:split([{next_event, internal, drain}, {reply, 1, {result, 0}}], statem, [drain])),
    ?assertError({invalid_hls_callback_actions, statem, _},
        hls_callback_actions:split([{next_event, internal, drain}, {next_event, internal, drain}], statem, [drain])).
