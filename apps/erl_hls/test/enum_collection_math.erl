-module(enum_collection_math).
-moduledoc false.
-compile({parse_transform, hls_atom_types}).
-export([bit/1, fault/1]).
%% These private aliases must resolve in this module, not in its caller.
-type mode() :: idle | busy | done.
%% Output codebook puts busy at code two.
-type fault() :: none | actor | busy.
-doc "Select the bit for this mode in declaration order.".
-spec bit(mode()) -> hls_nums:uN(3).
bit(Mode) ->
    hls_type:as(hls_nums:uN(3), 1) bsl hls_enum:index(mode, Mode).

-doc "Maps a mode to an independently encoded fault domain; busy has a different code in each.".
-spec fault(mode()) -> fault().
fault(Mode) ->
    case Mode of
        busy -> busy;
        done -> actor;
        idle -> none
    end.
