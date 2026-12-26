-module(xls_source_helpers_tests).
-moduledoc "Source-only remote helper closure, namespace, preprocessing and saved-plan checks.".
-include_lib("eunit/include/eunit.hrl").

%% An imported module keeps its public entry and private implementation out of the actor file.
-spec emitted_module_preserves_public_private_boundary_test() -> ok.
emitted_module_preserves_public_private_boundary_test() ->
    with_sources([
        {"root.erl", actor("remote_math:outer(Value)")},
        {"remote_math.erl", module(remote_math, ["outer/1"], [
            function(outer, "inner(Value)"), function(inner, "Value + 1"),
            "host_only() -> io:format(\"not hardware\"), unsupported().\n"
        ])}
    ], fun(Directory) ->
        Artifact = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Main = xls_emitted:bytes(Artifact),
        ?assertMatch(#{"source_helpers_actor_helpers/remote_math.x" := _},
            xls_emitted:dependencies(Artifact)),
        ?assertEqual(1, map_size(xls_emitted:dependencies(Artifact))),
        Remote = maps:get("source_helpers_actor_helpers/remote_math.x",
            xls_emitted:dependencies(Artifact)),
        ?assertNotEqual(nomatch, binary:match(Main, <<"import source_helpers_actor_helpers.remote_math;">>)),
        ?assertNotEqual(nomatch, binary:match(Main, <<"remote_math::outer(">>)),
        ?assertEqual(nomatch, binary:match(Main, <<"fn outer(">>)),
        ?assertEqual(nomatch, binary:match(Main, <<"fn inner(">>)),
        {Inner, _} = binary:match(Remote, <<"fn inner(">>),
        {Outer, _} = binary:match(Remote, <<"pub fn outer(">>),
        ?assert(Inner < Outer),
        ?assertEqual(nomatch, binary:match(Remote, <<"pub fn inner(">>)),
        ?assertEqual(nomatch, binary:match(Remote, <<"remote_math::inner(">>)),
        ?assertEqual(nomatch, binary:match(Remote, <<"host_only">>)),
        ok
    end).

%% Transitive source calls remain qualified imports while each module scopes its private calls.
-spec emitted_transitive_calls_keep_module_boundaries_test() -> ok.
emitted_transitive_calls_keep_module_boundaries_test() ->
    with_sources([
        {"root.erl", actor("outer_math:value(Value)")},
        {"outer_math.erl", module(outer_math, ["value/1"], [
            function(value, "inner_math:value(Value)")])},
        {"inner_math.erl", module(inner_math, ["value/1"], [
            function(value, "private_value(Value)"), function(private_value, "Value + 4")])}
    ], fun(Directory) ->
        Artifact = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Dependencies = xls_emitted:dependencies(Artifact),
        ?assertEqual(2, map_size(Dependencies)),
        Outer = maps:get("source_helpers_actor_helpers/outer_math.x", Dependencies),
        Inner = maps:get("source_helpers_actor_helpers/inner_math.x", Dependencies),
        ?assertNotEqual(nomatch, binary:match(Outer,
            <<"import source_helpers_actor_helpers.inner_math;">>)),
        ?assertNotEqual(nomatch, binary:match(Outer, <<"inner_math::value(">>)),
        ?assertEqual(nomatch, binary:match(Inner, <<"source_helpers_actor_helpers.outer_math">>)),
        ?assertNotEqual(nomatch, binary:match(Inner, <<"fn private_value(">>)),
        ?assertEqual(nomatch, binary:match(Inner, <<"pub fn private_value(">>)),
        ?assertEqual(nomatch, binary:match(Inner, <<"inner_math::private_value(">>)),
        ok
    end).

