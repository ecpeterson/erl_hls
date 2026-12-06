-module(hls_set).
-moduledoc """
Finite atom sets in hardware records and helper signatures. On BEAM a value is
an ordset (a sorted list with no duplicates). Its wire representation has one
bit per atom in the member type's declaration order, first member at bit zero.
Reordering the declaration changes the encoding. The empty set packs to zero.
""".
-behaviour(hls_type).
-hls_type_arguments({set, [atom_domain]}).

%% Host descriptor and source-level set operations.
-export([set/1, union/2, difference/2, intersects/2, is_empty/1, is_singleton/1]).
-export_type([set/1]).
%% hls_type provider callbacks.
-export([width/2, zero/2, pack/3, unpack/3]).

-doc "An ordset of members from one declared finite atom type.".
-type set(Member) :: ordsets:ordset(Member).

-doc "Builds a set descriptor from the member type's ordered enum descriptor.".
-spec set(hls_type:descriptor()) -> hls_type:descriptor().
set(Enum) ->
    _ = members(Enum),
    {hls_type, ?MODULE, set, [Enum]}.

-doc "Returns all members present in either set of the same declared type.".
-spec union(set(T), set(T)) -> set(T).
union(A, B) -> ordsets:union(A, B).

-doc "Removes all members of the second set from the first.".
-spec difference(set(T), set(T)) -> set(T).
difference(A, B) -> ordsets:subtract(A, B).

-doc "Returns true when two sets of the same declared type share a member.".
-spec intersects(set(T), set(T)) -> boolean().
intersects(A, B) -> not ordsets:is_disjoint(A, B).

-doc "Returns true when the set has no members.".
-spec is_empty(set(_)) -> boolean().
is_empty(Set) -> Set =:= [].

-doc "Returns true when the set has exactly one member.".
-spec is_singleton(set(_)) -> boolean().
is_singleton([_]) -> true;
is_singleton(_) -> false.

-doc "Returns one bit per declared member.".
-spec width(set, [hls_type:descriptor()]) -> pos_integer().
width(set, [Enum]) -> length(members(Enum)).

-doc "Returns the empty ordset.".
-spec zero(set, [hls_type:descriptor()]) -> [].
zero(set, [_Enum]) -> [].

-doc "Packs a canonical ordset using unsigned integer wire order. Rejects unknown members and noncanonical values.".
-spec pack(term(), set, [hls_type:descriptor()]) -> bitstring().
pack(Value, set, [Enum]) ->
    Members = members(Enum),
    Positions = maps:from_list([{M, I} || {I, M} <- lists:enumerate(0, Members)]),
    case ordsets:is_set(Value) andalso lists:all(fun(M) -> is_map_key(M, Positions) end, Value) of
        true ->
            Mask = lists:foldl(fun(M, Acc) -> Acc bor (1 bsl maps:get(M, Positions)) end, 0, Value),
            hls_nums:pack(Mask, uN, [length(Members)]);
        false ->
            error({invalid_hls_set_value, Value, Members})
    end.

-doc "Decodes the set in canonical Erlang term order and returns the untouched trailing bits.".
-spec unpack(bitstring(), set, [hls_type:descriptor()]) -> {set(atom()), bitstring()}.
unpack(Packed, set, [Enum]) ->
    Members = members(Enum),
    {Mask, Rest} = hls_nums:unpack(Packed, uN, [length(Members)]),
    Value = [Member || {I, Member} <- lists:enumerate(0, Members), Mask band (1 bsl I) =/= 0],
    {ordsets:from_list(Value), Rest}.

%% Descriptors can also arrive through a retained or hand-constructed record layout.
-spec members(hls_type:arg()) -> [atom(), ...].
members({hls_type, hls_enum, enum, [Members]}) ->
    _ = hls_enum:enum(Members),
    Members;
members(Type) ->
    error({invalid_hls_set_element_type, Type}).
