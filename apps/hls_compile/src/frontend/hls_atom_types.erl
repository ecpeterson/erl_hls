-module(hls_atom_types).
-moduledoc """
Resolves finite source atom unions to hls_enum descriptors for hls_records and
XLS helper preparation. Resolution follows only concrete, zero-argument local
aliases; it does not load providers or interpret general Erlang types. Source
member order is retained as the codec order, including through nested unions.
""".
%% Source type resolution used by records and concrete helper signatures.
-export([resolve/2, descriptor/2, index_type/2]).
%% The helper transform and the actor codec share one BEAM expansion.
-export([parse_transform/2, expand_indices/2]).

-doc """
Expand local enum indices in a pure source module. Declare this transform
in the helper itself. It leaves record defaults and exports unchanged.
""".
-spec parse_transform([hls_source:form()], [hls_source:compiler_option()]) -> [hls_source:form()].
parse_transform(Forms, _Options) ->
    [expand_indices(Form, Forms) || Form <- Forms].

-doc "Embed the declaring module's enum descriptors in one BEAM function body.".
-spec expand_indices(hls_source:form(), [hls_source:form()]) -> hls_source:form().
expand_indices({function, Line, Name, Arity, Clauses}, Forms) ->
    {function, Line, Name, Arity, enum_indices(Clauses, Forms)};
expand_indices(Form, _) ->
    Form.

%% Local type names are erased by Erlang. Embed their resolved codebooks as literals.
-spec enum_indices(term(), [hls_source:form()]) -> term().
enum_indices(
    {call, L, Target = {remote, _, {atom, _, hls_enum}, {atom, _, index}}, [Type, Value]}, Forms
) ->
    Descriptor = index_type(Type, Forms),
    {call, L, Target, [
        erl_parse:abstract(Descriptor, erl_anno:location(L)), enum_indices(Value, Forms)
    ]};
enum_indices(Tuple, Forms) when is_tuple(Tuple) ->
    list_to_tuple(enum_indices(tuple_to_list(Tuple), Forms));
enum_indices(List, Forms) when is_list(List) ->
    [enum_indices(Element, Forms) || Element <- List];
enum_indices(Value, _) ->
    Value.

-doc "Resolves the literal local type name in an hls_enum:index/2 call using its defining module.".
-spec index_type(
    erl_parse:abstract_expr()
    | {hls_enum_index, erl_anno:anno(), #{descriptor := hls_type:descriptor()}},
    [hls_source:form()]
) -> hls_type:descriptor().
index_type({hls_enum_index, _, #{descriptor := Descriptor}}, _) ->
    Descriptor;
index_type({atom, Line, Name}, Forms) ->
    case descriptor({user_type, Line, Name, []}, Forms) of
        {ok, Descriptor} -> Descriptor;
        none -> error({invalid_hls_enum_type, Line, Name})
    end;
index_type(Expression, _) ->
    error({expected_hls_enum_type_name, element(2, Expression)}).

-doc "Replaces a finite atom union or local alias with a self-contained descriptor annotation; leaves other types unchanged.".
-spec resolve(erl_parse:abstract_type(), [hls_source:form()]) -> term().
resolve(Type, Forms) ->
    case descriptor(Type, Forms) of
        {ok, Descriptor} -> {hls_enum_type, element(2, Type), Descriptor};
        none -> Type
    end.

-doc "Returns the codec descriptor for a finite atom union, or none for unsupported/non-enum types.".
-spec descriptor(term(), [hls_source:form()]) -> {ok, hls_type:descriptor()} | none.
descriptor({hls_enum_type, _, Descriptor}, _Forms) ->
    {ok, Descriptor};
descriptor({atom, _, Boolean}, _Forms) when Boolean =:= true; Boolean =:= false -> none;
descriptor(Type, Forms) ->
    case members(Type, Forms, []) of
        {ok, Members} ->
            case lists:any(fun(A) -> A =:= true orelse A =:= false end, Members) of
                true -> error({unsupported_hls_boolean_union, Type});
                false -> {ok, hls_enum:enum(unique(Members))}
            end;
        none ->
            none
    end.

%% A union has set semantics, but its first source occurrence fixes each code.
-spec unique([atom()]) -> [atom()].
unique(Atoms) ->
    lists:reverse(
        lists:foldl(
            fun(A, Acc) ->
                case lists:member(A, Acc) of
                    true -> Acc;
                    false -> [A | Acc]
                end
            end,
            [],
            Atoms
        )
    ).

%% General parameterized and remote aliases remain outside this concrete slice.
-spec members(term(), [hls_source:form()], [atom()]) -> {ok, [atom()]} | none.
members({ann_type, _, [_, Type]}, Forms, Stack) ->
    members(Type, Forms, Stack);
members({atom, _, Atom}, _Forms, _Stack) ->
    {ok, [Atom]};
members({type, _, union, Types}, Forms, Stack) ->
    Parts = [members(Type, Forms, Stack) || Type <- Types],
    case lists:member(none, Parts) of
        true -> none;
        false -> {ok, lists:append([Atoms || {ok, Atoms} <- Parts])}
    end;
members(Type = {user_type, _, Name, []}, Forms, Stack) ->
    case lists:member(Name, Stack) of
        true ->
            error({recursive_hls_atom_type, lists:reverse([Name | Stack])});
        false ->
            case hls_source:expand_type_alias(Type, Forms) of
                Type -> none;
                Body -> members(Body, Forms, [Name | Stack])
            end
    end;
members(_, _Forms, _Stack) ->
    none.
