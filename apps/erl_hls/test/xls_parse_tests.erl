-module(xls_parse_tests).

-include_lib("eunit/include/eunit.hrl").

%% Direct actor byte output agrees with the retained artifact and preserves all ordered effects.
-spec non_reduction_statem_codegen_retains_artifact_bytes_test() -> ok.
non_reduction_statem_codegen_retains_artifact_bytes_test() ->
    lists:foreach(fun(Source) ->
        Artifact = xls_parse:to_artifact(Source),
        Generated = iolist_to_binary(xls_parse:to_xls(Source)),
        ?assertEqual(xls_emitted:bytes(Artifact), Generated),
        ?assertNotEqual(nomatch, binary:match(Generated, <<"proc Service">>)),
        ?assertNotEqual(nomatch, binary:match(Generated, <<"pub enum OutputPort">>))
    end, ["apps/erl_hls/test/hls_data_cell_fixture.erl", "apps/erl_hls/test/hls_query_cell_fixture.erl"]).

%% Service recurrence retains typed data and failure state without serializing passive observation.
-spec passive_state_observation_is_not_emitted_test() -> ok.
passive_state_observation_is_not_emitted_test() ->
    Xls = iolist_to_binary(xls_parse:to_xls("apps/erl_hls/src/examples/regsvc/regsvc.erl")),

    %% State serialization remains part of the generated API, but the live
    %% Service recurrence carries typed data plus failure status and never packs it.
    ?assertMatch({_, _}, binary:match(Xls, <<"fn bits_from_state(s: State)">>)),
    ?assertEqual(1, length(binary:matches(Xls, <<"bits_from_state">>))),
    ?assertMatch({_, _}, binary:match(Xls, <<"data: State">>)),
    ?assertMatch({_, _}, binary:match(Xls, <<"stepped.machine">>)),

    ?assertEqual(nomatch, re:run(Xls, <<"\\b(state_out|ext_state)\\b">>)).

%% Each source request tag owns one numeric dispatch arm, regardless of clause count.
-spec ordered_gs_clauses_share_one_tag_arm_test() -> ok.
ordered_gs_clauses_share_one_tag_arm_test() ->
    Xls = iolist_to_binary(xls_parse:to_xls("apps/erl_hls/src/examples/regsvc/regsvc.erl")),

    %% Multiple cast and call clauses each share one wire-tag dispatch arm.
    ?assertEqual(1, length(binary:matches(Xls, <<"    Tag::SET => {">>))),
    ?assertEqual(1, length(binary:matches(Xls, <<"    Tag::BULK_GET => {">>))).

%% Include-expanded declaration order is shared by numeric dispatch and runtime codecs.
-spec repeated_hls_tags_follow_include_expanded_source_order_test() -> ok.
repeated_hls_tags_follow_include_expanded_source_order_test() ->
    Path = "apps/erl_hls/test_data/hls_tags_fixture.erl",
    Xls = iolist_to_binary(xls_parse:to_xls(Path)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"FIRST = u8:3">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"SHARED = u8:4">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"LAST = u8:5">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"    Tag::FIRST => {">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"    Tag::SHARED => {">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"    Tag::LAST => {">>)),

    {ok, Module, Binary} = compile:file(Path, [binary]),
    {module, Module} = code:load_binary(Module, Path, Binary),
    try
        ?assertEqual(3, Module:pack_tag(first)),
        ?assertEqual(4, Module:pack_tag(shared)),
        ?assertEqual(5, Module:pack_tag(last)),
        ?assertEqual(32, Module:pack_width(first)),
        ?assertEqual(32, Module:pack_width(shared)),
        ?assertEqual(32, Module:pack_width(last)),
        ?assertEqual(first, Module:unpack_tag(3)),
        ?assertEqual(shared, Module:unpack_tag(4)),
        ?assertEqual(last, Module:unpack_tag(5))
    after
        true = code:delete(Module),
        _ = code:purge(Module)
    end.

%% Checks repeated tag declarations in the app-owned fixture reach emitted DSLX.
-spec repeated_hls_tags_reach_state_machine_lowering_test() -> ok.
repeated_hls_tags_reach_state_machine_lowering_test() ->
    Xls = iolist_to_binary(xls_parse:to_xls(
        "apps/erl_hls/test_data/hls_tags_statem_fixture.erl"
    )),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"FIRST = u8:3">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"SHARED = u8:4">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"LAST = u8:5">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"Tag::FIRST">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"Tag::SHARED">>)),
    ?assertNotEqual(nomatch, binary:match(Xls, <<"Tag::LAST">>)).

%% Repeated tags are rejected both within a declaration and across separate declaration blocks.
-spec duplicate_hls_tags_are_rejected_across_blocks_test() -> ok.
duplicate_hls_tags_are_rejected_across_blocks_test() ->
    Forms = [
        {attribute, 1, hls_tags, [first, shared]},
        {attribute, 2, hls_tags, [shared, last]}
    ],
    ?assertError({duplicate_hls_tags, [shared]}, hls_actor_source:tags(Forms)),
    ?assertError(
        {duplicate_hls_tags, [first]},
        hls_actor_source:tags([
            {attribute, 3, hls_tags, [first, first]}
        ])
    ).

%% Tag declarations must be lists of atoms and report the offending source line.
-spec malformed_hls_tag_fragments_are_rejected_test() -> ok.
malformed_hls_tag_fragments_are_rejected_test() ->
    ?assertError(
        {invalid_hls_tags, 7, [first, 2]},
        hls_actor_source:tags([{attribute, 7, hls_tags, [first, 2]}])
    ),
    ?assertError(
        {invalid_hls_tags, 9, first},
        hls_actor_source:tags([{attribute, 9, hls_tags, first}])
    ).

%% Public tags may fill all 253 available operation codes but cannot consume reserved codes.
-spec hls_tags_fill_but_do_not_overflow_the_u8_namespace_test() -> ok.
hls_tags_fill_but_do_not_overflow_the_u8_namespace_test() ->
    Tags = [
        list_to_atom("hls_capacity_tag_" ++ integer_to_list(Index))
        || Index <- lists:seq(1, 254)
    ],
    ?assertEqual(
        lists:sublist(Tags, 253),
        hls_actor_source:tags([
            {attribute, 1, hls_tags, lists:sublist(Tags, 253)}
        ])
    ),
    ?assertError(
        {too_many_hls_tags, 254, 253},
        hls_actor_source:tags([{attribute, 2, hls_tags, Tags}])
    ).

