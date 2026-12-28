-module(hls_domain_batch).
-moduledoc "Order a group of point calls before a single consumed marker on a framed domain.".
-export([send/3]).

%% Keep an independent admission observer while the caller owns the ordinary reply.
-type ticket() :: {pid(), reference(), gen_server:request_id()}.

-doc """
Submit calls in list order per endpoint. Return ordinary request IDs in
input order after every addressed actor consumes Marker. Calls may still
owe replies, including application refusals. Use gen_server:receive_response/2
to collect them. An empty batch sends nothing.

Use one live incarnation and one shared rectangle target for the marker.
Its bounding box may include other actors, so the marker must be inert
there too. Every point must be independently consumable before the marker.
Keep within each actor's mailbox and call budget.

Concurrent batches can interleave. Wait for all of them before a shared release.
Timeout is a single budget in milliseconds. An admission refusal, loss
while waiting for admission, or fence failure raises and abandons the
reply aliases. Some work may already have run. Check every returned
request ID for later failures.
""".
-spec send([{pid(), tuple()}], tuple(), pos_integer()) -> [gen_server:request_id()].
send([], _, _) ->
    [];
send([{Anchor, _} | _] = Calls, Marker, Timeout) when is_integer(Timeout), Timeout > 0 ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    Bounds = bounds(lists:usort([P || {P, _} <:- Calls]), element(1, Marker), Deadline),
    _ = remaining(Deadline),
    Tickets = [submit(Pid, Request) || {Pid, Request} <- Calls],
    try
        admitted(#{Alias => Pid || {Pid, Alias, _} <- Tickets}, Deadline),
        Command = hls_domain_fabric:rectangle_request(Bounds, Marker, consumed),
        case gen_server:call(Anchor, Command, remaining(Deadline)) of
            ok -> [Ref || {_, _, Ref} <- Tickets];
            {error, Reason} -> error({fence_failed, Reason})
        end
    catch
        Class:Failure:Stack ->
            [gen_server:receive_response(Ref, 0) || {_, _, Ref} <- Tickets],
            erlang:raise(Class, Failure, Stack)
    after
        [close(Alias) || {_, Alias, _} <- Tickets]
    end.

%% Ask all endpoints for their immutable local bindings before issuing any point.
-spec bounds([pid()], atom(), integer()) -> hls_domain_wire:bounds().
bounds(Pids, Tag, Deadline) ->
    Refs = [gen_server:send_request(P, {'$hls_marker_address', Tag}) || P <- Pids],
    try
        Positions = [address(Ref, Deadline) || Ref <- Refs],
        case lists:usort([Target || {Target, _, _} <- Positions]) of
            [_] ->
                Xs = [X || {_, X, _} <- Positions],
                Ys = [Y || {_, _, Y} <- Positions],
                {lists:min(Xs), lists:min(Ys), lists:max(Xs), lists:max(Ys)};
            _ ->
                error(mixed_target)
        end
    catch
        Class:Failure:Stack ->
            [gen_server:receive_response(Ref, 0) || Ref <- Refs],
            erlang:raise(Class, Failure, Stack)
    end.

%% The target key includes the backend, incarnation, selector and coordinate extent.
-spec address(gen_server:request_id(), integer()) ->
    {tuple(), non_neg_integer(), non_neg_integer()}.
address(Ref, Deadline) ->
    case gen_server:receive_response(Ref, {abs, Deadline}) of
        {reply, {ok, Target, X, Y}} -> {Target, X, Y};
        {reply, {error, Why}} -> error(Why);
        {error, Why} -> error(Why);
        timeout -> error(timeout)
    end.

%% A separate revocable address prevents late admissions leaking into the caller's mailbox.
-spec submit(pid(), tuple()) -> ticket().
submit(Pid, Request) ->
    Alias = monitor(process, Pid, [{alias, demonitor}]),
    {Pid, Alias, gen_server:send_request(Pid, {'$hls_batch_call', Alias, Request})}.

%% A slow endpoint cannot hide a faster peer's refusal or death.
-spec admitted(#{reference() => pid()}, integer()) -> ok.
admitted(Pending, _) when map_size(Pending) =:= 0 -> ok;
admitted(Pending, Deadline) ->
    receive
        {batch_admission, Alias, ok} when is_map_key(Alias, Pending) ->
            admitted(maps:remove(Alias, Pending), Deadline);
        {batch_admission, Alias, {error, Reason}} when is_map_key(Alias, Pending) ->
            error({not_admitted, maps:get(Alias, Pending), Reason});
        {'DOWN', Alias, process, Pid, Reason} when is_map_key(Alias, Pending) ->
            error({not_admitted, Pid, Reason})
    after remaining(Deadline) ->
        error(timeout)
    end.

%% Abandon any already delivered admission along with its monitor.
-spec close(reference()) -> ok.
close(Alias) ->
    demonitor(Alias, [flush]),
    receive
        {batch_admission, Alias, _} -> ok
    after 0 -> ok
    end.

%% Do not send a marker after the admission budget has expired.
-spec remaining(integer()) -> pos_integer().
remaining(Deadline) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        T when T > 0 -> T;
        _ -> error(timeout)
    end.
