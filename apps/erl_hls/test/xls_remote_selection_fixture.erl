-module(xls_remote_selection_fixture).
-moduledoc "Small actor that causes the compiler to emit a public source-helper module.".
-behavior(hls_statem).
-compile({parse_transform, hls_pack}).
-hls_data(cell).
-hls_phases([selecting]).
-hls_outputs([out]).
-hls_mailbox_capacity(1).
%% Deliberately nonalphabetical: helper discovery must preserve this wire order.
-hls_tags([value, idle]).
%% BEAM oracle and ordinary actor callbacks.
-export([init/1, selecting/3]).

-include("xls_remote_selection.hrl").
%% A second wire message follows value in the protocol, including when unused by helpers.
-record(idle, {}).

-doc "Starts one pending selection with an empty value.".
-spec init([]) -> {ok, selecting, #cell{}}.
init([]) -> {ok, selecting, #cell{}}.

-doc "Publishes a value chosen by an ordinary helper from another source module.".
-spec selecting(enter, selecting, #cell{}) -> hls_statem:enter_result(#cell{}).
selecting(enter, _Old, Cell) ->
    Updated = xls_remote_selector:update(Cell, #value{value = 7}),
    Report = xls_remote_selector:message(#value{value = Updated#cell.value}),
    {Updated, [{cast, out, Report#value{}}]}.
