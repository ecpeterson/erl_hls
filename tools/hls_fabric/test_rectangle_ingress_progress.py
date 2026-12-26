"""Run finite clock witnesses for a shared rectangle, its receipts and receiver arbitration."""
import argparse
import json
from pathlib import Path
from typing import NamedTuple

from backend_commands import digest, run
from backend_paths import ROOT, erlang_environment
from test_protocol_ingress_contention import run_contention, trace_rows


FIXTURES = ROOT / 'apps/hls_fabric/test'


def emit(stage: Path) -> Path:
    """Emit both gated recipients and their real domain stream from one source module."""
    source = FIXTURES / 'hls_ingress_progress_actor.erl'
    expression = ('[Source,Output]=init:get_plain_arguments(),'
                  'hls_protocol_domain:write_stream(#{sources=>[{Source,[]}],'
                  'topology=>{hls_ingress_progress_actor,topology,[]},'
                  'actor_limit=>2,control=>rectangle},Output),'
                  '{ok,B}=file:read_file(filename:join(Output,"domain/interface.etf")),'
                  '#{actors:=#{early:=#{index:=0,schemas:=Schemas},'
                  'late:=#{index:=1}}}=binary_to_term(B),'
                  'Tags=maps:map(fun(_,#{selector:=I})->I end,maps:with([gate,work,sample],Schemas)),'
                  'io:put_chars(json:encode(Tags)),halt().')
    bundle = stage / 'source'
    run(['erl', '+S', '2:2', '-noshell', '-eval', expression, '-extra', source, bundle],
        stage, 'emit', stage / 'interface.json', env=erlang_environment('test'))
    return bundle


def simulate(xls: Path, stage: Path, bundle: Path) -> None:
    """Sample the generated stream clock and retain a per-edge trace for the scoreboard."""
    interface = json.loads((stage / 'interface.json').read_text())
    source = (FIXTURES / 'rectangle_ingress_progress.x.in').read_text()
    for name, value in interface.items():
        source = source.replace(f'@@{name.upper()}@@', str(value))
    for index in range(2):
        receiver = json.loads((bundle / f'actors/receiver_{index}.x.json').read_text())
        host = receiver['inbox']['host']
        assert host['slots'] == 1 and len(receiver['inbox']['slots']) == 1
        source = source.replace(f'@@HOST{index}@@', str(host['offset']))
    bench = stage / 'rectangle_progress.x'
    bench.write_text(source)
    interpret(xls, stage, bundle, bench)


def interpret(xls: Path, stage: Path, bundle: Path, bench: Path) -> None:
    """Use the declared bundle imports plus the shared public activation test helper."""
    unit, = json.loads((bundle / 'source-build.json').read_text())['units']
    imports = ':'.join([str(FIXTURES), *(str(bundle / directory) for directory in unit['dslx_path'])])
    run([xls / 'interpreter_main', '--evaluator=dslx-interpreter', '--compare=none',
         f'--output_results_proto={stage / "release.trace.textproto"}',
         '--warnings_as_errors=false', f'--dslx_path={imports}',
         f'--dslx_stdlib_path={xls}/xls/dslx/stdlib', bench], stage, 'simulate')


def startup(xls: Path, stage: Path, mode: str) -> str:
    """Run the generated lifecycle through two seeded incarnations or an illegal startup cast."""
    stage.mkdir()
    bundle = stage / 'source'
    expression = ('[Output]=init:get_plain_arguments(),'
                  f'Config=hls_protocol_domain_tests:startup({mode}),'
                  'hls_protocol_domain:write_stream(Config,Output),halt().')
    run(['erl', '-noshell', '-eval', expression, '-extra', bundle],
        stage, 'emit', env=erlang_environment('test'))
    program = (FIXTURES / 'domain_startup.x.in').read_text()
    bench = stage / 'domain_startup.x'
    bench.write_text(program.replace('@@PUBLISH@@', str(mode == 'publish').lower()))
    interpret(xls, stage, bundle, bench)
    return digest(bundle / 'source-build.json')


def checked_calls(xls: Path, stage: Path) -> dict:
    """Check the generated collector against retained calls, rejection and observer loss."""
    stage.mkdir()
    pair = FIXTURES / 'hls_domain_fence_fixture.erl'
    single = FIXTURES / 'hls_domain_audit_fixture.erl'
    expression = ('[Pair,Single,Output]=init:get_plain_arguments(),'
                  'hls_protocol_domain:write_stream(#{sources=>[{Pair,[]},{Single,[]}],'
                  'topology=>{hls_domain_fence_fixture,mixed,[]},actor_limit=>3,control=>rectangle},Output,'
                  '#{rectangle_fence=>[{pair,status,installed,refused},{single,audit,passed,violation},'
                  '{single,recheck,passed,violation}],fence_capacity=>2}),'
                  '#{actors:=#{a:=#{index:=0,schemas:=A},b:=#{index:=1,schemas:=B},c:=#{index:=2}}}='
                  'hls_domain_wire:load(filename:join(Output,"domain/interface.etf")),'
                  'Tags=maps:map(fun(_,#{selector:=I})->I end,maps:merge(A,B)),'
                  'io:put_chars(json:encode(Tags)),halt().')
    bundle = stage / 'source'
    run(['erl', '+S', '2:2', '-noshell', '-eval', expression, '-extra', pair, single, bundle],
        stage, 'emit', stage / 'interface.json', env=erlang_environment('test'))
    tags = json.loads((stage / 'interface.json').read_text())
    program = (FIXTURES / 'domain_fence_semantics.x.in').read_text()
    for name, value in tags.items():
        program = program.replace(f'@@{name.upper()}@@', str(value))
    bench = stage / 'domain_fence_semantics.x'
    bench.write_text(program)
    interpret(xls, stage, bundle, bench)
    return check_responses(stage / 'release.trace.textproto', tags)


