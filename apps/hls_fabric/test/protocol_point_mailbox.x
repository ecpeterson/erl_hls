import axis;
import receiver_0 as receiver;

// Drive the generated ingress test actor with real WORK frames. Its peer ACK
// stays absent until the test has filled all eight declared mailbox slots.
fn input(valid: bool, n: u32, ack: bool) -> receiver::LocalInboxInputs {
  receiver::LocalInboxInputs { host_valid: valid,
    host_frame: axis::bits_from_frame(axis::pack(u8:4, n)), output_ready: true,
    link_2_selected: ack, link_2_available: ack, ..zero!<receiver::LocalInboxInputs>() }
}

#[test]
fn bounded_point_mailbox_test() {
  let idle = for (_, s): (u32, receiver::LocalInboxState) in u32:0..u32:20 {
    receiver::local_inbox_batch_point_tick(s, input(false, u32:0, false), false).state
  }(receiver::local_inbox_initial());
  let full = for (i, s): (u32, receiver::LocalInboxState) in u32:0..u32:8 {
    let tick = receiver::local_inbox_batch_point_tick(s, input(true, i, false), true);
    assert_eq(tick.output.take & u3:4, u3:4);
    tick.state
  }(idle);
  let blocked = for (_, s): (u32, receiver::LocalInboxState) in u32:0..u32:30 {
    let tick = receiver::local_inbox_batch_point_tick(s, input(true, u32:6, false), true);
    assert_eq(tick.output.take & u3:4, u3:0);
    tick.state
  }(full);
  assert_eq(blocked.points.count, u8:8);
  assert_eq(blocked.points.deferred, u8:8);
  // The independent receiver still accepts. A raw rectangle at the blocked
  // receiver must wait for its source disposition after earlier points.
  let other = receiver::local_inbox_batch_point_tick(idle, input(true, u32:1, false), true);
  assert_eq(other.output.take & u3:4, u3:4);
  let fence = receiver::local_inbox_batch_point_tick(blocked, input(true, u32:2, false), false);
  assert_eq(fence.output.take & u3:4, u3:0);
  let (done, receipts, sent_ack, seen, sums) = for (_, acc):
      (u32, (receiver::LocalInboxState, u8, bool, u8, u32[10])) in u32:0..u32:150 {
    let (s, receipts, sent_ack, seen, sums) = acc;
    let old = receiver::local_inbox_batch(s, false);
    let effect = receiver::local_effect(old.layout, old.payload, u8:0);
    let frame = axis::frame_from_bits(effect.frame);
    let sample = old.valid && frame.header.op == u8:7;
    let tick = receiver::local_inbox_batch_point_tick(s, input(receipts == u8:0, u32:2, !sent_ack), false);
    (tick.state, receipts + ((tick.output.take & u3:4) != u3:0) as u8,
     sent_ack || (tick.output.take & u3:1) != u3:0, seen + sample as u8,
     if sample { update(sums, seen, frame.payload as u32) } else { sums })
  }((fence.state, u8:0, false, u8:0, zero!<u32[10]>()));
  assert_eq((done.points.count, receipts, sent_ack, seen), (u8:0, u8:1, true, u8:10));
  assert_eq(sums, u32[10]:[0,0,1,3,6,10,15,21,28,30]);
  let reset = receiver::local_inbox_batch_point_tick(blocked, receiver::LocalInboxInputs {
    reset: true, ..input(true,u32:2,false) }, true);
  assert_eq(reset.state, receiver::local_inbox_initial());
  assert_eq(reset.output.take, u3:0);
}
