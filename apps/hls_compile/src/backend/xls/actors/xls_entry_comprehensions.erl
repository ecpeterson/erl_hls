-module(xls_entry_comprehensions).
-moduledoc """
Expand finite generators and set patterns in state-entry callbacks.
A literal port in each alternative keeps interface inference and effect
validation independent of runtime routing.
""".

%% Normalize only the declared state-machine entry surface.
-export([forms/2, clause/1]).

%% Source names known to be bound, including unsafe names retained for later validation.
-type names() :: #{atom() => true}.
%% Copies count the enclosing set choices before cloning a branch.
-type state() :: #{
    next := non_neg_integer(),
    used := names(),
    forms := [hls_source:form()],
    copies := pos_integer()
}.
%% Generator domains contain only compile-time scalar and tuple values.
-type literal() :: atom() | integer() | tuple().

-doc "Specialize entry comprehensions and cases over a set field in the declared phase functions.".
-spec forms([hls_source:form()], [atom()]) -> [hls_source:form()].
forms(Forms, Phases) ->
    [
        case Form of
            {function, Line, Name, 3, Clauses} ->
                case lists:member(Name, Phases) of
                    true -> {function, Line, Name, 3, [entry(C, Forms) || C <- Clauses]};
                    false -> Form
                end;
            _ ->
                Form
        end
     || Form <- Forms
    ].

%% Event discrimination precedes specialization; cast and internal callbacks are unaffected.
-spec entry(erl_parse:abstract_clause(), [hls_source:form()]) -> erl_parse:abstract_clause().
entry({clause, _, [{atom, _, enter}, _, _], _, _} = Clause, Forms) -> clause(Clause, Forms);
entry(Clause, _) -> Clause.

-doc "Expands one-generator comprehensions over at most 256 literal atoms, integers or tuples. Literal/variable/tuple patterns skip mismatches. Preserves generator shadowing and iteration-local bindings; rejects filters, dynamic domains and nested comprehensions/closures.".
-spec clause(erl_parse:abstract_clause()) -> erl_parse:abstract_clause().
clause(Clause) -> clause(Clause, []).

%% Preserve the source bindings when introducing temporary selectors.
-spec clause(erl_parse:abstract_clause(), [hls_source:form()]) -> erl_parse:abstract_clause().
clause(Clause = {clause, Line, Patterns, Guards, Body}, Forms) ->
    State0 = #{next => 0, used => variables(Clause), forms => Forms, copies => 1},
    {Expanded, _Bound, _State} = expressions(Body, variables(Patterns), State0),
    {clause, Line, Patterns, Guards, Expanded}.

%% Track surrounding bindings in source order without executing expressions.
-spec expressions([term()], names(), state()) -> {[term()], names(), state()}.
expressions([], Bound, State) ->
    {[], Bound, State};
expressions([First | Rest], Bound0, State0) ->
    {Expanded, Bound1, State1} = expression(First, Bound0, State0),
    {Tail, Bound, State} = expressions(Rest, Bound1, State1),
    {[Expanded | Tail], Bound, State}.

%% A comprehension has its own binding scope; its locals never enter the continuation.
-spec expression(term(), names(), state()) -> {term(), names(), state()}.
expression({lc, Line, Body, Qualifiers}, Bound, State0) ->
    {Expanded, State} = comprehension(Line, Body, Qualifiers, Bound, State0),
    {Expanded, Bound, State};
expression({match, Line, Pattern, Value}, Bound0, State0) ->
    {Expanded, Bound, State} = expression(Value, Bound0, State0),
    {{match, Line, Pattern, Expanded}, maps:merge(Bound, variables(Pattern)), State};
expression({'case', Line, Subject, Clauses}, Bound0, State0) ->
    {Value, Bound1, State1} = expression(Subject, Bound0, State0),
    case_arms(Line, Value, Clauses, Bound1, State1);
expression({'if', Line, Clauses}, Bound0, State0) ->
    {Arms, Bound, State} = branches(Clauses, Bound0, State0),
    {{'if', Line, Arms}, Bound, State};
expression({block, Line, Body}, Bound0, State0) ->
    {Expanded, Bound, State} = expressions(Body, Bound0, State0),
    {{block, Line, Expanded}, Bound, State};
expression({'fun', _, _} = Value, Bound, State) ->
    {Value, Bound, State};
expression({named_fun, _, _, _} = Value, Bound, State) ->
    {Value, Bound, State};
expression(Tuple, Bound0, State0) when is_tuple(Tuple) ->
    {Expanded, Bound, State} = expressions(tuple_to_list(Tuple), Bound0, State0),
    {list_to_tuple(Expanded), Bound, State};
expression(List, Bound, State) when is_list(List) -> expressions(List, Bound, State);
expression(Value, Bound, State) ->
    {Value, Bound, State}.

