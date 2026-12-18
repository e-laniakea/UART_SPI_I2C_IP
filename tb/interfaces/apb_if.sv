`timescale 1ns/1ps
// =============================================================================
// Interface: apb_if
// Purpose  : AMBA APB3 interface with built-in protocol SVA assertions.
// =============================================================================
interface apb_if (input logic clk);
    logic        rst_n;
    logic        psel;
    logic        penable;
    logic        pwrite;
    logic [11:0] paddr;
    logic [31:0] pwdata;
    logic [31:0] prdata;
    logic        pready;
    logic        pslverr;
    logic [4:0]  irq_vec;
    logic        irq_any;

    // SVA 1: PENABLE can only be high when PSEL is high
    property p_penable_implies_psel;
        @(posedge clk) disable iff (!rst_n)
        penable |-> psel;
    endproperty
    ast_penable_psel: assert property (p_penable_implies_psel)
        else $error("APB SVA: PENABLE asserted without PSEL");

    // SVA 2: During wait states (PSEL && PENABLE && !PREADY), control/addr/wdata stay stable
    property p_wait_stable;
        @(posedge clk) disable iff (!rst_n)
        (psel && penable && !pready) |=> (psel && penable && $stable(pwrite) && $stable(paddr) && (!pwrite || $stable(pwdata)));
    endproperty
    ast_wait_stable: assert property (p_wait_stable)
        else $error("APB SVA: signals changed during PREADY=0 wait state");

    // SVA 3: SETUP phase (PSEL && !PENABLE) transitions to ACCESS (PSEL && PENABLE) with stable signals
    property p_setup_to_access;
        @(posedge clk) disable iff (!rst_n)
        (psel && !penable) |=> (psel && penable && $stable(pwrite) && $stable(paddr) && (!pwrite || $stable(pwdata)));
    endproperty
    ast_setup_access: assert property (p_setup_to_access)
        else $error("APB SVA: SETUP phase did not cleanly advance to ACCESS");

    // SVA 4: No X/Z on control outputs during active ACCESS completion
    property p_no_x_resp;
        @(posedge clk) disable iff (!rst_n)
        (psel && penable && pready) |-> (!$isunknown(pslverr) && (pwrite || !$isunknown(prdata)));
    endproperty
    ast_no_x_resp: assert property (p_no_x_resp)
        else $error("APB SVA: X/Z detected on prdata/pslverr at ACCESS completion");

    // SVA 5: irq_any must always equal |irq_vec
    property p_irq_any_eq;
        @(posedge clk) disable iff (!rst_n)
        irq_any === (|irq_vec);
    endproperty
    ast_irq_any: assert property (p_irq_any_eq)
        else $error("APB SVA: irq_any != |irq_vec");

endinterface
