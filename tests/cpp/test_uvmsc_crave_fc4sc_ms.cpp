// =============================================================================
// tests/cpp/test_uvmsc_crave_fc4sc_ms.cpp
//
// Conformance test closing `UVM-10-UVMSC-CRAVE-FC4SC`:
// Live Accellera UVM-SystemC + CRAVE + FC4SC mixed-signal DAC verification
// testbench.
//
// Exercises:
//   1. UVM-SystemC hierarchy (`uvm::uvm_test`, `uvm::uvm_env`,
//      `uvm::uvm_component` driver/monitor/scoreboard) and `uvm::uvm_config_db`
//      distribution of a `uvm_ms_analog_proxy` handle.
//   2. Full UVM-SystemC phasing (`build_phase`, `connect_phase`, `run_phase`,
//      `check_phase`, `report_phase`) with objection raise/drop.
//   3. Live CRAVE (`crave::rand_obj`, `crave::randv<unsigned>`, `crave::if_then`,
//      weighted `crave::dist`) generating constrained-random DAC calibration
//      stimulus items and verifying 100% constraint legality & distribution.
//   4. Live FC4SC (`fc4sc::covergroup`, `fc4sc::coverpoint`, `fc4sc::cross`,
//      `fc4sc::bin`, `fc4sc::illegal_bin`) sampling analog operating regimes
//      and asserting 100% functional coverage across all targeted bins/crosses.
// =============================================================================

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include <systemc>
#include <uvm>
#include <crave/ConstrainedRandom.hpp>
#include <fc4sc.hpp>

namespace uvm_ms_cpp {

struct DacAnalogSample {
  unsigned dac_code;
  unsigned vref_mode;
  unsigned gain_sel;
  unsigned trim_code;
  unsigned enable;
  double vout_v;
  double expected_v;
  bool in_tolerance;
};

// UVM-MS analog proxy modeling the mixed-signal DAC plant behind the bridge API.
class uvm_ms_analog_proxy {
 public:
  explicit uvm_ms_analog_proxy(std::string name = "uvm_ms_analog_proxy")
      : name_(std::move(name)) {}

  const std::string& name() const { return name_; }

  static double vref_volts(unsigned mode) {
    switch (mode) {
      case 0u: return 1.20;
      case 1u: return 1.80;
      case 2u: return 2.50;
      default: return 0.0;
    }
  }

  static double gain_factor(unsigned gain_sel) {
    return (gain_sel == 1u) ? 1.50 : 1.00;
  }

  // Push stimulus into the analog DAC model and return settled output voltage (V).
  double push_stimulus(unsigned dac_code,
                       unsigned vref_mode,
                       unsigned gain_sel,
                       unsigned trim_code,
                       unsigned enable) {
    last_code_      = dac_code;
    last_vref_mode_ = vref_mode;
    last_gain_sel_  = gain_sel;
    last_trim_code_ = trim_code;
    last_enable_    = enable;
    ++push_count_;

    if (enable == 0u) {
      vout_v_ = 0.0;
    } else {
      const double vref = vref_volts(vref_mode);
      const double gain = gain_factor(gain_sel);
      // Trim adds -3.5 mV .. +3.5 mV fine calibration offset (1 mV/LSB around code 4).
      const double trim_v = (static_cast<double>(trim_code) - 3.5) * 0.001;
      double raw_v = vref * (static_cast<double>(dac_code) / 256.0) * gain + trim_v;
      if (raw_v < 0.0) raw_v = 0.0;
      if (raw_v > 2.75) raw_v = 2.75;
      vout_v_ = raw_v;
    }
    return vout_v_;
  }

  double read_vout() const { return vout_v_; }
  unsigned push_count() const { return push_count_; }

 private:
  std::string name_;
  unsigned last_code_{0};
  unsigned last_vref_mode_{0};
  unsigned last_gain_sel_{0};
  unsigned last_trim_code_{0};
  unsigned last_enable_{0};
  unsigned push_count_{0};
  double vout_v_{0.0};
};

// Live CRAVE constrained-random analog calibration / DAC stimulus item.
class dac_cal_item : public crave::rand_obj {
 public:
  crave::randv<unsigned> dac_code;
  crave::randv<unsigned> vref_mode;
  crave::randv<unsigned> gain_sel;
  crave::randv<unsigned> trim_code;
  crave::randv<unsigned> enable;

