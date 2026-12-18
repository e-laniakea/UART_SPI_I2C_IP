`timescale 1ns/1ps
// =============================================================================
// Interface: seu_if
// Purpose  : Clean UVM-to-tb_top handshake interface for injecting single-event
//            upsets (SEU) into all 6 distance-2 one-hot FSM state registers
//            without embedding hierarchical DUT paths inside UVM packages.
//   fsm_id:
//     0 = uart_tx (6-bit)      1 = uart_rx (6-bit)
//     2 = spi_master (5-bit)   3 = spi_slave (2-bit)
//     4 = i2c_master (12-bit)  5 = i2c_slave (7-bit)
// =============================================================================
interface seu_if (input logic clk);
    logic        req;
    logic        ack;
    logic [2:0]  fsm_id;
    logic [11:0] inject_vec;
    logic [11:0] obs_state;

    // Sample current FSM state (combinational mirror driven by tb_top)
    task automatic read_state(input logic [2:0] id, output logic [11:0] st);
        fsm_id = id;
        #1;
        st = obs_state;
    endtask

    // Force illegal state for 1 rising edge, release, and return post-edge state
    task automatic inject_once(
        input  logic [2:0]  id,
        input  logic [11:0] vec,
        output logic [11:0] post_st
    );
        @(negedge clk);
        fsm_id     = id;
        inject_vec = vec;
        req        = 1'b1;
        @(posedge ack);
        req        = 1'b0;
        @(negedge ack);
        #1;
        post_st    = obs_state;
        // Allow 1 clock for registered fsm_err_p pulse to latch into apb_reg_if.evt_stat[8]
        @(posedge clk);
    endtask
endinterface
