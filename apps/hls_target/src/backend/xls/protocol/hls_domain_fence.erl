-module(hls_domain_fence).
-moduledoc "Bind checked rectangle calls to a common pool of hardware collectors.".

-export([enable/3, bindings/1, storage/1]).
-export_type([declaration/0, options/0, plan/0]).

-doc "Target, request, success and error tags for one checked rectangle call.".
-type declaration() :: {hls_logical_topology:id(), atom(), atom(), atom()}.
%% A physical sender and the representative must identify the same reply schema.
-type reply() :: #{
    port := hls_nums:u32(), success := byte(), error := byte(), bits := non_neg_integer()
}.

-doc "Target, request, empty success and diagnostic tags for one or more checks. Capacity is shared across targets.".
-type options() :: #{
    rectangle_fence => declaration() | [declaration(), ...],
    fence_capacity => pos_integer()
}.
-doc "One bit per participating actor and schema-derived storage for each check.".
-type plan() :: #{
    size := pos_integer(),
    capacity := pos_integer(),
    key_bits := pos_integer(),
    actor_bits := pos_integer(),
    slot_bits := pos_integer(),
    error_bits := non_neg_integer(),
    replies := #{non_neg_integer() => reply()}
}.

-doc """
Declare the requests eligible for checked calls. All members of each target must
agree on call slots and reply schemas. A shared member needs a single reply
schema across its targets. Only the named request addresses advertise checks.
""".
-spec enable(options(), hls_protocol_control:plan() | none, hls_domain_stream:plan()) ->
    hls_domain_stream:plan().
enable(Options, _, Stream) when Options =:= #{} ->
    Stream;