  explicit dac_cal_item(crave::rand_obj* parent = nullptr)
      : crave::rand_obj(parent),
        dac_code(this),
        vref_mode(this),
        gain_sel(this),
        trim_code(this),
        enable(this) {
    // Domain bounds.
    constraint(dac_code() <= 255u);
    constraint(vref_mode() <= 2u);
    constraint(gain_sel() <= 1u);
    constraint(trim_code() <= 7u);
    constraint(enable() <= 1u);

    // Mixed-signal safety & legality implications:
    // 1. Disabled DAC forces code=0 and unity gain.
    constraint(crave::if_then(enable() == 0u, dac_code() == 0u && gain_sel() == 0u));
    // 2. Active DAC must drive a non-zero calibration code.
    constraint(crave::if_then(enable() == 1u, dac_code() >= 1u));
    // 3. 2.5 V reference rail forbids 1.5x gain boost to prevent output overstress.
    constraint(crave::if_then(vref_mode() == 2u, gain_sel() == 0u));

    // Weighted distribution covering low [0..63], mid [64..191], high [192..255] DAC codes.
    constraint(crave::dist(
        dac_code(),
        crave::make_distribution(
            crave::weighted_range<unsigned>(0u, 63u, 35),
            crave::weighted_range<unsigned>(64u, 191u, 35),
            crave::weighted_range<unsigned>(192u, 255u, 30))));
  }

  // Verify every CRAVE constraint holds on the generated assignment.
  bool check_legal() const {
    if (dac_code > 255u || vref_mode > 2u || gain_sel > 1u || trim_code > 7u || enable > 1u) {
      return false;
    }
    if (enable == 0u && (dac_code != 0u || gain_sel != 0u)) {
      return false;
    }
    if (enable == 1u && dac_code < 1u) {
      return false;
    }
    if (vref_mode == 2u && gain_sel != 0u) {
      return false;
    }
    return true;
  }
};

// Live FC4SC functional covergroup sampling mixed-signal DAC operating regimes.
class dac_ms_covergroup : public fc4sc::covergroup {
 public:
  unsigned s_dac_code{0};
  unsigned s_vref_mode{0};
  unsigned s_gain_sel{0};
  unsigned s_enable{0};

  CG_CONS(dac_ms_covergroup) {}

  void sample_item(unsigned code, unsigned vref, unsigned gain, unsigned en) {
    s_dac_code  = code;
    s_vref_mode = vref;
    s_gain_sel  = gain;
    s_enable    = en;
    covergroup::sample();
  }

  COVERPOINT(unsigned, cp_dac_region, s_dac_code) {
      fc4sc::bin<unsigned>("low_region", fc4sc::interval(0u, 63u)),
      fc4sc::bin<unsigned>("mid_region", fc4sc::interval(64u, 191u)),
      fc4sc::bin<unsigned>("high_region", fc4sc::interval(192u, 255u)),
      fc4sc::illegal_bin<unsigned>("out_of_range", fc4sc::interval(256u, 1023u))};

  COVERPOINT(unsigned, cp_vref_mode, s_vref_mode) {
      fc4sc::bin<unsigned>("vref_1v2", 0u),
      fc4sc::bin<unsigned>("vref_1v8", 1u),
      fc4sc::bin<unsigned>("vref_2v5", 2u)};

  COVERPOINT(unsigned, cp_gain_sel, s_gain_sel) {
      fc4sc::bin<unsigned>("gain_1x", 0u),
      fc4sc::bin<unsigned>("gain_1p5x", 1u)};

  COVERPOINT(unsigned, cp_enable, s_enable) {
      fc4sc::bin<unsigned>("disabled", 0u),
      fc4sc::bin<unsigned>("enabled", 1u)};

  // Cross coverage of DAC code region (3 bins) x Vref mode (3 bins) = 9 cross bins.
  fc4sc::cross<unsigned, unsigned> cx_region_x_vref =
      fc4sc::cross<unsigned, unsigned>(this, &cp_dac_region, &cp_vref_mode);
};

// UVM-SystemC scoreboard checking analog output accuracy and tracking FC4SC coverage.
class uvm_ms_dac_scoreboard : public uvm::uvm_component {
 public:
  UVM_COMPONENT_UTILS(uvm_ms_dac_scoreboard);

