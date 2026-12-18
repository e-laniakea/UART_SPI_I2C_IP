// =============================================================================
// File    : synth_attrs.vh
// Purpose : Portable Vivado synthesis attributes for CDC, safe FSM, and RAM.
//           - Default build: allows Vivado optimal FSM encoding with safe
//             recovery to default_state.
//           - `SERIAL_SAFE_FSM build: preserves distance-2 one-hot state FFs
//             for single-event upset (SEU) detection & 1-cycle recovery.
// Standard: IEEE 1364-2001 (Verilog-2001)
// =============================================================================
`ifndef SYNTH_ATTRS_VH
`define SYNTH_ATTRS_VH

`define ATTR_ASYNC_REG (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *)
`define ATTR_RAM_DIST  (* ram_style = "distributed" *)

`ifdef SERIAL_SAFE_FSM
    `define ATTR_FSM_SAFE (* fsm_encoding = "none", keep = "true", dont_touch = "yes" *)
`else
    `define ATTR_FSM_SAFE (* fsm_safe_state = "default_state" *)
`endif

`endif
