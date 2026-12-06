"""Run the generated feedback network with host and actor traffic contending at one sink."""
from collections import deque
from pathlib import Path
import json
import re

from backend_commands import run
from backend_paths import ROOT, erlang_environment
from protocol_test_build import emit_command
from test_protocol_network import configuration


def trace_rows(path: Path, name: str) -> list[list[int]]:
    """Extract hexadecimal fields from matching DSLX trace messages in the XLS results textproto."""
    pattern = rf'^\s*message: "{re.escape(name)} ([0-9a-fA-F_ ]+)"$'
    return [[int(field, 16) for field in fields.split()]
            for fields in re.findall(pattern, path.read_text(), re.MULTILINE)]


def frame(tag: int, value: int) -> int:
    """Construct a one-word ordinary frame for the feedback fixture's external monitor."""
    return value << 32 | tag << 24 | 1


def score_contention(path: Path) -> dict:
    """Compare grants with sender arrival order and circular priority, and every result with its committed sum."""
    rows = trace_rows(path, 'INBOX')
    assert len(rows) == 256, ('sample count', len(rows))
    host_slot = 6
    host_mask = 1 << host_slot
    # Slots of one batch arrive as early, open, later. Each tuple records arrival time and sum increment.
    queues: list[dict[int, tuple[int, int]]] = [{}, {}]
    captures = [0, 0]
    host_values: deque[int] = deque()
    expected = deque([frame(3, 3), frame(4, 7), frame(3, 5)])
    cursor = previous_take = sent = total = effects = wraps = stalled = peak = 0
    retired = [0, 0, 0]
    wins = [0, 0, 0]
    waiting: dict[int, int] = {}
    max_bypasses = [0, 0, 0]
    stalled_frame = None
    for time, row in enumerate(rows):
        (cycle, push, pending, available, owners, held, postponed, actual_cursor,
         reservation, take, valid, ready, data) = row
        assert (cycle, pending, actual_cursor) == (time, len(host_values) << 2, cursor), row
        assert len(host_values) <= 1 and not (push and host_values), row
        candidates = []
        for sender, queue in enumerate(queues):
            for j in range(3):
                slot = 3 * sender + j
                mask = 1 << slot
                owner = (owners >> (2 * slot)) & 3
                assert owner < 3 and (owner == 1) == bool(available & mask), row
                assert (owner == 2) == bool(previous_take & mask), ('capture lease', time, slot)
                if available & mask and slot not in queue:
                    batch, index = divmod(captures[sender], 3)
                    assert batch < 3 and j == (0, 2, 1)[index], ('sender capture order', time, slot)
                    queue[slot] = (time, (3 + batch, 0, 5 + batch)[index])
                    captures[sender] += 1
                assert (slot in queue) == bool(available & mask), ('lost pending capture', time, slot)
            eligible = [slot for slot in queue if not (postponed >> slot & 1)]
            if eligible:
                candidates.append(min(eligible, key=lambda slot: queue[slot][0]))
        if host_values and not postponed & host_mask:
            candidates.append(host_slot)
        # Count intervening grants only while this particular head stays eligible.
        waiting = {slot: waiting.get(slot, 0) for slot in candidates}
        resident = available.bit_count() + (previous_take & (host_mask - 1)).bit_count() + len(host_values)
        assert resident <= 7, ('sink capacity', time, resident)
        peak = max(peak, resident)
        # All fixture callbacks register an action before committing the selected reservation.
        if not held and reservation:
            winner = min(candidates, key=lambda slot: (slot - cursor) % 7)
            assert reservation == 1 << winner, ('circular grant', time, candidates, cursor, reservation)
            if host_slot in candidates and len(candidates) > 1:
                wins[winner // 3] += 1
                wraps += int(winner == host_slot)
            for slot in candidates:
                waiting[slot] = 0 if slot == winner else waiting[slot] + 1
                max_bypasses[slot // 3] = max(max_bypasses[slot // 3], waiting[slot])
            cursor = (winner + 1) % 7
        if take:
            assert take == held and take.bit_count() == 1, ('retired without reservation', time)
            slot = take.bit_length() - 1
            sender = slot // 3
            retired[sender] += 1
            total += host_values.popleft() if slot == host_slot else queues[sender].pop(slot)[1]
            expected.append(frame(5, total))
        if push:
            host_values.append(1 + sent % 7)
            sent += 1
        if stalled_frame is not None:
            assert valid and data == stalled_frame, ('changed stalled result', time)
        stalled_frame = data if valid and not ready else None
        if valid and ready:
            assert expected and data == expected.popleft(), ('sink output', time, effects, hex(data))
            effects += 1
        stalled += int(valid and not ready)
        previous_take = take
    assert captures == [9, 9] and retired == [9, 9, 16] and sent == 16, (captures, retired, sent)
    assert effects == 37 and not expected and not any(queues) and not host_values
    assert held == reservation == take == owners == 0 and not valid, 'unretired sink traffic'
    assert min(wins) >= 2 and wraps >= 2 and stalled > 0 and peak == 7, (wins, wraps, stalled, peak)
    assert max(max_bypasses) < 7, ('eligible head bypassed for a full rotation', max_bypasses)
    senders = ('left', 'right', 'host')
    return {'cycles': len(rows), 'consumed_by_sender': dict(zip(senders, retired, strict=True)),
            'contended_grants_by_sender': dict(zip(senders, wins, strict=True)),
            'contended_cursor_wraps': wraps, 'peak_sink_slots': peak, 'sink_frames': effects,
            'final_sum': total, 'stalled_output_cycles': stalled,
            'max_grants_bypassed': dict(zip(senders, max_bypasses, strict=True))}


def run_contention(xls: Path, stage: Path) -> dict:
    """Emit the three-actor network, simulate its sampled transition and retain the checked trace."""
    stage.mkdir()
    config = stage / 'fixture.config'
    fixture = stage / 'source'
    configuration(config, 'contention')
    run(emit_command('network', config, fixture), stage, 'emit', env=erlang_environment('test'))
    unit, = json.loads((fixture / 'source-build.json').read_text())['units']
    imports = [fixture / directory for directory in unit['dslx_path']]
    trace = stage / 'contention.textproto'
    run([xls / 'interpreter_main', '--evaluator=ir-jit', '--compare=none', '--warnings_as_errors=false',
         '--output_results_proto=' + str(trace), '--dslx_path=' + ':'.join(map(str, imports)),
         '--dslx_stdlib_path=' + str(xls / 'xls/dslx/stdlib'),
         ROOT / 'apps/hls_fabric/test/protocol_ingress_contention.x'], stage, 'competing-heads')
    result = score_contention(trace)
    (stage / 'result.json').write_text(json.dumps(result, indent=2) + '\n')
    return result