guard_alternatives_are_lowered_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = Value}, State) "
        "when Value =:= 0; Value =:= 1 -> State."
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<" == 0">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<" == 1">>)).

non_boolean_guard_root_is_rejected_test() ->
    [Clause] = parse_clauses(
        "probe(#message{value = Value}, State) "
        "when Value band 1 -> State."
    ),
    ?assertError(
        {unsupported_xls_guard, 1, {non_boolean_predicate, 'band'}},
        xls_callback_lower:lower(
            [Clause],
            callback_arguments(),
            state,
            fun(R) -> R end,
            "no_clause",
            fun(_Kind) -> "body_failure" end,
            #{}
        )
    ).

%% Guard field access uses the record bound by that callback clause.
-spec guard_record_access_uses_the_bound_record_test() -> ok.
guard_record_access_uses_the_bound_record_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{}, State) "
        "when State#state.value =:= 0 -> State."
    ),
    ?assertNotEqual(
        nomatch,
        binary:match(XLS, <<"v_Xls_clause_1_State_1.1.value">>)
    ).

%% An or-guard evaluates its second predicate only after the first is false.
-spec guard_orelse_keeps_rhs_in_false_branch_test() -> ok.
guard_orelse_keeps_rhs_in_false_branch_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = Value}, State) "
        "when Value =:= 0 orelse Value =:= 1 -> State."
    ),
    ?assertEqual(nomatch, binary:match(XLS, <<" || ">>)),
    ?assertNotEqual(
        nomatch,
        binary:match(XLS, <<
            "if _0 {\n"
            "  (bool:1, hls_failure::NONE)\n"
            "} else {\n"
            "  let _1 = v_Xls_clause_1_Value_1 == 1;"
        >>)
    ).

%% A comma guard evaluates its second predicate only after the first succeeds.
-spec comma_guards_keep_rhs_in_true_branch_test() -> ok.
comma_guards_keep_rhs_in_true_branch_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = Value}, State) "
        "when Value >= 0, Value < 2 -> State."
    ),
    ?assertEqual(nomatch, binary:match(XLS, <<" && ">>)),
    ?assertNotEqual(
        nomatch,
        binary:match(XLS, <<
            "if _0 {\n"
            "  let _1 = v_Xls_clause_1_Value_1 < 2;"
        >>)
    ).

%% A failing head pattern suppresses its guard evaluation.
-spec clause_guard_runs_only_after_the_head_matches_test() -> ok.
clause_guard_runs_only_after_the_head_matches_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = 0}, State) "
        "when State#state.value =:= 1 -> State."
    ),
    ?assertNotEqual(
        nomatch,
        binary:match(XLS, <<
            "if message.value == 0 {\n"
            "  let _0 = v_Xls_clause_1_State_1.1.value;\n"
            "  let _1 = _0 == 1;"
        >>)
    ).

tuple_head_patterns_are_projected_for_xls_typechecking_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = {Left, Right}}, State) -> "
        "{Left, Right, State}."
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"message.value.0">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"message.value.1">>)).

%% Case-sensitive source names remain distinct after callback renaming.
-spec case_distinct_callback_variables_remain_distinct_test() -> ok.
case_distinct_callback_variables_remain_distinct_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = Foo}, #state{value = FOO}) -> "
        "{Foo, FOO}."
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"Foo_1">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"FOO_1">>)).

%% A selected body failure does not retry another callback clause.
-spec selected_body_badmatch_does_not_try_later_clause_test() -> ok.
selected_body_badmatch_does_not_try_later_clause_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = 0}, State) -> "
        "true = false, State; "
        "probe(#message{}, State) -> State."
    ),
    ?assertEqual(
        <<
            "let v_Xls_clause_1_State_1 = (Tag::STATE, data);\n"
            "if message.value == 0 {\n"
            "  if ((hls_failure::check(!(bool:0 == bool:true), hls_failure::MATCH_FAILURE)) != hls_failure::NONE) {\n"
            "    body_failure\n"
            "  } else {\n"
            "    v_Xls_clause_1_State_1\n"
            "  }\n"
            "} else {\n"
            "  let v_Xls_clause_2_State_1 = (Tag::STATE, data);\n"
            "  if (bool:false) {\n"
            "    body_failure\n"
            "  } else {\n"
            "    v_Xls_clause_2_State_1\n"
            "  }\n"
            "}"
        >>,
        XLS
    ).

same_gs_tag_cannot_be_both_call_and_cast_test() ->
    Path = filename:join("_build", "ambiguous_gs_tag_fixture.erl"),
    ok = filelib:ensure_dir(Path),
    Source = <<
        "-module(ambiguous_gs_tag_fixture).\n"
        "-hls_data(state).\n"
        "-hls_tags([message]).\n"
        "-record(message, {\n"
        "  value = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
        "-record(state, {\n"
        "  value = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
        "init([]) -> #state{}.\n"
        "handle_call(#message{}, State) ->\n"
        "  {reply, #message{}, State}.\n"
        "handle_cast(#message{}, State) ->\n"
        "  {noreply, State}.\n"
    >>,
    ok = file:write_file(Path, Source),
    try
        ?assertError(
            {ambiguous_hls_gs_callback_tags, [message]},
            xls_parse:to_xls(Path)
        )
    after
        ok = file:delete(Path)
    end.

