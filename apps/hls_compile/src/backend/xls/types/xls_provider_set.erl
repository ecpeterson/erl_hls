-module(xls_provider_set).
-moduledoc "Lowers hls_set operations to fixed-width membership masks. hls_set owns the codebook and host codec.".
-behaviour(xls_type).

%% Compiler provider callbacks.
-export([print_type/2, dslx_imports/1, transpile/3]).

-doc "Renders a mask with one bit per declared member.".
-spec print_type(set, [hls_type:arg()]) -> iodata().
print_type(set, Args) ->
    ["uN[", integer_to_list(hls_set:width(set, Args)), "]"].

-doc "Imports the set operations only when the selected hardware calls one.".
-spec dslx_imports([atom()]) -> [atom()].
dslx_imports([set]) -> [];
dslx_imports(_) -> [hls_set].

-doc "Emits a set operation on operands in the same finite domain.".
-spec transpile(atom(), [xls_clause_lower:ir()], xls_clause_lower:clause_state()) ->
    xls_type:result().
transpile(Name, Args, _State) when
    Name =:= union;
    Name =:= difference;
    Name =:= intersects;
    Name =:= is_empty;
    Name =:= is_singleton
->
    ["hls_set::", atom_to_list(Name), "(", lists:join(", ", Args), ")"].
