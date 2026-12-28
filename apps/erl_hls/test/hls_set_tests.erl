-module(hls_set_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").
%% A third-party constructor can give the same atom different meanings by position.
-hls_type_arguments({example, [atom_domain, literal]}).

%% Select at most one static output in Erlang order, even when its wire code is larger.
-spec dispatch_test() -> ok.
dispatch_test() ->
    M = hls_set_fixture,
    {ok, active, Initial} = M:init([]),
    {Initial, []} = M:active(enter, active, Initial),
    {active, Cell, consume} = M:active(cast, {request, [write], [audit, read]}, Initial),
    {Next, [{cast, audit, {report, audit}}]} = M:active(enter, active, Cell),
    {Final, [{cast, read, {report, read}}]} = M:active(enter, active, Next),
    {Done, [{cast, write, {report, write}}]} = M:active(enter, active, Final),
    {Done, []} = M:active(enter, active, Done),
    Interface = hls_actor_interface:from_module(M),
    ?assertEqual(1, hls_actor_interface:max_entry_effects(Interface)),
    [?assertEqual([report], hls_actor_interface:output_schemas(Interface, Port))
        || Port <- [write, audit, read]],
    ok.

%% Reject refutable, guarded and prebound head/tail patterns before specialization.
-spec invalid_split_test_() -> [term()].
invalid_split_test_() ->
    [?_assertException(error, {unsupported_entry_set_pattern, _},
        split("both", Pattern, "{Cell, []}", []))
     || Pattern <- ["[audit | Rest]", "[Port | Port]", "[Cell | Rest]", "[Port | Cell]",
                    "[Port | invalid]", "[Port, Next | Rest]", "[Port | Rest] when Port =:= audit"]].

%% Bound nested alternatives before constructing a copy for every possible head.
-spec split_limit_test() -> ok.
split_limit_test() ->
    Wrap = fun(_, Body) ->
        "case Cell#cell.both of [] -> {Cell, []}; [_ | _] -> " ++ Body ++ " end"
    end,
    Nested = lists:foldl(Wrap, "{Cell, []}", lists:seq(1, 5)),
    ?assertError({too_many_hls_statem_entry_variants, 256}, split("both", "[_ | _]", Nested, [])).

%% The field supplies the domain. Every member used as a port must be declared.
-spec split_domain_test() -> ok.
split_domain_test() ->
    ?assertException(error, {expected_entry_set, _, cell, empty},
        split("empty", "[Port | Rest]", "{Cell, []}", [])),
    ?assertError({undeclared_hls_statem_name, entry_output, read, [write, audit]},
        split("both", "[Port | _]", "{Cell, [{cast, Port, #report{}}]}", [write, audit])),
    Plan = split("both", "[_ | _]", "{Cell, [{cast, fixed, #report{}}]}", [fixed]),
    ?assertEqual(1, xls_statem_entry:max_effects(Plan)).

%% Every singleton and pair exercises priority independently of the reversed wire order.
%% Twenty-one ports plus the empty arm need at most five binary decisions.
-spec wide_dispatch_test() -> ok.
wide_dispatch_test() ->
    Ports = [a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u],
    Domain = string:join([atom_to_list(P) || P <- lists:reverse(Ports)], " | "),
    Forms = [parse("-module(wide_dispatch)."),
             parse("-record(cell, {ports = [] :: hls_set:set(" ++ Domain ++ ")})."),
             parse("-record(report, {})."),
             parse("active(enter, _, C) -> case C#cell.ports of [] -> {C, []};"
                   " [P | Rest] -> {C#cell{ports = Rest}, [{cast, P, #report{}}]} end.")],
    Expanded = xls_entry_comprehensions:forms(Forms, [active]),
    {function, _, active, 3, [Clause]} = lists:last(Expanded),
    ?assertEqual(1, xls_statem_entry:max_effects(xls_statem_entry:analyze(Clause, [report], Ports))),
    {function, _, active, 3, [{clause, _, _, _, Body}]} = lists:last(erl_expand_records:module(Expanded, [])),
    Sets = [[], Ports] ++ [[P] || P <- Ports] ++ [[P,Q] || P <- Ports, Q <- Ports, P < Q],
    lists:foreach(fun(Set) -> check_dispatch(Body, Set) end, Sets).

%% Count evaluated tests and removals so an eager tail in an unselected arm is observable.
-spec check_dispatch([erl_parse:abstract_expr()], [atom()]) -> ok.
check_dispatch(Body, Set) ->
    Counts = counters:new(2, []),
    Hook = fun
        ({hls_set, intersects}, [A,B]) -> counters:add(Counts, 1, 1), hls_set:intersects(A,B);
        ({hls_set, difference}, [A,B]) -> counters:add(Counts, 2, 1), hls_set:difference(A,B);
        ({M,F}, Args) -> apply(M,F,Args)
    end,
    Bindings = erl_eval:add_binding('C', {cell, Set}, erl_eval:new_bindings()),
    {value, Actual, _} = erl_eval:exprs(Body, Bindings, none, {value, Hook}),
    {Expected, Removals} = case Set of
        [] -> {{{cell, []}, []}, 0};
        [P | Rest] -> {{{cell, Rest}, [{cast, P, {report}}]}, 1}
    end,
    ?assertEqual(Expected, Actual),
    ?assertEqual(Removals, counters:get(Counts, 2)),
    ?assert(counters:get(Counts, 1) =< 5).

%% Exercise a nested case with the nonempty arm first, through static output validation.
-spec split(string(), string(), string(), [atom()]) -> map().
split(Field, Pattern, Result, Outputs) ->
    Record = parse("-record(cell, {both = hls_type:zero() :: hls_set:set(write | audit | read),"
                   " empty = false :: boolean()})."),
    Entry = parse("active(enter, _, Cell) -> case Cell#cell.empty of true -> {Cell, []};"
                  " false -> case Cell#cell." ++ Field ++ " of " ++ Pattern ++ " -> " ++
                  Result ++ "; [] -> {Cell, []} end end."),
    [_, {function, _, active, 3, [Clause]}] = xls_entry_comprehensions:forms([Record, Entry], [active]),
    xls_statem_entry:analyze(Clause, [report], Outputs).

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
    Forms = [parse(Decl) || Decl <- Decls],
    ?assertException(error, {incompatible_xls_set, _, _, _}, xls_helpers:prepare(Forms, [{root,1}])).

%% The consuming module supplies aliases. The provider supplies their interpretation.
-spec provider_argument_roles_test() -> ok.
provider_argument_roles_test() ->
    Forms = [parse("-type primary() :: west."),
             parse("-type direction() :: primary() | east | north.")],
    ?assertEqual({hls_type, ?MODULE, example, [hls_enum:enum([west]), west]},
                 resolved("hls_set_tests:example(primary(), west)", Forms)),
    ?assertEqual({hls_type, ?MODULE, example, [hls_enum:enum([west, east, north]), west]},
                 resolved("hls_set_tests:example(direction(), west)", Forms)),
    ?assertException(error, {invalid_hls_type_argument, ?MODULE, example, literal, _},
                     resolved("hls_set_tests:example(west, direction())", Forms)),
    ?assertException(error, {invalid_hls_type_argument, ?MODULE, example, atom_domain, _},
                     resolved("hls_set_tests:example(hls_nums:uN(4), west)", Forms)).

%% A constructor without metadata still accepts literal parameters. An enum cannot silently
%% become a number there, even when another arity of the same constructor declares a domain.
-spec undeclared_constructor_test() -> ok.
undeclared_constructor_test() ->
    Forms = [parse("-type direction() :: west | north.")],
    ?assertEqual({hls_type, ?MODULE, example, [west]},
                 resolved("hls_set_tests:example(west)", Forms)),
    ?assertException(error, {unsupported_hls_enum_container, _, _, _},
                     resolved("hls_set_tests:example(direction())", Forms)).

%% Resolve type syntax using the same source environment that supplies record-field aliases.
-spec resolved(string(), [erl_parse:abstract_form()]) -> hls_type:arg().
resolved(SourceType, Forms) ->
    {attribute, _, type, {value, Ast, []}} = parse("-type value() :: " ++ SourceType ++ "."),
    hls_type:descriptor(hls_records:resolve_type(Ast, Forms)).

%% Read real source syntax so the distinction between aliases and literal atoms is exercised.
-spec parse(string()) -> erl_parse:abstract_form().
parse(Source) ->
    {ok, Tokens, _} = erl_scan:string(Source),
    {ok, Form} = erl_parse:parse_form(Tokens),
    Form.