%% Only the selected Boolean case arm contributes a match failure.
-spec boolean_case_preserves_branch_badmatches_test() -> ok.
boolean_case_preserves_branch_badmatches_test() ->
    Clause = parse_clause(
        "probe(Condition, Value) -> "
        "case Condition of true -> true = Value, 1; false -> 2 end."
    ),
    {Body, Result} = xls_clause_lower:branch_from_clause(
        Clause,
        ["condition", "value"],
        state,
        fun(R) -> R end,
        "failure",
        #{}
    ),
    XLS = iolist_to_binary(xls_clause_lower:print([Body, Result])),
    ?assertNotEqual(
        nomatch,
        binary:match(
            XLS,
            <<"!(v_Value_1 == bool:true)">>
        )
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_failure::NONE">>)).

%% Short-circuit operators do not duplicate their left operand.
-spec short_circuit_evaluates_left_once_test_() -> [term()].
short_circuit_evaluates_left_once_test_() ->
    [?_test(begin
        Clause = parse_clause("probe(Value, Right) -> (Value + 1 =:= 2) " ++ Operator ++ " Right."),
        #{body := Body} = xls_clause_lower:clause_outcome(Clause, ["value", "right"], state, #{}),
        ?assertEqual(1, length([Node || Node = {xls_dslx, binary, '+', _, _} <- expression_nodes(Body)]))
    end) || Operator <- ["andalso", "orelse"]].

%% Right-side short-circuit bindings exist only inside the selected branch.
-spec short_circuit_rhs_bindings_stay_in_their_branch_test_() -> [term()].
short_circuit_rhs_bindings_stay_in_their_branch_test_() ->
    [?_test(begin
        XLS = lower_expression_clause(
            "probe(Left, Right) -> Left " ++ Operator ++ " "
                "((Bound = Right) =:= false).", ["left", "right"]),
        {Branch, _} = binary:match(XLS, BranchPrefix),
        {Binding, _} = binary:match(XLS, <<"let v_Bound_1 = v_Right_1;">>),
        ?assert(Branch < Binding),
        ?assertEqual(1, length(binary:matches(XLS, <<"let v_Bound_1">>)))
    end) || {Operator, BranchPrefix} <- [
        {"andalso", <<"if v_Left_1 {">>},
        {"orelse", <<"} else {">>}
    ]].

%% The host annotation preserves its value while lowering emits the requested target type cast.
-spec hls_type_as_preserves_the_host_value_and_emits_a_dslx_cast_test() -> ok.
hls_type_as_preserves_the_host_value_and_emits_a_dslx_cast_test() ->
    ?assertEqual(0, hls_type:as(hls_nums:u32(), 0)),
    Clause = parse_clause(
        "probe() -> hls_type:as(hls_nums:u32(), 0)."
    ),
    {Body, Result} = xls_clause_lower:branch_from_clause(
        Clause,
        [],
        state,
        fun(R) -> R end,
        "failure",
        #{}
    ),
    XLS = iolist_to_binary(xls_clause_lower:print([Body, Result])),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"(0 as u32)">>)).

%% Sibling Boolean arms can bind a name independently.
-spec boolean_case_bindings_are_local_to_each_arm_test() -> ok.
boolean_case_bindings_are_local_to_each_arm_test() ->
    Clause = parse_clause(
        "probe(Condition) -> "
        "case Condition of true -> X = 1, X; false -> X = 2, X end."
    ),
    {Body, Result} = xls_clause_lower:branch_from_clause(
        Clause,
        ["condition"],
        state,
        fun(R) -> R end,
        "failure",
        #{}
    ),
    XLS = iolist_to_binary(xls_clause_lower:print([Body, Result])),
    ?assertEqual(nomatch, binary:match(XLS, <<"v_X_2">>)).

%% Integer case arms preserve source-order guard selection.
-spec ordered_integer_case_uses_guards_then_falls_through_test() -> ok.
ordered_integer_case_uses_guards_then_falls_through_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> case Value of "
        "0 -> 10; "
        "Selected when Selected < 3 -> 20; "
        "_ -> 30 end.",
        ["value"]
    ),
    {Literal, _} = binary:match(XLS, <<"== 0">>),
    {Guard, _} = binary:match(XLS, <<"v_Selected_1 < 3">>),
    ?assert(Literal < Guard),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"else {">>)).

%% Multiway literal dispatch evaluates its subject once and retains the explicit default.
-spec general_case_evaluates_its_scrutinee_once_test() -> ok.
general_case_evaluates_its_scrutinee_once_test() ->
    Clause = parse_clause("probe(Value) -> case Value + 1 of 0 -> 10; 1 -> 20; _ -> 30 end."),
    #{body := Body} = xls_clause_lower:clause_outcome(Clause, ["value"], state, #{}),
    Nodes = expression_nodes(Body),
    ?assertEqual(1, length([Op || Op = {xls_dslx, binary, '+', _, _} <- Nodes])),
    [Arms] = [Cases || {xls_dslx, match, _, Cases} <- Nodes],
    ?assertEqual([<<"0">>, <<"1">>, <<"_">>],
        [iolist_to_binary(xls_clause_lower:print(Pattern)) || {Pattern, _} <- Arms]).

%% Repeated literal heads have ordered Erlang semantics and cannot be separate DSLX match arms.
-spec repeated_literal_case_keeps_clause_order_test() -> ok.
repeated_literal_case_keeps_clause_order_test() ->
    XLS = lower_expression_clause("probe(Value) -> case Value of 0 -> 1; +0 -> 2; _ -> 3 end.", ["value"]),
    ?assertEqual(nomatch, binary:match(XLS, <<"match ">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"else {">>)).

%% Tuple patterns compare repeated bindings rather than replacing them.
-spec tuple_case_projects_and_compares_repeated_variables_test() -> ok.
tuple_case_projects_and_compares_repeated_variables_test() ->
    XLS = lower_expression_clause(
        "probe(Pair) -> case Pair of "
        "{Same, Same} -> Same; "
        "{_, Right} -> Right; "
        "_ -> 0 end.",
        ["pair"]
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<".0">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<".1">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"v_Same_1 ==">>)).

%% An outer binding is an equality constraint inside a case pattern.
-spec case_pattern_compares_an_outer_binding_instead_of_rebinding_test() -> ok.
case_pattern_compares_an_outer_binding_instead_of_rebinding_test() ->
    XLS = lower_expression_clause(
        "probe(Value, Outer) -> case Value of "
        "Outer -> 1; "
        "_ -> 2 end.",
        ["value", "outer"]
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"v_Outer_1 ==">>)),
    ?assertEqual(nomatch, binary:match(XLS, <<"let v_Outer_2">>)).

%% A pattern alias exposes both the complete value and its projections.
-spec case_alias_binds_the_whole_value_and_its_fields_test() -> ok.
case_alias_binds_the_whole_value_and_its_fields_test() ->
    XLS = lower_expression_clause(
        "probe(Pair) -> case Pair of "
        "Whole = {Left, _} when Left > 0 -> Whole; "
        "_ -> {0, 0} end.",
        ["pair"]
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"let v_Whole_1">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"let v_Left_1">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"v_Left_1 > 0">>)).

%% A selected body's failure remains in its arm; it cannot select the fallback result.
-spec selected_general_case_body_badmatch_does_not_fall_through_test() -> ok.
selected_general_case_body_badmatch_does_not_fall_through_test() ->
    Clause = parse_clause("probe(Value) -> case Value of "
        "0 -> true = false, 1; _ -> 2 end."),
    #{body := Body} = xls_clause_lower:clause_outcome(Clause, ["value"], state, #{}),
    [{Then, Else}] = [{T, E} || {xls_dslx, choose, _, T, E} <- expression_nodes(Body)],
    [SelectedFailure] = [F || {xls_dslx, tuple, [{static, integer, 1}, F]} <- expression_nodes(Then)],
    ?assertEqual(<<"hls_failure::check(!(bool:0 == bool:true), hls_failure::MATCH_FAILURE)">>,
        iolist_to_binary(xls_clause_lower:print(SelectedFailure))),
    ?assertEqual(["hls_failure::NONE"],
        [F || {xls_dslx, tuple, [{static, integer, 2}, F]} <- expression_nodes(Else)]).

