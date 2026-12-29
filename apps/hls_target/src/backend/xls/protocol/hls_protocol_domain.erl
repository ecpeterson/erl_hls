-module(hls_protocol_domain).
-moduledoc """
Compiles a source-protocol network behind a reset/incarnation boundary.
The runtime lifecycle kernel is ordinary Erlang compiled through its own
service adapter. This composer adds physical completion observations and
local-network gates, not another lifecycle algorithm. Instantiate separate emitted
cores for independent domains. Explicit partition emission requires an external
incarnation-fenced crossing owner; bare crossing wires do not support independent reset.
""".

%% Checked source composition and portable external-tool input.
-export([
    emit/1, emit/2, emit_partition/1, write/2, write_stream/2, write_stream/3, write_partition/2
]).
%% Internal compiler composition from one retained source snapshot.
-export([
    emit_partition_plan/1, emit_partition_plan/2,
    emit_partition_stream_plan/1, emit_partition_stream_plan/2
]).
-export_type([result/0, codecs/0, stream_options/0]).

-doc "Optional rectangle collection and actor compilation choices for write_stream/3.".
-type stream_options() :: #{
    rectangle_fence => hls_domain_fence:declaration() | [hls_domain_fence:declaration(), ...],
    fence_capacity => pos_integer(),
    actor_compilation => inline | separate
}.

-doc "Retained lifecycle field descriptors resolved from the compiled kernel; host codecs need no compiler or source lookup.".
-type codecs() :: #{
    operation := hls_type:descriptor(),
    phase := hls_type:descriptor(),
    status := hls_type:descriptor(),
    action := hls_type:descriptor(),
    fault := hls_type:descriptor()
}.

-doc "Named clock ports and the exact underlying network. This boundary establishes neither native fit nor distributed progress.".
-type result() :: #{
    network := hls_protocol_network:manifest(),
    crossings := [xls_protocol_network:crossing()],
    stream => hls_domain_stream:plan(),
    transport => map(),
    runtime_interface => map(),
    inputs := [{string(), pos_integer()}],
    outputs := [{string(), pos_integer()}],
    codecs := codecs(),
    frame_payload_words := hls_frame_layout:words(),
    startup := silent_source_initialization,
    fence := no_future_external_transfer,
    eligible := false
}.

-doc """
Render a closed recovery domain with rectangle ingress and automatic execution.
Each incarnation consumes its declared startup casts before admission. Setup must
finish without publishing effects. A publication or source fault fails initialization.
Postponed startup can block readiness indefinitely.

Application traffic carries the current incarnation. Previously accepted output
is irrevocable. Optional process inspection requires the matching ready incarnation
and a native actor address. Other reads return zero. The control adapter requires
at least ten payload words. Use emit_partition/1 for a crossing placement.
""".
-spec emit(hls_source_config:network() | file:filename()) -> hls_generated_files:output(result()).
emit(Config) -> compose(Config, raw).

-doc "Renders the raw domain and optionally retains checked framed actor bindings for a surrounding composer. The stream mode checks unique addressed ingress and external ports without introducing a second actor network.".
-spec emit(hls_source_config:network() | file:filename(), raw | stream) ->
    hls_generated_files:output(result()).
emit(Config, Mode) when Mode =:= raw; Mode =:= stream -> compose(Config, Mode).

-doc "Renders a raw native_actors partition with local lifecycle management, canonical crossing ports and retained crossing descriptors. Requires an external owner which binds both endpoint incarnations, excludes old data/credits and retires retained crossing ownership before reuse. Bare wires are not an independent-reset protocol. Incoming transfers and reverse readiness close outside ready; crossing faults enter domain failure. Partitioned domains require an empty startup list.".
-spec emit_partition(hls_source_config:network() | file:filename()) ->
    hls_generated_files:output(result()).
emit_partition(Config) -> compose(Config, partition).

-doc "Internal compiler-facing partition emission from an unchanged opaque transport build. The caller must derive native placement from one prepared source snapshot, retain its source modules, and provide an external incarnation-fenced crossing owner. Requires a proper partition, at least ten frame payload words, rectangle ingress and silent initialization. Execution is automatic; this does not accept saved or caller-edited plan maps.".
-spec emit_partition_plan(hls_protocol_transport:build()) -> hls_generated_files:output(result()).
emit_partition_plan(Build) -> emit_partition_plan(Build, none).