  dac_ms_covergroup cov{"dac_ms_cg"};
  std::vector<DacAnalogSample> samples;
  unsigned pass_count{0};
  unsigned fail_count{0};

  explicit uvm_ms_dac_scoreboard(uvm::uvm_component_name name)
      : uvm::uvm_component(name) {}

  void record_sample(const DacAnalogSample& s) {
    samples.push_back(s);
    if (s.in_tolerance) {
      ++pass_count;
    } else {
      ++fail_count;
      UVM_ERROR(get_name(), "DAC analog sample exceeded tolerance");
    }
    cov.sample_item(s.dac_code, s.vref_mode, s.gain_sel, s.enable);
  }
};

// UVM-SystemC monitor observing settled analog samples through the proxy.
class uvm_ms_dac_monitor : public uvm::uvm_component {
 public:
  UVM_COMPONENT_UTILS(uvm_ms_dac_monitor);

  uvm_ms_analog_proxy* proxy{nullptr};
  uvm_ms_dac_scoreboard* sb{nullptr};

  explicit uvm_ms_dac_monitor(uvm::uvm_component_name name)
      : uvm::uvm_component(name) {}

  void build_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_component::build_phase(phase);
    if (!uvm::uvm_config_db<uvm_ms_analog_proxy*>::get(this, "", "analog_proxy", proxy) ||
        proxy == nullptr) {
      UVM_FATAL(get_name(), "Failed to retrieve analog_proxy from uvm_config_db");
    }
  }

  void observe(unsigned code, unsigned vref_mode, unsigned gain_sel, unsigned trim_code, unsigned enable) {
    const double measured_v = proxy->read_vout();
    double expected_v = 0.0;
    if (enable != 0u) {
      const double vref = uvm_ms_analog_proxy::vref_volts(vref_mode);
      const double gain = uvm_ms_analog_proxy::gain_factor(gain_sel);
      const double trim_v = (static_cast<double>(trim_code) - 3.5) * 0.001;
      expected_v = vref * (static_cast<double>(code) / 256.0) * gain + trim_v;
      if (expected_v < 0.0) expected_v = 0.0;
      if (expected_v > 2.75) expected_v = 2.75;
    }
    const bool ok = std::fabs(measured_v - expected_v) < 1.0e-9;
    if (sb != nullptr) {
      sb->record_sample(DacAnalogSample{code, vref_mode, gain_sel, trim_code, enable,
                                        measured_v, expected_v, ok});
    }
  }
};

// UVM-SystemC driver using CRAVE constrained-random stimulus to drive the proxy.
class uvm_ms_dac_driver : public uvm::uvm_component {
 public:
  UVM_COMPONENT_UTILS(uvm_ms_dac_driver);

  uvm_ms_analog_proxy* proxy{nullptr};
  uvm_ms_dac_monitor* mon{nullptr};
  unsigned num_items{80};
  unsigned legal_items{0};
  std::set<unsigned> seen_vref_modes;
  std::set<unsigned> seen_gain_sels;
  std::set<unsigned> seen_enables;
  std::set<unsigned> seen_regions;

  explicit uvm_ms_dac_driver(uvm::uvm_component_name name)
      : uvm::uvm_component(name) {}

  void build_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_component::build_phase(phase);
    if (!uvm::uvm_config_db<uvm_ms_analog_proxy*>::get(this, "", "analog_proxy", proxy) ||
        proxy == nullptr) {
      UVM_FATAL(get_name(), "Failed to retrieve analog_proxy from uvm_config_db");
    }
  }

  void drive_random_sequence() {
    dac_cal_item item;
    for (unsigned i = 0; i < num_items; ++i) {
      if (!item.next()) {
        UVM_FATAL(get_name(), "CRAVE item.next() failed to find legal solution");
      }
      if (!item.check_legal()) {
        UVM_FATAL(get_name(), "CRAVE generated an item violating analog constraints");
      }
      ++legal_items;

      const unsigned code = item.dac_code;
      const unsigned vref = item.vref_mode;
      const unsigned gain = item.gain_sel;
      const unsigned trim = item.trim_code;
      const unsigned en   = item.enable;

      seen_vref_modes.insert(vref);
      seen_gain_sels.insert(gain);
      seen_enables.insert(en);
      seen_regions.insert(code < 64u ? 0u : (code < 192u ? 1u : 2u));

      proxy->push_stimulus(code, vref, gain, trim, en);
      sc_core::wait(10, sc_core::SC_NS);
      if (mon != nullptr) {
        mon->observe(code, vref, gain, trim, en);
      }
    }
  }
};