%% Retained syntax makes branch-local failure ownership independent of printer whitespace.
-spec expression_nodes(term()) -> [term()].
expression_nodes(Value) when is_tuple(Value) -> [Value | expression_nodes(tuple_to_list(Value))];
expression_nodes(Value) when is_list(Value) -> lists:append([expression_nodes(V) || V <- Value]);
expression_nodes(_) -> [].

%% Unused arm-local bindings do not require a common result type.
-spec unused_general_case_bindings_stay_in_their_arms_test() -> ok.
unused_general_case_bindings_stay_in_their_arms_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> case Value of "
        "0 -> Choice = Value + 1, Choice; "
        "_ -> Choice = Value + 2, Choice end.",
        ["value"]
    ),
    ?assertEqual(2, length(binary:matches(XLS, <<"let v_Choice_1">>))),
    ?assertEqual(nomatch, binary:match(XLS, <<"v_Choice_2">>)).

%% An aliased variable arm is an exhaustive catch-all.
-spec case_alias_catchall_is_exhaustive_test() -> ok.
case_alias_catchall_is_exhaustive_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> case Value of "
        "0 -> 1; "
        "Whole = _ -> Whole end.",
        ["value"]
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"let v_Whole_1">>)).

%% Record case arms combine tag, field, alias and guard conditions.
-spec homogeneous_record_case_supports_aliases_fields_and_guards_test() -> ok.
homogeneous_record_case_supports_aliases_fields_and_guards_test() ->
    XLS = lower_callback_clauses(
        "probe(Message = #message{}, State) -> "
        "Result = case Message of "
        "Whole = #message{value = 0} -> Whole; "
        "#message{value = Value} when Value < 4 -> Message; "
        "_ -> Message end, "
        "{Result, State}."
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"Tag::MESSAGE">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<".1.value == 0">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"Value_1 < 4">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"Whole_1">>)).

general_case_without_fallback_carries_failure_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> case Value of 0 -> 1; 1 -> 2 end.", ["value"]),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_failure::CASE_CLAUSE">>)).

guarded_general_case_fallback_carries_failure_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> case Value of 0 -> 1; Fallback when Fallback >= 0 -> 2 end.", ["value"]),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_failure::CASE_CLAUSE">>)).

%% A wildcard cannot precede later alternatives in a general case expression.
-spec nonfinal_general_case_fallback_is_rejected_test() -> ok.
nonfinal_general_case_fallback_is_rejected_test() ->
    Clause = parse_clause(
        "probe(Value) -> case Value of _ -> 0; 1 -> 1; _ -> 2 end."
    ),
    ?assertException(
        error,
        {nonfinal_xls_case_fallback, _},
        xls_clause_lower:branch_from_clause(
            Clause,
            ["value"],
            state,
            fun(R) -> R end,
            "failure",
            #{}
        )
    ).

%% Binding an alias around a wildcard does not permit a nonfinal case fallback.
-spec nonfinal_alias_case_fallback_is_rejected_test() -> ok.
nonfinal_alias_case_fallback_is_rejected_test() ->
    Clause = parse_clause(
        "probe(Value) -> case Value of Whole = _ -> Whole; _ -> 2 end."
    ),
    ?assertException(
        error,
        {nonfinal_xls_case_fallback, _},
        xls_clause_lower:branch_from_clause(
            Clause,
            ["value"],
            state,
            fun(R) -> R end,
            "failure",
            #{}
        )
    ).

%% One case scrutinee cannot be interpreted as both a tuple and a scalar.
-spec general_case_rejects_incompatible_pattern_shapes_test() -> ok.
general_case_rejects_incompatible_pattern_shapes_test() ->
    Clause = parse_clause(
        "probe(Value) -> case Value of {0, _} -> 1; 0 -> 2; _ -> 3 end."
    ),
    ?assertException(
        error,
        {incompatible_xls_case_pattern_shapes, _, _},
        xls_clause_lower:branch_from_clause(
            Clause,
            ["value"],
            state,
            fun(R) -> R end,
            "failure",
            #{}
        )
    ).

%% Different record layouts cannot share one untyped case scrutinee.
-spec general_case_rejects_heterogeneous_record_patterns_test() -> ok.
general_case_rejects_heterogeneous_record_patterns_test() ->
    Clause = parse_clause(
        "probe(Value) -> case Value of #left{} -> 1; #right{} -> 2; _ -> 3 end."
    ),
    ?assertException(
        error,
        {incompatible_xls_case_pattern_shapes, _, _},
        xls_clause_lower:branch_from_clause(
            Clause,
            ["value"],
            state,
            fun(R) -> R end,
            "failure",
            #{}
        )
    ).

%% Repeated Boolean alternatives reject before generating ambiguous branch selection.
-spec duplicate_boolean_case_arm_is_rejected_test() -> ok.
duplicate_boolean_case_arm_is_rejected_test() ->
    Clause = parse_clause(
        "probe(Condition) -> "
        "case Condition of true -> 1; true -> 2; false -> 3 end."
    ),
    ?assertException(
        error,
        {duplicate_xls_boolean_case_branch, _, true},
        xls_clause_lower:branch_from_clause(
            Clause,
            ["condition"],
            state,
            fun(R) -> R end,
            "failure",
            #{}
        )
    ).

%% Compiler temporaries do not consume source variable names.
-spec case_failure_uses_no_synthetic_erlang_bindings_test() -> ok.
case_failure_uses_no_synthetic_erlang_bindings_test() ->
    Clause = parse_clause(
        "probe(Condition, Case_match_1) -> "
        "case Condition of true -> 1; false -> 2 end."
    ),
    {Body, Result} = xls_clause_lower:branch_from_clause(
        Clause,
        ["condition", "case_match_1"],
        state,
        fun(R) -> R end,
        "failure",
        #{}
    ),
    XLS = iolist_to_binary(xls_clause_lower:print([Body, Result])),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"v_Case_match_1_1">>)),
    ?assertEqual(nomatch, binary:match(XLS, <<"let case_match_">>)).