def check_responses(trace: Path, tags: dict) -> dict:
    """Match all ACKs and typed replies at TLAST, including which release caused each reply."""
    actual, words = [], []
    for session, during, word, last in trace_rows(trace, 'WORD'):
        words.append(word)
        if last:
            actual.append((session, during, words))
            words = []
    assert not words
    busy = {(1, 2), (1, 3), (1, 7), (1, 11), (1, 13), (2, 1)}
    # Session and triggering request map to (representative, caller, refusal).
    replies = {(1, 5): (0, 1, 0), (1, 8): (2, 6, 0), (1, 10): (0, 9, 0x8034),
               (1, 15): (2, 12, 0), (2, 3): (0, 3, 0), (2, 5): (0, 4, 0),
               (2, 8): (2, 7, 0xe0ef), (2, 9): (0, 6, 0),
               (2, 11): (1, 11, 0x1f12345678), (2, 12): (1, 12, 0), (2, 13): (1, 13, 0),
               (2, 14): (0, 10, 0x40ac)}
    expected = []
    sessions = [[0, 2, 2, 0, 2, 2, 0, 2, 0, 2, 2, 2, 0, 0, 2, 0],
                [0, 2, 0, 0, 2, 0, 2, 2, 0, 0, 1, 1, 1, 2, 0]]
    for session, actors in enumerate(sessions, 1):
        sequence = 0
        for request, actor in enumerate(actors, 1):
            key = (session, request)
            sequence += 1
            ack = [1, 0x0200000a, session, 0, sequence, 1, 0, actor, request, 3 if key in busy else 0, 0, 0]
            expected.append((*key, ack))
            if key in replies:
                sequence += 1
                owner, caller, code = replies[key]
                if owner == 1:
                    # The last five stream bits occupy the top of the final byte.
                    payload = [code & 0xffffffff, (code >> 32) << 3] if code else []
                    tag = tags['violation' if code else 'passed']
                    port, slot = 1, {11: 2, 12: 0, 13: 1}[caller]
                else:
                    payload = [code] if code else []
                    tag = tags['refused' if code else 'installed']
                    port, slot = 0, 0
                reply = [1, 0x0300000a + len(payload), session, 0, sequence, 1, 0, owner, caller, 0, port,
                         (tag << 24) + (slot << 8) + len(payload), *payload]
                expected.append((*key, reply))
    assert actual == expected, (actual, expected)
    return {'requests': sum(map(len, sessions)), 'replies': len(replies),
            'busy': len(busy), 'sessions': len(sessions)}


def returned(packets: list[tuple[int, list[int]]], sample: int) -> tuple[dict, list]:
    """Decode complete packets at accepted TLAST and check exact session, sequence and success."""
    receipts = {}
    effects = []
    for sequence, (cycle, words) in enumerate(packets, 1):
        (route, header, session, session_hi, seq, incarnation, inc_hi,
         actor, request, disposition, port, inner, *data) = words
        assert [route, session, session_hi, seq, incarnation, inc_hi, disposition] == [1, 1, 0, sequence, 1, 0, 0]
        if header == 0x0200000a:
            assert [actor, port, inner, data] == [0, 0, 0, []] and request not in receipts
            receipts[request] = cycle
        else:
            assert header == 0x0400000b and request == 0 and inner == (sample << 24) + 1
            assert len(data) == 1 and actor in (0, 1) and port == 1
            effects.append([cycle, actor, data[0]])
    return receipts, effects


class Edge(NamedTuple):
    """One application clock. Source take and receipt creation commit on this same edge."""

    cycle: int
    request: int
    position: int
    input_beat: int
    capture: int
    pending: int
    host_takes: int
    peer_take: int
    postponed: int
    last_request: int
    output_valid: int
    output_word: int
    output_last: int
    captured_value: int
    offered_value: int
    rx_full: int


