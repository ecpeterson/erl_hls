%%%% xls_case_lower
%%%%
%%%% Lowers expression-level Erlang case clauses while preserving the selected
%%%% value, failure and any bindings needed after the join.

-module(xls_case_lower).
-moduledoc "Lowers case and if expressions reached by xls_clause_lower into ordered selections. Each selected branch carries its value, bindings and first failure; xls_var_scope annotations determine which bindings must survive the join. This is source-semantic lowering, not DSLX algebraic optimization.".

-include("xls_clause_lower.hrl").

%% Expression-level selections sharing the caller's clause state.
-export([lower/4, lower_if/3]).

%% A lowered case arm keeps its head evaluation, selection predicate and isolated body state.
-type branch() :: #{
    head := xls_clause_lower:printable(),
    guard := xls_clause_lower:printable(),
    state := xls_clause_lower:clause_state()
}.

-doc "Lowers ordered case selection, joining surviving bindings and propagating only the selected arm's failure.".
-spec lower(
    erl_anno:location(),
    erl_parse:abstract_expr(),
    [erl_parse:abstract_clause(), ...],
    xls_clause_lower:clause_state()
) -> xls_clause_lower:clause_state().
lower(Line, Condition, Clauses, State) ->
    case boolean_only(Clauses) of
        true -> lower_boolean_case(Line, Condition, Clauses, State);
        false -> lower_ordered_case(Line, Condition, Clauses, State, case_clause)
    end.

%%%
%%% Ordered selection
%%%

%% Compare ordered alternatives against their concrete struct or tagged callback shape.
-spec lower_ordered_case(
    erl_anno:location(), term(), [tuple()], xls_clause_lower:clause_state(), atom()
) -> xls_clause_lower:clause_state().
lower_ordered_case(Line, Condition, Clauses0, State0, FailureKind) ->
    Clauses = [normalize_clause(Clause) || Clause <- Clauses0],
    Shape = case_shape(Clauses),
    ConditionState = xls_clause_lower:statement_from_statement(
        Condition,
        State0#clause_state{reference = none}
    ),
    ok = validate_nonfinal_fallbacks(lists:droplast(Clauses), ConditionState, FailureKind),
    Subject = xls_clause_lower:reference(ConditionState),
    Argument =
        case Shape of
            {record, {value, _Name}} ->
                xls_pattern_lower:value_argument(Subject);
            {record, Name} ->
                xls_pattern_lower:record_argument(
                    Name,
                    [Subject, ".1"],
                    Subject
                );
            _ ->
                xls_pattern_lower:value_argument(Subject)
        end,
    BranchBase = branch_base(ConditionState),
    Branches = [lower_branch(Clause, Argument, Subject, BranchBase) || Clause <- Clauses],
    Failure = xls_failure_sites:at(FailureKind, Line),
    Patterns = match_patterns(Clauses),
    join(Line, ConditionState, Branches, fun(Exports) ->
        case Patterns of
            ordered -> selection_chain(Branches, Exports, Failure);
            _ -> xls_dslx:match(Subject, literal_arms(Patterns, Branches, Exports, Failure))
        end
    end).

%% Finite atom domains already carry their field-specific integer encodings here.
%% Keep overlapping patterns and guards on the ordered clause path.
-spec match_patterns([tuple()]) -> ordered | [xls_dslx:value()].
match_patterns(Clauses) ->
    Patterns = [Pair || {_, P, [], _} <- Clauses, Pair = {_, _} <- [literal_pattern(P)]],
    Keys = [Key || {Key, _} <- Patterns, Key =/= wildcard],
    case
        length(Clauses) =:= length(Patterns) andalso
            length(Keys) >= 2 andalso length(lists:usort(Keys)) =:= length(Keys)
    of
        true -> [Label || {_, Label} <- Patterns];
        false -> ordered
    end.

%% Only numeric patterns are safe bare match labels. An unresolved DSLX identifier
%% in pattern position can bind the subject. A wildcard was checked to be final above.
-spec literal_pattern(term()) -> {integer() | wildcard, xls_dslx:value()} | ordered.
literal_pattern({xls_typed_integer, _, Type, N}) ->
    {N, xls_dslx:literal(iolist_to_binary(Type), N)};
literal_pattern({integer, _, N}) ->
    {N, integer_to_list(N)};
literal_pattern({op, _, '+', P = {integer, _, _}}) ->
    literal_pattern(P);
literal_pattern({op, _, '-', {integer, _, N}}) ->
    {-N, integer_to_list(-N)};
literal_pattern({var, _, '_'}) ->
    {wildcard, "_"};
literal_pattern(_) ->
    ordered.