%% If clauses retain their source ordering and conjunctive guards.
-spec if_clauses_preserve_source_order_and_comma_guards_test() -> ok.
if_clauses_preserve_source_order_and_comma_guards_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> if "
        "Value >= 10 -> Value + 1; "
        "Value >= 0, Value < 20 -> Value + 2; "
        "true -> Value + 3 end.",
        ["value"]
    ),
    {First, _} = binary:match(XLS, <<"v_Value_1 >= 10">>),
    {Second, _} = binary:match(XLS, <<"v_Value_1 >= 0">>),
    {Third, _} = binary:match(XLS, <<"v_Value_1 < 20">>),
    ?assert(First < Second),
    ?assert(Second < Third),
    ?assertEqual(nomatch, binary:match(XLS, <<" && ">>)).

%% Unused if-arm bindings stay local to their selected branch.
-spec unused_if_bindings_stay_in_their_arms_test() -> ok.
unused_if_bindings_stay_in_their_arms_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> if "
        "Value > 0 -> Choice = Value + 1, Choice; "
        "true -> Choice = Value - 1, Choice end.",
        ["value"]
    ),
    ?assertEqual(2, length(binary:matches(XLS, <<"let v_Choice_1">>))),
    ?assertEqual(nomatch, binary:match(XLS, <<"v_Choice_2">>)).

selected_if_body_badmatch_reaches_body_failure_test() ->
    XLS = lower_callback_clauses(
        "probe(#message{value = Value}, State) -> "
        "Result = if "
        "Value =:= 0 -> true = false, Value; "
        "true -> Value + 1 end, "
        "{Result, State}."
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<" == bool:true)">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_failure::NONE">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"body_failure">>)).

if_without_true_fallback_carries_failure_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> if Value =:= 0 -> Value end.", ["value"]),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_failure::IF_CLAUSE">>)).

if_guard_alternatives_are_lowered_test() ->
    XLS = lower_expression_clause(
        "probe(Value) -> if "
        "Value =:= 0; Value =:= 1 -> Value; true -> 2 end.", ["value"]),
    ?assertNotEqual(nomatch, binary:match(XLS, <<" == 0">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<" == 1">>)).

%% Both callback kinds accept guarded expression selection.
-spec hls_gs_callback_body_accepts_if_test() -> ok.
hls_gs_callback_body_accepts_if_test() ->
    Path = filename:join("_build", "gs_if_fixture.erl"),
    ok = filelib:ensure_dir(Path),
    Source = <<
        "-module(gs_if_fixture).\n"
        "-hls_replies([{query, [message]}]).\n"
        "-hls_data(state).\n"
        "-hls_tags([message, query]).\n"
        "-record(message, {\n"
        "  value = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
        "-record(query, {\n"
        "  value = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
        "-record(state, {\n"
        "  value = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
        "init([]) -> #state{}.\n"
        "handle_cast(#message{value = Value}, State) ->\n"
        "  Next = if Value > 0 -> Value; true -> State#state.value end,\n"
        "  {noreply, State#state{value = Next}}.\n"
        "handle_call(#query{value = Value}, State) ->\n"
        "  Reply = if\n"
        "    Value > 0 -> #message{value = Value};\n"
        "    true -> #message{value = State#state.value}\n"
        "  end,\n"
        "  {reply, Reply, State}.\n"
    >>,
    ok = file:write_file(Path, Source),
    try
        XLS = iolist_to_binary(xls_parse:to_xls(Path)),
        ?assertNotEqual(nomatch, binary:match(XLS, <<"    Tag::MESSAGE => {">>)),
        ?assertNotEqual(nomatch, binary:match(XLS, <<"    Tag::QUERY => {">>)),
        ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_integer::less(sN[2]:0, v_Xls_clause_1_Value_1)">>))
    after
        ok = file:delete(Path)
    end.

%% A complete server lowers nested record and integer case expressions.
-spec hls_gs_callback_bodies_accept_general_case_test() -> ok.
hls_gs_callback_bodies_accept_general_case_test() ->
    XLS = iolist_to_binary(xls_parse:to_xls(
        "apps/erl_hls/test_data/xls_case_fixture.erl"
    )),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"    Tag::QUERY => {">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"    Tag::UPDATE => {">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_integer::less(v_Xls_clause_1_Choice_1, sN[5]:8)">>)),
    ?assertNotEqual(
        nomatch,
        binary:match(XLS, <<"v_Xls_clause_1_Request_1.0 == Tag::QUERY">>)
    ),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_integer::less(v_Xls_clause_1_Original_1, sN[5]:8)">>)),
    ?assertNotEqual(nomatch, binary:match(XLS, <<"hls_failure::NONE">>)).

state_machine_init_argument_is_rejected_test() ->
    assert_bad_init_head(
        "statem_init_argument_fixture",
        "init(Arg) -> {ok, waiting, #cell{value = Arg}}.\n"
    ).

state_machine_init_guard_is_rejected_test() ->
    assert_bad_init_head(
        "statem_init_guard_fixture",
        "init([]) when false -> {ok, waiting, #cell{}}.\n"
    ).

%% Entry effects can contain an updated message record.
-spec state_machine_entry_action_accepts_record_update_test() -> ok.
state_machine_entry_action_accepts_record_update_test() ->
    EnterSource =
        "waiting(enter, _OldPhase, Cell) ->\n"
        "  Message = #message{},\n"
        "  {Cell, [{cast, out, Message#message{"
        "value = Cell#cell.value}}]};\n",
    CastSource =
        "waiting(cast, #message{}, Cell) ->\n"
        "  {waiting, Cell, consume}.\n",
    with_statem_fixture(
        "statem_entry_record_update_fixture",
        "[waiting]",
        EnterSource,
        CastSource,
        fun(XLS) ->
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"..(v_Message_1).1">>)
            )
        end
    ).

