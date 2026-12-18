import domain_stream as stream;
import domain_codes;

// Start through the public session and management words; no actor state is preloaded.
pub fn activate() -> stream::State {
  let reset = stream::tick(zero!<stream::State>(), stream::Inputs {
    reset:true, ..zero!<stream::Inputs>() }).state;
  let bound = stream::tick(reset, stream::Inputs {
    transport_reset:true, transport_session:u64:1, ..zero!<stream::Inputs>() }).state;
  let words = u32[13]:[0, 0x0100000b, 1, 0, 1, domain_codes::OPERATION_ACTIVATE as u32,
                       0, 0, 1, 0, 1, 0, 0];
  let started = for (i, s): (u32, stream::State) in u32:0..u32:48 {
    let step = stream::tick(s, stream::Inputs {
      management_valid:i < u32:13, management_word:words[i % u32:13],
      management_last:i == u32:12, management_output_ready:true, ..zero!<stream::Inputs>() });
    assert_eq(i >= u32:13 || step.output.management_ready, true);
    step.state
  }(bound);
  assert_eq(started.core.control.data.lifecycle.phase, domain_codes::PHASE_READY);
  started
}
