-module(hls_set_dslx).
-moduledoc false.
-export([write/1]).

-doc "Check set algebra and one entry under both egress readiness values against BEAM.".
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
    Dispatch = [entry(Set, Ready) || Set <- Sets, Ready <- [0, 1]],
    Bytes = [xls_emitted:bytes(Artifact), Probe, "\n", Cases, "}\n", entry_probe(),
        "\n#[test]\nfn ordered_head() {\n",
        [io_lib:format("  assert_eq(entry_probe(u4:~B), u16:~B);\n", [In, Out])
         || {In, Out} <- Dispatch], "}\n"],
    ok = xls_emitted:write(xls_emitted:with_bytes(Artifact, Bytes), filename:join(Stage, "atom_sets.x")),
    file:write_file(filename:join(Stage, "atom_sets_tb.sv"), [
        "module atom_sets_tb;\nreg [3:0] payload; wire [15:0] out;\n",
        "atom_sets dut(.payload(payload), .out(out));\ninitial begin\n",
        [io_lib:format("payload=4'd~B; #1; if(out !== 16'd~B) $fatal(1, \"entry ~B: %h\", out);\n",
            [In, Out, In]) || {In, Out} <- Dispatch],
        "$display(\"PASS: 16 set entry witnesses\"); $finish;\nend\nendmodule\n"]).

%% The actor selects the recipient. An unaccepted cast leaves the entire entry pending.
-spec entry([atom()], 0 | 1) -> {non_neg_integer(), non_neg_integer()}.
entry(Set, Ready) ->
    M = hls_set_fixture,
    {ok, active, Initial} = M:init([]),
    {active, Cell, consume} = M:active(cast, {request, Set, []}, Initial),
    {Next, Actions} = M:active(enter, active, Cell),
    {Pending, Data, Valid, Port, Value} = case Actions of
        [] -> {0, Next, 0, 0, 0};
        [_] when Ready =:= 0 -> {1, Cell, 0, 0, 0};
        [{cast, Name, Report}] ->
            #{outputs := Outputs} = hls_actor_interface:from_module(M),
            {Index, Name} = lists:keyfind(Name, 2, lists:enumerate(0, Outputs)),
            {0, Next, 1, Index, hls_codec:unsigned(M:pack(Report))}
    end,
    <<Mask:3, _/bitstring>> = M:pack(Cell),
    <<Remaining:3, _/bitstring>> = M:pack(Data),
    <<Observation:16>> = <<0:1, Pending:1, Remaining:3, Valid:1, Port:8, Value:2>>,
    {(Mask bsl 1) bor Ready, Observation}.

%% Observe one entry, masking the unspecified output fields of an idle or blocked egress.
-spec entry_probe() -> string().
entry_probe() -> """

pub fn entry_probe(payload: u4) -> u16 {
  let initial = initial_machine();
  let data = Cell { both: payload[1+:u3], ..initial.data };
  let machine = Machine { data, ..initial };
  let step = machine_step(machine, zero!<axis::Frame>(), false, payload as bool);
  let output = if step.egress_valid {
    (step.egress.port as u8) ++ report_from_bits(step.egress.frame.payload).permission
  } else { u10:0 };
  (hls_failure::failed(step.machine.failure) as u1) ++ step.machine.enter_pending ++
    step.machine.data.both ++ step.egress_valid ++ output
}
""".
