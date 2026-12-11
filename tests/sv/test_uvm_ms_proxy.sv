// =============================================================================
// tests/sv/test_uvm_ms_proxy.sv
//
// Standalone Accellera UVM-MS 1.0 proxy verification (`AMS1666_1-10`,
// M9 Corner Matrix `moc=uvm_ms_vams (3), coupling=native_moc_only (0),
// analysis=transient_time_domain (0)`).
//
// Verifies:
//   1. Deriving concrete & configurable proxy subclasses from virtual class
//      `uvm_ms_pkg::uvm_ms_proxy` and distributing handles via `uvm_config_db`.
//   2. UVM component hierarchy + factory instantiation (`uvm_component_utils`,
//      `type_id::create`) wrapping a `uvm_ms_proxy` handle (`uvm_ms_proxy_agent`).
//   3. Report severity routing through `uvm_ms_includes.svh` (`uvm_ms_info`,
//      `uvm_ms_warning`, `uvm_ms_error`) into UVM 1.2 `uvm_report_server` and
//      `uvm_report_catcher` (demoting expected errors and counting warnings/info).
//   4. Full UVM phase execution order (`build`, `connect`, `run`, `check`, `report`)
//      with objection raise/drop.
// =============================================================================

`timescale 1ns/1ps
`include "uvm_macros.svh"

