`timescale 1ns/1ps
// Fast-forward request against the host controls, wired as core_top wires it
// with frame control: while frame control is on, fast-forward is suspended,
// both buttons are masked and a toggled fast-forward is dropped, so turning
// frame control off never resumes fast-forward without a new press. Also
// covers hold, toggle and always-on, the menu and the realign pulse.
// Run: verilator --binary --timing -Wno-fatal +define+GBK_FAST_FORWARD
//      --top-module gba_fast_forward_tb src/tb/gba_fast_forward_tb.sv
//      src/rtl/top/gba_fast_forward.sv src/rtl/top/gba_reset_sync.sv
module gba_fast_forward_tb;
    reg host_clk=0,cpu_clk=0;
    always #6.7 host_clk=~host_clk;
    always #12.5 cpu_clk=~cpu_clk;
    reg reset=1,in_menu=0,x_button=0,frame_control=0;
    reg bridge_wr=0;
    reg [31:0] bridge_addr=0,bridge_wdata=0;
    wire active,realign;
    gba_fast_forward dut(.host_clk,.cpu_clk,.reset,.in_menu,.suspended(frame_control),
        .cancel_toggle(frame_control),.hold_button(x_button && !frame_control),.turbo_button(1'b0),
        .frame_start(1'b0),.turbo_a(),.turbo_b(),.bridge_wr,.bridge_rd(1'b0),.endian_little(1'b0),
        .bridge_addr,.bridge_wdata,.bridge_rdata(),.active,.realign,.mute_audio(),.speed());

    integer errors=0,realigns=0;
    always @(posedge cpu_clk) if(realign) realigns=realigns+1;
    task automatic fail(input string what);
        begin $display("FAIL at %0t: %s",$time,what);errors=errors+1;end
    endtask
    task automatic settle;
        repeat(20) @(posedge cpu_clk);
    endtask
    task automatic expect_active(input bit value,input string what);
        begin settle(); if(active!==value) fail(what); end
    endtask
    task automatic set_mode(input [1:0] mode);
        begin
            @(negedge host_clk);bridge_addr=32'h10000010;bridge_wdata={30'd0,mode};bridge_wr=1;
            @(negedge host_clk);bridge_wr=0;
        end
    endtask
    task automatic press_x;
        begin
            @(negedge host_clk);x_button=1;repeat(10) @(negedge host_clk);x_button=0;
        end
    endtask
    task automatic frame_control_from_menu(input bit on);
        begin
            in_menu=1;settle();frame_control=on;settle();in_menu=0;
        end
    endtask

    integer realigns_before;
    initial begin
        repeat(5) @(posedge cpu_clk);reset=0;
        // Hold: active only while X is held.
        @(negedge host_clk);x_button=1;expect_active(1,"hold: X held");
        @(negedge host_clk);x_button=0;expect_active(0,"hold: X released");
        // Always on, but never in the menu.
        set_mode(1);expect_active(1,"always on");
        in_menu=1;expect_active(0,"always on, in the menu");in_menu=0;
        expect_active(1,"always on after the menu");
        // Frame control suspends always-on, which resumes when it is off.
        frame_control_from_menu(1);expect_active(0,"always on with frame control");
        frame_control_from_menu(0);expect_active(1,"always on after frame control");
        // Toggle: each press flips it.
        set_mode(2);expect_active(0,"toggle starts off");
        press_x();expect_active(1,"toggle on");
        press_x();expect_active(0,"toggle off");
        press_x();expect_active(1,"toggle on again");
        // Frame control on: off, with one realign pulse. X presses while it
        // is on step frames, never toggle. Turning it off does not resume.
        realigns_before=realigns;
        frame_control_from_menu(1);expect_active(0,"toggled with frame control");
        if(realigns!=realigns_before+1) fail("leaving fast-forward must realign once");
        press_x();press_x();press_x();expect_active(0,"X with frame control");
        frame_control_from_menu(0);expect_active(0,"a toggle must not resume after frame control");
        press_x();expect_active(1,"a new press toggles on");
        if(errors) $fatal(1,"%0d fast-forward checks failed",errors);
        $display("PASS: fast-forward hold, always on, toggle, menu and frame control (toggle dropped, %0d realigns)",realigns);
        $finish;
    end
    initial begin #2000000;$fatal(1,"fast-forward bench timeout");end
endmodule
