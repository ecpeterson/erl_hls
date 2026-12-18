// A single outstanding check over a frozen set of local ports. Each port
// supplies at most one reply for the key, or a loss indication after isolation.
// A failed result can be published before the other ports drain. Reuse waits
// for both drainage and result acceptance. The caller orders the marker and
// provides an independent path for release, isolation and reset.

pub const ACCEPTED = u2:0;
pub const REFUSED = u2:1;
pub const LOST = u2:2;

// One reply, independent of bank size. Site and reason are meaningful on failure.
pub struct Result { key: u8, kind: u2, site: u8, reason: u8 }

// One bit per physical return path. Announced stays high after an early answer.
pub struct State<N: u32> {
  owed: bits[N],
  announced: bool,
  valid: bool,
  result: Result,
}

// A reply is a transfer, not a persistent offer. Lost ports must be purged
// before reuse. A code of zero signifies acceptance.
pub struct Returns<N: u32> {
  valid: bits[N],
  lost: bits[N],
  keys: u8[N],
  reasons: u8[N],
}

// A full result register prevents opening another check, even on its drain edge.
pub fn ready<N: u32>(s: State<N>) -> bool {
  !s.valid && !or_reduce(s.owed)
}

// Call only on admission with ready(s). Empty selections succeed immediately.
pub fn open<N: u32>(members: bits[N], key: u8) -> State<N> {
  const_assert!(N > u32:0 && N <= u32:256);
  let empty = !or_reduce(members);
  State<N> { owed: members, announced: empty, valid: empty,
    result: Result { key, ..zero!<Result>() } }
}

// Grant a terminal result once while draining all matching transfers. Failure
// must be drawn from the owed ports and included among the transfers.
pub fn progress<N: u32>(owed: bits[N], announced: bool, transfers: bits[N], failed: bool) -> (bits[N], bool) {
  let remaining = owed & !transfers;
  (remaining, !announced && or_reduce(owed) && (!or_reduce(remaining) || failed))
}

// Fold one cycle. Loss takes precedence over a simultaneous reply. A consumed
// duplicate or mismatched key cannot stand in for a missing port.
pub fn tick<N: u32>(s: State<N>, replies: Returns<N>, result_ready: bool) -> State<N> {
  let (arrived, refused) = for (i, masks): (u32, (bits[N], bits[N])) in u32:0..N {
    let current = replies.valid[i+:bool] && replies.keys[i] == s.result.key;
    let lane = (current as bits[N]) << i;
    (masks.0 | lane, masks.1 | if replies.reasons[i] != u8:0 { lane } else { bits[N]:0 })
  }((bits[N]:0, bits[N]:0));
  let lost = s.owed & replies.lost;
  let failed = if or_reduce(lost) { lost } else { s.owed & refused };
  let (remaining, finish) = progress(s.owed, s.announced, arrived | lost, or_reduce(failed));
  let site = if or_reduce(failed) { ctz(failed) as u8 } else { u8:0 };
  let result = Result {
    key: s.result.key,
    kind: if or_reduce(lost) { LOST } else if or_reduce(failed) { REFUSED } else { ACCEPTED },
    site,
    reason: if or_reduce(failed) && !or_reduce(lost) { replies.reasons[site] } else { u8:0 },
  };
  State<N> {
    owed: remaining, announced: s.announced || finish,
    valid: (s.valid && !result_ready) || finish,
    result: if finish { result } else { s.result },
  }
}

// Repeated replies cannot cover a missing port, even after a key change.
#[test]
fn membership_test() {
  let left = Returns<u32:3> { valid: u3:3, keys: [u8:7, u8:6, u8:7], ..zero!<Returns<u32:3>>() };
  let waiting = tick(open(u3:3, u8:7), left, true);
  assert_eq(waiting.owed, u3:2);
  assert_eq(tick(waiting, left, false), waiting);
  let complete = tick(waiting, Returns<u32:3> { keys: [u8:7, ...], ..left }, true);
  assert_eq(complete.valid && complete.result.kind == ACCEPTED && !ready(complete), true);
  assert_eq(ready(tick(complete, left, true)), true);
  assert_eq(open(u3:0, u8:9).valid, true);
}

// One terminal result survives pressure. Releasing that result cannot reuse
// a port whose earlier reply is still in flight.
#[test]
fn early_failure_test() {
  let r = Returns<u32:3> { valid: u3:2, keys: [u8:1, ...], reasons: [u8:0,u8:5,u8:0], lost: u3:0 };
  let failed = tick(open(u3:7, u8:1), r, true);
  assert_eq(failed.result, Result { key: u8:1, kind: REFUSED, site: u8:1, reason: u8:5 });
  let held = tick(failed, Returns<u32:3>{ lost: u3:1, ..r }, false);
  assert_eq(held.result, failed.result);
  assert_eq(held.valid && held.owed == u3:4, true);
  let draining = tick(held, r, true);
  assert_eq(!ready(draining) && !draining.valid, true);
  assert_eq(ready(tick(draining, Returns<u32:3>{ valid: u3:4, ..r }, false)), true);
  let lost = tick(open(u3:2, u8:1), Returns<u32:3>{ lost: u3:2, ..r }, false);
  assert_eq(lost.valid && lost.result.kind == LOST, true);
}

// Overlapping batches of successful transfers must have the same effect as
// their union, even for holes and an empty obligation. Keep the answer held.
#[test]
fn union_test() {
  for (i, _): (u32, ()) in u32:0..u32:512 {
    let initial = open(i[0+:u3], u8:0);
    let a = Returns<u32:3> { valid: i[3+:u3], ..zero!<Returns<u32:3>>() };
    let b = Returns<u32:3> { valid: i[6+:u3], ..a };
    let together = Returns<u32:3> { valid: a.valid | b.valid, ..a };
    let separate = tick(tick(initial, a, false), b, false);
    assert_eq(separate, tick(initial, together, false));
    assert_eq(separate.owed, initial.owed & !together.valid);
    assert_eq(separate.valid, separate.owed == u3:0);
  }(())
}
