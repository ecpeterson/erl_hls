-module(hls_set_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

%% A ninth member crosses the byte boundary in the Erlang little-endian codec.
-spec codec_test() -> ok.
codec_test() ->
    Names = [i,h,g,f,e,d,c,b,a],
    T = hls_set:set(hls_enum:enum(Names)),
    ?assertEqual(9, hls_type:value_width(T)),
    ?assertEqual([], hls_type:zero(T)),
    lists:foreach(fun(Mask) ->
        Value = lists:sort([Name || {Bit, Name} <- lists:enumerate(0, Names),
                                    Mask band (1 bsl Bit) =/= 0]),
        ?assertEqual(<<Mask:9/little>>, hls_type:pack_exact(Value, T)),
        ?assertEqual({Value, <<5:3>>}, hls_type:unpack(<<Mask:9/little, 5:3>>, T))
    end, lists:seq(0,511)).

%% Unknown members, repeated members and noncanonical lists cannot round-trip exactly.
-spec malformed_set_test_() -> [term()].
malformed_set_test_() ->
    T = hls_set:set(hls_enum:enum([red, green])),
    [?_assertError({invalid_hls_set_value, Value, [red, green]}, hls_type:pack(Value, T))
        || Value <- [[unknown], [red, red], [red, green], 3]].

%% Identical widths do not make differently ordered codebooks interchangeable.
-spec incompatible_sets_test() -> ok.
incompatible_sets_test() ->
    Decls = ["-module(incompatible_sets).", "-hls_data(cell).", "-hls_tags([]).",
        "-type first() :: a | b.", "-type second() :: b | a.",
        "-record(cell, {x = hls_type:zero() :: hls_set:set(first()),"
        " y = hls_type:zero() :: hls_set:set(second())}).",
        "root(C) -> hls_set:union(C#cell.x, C#cell.y)."],
    Forms = [begin {ok, Tokens, _} = erl_scan:string(S),
                   {ok, Form} = erl_parse:parse_form(Tokens), Form end || S <- Decls],
    ?assertException(error, {incompatible_xls_set, _, _, _}, xls_helpers:prepare(Forms, [{root,1}])).
