import network;
import transport;

// Each receiver-side capture is free, pending or leased for its final read.
fn owners(pair: transport::L1) -> u6 {
  pair.capture_2.owner ++ pair.capture_1.owner ++ pair.capture_0.owner
}

// Two ordinary feedback producers publish three batches each. A continuously
// offered host stream shares their sink while its external results stall.
#[test]
fn competing_heads() {
  for (cycle, (s, sent)): (u32, (network::State, u32)) in u32:0..u32:256 {
    let ready = cycle > u32:14 && cycle % u32:5 != u32:0;
    let value = u32:1 + sent % u32:7;
    let io = network::Inputs {
      reset: cycle == u32:0,
      ingress_valid: sent < u32:16,
      ingress_data: bits[66]:0 ++ u32:0x01000003 ++ u64:0 ++ value,
      boundary_0_1_ready: true, boundary_1_1_ready: true, boundary_2_2_ready: ready,
    };
    let tick = network::tick(s, io);
    let output = tick.output;
    assert_eq(output.ingress_fault || output.actor_0_fault || output.actor_1_fault || output.actor_2_fault, false);
    assert_eq(output.actor_0_failure | output.actor_1_failure | output.actor_2_failure, u16:0);
    let push = io.ingress_valid && output.ingress_ready;
    let available = s.transport.link_1.order.pending ++ s.transport.link_0.order.pending;
    let old = s.actor_2;
    let following = tick.state.actor_2;
    let captures = owners(s.transport.link_1) ++ owners(s.transport.link_0);
    trace_fmt!("INBOX {:x} {:x} {:x} {:x} {:x} {:x} {:x} {:x} {:x} {:x} {:x} {:x} {:x}",
      cycle, push, s.ingress.pending, available, captures, old.held, old.postponed, old.cursor,
      following.held, following.released, output.boundary_2_2_valid, ready, output.boundary_2_2_data);
    (tick.state, sent + push as u32)
  }((zero!<network::State>(), u32:0));
}
