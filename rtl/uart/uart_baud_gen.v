`timescale 1ns/1ps
// =============================================================================
// Module : uart_baud_gen
// Purpose: Programmable 16x oversampling baud-rate tick generator. Generates a
//          single-clock synchronous enable pulse (tick_16x) without derived or
//          gated clocks. baud = f_clk / (16 * (baud_div + 1)).
// Requirements: REQ-UART-001
// Compatible: Verilog-2001 / Vivado / ModelSim / Icarus Verilog
// =============================================================================
module uart_baud_gen (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire [15:0] baud_div,
    output reg         tick_16x
);
    reg [15:0] cnt;
    reg [15:0] last_div;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt      <= 16'd0;
            last_div <= 16'd0;
            tick_16x <= 1'b0;
        end else if (!en) begin
            cnt      <= 16'd0;
            last_div <= baud_div;
            tick_16x <= 1'b0;
        end else if (baud_div != last_div) begin
            cnt      <= 16'd0;
            last_div <= baud_div;
            tick_16x <= 1'b0;
        end else if (cnt >= baud_div) begin
            cnt      <= 16'd0;
            tick_16x <= 1'b1;
        end else begin
            cnt      <= cnt + 16'd1;
            tick_16x <= 1'b0;
        end
    end

endmodule