class uvm_ms_dac_env : public uvm::uvm_env {
 public:
  UVM_COMPONENT_UTILS(uvm_ms_dac_env);

  uvm_ms_dac_driver* drv{nullptr};
  uvm_ms_dac_monitor* mon{nullptr};
  uvm_ms_dac_scoreboard* sb{nullptr};

  explicit uvm_ms_dac_env(uvm::uvm_component_name name)
      : uvm::uvm_env(name) {}

  void build_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_env::build_phase(phase);
    drv = uvm_ms_dac_driver::type_id::create("drv", this);
    mon = uvm_ms_dac_monitor::type_id::create("mon", this);
    sb  = uvm_ms_dac_scoreboard::type_id::create("sb", this);
  }

  void connect_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_env::connect_phase(phase);
    drv->mon = mon;
    mon->sb  = sb;
  }
};

struct VerificationSummary {
  unsigned phase_mask{0};
  unsigned items_driven{0};
  unsigned sb_pass{0};
  unsigned sb_fail{0};
  double cg_cov{0.0};
  double cp_region_cov{0.0};
  double cp_vref_cov{0.0};
  double cp_gain_cov{0.0};
  double cp_enable_cov{0.0};
  double cx_region_vref_cov{0.0};
  bool passed{false};
};

static VerificationSummary g_summary;

class uvm_ms_dac_test : public uvm::uvm_test {
 public:
  UVM_COMPONENT_UTILS(uvm_ms_dac_test);

  uvm_ms_dac_env* env{nullptr};

  explicit uvm_ms_dac_test(uvm::uvm_component_name name)
      : uvm::uvm_test(name) {}

