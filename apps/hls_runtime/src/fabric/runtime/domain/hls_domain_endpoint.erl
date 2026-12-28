-module(hls_domain_endpoint).
-moduledoc """
An ordinary ERTS endpoint for one actor in one hardware-domain incarnation.
Created by hls_domain_fabric, it preserves admission, reply and termination ordering
for local clients and hls_node. Calls and casts have independent finite capacity,
so held callers cannot prevent a release cast. During retirement it rejects new
calls and ignores new casts while delivering retained output. It never follows a replacement.
""".
-behaviour(gen_server).
%% Backend-owned endpoint lifetime.
-export([start/4]).
%% OTP callbacks.
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

%% A batch observes admission through a revocable alias. Ordinary tokens
%% follow the lifetime of the transport process.
-type observer() :: reference() | {batch, reference()} | none.
%% An observer retains completion ownership; transport tokens observe admission separately.
-type pending() :: #{
    from := gen_server:from() | none,
    token := observer(),
    mode := call | cast
}.
%% A deferred output acquires one recipient for this endpoint's lifetime.
-type recipients() :: #{atom() => pid() | deferred}.
%% Cast capacity is independent of the actor's declared retained-call capacity.
-type limits() :: #{
    cast := pos_integer(),
    call := non_neg_integer(),
    addresses => #{atom() => map()},
    markers => #{atom() => map()},
    fences => #{atom() => map()},
    recipients => recipients()
}.
-record(endpoint, {
    backend :: pid(),
    monitor :: reference(),
    actor :: term(),
    incarnation :: hls_nums:u64(),
    retiring = false :: boolean(),
    limits :: limits(),
    recipients = #{} :: recipients(),
    pending = #{} :: #{reference() => pending()},
    capacity_waiters = #{} :: hls_admission:waiters()
}).

-doc "Starts an unlinked endpoint with independent cast/call bounds; the backend explicitly retires it.".
-spec start(pid(), term(), hls_nums:u64(), limits()) -> gen_server:start_ret().
start(Backend, Actor, Incarnation, Limits) ->
    gen_server:start(?MODULE, {Backend, Actor, Incarnation, Limits}, []).

