-module(router).
-moduledoc """
An owner-supervised root routes rectangle broadcasts and barriers. Native targets
use a quadtree. A managed bank accepts declared casts as one rectangle packet.
Point fallback requires an explicit endpoint list.
""".
-behavior(gen_server).

%% Logical selections.
-export([rectangle/4, leaf/1, meet/2]).
%% Multicast and barriers.
-export([binding/1, lookup/2, members/1]).
-export([bind/2, withdraw/2, rebind/3, fence/2, reduce/2, reduce/3]).
-export([broadcast/3, broadcast/4, submit/3, barrier/3, barrier_request/3]).
%% Router lifecycle.
-export([start_link/4, start_link/5, stop/1]).
%% gen_server callbacks.
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).
-export_type([binding/0, receipt/0, reduction/0]).
-export_type([position/0, rectangle/0, selection/0, route/0, fabric_route/0]).

%%%
%%% Types
%%%

%% Inclusive corners in the caller's coordinate system.
-record(rectangle, {x0, y0, x1, y1}).
-doc "Inclusive rectangle of logical sites.".
-type rectangle() :: #rectangle{
    x0 :: integer(),
    y0 :: integer(),
    x1 :: integer(),
    y1 :: integer()
}.

-doc "All sites or those inside an inclusive rectangle.".
-type selection() :: all | rectangle().

%% An interior node forwards to children. A leaf resolves the endpoint at send time.
-type children() :: #{rectangle() => {pid, pid()} | endpoint}.
-doc "Coordinates used by target registries and enrolled endpoints.".
-type position() :: {integer(), integer()}.
%% Inclusive logical bounds for the managed ingress after clipping logical coordinates.
-type bounds() :: {MinX :: integer(), MinY :: integer(), MaxX :: integer(), MaxY :: integer()}.
-doc "A bank's cast tags, inclusive extent and request builder. Omit sites only for a bank that never uses point fallback.".
-type fabric_route() :: #{
    request := fun((bounds(), tuple(), admitted | consumed) -> router_barrier:call()),
    checks => #{atom() => fun((bounds(), tuple(), term()) -> router_barrier:call())},
    casts := [atom()],
    sites => [{Position :: position(), Endpoint :: pid()}],
    extent := bounds()
}.
-doc "A native role pins its whole footprint for the lifetime of the root. A managed role binds a bank.".
-type route() :: {native, #{position() => pid()}} | fabric_route().
%% Checked calls collect actual replies. Inert markers certify consumption only.
-type barrier() :: #{
    request := term(), reply := term(), marker => tuple(), checked => true, timeout => infinity
}.
-doc "A native roster at a specific revision, tied to one concrete root.".
-type binding() :: router_binding:binding().
-record(receipt, {binding :: binding(), region :: selection()}).
-doc "Evidence that the root forwarded this submission. It cannot certify application success.".
-opaque receipt() :: #receipt{}.
-doc """
Project each site reply into a commutative monoid. Combine must be associative
and commutative with the supplied identity. Both functions must be pure, bounded
and nonblocking. Return {error, Reason} from the projection to fail the query.
""".
-type reduction() :: #{
    request := term(),
    timeout => infinity,
    identity := term(),
    project := fun((position(), term()) -> {ok, term()} | {error, term()}),
    combine := fun((term(), term()) -> term())
}.
%% Native branches can carry an exact capability instead of a discovery module.
-type target() :: module() | {bound, binding()}.
%% Each node owns its downstream send order and its outstanding subtree calls.
-record(state, {
    extent :: rectangle(),
    children :: children(),
    fabric :: #{atom() => fabric_route()},
    native :: #{atom() => binding()},
    pending = #{} :: router_barrier:pending()
}).
%% A router and the receipts it still owes its callers.
-type state() :: #state{}.

-doc "Build a rectangle from its endpoints.".
-spec rectangle(integer(), integer(), integer(), integer()) -> rectangle().
rectangle(X0, Y0, X1, Y1) ->
    #rectangle{x0 = X0, y0 = Y0, x1 = X1, y1 = Y1}.