%% Entry effects honor a runtime numeric predicate.
-spec state_machine_entry_action_accepts_runtime_predicate_test() -> ok.
state_machine_entry_action_accepts_runtime_predicate_test() ->
    EnterSource =
        "waiting(enter, _OldPhase, Cell) ->\n"
        "  Enabled = Cell#cell.value =/= 0,\n"
        "  Actions = case Enabled of true -> [{cast, out, #message{"
        "value = Cell#cell.value}}]; false -> [] end,\n"
        "  {Cell, Actions};\n",
    CastSource =
        "waiting(cast, #message{}, Cell) ->\n"
        "  {waiting, Cell, consume}.\n",
    ModuleName = "statem_conditional_entry_fixture",
    with_statem_fixture(
        ModuleName,
        "[waiting]",
        EnterSource,
        CastSource,
        fun(XLS) ->
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"evaluated.2.0.1.value">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"egress_valid: has_effect && can_advance">>)
            ),
            #{entries := Entries} = xls_parse:actor_artifact(
                filename:join("_build", ModuleName ++ ".erl"), []),
            Nodes = lists:append([expression_nodes(maps:get(body, Evaluation))
                || #{evaluation := Evaluation} <- Entries]),
            ?assertMatch([_ | _], [Node || Node = {xls_dslx, unary, '!',
                {xls_dslx, call, "hls_integer::equal", [_, {xls_dslx, literal, _, 0}]}} <- Nodes])
        end
    ).

%% Generated entry batches retain their order and exclude occupied actor outboxes.
-spec state_machine_entry_actions_use_one_source_ordered_egress_test() -> ok.
state_machine_entry_actions_use_one_source_ordered_egress_test() ->
    Path = filename:join("_build", "ordered_egress_fixture.erl"),
    ok = filelib:ensure_dir(Path),
    Source = <<
        "-module(ordered_egress_fixture).\n"
        "-hls_data(cell).\n"
        "-hls_phases([waiting]).\n"
        "-hls_outputs([first, second, third]).\n"
        "-hls_mailbox_capacity(1).\n"
        "-hls_tags([message, wide_message]).\n"
        "-record(message, {value = hls_type:zero() :: hls_nums:u32()}).\n"
        "-record(wide_message, {\n"
        "  low = hls_type:zero() :: hls_nums:u32(),\n"
        "  high = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
        "-record(cell, {value = hls_type:zero() :: hls_nums:u32()}).\n"
        "init([]) -> {ok, waiting, #cell{}}.\n"
        "waiting(enter, _Old, Cell) ->\n"
        "  {Cell, [\n"
        "    {cast, third, #message{value = 3}},\n"
        "    {cast, first, #wide_message{low = 1, high = 4}},\n"
        "    {cast, second, #message{value = 2}}\n"
        "  ]};\n"
        "waiting(cast, #message{value = Value}, Cell) ->\n"
        "  {waiting, Cell#cell{value = Value}, consume};\n"
        "waiting(cast, #wide_message{low = Value}, Cell) ->\n"
        "  {waiting, Cell#cell{value = Value}, consume}.\n"
    >>,
    ok = file:write_file(Path, Source),
    try
        XLS = iolist_to_binary(xls_parse:to_xls(Path)),
        {Third, _} = binary:match(
            XLS, <<"port: OutputPort::THIRD">>
        ),
        {First, _} = binary:match(
            XLS, <<"port: OutputPort::FIRST">>
        ),
        {Second, _} = binary:match(
            XLS, <<"port: OutputPort::SECOND">>
        ),
        ?assert(Third < First),
        ?assert(First < Second),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"pub const EGRESS_DEPTH = u32:3;">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"pub const ENTRY_EFFECT_CAPACITY = u32:3;">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"pub const ENTRY_EFFECT_PAYLOAD_BITS = u32:1;">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"payloads: bits[1]">>
        )),
        ?assertEqual(nomatch, binary:match(
            XLS,
            <<"values: Egress[3]">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"frame: axis::pack(Tag::WIDE_MESSAGE">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"chan<Egress, EGRESS_DEPTH>(\"egress\")">>
        )),
        %% A blocked effect retains its position in the source-ordered batch.
        ?assertEqual(1, length(binary:matches(
            XLS,
            <<"egress_valid: has_effect && can_advance">>
        ))),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"fn entry_effects_valid(effects: EntryEffects) -> u1">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"egress_out, stepped.egress_valid, stepped.egress">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"proc EgressDemux {">>
        )),
        ?assertNotEqual(nomatch, binary:match(
            XLS,
            <<"spawn EgressDemux(egress_c, first_p, second_p, third_p)">>
        ))
    after
        ok = file:delete(Path)
    end.

state_machine_output_count_fits_ordered_egress_abi_test() ->
    Path = filename:join("_build", "too_many_outputs_fixture.erl"),
    ok = filelib:ensure_dir(Path),
    Outputs = lists:join(", ", [
        ["output_", integer_to_list(Index)]
        || Index <- lists:seq(0, 255)
    ]),
    Source = iolist_to_binary([
        "-module(too_many_outputs_fixture).\n",
        "-hls_data(cell).\n",
        "-hls_phases([waiting]).\n",
        "-hls_outputs([", Outputs, "]).\n",
        "-hls_mailbox_capacity(1).\n",
        "-hls_tags([message]).\n"
    ]),
    ok = file:write_file(Path, Source),
    try
        ?assertError(
            {xls_namespace_exhausted, output, 256, 255},
            xls_parse:to_xls(Path)
        )
    after
        ok = file:delete(Path)
    end.

state_event_kinds_use_fixed_result_shapes_test() ->
    EnterSource =
        "waiting(enter, _Old, Cell) ->\n"
        "  {Cell, [{cast, out, #message{}}]};\n",
    CastSource =
        "waiting(cast, #message{}, Cell) ->\n"
        "  {waiting, Cell, postpone}.\n",
    with_statem_fixture(
        "state_event_kind_fixture",
        "[waiting]",
        EnterSource,
        CastSource,
        fun(XLS) ->
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"Directive::POSTPONE, bool:0">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"port: OutputPort::OUT">>)
            )
        end
    ).

%% Filtering entry clauses preserves priority among the remaining cast clauses.
-spec state_event_filtering_preserves_cast_clause_order_test() -> ok.
state_event_filtering_preserves_cast_clause_order_test() ->
    Source =
        "waiting(cast, #message{value = 0}, Cell) ->\n"
        "  {waiting, Cell#cell{value = 111111}, consume};\n"
        "waiting(enter, _Old, Cell) -> {Cell, []};\n"
        "waiting(cast, #message{}, Cell) ->\n"
        "  {waiting, Cell#cell{value = 222222}, consume}.\n",
    with_statem_fixture(
        "state_event_clause_order_fixture",
        "[waiting]",
        Source,
        "",
        fun(XLS) ->
            {First, _} = binary:match(XLS, <<"value: u32:111111">>),
            {Second, _} = binary:match(XLS, <<"value: u32:222222">>),
            ?assert(First < Second)
        end
    ).

