-module(xls_remote_reversed_fixture).
-moduledoc "Publishes the same helper-built message as the selection actor under reversed wire tags.".
-behavior(hls_statem).
-compile({parse_transform, hls_pack}).
-hls_data(cell).
-hls_phases([selecting]).
-hls_outputs([out]).
-hls_mailbox_capacity(1).
-hls_tags([idle, value]).
-export([init/1, selecting/3]).
-include("xls_remote_selection.hrl").
-record(idle, {}).

-doc "Starts with an empty cell.".
-spec init([]) -> {ok, selecting, #cell{}}.
init([]) -> {ok, selecting, #cell{}}.

-doc "Forwards the current cell through the shared message helper.".
-spec selecting(enter, selecting, #cell{}) -> hls_statem:enter_result(#cell{}).
selecting(enter, _Old, Cell) ->
    Report = xls_remote_selector:message(#value{value = Cell#cell.value}),
    {Cell, [{cast, out, Report#value{}}]}.
