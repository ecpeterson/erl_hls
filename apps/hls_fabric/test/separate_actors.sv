// Replay rectangle_ingress_progress.x.in through the sampled domain clock.
// Each case starts a new session, including after a blocked broadcast.
module separate_actors;
    reg clk = 0, reset, bind_session;
    reg [31:0] management_word, application_word;
    reg management_valid, management_last, management_ready;
    reg application_valid, application_last, application_ready;
    wire [135:0] drive = {reset, bind_session, 63'b0, bind_session,
        management_word, management_valid, management_last, management_ready,
        application_word, application_valid, application_last, application_ready};
    wire [135:0] observations;
    wire ready, valid;
    // Negative control drops backpressure at the DUT, keeping the offered trace unchanged.
    wire ignore_stalls = $test$plusargs("ignore_stalls");
    domain_stream_core dut(.clk(clk), .reset(reset),
        ._commands({drive[135:1], application_ready | ignore_stalls}),
        ._commands_vld(1'b1), ._commands_rdy(ready),
        ._observations(observations), ._observations_vld(valid), ._observations_rdy(1'b1));

    wire m_ready, m_valid, m_last, a_ready, a_valid, a_last, fault, attached;
    wire [31:0] m_word, a_word;
    wire [63:0] session;
    assign {m_ready, m_word, m_valid, m_last, a_ready, a_word, a_valid, a_last,
            fault, session, attached} = observations;

    integer stall, scenario, cycle, request, position, i;
    reg accepted, peer, ordered, consumed, gate;
    reg [31:0] activate [0:12], packet [0:13];

    // Sample before the rising edge. Hold the same request beat until accepted.
    task tick;
        begin
            #4;
            if (!reset) begin
                if (ready !== 1 || valid !== 1 || fault !== 0 || ^observations === 1'bx)
                    $fatal(1, "bad sampled clock %h", observations);
                if (management_valid && !m_ready) $fatal(1, "activation stalled");
                $display("C %0d %0d %0d %h %h", stall, scenario, cycle, drive, observations);
                if (management_ready && m_valid) $display("M %0d %h %b", cycle, m_word, m_last);
                if (application_ready && a_valid) $display("O %0d %h %b", cycle, a_word, a_last);
                if (application_valid && a_ready && application_last) $display("I %0d", request);
            end
            accepted = application_valid && a_ready;
            #1 clk = 1;
            #5 clk = 0;
        end
    endtask

    initial begin
        // The 13-word lifecycle operation matches domain_test::activate.
        for (i = 0; i < 13; i = i + 1) activate[i] = 0;
        activate[1] = 32'h0100000b;
        activate[2] = 1; activate[4] = 1; activate[5] = 1;
        activate[8] = 1; activate[10] = 1;
        for (stall = 0; stall <= 1; stall = stall + 1)
        for (scenario = 0; scenario < 5; scenario = scenario + 1) begin
            {management_valid, management_last, management_ready, management_word} = 0;
            {application_valid, application_last, application_ready, application_word} = 0;
            reset = 1; bind_session = 0; tick;
            reset = 0; bind_session = 1; cycle = -49; tick;
            bind_session = 0; management_ready = 1;
            for (i = 0; i < 48; i = i + 1) begin
                cycle = i - 48;
                management_valid = i < 13;
                management_last = i == 12;
                management_word = activate[i % 13];
                tick;
            end
            management_word = 0;
            peer = scenario == 2 || scenario == 3;
            consumed = scenario == 1 || scenario == 3;
            ordered = scenario == 4;
            request = 1; position = 0;
            for (cycle = 0; cycle < (stall ? 230 : 160); cycle = cycle + 1) begin
                // Open one or both actors, broadcast work, then release or send more work.
                gate = request == 1 || (!peer && !ordered && request == 3);
                packet[0] = 1; packet[1] = 32'h0200000c;
                packet[2] = 1; packet[3] = 0; packet[4] = 1;
                packet[5] = 0; packet[6] = 0; packet[7] = request;
                packet[8] = request == 2 && consumed ? 3 : 2;
                packet[9] = 255; packet[10] = gate && request == 3;
                packet[11] = request == 1 ? ordered : 1;
                packet[12] = gate ? 32'h04000001 : 32'h03000001;
                packet[13] = gate ? (request == 1 && peer) : (request == 2 ? 5 : 7);
                application_valid = request <= 3;
                application_last = position == 13;
                application_word = packet[position];
                application_ready = !stall || cycle % 7 > 1;
                management_ready = !stall || cycle % 5 != 0;
                tick;
                if (accepted) begin
                    if (application_last) request = request + 1;
                    position = application_last ? 0 : position + 1;
                end
            end
        end
        $finish;
    end
endmodule