unsupported_state_events_are_rejected_test_() ->
    [
        ?_test(?assertException(error, _, with_statem_fixture(
            "unsupported_state_surface",
            "[waiting]",
            "waiting(enter, _Old, Cell) -> {Cell, []};\n",
            "waiting(" ++ Event ++ ", #message{}, Cell) -> "
            "{waiting, Cell, consume}.\n",
            fun(XLS) -> XLS end
        )))
        || Event <- [
            "internal",
            "{call, From}",
            "Event"
        ]
    ].

missing_declared_phase_callback_is_diagnosed_test() ->
    ?assertError(
        {missing_hls_statem_callback, absent, 3},
        with_statem_fixture(
            "missing_declared_phase_callback",
            "[waiting, absent]",
            "waiting(enter, _Old, Cell) -> {Cell, []};\n",
            "waiting(cast, #message{}, Cell) -> "
            "{waiting, Cell, consume}.\n",
            fun(XLS) -> XLS end
        )
    ).

repeat_phase_lowering_creates_an_explicit_boundary_test() ->
    CastSource =
        "waiting(cast, #message{value = 0}, Cell) ->\n"
        "  {waiting, Cell, consume};\n"
        "waiting(cast, #message{}, Cell) ->\n"
        "  {repeat_phase, Cell, consume}.\n",
    with_statem_fixture(
        "repeat_phase_lowering_fixture",
        "[waiting]",
        CastSource,
        fun(XLS) ->
            ?assertNotEqual(
                nomatch,
                binary:match(
                    XLS,
                    <<"Directive::CONSUME, bool:0">>
                )
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(
                    XLS,
                    <<"Directive::CONSUME, bool:1">>
                )
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"let invalid_repeat =">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"let phase_boundary =">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(
                    XLS,
                    <<"enter_pending: effective && phase_boundary">>
                )
            ),
            ?assertEqual(nomatch, binary:match(XLS, <<"blocked_phase">>)),
            ?assertNotEqual(
                nomatch,
                binary:match(
                    XLS,
                    <<"!admitted_slots[0].postponed;">>
                )
            )
        end
    ).

state_machine_final_if_normalizes_repeat_phase_test() ->
    CastSource =
        "waiting(cast, #message{value = Value}, Cell) ->\n"
        "  if\n"
        "    Value =:= 0 -> {repeat_phase, Cell, consume};\n"
        "    true -> {waiting, Cell, consume}\n"
        "  end.\n",
    with_statem_fixture(
        "statem_final_if_fixture",
        "[waiting]",
        CastSource,
        fun(XLS) ->
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"Directive::CONSUME, bool:1">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"Directive::CONSUME, bool:0">>)
            )
        end
    ).

state_machine_final_general_case_normalizes_each_conclusion_test() ->
    CastSource =
        "waiting(cast, #message{value = Value}, Cell) ->\n"
        "  case Value of\n"
        "    0 -> {repeat_phase, Cell, consume};\n"
        "    1 -> {waiting, Cell, consume};\n"
        "    _ -> {waiting, Cell, fail}\n"
        "  end.\n",
    with_statem_fixture(
        "statem_final_case_fixture",
        "[waiting]",
        CastSource,
        fun(XLS) ->
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"Directive::CONSUME, bool:1">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"Directive::CONSUME, bool:0">>)
            ),
            ?assertNotEqual(
                nomatch,
                binary:match(XLS, <<"Directive::FAIL, bool:0">>)
            )
        end
    ).

state_machine_indirect_if_result_is_supported_test() ->
    CastSource =
        "waiting(cast, #message{value = Value}, Cell) ->\n"
        "  Result = if\n"
        "    Value =:= 0 -> {repeat_phase, Cell, consume};\n"
        "    true -> {waiting, Cell, consume}\n"
        "  end,\n"
        "  Result.\n",
    with_statem_fixture(
            "statem_indirect_if_fixture",
            "[waiting]",
            CastSource,
            fun(XLS) ->
                ?assertMatch({_, _}, binary:match(XLS, <<"Directive::CONSUME, bool:1">>)),
                ?assertMatch({_, _}, binary:match(XLS, <<"Directive::CONSUME, bool:0">>))
            end
        ).

state_machine_bound_result_requires_a_constructor_in_every_arm_test() ->
    ?assertException(error, {unsupported_hls_statem_cast_result, {tuple, _, [_, _]}},
        with_statem_fixture("statem_bad_bound_shape_fixture", "[waiting]",
            "waiting(cast, #message{value = Value}, Cell) ->\n"
            "  Result = case Value of\n"
            "    0 -> {repeat_phase, Cell, consume};\n"
            "    _ -> {waiting, Cell}\n"
            "  end, Result.\n", fun(_) -> ok end)).

discarded_fail_constructor_does_not_fail_the_callback_test() ->
    with_statem_fixture("statem_discarded_fail_fixture", "[waiting]",
        "waiting(cast, #message{}, Cell) ->\n"
        "  _ = {waiting, Cell, fail},\n"
        "  Result = {waiting, Cell, consume}, Result.\n",
        fun(XLS) ->
            ?assertEqual(nomatch, binary:match(XLS, <<"XLS_FAILURE_SITE_EXPLICIT_FAIL">>))
        end).

repeat_phase_rejects_nonconsume_directives_test_() ->
    [
        ?_test(repeat_phase_rejects_directive(Directive))
        || Directive <- [postpone, fail]
    ].

repeat_phase_is_not_a_declarable_phase_test() ->
    CastSource =
        "waiting(cast, #message{}, Cell) ->\n"
        "  {waiting, Cell, consume}.\n",
    ?assertError(
        {reserved_hls_statem_phase, repeat_phase},
        with_statem_fixture(
            "reserved_repeat_phase_fixture",
            "[repeat_phase]",
            CastSource,
            fun(_XLS) -> ok end
        )
    ).

terminate_is_not_a_declarable_phase_test() ->
    ?assertError(
        {reserved_hls_statem_phase, terminate},
        with_statem_fixture(
            "reserved_terminate_phase_fixture",
            "[terminate]",
            "waiting(cast, #message{}, Cell) ->\n"
            "  {waiting, Cell, consume}.\n",
            fun(_XLS) -> ok end
        )
    ).