%% The final source body supplies the result and export types on an unmatched input.
%% Reuse the existing final-clause failure check so the body appears only once.
-spec literal_arms([xls_dslx:value()], [branch()], [atom()], xls_clause_lower:printable()) ->
    [{xls_dslx:value(), xls_dslx:value()}].
literal_arms([_], [Last], Exports, Failure) ->
    [{"_", final_arm(Last, Exports, Failure)}];
literal_arms([Label | Labels], [#{state := State} | Rest], Exports, Failure) ->
    [{Label, selected(State, Exports)} | literal_arms(Labels, Rest, Exports, Failure)].

normalize_clause({clause, Line, [Pattern], Guards, Body}) when
    Body =/= []
->
    {Line, Pattern, Guards, Body};
normalize_clause(Clause) ->
    error({unsupported_xls_case_clause, Clause}).

validate_nonfinal_fallbacks([], _State, _Kind) ->
    ok;
validate_nonfinal_fallbacks(
    [
        {Line, Pattern, [], _Body} | Rest
    ],
    State,
    Kind
) ->
    case fallback_pattern(Pattern, State) of
        true -> error({fallback_error(Kind), Line});
        false -> validate_nonfinal_fallbacks(Rest, State, Kind)
    end;
validate_nonfinal_fallbacks([_Clause | Rest], State, Kind) ->
    validate_nonfinal_fallbacks(Rest, State, Kind).

fallback_error(case_clause) -> nonfinal_xls_case_fallback;
fallback_error(if_clause) -> nonfinal_xls_if_fallback.

%% Wildcards and unbound variable aliases are unconditional pattern fallbacks.
-spec fallback_pattern(erl_parse:abstract_expr(), xls_clause_lower:clause_state()) -> boolean().
fallback_pattern({var, _Line, '_'}, _State) ->
    true;
fallback_pattern({var, Line, Name}, State) ->
    xls_clause_lower:find_binding(Name, Line, State) =:= error;
fallback_pattern({match, _Line, Left, Right}, State) ->
    fallback_pattern(Left, State) andalso fallback_pattern(Right, State);
fallback_pattern(_Pattern, _State) ->
    false.

case_shape(Clauses) ->
    lists:foldl(
        fun({_Line, Pattern, _Guards, _Body}, Shape) ->
            merge_shape(Shape, pattern_shape(Pattern))
        end,
        any,
        Clauses
    ).

%% Head shape chooses record projection versus an untagged scalar subject.
-spec pattern_shape(term()) ->
    any | bits | scalar | array | {tuple, non_neg_integer()} | {record, term()}.
pattern_shape({bin, _, _}) ->
    bits;
pattern_shape({var, _Line, _Name}) ->
    any;
pattern_shape({match, Line, Left, Right}) ->
    merge_shape(pattern_shape(Left), pattern_shape(Right), Line);
pattern_shape({xls_typed_integer, _Line, _Type, _Integer}) ->
    scalar;
pattern_shape({integer, _Line, _Integer}) ->
    scalar;
pattern_shape({atom, _Line, _Atom}) ->
    scalar;
pattern_shape({tuple, _Line, Patterns}) ->
    {tuple, length(Patterns)};
pattern_shape({cons, _, _, _}) ->
    array;
pattern_shape({nil, _}) ->
    array;
pattern_shape({op, _, Sign, {integer, _, _}}) when Sign =:= '-'; Sign =:= '+' -> scalar;
pattern_shape({record, _Line, Name, _Fields}) ->
    {record, Name};
pattern_shape(Pattern) ->
    error({unsupported_xls_case_pattern, Pattern}).

merge_shape(any, Shape) ->
    Shape;
merge_shape(Shape, any) ->
    Shape;
merge_shape(Shape, Shape) ->
    Shape;
merge_shape(Left, Right) ->
    error({incompatible_xls_case_pattern_shapes, Left, Right}).

merge_shape(any, Shape, _Line) ->
    Shape;
merge_shape(Shape, any, _Line) ->
    Shape;
merge_shape(Shape, Shape, _Line) ->
    Shape;
merge_shape(Left, Right, Line) ->
    error({incompatible_xls_case_pattern_shapes, Line, Left, Right}).

%% Lower a normalized pattern, guard and body without leaking its temporary bindings.
-spec lower_branch(
    {erl_anno:anno(), erl_parse:abstract_expr(), [[erl_parse:abstract_expr()]], [term()]},
    xls_pattern_lower:argument(),
    xls_clause_lower:printable(),
    xls_clause_lower:clause_state()
) -> branch().
lower_branch({Line, Pattern, Guards, Body}, Argument, Subject, BranchBase) ->
    {PatternState, Conditions} = xls_pattern_lower:lower([Pattern], [Argument], BranchBase),
    Guard = xls_guard_lower:condition(
        Guards,
        record_tag_condition(Pattern, Subject) ++ Conditions,
        Line
    ),
    GuardState = xls_clause_lower:statement_from_statement(Guard, PatternState#clause_state{
        reference = none
    }),
    #{
        head => lists:reverse(GuardState#clause_state.statements),
        guard => xls_clause_lower:reference(GuardState),
        state => lower_expressions(Body, branch_base(GuardState))
    }.

%% The last arm supplies the XLS value type even when it does not match.
%% Its value/bindings are then unobservable: the selection failure takes
%% precedence over any body failure and consumers discard the whole outcome.
-spec selection_chain([branch(), ...], [atom()], xls_clause_lower:printable()) ->
    xls_dslx:expr().
selection_chain([Last = #{head := Head}], Exports, Code) ->
    xls_dslx:block(Head, final_arm(Last, Exports, Code));
selection_chain([#{head := Head, guard := Guard, state := State} | Rest], Exports, Kind) ->
    xls_dslx:block(
        Head,
        xls_dslx:choose(
            Guard,
            selected(State, Exports),
            selection_chain(Rest, Exports, Kind)
        )
    ).

%% A catch-all selects its body unconditionally. A conditional last arm
%% reports the source failure even when the unselected body would itself fail.
-spec final_arm(branch(), [atom()], xls_clause_lower:printable()) -> xls_clause_lower:printable().
final_arm(#{guard := "bool:true", state := State}, Exports, _Code) ->
    selected(State, Exports);
final_arm(#{guard := Guard, state := State}, Exports, Code) ->
    Failure = xls_dslx:choose(Guard, xls_clause_lower:failure_code(State), Code),
    selected(State, Exports, Failure).

%% Guard-only clauses share case's ordering, branch joins, and failure carrier.
-doc "Lowers guard-only selection with Erlang clause order and if_clause failure on no match.".
-spec lower_if(
    erl_anno:location(),
    [erl_parse:abstract_clause(), ...],
    xls_clause_lower:clause_state()
) -> xls_clause_lower:clause_state().
lower_if(Line, Clauses, State) ->
    Normalized = [if_clause(Clause) || Clause <- Clauses],
    lower_ordered_case(Line, "()", Normalized, State, if_clause).

if_clause({clause, Line, [], Guards, Body}) when Body =/= [] ->
    %% An unguarded wildcard avoids carrying a redundant final true test.
    Normalized =
        case Guards of
            [[{atom, _, true}]] -> [];
            _ -> Guards
        end,
    {clause, Line, [{var, Line, '_'}], Normalized, Body};
if_clause(Clause) ->
    error({unsupported_xls_if_clause, Clause}).

record_tag_condition(Pattern, Subject) ->
    case top_record_name(Pattern) of
        none ->
            [];
        {ok, Name} ->
            [
                [
                    Subject,
                    ".0 == Tag::",
                    xls_names:enum_member(Name)
                ]
            ]
    end.

%% Ordinary record values need no runtime tag predicate.
-spec top_record_name(term()) -> none | {ok, atom()}.
top_record_name({record, _Line, {value, _Name}, _Fields}) -> none;
top_record_name({record, _Line, Name, _Fields}) -> {ok, Name};
top_record_name({match, _Line, {var, _VarLine, _Name}, Pattern}) -> top_record_name(Pattern);
top_record_name({match, _Line, Pattern, {var, _VarLine, _Name}}) -> top_record_name(Pattern);
top_record_name(_Pattern) -> none.

%% Lower prepared expressions in order, replacing only the current value reference.
-spec lower_expressions([term()], xls_clause_lower:clause_state()) ->
    xls_clause_lower:clause_state().
lower_expressions(Expressions, State0) ->
    lists:foldl(
        fun(Expression, State) ->
            xls_clause_lower:statement_from_statement(
                Expression,
                State#clause_state{reference = none}
            )
        end,
        State0,
        Expressions
    ).

branch_base(State) ->
    State#clause_state{statements = [], reference = none, failures = []}.

%% Every arm returns the expression value, its own failure kind, and the
%% same ordered set of new bindings. Pre-existing names retain their original
%% value; matching them inside an arm contributes only to that arm's failure.
-spec join(
    erl_anno:anno(),
    xls_clause_lower:clause_state(),
    nonempty_list(branch() | #{state := xls_clause_lower:clause_state()}),
    fun(([atom()]) -> xls_clause_lower:printable())
) -> xls_clause_lower:clause_state().
join(Line, Base = #clause_state{bindings = Bound, unsafe_bindings = Unsafe}, Branches, Render) ->
    States = [State || #{state := State} <- Branches],
    BindingSets = [S#clause_state.bindings || S <- States],
    Common = lists:foldl(
        fun(Bindings, Acc) -> maps:intersect(Acc, Bindings) end,
        hd(BindingSets),
        tl(BindingSets)
    ),
    Exports = lists:sort(
        maps:keys(
            maps:intersect(
                Base#clause_state.live_bindings,
                maps:without(maps:keys(Bound), Common)
            )
        )
    ),
    AllNames = lists:usort(
        lists:append([
            maps:keys(S#clause_state.bindings) ++
                maps:keys(S#clause_state.unsafe_bindings)
         || S <- States
        ])
    ),
    Partial = AllNames -- maps:keys(Common),
    Merged = Base#clause_state{
        anonymous_counter = lists:max([S#clause_state.anonymous_counter || S <- States]),
        unsafe_bindings = maps:merge(maps:from_list([{Name, Line} || Name <- Partial]), Unsafe)
    },
    Outcome = xls_clause_lower:instr(Merged, Render(Exports)),
    Result = xls_clause_lower:reference(Outcome),
    Joined = lists:foldl(
        fun({Index, Name}, Acc) ->
            xls_clause_lower:bind(Name, Line, [Result, ".2.", integer_to_list(Index)], Acc)
        end,
        Outcome,
        lists:enumerate(0, Exports)
    ),
    xls_clause_lower:outcome_value(xls_clause_lower:reference(Joined, Result)).

%% Package the chosen value, its selected failure and the bindings needed after the join.
-spec selected(xls_clause_lower:clause_state(), [atom()]) -> xls_clause_lower:printable().
selected(State, Exports) ->
    selected(State, Exports, xls_clause_lower:failure_code(State)).

%% Allow no-match handling to replace the branch failure without evaluating another body.
-spec selected(xls_clause_lower:clause_state(), [atom()], xls_clause_lower:printable()) ->
    xls_clause_lower:printable().
selected(State = #clause_state{bindings = Bindings}, Exports, Failure) ->
    Exported =
        case Exports of
            [] -> [];
            _ -> [xls_dslx:tuple([maps:get(Name, Bindings) || Name <- Exports])]
        end,
    xls_dslx:block(
        lists:reverse(State#clause_state.statements),
        xls_dslx:tuple([xls_clause_lower:reference(State), Failure] ++ Exported)
    ).

%%%
%%% Exact Boolean case
%%%

boolean_only(Clauses) ->
    length(Clauses) >= 2 andalso
        lists:all(
            fun
                ({clause, _Line, [{atom, _PatternLine, Atom}], [], Body}) when
                    (Atom =:= true orelse Atom =:= false), Body =/= []
                ->
                    true;
                (_Clause) ->
                    false
            end,
            Clauses
        ).

%% Keep the exact true/false case compact while sharing ordinary branch-join semantics.
-spec lower_boolean_case(
    erl_anno:anno(),
    term(),
    [erl_parse:abstract_clause(), ...],
    xls_clause_lower:clause_state()
) -> xls_clause_lower:clause_state().
lower_boolean_case(Line, Condition, Clauses, State0) ->
    {TrueBody, FalseBody} = boolean_case_bodies(Clauses),
    ConditionState = xls_clause_lower:statement_from_statement(Condition, State0#clause_state{
        reference = none
    }),
    BranchBase = branch_base(ConditionState),
    TrueState = lower_expressions(TrueBody, BranchBase),
    FalseState = lower_expressions(FalseBody, BranchBase),
    join(Line, ConditionState, [#{state => TrueState}, #{state => FalseState}], fun(Exports) ->
        xls_dslx:choose(
            xls_clause_lower:reference(ConditionState),
            selected(TrueState, Exports),
            selected(FalseState, Exports)
        )
    end).

boolean_case_bodies(Clauses) ->
    case
        lists:foldl(
            fun
                (
                    {clause, _Line, [{atom, _PatternLine, true}], [], Body},
                    {none, False}
                ) ->
                    {Body, False};
                (
                    {clause, Line, [{atom, _PatternLine, true}], [], _Body},
                    {_True, _False}
                ) ->
                    error({duplicate_xls_boolean_case_branch, Line, true});
                (
                    {clause, _Line, [{atom, _PatternLine, false}], [], Body},
                    {True, none}
                ) ->
                    {True, Body};
                (
                    {clause, Line, [{atom, _PatternLine, false}], [], _Body},
                    {_True, _False}
                ) ->
                    error({duplicate_xls_boolean_case_branch, Line, false});
                (Clause, _Bodies) ->
                    error({unsupported_xls_case_clause, Clause})
            end,
            {none, none},
            Clauses
        )
    of
        {none, _} -> error({missing_xls_boolean_case_branch, true});
        {_, none} -> error({missing_xls_boolean_case_branch, false});
        Bodies -> Bodies
    end.
