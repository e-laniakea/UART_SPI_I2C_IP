`timescale 1ns/1ps
// =============================================================================
// Interface: i2c_if
// Purpose  : True open-drain wired-AND I2C bus interface for BOTH DUT Master
//            bus (with independent Slave + Peer-Master VIP pull-downs) and
//            DUT Slave bus (with independent Master VIP pull-downs), plus
//            live physical I2C timing monitor (tHD;STA, tLOW, tHIGH, tSU;STO).
// =============================================================================
interface i2c_if (input logic clk);
    // ---- Bus M: DUT I2C Master <-> External Slave VIP & Peer Master VIP ----
    logic m_dut_scl_o, m_dut_scl_oe_n;
    logic m_dut_sda_o, m_dut_sda_oe_n;

    logic m_slv_scl_drv_low; // 1 = external slave stretches SCL low
    logic m_slv_sda_drv_low; // 1 = external slave drives SDA low (ACK / data / stuck)
    logic m_peer_scl_drv_low;// 1 = peer master drives SCL low
    logic m_peer_sda_drv_low;// 1 = peer master drives SDA low

    wire m_scl_bus = !((!m_dut_scl_oe_n && !m_dut_scl_o) || m_slv_scl_drv_low || m_peer_scl_drv_low);
    wire m_sda_bus = !((!m_dut_sda_oe_n && !m_dut_sda_o) || m_slv_sda_drv_low || m_peer_sda_drv_low);

    // ---- Bus S: External Master VIP <-> DUT I2C Slave ----
    logic s_dut_scl_o, s_dut_scl_oe_n;
    logic s_dut_sda_o, s_dut_sda_oe_n;

    logic s_mst_scl_drv_low; // 1 = external master drives SCL low
    logic s_mst_sda_drv_low; // 1 = external master drives SDA low

    wire s_scl_bus = !((!s_dut_scl_oe_n && !s_dut_scl_o) || s_mst_scl_drv_low);
    wire s_sda_bus = !((!s_dut_sda_oe_n && !s_dut_sda_o) || s_mst_sda_drv_low);

    // ---- Live Physical I2C Timing Checker on Bus M (configurable per speed) ----
    bit     chk_en = 1'b0;
    realtime min_t_hd_sta_ns = 0.0;
    realtime min_t_low_ns    = 0.0;
    realtime min_t_high_ns   = 0.0;
    realtime min_t_su_sto_ns = 0.0;
    realtime min_t_buf_ns    = 0.0;

    realtime t_start_fall = 0.0;
    realtime t_scl_fall   = 0.0;
    realtime t_scl_rise   = 0.0;
    realtime t_stop_rise  = 0.0;
    bit      in_start_hd  = 1'b0;
    bit      seen_scl_fall = 1'b0;
    bit      seen_scl_rise = 1'b0;
    bit      seen_stop     = 1'b0;
    int      timing_violations = 0;

    function void reset_timing_chk();
        in_start_hd   = 1'b0;
        seen_scl_fall = 1'b0;
        seen_scl_rise = 1'b0;
        seen_stop     = 1'b0;
    endfunction

    always @(negedge m_sda_bus) begin
        if (chk_en && (m_scl_bus === 1'b1)) begin
            // START or ReSTART detected
            if (seen_stop && (min_t_buf_ns > 0.0)) begin
                automatic realtime dt_buf = $realtime - t_stop_rise;
                if (dt_buf + 0.01 < min_t_buf_ns) begin
                    $error("I2C TIMING: tBUF violation %.1f ns < %.1f ns", dt_buf, min_t_buf_ns);
                    timing_violations++;
                end
            end
            t_start_fall = $realtime;
            in_start_hd  = 1'b1;
            seen_stop    = 1'b0;
        end
    end

    always @(posedge m_sda_bus) begin
        if (chk_en && (m_scl_bus === 1'b1)) begin
            // STOP detected
            if (seen_scl_rise && (min_t_su_sto_ns > 0.0)) begin
                automatic realtime dt_sto = $realtime - t_scl_rise;
                if (dt_sto + 0.01 < min_t_su_sto_ns) begin
                    $error("I2C TIMING: tSU;STO violation %.1f ns < %.1f ns", dt_sto, min_t_su_sto_ns);
                    timing_violations++;
                end
            end
            t_stop_rise   = $realtime;
            seen_stop     = 1'b1;
            in_start_hd   = 1'b0;
            seen_scl_fall = 1'b0;
            seen_scl_rise = 1'b0;
        end
    end

    always @(negedge m_scl_bus) begin
        if (chk_en) begin
            if (in_start_hd && (min_t_hd_sta_ns > 0.0)) begin
                automatic realtime dt_hd = $realtime - t_start_fall;
                if (dt_hd + 0.01 < min_t_hd_sta_ns) begin
                    $error("I2C TIMING: tHD;STA violation %.1f ns < %.1f ns", dt_hd, min_t_hd_sta_ns);
                    timing_violations++;
                end
                in_start_hd = 1'b0;
            end else if (seen_scl_rise && (min_t_high_ns > 0.0)) begin
                automatic realtime dt_hi = $realtime - t_scl_rise;
                if (dt_hi + 0.01 < min_t_high_ns) begin
                    $error("I2C TIMING: tHIGH violation %.1f ns < %.1f ns", dt_hi, min_t_high_ns);
                    timing_violations++;
                end
            end
            t_scl_fall    = $realtime;
            seen_scl_fall = 1'b1;
        end
    end

    always @(posedge m_scl_bus) begin
        if (chk_en) begin
            if (seen_scl_fall && (min_t_low_ns > 0.0)) begin
                automatic realtime dt_lo = $realtime - t_scl_fall;
                if (dt_lo + 0.01 < min_t_low_ns) begin
                    $error("I2C TIMING: tLOW violation %.1f ns < %.1f ns", dt_lo, min_t_low_ns);
                    timing_violations++;
                end
            end
            t_scl_rise    = $realtime;
            seen_scl_rise = 1'b1;
        end
    end

endinterface
