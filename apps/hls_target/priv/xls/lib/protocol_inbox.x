// Cross-sender selection only: each request already names its pair's oldest eligible head.

// Addressed framed traffic keeps its arrival order while a receiver is busy.
// The prefix before deferred has already postponed in the current phase.
pub struct PointQueue<WIDTH: u32, DEPTH: u32> {
  frames: bits[WIDTH][DEPTH], count: u8, deferred: u8
}

// Retire only a committed consume. A phase boundary wakes the entire surviving
// prefix. Concurrent admission always appends after the surviving messages.
pub fn point_step<WIDTH: u32, DEPTH: u32>(
    q: PointQueue<WIDTH,DEPTH>, append: bool, frame: bits[WIDTH],
    take: bool, postpone: bool, wake: bool) -> PointQueue<WIDTH,DEPTH> {
  const_assert!(DEPTH > u32:0 && DEPTH <= u32:255);
  let count = q.count - (take as u8);
  let frames = unroll_for! (i, slots): (u32, bits[WIDTH][DEPTH]) in u32:0..DEPTH {
    let shift = take && i >= q.deferred as u32 && i + u32:1 < DEPTH;
    let value = if append && i == count as u32 { frame }
      else if shift { q.frames[i + u32:1] } else { q.frames[i] };
    update(slots, i, value)
  }(q.frames);
  PointQueue { frames, count: count + append as u8,
    deferred: if wake { u8:0 } else { q.deferred + postpone as u8 } }
}

// A zero mask means no request; index is otherwise the chosen physical slot.
pub struct Selection<N: u32> { mask: bits[N], index: u32 }

// Requires cursor < N. Scan once, wrapping at N; advance only on acceptance.
// Fairness is bounded in accepted competing grants, not clocks or source progress.
pub fn select<N: u32>(requests: bits[N], cursor: u32) -> Selection<N> {
  const_assert!(N > u32:0 && N <= u32:256);
  unroll_for! (offset, chosen): (u32, Selection<N>) in u32:0..N {
    let sum = cursor + offset;
    let index = if sum >= N { sum - N } else { sum };
    let mask = bits[N]:1 << index;
    if chosen.mask == bits[N]:0 && (requests & mask) != bits[N]:0 {
      Selection { mask, index }
    } else { chosen }
  }(zero!<Selection<N>>())
}
