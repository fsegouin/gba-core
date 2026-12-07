`timescale 1ns/1ps
// Frame counter and frame control together, against the real guest machine
// below the CPU: the memory map (display counter, keypad, Memories register
// restore) paced by the real cycle scheduler, the frame pause wired as
// gba_system_top wires it, the counter wired as core_top wires it, and a host
// scanout model at the real clock ratio. A Memories copy is modelled by its
// two execution-clock signals: the drain request, during which the guest
// runs, then the park, which freezes the peripherals while registers are
// written. The CPU is not part of this bench: the test drives the program
// counter the counter watches and uses the CPU port only for reads.
//
// Checks: each step moves the count by exactly one; it holds while frozen,
// across a Memories save taken while frozen and through the resync wait; the
// guest's keys hold through that save; the entry point, a register restore
// and a guest reset each zero it; frozen with count N, exactly N VBlank
// interrupts have been raised since the count started.
//
// With GBK_RNG_COUNTER (and GBK_POCKET, whose IWRAM write port it taps), the
// RNG advance counter is wired as core_top wires it, to the memory map's own
// taps, and the test replays the generator's access pattern through the CPU
// port: IWRAM load (cache miss and hit), ROM literal loads answered by a
// one-clock cartridge model, IWRAM store; with other traffic, a DMA seed, a
// byte store, a Memories copy between a load and its store, and a freeze.
// Run: verilator --binary --timing -Wno-fatal +define+GBK_SIM +define+GBK_SAVESTATE
//      +define+GBK_FRAME_CONTROL +libext+.sv -y <each src/rtl subfolder>
//      --top-module gba_frame_counter_control_tb src/tb/gba_frame_counter_control_tb.sv
//      (RNG check: add +define+GBK_POCKET +define+GBK_FRAME_COUNTER +define+GBK_RNG_COUNTER)
module gba_frame_counter_control_tb;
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
    // Memories copy: request (drain, guest runs), hold (parked), register writes.
    reg state_request=0,state_hold=0,state_reg_write=0;
    reg [15:0] state_reg_addr=0;
    reg [31:0] state_reg_wdata=0;
    reg [31:0] pc=0;
`ifdef GBK_RNG_COUNTER
    reg fetch=0,show_rng=0;
    wire cart_req;
    wire [31:0] cart_addr;
    wire [6:0] rng_read_tap;
    wire [50:0] rng_write_tap;
    wire [31:0] rng_ram_rdata;
    // The generator's literal pool at 0x08000100; one clock per ROM read.
    reg rom_ready=0;
    reg [31:0] rom_data=0;
    always @(posedge cpu_clk) begin
        rom_ready<=cart_req && !rom_ready;
        rom_data<=cart_addr==32'h100 ? 32'h41C64E6D : cart_addr==32'h104 ? 32'h00006073 : cart_addr;
    end
`endif

    gba_cycle_scheduler scheduler(.clk(cpu_clk),.reset,.cpu_req(1'b0),.cpu_ready(1'b0),.cpu_write(1'b0),
        .cpu_code(1'b0),.cpu_thumb(1'b0),.cpu_exec(1'b0),.cpu_irq(1'b0),.cpu_refill(1'b0),
        .cpu_addr(32'd0),.cpu_size(2'd0),.cpu_internal_cycles(4'd0),
        .dma_active,.dma_access,.dma_write,.dma_addr,.dma_size,.waitcnt,
        .gba_tick,.cpu_allow(),.dma_allow,.profile());
    gba_memory_map #(.FAST_CPU(1),.NATIVE_TIMING(1)) dut(.clk(cpu_clk),.reset,.render_clk(cpu_clk),
        .state_dma_request(state_request),.state_hold,.state_reg_write,.state_reg_addr,.state_reg_wdata,
        .state_cpu_lookup_addr(32'd0),.state_cpu_lookup_idle(1'b1),
        .state_save_raw_access(1'b0),.state_save_raw_eeprom(1'b0),
        .bios_load_clk(cpu_clk),.bios_load_write(1'b0),.bios_load_addr(12'd0),.bios_load_wdata(32'd0),
        .save_load_write(1'b0),.save_load_addr(15'd0),.save_load_wdata(32'd0),
        .stopped(pause),.postflg(1'b0),.cpu_bus_lock(1'b0),.display_position,
        .gba_tick,.dma_timing_allow(dma_allow),.dma_timing_active(dma_active),.dma_timing_access(dma_access),
        .dma_timing_write(dma_write),.dma_timing_addr(dma_addr),.dma_timing_size(dma_size),.timing_waitcnt(waitcnt),
        .req,.write,.addr,.wdata,.size,.rdata,.ready,.audio_left,.audio_right,
`ifdef GBK_RNG_COUNTER
        .cpu_code(fetch),.rng_read_tap,.rng_write_tap,.rng_ram_rdata,
        .cart_req,.cart_addr,.cart_rdata(rom_data),.cart_ready(rom_ready),