  void build_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_test::build_phase(phase);
    g_summary.phase_mask |= (1u << 0);
    env = uvm_ms_dac_env::type_id::create("env", this);
  }

  void connect_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_test::connect_phase(phase);
    g_summary.phase_mask |= (1u << 1);
  }

  void run_phase(uvm::uvm_phase& phase) override {
    phase.raise_objection(this);
    g_summary.phase_mask |= (1u << 2);

    UVM_INFO(get_name(), "Starting CRAVE constrained-random mixed-signal DAC sequence", uvm::UVM_LOW);
    env->drv->drive_random_sequence();
    UVM_INFO(get_name(), "Completed mixed-signal DAC sequence", uvm::UVM_LOW);

    phase.drop_objection(this);
  }

  void check_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_test::check_phase(phase);
    g_summary.phase_mask |= (1u << 3);

    g_summary.items_driven       = env->drv->legal_items;
    g_summary.sb_pass            = env->sb->pass_count;
    g_summary.sb_fail            = env->sb->fail_count;
    g_summary.cg_cov             = env->sb->cov.get_inst_coverage();
    g_summary.cp_region_cov      = env->sb->cov.cp_dac_region.get_inst_coverage();
    g_summary.cp_vref_cov        = env->sb->cov.cp_vref_mode.get_inst_coverage();
    g_summary.cp_gain_cov        = env->sb->cov.cp_gain_sel.get_inst_coverage();
    g_summary.cp_enable_cov      = env->sb->cov.cp_enable.get_inst_coverage();
    g_summary.cx_region_vref_cov = env->sb->cov.cx_region_x_vref.get_inst_coverage();

    // Verify CRAVE distribution hit every operating axis.
    if (env->drv->seen_vref_modes.size() != 3u) {
      UVM_ERROR(get_name(), "CRAVE distribution did not cover all 3 Vref modes");
    }
    if (env->drv->seen_gain_sels.size() != 2u) {
      UVM_ERROR(get_name(), "CRAVE distribution did not cover both gain selections");
    }
    if (env->drv->seen_enables.size() != 2u) {
      UVM_ERROR(get_name(), "CRAVE distribution did not cover both enable states");
    }
    if (env->drv->seen_regions.size() != 3u) {
      UVM_ERROR(get_name(), "CRAVE distribution did not cover all 3 DAC code regions");
    }
    if (g_summary.sb_fail != 0u || g_summary.sb_pass != env->drv->num_items) {
      UVM_ERROR(get_name(), "Scoreboard analog verification mismatch");
    }
    if (g_summary.cg_cov < 99.99 || g_summary.cx_region_vref_cov < 99.99) {
      std::ostringstream oss;
      oss << "Expected 100% FC4SC coverage, got cg=" << g_summary.cg_cov
          << "% cross=" << g_summary.cx_region_vref_cov << "%";
      UVM_ERROR(get_name(), oss.str());
    }
  }

  void report_phase(uvm::uvm_phase& phase) override {
    uvm::uvm_test::report_phase(phase);
    g_summary.phase_mask |= (1u << 4);

    auto* rs = uvm::uvm_report_server::get_server();
    const int errs = rs ? rs->get_severity_count(uvm::UVM_ERROR) : 1;
    const int fatals = rs ? rs->get_severity_count(uvm::UVM_FATAL) : 1;

    g_summary.passed = (g_summary.phase_mask == 0x1Fu) &&
                       (g_summary.items_driven == env->drv->num_items) &&
                       (g_summary.sb_pass == env->drv->num_items) &&
                       (g_summary.sb_fail == 0u) &&
                       (g_summary.cg_cov >= 99.99) &&
                       (g_summary.cp_region_cov >= 99.99) &&
                       (g_summary.cp_vref_cov >= 99.99) &&
                       (g_summary.cp_gain_cov >= 99.99) &&
                       (g_summary.cp_enable_cov >= 99.99) &&
                       (g_summary.cx_region_vref_cov >= 99.99) &&
                       (errs == 0) &&
                       (fatals == 0);

    std::printf(
        "SUMMARY: test_uvmsc_crave_fc4sc_ms items=%u sb_pass=%u cg=%.1f%% "
        "cp_region=%.1f%% cp_vref=%.1f%% cp_gain=%.1f%% cp_en=%.1f%% cross=%.1f%% "
        "phases=0x%x uvm_err=%d\n",
        g_summary.items_driven, g_summary.sb_pass, g_summary.cg_cov,
        g_summary.cp_region_cov, g_summary.cp_vref_cov, g_summary.cp_gain_cov,
        g_summary.cp_enable_cov, g_summary.cx_region_vref_cov,
        g_summary.phase_mask, errs);
  }
};

int verify_uvm_ms_uvmsc_crave_fc4sc() {
  crave::set_global_seed(20261211u);
  crave::set_solver_backend("auto");

  uvm_ms_analog_proxy analog_proxy("dac_analog_proxy_inst");
  uvm::uvm_config_db<uvm_ms_analog_proxy*>::set(nullptr, "*", "analog_proxy", &analog_proxy);

  uvm::run_test("uvm_ms_dac_test");

  if (!g_summary.passed) {
    std::fprintf(stderr, "FAIL: verify_uvm_ms_uvmsc_crave_fc4sc failed checks\n");
    return EXIT_FAILURE;
  }
  if (analog_proxy.push_count() != g_summary.items_driven) {
    std::fprintf(stderr, "FAIL: proxy push_count mismatch (%u vs %u)\n",
                 analog_proxy.push_count(), g_summary.items_driven);
    return EXIT_FAILURE;
  }
  std::printf("PASS: verify_uvm_ms_uvmsc_crave_fc4sc (UVM-SystemC + CRAVE + FC4SC 100%% coverage)\n");
  return EXIT_SUCCESS;
}

}  // namespace uvm_ms_cpp

int sc_main(int /*argc*/, char* /*argv*/[]) {
  return uvm_ms_cpp::verify_uvm_ms_uvmsc_crave_fc4sc();
}
