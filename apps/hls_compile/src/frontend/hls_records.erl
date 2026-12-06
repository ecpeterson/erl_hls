-module(hls_records).
-moduledoc """
Source record analysis used by hls_pack and XLS lowering. Resolves declarations, nested records and type-directed defaults through hls_source and hls_type. Field descriptors preserve Erlang declaration order and provider padding; hardware rendering belongs to the backend.
""".
%% Source declaration resolution and dependency queries.
-export([resolve/1, resolve/2, references/1, declarations/2, used/1, wire_names/1, find/2]).
-export([resolve_type/2, value_declarations/2]).

%% Record fields, values and defaults.
-export([values/2, fields/1, width/1, field_name/1, validate_defaults/1, is_zero_default/1]).

-doc "Resolves wire layouts and normalizes zero-valued literal defaults, leaving unrelated host records alone.".
-spec resolve([hls_source:form()]) -> [hls_source:form()].
resolve(Forms) -> resolve(Forms, []).

-doc "Also resolves record values referenced by the reachable hardware function graph; rejects recursive or nested wire layouts.".
-spec resolve([hls_source:form()], [atom()]) -> [hls_source:form()].
resolve(Forms, Extra) ->
    Zeros = [
        Type
     || {attribute, _, record, {_, Fields}} <- Forms,
        Field = {typed_record_field, _, Type} <- Fields,
        typed_zero(Field)
    ],
    Roots = wire_names(Forms) ++ references(Zeros) ++ Extra,
    Names = reachable_names(Roots, Forms, #{}),
    [
        case Form of
            {attribute, L, record, {Name, Fields}} when is_map_key(Name, Names) ->
                {attribute, L, record, {Name, [resolve_field(F, Forms, [Name]) || F <- Fields]}};
            {attribute, L, record, {Name, Fields}} ->
                {attribute, L, record,
                    {Name, [
                        case typed_zero(F) of
                            true -> resolve_field(F, Forms, [Name]);
                            false -> F
                        end
                     || F <- Fields
                    ]}};
            _ ->
                Form
        end
     || Form <- Forms
    ].

-doc "Resolves the named value records and their nested field declarations in this module's own type namespace. Checks every reached field and its default.".
-spec value_declarations([hls_source:form()], [atom()]) -> [hls_source:record_declaration()].
value_declarations(Forms, Names) ->
    Resolve = fun(Name) ->
        {attribute, L, record, {Name, Fields}} = find(Forms, Name),
        R = {attribute, L, record, {Name, [resolve_field(F, Forms, [Name]) || F <- Fields]}},
        ok = validate_defaults(R),
        R
    end,
    Direct = lists:map(Resolve, Names),
    %% Resolved descriptors already contain the complete nested layout.
    Direct ++ lists:map(Resolve, references(Direct) -- Names).

%% A typed zero opts its field into HLS layout rules, even in a host-only record.
-spec typed_zero(tuple()) -> boolean().
typed_zero({typed_record_field, {record_field, _, _, Default}, _}) ->
    is_zero_default(Default);
typed_zero(_) ->
    false.

%% Follow only layouts reached from hardware roots, without inspecting other record types.
-spec reachable_names([atom()], [hls_source:form()], map()) -> map().
reachable_names([], _Forms, Seen) ->
    Seen;
reachable_names([Name | Rest], Forms, Seen) when is_map_key(Name, Seen) ->
    reachable_names(Rest, Forms, Seen);
reachable_names([Name | Rest], Forms, Seen) ->
    Fields = [F || {attribute, _, record, {N, F}} <- Forms, N =:= Name],
    reachable_names(references(Fields) ++ Rest, Forms, Seen#{Name => true}).

-doc "Collects record names mentioned by source expressions, patterns and type annotations.".
-spec references(term()) -> [atom()].
references({record, _, Name, Fields}) when is_atom(Name) -> [Name | references(Fields)];
references({record, _, Base, Name, Fields}) when is_atom(Name) ->
    [Name | references([Base, Fields])];
references({record_field, _, Base, Name, _}) when is_atom(Name) -> [Name | references(Base)];
references({type, _, record, [{atom, _, Name} | Fields]}) ->
    [Name | references(Fields)];
references({hls_record_type, _, Descriptor}) ->
    nested_names(Descriptor);
references(Tuple) when is_tuple(Tuple) -> references(tuple_to_list(Tuple));
references(List) when is_list(List) -> lists:usort(lists:append([references(X) || X <- List]));
references(_) ->
    [].

%% Pure defaults equal to the provider's zero share the existing typed-zero lowering.
-spec resolve_field(tuple(), [hls_source:form()], [atom() | {type, atom()}]) -> tuple().
resolve_field({typed_record_field, Field, Type}, Forms, Stack) ->
    Resolved = resolve_type(hls_atom_types:resolve(Type, Forms), Forms, Stack),
    {typed_record_field, resolve_default(Field, Resolved, Forms, Stack), Resolved};
resolve_field(Field, _Forms, _Stack) ->
    Field.

%% Nonzero and executable defaults remain unchanged so validation still rejects them.
-spec resolve_default(tuple(), term(), [hls_source:form()], [atom() | {type, atom()}]) -> tuple().
resolve_default({record_field, Line, Name, Default} = Field, Type, Forms, Stack) ->
    case is_zero_default(Default) of
        true ->
            Field;
        false ->
            case literal_default(Default, Type, Forms, Stack) of
                {ok, Value} ->
                    case Value =:= hls_type:zero(hls_type:descriptor(Type)) of
                        true ->
                            {record_field, Line, Name,
                                {call, Line,
                                    {remote, Line, {atom, Line, hls_type}, {atom, Line, zero}},
                                    []}};
                        false ->
                            Field
                    end;
                not_literal ->
                    Field
            end
    end;
resolve_default(Field, _Type, _Forms, _Stack) ->
    Field.

%% Evaluate only literal syntax and record construction; never execute source calls.
-spec literal_default(term(), term(), [hls_source:form()], [atom() | {type, atom()}]) ->
    {ok, term()} | not_literal.
literal_default({record, _, Name, Overrides}, _Type, Forms, Stack) ->
    case lists:member(Name, Stack) of
        true ->
            not_literal;
        false ->
            {attribute, _, record, {Name, Fields}} = find(Forms, Name),
            Explicit = [{N, V} || {record_field, _, {atom, _, N}, V} <- Overrides],
            Names = [field_name(F) || {typed_record_field, F, _} <- Fields],
            case
                length(Explicit) =:= length(Overrides) andalso
                    length(lists:usort([N || {N, _} <- Explicit])) =:= length(Explicit) andalso
                    ([N || {N, _} <- Explicit] -- Names) =:= []
            of
                false ->
                    not_literal;
                true ->
                    record_default(Fields, maps:from_list(Explicit), Forms, [Name | Stack], [Name])
            end
    end;
literal_default(Default, Type, _Forms, _Stack) ->
    case is_zero_default(Default) of
        true ->
            {ok, hls_type:zero(hls_type:descriptor(Type))};
        false ->
            try
                {ok, erl_parse:normalise(Default)}
            catch
                error:_ -> not_literal
            end
    end.

%% Defaults obey ordinary Erlang field order and explicit constructor overrides.
-spec record_default([tuple()], map(), [hls_source:form()], [atom() | {type, atom()}], [term()]) ->
    {ok, tuple()} | not_literal.
record_default([], _Explicit, _Forms, _Stack, Values) ->
    {ok, list_to_tuple(lists:reverse(Values))};
record_default(
    [{typed_record_field, {record_field, _, {atom, _, Name}, Default}, Type} | Rest],
    Explicit,
    Forms,
    Stack,
    Values
) ->
    Resolved = resolve_type(hls_atom_types:resolve(Type, Forms), Forms, Stack),
    case literal_default(maps:get(Name, Explicit, Default), Resolved, Forms, Stack) of
        {ok, Value} -> record_default(Rest, Explicit, Forms, Stack, [Value | Values]);
        not_literal -> not_literal
    end;
record_default(_Fields, _Explicit, _Forms, _Stack, _Values) ->
    not_literal.

%% A resolved descriptor is self-contained, so downstream codecs need no source lookup.
-doc "Resolves concrete local aliases, enums and nested record descriptors in their defining source namespace. Parameterized aliases remain unsupported.".
-spec resolve_type(term(), [hls_source:form()]) -> term().
resolve_type(Type, Forms) -> resolve_type(Type, Forms, []).

%% Alias expansion is bounded by its declaration stack, including record cycles.
-spec resolve_type(term(), [hls_source:form()], [atom() | {type, atom()}]) -> term().
resolve_type(Type = {type, _, union, _}, Forms, _Stack) ->
    hls_atom_types:resolve(Type, Forms);
resolve_type(Type = {user_type, _, Name, []}, Forms, Stack) ->
    Key = {type, Name},
    case lists:member(Key, Stack) of
        true ->
            error({recursive_hls_type, Name});
        false ->
            case [Body || {attribute, _, type, {N, Body, []}} <- Forms, N =:= Name] of
                [Body] -> resolve_type(Body, Forms, [Key | Stack]);
                _ -> hls_atom_types:resolve(Type, Forms)
            end
    end;
resolve_type({hls_enum_type, _, _} = Type, _Forms, _Stack) ->
    Type;
resolve_type({type, L, record, [{atom, _, Name}]}, Forms, Stack) ->
    case lists:member(Name, Stack) of
        true -> error({recursive_hls_record, lists:reverse([Name | Stack])});
        false -> ok
    end,
    case tagged_record(Name, Forms) of
        true -> error({nested_hls_wire_record, Name});
        false -> ok
    end,
    {attribute, _, record, {Name, Fields}} = find(Forms, Name),
    Descriptor =
        {hls_type, hls_record, Name, [
            {
                field_name(Field),
                hls_type:descriptor(
                    resolve_type(hls_atom_types:resolve(Type, Forms), Forms, [Name | Stack])
                )
            }
         || {typed_record_field, Field, Type} <- Fields
        ]},
    case length(Fields) =:= length(element(4, Descriptor)) of
        true -> ok;
        false -> error({untyped_nested_hls_record, Name})
    end,
    {hls_record_type, L, Descriptor};
resolve_type({type, _, record, _} = Type, _Forms, _Stack) ->
    error({unsupported_hls_record_type, Type});
resolve_type({hls_record_type, _, _} = Type, _Forms, _Stack) ->
    Type;
resolve_type({type, L, boolean, []}, _Forms, _Stack) ->
    {remote_type, L, [{atom, L, hls_bool}, {atom, L, bool}, []]};
resolve_type(Set = {remote_type, L, [M = {atom, _, hls_set}, F = {atom, _, set}, [_]]}, Forms, _) ->
    {ok, {hls_type, hls_set, set, [Enum]}} = hls_atom_types:set_descriptor(Set, Forms),
    {remote_type, L, [M, F, [{hls_enum_type, L, Enum}]]};
resolve_type({remote_type, Line, [Module, Name, Args]}, Forms, Stack) ->
    Resolved = [resolve_type(A, Forms, Stack) || A <- Args],
    Collection = enum_collection(Module, Name),
    case contains_enum(Resolved) andalso not Collection of
        true -> error({unsupported_hls_enum_container, Line, Module, Name});
        false -> {remote_type, Line, [Module, Name, Resolved]}
    end;
resolve_type(Tuple, Forms, Stack) when is_tuple(Tuple) ->
    list_to_tuple([resolve_type(X, Forms, Stack) || X <- tuple_to_list(Tuple)]);
resolve_type(List, Forms, Stack) when is_list(List) ->
    [resolve_type(X, Forms, Stack) || X <- List];
resolve_type(Value, _Forms, _Stack) ->
    Value.

%% Pure helper modules have no actor wire namespace; their record types resolve
%% against local declarations before the actor assigns a boundary representation.
-spec tagged_record(atom(), [hls_source:form()]) -> boolean().
tagged_record(Name, Forms) ->
    case hls_source:find_optional_attribute(Forms, hls_tags) of
        none -> false;
        {ok, _} -> lists:member(Name, wire_names(Forms))
    end.

%% These providers preserve element identities through checked access and update.
-spec enum_collection(term(), term()) -> boolean().
enum_collection({atom, _, hls_ring}, {atom, _, ring}) -> true;
enum_collection({atom, _, hls_vec}, {atom, _, vector}) -> true;
enum_collection({atom, _, hls_lists}, {atom, _, list}) -> true;
enum_collection(_, _) -> false.

%% Only fixed collections have checked element-domain propagation in XLS.
%% Other providers must not silently consume an enum's numerical encoding.
-spec contains_enum(term()) -> boolean().
contains_enum({hls_enum_type, _, _}) -> true;
contains_enum({hls_type, hls_enum, enum, _}) -> true;
contains_enum(Tuple) when is_tuple(Tuple) -> contains_enum(tuple_to_list(Tuple));
contains_enum(List) when is_list(List) -> lists:any(fun contains_enum/1, List);
contains_enum(_) -> false.

-doc "Returns dependency-ordered declarations for wire records and reachable internal values.".
-spec declarations([hls_source:form()], [atom()]) -> [hls_source:record_declaration()].
declarations(Forms, Roots) ->
    Extra =
        case hls_source:find_optional_attribute(Forms, hls_value_records) of
            {ok, Names} -> Names;
            none -> []
        end,
    {_, Reversed} = lists:foldl(
        fun(Name, Acc) -> visit(Name, Forms, Acc) end,
        {#{}, []},
        Roots ++ Extra
    ),
    lists:reverse(Reversed).

%% Layout cycles were rejected during resolution; each declaration is emitted once.
-spec visit(atom(), [hls_source:form()], {map(), [tuple()]}) -> {map(), [tuple()]}.
visit(Name, _Forms, {Seen, _} = Acc) when is_map_key(Name, Seen) -> Acc;
visit(Name, Forms, {Seen, Records}) ->
    Record = find(Forms, Name),
    Dependencies = nested_names(Record),
    {Next, Ordered} = lists:foldl(
        fun(N, Acc) -> visit(N, Forms, Acc) end,
        {Seen#{Name => true}, Records},
        Dependencies
    ),
    {Next, [Record | Ordered]}.

%% Descriptor traversal includes records nested inside fixed-size collections.
-spec nested_names(term()) -> [atom()].
nested_names({hls_type, hls_record, Name, Fields}) -> [Name | nested_names(Fields)];
nested_names(Tuple) when is_tuple(Tuple) -> nested_names(tuple_to_list(Tuple));
nested_names(List) when is_list(List) -> lists:usort(lists:append([nested_names(X) || X <- List]));
nested_names(_) -> [].

-doc "Marks internal record expressions and patterns as untagged values after literal typing.".
-spec values(term(), [atom()]) -> term().
values({record, L, Name, Fields}, Wire) when is_atom(Name) ->
    {record, L, representation(Name, Wire), values(Fields, Wire)};
values({record, L, Base, Name, Fields}, Wire) when is_atom(Name) ->
    {record, L, values(Base, Wire), representation(Name, Wire), values(Fields, Wire)};
values({record_field, L, Base, Name, Field}, Wire) when is_atom(Name) ->
    {record_field, L, values(Base, Wire), representation(Name, Wire), Field};
values(Tuple, Wire) when is_tuple(Tuple) ->
    list_to_tuple([values(X, Wire) || X <- tuple_to_list(Tuple)]);
values(List, Wire) when is_list(List) -> [values(X, Wire) || X <- List];
values(Value, _Wire) ->
    Value.

%% Top-level callback records retain their established tagged representation.
-spec representation(atom(), [atom()]) -> atom() | {value, atom()}.
representation(Name, Wire) ->
    case lists:member(Name, Wire) of
        true -> Name;
        false -> {value, Name}
    end.

-doc "Collects explicitly marked internal record values in prepared callback/helper syntax.".
-spec used(term()) -> [atom()].
used({value, Name}) when is_atom(Name) -> [Name];
used(Tuple) when is_tuple(Tuple) -> used(tuple_to_list(Tuple));
used(List) when is_list(List) -> lists:usort(lists:append([used(X) || X <- List]));
used(_) -> [].

-doc "Returns state/public records and reduction accumulator tags found in the supplied function clauses. Declaration defaults do not declare reductions; hardware callers must select their function closure first.".
-spec wire_names([hls_source:form()]) -> [atom()].
wire_names(Forms) ->
    Clauses = [Cs || {function, _, _, _, Cs} <- Forms],
    lists:usort(
        [hls_actor_source:state(Forms) | hls_actor_source:tags(Forms)] ++ accumulator_names(Clauses)
    ).

%% The literal function-body seed identifies the accumulator before reduction analysis runs.
-spec accumulator_names(term()) -> [atom()].
accumulator_names(
    {tuple, _, [
        {atom, _, open_reduction},
        _,
        _,
        _,
        {tuple, _, [{atom, _, commutative_monoid}, {record, _, Name, _}]}
    ]}
) ->
    [Name];
accumulator_names(Tuple) when is_tuple(Tuple) -> accumulator_names(tuple_to_list(Tuple));
accumulator_names(List) when is_list(List) ->
    lists:usort(lists:append([accumulator_names(X) || X <- List]));
accumulator_names(_) ->
    [].

-doc "Returns the first named record declaration; raises when it is absent.".
-spec find([hls_source:form()], atom()) -> hls_source:record_declaration().
find(Forms, Name) ->
    {value, Record} = lists:search(
        fun
            ({attribute, _, record, {RecordName, _}}) -> RecordName == Name;
            (_) -> false
        end,
        Forms
    ),
    Record.

-doc "Returns typed fields in declaration order with resolved provider descriptors. Untyped fields are omitted; validate_defaults/1 rejects them at actor compilation boundaries.".
-spec fields(hls_source:record_declaration()) -> hls_record:fields().
fields({attribute, _, record, {_, Fields}}) ->
    [
        {field_name(Field), hls_type:descriptor(Type)}
     || {typed_record_field, Field, Type} <- Fields
    ].

-doc "Sums serialized field widths, including provider padding and zero-width fields.".
-spec width(hls_source:record_declaration()) -> non_neg_integer().
width(Record = {attribute, _, record, {Name, _}}) ->
    hls_record:width(Name, fields(Record)).

-doc "Returns a declared field's name, whether or not it has a default.".
-spec field_name(hls_source:record_field()) -> atom().
field_name({record_field, _, {atom, _, Name}}) -> Name;
field_name({record_field, _, {atom, _, Name}, _}) -> Name.

-doc "Checks resolved declarations for a type and canonical hls_type:zero() default on every translated field. Run resolve first to normalize equivalent literal defaults. Reports invalid defaults with their record, field and source line.".
-spec validate_defaults(hls_source:record_declaration()) -> ok.
validate_defaults({attribute, _, record, {RecordName, Fields}}) ->
    lists:foreach(
        fun
            ({typed_record_field, {record_field, Line, {atom, _, FieldName}, Default}, _}) ->
                case is_zero_default(Default) of
                    true -> ok;
                    false -> error({invalid_hls_record_default, RecordName, FieldName, Line})
                end;
            ({typed_record_field, {record_field, Line, {atom, _, FieldName}}, _}) ->
                error({missing_hls_record_default, RecordName, FieldName, Line});
            (Field) ->
                error({untyped_xls_record_field, RecordName, Field})
        end,
        Fields
    ),
    ok.

-doc "Recognizes the source hls_type:zero() marker before parse-transform expansion.".
-spec is_zero_default(erl_parse:abstract_expr()) -> boolean().
is_zero_default({call, _, {remote, _, {atom, _, hls_type}, {atom, _, zero}}, []}) -> true;
is_zero_default(_) -> false.