-doc "Emits a retained partition with none or process inspection. The passive address uses global actor IDs; an exact ready inspect_incarnation is required before app_inspect_value can expose local process metadata. Unknown and nonlocal addresses return zero. No additional actor state or debug packet transport is supplied.".
-spec emit_partition_plan(hls_protocol_transport:build(), none | process) ->
    hls_generated_files:output(result()).
emit_partition_plan(Build, Inspection) ->
    #{fabric := Fabric} = hls_protocol_transport:descriptor(Build),
    ok = placement(partition, maps:is_key(crossings, Fabric)),
    compose_build(Build, partition, Inspection, #{}).

-doc "Internal compiler-facing framed partition using the same retained source and external crossing-owner obligations as emit_partition_plan/1. Keeps host-managed lifecycle authority and binds only this partition's actor schemas. The enclosing composer must wire its raw crossings and lifecycle observations privately, and connect fabric_fault to physical crossing failure rather than host-session loss or reset.".
-spec emit_partition_stream_plan(hls_protocol_transport:build()) ->
    hls_generated_files:output(result()).
emit_partition_stream_plan(Build) -> emit_partition_stream_plan(Build, none).

-doc "Emits the same framed partition plan with explicit none or process inspection. Process metadata remains on dedicated passive pins, outside application/session packet handling; the outer wrapper must bind queries to the intended incarnation and emitted catalog.".
-spec emit_partition_stream_plan(hls_protocol_transport:build(), none | process) ->
    hls_generated_files:output(result()).
emit_partition_stream_plan(Build, Inspection) ->
    #{fabric := Fabric} = hls_protocol_transport:descriptor(Build),
    ok = placement(partition, maps:is_key(crossings, Fabric)),
    compose_build(Build, partition_stream, Inspection, #{}).

%% In-memory callers always receive a self-contained DSLX network.
-spec compose(hls_source_config:network() | file:filename(), raw | stream | partition) ->
    hls_generated_files:output(result()).
compose(Config, Mode) ->
    {Build, Inspection} = plan(Config, Mode),
    compose_build(Build, Mode, Inspection, #{}).

%% Check placement and retain the same source snapshot for all compilation units.
-spec plan(hls_source_config:network() | file:filename(), raw | stream | partition) ->
    {hls_protocol_transport:build(), none | process}.
plan(Config0, Mode) when is_map(Config0) ->
    ok = placement(Mode, maps:is_key(native_actors, Config0)),
    Config = hls_source_config:validate(network, Config0#{
        frame_payload_words => max(10, maps:get(frame_payload_words, Config0, 3))
    }),
    automatic = maps:get(activation, Config, automatic),
    Build = hls_protocol_transport:plan(Config),
    {Build, maps:get(inspection, Config, none)};
plan(Filename, Mode) ->
    plan(hls_source_config:read(Filename), Mode).

%% All roles render their retained actor programs; lifecycle support is identical across source placements.
-spec compose_build(
    hls_protocol_transport:build(),
    raw | stream | partition | partition_stream,
    none | process,
    hls_domain_fence:options()
) -> hls_generated_files:output(result()).
compose_build(Build, Mode, Inspection, Options) ->
    Descriptor = hls_protocol_transport:descriptor(Build),
    #{frame_layout := FrameLayout, bundle := #{topology := #{startup := Startup}}} = Descriptor,
    case Mode of
        _ when Startup =:= [] -> ok;
        raw ->
            ok;
        stream ->
            ok;
        _ ->
            hls_diagnostic:raise(
                domain,
                partition_startup,
                <<"Declared startup casts require a closed recovery domain.">>,
                #{path => [startup]}
            )
    end,
    Words = hls_frame_layout:payload_words(FrameLayout),
    true = Words >= 10,
    Framing =
        case Mode of
            M when M =:= stream; M =:= partition_stream ->
                Stream = hls_domain_stream:bind(Descriptor),
                #{
                    stream => hls_domain_fence:enable(
                        Options, maps:get(ingress, Descriptor), Stream
                    )
                };
            _ ->
                #{}
        end,
    NetworkPlan = hls_protocol_network:plan(Build, #{
        activation => automatic, inspection => Inspection
    }),
    #{files := NetworkFiles, result := #{network := Network}} = hls_protocol_network:emit(
        NetworkPlan
    ),
    #{
        native_indices := Actors,
        crossings := Crossings,
        ingress := Ingress,
        inputs := NetworkInputs,
        outputs := NetworkOutputs
    } = Network,
    true = Ingress =/= none,
    Source = hls_source:library_file(hls_runtime, "runtime/hls_domain_lifecycle.erl"),
    Codecs = codecs(Source),
    Controller = xls_clocked_controller:artifact(Source, Words),
    {Inputs, Outputs} = ports(NetworkInputs, NetworkOutputs, Codecs),
    Files = hls_generated_files:merge([
        NetworkFiles,
        hls_generated_files:prefix("domain", xls_emitted:dependencies(Controller)),
        #{
            "domain/domain_controller.x" => xls_emitted:bytes(Controller),
            "domain/domain_codes.x" => constants(Codecs),
            "domain/domain.x" => render(
                Actors, Crossings, Inputs, Outputs, NetworkInputs, NetworkOutputs
            ),
            "domain/protocol_domain.sv" => sv_protocol_ports:emit(
                Inputs,
                Outputs,
                "protocol_domain",
                "protocol_domain_core"
            )
        }
    ]),
    #{
        files => Files,
        result => Framing#{
            network => Network,
            crossings => Crossings,
            inputs => Inputs,
            outputs => Outputs,
            codecs => Codecs,
            frame_payload_words => Words,
            startup => silent_source_initialization,
            fence => no_future_external_transfer,
            eligible => false
        }
    }.

