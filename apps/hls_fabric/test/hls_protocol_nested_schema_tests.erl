-module(hls_protocol_nested_schema_tests).
-moduledoc "Check nested startup and ingress layouts against a one-word receiver.".
-include_lib("eunit/include/eunit.hrl").

%% Two record boundaries fall inside a byte. Only the nineteen value bits vary.
-spec nested_frame_test() -> ok.
nested_frame_test() ->
    Actor = receiver(delta, "hls_nums:sN(11)"),
    Message = {message, 5, {sample, {reading, -21, true}, 2}, 3},
    <<Frame:64/little>> = <<1, 0, 0, 3, 5:3, -21:11/little, 1:1, 2:2, 3:2, 0:13>>,
    <<Mask:64/little>> = <<-1:32, 0:19, -1:13>>,
    ?assertEqual([Frame], hls_protocol_schema:frames(Actor, [Message])),
    ?assertMatch([#{mask := Mask, value := 16#03000001}], hls_protocol_schema:domains(Actor, [message])),
    Invalid = {other, -21, true},
    ?assertError({invalid_hls_record_value, reading, Invalid},
        hls_protocol_schema:frames(Actor, [{message, 5, {sample, Invalid, 2}, 3}])).

%% A field rename or signedness change leaves every bit position unchanged.
-spec nested_identity_test() -> ok.
nested_identity_test() ->
    Domain = fun(Name, Type) ->
        [D] = hls_protocol_schema:domains(receiver(Name, Type), [message]),
        D
    end,
    Original = Domain(delta, "hls_nums:sN(11)"),
    lists:foreach(fun(Other) ->
        ?assertEqual(maps:with([mask, value], Original), maps:with([mask, value], Other)),
        ?assertNotEqual(maps:get(schema_sha256, Original), maps:get(schema_sha256, Other))
    end, [Domain(offset, "hls_nums:sN(11)"), Domain(delta, "hls_nums:uN(11)")]).

%% Nesting an unsupported vector must still diagnose the leaf provider.
-spec unsupported_leaf_test() -> ok.
unsupported_leaf_test() ->
    Actor = receiver(delta, "hls_vec:vector(hls_nums:uN(3), 2)"),
    Message = {message, 5, {sample, {reading, [1, 2], true}, 2}, 3},
    lists:foreach(fun(Check) ->
        ?assertError({hls_diagnostic, #{stage := schema, code := unsupported_protocol_schema_codec,
            context := #{type := {hls_type, hls_vec, vector, _}}}}, Check())
    end, [fun() -> hls_protocol_schema:domains(Actor, [message]) end,
          fun() -> hls_protocol_schema:frames(Actor, [Message]) end]).

%% Vary the innermost field while keeping both outer declarations fixed.
-spec receiver(atom(), string()) -> hls_local_actor:artifact().
receiver(Name, Type) ->
    Values = [{reading, [{Name, Type}, {valid, "hls_bool:bool()"}]},
              {sample, [{reading, "#reading{}"}, {mode, "hls_nums:uN(2)"}]}],
    Message = {message, [{id, "hls_nums:uN(3)"}, {sample, "#sample{}"}, {count, "hls_nums:uN(2)"}]},
    hls_protocol_schema_test_source:compile([Message], Values, hls_frame_layout:new(1)).