def history(rows: list[Edge], case: str, sample: int) -> dict:
    """Score every capture, source take, output and returned receipt against the three request IDs."""
    peer = case.startswith('peer_')
    consumed = case.endswith('_consumed')
    ordered = case == 'ordered_host'
    blocked = case.startswith('host_')
    captures, creations, sent = {}, {}, {}
    takes = [[], []]
    peer_takes, postpones, packets, output_words = [], [], [], []
    owner = last_request = previous_postponed = 0
    for cycle, edge in enumerate(rows):
        assert edge.cycle == cycle
        if edge.input_beat and edge.position == 13:
            sent[edge.request] = cycle
        if edge.capture:
            owner += 1
            assert edge.captured_value == {1: int(peer), 2: 5, 3: 7}[owner]
            assert edge.pending == (1 if owner == 1 and not ordered else 3)
            captures[owner] = cycle
        for actor in (0, 1):
            if edge.host_takes & (1 << actor):
                takes[actor].append([cycle, owner, edge.offered_value])
        if edge.peer_take:
            peer_takes.append(cycle)
        if edge.postponed and not previous_postponed:
            postpones.append(cycle)
        previous_postponed = edge.postponed
        if edge.last_request != last_request:
            assert edge.last_request == last_request + 1
            last_request = edge.last_request
            creations[last_request] = cycle
        if edge.output_valid:
            output_words.append(edge.output_word)
            if edge.output_last:
                packets.append((cycle, output_words))
                output_words = []
    assert not output_words and len(rows) == 160
    receipts, effects = returned(packets, sample)
    work = [(2, 5)] if blocked else [(2, 5), (3, 7)]
    late = [] if blocked else work
    if ordered:
        late = [(1, 0), *work]
    for actor, expected in enumerate([[(1, int(peer)), *work], late]):
        assert [(r, v) for _, r, v in takes[actor]] == expected
        assert [v for _, a, v in effects if a == actor] == [v for r, v in expected if r >= 2]
    captured = [1, 2] if blocked else [1, 2, 3]
    acknowledged = [1] if blocked and consumed else captured
    assert list(captures) == captured
    assert list(creations) == list(receipts) == acknowledged
    for request, cycle in creations.items():
        if request == 2 and consumed:
            assert cycle >= max(takes[0][1][0], takes[1][0][0])
        else:
            assert cycle == captures[request]
        assert receipts[request] > cycle
    assert captures[2] < takes[0][1][0]
    assert len(peer_takes) == int(peer)
    if blocked:
        assert len(postpones) == 1 and edge.rx_full and edge.pending == 2
        # Admission frees the packet assembler for the later gate; consumption retains request 2.
        assert list(sent) == ([1, 2] if consumed else [1, 2, 3])
        assert edge.request == (3 if consumed else 4) and edge.position == 0
    elif peer:
        assert list(sent) == [1, 2, 3] and len(postpones) == 1
        assert takes[0][1][0] < peer_takes[0] < takes[1][0][0] < captures[3]
        assert postpones[0] < peer_takes[0]
    else:
        assert not postpones
    return {'input_tlast': sent, 'shared_capture': captures, 'host_take_cycle_request_value': takes,
            'late_postpone': postpones, 'peer_gate_take': peer_takes,
            'receipt_created': creations, 'receipt_tlast': receipts, 'sample_tlast_actor_value': effects,
            'last_pending_mask': edge.pending, 'cycles': len(rows)}


def release_histories(xls: Path, stage: Path) -> dict:
    """Run the matched admitted/consumed histories and ordered-host control on one emitted design."""
    bundle = emit(stage)
    simulate(xls, stage, bundle)
    sample = json.loads((stage / 'interface.json').read_text())['sample']
    traces = [[] for _ in range(5)]
    for scenario, *values in trace_rows(stage / 'release.trace.textproto', 'EDGE'):
        traces[scenario].append(Edge(*values))
    cases = ['host_admitted', 'host_consumed', 'peer_admitted', 'peer_consumed', 'ordered_host']
    return {case: history(traces[i], case, sample) for i, case in enumerate(cases)}


def main() -> None:
    """Use one fresh stage for the generated stream and the separately scoped receiver witness."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('xls', type=lambda path: Path(path).resolve())
    parser.add_argument('stage', type=lambda path: Path(path).resolve())
    args = parser.parse_args()
    args.stage.mkdir()
    result = {'release': release_histories(args.xls, args.stage),
              'startup_sha256': {m: startup(args.xls, args.stage / m, m) for m in ('seed', 'publish')},
              'checks': checked_calls(args.xls, args.stage / 'checks'),
              'release_clock': 'Edge 0 is the first application beat offered after public activation. '
                               'Take is the committing source edge. Receipt TLAST is final output word transfer.',
              'evidence': 'Finite generated DSLX clock simulations. Both output lanes stay ready in the release '
                          'histories. The contention witness periodically stalls the sink output.',
              'interpreter_sha256': digest(args.xls / 'interpreter_main'),
              'source_build_sha256': digest(args.stage / 'source/source-build.json'),
              'contention': run_contention(args.xls, args.stage / 'contention')}
    (args.stage / 'result.json').write_text(json.dumps(result, indent=2) + '\n')


if __name__ == '__main__':
    main()