%% A caller cannot accidentally acquire raw crossings through the closed-domain entry points.
-spec placement(raw | stream | partition, boolean()) -> ok.
placement(partition, true) ->
    ok;
placement(partition, false) ->
    hls_diagnostic:raise(
        domain,
        partition_selection_required,
        <<"Partition domains require native_actors and an external incarnation-fenced crossing owner.">>,
        #{path => [native_actors]}
    );
placement(_, false) ->
    ok;
placement(_, true) ->
    hls_diagnostic:raise(
        domain,
        crossing_owner_required,
        <<"Use emit_partition/1 or write_partition/2 with an external incarnation-fenced crossing owner; framed partition domains are unsupported.">>,
        #{path => [native_actors]}
    ).

-doc "Writes a fresh portable domain source bundle, including configured dslx_path providers, for the ordinary external XLS driver. Source compilation and support-directory checks precede output creation; snapshot or I/O failures retain partial evidence. No simulation, synthesis or hardware attachment runs here.".
-spec write(hls_source_config:network() | file:filename(), file:filename()) -> map().
write(Config, Directory) -> write_bundle(Config, Directory, raw, #{}).

-doc "Writes the closed network with independent framed management/application lanes and retained runtime actor schemas. Ordinary source calls use bounded reply slots; the generated endpoint preserves incarnation admission and output-retirement order without simulator protocol logic.".
-spec write_stream(hls_source_config:network() | file:filename(), file:filename()) -> map().
write_stream(Config, Directory) -> write_stream(Config, Directory, #{}).

-doc """
Set `actor_compilation` to `separate` to compile each distinct imported
actor tick once as combinational RTL. Shared arithmetic receivers stay inline.
Use the full RTL file list for the role. The default is `inline`.

Set `rectangle_fence` to a tuple `{TargetId, Request, Success, Error}`
or a nonempty list of these declarations. Each target uses one empty
success and one error record for all its checked requests. The application
must retain failures across the covered work. Set `fence_capacity` to
reserve multiple checks across all targets (default one).
Calls sharing an actor and transaction number conflict. Keep releases
runnable while earlier checks wait for replies.
""".
-spec write_stream(
    hls_source_config:network() | file:filename(),
    file:filename(),
    stream_options()
) -> map().
write_stream(Config, Directory, Options) -> write_bundle(Config, Directory, stream, Options).

-doc "Writes emit_partition/1's raw portable bundle, retaining crossing codecs and descriptors in domain/interface.etf. Does not supply the external crossing owner or certify transport retirement; independent reset requires that owner before connecting the emitted ports.".
-spec write_partition(hls_source_config:network() | file:filename(), file:filename()) -> map().
write_partition(Config, Directory) -> write_bundle(Config, Directory, partition, #{}).

%% Normalize file inputs once and retain provider directories beside the same raw domain.
-spec write_bundle(
    hls_source_config:network() | file:filename(),
    file:filename(),
    raw | stream | partition,
    stream_options()
) ->
    map().
write_bundle(Filename, Directory, Mode, Options) when is_list(Filename); is_binary(Filename) ->
    write_bundle(hls_source_config:read(Filename), Directory, Mode, Options);
write_bundle(Config, Directory, Mode, Options) when is_map(Config) ->
    {Base, Inspection} = plan(Config, Mode),
    {Build, Owners} =
        case maps:get(actor_compilation, Options, inline) of
            inline ->
                {Base, #{}};
            separate ->
                hls_protocol_transport:separate_actors(Base);
            Invalid ->
                hls_diagnostic:raise(
                    domain,
                    invalid_actor_compilation,
                    <<"Choose inline or separate actor compilation.">>,
                    #{path => [actor_compilation], value => Invalid}
                )
        end,
    Generated =
        #{result := Result = #{frame_payload_words := Words}} =
        compose_build(Build, Mode, Inspection, maps:remove(actor_compilation, Options)),
    {Extra, StreamInfo} =
        case Mode of
            stream ->
                #{files := SF} = SG = hls_domain_stream:emit(Result),
                {SF, maps:without([files], SG)};
            _ ->
                {#{}, #{}}
        end,
    Final = Generated#{files := hls_generated_files:merge([maps:get(files, Generated), Extra])},
    #{libraries := Libraries, imports := Support} = hls_build_support:layout(
        maps:get(dslx_path, Config, [])
    ),
    _ = hls_generated_files:write(Final, Directory),
    ok = hls_artifact_bundle:snapshot(Directory, Libraries),
    ok = hls_compile_support:configure(Directory, hls_frame_layout:new(Words)),
    Profile = hls_build_profile:owner(hls_frame_layout:new(Words)),
    Unit = #{
        role => <<".">>,
        directory => <<"domain">>,
        source => <<"domain/domain.x">>,
        top => <<"domain_clock">>,
        module => <<"protocol_domain_core">>,
        output => <<"domain/core.v">>,
        dslx_path => [
            unicode:characters_to_binary(P)
         || P <-
                ["domain", "network", "actors", "dslx" | Support]
        ],
        codegen_flags => hls_build_profile:flags(Profile, sampled_clock),
        rtl => [<<"domain/core.v">>, <<"domain/protocol_domain.sv">>]
    },
    Runtime =
        case Mode of
            stream ->
                maps:merge(maps:get(stream, Result), #{
                    codecs => maps:get(codecs, Result),
                    frame_payload_words => Words,
                    transport => StreamInfo
                });
            _ ->
                Result
        end,
    ok = file:write_file(filename:join(Directory, "domain/interface.etf"), term_to_binary(Runtime)),
    Selected =
        case Mode of
            stream ->
                Unit#{
                    source := <<"domain/domain_stream.x">>,
                    top := <<"domain_stream_clock">>,
                    module := <<"domain_stream_core">>,
                    output := <<"domain/stream_core.v">>,
                    rtl := [<<"domain/stream_core.v">>, <<"domain/domain_stream.sv">>]
                };
            _ ->
                Unit
        end,
    Units = units(Directory, Selected, lists:sort(maps:to_list(Owners))),
    hls_artifact_bundle:finish(Directory, Units, #{kind => domain, backend => source_protocol}).

%% Keep one sampled top. Its unit-delay scheduler needs a cost for external calls.
-spec units(file:filename(), hls_artifact_bundle:unit(), [{binary(), binary()}]) ->
    [hls_artifact_bundle:unit()].
units(_, Top, []) ->
    [Top];
units(Directory, Top = #{codegen_flags := Flags}, Owners) ->
    Leaves = [actor_unit(Directory, Top, File, Module) || {File, Module} <- Owners],
    Leaves ++ [Top#{codegen_flags := Flags ++ [<<"--ffi_fallback_delay_ps=1">>]}].

%% Each definition has a private work directory and the same frozen import roots.
-spec actor_unit(file:filename(), hls_artifact_bundle:unit(), binary(), binary()) ->
    hls_artifact_bundle:unit().
actor_unit(Directory, Top, File, Module) ->
    Dir = filename:rootname(File),
    Output = <<Dir/binary, "/owner.v">>,
    ok = filelib:ensure_dir(filename:join(Directory, Output)),
    Top#{
        directory := Dir,
        source := File,
        top := <<"local_owner_tick">>,
        module := Module,
        output := Output,
        rtl := [Output],
        codegen_flags := [<<"--generator=combinational">>, <<"--use_system_verilog=false">>]
    }.

%% Public management is separate from the incarnation-tagged application input.
-spec ports([xls_protocol_network:packed_port()], [xls_protocol_network:packed_port()], codecs()) ->
    {[{string(), pos_integer()}], [{string(), pos_integer()}]}.
ports(Inputs, Outputs, Codecs) ->
    Management = [
        {"reset", 1},
        {"transport_fault", 1},
        {"management_valid", 1},
        {"management_op", hls_type:width(maps:get(operation, Codecs))},
        {"expected", 64},
        {"target", 64},
        {"transition", 64},
        {"management_fault", hls_type:width(maps:get(fault, Codecs))},
        {"incarnation", 64}
    ],
    Status = [
        {"management_response_valid", 1},
        {"management_ready", 1},
        {"domain_status", hls_type:width(maps:get(status, Codecs))},
        {"domain_action", hls_type:width(maps:get(action, Codecs))},
        {"domain_phase", hls_type:width(maps:get(phase, Codecs))},
        {"domain_current", 64},
        {"domain_previous", 64},
        {"domain_target", 64},
        {"domain_transition", 64},
        {"domain_fault", hls_type:width(maps:get(fault, Codecs))},
        {"domain_source_fault", 16},
        {"domain_source_actor", 32},
        {"domain_admission", 1},
        {"domain_initialized", 1},
        {"domain_rejected", 1}
    ],
    {
        Management ++
            [{"inspect_incarnation", 64} || #{name := <<"inspect_address">>} <- Inputs] ++
            [{binary_to_list(N), W} || #{name := N, width := W} <- Inputs, N =/= <<"reset">>],
        Status ++ [{"app_" ++ binary_to_list(N), W} || #{name := N, width := W} <- Outputs]
    }.

%% Heterogeneous actor fields are the only template specialization; transitions stay compiled Erlang.
-spec render(
    [non_neg_integer()],
    [xls_protocol_network:crossing()],
    [{string(), pos_integer()}],
    [{string(), pos_integer()}],
    [xls_protocol_network:packed_port()],
    [xls_protocol_network:packed_port()]
) -> binary().
render(Actors, Crossings, Inputs, Outputs, NetworkInputs, NetworkOutputs) ->
    {ok, Template} = file:read_file(
        filename:join(
            code:priv_dir(hls_target),
            "xls/templates/protocol_domain.x.in"
        )
    ),
    Incoming = [
        xls_protocol_partition:name(I)
     || #{index := I, direction := incoming} <- Crossings
    ],
    IncomingValid = [Name ++ "_valid" || Name <- Incoming],
    xls_template:render(Template, [
        {<<"@@CROSSING_FAULT@@">>,
            lists:join(" || ", ["false" | ["net.output." ++ Name ++ "_fault" || Name <- Incoming]])},
        {<<"@@IMPORTS@@">>, [["import receiver_", integer_to_list(I), ";\n"] || I <- Actors]},
        {<<"@@INPUTS@@">>, structure("Inputs", Inputs)},
        {<<"@@OUTPUTS@@">>, structure("Outputs", Outputs)},
        {<<"@@NETWORK_INPUTS@@">>, [
            network_input(binary_to_list(N), W, IncomingValid)
         || #{name := N, width := W} <- NetworkInputs, N =/= <<"reset">>
        ]},
        {<<"@@NETWORK_OUTPUTS@@">>, [
            network_output(binary_to_list(N), W)
         || #{name := N, width := W} <- NetworkOutputs
        ]},
        {<<"@@INITIALIZED@@">>,
            lists:join(" && ", [
                [
                    "receiver_",
                    integer_to_list(I),
                    "::local_inbox_initialized(s.network.actor_",
                    integer_to_list(I),
                    ", reset_network)"
                ]
             || I <- Actors
            ])},
        {<<"@@SETUP_OUTPUT@@">>,
            lists:join(" || ", [
                [
                    "s.network.actor_",
                    integer_to_list(I),
                    ".owner.outbox.index < s.network.actor_",
                    integer_to_list(I),
                    ".owner.outbox.count"
                ]
             || I <- Actors
            ])},
        {<<"@@FAULTS@@">>, [
            "domain_fault::Fault[",
            integer_to_list(length(Actors)),
            "]:[",
            lists:join(", ", [
                [
                    "domain_fault::Fault { actor: u32:",
                    integer_to_list(I),
                    ", code: net.output.actor_",
                    integer_to_list(I),
                    "_failure }"
                ]
             || I <- Actors
            ]),
            "]"
        ]}
    ]).

%% Resolve the actual record layouts once at source composition, retaining self-contained codecs.
-spec codecs(file:filename()) -> codecs().
codecs(Source) ->
    {ok, Parsed} = hls_source:parse_file(Source),
    Forms = hls_records:resolve(Parsed),
    Input = maps:from_list(hls_records:fields(hls_records:find(Forms, domain_input))),
    Output = maps:from_list(hls_records:fields(hls_records:find(Forms, domain_output))),
    State = maps:from_list(hls_records:fields(hls_records:find(Forms, domain_state))),
    Fault = maps:get(fault, Input),
    Fault = maps:get(fault, State),
    #{
        operation => maps:get(op, Input),
        phase => maps:get(phase, State),
        status => maps:get(status, Output),
        action => maps:get(action, Output),
        fault => Fault
    }.

%% Public constants let the boundary and finite formal fixture share the kernel's atom encodings.
-spec constants(codecs()) -> iodata().
constants(Codecs) ->
    [
        [
            "// Codes for ",
            atom_to_list(Kind),
            ", resolved from the source record type.\n",
            "pub const ",
            string:uppercase(atom_to_list(Kind)),
            "_COUNT = u32:",
            integer_to_list(length(Members)),
            ";\n",
            [constant(Kind, Member, Descriptor) || Member <- Members]
        ]
     || {Kind, Descriptor = {hls_type, hls_enum, enum, [Members]}} <- lists:sort(
            maps:to_list(Codecs)
        )
    ].

%% Packing delegates member order and width to the ordinary host type provider.
-spec constant(atom(), atom(), hls_type:descriptor()) -> iodata().
constant(Kind, Member, Descriptor) ->
    Width = hls_type:width(Descriptor),
    <<Code:Width>> = hls_type:pack(Member, Descriptor),
    Name = string:uppercase(atom_to_list(Kind) ++ "_" ++ atom_to_list(Member)),
    ["pub const ", Name, " = uN[", integer_to_list(Width), "]:", integer_to_list(Code), ";\n"].

%% Struct declaration order also defines the shared sampled-port packing.
-spec structure(string(), [{string(), pos_integer()}]) -> iodata().
structure(Name, Fields) ->
    [
        "pub struct ",
        Name,
        " {\n",
        [[N, ": bits[", integer_to_list(W), "],\n"] || {N, W} <- Fields],
        "}\n"
    ].

%% Host commands require their incarnation; crossing owners check peer epochs. Both crossing directions close outside local readiness.
-spec network_input(string(), pos_integer(), [string()]) -> iodata().
network_input("ingress_valid", _, _) ->
    "ingress_valid: admitted && io.ingress_valid,\n";
network_input(Name, Width, IncomingValid) ->
    Value =
        case lists:suffix("_ready", Name) orelse lists:member(Name, IncomingValid) of
            true -> ["if ready { io.", Name, " } else { bits[", integer_to_list(Width), "]:0 }"];
            false -> ["io.", Name]
        end,
    [Name, ": ", Value, ",\n"].

%% Stale ingress is consumed only at this envelope boundary, never by the actor network.
-spec network_output(string(), pos_integer()) -> iodata().
network_output("ingress_ready", _) ->
    "app_ingress_ready: !io.reset && (!admitted || net.output.ingress_ready),\n";
network_output("inspect_value", _) ->
    "app_inspect_value: if ready && io.inspect_incarnation == old.current { net.output.inspect_value } else { bits[128]:0 },\n";
network_output(Name, Width) ->
    [
        "app_",
        Name,
        ": if ready { net.output.",
        Name,
        " } else { bits[",
        integer_to_list(Width),
        "]:0 },\n"
    ].
