// Sampled digital behavior only. Yosys async2sync models reset at clock steps.
module serial_frontends(input wire clk, rst_n, input wire [1:0] din);
    wire release2, busy2, release3, busy3, sync2;
    wire [1:0] sync3;
    do254_rst_sync rst2(clk, rst_n, release2, busy2);
    do254_rst_sync #(.STAGES(3)) rst3(clk, rst_n, release3, busy3);
    do254_sync_ff ff2(clk, rst_n, din[0], sync2);
    do254_sync_ff #(.STAGES(3), .WIDTH(2), .RESET_VAL(1)) ff3(clk, rst_n, din, sync3);

    // Only the first sample is constrained. Further resets and all data are free.
    initial assume (!rst_n);
    reg [1:0] age;
    reg [1:0] d1, d2, d3;
    always @(posedge clk) begin
        if (!rst_n) begin
            age <= 0;
            d1 <= 0;
            d2 <= 0;
            d3 <= 0;
        end else begin
            if (age < 3) age <= age + 1;
            d1 <= din;
            d2 <= d1;
            d3 <= d2;
        end
    end
    always @* begin
        assert (release2 == (rst_n && age >= 2));
        assert (release3 == (rst_n && age == 3));
        assert (busy2 == !release2);
        assert (busy3 == !release3);
        assert (sync2 == (rst_n && age >= 2 && d2[0]));
        assert (sync3 == ((rst_n && age == 3) ? d3 : 2'b11));
    end

    filter_check #(.N(2), .R(0)) low_reset(clk, rst_n, din[0]);
    filter_check #(.N(3), .R(1)) high_reset(clk, rst_n, din[1]);
endmodule

module filter_check #(parameter N = 3, R = 1)(input wire clk, rst_n, din);
    wire dout;
    do254_glitch_filter #(.STAGES(N), .RESET_VAL(R)) dut(clk, rst_n, din, dout);

    // Independent run-length model. The DUT registers its decision on the
    // cycle *after* collecting N equal samples.
    reg last, expected;
    reg [$clog2(N+1)-1:0] run;
    always @(posedge clk) begin
        if (!rst_n) begin
            last <= R;
            expected <= R;
            run <= N;
        end else begin
            last <= din;
            if (din != last) run <= 1;
            else if (run < N) run <= run + 1;
            if (run == N) expected <= last;
        end
    end
    always @* assert (dout == (rst_n ? expected : R));
endmodule
