-module(hls_set_fixture).
-moduledoc false.
-behaviour(hls_statem).
-compile({parse_transform, hls_pack}).
-export([init/1, active/3]).
-hls_data(cell).
-hls_tags([request, report]).
-hls_phases([active]).
-hls_outputs([write, audit, read]).
-hls_mailbox_capacity(1).

%% Declaration order deliberately differs from Erlang term order.
-type permission() :: write | audit | read.
%% Both operands of the fold use this one permission codebook.
-type flags() :: hls_set:set(permission()).
-record(report, {permission = write :: permission()}).
-record(request, {a = hls_type:zero() :: flags(), b = hls_type:zero() :: flags()}).
-record(cell, {both = hls_type:zero() :: flags(), left_only = hls_type:zero() :: flags(),
               empty = false :: hls_bool:bool(), single = false :: hls_bool:bool(),
               shared = false :: hls_bool:bool(), audited = false :: hls_bool:bool(),
               read_only = false :: hls_bool:bool()}).

-doc "Starts with an empty result.".
-spec init([]) -> {ok, active, #cell{}}.
init([]) -> {ok, active, #cell{}}.

-doc "Compute set algebra on cast. On entry, report and remove the first permission.".
-spec active(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
            (cast, #request{}, #cell{}) -> hls_statem:cast_result(active, #cell{}).
active(enter, _, Cell) ->
    case Cell#cell.both of
        [] -> {Cell, []};
        [Port | Rest] ->
            {Cell#cell{both = Rest}, [{cast, Port, #report{permission = Port}}]}
    end;
active(cast, #request{a=A, b=B}, _Cell) ->
    Diff = hls_set:difference(A, B),
    ReadOnly = case Diff of [read] -> true; _ -> false end,
    Result = #cell{both=hls_set:union(A, B), left_only=Diff,
                   empty=hls_set:is_empty(Diff), single=hls_set:is_singleton(A),
                   shared=hls_set:intersects(A, B), audited=audited(A), read_only=ReadOnly},
    {active, Result, consume}.

%% A helper signature carries the same locally declared set as the record field.
-spec audited(flags()) -> boolean().
audited(Permissions) -> hls_set:intersects(Permissions, [audit]).
