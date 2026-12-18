-module(hls_domain_fence).
-moduledoc "Bind one optional rectangle check to a homogeneous target's ordinary source call.".

-export([enable/3, bindings/1, storage/1]).
-export_type([options/0, plan/0]).

-doc "Source target ID, request, empty success, diagnostic tag and optional number of simultaneous checks.".
-type options() :: #{
    rectangle_fence => {hls_logical_topology:id(), atom(), atom(), atom()},
    fence_capacity => pos_integer()
}.
-doc "One bit per target member and schema-derived storage for each check.".
-type plan() :: #{
    size := pos_integer(),
    capacity := pos_integer(),
    key_bits := pos_integer(),
    actor_bits := pos_integer(),
    slot_bits := pos_integer(),
    error_bits := non_neg_integer(),
    target := 0..3,
    port := hls_nums:u32(),
    success := byte(),
    error := byte()
}.

-doc """
Opt in one whole target. Its checked recipients must agree on the call ABI,
including slot capacity. Only those addresses advertise the extended kind.
""".
-spec enable(options(), hls_protocol_control:plan() | none, hls_domain_stream:plan()) ->
    hls_domain_stream:plan().
enable(Options, _, Stream) when Options =:= #{} ->
    Stream;
enable(
    #{rectangle_fence := {Id, Request, Success, Error}} = Options,
    #{targets := Targets, actors := Size, width := W, height := H},
    Stream = #{actors := Actors, streams := Outputs, call_slots := Slots}
) when
    Success =/= Error
->
    {T, Members} =
        case [Target || Target = #{id := Name} <- Targets, Name =:= Id] of
            [#{selector := Selector, recipients := [_ | _] = Rs}] ->
                {Selector, [I || #{index := I} <- Rs]};
            _ ->
                invalid(#{target => Id})
        end,
    Capacity = maps:get(fence_capacity, Options, 1),
    ByIndex = maps:from_list([{I, A} || #{index := I} = A <- maps:values(Actors)]),
    Replies = [member(maps:get(I, ByIndex), T, Request, Success, Error, Outputs) || I <- Members],
    N = length(Members),
    Binding =
        case {maps:without([rectangle_fence, fence_capacity], Options), lists:usort(Replies)} of
            {Rest, [{Count, Port, #{selector := Ok}, #{selector := Err, width := Bits}}]} when
                Rest =:= #{}, is_integer(Capacity), Capacity > 0, Capacity =< Count * N
            ->
                #{
                    size => N,
                    capacity => Capacity,
                    actor_bits => width(Size),
                    slot_bits => width(Slots),
                    key_bits => width(Count),
                    error_bits => Bits,
                    target => T,
                    port => Port,
                    success => Ok,
                    error => Err
                };
            _ ->
                invalid(#{target => Id, request => Request, options => Options})
        end,
    Addressed = maps:map(
        fun(_, Actor = #{ingress := Ingress}) ->
            case Ingress of
                #{Request := #{target := T} = A} ->
                    Actor#{ingress := Ingress#{Request := A#{fence => {W, H}}}};
                _ ->
                    Actor
            end
        end,
        Actors
    ),
    Stream#{actors := Addressed, fence => Binding};
enable(Options, _, _) ->
    invalid(#{options => Options}).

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
        <<"Use one target with matching call slots, an empty success, one common error and an external reply port. Fence capacity must fit the target call slots.">>,
        Context
    ).

-doc "Bind the actor indices and caller offsets in a common target-local order.".
-spec bindings(hls_domain_stream:plan()) -> [{binary(), iodata()}].
bindings(#{actors := Actors} = Stream) ->
    %% XLS rejects arrays of length zero. Omit unused storage entirely.
    {Field, Restore, Read, Store, Ports} =
        case is_map_key(fence, Stream) of
            true ->
                Addressed = lists:sort([
                    {I, Base}
                 || #{index := I, ingress := Ins, slot_base := Base} <- maps:values(Actors),
                    #{fence := _} <- maps:values(Ins)
                ]),
                {"checks: Checks,", "checks: previous.checks,", "s.checks", "checks: next_checks,",
                    Addressed};
            false ->
                {"", "", "zero!<Checks>()", "", [{0, 0}]}
        end,
    F = maps:get(fence, Stream, #{
        size => 1,
        capacity => 1,
        target => 0,
        port => 0,
        success => 0,
        error => 0,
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
        {<<"@@FENCE_WORDS@@">>, integer_to_list((maps:get(error_bits, F) + 31) div 32)}
    ] ++
        [
            {
                <<"@@FENCE_", (string:uppercase(atom_to_binary(Key)))/binary, "@@">>,
                integer_to_list(maps:get(Key, F))
            }
         || Key <- [size, capacity, target, port, success, error, key_bits, actor_bits, slot_bits]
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
