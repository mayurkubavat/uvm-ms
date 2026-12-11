// =============================================================================
// tests/sv/test_uvm_ms_vams_bridge.sv
//
// End-to-end Accellera UVM-MS 1.0 SV <-> Verilog-AMS/RNM messaging & analog-
// control bridge simulation (`AMS1666_1-10`, M9 Corner Matrix
// `moc=uvm_ms_vams (3), coupling=sv_ams_cosim_or_bridge (3),
// analysis=transient_time_domain (0)`).
//
// Exercises:
//   1. Abstract `dac_ms_bridge_proxy extends uvm_ms_pkg::uvm_ms_proxy` in package
//      scope + concrete nested proxy class instantiated INSIDE `module dac_ms_bridge`
//      and published via `uvm_config_db`.
//   2. Bidirectional analog/RNM signal exchange between SV UVM driver/monitor
//      and `module dac_analog_rnm_core` (real-number Vref/Vout transfer with
//      enable, gain trim, and over-voltage / fault detection).
//   3. Full `uvm_ms_includes.vamsh` API (`UVM_NONE..UVM_DEBUG` localparams and
//      `uvm_ms_info`, `uvm_ms_warning`, `uvm_ms_error` macros) invoked inside
//      `dac_analog_rnm_core`, routed through `uvm_ms_includes.svh` into UVM 1.2
//      `uvm_report_server` + `uvm_report_catcher`.
//   4. Bridge callback notification (`dac_bridge_callback`) back to UVM monitor/
//      scoreboard and strict UVM phase synchronization across all phases.
// =============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package uvm_ms_vams_bridge_pkg;
  import uvm_pkg::*;
  import uvm_ms_pkg::*;

  // Callback interface registered by the UVM monitor to observe analog-core updates.
  virtual class dac_bridge_callback;
    pure virtual function void on_analog_sample(input int  code,
                                                input real vref,
                                                input real vout,
                                                input bit  enable,
                                                input bit  in_window,
                                                input int  sample_idx);
  endclass

  // Abstract UVM-MS proxy API between UVM components and the MS bridge module.
  virtual class dac_ms_bridge_proxy extends uvm_ms_proxy;
    function new(string name = "dac_ms_bridge_proxy");
      super.new(name);
    endfunction

    pure virtual function void set_callback(dac_bridge_callback cb);
    pure virtual function void push_stimulus(input int  code,
                                             input real vref,
                                             input real gain,
                                             input bit  enable);
    pure virtual function real get_vout();
    pure virtual function bit check_vout_window(input real lo_v, input real hi_v);
    pure virtual function int get_sample_count();
    pure virtual function void notify_monitor(input bit in_window);
  endclass

  // Report catcher auditing messages emitted from `dac_analog_rnm_core` via
  // `uvm_ms_includes.vamsh` and upward OOMR into `dac_ms_bridge`.
  class vams_bridge_report_catcher extends uvm_report_catcher;
    int core_info_cnt;
    int core_warn_cnt;
    int core_err_demoted_cnt;

    function new(string name = "vams_bridge_report_catcher");
      super.new(name);
      core_info_cnt        = 0;
      core_warn_cnt        = 0;
      core_err_demoted_cnt = 0;
    endfunction

    virtual function action_e catch();
      if (get_severity() == UVM_INFO && get_id() == "VAMS_RNM_CORE") begin
        core_info_cnt = core_info_cnt + 1;
      end
      if (get_severity() == UVM_WARNING && get_id() == "VAMS_RNM_OVP") begin
        core_warn_cnt = core_warn_cnt + 1;
      end
      if (get_severity() == UVM_ERROR && get_id() == "VAMS_RNM_FAULT") begin
        core_err_demoted_cnt = core_err_demoted_cnt + 1;
        set_severity(UVM_INFO);
      end
      return THROW;
    endfunction
  endclass

  // Concrete monitor callback forwarding bridge observations into scoreboard counters.
  class dac_scoreboard_cb extends dac_bridge_callback;
    int  total_samples;
    int  pass_samples;
    int  last_code;
    real last_vref;
    real last_vout;
    real max_vout;

    function new();
      total_samples = 0;
      pass_samples  = 0;
      last_code     = -1;
      last_vref     = 0.0;
      last_vout     = 0.0;
      max_vout      = 0.0;
    endfunction

    virtual function void on_analog_sample(input int  code,
                                           input real vref,
                                           input real vout,
                                           input bit  enable,
                                           input bit  in_window,
                                           input int  sample_idx);
      total_samples = total_samples + 1;
      last_code     = code;
      last_vref     = vref;
      last_vout     = vout;
      if (vout > max_vout) begin
        max_vout = vout;
      end
      if (in_window) begin
        pass_samples = pass_samples + 1;
      end
      if (sample_idx != total_samples) begin
        $fatal(1, "Callback sample_idx mismatch: got %0d expected %0d", sample_idx, total_samples);
      end
    endfunction
  endclass

  class dac_ms_driver extends uvm_component;
    `uvm_component_utils(dac_ms_driver)

    dac_ms_bridge_proxy proxy;

    function new(string name = "dac_ms_driver", uvm_component parent = null);
      super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(dac_ms_bridge_proxy)::get(this, "", "dac_bridge_proxy", proxy)) begin
        `uvm_fatal("BRIDGE_CFG", "Missing dac_ms_bridge_proxy in uvm_config_db")
      end
    endfunction

    virtual task drive_and_check(input int  code,
                                 input real vref,
                                 input real gain,
                                 input bit  enable,
                                 input real exp_lo_v,
                                 input real exp_hi_v);
      bit  ok;
      real measured_vout;
      int  measured_mv;
      proxy.push_stimulus(code, vref, gain, enable);
      #5;
      measured_vout = proxy.get_vout();
      measured_mv   = $rtoi(measured_vout * 1000.0 + 0.5);
      ok            = proxy.check_vout_window(exp_lo_v, exp_hi_v);
      proxy.notify_monitor(ok);
      if (!ok) begin
        $fatal(1, "Analog Vout=%f V (%0d mV) out of window [%f, %f] V for code=%0d vref=%f en=%0d",
               measured_vout, measured_mv, exp_lo_v, exp_hi_v, code, vref, enable);
      end
    endtask
  endclass

  class dac_ms_monitor extends uvm_component;
    `uvm_component_utils(dac_ms_monitor)

    dac_ms_bridge_proxy proxy;
    dac_scoreboard_cb   cb;

    function new(string name = "dac_ms_monitor", uvm_component parent = null);
      super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(dac_ms_bridge_proxy)::get(this, "", "dac_bridge_proxy", proxy)) begin
        `uvm_fatal("BRIDGE_CFG", "Missing dac_ms_bridge_proxy in monitor")
      end
      cb = new();
    endfunction

    virtual function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      proxy.set_callback(cb);
    endfunction
  endclass

  class dac_ms_bridge_env extends uvm_env;
    `uvm_component_utils(dac_ms_bridge_env)

    dac_ms_driver  drv;
    dac_ms_monitor mon;

    function new(string name = "dac_ms_bridge_env", uvm_component parent = null);
      super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      drv = dac_ms_driver::type_id::create("drv", this);
      mon = dac_ms_monitor::type_id::create("mon", this);
    endfunction
  endclass

  class uvm_ms_vams_bridge_test extends uvm_test;
    `uvm_component_utils(uvm_ms_vams_bridge_test)

    dac_ms_bridge_env          env;
    vams_bridge_report_catcher catcher;
    int                        phase_mask;

    function new(string name = "uvm_ms_vams_bridge_test", uvm_component parent = null);
      super.new(name, parent);
      phase_mask = 0;
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      phase_mask = phase_mask | (1 << 0);
      catcher = new("vams_catcher");
      uvm_report_cb::add(null, catcher);
      env = dac_ms_bridge_env::type_id::create("env", this);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      phase_mask = phase_mask | (1 << 1);
    endfunction

    virtual task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      phase_mask = phase_mask | (1 << 2);

      // 1. Disabled state: Vout == 0.0 V (emits VAMS_RNM_CORE info).
      env.drv.drive_and_check(0, 1.8, 1.0, 1'b0, -0.001, 0.001);

      // 2. Low-code linear operating point: code=64, Vref=1.8V, gain=1.0 -> 0.450 V.
      env.drv.drive_and_check(64, 1.8, 1.0, 1'b1, 0.445, 0.455);

      // 3. Mid-scale nominal point: code=128, Vref=1.8V, gain=1.0 -> 0.900 V.
      env.drv.drive_and_check(128, 1.8, 1.0, 1'b1, 0.895, 0.905);

      // 4. Gain-boosted high-scale point: code=192, Vref=1.8V, gain=1.2 -> 1.620 V.
      env.drv.drive_and_check(192, 1.8, 1.2, 1'b1, 1.615, 1.625);

      // 5. Over-voltage warning corner (>1.65V): code=248, Vref=1.8V, gain=1.0 -> 1.74375 V (emits VAMS_RNM_OVP warning).
      env.drv.drive_and_check(248, 1.8, 1.0, 1'b1, 1.738, 1.750);

      // 6. Illegal code fault corner: code=300 -> analog core clamps to 0.0 V and emits VAMS_RNM_FAULT error (demoted by catcher).
      env.drv.drive_and_check(300, 1.8, 1.0, 1'b1, -0.001, 0.001);

      phase.drop_objection(this);
    endtask

    virtual function void check_phase(uvm_phase phase);
      uvm_report_server rs;
      int               max_vout_mv;
      int               last_vref_mv;
      int               last_vout_mv;
      super.check_phase(phase);
      phase_mask = phase_mask | (1 << 3);
      rs = uvm_report_server::get_server();

      if (env.mon.cb.total_samples != 6) begin
        $fatal(1, "Expected 6 bridge callback samples, got %0d", env.mon.cb.total_samples);
      end
      if (env.mon.cb.pass_samples != 6) begin
        $fatal(1, "Expected 6 passing analog window checks, got %0d", env.mon.cb.pass_samples);
      end
      if (env.drv.proxy.get_sample_count() != 6) begin
        $fatal(1, "Expected proxy sample_count == 6, got %0d", env.drv.proxy.get_sample_count());
      end
      max_vout_mv  = $rtoi(env.mon.cb.max_vout * 1000.0 + 0.5);
      last_vref_mv = $rtoi(env.mon.cb.last_vref * 1000.0 + 0.5);
      last_vout_mv = $rtoi(env.mon.cb.last_vout * 1000.0 + 0.5);
      if (max_vout_mv != 1744) begin
        $fatal(1, "Expected peak Vout == 1744 mV (1.74375 V), got %0d mV (%f V)",
               max_vout_mv, env.mon.cb.max_vout);
      end
      if (last_vref_mv != 1800) begin
        $fatal(1, "Expected last_vref == 1800 mV (1.8 V), got %0d mV (%f V)",
               last_vref_mv, env.mon.cb.last_vref);
      end
      if (last_vout_mv != 0) begin
        $fatal(1, "Expected last_vout == 0 mV after fault clamp, got %0d mV (%f V)",
               last_vout_mv, env.mon.cb.last_vout);
      end
      if (catcher.core_info_cnt < 4) begin
        $fatal(1, "Expected >= 4 VAMS_RNM_CORE info reports, got %0d", catcher.core_info_cnt);
      end
      if (catcher.core_warn_cnt != 1) begin
        $fatal(1, "Expected 1 VAMS_RNM_OVP warning report, got %0d", catcher.core_warn_cnt);
      end
      if (catcher.core_err_demoted_cnt != 1) begin
        $fatal(1, "Expected 1 demoted VAMS_RNM_FAULT error report, got %0d", catcher.core_err_demoted_cnt);
      end
      if (rs.get_severity_count(UVM_WARNING) < 1) begin
        $fatal(1, "Expected UVM_WARNING count >= 1 in report server");
      end
      if (rs.get_severity_count(UVM_ERROR) != 0) begin
        $fatal(1, "Expected 0 undemoted UVM_ERRORs, got %0d", rs.get_severity_count(UVM_ERROR));
      end
    endfunction

    virtual function void report_phase(uvm_phase phase);
      super.report_phase(phase);
      phase_mask = phase_mask | (1 << 4);
      if (phase_mask != 5'b11111) begin
        $fatal(1, "Incomplete UVM phase execution: 0x%0x", phase_mask);
      end
      $display("PASS: test_uvm_ms_vams_bridge samples=%0d max_vout=%.3fV info=%0d warn=%0d err_demoted=%0d phases=0x%0x",
               env.mon.cb.pass_samples, env.mon.cb.max_vout, catcher.core_info_cnt,
               catcher.core_warn_cnt, catcher.core_err_demoted_cnt, phase_mask);
    endfunction
  endclass
endpackage

// Analog / RNM core module exercising `uvm_ms_includes.vamsh` localparams & macros.
module dac_analog_rnm_core(
  input  real vin_vref,
  input  real gain_factor,
  input  int  code,
  input  bit  enable,
  input  int  seq_id,
  output real vout
);
  // Accellera UVM-MS 1.0 Verilog-AMS messaging include (localparams UVM_NONE..UVM_DEBUG + macros).
  `include "uvm_ms_includes.vamsh"

  real vout_r;
  assign vout = vout_r;

  initial begin
    vout_r = 0.0;
    // Sanity-check every Verilog-AMS verbosity localparam from uvm_ms_includes.vamsh.
    if (UVM_NONE != 0 || UVM_LOW != 100 || UVM_MEDIUM != 200 ||
        UVM_HIGH != 300 || UVM_FULL != 400 || UVM_DEBUG != 500) begin
      $fatal(1, "uvm_ms_includes.vamsh verbosity localparam mismatch");
    end
  end

  always @(seq_id) begin
    if (seq_id > 0) begin
      if (!enable) begin
        vout_r = 0.0;
        `uvm_ms_info("VAMS_RNM_CORE", "Analog core disabled; Vout driven to 0.0 V", UVM_LOW)
      end else if (code < 0 || code > 255) begin
        vout_r = 0.0;
        `uvm_ms_error("VAMS_RNM_FAULT", "Analog core detected illegal DAC code (>255)")
      end else begin
        vout_r = vin_vref * (code / 256.0) * gain_factor;
        if (vout_r > 1.65) begin
          `uvm_ms_warning("VAMS_RNM_OVP", "Analog core output exceeded 1.65 V headroom threshold")
        end else begin
          `uvm_ms_info("VAMS_RNM_CORE", "Analog core settled within nominal operating window", UVM_MEDIUM)
        end
      end
    end
  end
endmodule

// Canonical Accellera UVM-MS 1.0 Bridge module owning the concrete nested proxy
// subclass and wiring it to `dac_analog_rnm_core`.
module dac_ms_bridge;
  import uvm_pkg::*;
  import uvm_ms_pkg::*;
  import uvm_ms_vams_bridge_pkg::*;

  // Canonical module-scoped Accellera UVM-MS 1.0 SV messaging include for child OOMR upscoping.
  `include "uvm_ms_includes.svh"

  real vin_vref;
  real gain_factor;
  int  code;
  bit  enable;
  int  seq_id;
  real vout;

  dac_analog_rnm_core u_core (
    .vin_vref    (vin_vref),
    .gain_factor (gain_factor),
    .code        (code),
    .enable      (enable),
    .seq_id      (seq_id),
    .vout        (vout)
  );

  class concrete_dac_bridge_proxy extends dac_ms_bridge_proxy;
    dac_bridge_callback cb;

    function new(string name = "concrete_dac_bridge_proxy");
      super.new(name);
      cb = null;
    endfunction

    virtual function void set_callback(dac_bridge_callback new_cb);
      cb = new_cb;
    endfunction

    virtual function void push_stimulus(input int  new_code,
                                        input real new_vref,
                                        input real new_gain,
                                        input bit  new_enable);
      code        = new_code;
      vin_vref    = new_vref;
      gain_factor = new_gain;
      enable      = new_enable;
      seq_id      = seq_id + 1;
    endfunction

    virtual function real get_vout();
      return vout;
    endfunction

    virtual function bit check_vout_window(input real lo_v, input real hi_v);
      return (vout >= lo_v) && (vout <= hi_v);
    endfunction

    virtual function int get_sample_count();
      return seq_id;
    endfunction

    virtual function void notify_monitor(input bit in_window);
      if (cb != null) begin
        cb.on_analog_sample(code, vin_vref, vout, enable, in_window, seq_id);
      end
    endfunction
  endclass

  concrete_dac_bridge_proxy bridge_proxy;

  initial begin
    vin_vref    = 0.0;
    gain_factor = 1.0;
    code        = 0;
    enable      = 1'b0;
    seq_id      = 0;

    bridge_proxy = new("dac_ms_bridge_proxy_inst");
    uvm_config_db#(dac_ms_bridge_proxy)::set(null, "*", "dac_bridge_proxy", bridge_proxy);
  end
endmodule

module test_uvm_ms_vams_bridge_top;
  import uvm_pkg::*;
  import uvm_ms_vams_bridge_pkg::*;

  dac_ms_bridge u_bridge();

  initial begin
    // Delta delay (#0) lets bridge initial block register proxy in uvm_config_db at t=0.
    #0;
    run_test("uvm_ms_vams_bridge_test");
  end
endmodule