-doc "Test whether a rectangle is a singleton.".
-spec leaf(rectangle()) -> boolean().
leaf(#rectangle{x0 = X0, x1 = X0, y0 = Y0, y1 = Y0}) -> true;
leaf(#rectangle{}) -> false.

-doc "Test whether two rectangles intersect.".
-spec meet(selection(), selection()) -> boolean().
meet(all, _) ->
    true;
meet(_, all) ->
    true;
meet(
    #rectangle{x0 = X0_0, x1 = X1_0, y0 = Y0_0, y1 = Y1_0},
    #rectangle{x0 = X0_1, x1 = X1_1, y0 = Y0_1, y1 = Y1_1}
) ->
    not (X1_1 < X0_0 orelse X1_0 < X0_1 orelse Y1_1 < Y0_0 orelse Y1_0 < Y0_1).

%%%
%%% Public functions
%%%

-doc "Fetch the immutable binding for a commissioned native role of the current root.".
-spec binding(atom()) -> {ok, binding()} | {error, unbound}.
binding(Role) ->
    gen_server:call(?MODULE, {binding, Role}).

-doc """
Resolve a named native site or read a binding directly. An omitted coordinate
or unbound role gives undefined. A retired or superseded member raises lost.
The original PID can be dead. Monitor it when the operation needs a reply.
""".
-spec lookup(atom() | binding(), position()) -> pid() | undefined.
lookup(Role, Site) when is_atom(Role) ->
    case binding(Role) of
        {ok, Bank} -> lookup(Bank, Site);
        {error, unbound} -> undefined
    end;
lookup(Bank, Site) ->
    case router_binding:lookup(Bank, Site) of
        lost -> error({lost, Site});
        Pid -> Pid
    end.

-doc "List the occupied sites of a current binding for diagnostics. A superseded or retired binding raises an error.".
-spec members(binding()) -> [{position(), pid()}].
members(Bank) ->
    router_binding:members(Bank).

-doc """
Bind this process's commissioned local footprint to one root PID. Omitted coordinates are
holes. Every listed site must have a distinct live endpoint. The caller owns the binding
and its revisions. Keep it alive until the last receipt has been fenced.
""".
-spec bind(pid(), #{position() => pid()}) -> {ok, binding()} | {error, term()}.
bind(Root, Members) when node(Root) =:= node() ->
    case call_root(Root, extent) of
        {ok, Extent} -> router_binding:open(Root, Extent, Members);
        Error -> Error
    end.

-doc """
Close a dead member to new submissions while its successor is prepared.
The owner calls this on DOWN using its current binding. Already forwarded
work can have partial effects. Other selections keep their original order.
""".
-spec withdraw(binding(), position()) -> ok | {error, term()}.
withdraw(Binding, Site) ->
    router_binding:withdraw(Binding, Site).

-doc """
Publish one ready endpoint for future work after its predecessor has died. Only the
binder may update its latest revision. Do any asynchronous preparation before calling.
Earlier bindings remain usable on disjoint selections. No queued message is redirected.
""".
-spec rebind(binding(), position(), pid()) -> {ok, binding()} | {error, term()}.
rebind(Binding, Site, Pid) when is_pid(Pid) ->
    router_binding:replace(Binding, Site, Pid).

-doc """
Check an application reply over the exact union of the named submissions. Receipts
from one binding can be handed to another caller. Overlap counts once. A successful
check relies on a status that covers the whole prefix, including any postponed
commands. The same senders order reduce/3. Concurrent work may intervene.
An error cannot undo work already admitted. An empty list has no obligations.
""".
-spec fence([receipt()], #{request := term(), reply := term(), timeout => infinity}) ->
    ok | {error, {uncertain, term()}}.
fence(Receipts, #{request := Request, reply := Expected} = Options) ->
    Check = #{
        request => Request,
        identity => ok,
        project => fun(_, Reply) ->
            case Reply of
                {error, Reason} -> {error, Reason};
                Expected -> {ok, ok};
                _ -> {error, {unexpected_reply, Reply}}
            end
        end,
        combine => fun(ok, ok) -> ok end
    },
    case reduce(Receipts, maps:merge(maps:with([timeout], Options), Check)) of
        {ok, ok} -> ok;
        {error, Why} -> {error, {uncertain, Why}}
    end.

-doc """
Reduce over the union of submitted regions, querying each member once through
the original root. Reject mixed bindings before issuing any request. An empty
receipt list returns the identity. The plan and ordering are those of reduce/3.
""".
-spec reduce([receipt()], reduction()) -> {ok, term()} | {error, term()}.
reduce([], #{identity := Identity}) ->
    {ok, Identity};
reduce([#receipt{binding = Binding} | _] = Receipts, Plan) ->
    Regions = [Region || #receipt{binding = B, region = Region} <- Receipts, B =:= Binding],
    case length(Regions) =:= length(Receipts) of
        true -> query(Regions, Binding, Plan);
        false -> {error, mixed_bindings}
    end.

-doc """
Query each bound member in the union once. Return the identity for an empty selection.
Contributions may arrive in any order. An idle member must reply explicitly.
A failed or missing member prevents success. Samples can span different instants.
Set timeout => infinity to wait without a timer. Site monitors remain active.
""".
-spec reduce(selection() | [selection()], binding(), reduction()) -> {ok, term()} | {error, term()}.
reduce(Regions, Binding, Reduction) when is_list(Regions) ->
    query(Regions, Binding, Reduction);
reduce(Region, Binding, Reduction) ->
    query([Region], Binding, Reduction).

%% The same root and child senders order the query behind the covered broadcasts.
-spec query([selection()], binding(), reduction()) -> {ok, term()} | {error, term()}.
query(
    Regions, Binding, Plan = #{request := _, identity := _, project := Project, combine := Merge}
) when
    is_function(Project, 2), is_function(Merge, 2)
->
    case router_binding:check(Binding, Regions) of
        ok -> call_root(router_binding:root(Binding), {reduce, Regions, Binding, Plan});
        Error -> Error
    end.

%% A timeout or root exit can follow partial delivery. Never retry by name.
-spec call_root(pid(), term()) -> ok | {ok, term()} | {error, term()}.
call_root(Root, Request) ->
    try
        %% The router owns the timer for a query. Keep the ordinary call
        %% bound on requests answered synchronously by the root.
        case Request of
            {reduce, _, _, #{timeout := infinity}} -> gen_server:call(Root, Request, infinity);
            _ -> gen_server:call(Root, Request)
        end
    catch
        exit:Reason -> {error, {root, Reason}}
    end.

-doc "Broadcast Message to all instances of Target which lie within Rectangle.".
-spec broadcast(selection(), atom(), any()) -> ok.
broadcast(Rectangle, Target, Message) ->
    broadcast(router, Rectangle, Target, Message).

-doc "Broadcast through the specified router PID or registered name.".
-spec broadcast(pid() | atom(), selection(), atom(), any()) -> ok.
broadcast(PID, Rectangle, Target, Message) when is_atom(Target) ->
    enqueue(PID, Rectangle, Target, Message).

%% Only the admitted tree walk can forward a bound cast to a child router.
-spec enqueue(pid() | atom(), selection(), target(), term()) -> ok.
enqueue(PID, Rectangle, Target, Message) ->
    gen_server:cast(PID, {broadcast, Rectangle, Target, Message}).

-doc """
Submit a typed cast. A managed module reports transport admission. An ordinary
native module reports root forwarding. A bound native submission returns a
transferable receipt after forwarding. A stale selection rejected before issue
cannot have run. Failure after forwarding may leave a partially delivered cast.
""".
-spec submit
    (selection(), binding(), tuple()) ->
        {ok, receipt()} | {error, {rejected | uncertain, term()}};
    (selection(), module(), tuple()) -> ok | {error, term()}.
submit(Region, Binding, Message) when not is_atom(Binding) ->
    case router_binding:check(Binding, [Region]) of
        ok ->
            Root = router_binding:root(Binding),
            case call_root(Root, {broadcast, Region, {bound, Binding}, Message}) of
                ok -> {ok, #receipt{binding = Binding, region = Region}};
                {error, Why} -> {error, {uncertain, Why}}
            end;
        {error, Why} ->
            {error, {rejected, Why}}
    end;
submit(Rectangle, Target, Message) ->
    gen_server:call(router, {broadcast, Rectangle, Target, Message}).

-doc """
Wait for every enrolled site in the selection to answer the given request with the
expected reply. An empty selection succeeds. A managed bank may use a supplied
inert marker whose consumption fences earlier work at each site. A PID receives
the point request directly from the caller, preserving its sender order. Supply a
marker only for a side-effect-free fence whose reply is independent of site data.
For a typed status query, checked => true lets a capable bank aggregate the
selected replies locally. Point fallback requires sites on managed routes.
Rejection, endpoint failure or timeout fails the barrier. Set timeout => infinity
to keep monitoring endpoints without imposing a deadline.
""".
-spec barrier(pid() | selection(), module(), barrier()) -> ok | {error, term()}.
barrier(Pid, _, #{request := Request, reply := Expected} = Barrier) when is_pid(Pid) ->
    router_barrier:point(Pid, Request, Expected, Barrier);
barrier(Rect, Target, Barrier) ->
    gen_server:call(router, {barrier, Rect, Target, Barrier}, infinity).

-doc """
Issue a routed barrier without waiting for it. Collect its result with
gen_server:receive_response/2 after issuing any required releases.
""".
-spec barrier_request(selection(), module(), barrier()) -> gen_server:request_id().
barrier_request(Rect, Target, Barrier) ->
    gen_server:send_request(router, {barrier, Rect, Target, Barrier}).

%%%
%%% Server management
%%%

-doc "Start a root node router.".
-spec start_link(integer(), integer(), integer(), integer()) -> gen_server:start_ret().
start_link(X0, Y0, X1, Y1) ->
    start_link(X0, Y0, X1, Y1, #{}).

-doc "Start the registered root with commissioned native roles and managed banks.".
-spec start_link(integer(), integer(), integer(), integer(), #{atom() => route()}) ->
    gen_server:start_ret().
start_link(X0, Y0, X1, Y1, Routes) ->
    Rectangle = #rectangle{x0 = X0, y0 = Y0, x1 = X1, y1 = Y1},
    gen_server:start_link({local, ?MODULE}, ?MODULE, [Rectangle, Routes], []).

-doc "Start an interior node router.".
-spec start_subrouter(rectangle()) -> {ok, pid()}.
start_subrouter(Rectangle) ->
    gen_server:start_link(?MODULE, [Rectangle, #{}], []).

-doc "Stop a router.".
-spec stop(pid()) -> ok.
stop(PID) ->
    gen_server:stop(PID).

%%%
%%% gen_server callbacks
%%%

-doc "Build linked child routers for the quadrants inside this node.".
%%% Subdivide this rectangle, spawn subrouters for its quadrants, package into
%%% a routing table.
-spec init([rectangle() | map()]) -> {ok, state()}.
init([Base = #rectangle{x0 = X0, y0 = Y0, x1 = X1, y1 = Y1}, Routes]) ->
    Native = maps:filtermap(
        fun
            (_, {native, Members}) ->
                {ok, Bank} = router_binding:open(self(), Base, Members),
                {true, Bank};
            (_, _) ->
                false
        end,
        Routes
    ),
    Fabric = maps:without(maps:keys(Native), Routes),
    Width = (X1 - X0) div 2,
    Height = (Y1 - Y0) div 2,
    Subrectangles =
        if
            X1 == X0 andalso Y1 == Y0 ->
                [Base];
            X1 == X0 ->
                [
                    Base#rectangle{y1 = Y0 + Height},
                    Base#rectangle{y0 = 1 + Y0 + Height}
                ];
            Y1 == Y0 ->
                [
                    Base#rectangle{x1 = X0 + Width},
                    Base#rectangle{x0 = 1 + X0 + Width}
                ];
            true ->
                [
                    Base#rectangle{x1 = X0 + Width, y1 = Y0 + Height},
                    Base#rectangle{x1 = X0 + Width, y0 = 1 + Y0 + Height},
                    Base#rectangle{x0 = 1 + X0 + Width, y1 = Y0 + Height},
                    Base#rectangle{x0 = 1 + X0 + Width, y0 = 1 + Y0 + Height}
                ]
        end,
    Subrouters =
        #{
            Subrectangle =>
                case leaf(Subrectangle) of
                    true ->
                        endpoint;
                    false ->
                        {ok, PID} = start_subrouter(Subrectangle),
                        {pid, PID}
                end
         || Subrectangle <- Subrectangles
        },

    {ok, #state{extent = Base, children = Subrouters, fabric = Fabric, native = Native}}.

-doc "The node owns no external resources that require cleanup.".
-spec terminate(term(), state()) -> ok.
terminate(_Reason, _State) ->
    ok.

-doc "Retain this node's routes and outstanding barriers across code loading.".
-spec code_change(term(), state(), term()) -> {ok, state()}.
code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

-doc "Handle checked rectangle submissions and barriers without blocking further sends.".
-spec handle_call(
    extent
    | {binding, atom()}
    | {reduce, [selection()], binding(), reduction()}
    | {broadcast, selection(), target(), tuple()}
    | {barrier, selection(), target(), barrier()},
    gen_server:from(),
    state()
) ->
    {reply, ok | {ok, term()} | {error, term()}, state()} | {noreply, state()}.
%% Validate the commissioning footprint against this concrete router.
handle_call(extent, _, State) ->
    {reply, {ok, State#state.extent}, State};
%% A binding can be retained across direct lookups without another root call.
handle_call({binding, Role}, _, State = #state{native = Native}) ->
    case Native of
        #{Role := Bank} -> {reply, {ok, Bank}, State};
        _ -> {reply, {error, unbound}, State}
    end;
%% Reserve reply aliases and return to the mailbox before any child must answer.
handle_call({reduce, Regions, Binding, Plan}, From, State) ->
    Children = State#state.children,
    case queries(Regions, Binding, Plan, Children) of
        {error, _} = Error ->
            {reply, Error, State};
        Calls ->
            Pending = router_barrier:reduce(From, Calls, Plan, State#state.pending),
            {noreply, State#state{pending = Pending}}
    end;
%% A managed port returns its admission result, including a schema rejection.
handle_call({broadcast, Rect, Target, Message}, From, State = #state{fabric = Fabric}) when
    is_map_key(Target, Fabric)
->
    await(From, rectangle_calls(Rect, Message, admitted, maps:get(Target, Fabric)), State);
%% The native root can confirm forwarding only.
handle_call({broadcast, Rect, Target, Message}, _, State) ->
    {reply, forward(Rect, Target, Message, State), State};
%% Issue child calls here so they follow broadcasts from this router. Gather replies asynchronously.
handle_call({barrier, Rect, Target, Barrier}, From, State) ->
    case barrier_calls(Rect, native_target(Target, State), Barrier, State) of
        {error, _} = Error -> {reply, Error, State};
        Calls -> await(From, Calls, Barrier, State)
    end.

%% Issue requests as this router so subsequent signals retain downstream order.
-spec await(gen_server:from() | unobserved, [router_barrier:call()], state()) -> {noreply, state()}.
await(From, Calls, State) ->
    await(From, Calls, #{}, State).

%% Endpoint monitors remain active even if the caller requests no time limit.
-spec await(gen_server:from() | unobserved, [router_barrier:call()], map(), state()) ->
    {noreply, state()}.
await(From, Calls, Options, State = #state{pending = Pending}) ->
    {noreply, State#state{pending = router_barrier:start(From, Calls, Options, Pending)}}.

-doc "Forward an unchecked broadcast, surfacing rejection at the sending router.".
%% Choose packet submission only for a declared managed cast.
-spec handle_cast(term(), state()) -> {noreply, state()}.
handle_cast({broadcast, Rect, Target, Message}, State) ->
    case State#state.fabric of
        #{Target := #{casts := Casts} = Route} when is_tuple(Message), tuple_size(Message) > 0 ->
            case lists:member(element(1, Message), Casts) of
                true ->
                    await(unobserved, rectangle_calls(Rect, Message, admitted, Route), State);
                false ->
                    ok = forward(Rect, Target, Message, State),
                    {noreply, State}
            end;
        _ ->
            ok = forward(Rect, Target, Message, State),
            {noreply, State}
    end.

-doc "Dispatch downstream replies, failures and timeouts to pending barriers.".
%% Subtree receipts arrive alongside ordinary router traffic.
-spec handle_info(term(), state()) -> {noreply, state()}.
handle_info(Message, State = #state{pending = Pending}) ->
    {noreply, State#state{pending = router_barrier:receive_reply(Message, Pending)}}.

%% Translate a named role once at the root. Subtrees carry its fixed binding.
-spec native_target(target(), state()) -> target().
native_target(Target, #state{native = Native}) ->
    case Native of
        #{Target := Bank} -> {bound, Bank};
        _ -> Target
    end.

%% Point fallback preserves sender order at each endpoint.
-spec forward(selection(), target(), term(), state()) -> ok | {error, term()}.
forward(Rect, Target, Message, #state{fabric = Fabric}) when is_map_key(Target, Fabric) ->
    case maps:get(Target, Fabric) of
        #{sites := Sites} ->
            lists:foreach(
                fun({Site, Pid}) -> deliver(Target, Site, Pid, Message) end,
                members(Rect, Sites)
            );
        _ ->
            {error, unsupported_point_route}
    end;
%% Native targets retain per-leaf sender order.
forward(Rect, Role, Message, State = #state{children = Children}) ->
    Target = native_target(Role, State),
    lists:foreach(
        fun
            ({branch, Pid}) -> enqueue(Pid, Rect, Target, Message);
            ({_, lost}) -> ok;
            ({Site, Pid}) -> deliver(Target, Site, Pid, Message)
        end,
        destinations([Rect], Target, Children)
    ).

%% A branch is visited once even where several receipt rectangles overlap.
-spec destinations([selection()], target(), children()) ->
    [{branch | position(), pid() | lost}].
destinations(Regions, Target, Children) ->
    lists:filtermap(
        fun
            ({_, {pid, Pid}}) ->
                {true, {branch, Pid}};
            ({#rectangle{x0 = X, y0 = Y}, endpoint}) ->
                Site = {X, Y},
                case resolve(Target, Site) of
                    undefined -> false;
                    Pid -> {true, {Site, Pid}}
                end
        end,
        [{Box, Child} || Box := Child <- Children, lists:any(fun(R) -> meet(R, Box) end, Regions)]
    ).

%% A retired member cannot be rediscovered by name or answer its old receipt.
-spec resolve(target(), position()) -> pid() | undefined | lost.
resolve({bound, Binding}, Site) -> router_binding:lookup(Binding, Site);
resolve(Target, Site) -> Target:whereis(Site).

%% Missing members invalidate a query. A forwarded cast may already have reached siblings.
-spec queries([selection()], binding(), reduction(), children()) ->
    [router_barrier:call()] | {error, term()}.
queries(Regions, Binding, Plan = #{request := Request}, Children) ->
    Members = destinations(Regions, {bound, Binding}, Children),
    case lists:keyfind(lost, 2, Members) of
        {Site, lost} ->
            {error, {lost, Site}};
        false ->
            [
                case Key of
                    branch -> {Pid, {reduce, Regions, Binding, Plan}, branch};
                    _ -> {Pid, Request, {member, Key}}
                end
             || {Key, Pid} <- Members
            ]
    end.

%% Hardware consumes one marker per selected site. Native calls return one receipt per subtree.
-spec barrier_calls(selection(), target(), barrier(), state()) ->
    [router_barrier:call()] | {error, term()}.
barrier_calls(Rect, Target, #{marker := Marker}, #state{fabric = Fabric}) when
    is_map_key(Target, Fabric)
->
    Route = maps:get(Target, Fabric),
    case Route of
        #{sites := Sites} ->
            case members(Rect, Sites) of
                [] -> [];
                _ -> rectangle_calls(Rect, Marker, consumed, Route)
            end;
        _ ->
            rectangle_calls(Rect, Marker, consumed, Route)
    end;
barrier_calls(Rect, Target, #{request := Req, reply := Reply} = Barrier, #state{fabric = Fabric}) when
    is_map_key(Target, Fabric)
->
    #{extent := Extent} = Route = maps:get(Target, Fabric),
    Checks = maps:get(checks, Route, #{}),
    case {clip(Rect, Extent), Barrier, Route} of
        {[], _, _} ->
            [];
        {[Bounds], #{checked := true}, _} when is_map_key(element(1, Req), Checks) ->
            Check = maps:get(element(1, Req), Checks),
            [Check(Bounds, Req, Reply)];
        {_, _, #{sites := Sites}} ->
            [{Pid, Req, Reply} || {_, Pid} <- members(Rect, Sites)];
        _ ->
            {error, unsupported_point_route}
    end;
barrier_calls(Rect, Target, #{request := Req, reply := Reply} = Barrier, #state{children = Children}) ->
    [
        case Site of
            branch -> {Pid, {barrier, Rect, Target, Barrier}, ok};
            _ -> {Pid, Req, Reply}
        end
     || {Site, Pid} <- destinations([Rect], Target, Children)
    ].

%% Preserve target-specific host delivery at a quadtree leaf.
-spec deliver(target(), position(), pid(), term()) -> ok.
deliver({bound, _}, _, Pid, Message) ->
    gen_server:cast(Pid, Message);
deliver(Target, Site, Pid, Message) ->
    case erlang:function_exported(Target, deliver, 3) of
        true -> Target:deliver(Site, Pid, Message);
        false -> gen_server:cast(Pid, Message)
    end.

%% The router may cover holes in a sparse bank.
-spec members(selection(), [{position(), pid()}]) -> [{position(), pid()}].
members(Rect, Sites) ->
    [Site || {{X, Y}, _} = Site <- Sites, meet(Rect, rectangle(X, Y, X, Y))].

%% Clip in logical coordinates before the deployment translates to hardware coordinates.
-spec rectangle_calls(selection(), tuple(), admitted | consumed, fabric_route()) ->
    [router_barrier:call()].
rectangle_calls(Rect, Msg, Completion, #{request := Request, extent := Extent}) ->
    [Request(Bounds, Msg, Completion) || Bounds <- clip(Rect, Extent)].

%% Occupancy belongs to the commissioned device. Only an empty intersection
%% with the entire bank can skip transport without consulting its decoder.
-spec clip(selection(), bounds()) -> [bounds()].
clip(all, Extent) ->
    [Extent];
clip(#rectangle{x0 = X0, y0 = Y0, x1 = X1, y1 = Y1}, {MinX, MinY, MaxX, MaxY}) ->
    case {max(X0, MinX), max(Y0, MinY), min(X1, MaxX), min(Y1, MaxY)} of
        {A, B, C, D} = Bounds when A =< C, B =< D -> [Bounds];
        _ -> []
    end.
