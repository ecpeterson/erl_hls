-module(xls_cross_actor_tags_dslx).
-moduledoc "Exercises a shared helper under two different actor wire contracts in one XLS module graph.".
-export([write/1]).

-doc "Writes both generated actors into the same import root and compares their publications with BEAM.".
-spec write(file:filename()) -> ok.
write(Stage) ->
    Left = xls_remote_selection_fixture, Right = xls_remote_reversed_fixture,
    true = Left:pack_tag(value) =/= Right:pack_tag(value),
    lists:foreach(fun(Module) ->
        Name = atom_to_list(Module),
        Source = filename:join("apps/erl_hls/test", Name ++ ".erl"),
        Artifact = xls_parse:to_artifact(Source),
        xls_emitted:write(xls_emitted:with_bytes(Artifact, [xls_emitted:bytes(Artifact), probe()]),
            filename:join(Stage, Name ++ ".x"))
    end, [Left, Right]),
    file:write_file(filename:join(Stage, "cross_actor_tags.x"), [
        "import ", atom_to_list(Left), ";\nimport ", atom_to_list(Right), ";\n",
        "#[test]\nfn separate_wire_contracts() {\n",
        [assertion(Module, Input) || Module <- [Left, Right], Input <- [0, 1, 16#81234567]],
        "}\n"
    ]).

%% All application logic and frame encoding come from the generated actor.
-spec probe() -> binary().
probe() ->
    <<"
pub fn published(input: u32) -> (u8, u32, u8, u32, bool) {
    let entry = enter(Phase::SELECTING, Phase::SELECTING, Cell { value: input });
    let frame = entry_effect(entry.effects, u8:0).frame;
    let message = Value { value: input };
    let (echoed, failure) = xls_remote_selector::message((Tag::VALUE, message, bits_from_value(message)));
    (frame.header.op, frame.payload as u32, echoed.0 as u8, echoed.2,
     failure == hls_failure::NONE && entry.failure == hls_failure::NONE && entry_effect_count(entry.effects) == u8:1)
}
">>.

%% Compare the raw emitted wire tag and payload with the actor's own BEAM codec.
-spec assertion(module(), non_neg_integer()) -> iodata().
assertion(Module, Input) ->
    {_State, [{cast, out, Message}]} = Module:selecting(enter, selecting, {cell, Input}),
    Tag = Module:pack_tag(element(1, Message)),
    Payload = hls_codec:unsigned(Module:pack(Message)),
    io_lib:format("  assert_eq(~s::published(u32:~B), (u8:~B, u32:~B, u8:~B, u32:~B, true));\n",
        [Module, Input, Tag, Payload, Tag, hls_codec:unsigned(Module:pack({value, Input}))]).
