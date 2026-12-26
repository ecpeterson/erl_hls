-module(hls_domain_audit_fixture).
-moduledoc "Two checks with a common reply format, separate from the neighboring workers.".
-behaviour(hls_statem).
-compile({parse_transform, hls_pack}).
-export([init/1, idle/3, inspect/3]).
-hls_data(cell).
-hls_phases([idle, inspect]).
-hls_outputs([events, reply]).
-hls_reply_port(reply).
-hls_pending_calls(3).
-hls_tags([audit, recheck, violation, passed, sampled, sample]).
-hls_continuations([resume]).
-hls_mailbox_capacity(2).
-hls_replies([{audit, [passed, violation]}, {recheck, [passed, violation]}]).

%% The first audit fails. Rechecking after the report succeeds.
-record(cell, {seen = false :: boolean()}).
-record(audit, {}).
-record(recheck, {}).
-record(passed, {}).
%% Use two payload words and a partial final byte.
-record(violation, {code = 0 :: hls_nums:uN(37)}).
%% A diagnostic stream occupies the first output port.
-record(sample, {}).
-record(sampled, {seen = false :: boolean()}).

-doc "Start with an outstanding violation.".
-spec init([]) -> {ok, idle, #cell{}}.
init([]) -> {ok, idle, #cell{}}.

-doc "Report one outstanding violation. A separate diagnostic cast can inspect the state.".
-spec idle(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
    (cast, #sample{}, #cell{}) -> hls_statem:cast_result(#cell{});
    ({call, hls_gs:from()}, #audit{} | #recheck{}, #cell{}) -> hls_statem:call_result(#cell{}).
idle(enter, _, S) -> {S, []};
idle(cast, #sample{}, S) -> {inspect, S, consume, [{next_event, internal, resume}]};
idle({call, From}, #audit{}, S = #cell{seen = false}) ->
    {idle, S#cell{seen = true}, consume, [{reply, From, #violation{code = 16#1f12345678}}]};
idle({call, From}, #audit{}, S) -> {idle, S, consume, [{reply, From, #passed{}}]};
idle({call, From}, #recheck{}, S = #cell{seen = false}) ->
    {idle, S, consume, [{reply, From, #violation{code = 1}}]};
idle({call, From}, #recheck{}, S) -> {idle, S, consume, [{reply, From, #passed{}}]}.

-doc "Publish one diagnostic in response to a sample.".
-spec inspect(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
    (internal, resume, #cell{}) -> hls_statem:internal_result(#cell{}).
inspect(enter, _, S) -> {S, [{cast, events, #sampled{seen = S#cell.seen}}]};
inspect(internal, resume, S) -> {idle, S, consume}.
