-module(hls_domain_fence_fixture).
-moduledoc "A sparse checked target and an independent point recipient of the same call.".
-behaviour(hls_statem).
-compile({parse_transform, hls_pack}).
-export([init/1, idle/3, waiting/3, topology/0, mixed/0, wide/1]).
-hls_data(cell).
-hls_pending_calls(1).
-hls_phases([idle, waiting]).
-hls_tags([release, status, installed, refused]).
-hls_mailbox_capacity(2).
-hls_replies([{status, [installed, refused]}]).

%% One retained call holds its slot until a separate cast opens the gate.
-record(cell, {caller = hls_type:zero() :: hls_gs:from()}).
%% Zero requests success. Nonzero values simulate application refusal.
-record(release, {fault = hls_type:zero() :: hls_nums:uN(11)}).
%% Leave this query pending until an explicit release.
-record(status, {}).
%% Every command succeeded.
-record(installed, {}).
%% The representative must preserve one full byte and the next three stream bits.
-record(refused, {fault = hls_type:zero() :: hls_nums:uN(11)}).

-doc "Start with no active check.".
-spec init([]) -> {ok, idle, #cell{}}.
init([]) -> {ok, idle, #cell{}}.

-doc "A retained call makes slot contention independent of wire speed.".
-spec idle(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
    ({call, hls_gs:from()}, #status{}, #cell{}) -> hls_statem:call_result(#cell{}).
idle(enter, _, Cell) -> {Cell, []};
idle({call, From}, #status{}, Cell) -> {waiting, Cell#cell{caller = From}, consume}.

-doc "Issue exactly one typed response to the held caller.".
-spec waiting(enter, hls_statem:phase(), #cell{}) -> hls_statem:enter_result(#cell{});
    (cast, #release{}, #cell{}) -> hls_statem:cast_result(#cell{}).
waiting(enter, _, Cell) -> {Cell, []};
waiting(cast, #release{fault = 0}, Cell) ->
    {idle, Cell, consume, [{reply, Cell#cell.caller, #installed{}}]};
waiting(cast, #release{fault = Code}, Cell) ->
    {idle, Cell, consume, [{reply, Cell#cell.caller, #refused{fault = Code}}]}.

-doc "Only the named pair should gain checked rectangle admission.".
-spec topology() -> map().
topology() ->
    domain([a, b, c], [
        {single, [release, status], [{actor, b, {at, [1, 0]}}]},
        {pair, [release, status], [{actor, a, {at, [0, 0]}}, {actor, c, {at, [2, 0]}}]}
    ]).

-doc "Use a second checked target with a distinct output port, reply schemas and slot count.".
-spec mixed() -> map().
mixed() ->
    #{version => 1, actors => #{a => ?MODULE, b => hls_domain_audit_fixture, c => ?MODULE},
      families => #{}, route_relations => [], startup => [],
      ingresses => [{commands, {rectangle, [3, 1]}, [
          {single, [sample, audit, recheck], [{actor, b, {at, [1, 0]}}]},
          {pair, [release, status], [{actor, a, {at, [0, 0]}}, {actor, c, {at, [2, 0]}}]}
      ]}],
      externals => [{replies, out, [installed, refused]}, {report, out, [passed, violation]},
                    {events, out, [sampled]}],
      routes => [{{a, reply}, [{external, replies}]}, {{b, reply}, [{external, report}]},
                 {{b, events}, [{external, events}]}, {{c, reply}, [{external, replies}]}]}.

-doc "Place a checked target on the chosen columns of a 257-actor domain.".
-spec wide([0..256]) -> map().
wide(Columns) ->
    domain(lists:seq(0, 256), [
        {workers, [release, status], [{actor, I, {at, [I, 0]}} || I <- Columns]}
    ]).

%% Every actor owns a reply stream, including sites outside the checked target.
-spec domain([atom() | integer()], [tuple()]) -> map().
domain(Ids, Targets) ->
    #{version => 1, actors => maps:from_list([{Id, ?MODULE} || Id <- Ids]),
      families => #{}, route_relations => [], startup => [],
      ingresses => [{commands, {rectangle, [length(Ids), 1]}, Targets}],
      externals => [{replies, out, [installed, refused]}],
      routes => [{{Id, reply}, [{external, replies}]} || Id <- Ids]}.