`else
        .cart_rdata(32'd0),.cart_ready(1'b0),
`endif
        .ewram_ready(1'b0),.ewram_rdata(32'd0),
        .controller_keys(guest_keys));
    gba_frame_control control(.host_clk,.cpu_clk,.video_clk,.reset,.in_menu,.step_button,.run_button,
        .keys_in(~pressed),.bridge_wr,.bridge_rd(1'b0),.endian_little(1'b1),.bridge_addr(32'h10000038),
        .bridge_wdata,.bridge_rdata(),.enabled(),.state_request,.state_hold,
        .guest_position(display_position),.host_position({host_line,host_dot}),.guest_keys,.pause);
    // As core_top: the guest reset released in the execution clock.
    wire counter_reset;
    gba_reset_sync counter_reset_sync(.clk(cpu_clk),.reset_in(reset),.reset_out(counter_reset));
    wire [31:0] video_bcd;
    wire video_rng,counter_unlock;
`ifdef GBK_RNG_COUNTER
    wire rng_advance,rng_back,rng_seed;
    gba_rng_detector rng_detector(.clk(cpu_clk),.unlock(counter_unlock),.read_tap(rng_read_tap),
        .write_tap(rng_write_tap),.ram_rdata(rng_ram_rdata),.advance(rng_advance),.back(rng_back),.seed(rng_seed));
`endif
    gba_frame_counter counter(.cpu_clk,.reset(counter_reset),.pc,.guest_line(display_position[16:9]),
        .state_restore(state_reg_write),
`ifdef GBK_RNG_COUNTER
        .show_rng,.rng_advance,.rng_back,.rng_seed,
`else
        .show_rng(1'b0),.rng_advance(1'b0),.rng_back(1'b0),.rng_seed(1'b0),
`endif
        .unlock(counter_unlock),.video_clk,.video_bcd,.video_rng);

    integer errors=0;
    task automatic fail(input string what);
        begin $display("FAIL at %0t: %s",$time,what);errors=errors+1;end
    endtask

    // VBlank interrupts since the count last started, and anything that moves
    // while the guest stands frozen at its freeze point.
    integer vblanks=0,frozen_count_moves=0,frozen_key_changes=0;
    reg [31:0] count_previous=0;
    reg [9:0] keys_previous=10'h3ff;
    reg held_previous=0,mode_previous=0;
    always @(posedge cpu_clk) if(!reset) begin
        count_previous<=counter.count;keys_previous<=guest_keys;held_previous<=control.hold;
        mode_previous<=counter.mode;
        if(dut.vblank_irq) vblanks<=vblanks+1;
        if(control.hold && held_previous) begin
            // A Memory load and a change between frames and RNG advances
            // zero it on purpose.
            if(counter.count!==count_previous && !state_hold && counter.mode===mode_previous)
                frozen_count_moves=frozen_count_moves+1;
            if(guest_keys!==keys_previous) begin
                $display("%0t: guest keys %h -> %h while frozen (Memories request %0d)",
                    $time,keys_previous,guest_keys,state_request);
                frozen_key_changes=frozen_key_changes+1;
            end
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
    task automatic wait_frozen(input string where);
        integer waited;
        begin
            waited=0;
            while(!(pause && control.hold) && waited<4*FRAME_TICKS*3) begin @(posedge cpu_clk);waited=waited+1;end
            repeat(20) @(posedge cpu_clk);
            if(!(pause && control.hold)) fail({where,": did not freeze"});
            else if(display_position[16:9]!=159) fail({where,": froze away from line 159"});
        end
    endtask
    // The count in the execution clock and, once crossed, in the video clock.
    task automatic expect_count(input [31:0] value,input string where);
        begin
            repeat(40) @(posedge video_clk);
            if(counter.count!==value || video_bcd!==value || video_rng!==0) begin
                $display("%s: count %h, video %h, expected %h",where,counter.count,video_bcd,value);
                fail({where,": wrong count"});
            end
        end
    endtask
    // Frozen with count N, the frame on screen is the one the next VBlank
    // start completes: N VBlank interrupts have been raised since the start.
    task automatic expect_relation(input string where);
        begin
            if(vblanks!=counter.count) begin
                $display("%s: %0d VBlank interrupts since the start, count %h",where,vblanks,counter.count);
                fail({where,": count and VBlank interrupts disagree"});
            end
        end
    endtask
    task automatic enter_cartridge;
        begin
            @(negedge cpu_clk);pc=32'h08000000;
            repeat(3) @(negedge cpu_clk);pc=32'h080000c0;vblanks=0;
        end
    endtask
    task automatic step(input string where);
        reg [31:0] count_before;
        begin
            count_before=counter.count;
            step_button=1;#(0.02*FRAME_NS);step_button=0;
            wait(!pause);
            wait_frozen(where);
            expect_count(32'(count_before+1),where);
            expect_relation(where);
        end
    endtask
    // A Memories copy taken while frozen: the freeze yields to the drain
    // request, the guest drains for a while, then is parked; `restore` writes
    // the display position register while parked, as a Memory load does.
    task automatic memories(input bit restore,input [7:0] line,input string where);
        begin
            @(negedge cpu_clk);state_request=1;
            wait(!pause);
            repeat(300) @(negedge cpu_clk);   // drain: the guest runs
            state_hold=1;
            repeat(1000) @(negedge cpu_clk);
            // A load writes the image's registers in order; the display
            // position (0x0616) is followed by the display interrupt flags
            // (0x0617) and the later groups, so it is never the last write.
            if(restore) begin
                state_reg_addr=16'h0616;state_reg_wdata={4'd0,line,9'd0,11'd0};state_reg_write=1;
                @(negedge cpu_clk);state_reg_write=0;
                repeat(40) @(negedge cpu_clk);
                state_reg_addr=16'h0617;state_reg_wdata=0;state_reg_write=1;
                @(negedge cpu_clk);state_reg_write=0;
            end
            repeat(1000) @(negedge cpu_clk);
            state_hold=0;state_request=0;
            wait_frozen(where);
        end
    endtask

`ifdef GBK_RNG_COUNTER
    function automatic [31:0] lcg(input [31:0] x);
        lcg=x*32'h41C64E6D+32'h00006073;
    endfunction
    task automatic bus_sized(input bit is_write,input [31:0] a,input [31:0] d,input [1:0] width);
        begin
            @(negedge cpu_clk);req=1;write=is_write;addr=a;wdata=d;size=width;
            do @(posedge cpu_clk);while(!ready);
            @(negedge cpu_clk);req=0;write=0;size=2;
        end
    endtask
    // One generator call: load (twice when `again`, the second from the
    // IWRAM cache), the two literal loads around the multiply, the store.
    // `burst` IWRAM words are pushed and popped by an interrupt meanwhile.
    task automatic rng_step(input [31:0] variable,input bit again,input integer burst);
        reg [31:0] x,literal;
        begin
            bus(0,variable,0,x);
            if(again) bus(0,variable,0,x);
            bus(0,32'h08000100,0,literal);
            if(literal!==32'h41C64E6D) fail("ROM literal");
            repeat(3) @(negedge cpu_clk);
            for(integer n=0;n<burst;n=n+1) bus(1,32'h03007F00-4*n,$urandom,q);
            if(burst>0) begin fetch=1;bus(0,32'h03000400,0,q);fetch=0;bus(0,32'h03007E40,0,q);end
            for(integer n=burst-1;n>=0;n=n-1) bus(0,32'h03007F00-4*n,0,q);
            bus(0,32'h08000104,0,literal);
            if(literal!==32'h00006073) fail("ROM literal");
            bus(1,variable,lcg(x),q);
        end
    endtask
    task automatic expect_advances(input integer value,input string where);
        begin
            repeat(8) @(posedge cpu_clk);
            if(!counter.mode || counter.count!==32'(((value/10)%10)<<4 | value%10)) begin
                $display("%s: RNG count %h (mode %0d), expected %0d",where,counter.count,counter.mode,value);
                fail({where,": wrong RNG advance count"});
            end
        end
    endtask
    // The variable read back through the bus must be `steps` generator
    // steps from `seed_value`: the count and the real memory agree.
    task automatic expect_memory(input [31:0] seed_value,input integer steps,input string where);
        reg [31:0] x;
        begin
            x=seed_value;
            for(integer n=0;n<steps;n=n+1) x=lcg(x);
            bus(0,32'h03005D80,0,q);
            if(q!==x) fail({where,": variable is not the model's value"});
            expect_advances(steps,where);
        end
    endtask
    task automatic rng_checks;
        reg [31:0] x;
        begin
            // Frame control off, the game restarts and clears its RAM.
            @(negedge host_clk);bridge_wdata=32'h00000000;bridge_wr=1;@(negedge host_clk);bridge_wr=0;
            wait(!pause);
            // Choosing RNG advances mid-game restarts the one count at 0.
            if(counter.count==0) fail("no frames counted before choosing RNG");
            show_rng=1;
            repeat(4) @(posedge cpu_clk);
            if(!counter.mode || counter.count!==0) fail("choosing RNG advances did not restart the count");
            enter_cartridge();
            for(integer n=0;n<64;n=n+1) bus(1,32'h03005D00+4*n,0,q);
            expect_advances(0,"RNG after the clear");
            // The first step's load is followed at once by an instruction
            // fetch of another word: the detector takes the load's contents
            // from the RAM's output register, not from what the CPU port
            // shows by then.
            bus(1,32'h03005D84,32'h0BADF00D,q);fetch=1;bus(0,32'h03005D84,0,q);fetch=0;
            bus(0,32'h03005D80,0,x);fetch=1;bus(0,32'h03005D84,0,q);fetch=0;
            bus(0,32'h08000100,0,q);bus(0,32'h08000104,0,q);
            bus(1,32'h03005D80,lcg(x),q);
            repeat(4) @(posedge cpu_clk);
            if(!rng_detector.locked || rng_detector.index!==13'(32'h5D80>>2)) fail("RNG lock on the real bus");
            expect_memory(0,1,"first generator step");
            for(integer n=0;n<6;n=n+1) begin
                bus(1,32'h03005D00+4*n,$urandom,q);bus(0,32'h03005D20+4*n,0,q);
                rng_step(32'h03005D80,n%2,n%3==0 ? 5 : 0);
            end
            expect_memory(0,7,"steps with traffic and interrupts");
            repeat(40) @(posedge video_clk);
            if(video_bcd!==32'h7 || video_rng!==1) fail("RNG count on the video side");
            // Frames pass without moving the RNG count.
            #(1.2*FRAME_NS);
            expect_advances(7,"frames in RNG mode");
            // CPU seed, then a byte store into the variable, which also
            // releases the lock until the next step finds it again.
            bus(1,32'h03005D80,32'h00C0FFEE,q);
            expect_advances(0,"CPU seed");
            rng_step(32'h03005D80,1,0);rng_step(32'h03005D80,0,0);
            expect_memory(32'h00C0FFEE,2,"steps after a CPU seed");
            bus_sized(1,32'h03005D81,32'h000000A5,0);
            expect_advances(0,"byte store");
            if(rng_detector.locked) fail("a byte store kept the RNG lock");
            bus(0,32'h03005D80,0,x);
            rng_step(32'h03005D80,0,0);
            expect_memory(x,1,"step after a byte store");
            // DMA 3 copies a seed word into the variable.
            bus(1,32'h03005E00,32'h5EED5EED,q);
            bus(1,32'h040000D4,32'h03005E00,q);bus(1,32'h040000D8,32'h03005D80,q);
            bus(1,32'h040000DC,32'h84000001,q);
            repeat(200) @(posedge cpu_clk);
            expect_advances(0,"DMA seed");
            rng_step(32'h03005D80,0,0);
            expect_memory(32'h5EED5EED,1,"step after a DMA seed");
            // A Memory load: with the guest held, a register write zeroes the
            // count and the RAM image rewrites the variable through the real
            // port, here with the generator one step further on (a Memory
            // saved one call later), which is not an advance. The lock stays;
            // then a copy while held lands between the next step's load and
            // store, and that step counts from the loaded value.
            bus(0,32'h03005D80,0,x);
            @(negedge cpu_clk);state_hold=1;state_reg_write=1;@(negedge cpu_clk);state_reg_write=0;
            bus(1,32'h03005D80,lcg(x),q);
            @(negedge cpu_clk);state_hold=0;
            expect_advances(0,"Memory load");
            if(!rng_detector.locked) fail("Memory load released the RNG lock");
            bus(0,32'h03005D80,0,q);
            if(q!==lcg(x)) fail("loaded variable");
            bus(0,32'h03005D80,0,x);
            @(negedge cpu_clk);state_hold=1;
            for(integer n=0;n<16;n=n+1) bus(0,32'h03005C00+4*n,0,q);
            @(negedge cpu_clk);state_hold=0;
            bus(0,32'h08000100,0,q);bus(0,32'h08000104,0,q);
            bus(1,32'h03005D80,lcg(x),q);
            expect_memory(x,1,"step across a Memories copy");
            // Frozen by frame control: no guest accesses, the count holds.
            @(negedge host_clk);bridge_wdata=32'h01000000;bridge_wr=1;@(negedge host_clk);bridge_wr=0;
            wait_frozen("RNG freeze");
            #(1.5*FRAME_NS);
            expect_advances(1,"frozen");
            // Back to frames while frozen: the count restarts at 0 and holds.
            show_rng=0;
            repeat(4) @(posedge cpu_clk);
            if(counter.mode || counter.count!==0) fail("choosing frames did not restart the count");
            #(1.2*FRAME_NS);
            expect_count(0,"frames count while frozen");
        end
    endtask
`endif
    initial begin
        repeat(10) @(posedge cpu_clk);
        @(negedge cpu_clk);reset=0;
        bus(1,32'h04000004,32'h00000008,q);  // VBlank interrupt on
        // BIOS logo frames: no count until the entry point.
        #(2.2*FRAME_NS);
        expect_count(0,"BIOS frames");
        enter_cartridge();
        #(3.0*FRAME_NS);
        if(counter.count<2 || counter.count>4) fail("live frames do not count");

        // Frame control on: the count stands still while frozen.
        @(negedge host_clk);bridge_wdata=32'h01000000;bridge_wr=1;@(negedge host_clk);bridge_wr=0;
        wait_frozen("enable");
        expect_relation("enable");
        q=counter.count;
        #(2.0*FRAME_NS);
        expect_count(q,"frozen");
        repeat(4) step("step");

        // A Memories save while frozen: held count and held keys. A is held
        // on the Pocket, so a guest that saw live keys would see it.
        pressed=10'h001;#(0.2*FRAME_NS);
        q=counter.count;
        memories(0,0,"Memories save");
        expect_count(q,"after a Memories save");
        expect_relation("after a Memories save");
        pressed=0;
        step("step after the save");

        // A Memory load moving the guest mid-frame zeroes the count; the
        // guest runs on to its freeze point without a VBlank start.
        memories(1,8'd100,"Memory load mid-frame");
        expect_count(0,"after a mid-frame load");
        vblanks=0;
        step("first step after a load");
        // A Memory saved on the VBlank line and loaded while frozen: the
        // jump from 159 to 160 is the restore, not a frame of play.
        memories(1,8'd160,"Memory load on line 160");
        expect_count(0,"after a load on line 160");
        vblanks=0;
        step("first step after the second load");

        // The game soft-resets partway through a stepped frame.
        step_button=1;#(0.02*FRAME_NS);step_button=0;
        wait(!pause);
        wait(display_position[16:9]==8'd200);
        enter_cartridge();
        wait_frozen("soft reset");
        expect_count(0,"soft reset during a step");
        step("step after the soft reset");

        // Guest reset while frozen: zero, and no count through the BIOS.
        @(negedge host_clk);reset=1;#(0.1*FRAME_NS);@(negedge cpu_clk);reset=0;
        bus(1,32'h04000004,32'h00000008,q);  // the reset cleared DISPSTAT
        vblanks=0;
        wait_frozen("after reset");
        expect_count(0,"after a guest reset");
        step_button=1;#(0.02*FRAME_NS);step_button=0;
        wait(!pause);wait_frozen("BIOS step");
        expect_count(0,"BIOS frame stepped");
        enter_cartridge();
        step("first game step");

`ifdef GBK_RNG_COUNTER
        rng_checks();
`endif
        if(frozen_count_moves) fail("the count moved while frozen");
        if(frozen_key_changes) fail("the guest keys changed while frozen");
        if(errors) $fatal(1,"%0d frame counter with frame control checks failed",errors);
`ifdef GBK_RNG_COUNTER
        $display("PASS: frame counter with frame control: one count per step, held while frozen and through a Memories save, zeroed by entry, load and reset; RNG advances through the real memory map");
`else
        $display("PASS: frame counter with frame control: one count per step, held while frozen and through a Memories save, zeroed by entry, load and reset");
`endif
        $finish;
    end
    initial begin #(60*FRAME_NS);$fatal(1,"frame counter with frame control timeout");end
endmodule
