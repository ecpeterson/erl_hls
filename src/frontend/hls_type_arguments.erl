-module(hls_type_arguments).
-moduledoc """
Resolves a source type constructor's arguments according to its provider's
`-hls_type_arguments({Constructor, Roles})` attribute. hls_records supplies
the recursive resolver so local aliases and nested record cycles keep their
defining source context. Reading a declaration does not run provider code.
""".

%% Source type normalization.
-export([resolve/3]).

%% How a source argument contributes to the provider descriptor.
-type role() :: type | literal | atom_domain.

-doc "Resolves positional provider arguments. Undeclared constructors keep literal atoms and refuse nested finite atom domains.".
-spec resolve(term(), [hls_source:form()], fun((term()) -> term())) -> term().
resolve(Type = {remote_type, _, [_, _, []]}, _Forms, _Resolve) ->
    Type;
resolve({remote_type, L, [M = {atom, _, Module}, N = {atom, _, Name}, Args]}, Forms, Resolve) ->
    Resolved =
        case roles(Module, Name, length(Args)) of
            none ->
                Legacy = [Resolve(A) || A <- Args],
                case contains_enum(Legacy) of
                    true -> error({unsupported_hls_enum_container, L, M, N});
                    false -> Legacy
                end;
            Roles ->
                [argument(R, A, Forms, Resolve, Module, Name) || {R, A} <- lists:zip(Roles, Args)]
        end,
    {remote_type, L, [M, N, Resolved]}.

%% Distinguish a singleton member from a literal atom by its position.
-spec argument(role(), term(), [hls_source:form()], fun((term()) -> term()), module(), atom()) ->
    term().
argument(Role, Arg, Forms, Resolve, Module, Name) ->
    Result =
        case Role of
            literal -> Resolve(Arg);
            type -> Resolve(hls_atom_types:resolve(Arg, Forms));
            atom_domain -> hls_atom_types:resolve(Arg, Forms)
        end,
    case {Role, Result} of
        {literal, {integer, _, _}} -> Result;
        {literal, {atom, _, _}} -> Result;
        {type, {remote_type, _, _}} -> Result;
        {type, {hls_record_type, _, _}} -> Result;
        {R, {hls_enum_type, _, _}} when R =:= type; R =:= atom_domain -> Result;
        _ -> error({invalid_hls_type_argument, Module, Name, Role, Arg})
    end.

%% Each constructor/arity has at most one declaration.
-spec roles(module(), atom(), arity()) -> none | [role()].
roles(Module, Name, Arity) ->
    Attributes = proplists:get_all_values(hls_type_arguments, attributes(Module)),
    Declarations = [declaration(Module, D) || Values <- Attributes, D <- Values],
    Matches = [Rs || {F, Rs} <- Declarations, F =:= Name, length(Rs) =:= Arity],
    case Matches of
        [] -> none;
        [Roles] -> Roles;
        _ -> error({duplicate_hls_type_arguments, Module, Name, Arity})
    end.

%% A malformed declaration must not silently revert to the literal convention.
-spec declaration(module(), term()) -> {atom(), [role()]}.
declaration(Module, D = {Name, Roles}) when is_atom(Name), is_list(Roles) ->
    case lists:all(fun(R) -> lists:member(R, [type, literal, atom_domain]) end, Roles) of
        true -> D;
        false -> error({invalid_hls_type_arguments, Module, D})
    end;
declaration(Module, D) ->
    error({invalid_hls_type_arguments, Module, D}).

%% Already-loaded providers serve their current declarations directly. For an
%% unloaded dependency read just the BEAM attributes without running on_load.
-spec attributes(module()) -> [{atom(), term()}].
attributes(Module) ->
    case erlang:module_loaded(Module) of
        true ->
            erlang:get_module_info(Module, attributes);
        false ->
            case code:get_object_code(Module) of
                error ->
                    [];
                {Module, Binary, _Filename} ->
                    case beam_lib:chunks(Binary, [attributes]) of
                        {ok, {Module, [{attributes, Attributes}]}} -> Attributes;
                        Error -> error({hls_type_attributes_unavailable, Module, Error})
                    end
            end
    end.

%% A legacy constructor's literal convention cannot propagate an enum codebook.
-spec contains_enum(term()) -> boolean().
contains_enum({hls_enum_type, _, _}) -> true;
contains_enum({hls_type, hls_enum, enum, _}) -> true;
contains_enum(Tuple) when is_tuple(Tuple) -> contains_enum(tuple_to_list(Tuple));
contains_enum(List) when is_list(List) -> lists:any(fun contains_enum/1, List);
contains_enum(_) -> false.
