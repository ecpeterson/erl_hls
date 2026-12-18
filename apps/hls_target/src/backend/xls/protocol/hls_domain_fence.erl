-module(hls_domain_fence).
-moduledoc "Bind one optional rectangle check to a homogeneous target's ordinary source call.".

-export([enable/3, bindings/1, storage/2]).
-export_type([options/0, plan/0]).

-doc "Source target ID, request, empty success and diagnostic record tags.".
-type options() :: #{rectangle_fence => {hls_logical_topology:id(), atom(), atom(), atom()}}.
-doc "Shared wire selectors, reply port and global index width of the membership mask.".
-type plan() :: #{
    size := 1..256, target := 0..3, port := hls_nums:u32(), success := byte(), error := byte()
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
    Stream = #{actors := Actors, streams := Outputs}
) when
    map_size(Options) =:= 1, Success =/= Error, Size =< 256
->
    {T, Members} =
        case [Target || Target = #{id := Name} <- Targets, Name =:= Id] of
            [#{selector := Selector, recipients := [_ | _] = Rs}] ->
                {Selector, [I || #{index := I} <- Rs]};
            _ ->
                invalid(#{target => Id})
        end,
    ByIndex = maps:from_list([{I, A} || #{index := I} = A <- maps:values(Actors)]),
    Replies = [member(maps:get(I, ByIndex), T, Request, Success, Error, Outputs) || I <- Members],
    Binding =
        case lists:usort(Replies) of
            [{_Count, Port, #{selector := Ok}, #{selector := Err}}] ->
                #{size => Size, target => T, port => Port, success => Ok, error => Err};
            _ ->
                invalid(#{target => Id, request => Request})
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
        <<"Use one target with matching call slots, an empty success, one common error and an external reply port in a domain of at most 256 actors.">>,
        Context
    ).

-doc "Bind the framed template's selector constants and per-member call-slot conflict check.".
-spec bindings(hls_domain_stream:plan()) -> [{binary(), iodata()}].
bindings(Stream) ->
    #{size := Size, target := T, port := Port, success := Ok, error := Err} =
        maps:get(fence, Stream, #{size => 1, target => 0, port => 0, success => 0, error => 0}),
    %% XLS rejects arrays of length zero. Omit unused storage entirely.
    {Field, Restore, Read, Store} =
        case is_map_key(fence, Stream) of
            true -> {"check: Check,", "check: previous.check,", "s.check", "check: next_check,"};
            false -> {"", "", "zero!<Check>()", ""}
        end,
    [
        {<<"@@FENCE_FIELD@@">>, Field},
        {<<"@@FENCE_RESTORE@@">>, Restore},
        {<<"@@FENCE_READ@@">>, Read},
        {<<"@@FENCE_STORE@@">>, Store},
        {<<"@@FENCE_ENABLED@@">>, atom_to_list(is_map_key(fence, Stream))},
        {<<"@@FENCE_SIZE@@">>, integer_to_list(Size)},
        {<<"@@FENCE_TARGET@@">>, integer_to_list(T)},
        {<<"@@FENCE_PORT@@">>, integer_to_list(Port)},
        {<<"@@FENCE_OK@@">>, integer_to_list(Ok)},
        {<<"@@FENCE_ERR@@">>, integer_to_list(Err)},
        {<<"@@FENCE_CONFLICT@@">>, conflict(Stream)}
    ].

%% Only the selected members must have a free local slot. Compare against
%% outstanding point calls, including abandoned calls whose replies have yet to drain.
-spec conflict(hls_domain_stream:plan()) -> iodata().
conflict(#{actors := Actors, fence := _}) ->
    Checks = [
        [
            "(members[u32:",
            integer_to_list(I),
            "+:bool] && live_calls[u32:",
            integer_to_list(Base),
            " + slot].valid)"
        ]
     || {_, #{index := I, ingress := Ingress, slot_base := Base}} <- lists:sort(
            maps:to_list(Actors)
        ),
        #{fence := _} <- maps:values(Ingress)
    ],
    ["(", lists:join(" || ", Checks), ")"];
conflict(_) ->
    "false".

-doc "Account for one masked collector, representative index, reply slot and retained error frame.".
-spec storage(hls_domain_stream:plan(), pos_integer()) -> non_neg_integer().
storage(#{fence := #{size := N}}, PayloadWords) -> N + 28 + 32 + 32 + 32 * (1 + PayloadWords);
storage(_, _) -> 0.