%% Oversized source messages retain their record and preprocessing location at the public lowering boundary.
-spec invalid_gs_wire_width_test() -> ok.
invalid_gs_wire_width_test() ->
    Path = filename:join("_build", "invalid_gs_wire_fixture.erl"),
    BinaryPath = unicode:characters_to_binary(Path),
    ok = filelib:ensure_dir(Path),
    Source = [
        "-module(invalid_gs_wire_fixture).\n",
        "-behavior(hls_gs).\n-hls_data(cell).\n-hls_tags([message]).\n",
        "-record(cell, {value = hls_type:zero() :: hls_nums:u32()}).\n",
        "-record(message, {value = hls_type:zero() :: hls_vec:vector(hls_nums:u32(), 4)}).\n",
        "init([]) -> #cell{}.\n",
        "handle_call(#message{}, State) -> {reply, #message{}, State}.\n",
        "-hls_replies([{message, [message]}]).\n"
    ],
    ok = file:write_file(Path, Source),
    try ?assertError({hls_diagnostic, #{stage := actor_source, code := message_too_wide,
        context := #{source := BinaryPath, location := 6, record := message, width := 128, max_width := 96}}},
        xls_parse:to_xls(Path))
    after ok = file:delete(Path) end.

%% An eight-bit message occupies one wire word while its logical record width remains eight bits.
-spec non_word_aligned_state_machine_message_is_accepted_test() -> ok.
non_word_aligned_state_machine_message_is_accepted_test() ->
    Path = filename:join("_build", "non_word_statem_fixture.erl"),
    ok = filelib:ensure_dir(Path),
    Source = <<
        "-module(non_word_statem_fixture).\n"
        "-hls_data(cell).\n"
        "-hls_phases([waiting]).\n"
        "-hls_outputs([out]).\n"
        "-hls_mailbox_capacity(1).\n"
        "-hls_tags([message]).\n"
        "-record(message, {\n"
        "  value = hls_type:zero() :: hls_nums:u8()\n"
        "}).\n"
        "-record(cell, {\n"
        "  value = hls_type:zero() :: hls_nums:u32()\n"
        "}).\n"
    >>,
    ok = file:write_file(Path, Source),
    try
        {ok, Forms} = hls_source:parse_file(Path),
        ?assertEqual(1, hls_actor_source:message_words(Forms, message)),
        ?assertEqual(8, hls_records:width(hls_records:find(Forms, message)))
    after
        ok = file:delete(Path)
    end.

with_statem_fixture(ModuleName, Phases, CastSource, Test) ->
    EnterSource =
        "waiting(enter, _OldPhase, Cell) ->\n"
        "  Message = #message{value = Cell#cell.value},\n"
        "  {Cell, [{cast, out, Message}]};\n",
    with_statem_fixture(
        ModuleName,
        Phases,
        EnterSource,
        CastSource,
        Test
    ).

with_statem_fixture(ModuleName, Phases, EnterSource, CastSource, Test) ->
    Path = filename:join("_build", ModuleName ++ ".erl"),
    ok = filelib:ensure_dir(Path),
    Source = iolist_to_binary([
        "-module(", ModuleName, ").\n",
        "-hls_data(cell).\n",
        "-hls_phases(", Phases, ").\n",
        "-hls_outputs([out]).\n",
        "-hls_mailbox_capacity(2).\n",
        "-hls_tags([message]).\n",
        "-record(message, {\n",
        "  value = hls_type:zero() :: hls_nums:u32()\n",
        "}).\n",
        "-record(cell, {\n",
        "  value = hls_type:zero() :: hls_nums:u32()\n",
        "}).\n",
        "init([]) -> {ok, waiting, #cell{}}.\n",
        EnterSource,
        CastSource
    ]),
    ok = file:write_file(Path, Source),
    try
        Test(iolist_to_binary(xls_parse:to_xls(Path)))
    after
        ok = file:delete(Path)
    end.

repeat_phase_rejects_directive(Directive) ->
    CastSource = io_lib:format(
        "waiting(cast, #message{}, Cell) ->~n"
        "  {repeat_phase, Cell, ~p}.~n",
        [Directive]
    ),
    ?assertException(
        error,
        {bad_hls_statem_repeat_result, _, _},
        with_statem_fixture(
            "repeat_phase_directive_fixture",
            "[waiting]",
            CastSource,
            fun(_XLS) -> ok end
        )
    ).

assert_bad_init_head(ModuleName, InitSource) ->
    Path = filename:join("_build", ModuleName ++ ".erl"),
    ok = filelib:ensure_dir(Path),
    Source = iolist_to_binary([
        "-module(", ModuleName, ").\n",
        "-hls_data(cell).\n",
        "-hls_phases([waiting]).\n",
        "-hls_outputs([out]).\n",
        "-hls_mailbox_capacity(1).\n",
        "-hls_tags([message]).\n",
        "-record(message, {\n",
        "  value = hls_type:zero() :: hls_nums:u32()\n",
        "}).\n",
        "-record(cell, {\n",
        "  value = hls_type:zero() :: hls_nums:u32()\n",
        "}).\n",
        InitSource
    ]),
    ok = file:write_file(Path, Source),
    try
        ?assertException(
            error,
            {unsupported_hls_init_head, hls_statem, _, _, _},
            xls_parse:to_xls(Path)
        )
    after
        ok = file:delete(Path)
    end.

parse_clause(Source) ->
    [Clause] = parse_clauses(Source),
    Clause.

parse_clauses(Source) ->
    {ok, Tokens, _EndLine} = erl_scan:string(Source),
    {ok, {function, _Line, probe, _Arity, Clauses}} =
        erl_parse:parse_form(Tokens),
    Clauses.

callback_arguments() ->
    [
        xls_pattern_lower:record_argument(
            message,
            "message",
            "(Tag::MESSAGE, message, bits)"
        ),
        xls_pattern_lower:record_argument(
            state,
            "data",
            "(Tag::STATE, data)"
        )
    ].

%% Lowers parsed callback clauses with distinct no-match and body-failure sentinels.
-spec lower_callback_clauses(string()) -> binary().
lower_callback_clauses(Source) ->
    {Body, Result} = xls_callback_lower:lower(
        parse_clauses(Source),
        callback_arguments(),
        state,
        fun(R) -> R end,
        "no_clause",
        fun(_Kind) -> "body_failure" end,
        #{}
    ),
    iolist_to_binary(xls_clause_lower:print([Body, Result])).

%% Lowers one parsed expression clause against explicit runtime arguments and a failure sentinel.
-spec lower_expression_clause(string(), [xls_clause_lower:printable()]) -> binary().
lower_expression_clause(Source, Arguments) ->
    {Body, Result} = xls_clause_lower:branch_from_clause(
        parse_clause(Source),
        Arguments,
        state,
        fun(R) -> R end,
        "failure",
        #{}
    ),
    iolist_to_binary(xls_clause_lower:print([Body, Result])).
