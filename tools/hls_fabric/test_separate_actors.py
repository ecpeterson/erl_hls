"""Compare two compiled hls_ingress_progress_actor releases on the public stream clock."""
import argparse
from itertools import zip_longest
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from backend_commands import digest, run
from backend_paths import ROOT
from domain_endpoint_support import bundle_file, require
from protocol_test_build import stream_rtl
from test_rectangle_ingress_progress import returned


def simulate(work: Path, name: str, rtl: list[Path]) -> list[str]:
    """Elaborate each design in isolation to keep every module name unchanged."""
    bench = ROOT / 'apps/hls_fabric/test/separate_actors.sv'
    run(['iverilog', '-g2012', '-s', 'separate_actors', '-o', work / name, bench, *rtl],
        work, name + '-compile')
    return trace(work, name)


def trace(work: Path, name: str, *, ignore_stalls: bool = False) -> list[str]:
    """Keep the module's sampled pins and all word transfers, including the blocked cases."""
    log = name + ('-negative' if ignore_stalls else '-run')
    command = ['vvp', work / name] + (['+ignore_stalls'] if ignore_stalls else [])
    run(command, work, log)
    return [row for row in (work / (log + '.log')).read_text().splitlines()
            if row.startswith(('C ', 'I ', 'O ', 'M '))]


def packets(rows: list[str], channel: str) -> list[tuple[int, list[int]]]:
    """Close each packet only at accepted TLAST and retain its final clock."""
    complete, words = [], []
    for row in rows:
        if row.startswith(channel):
            _, tick, word, last = row.split()
            words.append(int(word, 16))
            if last == '1':
                complete.append((int(tick), words))
                words = []
    assert not words, 'partial output packet'
    return complete


def score(rows: list[str]) -> int:
    """Check the five rectangle histories both with and without periodic backpressure."""
    cases = {(stall, mode): [] for stall in range(2) for mode in range(5)}
    for row in rows:
        if row.startswith('C '):
            _, stall, mode, *_ = row.split()
            case = cases[int(stall), int(mode)]
        case.append(row)
    clocks = 0
    for (stalled, scenario), case in cases.items():
        ticks = [int(row.split()[3]) for row in case if row.startswith('C ')]
        assert ticks == list(range(-49, 230 if stalled else 160))
        clocks += len(ticks)
        (_, activation), = packets(case, 'M')
        assert activation == [0, 0x01000012, 1, 0, 1, 1, 1, 2, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0]
        sent = [int(row.split()[1]) for row in case if row.startswith('I ')]
        receipts, effects = returned(packets(case, 'O'), sample=5)
        # Only a consumed receipt retains the assembler while waiting for the host gate.
        assert sent == ([1, 2] if scenario == 1 else [1, 2, 3])
        assert list(receipts) == {0: [1, 2], 1: [1]}.get(scenario, [1, 2, 3])
        values = [[v for _, a, v in effects if a == actor] for actor in (0, 1)]
        assert values == ([[5], []] if scenario < 2 else [[5, 7], [5, 7]])
    return clocks


def receiver(work: Path, xls: Path, release: Path, name: str) -> Path:
    """Lower the first receiver as an isolated combinational transition for the miter."""
    source = release / 'actors/receiver_0.x'
    recipe = json.loads((release / 'source-build.json').read_text())
    for row in recipe['inputs']:
        if row['file'].endswith('.x'):
            require(digest(bundle_file(release, row['file'])) == row['sha256'],
                    f"changed DSLX input {row['file']}")
    top, = (unit for unit in recipe['units'] if unit['top'] == 'domain_stream_clock')
    imports = ':'.join(str(release / path) for path in top['dslx_path'])
    raw, optimized, rtl = (work / (name + ext) for ext in ('.ir', '.opt.ir', '.v'))
    run([xls / 'ir_converter_main', '--top=local_inbox_tick', '--warnings_as_errors=false',
         '--dslx_path=' + imports, '--dslx_stdlib_path=' + str(release / '_stdlib'), source],
        work, name + '-convert', raw)
    run([xls / 'opt_main', raw], work, name + '-opt', optimized)
    run([xls / 'codegen_main', '--generator=combinational', '--use_system_verilog=false',
         '--module_name=' + name, optimized], work, name + '-codegen', rtl)
    return rtl


def compare(work: Path, xls: Path, flat: Path, separate: Path) -> None:
    """Require one reusable leaf, exact pin agreement and a visible lost-stall counterexample."""
    plain, modular = stream_rtl(flat), stream_rtl(separate)
    require(len(modular) == len(plain) + 1, 'expected a single additional actor definition')
    require(digest(flat / 'actors/actor_0.x') == digest(separate / 'actors/actor_0.x'),
            'different actor definitions')
    leaf, = [path for path in modular if path.name == 'owner.v']
    # Arbitration must not instantiate a second tick, even before cleanup.
    run(['yosys', '-p', 'hierarchy -check -top domain_stream; '
         'select -assert-count 2 t:owner_actor_0; proc; opt_clean; '
         'select -assert-count 2 t:owner_actor_0; flatten; opt; check -assert; scc -expect 0',
         *modular], work, 'structure')
    # Exercise the actual leaf, including the packing chosen at its call site.
    gold = receiver(work, xls, flat, 'gold')
    gate = receiver(work, xls, separate, 'gate')
    run(['yosys', '-p', 'hierarchy -check; proc; miter -equiv -flatten gold gate compare; '
         'hierarchy -check -top compare; opt; check -assert; '
         'sat -verify -prove trigger 0 -set-def-inputs -show-inputs',
         gold, gate, leaf], work, 'receiver-miter')
    reference = simulate(work, 'flat', plain)
    actual = simulate(work, 'separate', modular)
    for left, right in zip_longest(reference, actual):
        assert left == right, (left, right)
    clocks = score(reference)
    negative = trace(work, 'separate', ignore_stalls=True)
    # The first mismatch must be an observed pin on a stalled run with identical stimulus.
    before, after = next(((a, b) for a, b in zip(reference, negative) if a != b), ('', ''))
    assert before.startswith('C 1 ') and before.rsplit(' ', 1)[0] == after.rsplit(' ', 1)[0], (before, after)
    print(f'Matched {clocks} clocks across 10 histories. Ignoring output stalls diverged as expected.')


def main() -> None:
    """Accept the XLS tool directory and both compiled releases. Optionally retain logs."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('xls', type=Path)
    parser.add_argument('flat', type=Path)
    parser.add_argument('separate', type=Path)
    parser.add_argument('--work', type=Path, help='fresh directory for Icarus executables and traces')
    args = parser.parse_args()
    require(__debug__, 'the stream scoreboard requires Python assertions')
    if args.work:
        args.work.mkdir(parents=True)
        compare(args.work.resolve(), args.xls, args.flat.resolve(), args.separate.resolve())
    else:
        with TemporaryDirectory() as work:
            compare(Path(work), args.xls, args.flat.resolve(), args.separate.resolve())


if __name__ == '__main__':
    main()