package uvm_ms_proxy_test_pkg;
  import uvm_pkg::*;
  import uvm_ms_pkg::*;

  // Concrete configurable UVM-MS proxy derived from `uvm_ms_pkg::uvm_ms_proxy`.
  class analog_bias_ms_proxy extends uvm_ms_proxy;
    int    bias_ua;
    int    vdd_mv;
    int    gain_db;
    bit    enabled;
    int    update_count;

    function new(string name = "analog_bias_ms_proxy", int init_vdd_mv = 1800);
      super.new(name);
      bias_ua      = 0;
      vdd_mv       = init_vdd_mv;
      gain_db      = 0;
      enabled      = 1'b0;
      update_count = 0;
    endfunction

    virtual function void configure_bias(input int new_bias_ua,
                                         input int new_gain_db,
                                         input bit new_en);
      bias_ua      = new_bias_ua;
      gain_db      = new_gain_db;
      enabled      = new_en;
      update_count = update_count + 1;
    endfunction

    virtual function int compute_output_mv();
      if (!enabled) begin
        return 0;
      end
      // Simple linear bias transfer model in mV: base 200 mV + 2 mV/uA + 10 mV/dB, clamped to vdd_mv.
      begin
        int raw_mv = 200 + (bias_ua * 2) + (gain_db * 10);
        if (raw_mv > vdd_mv) return vdd_mv;
        if (raw_mv < 0)      return 0;
        return raw_mv;
      end
    endfunction
  endclass

  // Report catcher verifying `uvm_ms_includes.svh` routes severities through UVM 1.2.
  class ms_proxy_report_catcher extends uvm_report_catcher;
    int info_hits;
    int warn_hits;
    int err_demoted_hits;

    function new(string name = "ms_proxy_report_catcher");
      super.new(name);
      info_hits        = 0;
      warn_hits        = 0;
      err_demoted_hits = 0;
    endfunction

    virtual function action_e catch();
      if (get_severity() == UVM_INFO && get_id() == "UVM_MS_PROXY_INFO") begin
        info_hits = info_hits + 1;
      end
      if (get_severity() == UVM_WARNING && get_id() == "UVM_MS_PROXY_WARN") begin
        warn_hits = warn_hits + 1;
      end
      if (get_severity() == UVM_ERROR && get_id() == "UVM_MS_PROXY_ERR") begin
        err_demoted_hits = err_demoted_hits + 1;
        set_severity(UVM_INFO);
      end
      return THROW;
    endfunction
  endclass

  // UVM component holding a `uvm_ms_proxy` handle configured via `uvm_config_db`.
  class uvm_ms_proxy_agent extends uvm_component;
    `uvm_component_utils(uvm_ms_proxy_agent)

    analog_bias_ms_proxy proxy;
    int                  expected_vdd_mv;
    int                  checks_passed;

    function new(string name = "uvm_ms_proxy_agent", uvm_component parent = null);
      super.new(name, parent);
      expected_vdd_mv = 1800;
      checks_passed   = 0;
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      if (!uvm_config_db#(analog_bias_ms_proxy)::get(this, "", "ms_proxy", proxy)) begin
        `uvm_fatal("MS_PROXY_CFG", "Failed to retrieve analog_bias_ms_proxy from uvm_config_db")
      end
      void'(uvm_config_db#(int)::get(this, "", "expected_vdd_mv", expected_vdd_mv));
    endfunction

    virtual function void verify_proxy_config();
      if (proxy.name != "bias_proxy_inst") begin
        $fatal(1, "Unexpected proxy.name: %s", proxy.name);
      end
      if (proxy.vdd_mv != expected_vdd_mv) begin
        $fatal(1, "Unexpected proxy.vdd_mv: got %0d expected %0d", proxy.vdd_mv, expected_vdd_mv);
      end
      checks_passed = checks_passed + 1;
    endfunction
  endclass

  class uvm_ms_proxy_env extends uvm_env;
    `uvm_component_utils(uvm_ms_proxy_env)

    uvm_ms_proxy_agent agent;

    function new(string name = "uvm_ms_proxy_env", uvm_component parent = null);
      super.new(name, parent);
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      agent = uvm_ms_proxy_agent::type_id::create("agent", this);
    endfunction
  endclass

  class uvm_ms_proxy_test extends uvm_test;
    `uvm_component_utils(uvm_ms_proxy_test)

    uvm_ms_proxy_env        env;
    ms_proxy_report_catcher catcher;
    int                     phase_mask;

    function new(string name = "uvm_ms_proxy_test", uvm_component parent = null);
      super.new(name, parent);
      phase_mask = 0;
    endfunction

    virtual function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      phase_mask = phase_mask | (1 << 0);
      catcher = new("catcher");
      uvm_report_cb::add(null, catcher);
      env = uvm_ms_proxy_env::type_id::create("env", this);
    endfunction

    virtual function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      phase_mask = phase_mask | (1 << 1);
    endfunction

    virtual task run_phase(uvm_phase phase);
      int mv0, mv1, mv2;
      phase.raise_objection(this);
      phase_mask = phase_mask | (1 << 2);

      env.agent.verify_proxy_config();

      // Exercise standalone proxy state transitions & parameter clamping.
      env.agent.proxy.configure_bias(0, 0, 1'b0);
      mv0 = env.agent.proxy.compute_output_mv();
      if (mv0 != 0) $fatal(1, "Disabled bias output expected 0 mV, got %0d", mv0);
      #5;

      env.agent.proxy.configure_bias(250, 12, 1'b1);
      mv1 = env.agent.proxy.compute_output_mv();
      // 200 + 500 + 120 = 820 mV
      if (mv1 != 820) $fatal(1, "Active bias output expected 820 mV, got %0d", mv1);
      #5;

      env.agent.proxy.configure_bias(900, 20, 1'b1);
      mv2 = env.agent.proxy.compute_output_mv();
      // Clamped to vdd_mv = 1800 mV
      if (mv2 != 1800) $fatal(1, "Clamped bias output expected 1800 mV, got %0d", mv2);
      #5;

      phase.drop_objection(this);
    endtask

    virtual function void check_phase(uvm_phase phase);
      uvm_report_server rs;
      super.check_phase(phase);
      phase_mask = phase_mask | (1 << 3);

      rs = uvm_report_server::get_server();

      if (env.agent.proxy.update_count != 3) begin
        $fatal(1, "Expected 3 proxy updates, got %0d", env.agent.proxy.update_count);
      end
      if (env.agent.checks_passed != 1) begin
        $fatal(1, "Expected 1 proxy config check, got %0d", env.agent.checks_passed);
      end
      if (catcher.info_hits != 2) begin
        $fatal(1, "Expected 2 routed UVM_MS_PROXY_INFO reports, got %0d", catcher.info_hits);
      end
      if (catcher.warn_hits != 1) begin
        $fatal(1, "Expected 1 routed UVM_MS_PROXY_WARN report, got %0d", catcher.warn_hits);
      end
      if (catcher.err_demoted_hits != 1) begin
        $fatal(1, "Expected 1 demoted UVM_MS_PROXY_ERR report, got %0d", catcher.err_demoted_hits);
      end
      if (rs.get_severity_count(UVM_WARNING) < 1) begin
        $fatal(1, "uvm_report_server recorded 0 UVM_WARNING messages");
      end
      if (rs.get_severity_count(UVM_ERROR) != 0) begin
        $fatal(1, "Unexpected undemoted UVM_ERROR count: %0d", rs.get_severity_count(UVM_ERROR));
      end
    endfunction

    virtual function void report_phase(uvm_phase phase);
      super.report_phase(phase);
      phase_mask = phase_mask | (1 << 4);
      if (phase_mask != 5'b11111) begin
        $fatal(1, "Missing UVM phase execution: phase_mask=0x%0x", phase_mask);
      end
      $display("PASS: test_uvm_ms_proxy updates=%0d info=%0d warn=%0d err_demoted=%0d phases=0x%0x",
               env.agent.proxy.update_count, catcher.info_hits, catcher.warn_hits,
               catcher.err_demoted_hits, phase_mask);
    endfunction
  endclass
endpackage

module test_uvm_ms_proxy_top;
  import uvm_pkg::*;
  import uvm_ms_pkg::*;
  import uvm_ms_proxy_test_pkg::*;

  // Include Accellera UVM-MS 1.0 SV messaging wrapper macros & functions inside module scope.
  `include "uvm_ms_includes.svh"

  analog_bias_ms_proxy bias_proxy;

  initial begin
    bias_proxy = new("bias_proxy_inst", 1800);
    uvm_config_db#(analog_bias_ms_proxy)::set(null, "*", "ms_proxy", bias_proxy);
    uvm_config_db#(int)::set(null, "*", "expected_vdd_mv", 1800);

    // Emit UVM-MS reports at t=5ns (during run_phase after build_phase installs catcher).
    fork
      begin
        #2;
        `uvm_ms_info("UVM_MS_PROXY_INFO", "Standalone proxy initialized via uvm_ms_includes.svh", UVM_LOW)
        `uvm_ms_info("UVM_MS_PROXY_INFO", "Bias operating point nominal", UVM_MEDIUM)
        `uvm_ms_warning("UVM_MS_PROXY_WARN", "Simulated analog headroom warning")
        `uvm_ms_error("UVM_MS_PROXY_ERR", "Simulated analog clamp error (expected demotion)")
      end
    join_none

    run_test("uvm_ms_proxy_test");
  end
endmodule
