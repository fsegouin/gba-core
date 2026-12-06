`timescale 1ns/1ps
// Frame control against the real guest machine below the CPU: the memory map
// (display counter, timers, keypad interrupt, DMA, sound) paced by the real
// cycle scheduler, with the frame pause wired as gba_system_top wires it and a
// host scanout model at the real clock ratio. The test drives the CPU port only
// to program registers and for side-effect-free reads. It checks that a step
// runs exactly one frame of guest time and raises exactly one VBlank, that the
// display counter, timers and interrupts hold still while frozen as scanout
// carries on, and that KEYINPUT and the keypad interrupt see only the latched
// keys. The CPU, bus and PPU are not part of this bench.
// Run: verilator --binary --timing -Wno-fatal +define+GBK_SIM +define+GBK_FRAME_CONTROL
//      +libext+.sv -y <each src/rtl subfolder> --top-module gba_frame_control_system_tb
//      src/tb/gba_frame_control_system_tb.sv
module gba_frame_control_system_tb;
    localparam integer FRAME_TICKS=280896;
    localparam real FRAME_NS=280896.0*4875.0/2048.0*4.0;
    reg host_clk=0,cpu_clk=0,video_clk=0,reset=1;
    always #1.075 host_clk=~host_clk;
    always #2 cpu_clk=~cpu_clk;
    always #6.5 video_clk=~video_clk;

    // Host scanout model: never paused, one dot per four GBA cycles.
    reg [8:0] dot_phase=0,host_dot=0;
    reg [7:0] host_line=0;
    always @(posedge video_clk) begin
        if(reset) begin dot_phase<=0;host_dot<=0;host_line<=0;end
        else if(dot_phase>=9'd375-9'd128) begin
            dot_phase<=dot_phase-(9'd375-9'd128);
            if(host_dot==307) begin host_dot<=0;host_line<=host_line==227 ? 8'd0 : host_line+1'b1;end
            else host_dot<=host_dot+1'b1;
        end else dot_phase<=dot_phase+9'd128;
    end

    reg req=0,write=0;
    reg [31:0] addr=0,wdata=0;
    reg [1:0] size=2;
    wire [31:0] rdata;
    wire ready;
    wire gba_tick,dma_allow,dma_active,dma_access,dma_write;
    wire [31:0] dma_addr;
    wire [1:0] dma_size;
    wire [15:0] waitcnt;
    wire [16:0] display_position;
    wire signed [15:0] audio_left,audio_right;
    wire [9:0] guest_keys;
    wire pause;
    reg in_menu=0,step_button=0,run_button=0;
    reg [9:0] pressed=0;
    reg bridge_wr=0;
    reg [31:0] bridge_wdata=0;

    gba_cycle_scheduler scheduler(.clk(cpu_clk),.reset,.cpu_req(1'b0),.cpu_ready(1'b0),.cpu_write(1'b0),
        .cpu_code(1'b0),.cpu_thumb(1'b0),.cpu_exec(1'b0),.cpu_irq(1'b0),.cpu_refill(1'b0),
        .cpu_addr(32'd0),.cpu_size(2'd0),.cpu_internal_cycles(4'd0),
        .dma_active,.dma_access,.dma_write,.dma_addr,.dma_size,.waitcnt,
        .gba_tick,.cpu_allow(),.dma_allow,.profile());
    // As in gba_bus: the memory map's stopped is the STOP or any guest pause.
    gba_memory_map #(.FAST_CPU(1),.NATIVE_TIMING(1)) dut(.clk(cpu_clk),.reset,.render_clk(cpu_clk),
        .bios_load_clk(cpu_clk),.bios_load_write(1'b0),.bios_load_addr(12'd0),.bios_load_wdata(32'd0),
        .save_load_write(1'b0),.save_load_addr(15'd0),.save_load_wdata(32'd0),
        .stopped(pause),.postflg(1'b0),.cpu_bus_lock(1'b0),.display_position,
        .gba_tick,.dma_timing_allow(dma_allow),.dma_timing_active(dma_active),.dma_timing_access(dma_access),
        .dma_timing_write(dma_write),.dma_timing_addr(dma_addr),.dma_timing_size(dma_size),.timing_waitcnt(waitcnt),
        .req,.write,.addr,.wdata,.size,.rdata,.ready,.audio_left,.audio_right,
        .cart_rdata(32'd0),.cart_ready(1'b0),.ewram_ready(1'b0),.ewram_rdata(32'd0),
        .controller_keys(guest_keys));
    gba_frame_control control(.host_clk,.cpu_clk,.video_clk,.reset,.in_menu,.step_button,.run_button,
        .keys_in(~pressed),.bridge_wr,.bridge_rd(1'b0),.endian_little(1'b1),.bridge_addr(32'h10000038),
        .bridge_wdata,.bridge_rdata(),.enabled(),.state_request(1'b0),.state_hold(1'b0),
        .guest_position(display_position),.host_position({host_line,host_dot}),.guest_keys,.pause);

    integer errors=0;
    task automatic fail(input string what);
        begin $display("FAIL at %0t: %s",$time,what);errors=errors+1;end
    endtask

    // Guest time is the scheduler's GBA cycle that reaches the peripherals.
    integer running_sound=0,guest_cycles=0,vblank_irqs=0,frozen_moves=0,frozen_irqs=0,frozen_sound=0,frozen_keypad=0;
    reg pause_previous=0,keypad_previous=0;
    reg [16:0] position_previous=0;
    always @(posedge cpu_clk) if(!reset) begin
        pause_previous<=pause;position_previous<=display_position;keypad_previous<=dut.keypad_irq;
        if(gba_tick && !pause) guest_cycles<=guest_cycles+1;
        if(!pause && audio_left!==0) running_sound=running_sound+1;
        if(dut.vblank_irq) vblank_irqs<=vblank_irqs+1;
        if(pause && pause_previous) begin
            if(display_position!==position_previous) frozen_moves=frozen_moves+1;
            if(dut.vblank_irq || dut.hblank_irq || dut.vcount_irq) frozen_irqs=frozen_irqs+1;
            if(audio_left!==0 || audio_right!==0) frozen_sound=frozen_sound+1;
            // A latched key may hold the level up, as holding it would; it
            // must not change while frozen.
            if(dut.keypad_irq!==keypad_previous) frozen_keypad=frozen_keypad+1;
        end
    end

    task automatic bus(input bit is_write,input [31:0] a,input [31:0] d,output [31:0] q);
        begin
            @(negedge cpu_clk);req=1;write=is_write;addr=a;wdata=d;size=2;
            do @(posedge cpu_clk);while(!ready);
            q=rdata;
            @(negedge cpu_clk);req=0;write=0;
        end
    endtask
    reg [31:0] q;
    task automatic read_timer(output [15:0] value);
        begin bus(0,32'h04000100,0,q);value=q[15:0];end
    endtask
    task automatic read_keys(output [9:0] value);
        begin bus(0,32'h04000130,0,q);value=q[9:0];end
    endtask
    task automatic wait_frozen(input string where);
        integer waited;
        begin
            waited=0;
            while(!(pause && control.hold) && waited<4*FRAME_TICKS*3) begin @(posedge cpu_clk);waited=waited+1;end
            repeat(20) @(posedge cpu_clk);
            if(!(pause && control.hold)) fail({where,": did not freeze"});
            else if(display_position[16:9]!=159 || dut.display_dot>1) begin
                $display("frozen at line %0d dot %0d",display_position[16:9],dut.display_dot);
                fail({where,": froze away from the start of line 159"});
            end
        end
    endtask
    // One step: GBA cycles, VBlank interrupts and timer 0 ticks over it.
    task automatic step(input string where);
        integer start_cycles,start_irqs;
        reg [15:0] t0,t1;
        begin
            read_timer(t0);
            start_cycles=guest_cycles;start_irqs=vblank_irqs;
            step_button=1;#(0.02*FRAME_NS);step_button=0;
            wait(!pause);
            wait_frozen(where);
            read_timer(t1);
            $display("%0t %s: %0d GBA cycles, %0d VBlank, timer +%0d",$time,where,
                guest_cycles-start_cycles,vblank_irqs-start_irqs,16'(t1-t0));
            if(guest_cycles-start_cycles<FRAME_TICKS-1 || guest_cycles-start_cycles>FRAME_TICKS+1)
                fail({where,": a step is not one frame of guest time"});
            if(vblank_irqs-start_irqs!=1) fail({where,": a step must raise one VBlank"});
            if(16'(t1-t0)!==16'(guest_cycles-start_cycles)) fail({where,": timer 0 did not count the stepped frame"});
        end
    endtask

    reg [15:0] t0,t1;
    reg [9:0] keys;
    reg [8:0] host_dot_seen;
    integer keypad_seen;
    initial begin
        repeat(10) @(posedge cpu_clk);
        @(negedge cpu_clk);reset=0;
        // Timer 0 counts every GBA cycle; VBlank interrupt; keypad interrupt on A.
        bus(1,32'h04000100,32'h00800000,q);
        bus(1,32'h04000004,32'h00000008,q);
        bus(1,32'h04000130,32'h40010000,q);
        // Sound on with channel 1 playing, so a frozen guest must be silenced.
        bus(1,32'h04000084,32'h00000080,q);
        bus(1,32'h04000080,32'h0000ff77,q);
        bus(1,32'h04000060,32'hf0800000,q);
        bus(1,32'h04000064,32'h00008400,q);
        #(1.3*FRAME_NS);
        if(pause) fail("paused before the setting is on");
        @(negedge host_clk);bridge_wdata=32'h01000000;bridge_wr=1;@(negedge host_clk);bridge_wr=0;
        wait_frozen("enable");

        // Frozen: the guest stands still while scanout runs on.
        read_timer(t0);host_dot_seen=host_dot;
        pressed=10'h001;#(0.4*FRAME_NS);pressed=0;    // tap A while frozen
        read_keys(keys);
        if(keys!==10'h3ff) fail("KEYINPUT changed while frozen");
        #(1.0*FRAME_NS);
        read_timer(t1);
        if(t1!==t0) fail("timer 0 moved while frozen");
        if(host_dot==host_dot_seen) fail("host scanout stopped");

        // The tapped A is played for the stepped frame: KEYINPUT and the
        // keypad interrupt see it then, and not before.
        keypad_seen=0;
        fork begin
            wait(!pause);
            repeat(1000) @(posedge cpu_clk);
            read_keys(keys);
            if(keys!==10'h3fe) fail("KEYINPUT does not show the latched A");
            keypad_seen=dut.keypad_irq;
        end join_none
        step("tapped A");
        if(!keypad_seen) fail("keypad interrupt did not see the latched A");
        read_keys(keys);
        if(keys!==10'h3fe) fail("latched keys must stay while frozen");
        step("no input");
        read_keys(keys);
        if(keys!==10'h3ff) fail("A not released on the next step");
        step("third");

        // Run on Y, then freeze again at the next freeze point.
        run_button=1;#(2.5*FRAME_NS);run_button=0;
        wait_frozen("after run");
        step("after run");

        // Y also plays the presses collected while frozen: a tapped A is in
        // KEYINPUT for the first frame on Y, and released after it while Y
        // stays held and the guest runs on.
        pressed=10'h001;#(0.4*FRAME_NS);pressed=0;#(0.3*FRAME_NS);
        keypad_seen=0;
        run_button=1;wait(!pause);
        repeat(1000) @(posedge cpu_clk);
        read_keys(keys);
        if(keys!==10'h3fe) fail("KEYINPUT does not show the A collected before Y");
        keypad_seen=dut.keypad_irq;
        #(1.2*FRAME_NS);
        read_keys(keys);
        if(pause) fail("froze with Y held");
        if(keys!==10'h3ff) fail("A not released after the first frame on Y");
        run_button=0;
        wait_frozen("after Y");
        if(!keypad_seen) fail("keypad interrupt did not see the A collected before Y");

        if(frozen_moves) fail("display counter moved while frozen");
        if(frozen_irqs) fail("display interrupt raised while frozen");
        if(frozen_sound || !running_sound) fail("sound not silent while frozen, or never audible");
        if(frozen_keypad) fail("keypad interrupt changed while frozen");
        if(errors) $fatal(1,"%0d system frame control checks failed",errors);
        $display("PASS: real memory map and scheduler: one frame of guest time and one VBlank per step, frozen machine, latched keys");
        $finish;
    end
    initial begin #(40*FRAME_NS);$fatal(1,"system frame control timeout");end
endmodule