enable(
    #{rectangle_fence := Decl} = Options,
    #{targets := Targets, actors := Size, width := W, height := H},
    Stream = #{actors := Actors, streams := Outputs, call_slots := Slots}
) ->
    Declarations =
        case Decl of
            [_ | _] when is_list(Decl) -> Decl;
            _ -> [Decl]
        end,
    ByIndex = #{I => Actor || Actor = #{index := I} <- maps:values(Actors)},
    {Addresses, Replies} = lists:foldl(
        fun(D, Acc) -> bind(D, Targets, ByIndex, Outputs, Acc) end, {#{}, #{}}, Declarations
    ),
    Counts = [maps:get(pending_calls, maps:get(I, ByIndex)) || I <- maps:keys(Replies)],
    Capacity = maps:get(fence_capacity, Options, 1),
    case
        maps:without([rectangle_fence, fence_capacity], Options) =:= #{} andalso
            is_integer(Capacity) andalso Capacity > 0 andalso Capacity =< lists:sum(Counts)
    of
        false -> invalid(#{options => Options});
        true -> ok
    end,
    Binding = #{
        size => map_size(Replies),
        capacity => Capacity,
        actor_bits => width(Size),
        slot_bits => width(Slots),
        key_bits => width(lists:max(Counts)),
        error_bits => lists:max([Bits || #{bits := Bits} <- maps:values(Replies)]),
        replies => Replies
    },
    Addressed = maps:map(
        fun(_, Actor = #{ingress := Ingress}) ->
            Checked = maps:map(
                fun(Tag, Address = #{target := T}) ->
                    case is_map_key({T, Tag}, Addresses) of
                        true -> Address#{fence => {W, H}};
                        false -> Address
                    end
                end,
                Ingress
            ),
            Actor#{ingress := Checked}
        end,
        Actors
    ),
    Stream#{actors := Addressed, fence => Binding};
enable(Options, _, _) ->
    invalid(#{options => Options}).

%% Index admissions by target and request. Index returns by sender alone, so
%% neither the request tag nor the target selector consumes a collector bit.
-type bindings() :: {#{{non_neg_integer(), atom()} => true}, #{non_neg_integer() => reply()}}.

%% Validate every address before extending the wire ABI. Repeated requests
%% on distinct targets share neither admission rights nor issuer slots.
-spec bind(declaration(), [map()], map(), [map()], bindings()) -> bindings().
bind({Id, Request, Success, Error}, Targets, Actors, Outputs, {Addresses, Replies}) when
    Success =/= Error
->
    {T, Members} =
        %% A different target may share both the selector and the actor.
        case
            [
                Target
             || Target = #{id := Name, schemas := Tags} <- Targets,
                Name =:= Id,
                lists:member(Request, Tags)
            ]
        of
            [#{selector := Selector, recipients := [_ | _] = Rs}] ->
                {Selector, [I || #{index := I} <- Rs]};
            _ ->
                invalid(#{target => Id})
        end,
    Key = {T, Request},
    Schemas = [member(maps:get(I, Actors), T, Request, Success, Error, Outputs) || I <- Members],
    case {is_map_key(Key, Addresses), lists:usort(Schemas)} of
        {false, [{_, Port, #{selector := Ok}, #{selector := Err, width := Bits}}]} ->
            Reply = #{port => Port, success => Ok, error => Err, bits => Bits},
            Updated = lists:foldl(
                fun(I, Acc) ->
                    case maps:get(I, Acc, Reply) of
                        Reply -> Acc#{I => Reply};
                        _ -> invalid(#{actor => I, target => Id, request => Request})
                    end
                end,
                Replies,
                Members
            ),
            {Addresses#{Key => true}, Updated};
        _ ->
            invalid(#{target => Id, request => Request})
    end;
bind(Decl, _, _, _, _) ->
    invalid(#{declaration => Decl}).

%% Inclusive range 0..Count-1, including a one-bit constant for a singleton.
-spec width(pos_integer()) -> pos_integer().
width(Count) -> length(integer_to_list(Count - 1, 2)).

%% Control planning already checks identical request schemas. Keep both reply
%% codecs in the comparison so the representative can decode any peer's error.
-spec member(map(), non_neg_integer(), atom(), atom(), atom(), [map()]) ->
    {pos_integer(), non_neg_integer(), hls_host_codec:schema(), hls_host_codec:schema()}.
member(
    #{
        index := I,
        pending_calls := Count,
        contract := #{calls := Calls},
        ingress := Ingress,
        schemas := Schemas
    },
    T,
    Request,
    Success,
    Error,
    Outputs
) ->
    Ports = [P || #{actor := Actor, port := P, reply := true} <- Outputs, Actor =:= I],
    Expected = lists:sort([Success, Error]),
    case {Ingress, Ports, lists:sort(maps:get(Request, Calls, [])), Schemas} of
        {#{Request := #{target := T}}, [Port], Expected, #{
            Request := #{width := Width}, Success := #{width := 0} = Ok, Error := Err
        }} when
            Count > 0, (Width + 31) div 32 + 11 =< 255
        ->
            {Count, Port, Ok, Err};
        _ ->
            invalid(#{actor => I, request => Request})
    end.

%% Fail the build rather than silently degrade a requested check to point calls.
-spec invalid(map()) -> no_return().
invalid(Context) ->
    hls_diagnostic:raise(
        domain,
        invalid_rectangle_fence,
        <<"Each checked target needs matching call slots, an empty success, one common error and an external reply port. Shared capacity must fit the participating slots.">>,
        Context
    ).

-doc "Use one collector bit per physical actor across all declared requests.".
-spec bindings(hls_domain_stream:plan()) -> [{binary(), iodata()}].
bindings(#{actors := Actors} = Stream) ->
    %% XLS rejects arrays of length zero. Omit unused storage entirely.
    {Field, Restore, Read, Store, Ports} =
        case Stream of
            #{fence := #{replies := ByActor}} ->
                Addressed = lists:sort([
                    {I, Base}
                 || #{index := I, slot_base := Base} <- maps:values(Actors),
                    is_map_key(I, ByActor)
                ]),
                {"checks: Checks,", "checks: previous.checks,", "s.checks", "checks: next_checks,",
                    Addressed};
            _ ->
                {"", "", "zero!<Checks>()", "", [{0, 0}]}
        end,
    F = maps:get(fence, Stream, #{
        size => 1,
        capacity => 1,
        replies => #{},
        key_bits => 1,
        actor_bits => 1,
        slot_bits => 1,
        error_bits => 0
    }),
    {Indices, Bases} = lists:unzip(Ports),
    [
        {<<"@@FENCE_FIELD@@">>, Field},
        {<<"@@FENCE_RESTORE@@">>, Restore},
        {<<"@@FENCE_READ@@">>, Read},
        {<<"@@FENCE_STORE@@">>, Store},
        {<<"@@FENCE_ENABLED@@">>, atom_to_list(is_map_key(fence, Stream))},
        {<<"@@FENCE_ACTORS@@">>, integer_to_list(map_size(Actors))},
        {<<"@@FENCE_INDICES@@">>, lists:join(",", lists:map(fun integer_to_list/1, Indices))},
        {<<"@@FENCE_BASES@@">>, lists:join(",", lists:map(fun integer_to_list/1, Bases))},
        {<<"@@FENCE_BITS@@">>, integer_to_list(max(1, maps:get(error_bits, F)))},
        {<<"@@FENCE_REPLIES@@">>, reply_cases(maps:get(replies, F))}
    ] ++
        [
            {
                <<"@@FENCE_", (string:uppercase(atom_to_binary(Key)))/binary, "@@">>,
                integer_to_list(maps:get(Key, F))
            }
         || Key <- [size, capacity, key_bits, actor_bits, slot_bits]
        ].

%% Group equal reply formats. Unchecked actors use the template default.
-spec reply_cases(#{non_neg_integer() => reply()}) -> iodata().
reply_cases(Replies) ->
    Groups = maps:groups_from_list(
        fun({_, R}) -> R end, fun({I, _}) -> I end, lists:sort(maps:to_list(Replies))
    ),
    [
        [
            lists:join(" | ", [["u32:", integer_to_list(I)] || I <- Indices]),
            io_lib:format(
                " => FenceReply { port:u32:~B, success:u8:~B, error:u8:~B, words:u8:~B },~n", [
                    Port, Ok, Err, (Bits + 31) div 32
                ]
            )
        ]
     || {#{port := Port, success := Ok, error := Err, bits := Bits}, Indices} <- lists:sort(
            maps:to_list(Groups)
        )
    ].

-doc "Count each lane's membership, three state flags, indices and diagnostic payload.".
-spec storage(hls_domain_stream:plan()) -> non_neg_integer().
storage(#{
    fence := #{
        size := N,
        capacity := K,
        actor_bits := Actor,
        slot_bits := Slot,
        key_bits := Key,
        error_bits := Err
    }
}) ->
    K * (N + 3 + Actor + Slot + Key + max(1, Err));
storage(_) ->
    0.
