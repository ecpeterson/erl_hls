-module(xls_remote_selector).
-moduledoc "Ordinary source helper used to check XLS optimization across generated module boundaries.".
%% Public value helper; both arguments remain eager Erlang computations.
-export([choose/3, update/2, message/1]).
-include("xls_remote_selection.hrl").

-doc "Selects the left or right value according to the Boolean input.".
-spec choose(boolean(), hls_nums:u32(), hls_nums:u32()) -> hls_nums:u32().
choose(KeepLeft, Left, Right) ->
    case KeepLeft of
        true -> Left;
        false -> Right
    end.

%% A nested helper-local record never appears on a wire.
-record(operand, {n = 0 :: hls_nums:u32()}).
%% The left and right operands share the same unsigned layout.
-record(operands, {left = #operand{} :: #operand{}, right = #operand{} :: #operand{}}).

-doc "Select a state update using the incoming record as the alternate operand.".
-spec update(#cell{}, #value{}) -> #cell{}.
update(Cell = #cell{value = Left}, #value{value = Right}) ->
    Pair = #operands{left = #operand{n = Left}, right = #operand{n = Right}},
    Cell#cell{value = pick(Pair)}.

%% Destructure the private nested records before applying the scalar selection.
-spec pick(#operands{}) -> hls_nums:u32().
pick(#operands{left = #operand{n = Left}, right = #operand{n = Right}}) ->
    choose(Left =:= 0, Left, Right).

-doc "Returns the value as a fresh tagged message under the calling actor's wire contract.".
-spec message(#value{}) -> #value{}.
message(#value{value = V}) -> #value{value = V}.
