-module(hls_ingress_progress_actor).
-moduledoc "Two rectangle recipients share this gated source. A point cast opens the first and optionally arms its peer release.".
-behaviour(hls_statem).
-compile({parse_transform, hls_pack}).
-export([init/1, closed/3, open/3, topology/0]).
-hls_data(cell).
-hls_phases([closed, open]).
-hls_outputs([peer, monitor]).
-hls_tags([work, gate, sample]).
-hls_mailbox_capacity(4).

%% The first nonzero work value may wake the other recipient exactly once.
-record(cell, {arm = hls_type:zero() :: hls_nums:u32(), value = hls_type:zero() :: hls_nums:u32()}).
%% Nonzero values identify successive host commands in the observed work history.
-record(work, {value = hls_type:zero() :: hls_nums:u32()}).
%% An armed recipient emits an ordinary gate cast over the directional actor link.
-record(gate, {arm = hls_type:zero() :: hls_nums:u32()}).
%% A committed work item publishes its exact value at this actor's monitor port.
-record(sample, {value = hls_type:zero() :: hls_nums:u32()}).

-doc "Starts silently with work postponed until the first gate cast.".
-spec init([]) -> {ok, closed, #cell{}}.
init([]) -> {ok, closed, #cell{}}.

-doc "Keeps host work pending until an independently selected gate changes phase.".
-spec closed(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
    (cast, #work{} | #gate{}, #cell{}) -> hls_statem:cast_result(#cell{}).
closed(enter, _, C) -> {C, []};
closed(cast, #work{}, C) -> {closed, C, postpone};
closed(cast, #gate{arm = Arm}, C) -> {open, C#cell{arm = Arm}, consume}.

-doc "Consumes work in order and publishes each value. The armed recipient additionally opens its peer on its first work item.".
-spec open(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
    (cast, #work{} | #gate{}, #cell{}) -> hls_statem:cast_result(#cell{}).
open(enter, _, C) ->
    V = C#cell.value,
    case V of
        0 -> {C, []};
        _ ->
            case C#cell.arm of
                1 -> {C#cell{arm = 0}, [{cast, peer, #gate{arm = 0}}, {cast, monitor, #sample{value = V}}]};
                _ -> {C, [{cast, monitor, #sample{value = V}}]}
            end
    end;
open(cast, #work{value = V}, C) -> {repeat_phase, C#cell{value = V}, consume};
open(cast, #gate{}, C) -> {open, C, consume}.

-doc "Places two copies at distinct points on one host target, with a separate directional gate route and observable sample stream per actor.".
-spec topology() -> map().
topology() ->
    #{version => 1, actors => #{early => ?MODULE, late => ?MODULE},
      families => #{}, route_relations => [], startup => [],
      ingresses => [{host, {rectangle, [2, 1]}, [{both, [gate, work], [
          {actor, early, {at, [0, 0]}}, {actor, late, {at, [1, 0]}}]}]}],
      externals => [{monitor, out, [sample]}],
      routes => [{{early, peer}, [{actor, late}]}, {{late, peer}, [{actor, early}]},
                 {{early, monitor}, [{external, monitor}]}, {{late, monitor}, [{external, monitor}]}]}.
