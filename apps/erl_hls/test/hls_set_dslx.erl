-module(hls_set_dslx).
-moduledoc false.
-export([write/1]).

-doc "Checks every pair of three-member sets through the emitted actor against the BEAM callback.".
-spec write(file:filename()) -> ok.
write(Stage) ->
    M = hls_set_fixture,
    Artifact = xls_parse:to_artifact("apps/erl_hls/test/hls_set_fixture.erl"),
    {ok, active, Initial} = M:init([]),
    Sets = lists:foldl(fun(X, Acc) -> Acc ++ [[X | Tail] || Tail <- Acc] end,
                      [[]], [write, read, audit]),
    Cases = [begin
        Request = {request, A, B},
        {active, Cell, consume} = M:active(cast, Request, Initial),
        io_lib:format("  assert_eq(probe(u6:~B), u12:~B);\n",
            [hls_codec:unsigned(M:pack(Request)), hls_codec:unsigned(M:pack(Cell))])
    end || A <- Sets, B <- Sets],
    Probe = """

pub fn probe(payload: u6) -> u12 {
  let message = axis::pack(Tag::REQUEST as u8, hls_bits::frame_payload(payload));
  let (_, cell, _, _, failure) = dispatch(message, Phase::ACTIVE, initial_actor_state().data);
  (hls_failure::failed(failure) as u1) ++ bits_from_cell(cell)
}
#[test]
fn all_pairs() {
""",
    Bytes = [xls_emitted:bytes(Artifact), Probe, "\n", Cases, "}\n"],
    xls_emitted:write(xls_emitted:with_bytes(Artifact, Bytes), filename:join(Stage, "atom_sets.x")).
