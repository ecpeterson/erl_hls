-module(router_barrier).
-moduledoc """
Per-node completion of rectangle barriers. The router sends monitored OTP calls
itself to preserve sender order. While a site postpones its reply the router can
still forward traffic. Each parent receives one result for this subtree.
""".
-export([point/4, start/4, reduce/4, receive_reply/2]).
-export_type([call/0, pending/0]).

-doc "A downstream process, its request and either an expected reply or a reduction label.".
-type call() :: {pid(), term(), term()}.
%% A single request collection tracks both immediate site replies and subtree summaries.
-record(join, {
    from :: gen_server:from() | unobserved,
    requests = gen_server:reqids_new() :: gen_server:request_id_collection(),
    reduction = none :: none | router:reduction(),
    value = ok :: term()
}).
-doc "Outstanding subtree requests grouped by their response timer.".
-type pending() :: #{reference() => #join{}}.

-define(TIMEOUT, 5000).

-doc "Fence a direct sender with the same receipt and failure rules as a subtree.".
-spec point(pid(), term(), term(), map()) -> ok | {error, term()}.
point(Pid, Request, Expected, Options) ->
    Timeout = maps:get(timeout, Options, ?TIMEOUT),
    case gen_server:receive_response(gen_server:send_request(Pid, Request), Timeout) of
        {reply, Reply} -> result(Reply, Expected);
        {error, _} = Error -> Error;
        timeout -> {error, timeout}
    end.

%% Only a matching typed acknowledgment contributes an ok.
-spec result(term(), term()) -> ok | {error, term()}.
result({error, _} = Error, _) -> Error;
result(Expected, Expected) -> ok;
result(Other, _) -> {error, {unexpected_reply, Other}}.

-doc "Issue the selected calls from the router and complete an empty selection immediately.".
-spec start(gen_server:from() | unobserved, [call()], map(), pending()) -> pending().
start(From, Calls, Options, Pending) ->
    Tagged = [{Pid, Request, {expect, Expected}} || {Pid, Request, Expected} <- Calls],
    collect(Tagged, #join{from = From}, Options, Pending).

-doc "Issue each selected call once from its ordering router. Each child supplies one combined value.".
-spec reduce(gen_server:from(), [call()], router:reduction(), pending()) -> pending().
reduce(From, Calls, Reduction = #{identity := Identity}, Pending) ->
    collect(Calls, #join{from = From, reduction = Reduction, value = Identity}, Reduction, Pending).

%% Empty selections supply the identity without starting a timer.
-spec collect([call()], #join{}, map(), pending()) -> pending().
collect([], Join = #join{from = From}, _, Pending) ->
    complete(From, answer(Join)),
    Pending;
collect(Calls, Join, Options, Pending) ->
    Requests = lists:foldl(
        fun({Pid, Request, Label}, Acc) ->
            gen_server:send_request(Pid, Request, Label, Acc)
        end,
        Join#join.requests,
        Calls
    ),
    Timer =
        case Options of
            #{timeout := infinity} -> make_ref();
            _ -> erlang:start_timer(?TIMEOUT, self(), barrier)
        end,
    Pending#{Timer => Join#join{requests = Requests}}.

-doc "Complete after the last matching reply, or report the first failure and abandon outstanding reply aliases.".
-spec receive_reply(term(), pending()) -> pending().
receive_reply({timeout, Timer, barrier}, Pending) when is_map_key(Timer, Pending) ->
    finish(Timer, maps:get(Timer, Pending), {error, timeout}, Pending);
receive_reply(Message, Pending) ->
    match_reply(Message, maps:next(maps:iterator(Pending)), Pending).

%% OTP correlates each reply or monitor signal with exactly one outstanding request.
-spec match_reply(term(), none | {reference(), #join{}, maps:iterator()}, pending()) -> pending().
match_reply(_, none, Pending) ->
    Pending;
match_reply(Message, {Timer, Join = #join{requests = Requests}, Next}, Pending) ->
    case gen_server:check_response(Message, Requests, true) of
        no_reply ->
            match_reply(Message, maps:next(Next), Pending);
        {{reply, Reply}, Label, Rest} ->
            Waiting = Join#join{requests = Rest},
            case accept(Label, Reply, Waiting) of
                {ok, Updated} ->
                    case gen_server:reqids_size(Rest) of
                        0 -> finish(Timer, Updated, answer(Updated), Pending);
                        _ -> Pending#{Timer := Updated}
                    end;
                {error, _} = Error ->
                    finish(Timer, Waiting, Error, Pending)
            end;
        {{error, Reason}, Label, Rest} ->
            Error =
                case Label of
                    {member, Site} -> {error, {Site, Reason}};
                    _ -> {error, Reason}
                end,
            finish(Timer, Join#join{requests = Rest}, Error, Pending)
    end.

%% Only leaves project actor replies. Child results already have accumulator type.
-spec accept(term(), term(), #join{}) -> {ok, #join{}} | {error, term()}.
accept({expect, Expected}, Reply, Join) ->
    case result(Reply, Expected) of
        ok -> {ok, Join};
        Error -> Error
    end;
accept(branch, {error, _} = Error, _) ->
    Error;
accept(branch, {ok, Value}, Join) ->
    merge(Value, Join);
accept({member, Site}, Reply, Join = #join{reduction = #{project := Project}}) ->
    try
        case Project(Site, Reply) of
            {ok, Value} -> merge(Value, Join);
            {error, Reason} -> {error, {Site, Reason}}
        end
    catch
        Class:Why -> {error, {Site, {projection, Class, Why}}}
    end.

%% A bad reducer fails its own request without dropping unrelated receipts.
-spec merge(term(), #join{}) -> {ok, #join{}} | {error, term()}.
merge(Value, Join = #join{value = Acc, reduction = #{combine := Combine}}) ->
    try
        {ok, Join#join{value = Combine(Acc, Value)}}
    catch
        Class:Why -> {error, {combine, Class, Why}}
    end.

%% Ordinary barriers have a bare acknowledgment. Reductions return the summary.
-spec answer(#join{}) -> ok | {ok, term()}.
answer(#join{reduction = none}) -> ok;
answer(#join{value = Value}) -> {ok, Value}.

%% Ending the wait releases local monitors and aliases. Commands already sent may still run.
-spec finish(reference(), #join{}, term(), pending()) -> pending().
finish(Timer, #join{from = From, requests = Rest}, Result, Pending) ->
    erlang:cancel_timer(Timer, [{async, true}, {info, false}]),
    lists:foreach(
        fun({Id, _}) -> gen_server:receive_response(Id, 0) end, gen_server:reqids_to_list(Rest)
    ),
    complete(From, Result),
    maps:remove(Timer, Pending).

%% Preserve fire-and-forget failure visibility while keeping the router available during admission.
-spec complete(gen_server:from() | unobserved, ok | {ok, term()} | {error, term()}) -> ok.
complete(unobserved, ok) -> ok;
complete(unobserved, {error, Reason}) -> error({broadcast_failed, Reason});
complete(From, Result) -> gen_server:reply(From, Result).