%% Siblings inherit the same outer scope. Potentially unsafe exported names remain names,
%% so later ordinary lowering still diagnoses their use rather than treating them as fresh.
-spec branches([erl_parse:abstract_clause()], names(), state()) ->
    {[erl_parse:abstract_clause()], names(), state()}.
branches(Clauses, Outer, State0) ->
    {Expanded, {Bound, State}} = lists:mapfoldl(
        fun({clause, Line, Patterns, Guards, Body}, {Seen, Acc}) ->
            {Result, After, Next} = expressions(Body, maps:merge(Outer, variables(Patterns)), Acc),
            {{clause, Line, Patterns, Guards, Result}, {maps:merge(Seen, After), Next}}
        end,
        {Outer, State0},
        Clauses
    ),
    {Expanded, Bound, State}.

%% Exact lists use ordinary pattern lowering. A variable tail asks for a split.
-spec case_arms(erl_anno:anno(), term(), [erl_parse:abstract_clause()], names(), state()) ->
    {tuple(), names(), state()}.
case_arms(L, Field, Clauses, Bound, State = #{forms := Forms}) ->
    Splits = [C || C = {clause, _, [Pattern], _, _} <- Clauses, open_tail(Pattern)],
    case {Splits, Field} of
        {[], _} ->
            {Arms, After, Next} = branches(Clauses, Bound, State),
            {{'case', L, Field, Arms}, After, Next};
        {[Split], {record_field, _, _, Record, {atom, _, Name}}} when Forms =/= [] ->
            Members = set_members(Record, Name, L, Forms),
            expand_set(L, Field, Members, Split, Clauses -- [Split], Bound, State);
        _ ->
            error({unsupported_entry_set_pattern, L})
    end.

%% Reject malformed tails and multi-element prefixes through the same diagnostic.
-spec open_tail(erl_parse:abstract_expr()) -> boolean().
open_tail({cons, _, _, {nil, _}}) -> false;
open_tail({cons, _, _, Tail = {cons, _, _, _}}) -> open_tail(Tail);
open_tail({cons, _, _, _}) -> true;
open_tail(_) -> false.

%% An ordset's head is the smallest atom, independent of bit positions in its codebook.
-spec set_members(atom(), atom(), erl_anno:anno(), [hls_source:form()]) -> [atom()].
set_members(Record, Name, L, Forms) ->
    [Decl | _] = hls_records:value_declarations(Forms, [Record]),
    case proplists:get_value(Name, hls_records:fields(Decl)) of
        {hls_type, hls_set, set, [{hls_type, hls_enum, enum, [Members]}]} ->
            lists:sort(Members);
        _ ->
            error({expected_entry_set, L, Record, Name})
    end.

%% Evaluate the subject once. Only the first selected arm computes the tail or payload.
-spec expand_set(erl_anno:anno(), tuple(), [atom()], tuple(), [tuple()], names(), state()) ->
    {tuple(), names(), state()}.
expand_set(
    L,
    Field,
    Members,
    {clause, _, [Pattern = {cons, _, {var, _, Head}, Tail = {var, _, Rest}}], [], Body},
    [{clause, _, [{nil, _}], [], Empty}],
    Bound,
    State0 = #{copies := Copies}
) when
    Head =:= '_' orelse not is_map_key(Head, Bound),
    Rest =:= '_' orelse not is_map_key(Rest, Bound),
    Head =/= Rest orelse Head =:= '_'
->
    %% Bound nested specialization before constructing any copies.
    Count = Copies * length(Members),
    if
        Count >= 256 -> error({too_many_hls_statem_entry_variants, 256});
        true -> ok
    end,
    {Default, EmptyBound, State1} = expressions(Empty, Bound, State0),
    {Nonempty, BodyBound, State2} = expressions(
        Body, maps:merge(Bound, variables(Pattern)), State1#{copies := Count}
    ),
    {Name, State3} = fresh(State2#{copies := Copies}),
    Set = {var, L, Name},
    Choices = [
        begin
            Bind =
                case Rest of
                    '_' -> [];
                    _ -> [{match, L, Tail, set_call(L, difference, Set, [Member])}]
                end,
            Selected = substitute(Nonempty, #{Head => Member}, #{}),
            {Member, Bind ++ Selected}
        end
     || Member <- Members
    ],
    {Selection, State} = select_head(L, Set, Choices ++ [{[], Default}], State3),
    Block = {block, L, [{match, L, Set, Field} | Selection]},
    {Block, maps:merge(EmptyBound, BodyBound), State};
expand_set(L, _, _, _, _, _, _) ->
    error({unsupported_entry_set_pattern, L}).

%% The smallest member wins. The empty arm is always the rightmost leaf,
%% so every left half is a literal set tested by one intersection.
-spec select_head(erl_anno:anno(), tuple(), [{atom() | [], [term()]}], state()) ->
    {[term()], state()}.
select_head(_, _, [{_, Body}], State) ->
    {Body, State};
select_head(L, Set, Choices, State0) ->
    {Left, Right} = lists:split(length(Choices) div 2, Choices),
    {Name, State1} = fresh(State0),
    Flag = {var, L, Name},
    Probe = {match, L, Flag, set_call(L, intersects, Set, [M || {M, _} <- Left])},
    {First, State2} = select_head(L, Set, Left, State1),
    {Later, State} = select_head(L, Set, Right, State2),
    Arms = [{clause, L, [], [[Flag]], First}, {clause, L, [], [[{atom, L, true}]], Later}],
    {[Probe, {'if', L, Arms}], State}.

%% Use the same typed set primitives as an explicit membership test and removal.
-spec set_call(erl_anno:anno(), intersects | difference, tuple(), [atom()]) -> tuple().
set_call(L, Op, Set, Members) ->
    Literal = lists:foldr(fun(M, Tail) -> {cons, L, {atom, L, M}, Tail} end, {nil, L}, Members),
    {call, L, {remote, L, {atom, L, hls_set}, {atom, L, Op}}, [Set, Literal]}.

%% A literal domain has no runtime evaluation to move or suppress.
-spec comprehension(erl_anno:anno(), term(), [term()], names(), state()) -> {term(), state()}.
comprehension(Line, Body, [{generate, _, Pattern, Domain}], Outer, State0) ->
    validate_pattern(Pattern, Line),
    validate_body(Body, Line),
    Values = domain(Domain, Line, 0),
    {Items, State} = lists:mapfoldl(
        fun(Value, Acc) ->
            case match(Pattern, Value, #{}) of
                nomatch ->
                    {[], Acc};
                {ok, Constants} ->
                    {Names, Next} = rename_locals(Body, Outer, Constants, Acc),
                    {[substitute(Body, Constants, Names)], Next}
            end
        end,
        State0,
        Values
    ),
    {
        lists:foldr(
            fun(Value, Tail) -> {cons, Line, Value, Tail} end,
            {nil, Line},
            lists:append(Items)
        ),
        State
    };
comprehension(Line, _Body, Qualifiers, _Outer, _State) ->
    error({unsupported_static_entry_comprehension, Line, {qualifiers, Qualifiers}}).

%% Check the bound before materializing cloned bodies; improper and computed domains reject.
-spec domain(term(), erl_anno:anno(), non_neg_integer()) -> [literal()].
domain({nil, _}, _Line, _Count) ->
    [];
domain({cons, _, _Head, _Tail}, Line, 256) ->
    error({static_entry_comprehension_limit, Line, 256});
domain({cons, _, Head, Tail}, Line, Count) ->
    case literal(Head) of
        {ok, Value} -> [Value | domain(Tail, Line, Count + 1)];
        error -> error({unsupported_static_entry_comprehension, Line, {domain_element, Head}})
    end;
domain(Domain, Line, _Count) ->
    error({unsupported_static_entry_comprehension, Line, {domain, Domain}}).

%% Erlang represents a signed literal with a unary operator; no arithmetic calls are evaluated.
-spec literal(term()) -> {ok, literal()} | error.
literal({Kind, _, Value}) when Kind =:= atom; Kind =:= integer; Kind =:= char -> {ok, Value};
literal({op, _, '-', {integer, _, Value}}) ->
    {ok, -Value};
literal({op, _, '+', {integer, _, Value}}) ->
    {ok, Value};
literal({tuple, _, Fields}) ->
    case literal_fields(Fields) of
        {ok, Values} -> {ok, list_to_tuple(Values)};
        error -> error
    end;
literal(_) ->
    error.

%% Preserve tuple element order and reject the entire literal on an unsupported field.
-spec literal_fields([term()]) -> {ok, [literal()]} | error.
literal_fields([]) ->
    {ok, []};
literal_fields([Field | Rest]) ->
    case {literal(Field), literal_fields(Rest)} of
        {{ok, Value}, {ok, Values}} -> {ok, [Value | Values]};
        _ -> error
    end.

%% Validate even an empty generator so unsupported patterns do not depend on domain contents.
-spec validate_pattern(term(), erl_anno:anno()) -> ok.
validate_pattern({var, _, _}, _Line) ->
    ok;
validate_pattern({tuple, _, Fields}, Line) ->
    lists:foreach(fun(Field) -> validate_pattern(Field, Line) end, Fields);
validate_pattern(Pattern, Line) ->
    case literal(Pattern) of
        {ok, _} -> ok;
        error -> error({unsupported_static_entry_comprehension, Line, {pattern, Pattern}})
    end.

%% These constructs introduce additional scopes or dynamic iteration; their ordinary lowering
%% remains unsupported rather than being mistaken for a textual substitution opportunity.
-spec validate_body(term(), erl_anno:anno()) -> ok.
validate_body(Tuple, Line) when is_tuple(Tuple) ->
    case element(1, Tuple) of
        Kind when
            Kind =:= lc;
            Kind =:= bc;
            Kind =:= mc;
            Kind =:= 'fun';
            Kind =:= named_fun;
            Kind =:= 'receive';
            Kind =:= 'try';
            Kind =:= 'maybe'
        ->
            error({unsupported_static_entry_comprehension, Line, {body_scope, Kind}});
        _ ->
            lists:foreach(fun(Value) -> validate_body(Value, Line) end, tuple_to_list(Tuple))
    end;
validate_body(List, Line) when is_list(List) ->
    lists:foreach(fun(Value) -> validate_body(Value, Line) end, List);
validate_body(_Value, _Line) ->
    ok.

%% Generator patterns bind afresh, including names shadowing the surrounding callback.
-spec match(term(), literal(), #{atom() => literal()}) -> {ok, #{atom() => literal()}} | nomatch.
match({var, _, '_'}, _Value, Bound) ->
    {ok, Bound};
match({var, _, Name}, Value, Bound) ->
    case maps:find(Name, Bound) of
        {ok, Value} -> {ok, Bound};
        {ok, _Other} -> nomatch;
        error -> {ok, Bound#{Name => Value}}
    end;
match({tuple, _, Fields}, Value, Bound) when
    is_tuple(Value), length(Fields) =:= tuple_size(Value)
->
    match_fields(Fields, tuple_to_list(Value), Bound);
match(Pattern, Value, Bound) ->
    case literal(Pattern) of
        {ok, Value} -> {ok, Bound};
        _ -> nomatch
    end.

%% Repeated variables in one pattern constrain later fields rather than rebinding them.
-spec match_fields([term()], [literal()], #{atom() => literal()}) ->
    {ok, #{atom() => literal()}} | nomatch.
match_fields([], [], Bound) ->
    {ok, Bound};
match_fields([Pattern | Patterns], [Value | Values], Bound) ->
    case match(Pattern, Value, Bound) of
        {ok, Next} -> match_fields(Patterns, Values, Next);
        nomatch -> nomatch
    end.

%% Local bindings have one spelling per iteration; free variables retain the outer identity.
-spec rename_locals(term(), names(), #{atom() => literal()}, state()) ->
    {#{atom() => atom()}, state()}.
rename_locals(Body, Outer, Constants, State0) ->
    Locals = lists:sort(
        maps:keys(maps:without(['_' | maps:keys(Outer) ++ maps:keys(Constants)], variables(Body)))
    ),
    lists:foldl(
        fun(Name, {Renamed, Acc}) ->
            {Fresh, Next} = fresh(Acc),
            {Renamed#{Name => Fresh}, Next}
        end,
        {#{}, State0},
        Locals
    ).

%% Constants replace their own bindings. Anonymous patterns never bind.
-spec substitute(term(), #{atom() => literal()}, #{atom() => atom()}) -> term().
substitute({var, _, '_'} = Wildcard, _, _) ->
    Wildcard;
substitute({var, Line, Name} = Variable, Constants, Names) ->
    case maps:find(Name, Constants) of
        {ok, Value} ->
            erl_parse:abstract(Value, Line);
        error ->
            case maps:find(Name, Names) of
                {ok, Renamed} -> {var, Line, Renamed};
                error -> Variable
            end
    end;
substitute(Tuple, Constants, Names) when is_tuple(Tuple) ->
    list_to_tuple([substitute(Value, Constants, Names) || Value <- tuple_to_list(Tuple)]);
substitute(List, Constants, Names) when is_list(List) ->
    [substitute(Value, Constants, Names) || Value <- List];
substitute(Value, _Constants, _Names) ->
    Value.

%% Fresh compiler names never collide with source or a preceding iteration.
-spec fresh(state()) -> {atom(), state()}.
fresh(State = #{next := Index, used := Used}) ->
    Name = list_to_atom("HlsEntryComprehension" ++ integer_to_list(Index)),
    Next = State#{next := Index + 1},
    case is_map_key(Name, Used) of
        true -> fresh(Next);
        false -> {Name, Next#{used := Used#{Name => true}}}
    end.

%% Collect lexical spellings without interpreting expressions or records.
-spec variables(term()) -> names().
variables({var, _, Name}) ->
    #{Name => true};
variables(Tuple) when is_tuple(Tuple) -> variables(tuple_to_list(Tuple));
variables(List) when is_list(List) ->
    lists:foldl(fun(Value, Names) -> maps:merge(Names, variables(Value)) end, #{}, List);
variables(_) ->
    #{}.
