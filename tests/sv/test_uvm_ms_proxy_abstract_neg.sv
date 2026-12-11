// =============================================================================
// tests/sv/test_uvm_ms_proxy_abstract_neg.sv
//
// Negative conformance test (`AMS1666_1-10` / IEEE 1800-2023 §8.21):
// `uvm_ms_pkg::uvm_ms_proxy` is declared `virtual class`, so direct
// instantiation with `new()` MUST fail compilation.
// =============================================================================

`include "uvm_macros.svh"

module test_uvm_ms_proxy_abstract_neg;
  import uvm_pkg::*;
  import uvm_ms_pkg::*;

  initial begin
    uvm_ms_proxy illegal_inst = new("must_not_compile");
    $display("FAIL: abstract uvm_ms_proxy was instantiated: %s", illegal_inst.name);
  end
endmodule
