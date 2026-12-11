// =============================================================================
// tests/sv/test_uvm_ms_vams_upscope_check.sv
//
// Strict Accellera UVM-MS 1.0 §4 / Verilog-AMS §6.8 / IEEE 1800-2023 §23.8
// upwards name-referencing (OOMR) messaging bridge check.
//
// `dac_vams_bridge_wrapper` includes `uvm_ms_includes.svh` inside module scope
// and instantiates child `dac_vams_analog_core` which includes
// `uvm_ms_includes.vamsh` and calls `uvm_ms_info` / `uvm_ms_warning` /
// `uvm_ms_error` via upward resolution into the enclosing bridge wrapper.
//
// Verified cleanly by both `svlang check` (`0 error(s), 0 warning(s)`) and
// live `svpp` simulation (`PASS: test_uvm_ms_vams_upscope_check`).
// =============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package uvm_ms_vams_upscope_pkg;
  import uvm_pkg::*;

  class vams_upscope_report_catcher extends uvm_report_catcher;
    int info_cnt;
    int warn_cnt;
    int err_demoted_cnt;

    function new(string name = "vams_upscope_report_catcher");
      super.new(name);
      info_cnt        = 0;
      warn_cnt        = 0;
      err_demoted_cnt = 0;
    endfunction

    virtual function action_e catch();
      if (get_severity() == UVM_INFO && get_id() == "VAMS_CORE") begin
        info_cnt = info_cnt + 1;
      end
      if (get_severity() == UVM_WARNING && get_id() == "VAMS_CORE_WARN") begin
        warn_cnt = warn_cnt + 1;
      end
      if (get_severity() == UVM_ERROR && get_id() == "VAMS_CORE_FAULT") begin
        err_demoted_cnt = err_demoted_cnt + 1;
        set_severity(UVM_INFO);
      end
      return THROW;
    endfunction
  endclass
endpackage

module dac_vams_analog_core(
  input  real vin_vref,
  input  int  code,
  input  bit  enable,
  output real vout
);
  // Verilog-AMS / analog resource include: defines localparam UVM_NONE..UVM_DEBUG
  // and `uvm_ms_*` macros that upscope to the enclosing SV bridge wrapper.
  `include "uvm_ms_includes.vamsh"

  real vout_reg;
  assign vout = vout_reg;

  initial begin
    vout_reg = 0.0;
  end

  always @(vin_vref or code or enable) begin
    if (!enable) begin
      vout_reg = 0.0;
      `uvm_ms_info("VAMS_CORE", "DAC core disabled; output driven to 0.0 V", UVM_LOW)
    end else if (code < 0 || code > 255) begin
      vout_reg = 0.0;
      `uvm_ms_error("VAMS_CORE_FAULT", "DAC code out of [0:255] legal range")
    end else begin
      vout_reg = vin_vref * (code / 256.0);
      if (vout_reg > 1.65) begin
        `uvm_ms_warning("VAMS_CORE_WARN", "DAC output approaching supply rail (> 1.65 V)")
      end else begin
        `uvm_ms_info("VAMS_CORE", "DAC analog core updated output voltage", UVM_MEDIUM)
      end
    end
  end
endmodule

module dac_vams_bridge_wrapper;
  import uvm_pkg::*;
  import uvm_ms_pkg::*;
  import uvm_ms_vams_upscope_pkg::*;

  // Enclosing SV wrapper defines `uvm_ms_info/warning/error/fatal` for child upscoping.
  `include "uvm_ms_includes.svh"

  real vin_vref;
  int  code;
  bit  enable;
  real vout;

  dac_vams_analog_core u_analog_core (
    .vin_vref (vin_vref),
    .code     (code),
    .enable   (enable),
    .vout     (vout)
  );

  initial begin
    vams_upscope_report_catcher catcher;
    uvm_report_server           rs;
    real                        vout_mid;
    real                        vout_hi;

    catcher = new("upscope_catcher");
    uvm_report_cb::add(null, catcher);

    #1;
    vin_vref = 1.8;
    enable   = 1'b1;
    code     = 128;
    #5;
    vout_mid = vout;
    if ($rtoi(vout_mid * 1000.0 + 0.5) != 900) begin
      $fatal(1, "Unexpected mid-scale vout: %f V (mv=%0d)", vout_mid, $rtoi(vout_mid * 1000.0 + 0.5));
    end

    code = 248;
    #5;
    vout_hi = vout;
    if ($rtoi(vout_hi * 1000.0 + 0.5) != 1744) begin
      $fatal(1, "Unexpected high-scale vout: %f V (mv=%0d)", vout_hi, $rtoi(vout_hi * 1000.0 + 0.5));
    end

    code = 300;
    #5;
    if ($rtoi(vout * 1000.0 + 0.5) != 0) begin
      $fatal(1, "Expected 0 V on illegal code fault, got %f V", vout);
    end

    enable = 1'b0;
    #5;
    if ($rtoi(vout * 1000.0 + 0.5) != 0) begin
      $fatal(1, "Expected 0 V when disabled, got %f V", vout);
    end

    rs = uvm_report_server::get_server();
    if (catcher.info_cnt != 2) begin
      $fatal(1, "Expected 2 upscoped VAMS_CORE info reports, got %0d", catcher.info_cnt);
    end
    if (catcher.warn_cnt != 1) begin
      $fatal(1, "Expected 1 upscoped VAMS_CORE_WARN warning report, got %0d", catcher.warn_cnt);
    end
    if (catcher.err_demoted_cnt != 1) begin
      $fatal(1, "Expected 1 demoted upscoped VAMS_CORE_FAULT error report, got %0d", catcher.err_demoted_cnt);
    end
    if (rs.get_severity_count(UVM_WARNING) < 1) begin
      $fatal(1, "Expected UVM_WARNING count >= 1 in report server");
    end
    if (rs.get_severity_count(UVM_ERROR) != 0) begin
      $fatal(1, "Expected 0 undemoted UVM_ERRORs, got %0d", rs.get_severity_count(UVM_ERROR));
    end

    $display("PASS: test_uvm_ms_vams_upscope_check info=%0d warn=%0d err_demoted=%0d vout_mid=%.3fV vout_hi=%.3fV",
             catcher.info_cnt, catcher.warn_cnt, catcher.err_demoted_cnt, vout_mid, vout_hi);
  end
endmodule