%% A finite nonrecursive function graph may nevertheless require illegal circular DSLX imports.
-spec acyclic_functions_with_circular_modules_are_rejected_test() -> ok.
acyclic_functions_with_circular_modules_are_rejected_test() ->
    with_sources([
        {"root.erl", root("cycle_left:start(Value)")},
        {"cycle_left.erl", module(cycle_left, ["start/1", "finish/1"], [
            function(start, "cycle_right:relay(Value)"), function(finish, "Value + 1")])},
        {"cycle_right.erl", module(cycle_right, ["relay/1"], [
            function(relay, "cycle_left:finish(Value)")])}
    ], fun(Directory) ->
        {_, Helpers} = prepare(Directory, []),
        ?assertEqual(3, length(Helpers)),
        ?assertException(error, {circular_xls_source_modules, _},
            xls_helpers:modules(Helpers, cell, #{})),
        ok
    end).

%% Overloaded Erlang names need distinct DSLX symbols in both definitions and callsites.
-spec emitted_overloads_receive_matching_arity_names_test() -> ok.
emitted_overloads_receive_matching_arity_names_test() ->
    with_sources([
        {"root.erl", actor("overload_math:value(Value) + overload_math:value(Value, Value)")},
        {"overload_math.erl", module(overload_math, ["value/1", "value/2"], [
            function(value, "Value + 1"),
            "-spec value(hls_nums:u32(), hls_nums:u32()) -> hls_nums:u32().\n",
            "value(Left, Right) -> Left + Right.\n"])}
    ], fun(Directory) ->
        Artifact = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Main = xls_emitted:bytes(Artifact),
        Remote = maps:get("source_helpers_actor_helpers/overload_math.x",
            xls_emitted:dependencies(Artifact)),
        lists:foreach(fun(Arity) ->
            Name = "value__" ++ integer_to_list(Arity),
            ?assertNotEqual(nomatch, binary:match(Main, list_to_binary("overload_math::" ++ Name ++ "("))),
            ?assertNotEqual(nomatch, binary:match(Remote, list_to_binary("pub fn " ++ Name ++ "(")))
        end, [1, 2]),
        ok
    end).

%% An existing source spelling cannot silently capture an overload's generated symbol.
-spec emitted_overload_name_collision_is_rejected_test() -> ok.
emitted_overload_name_collision_is_rejected_test() ->
    with_sources([
        {"root.erl", root("overload_math:value(Value) + overload_math:value(Value, Value) + overload_math:value__1(Value)")},
        {"overload_math.erl", module(overload_math, ["value/1", "value/2", "value__1/1"], [
            function(value, "Value + 1"), function(value__1, "Value + 2"),
            "-spec value(hls_nums:u32(), hls_nums:u32()) -> hls_nums:u32().\n",
            "value(Left, Right) -> Left + Right.\n"])}
    ], fun(Directory) ->
        ?assertException(error, {xls_source_helper_name_collision, _}, prepare(Directory, [])),
        ok
    end).

%% DSLX keywords and the escape prefix are encoded injectively, including module aliases.
-spec emitted_quoted_names_keep_distinct_escaped_symbols_test() -> ok.
emitted_quoted_names_keep_distinct_escaped_symbols_test() ->
    with_sources([
        {"root.erl", actor("'odd-math':'fn'(Value) + 'odd-math':erl_escape_666e(Value)")},
        {"odd-math.erl", [
            "-module('odd-math').\n-export(['fn'/1, erl_escape_666e/1]).\n",
            "-spec 'fn'(hls_nums:u32()) -> hls_nums:u32().\n'fn'(Value) -> Value + 1.\n",
            function(erl_escape_666e, "Value + 2")
        ]}
    ], fun(Directory) ->
        Artifact = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Alias = escaped('odd-math'),
        Dependencies = xls_emitted:dependencies(Artifact),
        Remote = maps:get("source_helpers_actor_helpers/" ++ Alias ++ ".x", Dependencies),
        Main = xls_emitted:bytes(Artifact),
        lists:foreach(fun(Function) ->
            Name = escaped(Function),
            ?assertNotEqual(nomatch, binary:match(Main, list_to_binary(Alias ++ "::" ++ Name ++ "("))),
            ?assertNotEqual(nomatch, binary:match(Remote, list_to_binary("pub fn " ++ Name ++ "(")))
        end, ['fn', erl_escape_666e]),
        ok
    end).

%% An exported source function cannot shadow the failure runtime module it imports.
-spec emitted_function_names_do_not_capture_runtime_imports_test() -> ok.
emitted_function_names_do_not_capture_runtime_imports_test() ->
    with_sources([
        {"root.erl", actor("reserved_math:hls_failure(Value)")},
        {"reserved_math.erl", module(reserved_math, ["hls_failure/1"], [
            function(hls_failure, "Value + 1")])}
    ], fun(Directory) ->
        Artifact = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Remote = maps:get("source_helpers_actor_helpers/reserved_math.x",
            xls_emitted:dependencies(Artifact)),
        {Qualified, Name} = actor_helper_name(Directory, reserved_math, true),
        ?assertNotEqual("hls_failure", Name),
        ?assertNotEqual(nomatch, binary:match(Remote, <<"import hls_failure;">>)),
        ?assertNotEqual(nomatch, binary:match(Remote, list_to_binary("pub fn " ++ Name ++ "("))),
        ?assertEqual(nomatch, binary:match(Remote, <<"fn hls_failure(">>)),
        ?assertNotEqual(nomatch, binary:match(xls_emitted:bytes(Artifact),
            list_to_binary(Qualified ++ "("))),
        ok
    end).

%% Local function and imported-module namespaces are distinct in Erlang but shared in DSLX.
-spec emitted_private_names_do_not_capture_source_imports_test() -> ok.
emitted_private_names_do_not_capture_source_imports_test() ->
    with_sources([
        {"root.erl", actor("outer_math:value(Value)")},
        {"outer_math.erl", module(outer_math, ["value/1"], [
            function(value, "inner_math(Value) + inner_math:value(Value)"),
            function(inner_math, "Value + 1")])},
        {"inner_math.erl", module(inner_math, ["value/1"], [function(value, "Value + 2")])}
    ], fun(Directory) ->
        Artifact = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Remote = maps:get("source_helpers_actor_helpers/outer_math.x",
            xls_emitted:dependencies(Artifact)),
        {_Qualified, Name} = actor_helper_name(Directory, outer_math, false),
        ?assertNotEqual("inner_math", Name),
        ?assertNotEqual(nomatch, binary:match(Remote,
            <<"import source_helpers_actor_helpers.inner_math;">>)),
        ?assertNotEqual(nomatch, binary:match(Remote, <<"inner_math::value(">>)),
        ?assertNotEqual(nomatch, binary:match(Remote, list_to_binary("fn " ++ Name ++ "("))),
        ?assertEqual(nomatch, binary:match(Remote, list_to_binary("pub fn " ++ Name ++ "("))),
        ?assertEqual(nomatch, binary:match(Remote, <<"fn inner_math(">>)),
        ok
    end).

%% Retained snapshots may be broader than a later root selection; absent modules are not imports.
-spec narrower_reselection_omits_absent_module_imports_test() -> ok.
narrower_reselection_omits_absent_module_imports_test() ->
    with_sources([
        {"root.erl", [root("left_math:value(Value)"),
            "other(Value) -> right_math:value(Value).\n"]},
        {"left_math.erl", module(left_math, ["value/1"], [function(value, "Value + 1")])},
        {"right_math.erl", module(right_math, ["value/1"], [function(value, "Value + 2")])}
    ], fun(Directory) ->
        {ok, Source} = hls_source:parse_file(filename:join(Directory, "root.erl"), []),
        Broad = xls_hardware_source:select(Source, [{root, 1}, {other, 1}]),
        ?assertEqual(['source_helpers_root_helpers.left_math',
            'source_helpers_root_helpers.right_math'], xls_helper_modules:imports(Broad)),
        Narrow = xls_hardware_source:select(Broad, [{root, 1}]),
        ?assertEqual(['source_helpers_root_helpers.left_math'], xls_helper_modules:imports(Narrow)),
        ?assertNot(lists:member('source_helpers_root_helpers.right_math',
            xls_dslx_imports:from_forms(Narrow))),
        {Prepared, Helpers} = xls_helpers:prepare(Narrow, [{root, 1}]),
        ?assertEqual(['source_helpers_root_helpers.left_math'], xls_helper_modules:imports(Prepared)),
        ?assertEqual(["source_helpers_root_helpers/left_math.x"],
            maps:keys(xls_helpers:modules(Helpers, cell, #{}))),
        ok
    end).

%% A public source function may use private helpers without importing host code.
-spec exported_function_and_private_closure_test() -> ok.
exported_function_and_private_closure_test() ->
    with_sources([
        {"root.erl", root("remote_math:outer(Value) + remote_math:outer(Value)")},
        {"remote_math.erl", module(remote_math, ["outer/1"], [
            function(outer, "inner(Value)"),
            function(inner, "Value + 1"),
            "host_only() -> io:format(\"not hardware\"), unsupported().\n"
        ])}
    ], fun(Directory) ->
        {Forms, Helpers} = prepare(Directory, []),
        ?assertEqual(2, length(Helpers)),
        ?assertEqual(2, length(lists:usort([Name || #{name := Name} <- Helpers]))),
        ?assertEqual([], remote_calls(remote_math, Forms)),
        ?assertEqual(false, contains_atom(host_only, Helpers)),
        ?assertEqual([remote_math], dependency_modules(Forms)),
        ok
    end).

%% Qualified self calls obey ordinary Erlang export visibility.
-spec qualified_public_self_call_test() -> ok.
qualified_public_self_call_test() ->
    with_sources([
        {"root.erl", root("public_math:outer(Value)")},
        {"public_math.erl", module(public_math, ["outer/1", "inner/1"], [
            function(outer, "public_math:inner(Value)"), function(inner, "Value + 1")])}
    ], fun(Directory) ->
        {_, Helpers} = prepare(Directory, []),
        ?assertEqual(2, length(Helpers)),
        ok
    end).

%% A remote spelling cannot use a private implementation even inside its own module.
-spec qualified_private_self_call_is_rejected_test() -> ok.
qualified_private_self_call_is_rejected_test() ->
    with_sources([
        {"root.erl", root("public_math:outer(Value)")},
        {"public_math.erl", module(public_math, ["outer/1"], [
            function(outer, "public_math:inner(Value)"), function(inner, "Value + 1")])}
    ], fun(Directory) ->
        ?assertException(error, {unexported_xls_source_helper, {public_math, inner, 1}, _},
            prepare(Directory, [])),
        ok
    end).

%% Identically named functions in three source modules must not capture each other.
-spec module_namespaces_are_distinct_test() -> ok.
module_namespaces_are_distinct_test() ->
    with_sources([
        {"root.erl", [root("value(Value) + left_math:value(Value) + right_math:value(Value)"),
            function(value, "Value + 3")]},
        {"left_math.erl", module(left_math, ["value/1"], [function(value, "Value + 1")])},
        {"right_math.erl", module(right_math, ["value/1"], [function(value, "Value + 2")])}
    ], fun(Directory) ->
        {_, Helpers} = prepare(Directory, []),
        ?assertEqual(3, length(Helpers)),
        ?assertEqual(3, length(lists:usort([Name || #{name := Name} <- Helpers]))),
        ok
    end).

%% A transitive remote call adds its own public function and private implementation once.
-spec nested_remote_calls_test() -> ok.
nested_remote_calls_test() ->
    with_sources([
        {"root.erl", root("outer_math:value(Value)")},
        {"outer_math.erl", module(outer_math, ["value/1"], [
            function(value, "inner_math:value(Value)")])},
        {"inner_math.erl", module(inner_math, ["value/1"], [
            function(value, "private_value(Value)"), function(private_value, "Value + 4")])}
    ], fun(Directory) ->
        {Forms, Helpers} = prepare(Directory, []),
        ?assertEqual(3, length(Helpers)),
        ?assertEqual([inner_math, outer_math], dependency_modules(Forms)),
        ?assertEqual([], remote_calls(inner_math, Helpers)),
        ok
    end).

%% Public remote syntax does not grant access to a private source function.
-spec private_remote_function_is_rejected_test() -> ok.
private_remote_function_is_rejected_test() ->
    with_sources([
        {"root.erl", root("private_math:value(Value)")},
        {"private_math.erl", module(private_math, [], [function(value, "Value")])}
    ], fun(Directory) ->
        ?assertException(error, {unexported_xls_source_helper, {private_math, value, 1}, _},
            prepare(Directory, [])),
        ok
    end).

%% An exported declaration without a definition cannot become an opaque provider call.
-spec missing_exported_definition_is_rejected_test() -> ok.
missing_exported_definition_is_rejected_test() ->
    with_sources([
        {"root.erl", root("missing_math:value(Value)")},
        {"missing_math.erl", module(missing_math, ["value/1"], [])}
    ], fun(Directory) ->
        ?assertException(error, {undefined_xls_source_helper, {missing_math, value, 1}, _},
            prepare(Directory, [])),
        ok
    end).

%% Source recursion remains a finite graph and reaches the ordinary recursion diagnostic.
-spec cross_module_recursion_is_rejected_test() -> ok.
cross_module_recursion_is_rejected_test() ->
    with_sources([
        {"root.erl", root("cycle_left:value(Value)")},
        {"cycle_left.erl", module(cycle_left, ["value/1"], [
            function(value, "cycle_right:value(Value)")])},
        {"cycle_right.erl", module(cycle_right, ["value/1"], [
            function(value, "cycle_left:value(Value)")])}
    ], fun(Directory) ->
        ?assertException(error, {recursive_xls_helpers, _}, prepare(Directory, [])),
        ok
    end).

%% Macro definitions and includes come from the caller's captured preprocessing context.
-spec explicit_source_root_and_macro_context_test() -> ok.
explicit_source_root_and_macro_context_test() ->
    with_sources([
        {"root.erl", root("configured_math:value(Value)")},
        {"library/configured_math.erl", module(configured_math, ["value/1"], [
            "-include(\"offset.hrl\").\n", function(value, "Value + ?OFFSET")])},
        {"library/offset.hrl", "-define(OFFSET, ?BASE_OFFSET).\n"}
    ], fun(Directory) ->
        Options = [{i, filename:join(Directory, "library")}, {d, 'BASE_OFFSET', 17}],
        {Forms, Helpers} = prepare(Directory, Options),
        ?assertEqual([configured_math], dependency_modules(Forms)),
        ?assertMatch([#{clauses := [{clause, _, _, _, [
            {op, _, '+', {var, _, 'Value'}, {xls_typed_integer, _, _, 17}}
        ]}]}], Helpers),
        ok
    end).

%% A matching filename with another module declaration is not the requested library.
-spec mismatched_module_declaration_is_rejected_test() -> ok.
mismatched_module_declaration_is_rejected_test() ->
    with_sources([
        {"root.erl", root("expected_math:value(Value)")},
        {"expected_math.erl", module(unrelated_math, ["value/1"], [function(value, "Value")])}
    ], fun(Directory) ->
        ?assertException(error, {xls_source_module_mismatch, expected_math, unrelated_math, _},
            prepare(Directory, [])),
        ok
    end).

%% A custom provider's export keeps its operations at the established transpile boundary.
-spec source_provider_precedence_test() -> ok.
source_provider_precedence_test() ->
    with_sources([
        {"root.erl", root("custom_provider:value(Value)")},
        {"custom_provider.erl", module(custom_provider, ["value/1", "transpile/3"], [
            function(value, "unsupported(Value)"),
            "transpile(_, _, _) -> error(must_not_be_called_during_selection).\n"
        ])}
    ], fun(Directory) ->
        {Forms, Helpers} = prepare(Directory, []),
        ?assertEqual([], Helpers),
        ?assertMatch([_], remote_calls(custom_provider, Forms)),
        ok
    end).

%% Standard provider calls stay external even if a misleading same-named source is adjacent.
-spec builtin_provider_precedence_test() -> ok.
builtin_provider_precedence_test() ->
    with_sources([
        {"root.erl", root("hls_nums:u32()")},
        {"hls_nums.erl", module(hls_nums, ["u32/0"], ["u32() -> unsupported().\n"])}
    ], fun(Directory) ->
        {Forms, Helpers} = prepare(Directory, []),
        ?assertEqual([], Helpers),
        ?assertMatch([_], remote_calls(hls_nums, Forms)),
        ok
    end).

%% Compiling source must not load a BEAM or execute an on_load callback.
-spec source_discovery_never_executes_module_test() -> ok.
source_discovery_never_executes_module_test() ->
    with_sources([
        {"root.erl", root("source_only_math:value(Value)")},
        {"source_only_math.erl", module(source_only_math, ["value/1"], [
            "-on_load(trap/0).\n",
            "trap() -> error(source_module_was_loaded).\n",
            function(value, "Value")])}
    ], fun(Directory) ->
        ?assertEqual(false, code:is_loaded(source_only_math)),
        {_, [_]} = prepare(Directory, []),
        ?assertEqual(false, code:is_loaded(source_only_math)),
        ok
    end).

%% Concrete aliases expand in the defining module, even with a conflicting caller alias.
-spec imported_concrete_alias_test() -> ok.
imported_concrete_alias_test() ->
    with_sources([
        {"root.erl", [root("typed_math:value(Value)"), "-type sample_number() :: boolean().\n"]},
        {"typed_math.erl", module(typed_math, ["value/1"], [
            "-type sample_number() :: hls_nums:u32().\n",
            "-spec value(sample_number()) -> sample_number().\nvalue(Value) -> Value + 1.\n"])}
    ], fun(Directory) -> {_, [_]} = prepare(Directory, []), ok end).

%% Recursive declarations fail during bounded source resolution, not tool execution.
-spec recursive_imported_alias_test() -> ok.
recursive_imported_alias_test() ->
    with_sources([
        {"root.erl", root("typed_math:value(Value)")},
        {"typed_math.erl", module(typed_math, ["value/1"], [
            "-type first() :: second().\n-type second() :: first().\n",
            "-spec value(first()) -> first().\nvalue(Value) -> Value.\n"])}
    ], fun(Directory) ->
        ?assertException(error, {recursive_hls_type, _}, prepare(Directory, [])), ok
    end).

%% Imported records follow ordinary hardware field/default validation.
-spec missing_imported_record_default_test() -> ok.
missing_imported_record_default_test() ->
    with_sources([
        {"root.erl", root("typed_math:value(Value)")},
        {"typed_math.erl", module(typed_math, ["value/1"], [
            "-record(number, {value :: hls_nums:u32()}).\n",
            "-spec value(#number{}) -> hls_nums:u32().\n",
            "value(#number{value = Value}) -> Value.\n"])}
    ], fun(Directory) ->
        ?assertException(error, {missing_hls_record_default,number,value,_}, prepare(Directory, [])),
        ok
    end).

%% A helper may use the default spelling of the generated record module.
%% Its private record is captured even when the actor never mentions that record.
-spec helper_named_record_types_test() -> ok.
helper_named_record_types_test() ->
    with_sources([
        {"root.erl", actor("record_types:value(Value)")},
        {"record_types.erl", module(record_types, ["value/1"], [
            "-record(box, {a = 0 :: hls_nums:u32()}).\n",
            "-spec value(hls_nums:u32()) -> hls_nums:u32().\n",
            "value(V) -> read(#box{a = V}).\n",
            "-spec read(#box{}) -> hls_nums:u32().\n",
            "read(#box{a = V}) -> V.\n"])}
    ], fun(Directory) ->
        Deps = xls_emitted:dependencies(xls_parse:to_artifact(filename:join(Directory, "root.erl"))),
        Math = maps:get("source_helpers_actor_helpers/record_types.x", Deps),
        ?assertNotEqual(nomatch, binary:match(Math, <<"pub fn value(">>)),
        [Schema] = [Path || {Path, Bytes} <- maps:to_list(Deps),
                            binary:match(Bytes, <<"pub struct Box">>) =/= nomatch],
        ?assertNotEqual("source_helpers_actor_helpers/record_types.x", Schema),
        ok
    end).

%% Reusing a record name across modules cannot change the actor's bit interpretation.
-spec incompatible_imported_layout_test_() -> [{string(), fun(() -> ok)}].
incompatible_imported_layout_test_() ->
    [{Label, fun() ->
        with_sources([
            {"root.erl", root("read_cell:value(Value)")},
            {"read_cell.erl", module(read_cell, ["value/1"], [
                "-record(cell, {", Field, "}).\n",
                "-spec value(#cell{}) -> hls_nums:u32().\n",
                "value(#cell{}) -> 0.\n"])}
        ], fun(Directory) ->
            ?assertException(error, {conflicting_xls_helper_record,cell,_,_}, prepare(Directory, [])),
            ok
        end)
    end} || {Label, Field} <- [
        {"same width, different name", "other = 0 :: hls_nums:u32()"},
        {"same width, different signedness", "value = 0 :: hls_nums:s32()"}
    ]].

%% Equal-width atom fields with the same members can encode opposite bit values.
-spec incompatible_enum_order_test() -> ok.
incompatible_enum_order_test() ->
    with_sources([
        {"root.erl", [root("enum_reader:bit(#sample{basis = x})"),
                      "-record(sample, {basis = hls_type:zero() :: x | z}).\n"]},
        {"enum_reader.erl", module(enum_reader, ["bit/1"], [
            "-record(sample, {basis = hls_type:zero() :: z | x}).\n",
            "-spec bit(#sample{}) -> boolean().\nbit(#sample{basis = Basis}) -> Basis =:= x.\n"])}
    ], fun(Directory) ->
        ?assertException(error, {conflicting_xls_helper_record,sample,_,_}, prepare(Directory, [])),
        ok
    end).

%% Same spelling in two private modules does not make a type public. Both
%% modules select busy using their own definitions, including a literal call.
-spec private_enum_index_test() -> ok.
private_enum_index_test() ->
    with_sources([
        {"root.erl", [root("hls_enum:index(mode, busy) + encoder:bit(busy)"),
                      "-type mode() :: idle | busy.\n"]},
        {"encoder.erl", encoder("-type mode() :: busy | idle.\n")}
    ], fun(Directory) ->
        {Forms, [Helper]} = prepare(Directory, []),
        Root = hls_source:find_function(Forms, root, 1),
        ?assertEqual([1, 0], enum_codes(Root)),
        ?assertEqual([], enum_codes(maps:get(clauses, Helper))),
        ok
    end).

%% A typed value cannot cross a call with another encoding, even at equal width.
-spec enum_index_argument_conflict_test() -> ok.
enum_index_argument_conflict_test() ->
    with_sources([
        {"root.erl", [root("encoder:bit(Value#input.mode)"),
                      "-record(input, {mode = idle :: idle | busy}).\n"]},
        {"encoder.erl", encoder("-type mode() :: busy | idle.\n")}
    ], fun(Directory) ->
        ?assertException(error, {incompatible_xls_enum, _, _, _}, prepare(Directory, [])),
        ok
    end).

%% An integer mask no longer carries an enum domain. The same shared header
%% must still agree at both inclusion points when preprocessing differs.
-spec shared_enum_mask_test_() -> [term()].
shared_enum_mask_test_() ->
    [?_test(shared_enum_mask(Reverse)) || Reverse <- [false, true]].

%% Only the include environment changes. Even the mask argument is a literal.
-spec shared_enum_mask(boolean()) -> ok.
shared_enum_mask(Reverse) ->
    Define = case Reverse of true -> "-define(REVERSE, true).\n"; false -> "" end,
    Include = "-include(\"mode.hrl\").\n",
    with_sources([
        {"mode.hrl", "-ifdef(REVERSE).\n-type mode() :: busy | idle.\n-else.\n"
                     "-type mode() :: idle | busy.\n-endif.\n"},
        {"root.erl", [root("encoder:bit(busy) bsr hls_enum:index(mode, busy)"), Include]},
        {"encoder.erl", encoder([Define, Include])}
    ], fun(Directory) ->
        case Reverse of
            false -> {_, [_]} = prepare(Directory, []);
            true -> ?assertException(error, {conflicting_xls_helper_enum, mode, _, _},
                                     prepare(Directory, []))
        end,
        ok
    end).

%% A private synonym and a different include path must not obscure a
%% conflict. The actor consumes a mask without calling index itself.
-spec indirect_shared_enum_test() -> ok.
indirect_shared_enum_test() ->
    with_sources([
        {"mode.hrl", "-type shared() :: ?FIRST | ?SECOND.\n"},
        {"root.erl", [root("encoder:bit(busy)"), "-define(FIRST, idle).\n-define(SECOND, busy).\n"
                      "-include(\"mode.hrl\").\n"]},
        {"encoder.erl", encoder("-define(FIRST, busy).\n-define(SECOND, idle).\n"
                                 "-include(\"sub/../mode.hrl\").\n-type mode() :: shared().\n")},
        {"sub/marker", ""}
    ], fun(Directory) ->
        ?assertError({conflicting_xls_helper_enum, shared, source_helpers_root, encoder},
                     prepare(Directory, [])),
        ok
    end).

%% No other transform may participate, including a second index expansion.
-spec mixed_enum_transforms_test_() -> [term()].
mixed_enum_transforms_test_() ->
    [?_test(with_sources([
        {"root.erl", root("encoder:bit(busy)")},
        {"encoder.erl", encoder(["-compile({parse_transform, ", Other, "}).\n",
                                 "-type mode() :: idle | busy.\n"])}
    ], fun(Directory) ->
        ?assertError({unsupported_xls_source_helper, {encoder, bit, 1}, parse_transform},
                     prepare(Directory, [])),
        ok
    end)) || Other <- ["hls_atom_types", "hls_pack"]].

%% A transformed helper cannot borrow an enum from its caller.
-spec missing_helper_enum_test() -> ok.
missing_helper_enum_test() ->
    with_sources([
        {"root.erl", [root("encoder:bit(busy)"), "-type mode() :: busy | idle.\n"]},
        {"encoder.erl", module(encoder, ["bit/1"], [
            "-compile({parse_transform, hls_atom_types}).\n",
            "-spec bit(busy | idle) -> hls_nums:uN(2).\n",
            "bit(M) -> hls_enum:index(mode, M).\n"])}
    ], fun(Directory) ->
        ?assertException(error, {invalid_hls_enum_type, _, mode}, prepare(Directory, [])),
        ok
    end).

%% An ordinary pure module uses only the enum expansion transform.
-spec encoder(iodata()) -> iodata().
encoder(Type) ->
    module(encoder, ["bit/1"], [
        "-compile({parse_transform, hls_atom_types}).\n", Type,
        "-spec bit(mode()) -> hls_nums:uN(2).\n",
        "bit(M) -> hls_type:as(hls_nums:uN(2), 1) bsl hls_enum:index(mode, M).\n"]).

%% Read encoded literals independently of generated helper names.
-spec enum_codes(term()) -> [integer()].
enum_codes({xls_typed_integer, _, _, Code}) -> [Code];
enum_codes(T) when is_tuple(T) -> enum_codes(tuple_to_list(T));
enum_codes(L) when is_list(L) -> lists:append([enum_codes(X) || X <- L]);
enum_codes(_) -> [].

%% A standalone helper lacks the actor's parse transform and cannot borrow its type names.
-spec unexpanded_enum_index_test() -> ok.
unexpanded_enum_index_test() ->
    with_sources([
        {"root.erl", [root("raw_enum:value(Value)"), "-type mode() :: idle | busy.\n"]},
        {"raw_enum.erl", module(raw_enum, ["value/1"], [
            "-spec value(hls_nums:u32()) -> hls_nums:u32().\n",
            "value(_) -> hls_enum:index(mode, busy).\n"])}
    ], fun(Directory) ->
        ?assertError({unsupported_xls_source_helper, {raw_enum,value,1}, local_type_alias},
                     prepare(Directory, [])),
        ok
    end).

%% BEAM expands a default in a constructor, but never in a record pattern or update.
-spec untransformed_constructor_marker_test() -> ok.
untransformed_constructor_marker_test() ->
    with_sources([
        {"root.erl", root("raw_default:value(Value)")},
        {"raw_default.erl", module(raw_default, ["value/1"], [
            "-record(inner, {v = hls_type:zero() :: hls_nums:u32()}).\n",
            "-record(outer, {n = #inner{} :: #inner{}}).\n",
            "-spec value(hls_nums:u32()) -> hls_nums:u32().\n",
            "value(_) -> O = #outer{}, (O#outer.n)#inner.v.\n"])}
    ], fun(Directory) ->
        ?assertError({unsupported_xls_source_helper, {raw_default,value,1}, unexpanded_zero_default},
                     prepare(Directory, [])),
        ok
    end).

%% Parameterized aliases cannot be interpreted in the importing actor's namespace.
-spec unsupported_imported_alias_test() -> ok.
unsupported_imported_alias_test() ->
    with_sources([
        {"root.erl", root("typed_math:value(Value)")},
        {"typed_math.erl", module(typed_math, ["value/1"], [
            "-type sample_number(T) :: T.\n",
            "-spec value(sample_number(hls_nums:u32())) -> sample_number(hls_nums:u32()).\n",
            "value(Value) -> Value.\n"])}
    ], fun(Directory) ->
        ?assertError({unsupported_xls_source_helper, {typed_math,value,1}, local_type_alias},
            prepare(Directory, [])),
        ok
    end).

%% Erlang imported-function bindings must not accidentally resolve in the actor namespace.
-spec imported_function_declaration_is_rejected_test() -> ok.
imported_function_declaration_is_rejected_test() ->
    with_sources([
        {"root.erl", root("importing_math:value(Value)")},
        {"importing_math.erl", module(importing_math, ["value/1"], [
            "-import(other_math, [helper/1]).\n", function(value, "helper(Value)")])}
    ], fun(Directory) ->
        ?assertException(error,
            {unsupported_xls_source_helper, {importing_math, helper, 1}, imports},
            prepare(Directory, [])),
        ok
    end).

%% A declared import wins over an auto-imported BIF even for recognized binary operations.
-spec imported_size_function_cannot_become_builtin_test() -> ok.
imported_size_function_cannot_become_builtin_test() ->
    with_sources([
        {"root.erl", root("size_math:value(Value)")},
        {"size_math.erl", module(size_math, ["value/1"], [
            "-import(other_math, [byte_size/1]).\n",
            function(value, "byte_size(Value)")])}
    ], fun(Directory) ->
        ?assertException(error,
            {unsupported_xls_source_helper, {size_math, byte_size, 1}, imports},
            prepare(Directory, [])),
        ok
    end).

%% Reachable functions alone enter binary syntax and anonymous-function hardware checks.
-spec unreachable_host_syntax_is_ignored_test() -> ok.
unreachable_host_syntax_is_ignored_test() ->
    with_sources([
        {"root.erl", root("mixed_math:value(Value)")},
        {"mixed_math.erl", module(mixed_math, ["value/1", "host_binary/1", "host_fun/0"], [
            function(value, "Value + 1"),
            "host_binary(Value) -> <<Value:32/native>>.\n",
            "host_fun() -> fun() -> io:format(\"host only\") end.\n"])}
    ], fun(Directory) ->
        {Forms, [Helper]} = prepare(Directory, []),
        ?assertEqual([mixed_math], dependency_modules(Forms)),
        ?assertEqual(false, contains_atom(host_binary, Helper)),
        ?assertEqual(false, contains_atom(host_fun, Helper)),
        ok
    end).

%% The imported module's parse-transform semantics cannot be inferred from raw source.
-spec imported_parse_transform_is_rejected_without_running_test() -> ok.
imported_parse_transform_is_rejected_without_running_test() ->
    with_sources([
        {"root.erl", root("transformed_math:value(Value)")},
        {"transformed_math.erl", module(transformed_math, ["value/1"], [
            "-compile({parse_transform, source_transform_trap}).\n",
            function(value, "Value")])},
        {"source_transform_trap.erl", module(source_transform_trap, ["parse_transform/2"], [
            "parse_transform(_, _) -> error(source_transform_was_executed).\n"])}
    ], fun(Directory) ->
        ?assertEqual(false, code:is_loaded(source_transform_trap)),
        ?assertException(error,
            {unsupported_xls_source_helper, {transformed_math, value, 1}, parse_transform},
            prepare(Directory, [])),
        ?assertEqual(false, code:is_loaded(source_transform_trap)),
        ok
    end).

%% Selecting an already captured closure is idempotent and does not reread mutable files.
-spec repeated_selection_uses_captured_source_test() -> ok.
repeated_selection_uses_captured_source_test() ->
    with_sources([
        {"root.erl", root("captured_math:value(Value)")},
        {"captured_math.erl", module(captured_math, ["value/1"], [function(value, "Value + 1")])}
    ], fun(Directory) ->
        {ok, Forms} = hls_source:parse_file(filename:join(Directory, "root.erl"), []),
        Once = xls_hardware_source:select(Forms, [{root, 1}]),
        ok = file:write_file(filename:join(Directory, "captured_math.erl"),
            module(captured_math, ["value/1"], [function(value, "Value + 2")])),
        ?assertEqual(Once, xls_hardware_source:select(Once, [{root, 1}])),
        ok
    end).

%% Saved plans bind the actual imported source; a fresh compilation sees a helper edit.
-spec saved_plan_rejects_changed_helper_test() -> ok.
saved_plan_rejects_changed_helper_test() ->
    with_sources([
        {"root.erl", actor()},
        {"plan_math.erl", module(plan_math, ["value/1"], [function(value, "Value + 1")])}
    ], fun(Directory) ->
        File = filename:join(Directory, "root.erl"),
        {_, Plan} = xls_statem_plan:from_file(File, []),
        ok = xls_statem_plan:validate(File, [], Plan),
        Before = xls_statem_plan:provenance(Plan),
        ok = file:write_file(filename:join(Directory, "plan_math.erl"),
            module(plan_math, ["value/1"], [function(value, "Value + 2")])),
        {_, Changed} = xls_statem_plan:from_file(File, []),
        After = xls_statem_plan:provenance(Changed),
        ?assertNotEqual(maps:get(source_sha256, Before), maps:get(source_sha256, After)),
        ?assertNotEqual(maps:get(artifact_sha256, Before), maps:get(artifact_sha256, After)),
        ?assertError(stale_statem_plan, xls_statem_plan:validate(File, [], Plan)),
        ok
    end).

%% Imported failure references keep their include origin through function namespacing.
-spec imported_body_failure_keeps_source_location_test() -> ok.
imported_body_failure_keeps_source_location_test() ->
    with_sources([
        {"root.erl", actor()},
        {"plan_math.erl", module(plan_math, ["value/1"], [
            "-include(\"math_impl.hrl\").\n"])},
        {"math_impl.hrl", function(value, "case Value of 0 -> 0 end")}
    ], fun(Directory) ->
        Emitted = xls_parse:to_artifact(filename:join(Directory, "root.erl")),
        Sites = xls_emitted:sites(Emitted),
        ?assertMatch([_ | _], [Site || Site = #{kind := case_clause,
            file := <<"math_impl.hrl">>, line := 2} <- Sites]),
        [ImportedSite] = [Site || Site = #{kind := case_clause,
            file := <<"math_impl.hrl">>, line := 2} <- Sites],
        Remote = maps:get("source_helpers_actor_helpers/plan_math.x",
            xls_emitted:dependencies(Emitted)),
        Declaration = iolist_to_binary(xls_failure_sites:declarations([ImportedSite])),
        ?assertNotEqual(nomatch, binary:match(Remote, Declaration)),
        ?assertEqual(nomatch, binary:match(xls_emitted:bytes(Emitted), Declaration)),
        ?assertNotEqual(nomatch, binary:match(xls_emitted:bytes(Emitted), <<"plan_math::value(">>)),
        ok
    end).

%% Build-local paths must not distinguish the same captured source tree after relocation.
-spec relocated_source_tree_preserves_plan_identity_test() -> ok.
relocated_source_tree_preserves_plan_identity_test() ->
    Math = module(plan_math, ["value/1"], [function(value, "Value + 1")]),
    with_sources([
        {"first/root.erl", actor()}, {"first/plan_math.erl", Math},
        {"second/root.erl", actor()}, {"second/plan_math.erl", Math}
    ], fun(Directory) ->
        {_, First} = xls_statem_plan:from_file(filename:join([Directory, "first", "root.erl"]), []),
        {_, Second} = xls_statem_plan:from_file(filename:join([Directory, "second", "root.erl"]), []),
        ?assertEqual(xls_statem_plan:identity(First), xls_statem_plan:identity(Second)),
        ok
    end).

%% Keep the test directories independent while removing only files created by this fixture.
-spec with_sources([{file:filename(), iodata()}], fun((file:filename()) -> ok)) -> ok.
with_sources(Sources, Run) ->
    Directory = filename:absname(filename:join("_build", "source-helper-tests-" ++
        integer_to_list(erlang:unique_integer([positive])))),
    lists:foreach(fun({Relative, Body}) ->
        Filename = filename:join(Directory, Relative),
        ok = filelib:ensure_dir(Filename),
        ok = file:write_file(Filename, Body)
    end, Sources),
    try Run(Directory)
    after file:del_dir_r(Directory)
    end.

%% A non-callback root isolates helper discovery from protocol structure.
-spec root(iodata()) -> iodata().
root(Expression) -> [
    "-module(source_helpers_root).\n-hls_data(cell).\n-hls_tags([report]).\n",
    "-record(cell, {value = hls_type:zero() :: hls_nums:u32()}).\n",
    "-record(report, {value = hls_type:zero() :: hls_nums:u32()}).\n",
    "root(Value) -> ", Expression, ".\n"
].

%% Source modules need only ordinary exports and concrete value specifications.
-spec module(atom(), [string()], [iodata()]) -> iodata().
module(Name, Exports, Body) -> [
    "-module(", atom_to_list(Name), ").\n-export([", lists:join(", ", Exports), "]).\n", Body
].

%% Common arithmetic keeps this suite concerned with source ownership, not numeric lowering.
-spec function(atom(), iodata()) -> iodata().
function(Name, Expression) -> [
    "-spec ", atom_to_list(Name), "(hls_nums:u32()) -> hls_nums:u32().\n",
    atom_to_list(Name), "(Value) -> ", Expression, ".\n"
].

%% A small complete actor permits saved-plan identity checks without a workload fixture.
-spec actor() -> iodata().
actor() -> actor("plan_math:value(Value)").

%% Vary only the actor's numerical expression when testing generated helper modules.
-spec actor(iodata()) -> iodata().
actor(Expression) -> [
    "-module(source_helpers_actor).\n-behavior(hls_statem).\n",
    "-hls_data(cell).\n-hls_tags([request, report]).\n-hls_phases([waiting]).\n-hls_outputs([out]).\n",
    "-hls_mailbox_capacity(2).\n",
    "-record(cell, {value = hls_type:zero() :: hls_nums:u32()}).\n",
    "-record(request, {value = hls_type:zero() :: hls_nums:u32()}).\n",
    "-record(report, {value = hls_type:zero() :: hls_nums:u32()}).\n",
    "init([]) -> {ok, waiting, #cell{}}.\n",
    "waiting(enter, _, Cell) -> {Cell, [{cast, out, #report{value = Cell#cell.value}}]};\n",
    "waiting(cast, #request{value = Value}, Cell) ->\n",
    "  {repeat_phase, Cell#cell{value = ", Expression, "}, consume}.\n"
].

%% Spelling here checks the documented escaping convention independently of helper metadata.
-spec escaped(atom()) -> string().
escaped(Name) -> "erl_escape_" ++ binary_to_list(binary:encode_hex(atom_to_binary(Name), lowercase)).

%% Compare emitted definitions and callsites using the prepared name rather than its escape details.
-spec actor_helper_name(file:filename(), module(), boolean()) -> {string(), string()}.
actor_helper_name(Directory, Module, Public) ->
    {ok, Forms} = hls_source:parse_file(filename:join(Directory, "root.erl"), []),
    {_, Helpers} = xls_helpers:prepare(Forms, [{init, 1}, {waiting, 3}]),
    [{Qualified, Local}] = [{Q, N} || #{name := Q,
        owner := #{module := M, public := P, name := N}} <- Helpers,
        M =:= Module, P =:= Public],
    {Qualified, Local}.

%% Use the same public preparation entry as ordinary compiler helper tests.
-spec prepare(file:filename(), [hls_source:option()]) -> {[hls_source:form()], [map()]}.
prepare(Directory, Options) ->
    {ok, Forms} = hls_source:parse_file(filename:join(Directory, "root.erl"), Options),
    xls_helpers:prepare(Forms, [{root, 1}]).

%% Dependency ordering is not part of this assertion; module membership is.
-spec dependency_modules([hls_source:form()]) -> [atom()].
dependency_modules(Forms) ->
    lists:sort([Module || #{module := Module} <- xls_source_helpers:dependencies(Forms)]).

%% Inspect preserved provider syntax without interpreting or loading its module.
-spec remote_calls(atom(), term()) -> [term()].
remote_calls(Module, Call = {call, _, {remote, _, {atom, _, Module}, _}, Args}) ->
    [Call | remote_calls(Module, Args)];
remote_calls(Module, Map) when is_map(Map) -> remote_calls(Module, maps:values(Map));
remote_calls(Module, Tuple) when is_tuple(Tuple) -> remote_calls(Module, tuple_to_list(Tuple));
remote_calls(Module, List) when is_list(List) -> lists:append([remote_calls(Module, X) || X <- List]);
remote_calls(_, _) -> [].

%% Search only syntax atoms, avoiding incidental text in source metadata.
-spec contains_atom(atom(), term()) -> boolean().
contains_atom(Name, {atom, _, Name}) -> true;
contains_atom(Name, Map) when is_map(Map) -> contains_atom(Name, maps:values(Map));
contains_atom(Name, Tuple) when is_tuple(Tuple) -> contains_atom(Name, tuple_to_list(Tuple));
contains_atom(Name, List) when is_list(List) -> lists:any(fun(X) -> contains_atom(Name, X) end, List);
contains_atom(_, _) -> false.