-doc "Monitors the backend without issuing any device operation.".
-spec init({pid(), term(), hls_nums:u64(), limits()}) -> {ok, #endpoint{}}.
init({Backend, Actor, Incarnation, Limits}) ->
    {ok, #endpoint{
        backend = Backend,
        monitor = monitor(process, Backend),
        actor = Actor,
        incarnation = Incarnation,
        limits = maps:remove(recipients, Limits),
        recipients = maps:get(recipients, Limits, #{})
    }}.

-doc "Submits typed calls/casts; transport admission is separate from eventual reply completion.".
-spec handle_call(term(), gen_server:from(), #endpoint{}) ->
    {reply, term(), #endpoint{}} | {noreply, #endpoint{}}.
%% The same reserved request is implemented by native source actors.
handle_call({'$hls_submit', Token, Mode, Message}, From, State) when
    is_reference(Token), (Mode =:= call orelse Mode =:= cast)
->
    issue(Mode, Message, From, Token, State);
%% Refuse a new batch while retiring the endpoint.
handle_call({'$hls_marker_address', _}, _, State = #endpoint{retiring = true}) ->
    {reply, {error, not_ready_or_stale}, State};
%% A batch can cover only one physical target in one live incarnation.
handle_call(
    {'$hls_marker_address', Tag},
    _,
    State = #endpoint{
        backend = Backend,
        incarnation = Epoch,
        limits = Limits
    }
) ->
    %% Disjoint opcodes can share a target selector, so compare codecs too.
    case Limits of
        #{
            addresses := #{Tag := #{target := Target, rectangle := Shape, x := X, y := Y}},
            markers := #{Tag := Schema}
        } ->
            {reply, {ok, {Backend, Epoch, Target, Shape, Schema}, X, Y}, State};
        _ ->
            {reply, {error, unsupported_marker}, State}
    end;
%% A local credit refusal cannot produce a later backend observation.
handle_call({'$hls_batch_call', Alias, Message}, From, State) when is_reference(Alias) ->
    case issue(call, Message, From, {batch, Alias}, State) of
        {reply, Error, _} = Rejection ->
            receipt(Alias, Error),
            Rejection;
        Pending ->
            Pending
    end;
%% Capacity observers retain no application work; a wakeup is not a slot reservation.
handle_call('$hls_capacity', From, State = #endpoint{capacity_waiters = Waiters}) ->
    {noreply, State#endpoint{
        capacity_waiters = hls_admission:wait(From, available(cast, State), Waiters)
    }};
%% Acknowledged local casts use the common admission path without a transport observer.
handle_call({'$hls_domain_cast', Message}, From, State) ->
    issue(cast, Message, From, none, State);
%% Source addresses are immutable metadata, including during retirement.
handle_call('$hls_cast_addresses', _, State = #endpoint{limits = Limits}) ->
    {reply, maps:get(addresses, Limits, #{}), State};
%% The source must declare which calls have a hardware collector.
handle_call('$hls_fence_addresses', _, State = #endpoint{limits = Limits}) ->
    {reply, maps:get(fences, Limits, #{}), State};
%% One call owns the aggregate reply until delivery or retirement.
handle_call({'$hls_rectangle_fence', Bounds, Request}, From, State) ->
    issue({fence, Bounds}, Request, From, none, State);
%% Rectangle casts use this incarnation and one cast credit at the submitting endpoint.
handle_call({'$hls_rectangle_cast', Bounds, Message, Completion}, From, State) when
    Completion =:= admitted; Completion =:= consumed
->
    issue({rectangle, Bounds, Completion}, Message, From, none, State);
%% Closing endpoints can drain existing effects but cannot acquire a new recipient.
handle_call({connect, Outputs}, _, State = #endpoint{retiring = true}) when is_map(Outputs) ->
    {reply, {error, not_ready_or_stale}, State};
%% Bind every deferred output at once, preserving static recipients.
handle_call({connect, Outputs}, _, State = #endpoint{recipients = Ports}) when is_map(Outputs) ->
    Pending = [Port || Port := deferred <- Ports],
    case Pending of
        [] ->
            {reply, {error, already_connected}, State};
        _ ->
            Complete =
                length(Pending) =:= map_size(Outputs) andalso
                    lists:all(fun(Port) -> is_pid(maps:get(Port, Outputs, undefined)) end, Pending),
            case Complete of
                true -> {reply, ok, State#endpoint{recipients = maps:merge(Ports, Outputs)}};
                false -> {reply, {error, invalid_outputs}, State}
            end
    end;
%% Ordinary calls complete only with a typed reply, never their ingress acknowledgement.
handle_call(Message, From, State) ->
    issue(call, Message, From, none, State).

-doc "Submits ordinary casts; an unreported rejection terminates the endpoint unless ordered retirement has already closed admission.".
-spec handle_cast(term(), #endpoint{}) -> {noreply, #endpoint{}} | {stop, term(), #endpoint{}}.
%% A logically closed actor ignores new unacknowledged traffic while prior output drains.
handle_cast(_Message, State = #endpoint{retiring = true}) ->
    {noreply, State};
%% Open endpoints submit casts and surface otherwise unreported admission failures.
handle_cast(Message, State) ->
    case issue(cast, Message, none, none, State) of
        {reply, Reason, Next} -> {stop, {cast_not_admitted, Reason}, Next};
        {noreply, _} = Result -> Result
    end.

-doc "Delivers ordered admission/results/effects and retirement; abandons capacity observers whose callers died.".
-spec handle_info(term(), #endpoint{}) -> {noreply, #endpoint{}} | {stop, term(), #endpoint{}}.
%% Closure precedes late rejection/results from the same backend; only old work may finish.
handle_info({domain_closing, Backend}, State = #endpoint{backend = Backend}) ->
    {noreply, State#endpoint{retiring = true}};
%% Hardware admission frees transport credit while a call still owns its reply slot.
handle_info(
    {domain_admitted, Backend, Ref}, State = #endpoint{backend = Backend, pending = Pending}
) ->
    case maps:find(Ref, Pending) of
        {ok, #{from := From, token := Token} = Entry} ->
            case Token of
                {batch, Alias} -> receipt(Alias, ok);
                _ -> hls_admission:notify(From, Token)
            end,
            {noreply, State#endpoint{pending = Pending#{Ref := Entry#{token := none}}}};
        error ->
            {noreply, State}
    end;
%% Replies and following retirement originate from the same backend sender.
handle_info(
    {domain_result, Backend, Ref, Result}, State = #endpoint{backend = Backend, pending = Pending}
) ->
    case maps:take(Ref, Pending) of
        {#{from := From, token := Token, mode := Mode}, Rest} ->
            case {Token, Mode, Result} of
                {{batch, Alias}, _, _} -> receipt(Alias, Result);
                {_, cast, ok} -> hls_admission:notify(From, Token);
                _ -> ok
            end,
            Next = State#endpoint{pending = Rest},
            Ready = Next#endpoint{
                capacity_waiters = hls_admission:ready(
                    available(cast, Next), Next#endpoint.capacity_waiters
                )
            },
            case From of
                none when Result =/= ok, not Ready#endpoint.retiring ->
                    {stop, {cast_not_admitted, Result}, Ready};
                none ->
                    {noreply, Ready};
                _ ->
                    gen_server:reply(From, Result),
                    {noreply, Ready}
            end;
        error ->
            {noreply, State}
    end;
%% The actor endpoint supplies the signal-order boundary for effects and DOWN.
handle_info({domain_effect, Backend, Port, Message}, State = #endpoint{backend = Backend}) ->
    case maps:get(Port, State#endpoint.recipients, deferred) of
        deferred ->
            {stop, {unbound_output, Port}, State};
        Recipient ->
            gen_server:cast(Recipient, Message),
            {noreply, State}
    end;
%% Retirement cannot overtake results/effects already sent by this backend.
handle_info({domain_retire, Backend, Reason}, State = #endpoint{backend = Backend}) ->
    {stop, Reason, State};
%% Backend loss is uncertainty, not a fabricated application exception.
handle_info({'DOWN', Ref, process, _Backend, _Reason}, State = #endpoint{monitor = Ref}) ->
    {stop, noconnection, State};
%% Capacity observers can disappear without cancelling any application request.
handle_info(
    {'DOWN', Ref, process, _Observer, _Reason}, State = #endpoint{capacity_waiters = Waiters}
) ->
    {_, Rest} = hls_admission:down(Ref, Waiters),
    {noreply, State#endpoint{capacity_waiters = Rest}};
%% Unrelated late messages cannot mutate request ownership.
handle_info(_Message, State) ->
    {noreply, State}.

%% The caller revokes this address independently of the final reply alias.
-spec receipt(reference(), term()) -> ok.
receipt(Alias, Outcome) ->
    Alias ! {batch_admission, Alias, Outcome},
    ok.

%% Count each mode independently so a full reply book cannot strand a release cast.
-spec available(call | cast, #endpoint{}) -> boolean().
available(_Mode, #endpoint{retiring = true}) ->
    false;
available(Mode, #endpoint{pending = Pending, limits = Limits}) ->
    length([ok || #{mode := M} <- maps:values(Pending), M =:= Mode]) < maps:get(Mode, Limits).

%% Busy is strictly pre-submission: no backend write exists to replay.
-spec issue(
    hls_domain_wire:mode(),
    term(),
    gen_server:from() | none,
    observer(),
    #endpoint{}
) ->
    {reply, term(), #endpoint{}} | {noreply, #endpoint{}}.
issue(_Mode, _Message, _From, _Token, State = #endpoint{retiring = true}) ->
    {reply, {error, not_ready_or_stale}, State};
%% A cast-only endpoint has no call slots. Waiting for credit cannot help.
issue({fence, _}, Request, _, _, State = #endpoint{limits = #{fences := Fences}}) when
    not is_map_key(element(1, Request), Fences)
->
    {reply, {error, {unsupported_rectangle_fence, element(1, Request)}}, State};
issue(
    Mode,
    Message,
    From,
    Token,
    State = #endpoint{
        backend = Backend,
        actor = Actor,
        incarnation = Incarnation,
        pending = Pending
    }
) ->
    Credit = hls_domain_wire:credit(Mode),
    case available(Credit, State) of
        false ->
            {reply, {error, busy}, State};
        true ->
            Ref = make_ref(),
            gen_server:cast(Backend, {application, self(), Ref, Actor, Incarnation, Mode, Message}),
            {noreply, State#endpoint{
                pending = Pending#{Ref => #{from => From, token => Token, mode => Credit}}
            }}
    end.
