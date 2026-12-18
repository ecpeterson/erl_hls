-module(router_binding).
-moduledoc """
Local endpoint identities for a commissioned router. The commissioning process
owns the table. Each site records the last revision that changed its PID.
A lookup from an earlier revision may lose a member but cannot acquire one.
""".
-export([open/3, withdraw/2, replace/3, lookup/2, members/1, check/2, root/1]).
-export_type([binding/0]).

-record(binding, {root :: pid(), sites :: ets:tid(), revision :: non_neg_integer()}).
-doc "One revision of a local roster, valid only with the root that admitted it.".
-opaque binding() :: #binding{}.

-doc "Pin the exact occupied sites. Each site must name a distinct live local endpoint in the root's extent.".
-spec open(pid(), router:rectangle(), #{router:position() => pid()}) ->
    {ok, binding()} | {error, invalid_members}.
open(Root, Extent, Members) ->
    Valid = maps:fold(
        fun
            ({X, Y}, Pid, true) when is_integer(X), is_integer(Y), is_pid(Pid) ->
                node(Pid) =:= node() andalso is_process_alive(Pid) andalso
                    router:meet(Extent, router:rectangle(X, Y, X, Y));
            (_, _, _) ->
                false
        end,
        true,
        Members
    ),
    case Valid andalso length(lists:usort(maps:values(Members))) =:= map_size(Members) of
        false ->
            {error, invalid_members};
        true ->
            Table = ets:new(?MODULE, [protected, {read_concurrency, true}]),
            true = ets:insert(Table, [
                {revision, {0, []}} | [{Site, 0, Pid} || Site := Pid <- Members]
            ]),
            {ok, #binding{root = Root, sites = Table, revision = 0}}
    end.

-doc "Return the original root PID. Never resolve a registered successor.".
-spec root(binding()) -> pid().
root(#binding{root = Root}) -> Root.

-doc "Close admission after the owner observes a member exit. Keep its old obligations until they fail.".
-spec withdraw(binding(), router:position()) -> ok | {error, atom()}.
withdraw(B = #binding{sites = Table, revision = Revision}, Site) ->
    case retired_member(B, Site) of
        {ok, Closed} ->
            true = ets:insert(Table, {revision, {Revision, ordsets:add_element(Site, Closed)}}),
            ok;
        Error ->
            Error
    end.

-doc "Publish a ready replacement from the owner of the latest revision. The previous endpoint must have exited.".
-spec replace(binding(), router:position(), pid()) -> {ok, binding()} | {error, atom()}.
replace(B = #binding{sites = Table, revision = Revision}, Site, New) ->
    case retired_member(B, Site) of
        {ok, Closed} ->
            case
                node(New) =:= node() andalso is_process_alive(New) andalso
                    ets:match_object(Table, {'_', '_', New}) =:= []
            of
                true ->
                    Next = Revision + 1,
                    Remaining = ordsets:del_element(Site, Closed),
                    true = ets:insert(Table, [{revision, {Next, Remaining}}, {Site, Next, New}]),
                    {ok, B#binding{revision = Next}};
                false ->
                    {error, invalid_replacement}
            end;
        Error ->
            Error
    end.

%% Single writer. A late notification must never withdraw a live successor.
-spec retired_member(binding(), router:position()) -> {ok, [router:position()]} | {error, atom()}.
retired_member(#binding{sites = Table, revision = Revision, root = Root}, Site) ->
    case ets:info(Table, owner) of
        undefined ->
            {error, retired};
        Owner when Owner =/= self() -> {error, not_owner};
        _ ->
            case
                {
                    is_process_alive(Root),
                    ets:lookup_element(Table, revision, 2),
                    ets:lookup(Table, Site)
                }
            of
                {false, _, _} ->
                    {error, retired};
                {true, {Revision, _}, []} ->
                    {error, unoccupied};
                {true, {Revision, Closed}, [{Site, _, Old}]} ->
                    case is_process_alive(Old) of
                        true -> {error, still_live};
                        false -> {ok, Closed}
                    end;
                _ ->
                    {error, stale_binding}
            end
    end.

-doc "Distinguish declared holes from lost obligations. The same check runs at delivery and at the fence.".
-spec lookup(binding(), router:position()) -> pid() | undefined | lost.
lookup(#binding{sites = Table, revision = Version}, Site) ->
    try ets:lookup(Table, Site) of
        [] -> undefined;
        [{_, Since, Pid}] when Since =< Version -> Pid;
        [_] -> lost
    catch
        error:badarg -> lost
    end.

-doc "Inspect the latest roster in unspecified order. A dead endpoint retains its place until replacement.".
-spec members(binding()) -> [{router:position(), pid()}].
members(#binding{sites = Table, revision = Version}) ->
    try
        Items = ets:tab2list(Table),
        case ets:lookup_element(Table, revision, 2) of
            {Version, _} -> [{Site, Pid} || {Site, _, Pid} <- Items];
            _ -> error(stale_binding)
        end
    catch
        error:badarg -> error(retired)
    end.

-doc "Reject a stale selection before forwarding. Disjoint selections remain valid across a replacement.".
-spec check(binding(), [router:selection()]) -> ok | {error, term()}.
check(#binding{sites = Table, revision = Version}, Regions) ->
    try
        {Current, Closed} = ets:lookup_element(Table, revision, 2),
        Lost =
            case Current of
                Version ->
                    Closed;
                _ ->
                    Closed ++
                        ets:select(Table, [{{'$1', '$2', '_'}, [{'>', '$2', Version}], ['$1']}])
            end,
        case
            [
                Site
             || {X, Y} = Site <- Lost,
                lists:any(fun(R) -> router:meet(R, router:rectangle(X, Y, X, Y)) end, Regions)
            ]
        of
            [] -> ok;
            [Site | _] -> {error, {lost, Site}}
        end
    catch
        error:badarg -> {error, retired}
    end.
