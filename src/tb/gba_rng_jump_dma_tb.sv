`timescale 1ns/1ps
// RNG jump against DMA on the real CPU: the ARM core, bus and memory map with
// the production parameters run a program from a slow cartridge model that
// steps the generator four times (the detector locks), then starts a
// repeating HBlank DMA into IWRAM and loops in ROM, so its instruction
// fetches keep a cartridge access in flight. It runs twice: first with the
// DMA's length patched to 512 words, then as assembled, one word. Frame control's freeze is
// modelled as in gba_rng_cpu_tb, with the drain request mask registered as
// core_top registers it.
//
// The freeze lands in the clock a DMA takes the bus from a CPU cartridge
// fetch. The memory map keeps that fetch's response for the CPU, which only
// takes it when it runs again, so the map as a whole never becomes idle while
// the guest is frozen. The jump needs only the IWRAM port. In the first run
// a jump asked for at once arrives while the DMA still runs and is ignored.
// In the second, one asked for once the DMA has ended must
// claim the guest, reach the target exactly and store it, then
// a Memories drain must still complete and the guest resume. No DMA may run
// while the jump does.
//
// Run from the repository root: verilator --binary --timing -Wno-fatal +define+GBK_SIM +define+GBK_POCKET
//     +define+GBK_SAVESTATE +define+GBK_FAST_FORWARD +define+GBK_CPU_OVERLAP
//     +define+GBK_SHARED_ARM_SHIFT +define+GBK_SHARED_ARM_ADD
//     +define+GBK_SHARED_THUMB_SHIFT +define+GBK_DMA_WORD_REUSE
//     +define+GBK_RNG_COUNTER +define+GBK_FRAME_COUNTER +define+GBK_RNG_JUMP +libext+.sv
//     -y <each src/rtl subdirectory> --top-module gba_rng_jump_dma_tb
//     src/rtl/overlay/gba_frame_counter.sv src/tb/gba_rng_jump_dma_tb.sv
module gba_rng_jump_dma_tb;
    reg clk=0,host_clk=0;
    always #12.5 clk=~clk;
    always #6.7 host_clk=~host_clk;
    reg reset=1,counter_reset=1;

    // The cartridge program, assembled from the source at the end of this
    // file (arm-none-eabi-as -mcpu=arm7tdmi, linked at 0x08000000).
    reg [31:0] rom[0:31];
    initial begin
        rom[0]=32'he59f0054;rom[1]=32'he59f1054;rom[2]=32'he5801000;rom[3]=32'he59f2050;
        rom[4]=32'he59f3050;rom[5]=32'he3a07004;rom[6]=32'he5901000;rom[7]=32'he0040291;
        rom[8]=32'he0844003;rom[9]=32'he5804000;rom[10]=32'he2577001;rom[11]=32'h1afffff9;
        rom[12]=32'he59f5034;rom[13]=32'he59f6034;rom[14]=32'he5856000;rom[15]=32'he59f6030;
        rom[16]=32'he5856004;rom[17]=32'he59f602c;rom[18]=32'he5856008;rom[19]=32'he2888001;
        rom[20]=32'he2899001;rom[21]=32'he28aa001;rom[22]=32'heafffffb;rom[23]=32'h03005d80;
        rom[24]=32'h00001234;rom[25]=32'h41c64e6d;rom[26]=32'h00006073;rom[27]=32'h040000d4;
        rom[28]=32'h03001000;rom[29]=32'h03001100;rom[30]=32'ha6000001;rom[31]=32'h00000000;
    end
    // A cartridge that answers 20 clocks after each request.
    localparam integer CART_LATENCY=20;
    wire cart_req,cart_streaming;
    wire [31:0] cart_addr;
    reg cart_ready=0;
    reg [31:0] cart_rdata=0;
    integer cart_wait=0;
    always @(posedge clk)begin
        cart_ready<=0;
        if(cart_req && !cart_ready)begin
            if(cart_wait>=CART_LATENCY)begin cart_ready<=1;cart_rdata<=rom[cart_addr[6:2]];cart_wait<=0;end
            else cart_wait<=cart_wait+1;
        end else if(!cart_req)cart_wait<=0;
    end

    // ------------------------------------------------------------ the design
    reg state_cpu_request=0,state_dma_request=0;
    wire state_cpu_quiescent,state_dma_quiescent,state_held,state_bulk_ready,state_bulk_response;
    wire [31:0] bulk_rdata,debug_pc;
    wire [6:0] read_tap;
    wire [50:0] write_tap;
    wire [31:0] ram_rdata;
    // Frame control's freeze, as in gba_rng_cpu_tb.
    reg want_freeze=0,hold=0,frozen=0;
    wire jumping,jump_write,jump_written,jump_idle;
    wire [12:0] jump_index;
    wire [31:0] jump_value;
    reg masked_request=0;
    always @(posedge clk)masked_request<=state_cpu_request && !jumping;
    wire hold_next=jumping ? hold : want_freeze;
    always @(posedge clk)begin hold<=hold_next;frozen<=hold_next && !masked_request;end
    gba_bus #(.RESET_PC(32'h08000000),.EXTERNAL_EWRAM(1'b0),.RENDER_SCHEDULER(1'b1),.NATIVE_TIMING(1'b1),
        .BLOCK_OAM(1'b1),.FAST_CPU(1),.EXECUTION_LOOKAHEAD(16),.EARLY_CART_RESPONSE(1)) bus(
        .clk,.render_clk(clk),.reset,.fast_forward(1'b0),.fast_forward_speed(2'd1),
        .state_cpu_request(masked_request),.state_dma_request,.state_hold(1'b0),.state_reg_write(1'b0),
        .state_cpu_quiescent,.state_dma_quiescent,.state_held,
        .state_bulk_valid(1'b0),.state_bulk_write(1'b0),.state_bulk_response_ready(1'b0),
        .state_bulk_addr(32'd0),.state_bulk_wdata(32'd0),
        .state_bulk_ready,.state_bulk_response,.state_bulk_rdata(bulk_rdata),
        .stop_resync_pause(frozen),
        .rng_jump_write(jump_write),.rng_jump_index(jump_index),.rng_jump_value(jump_value),
        .rng_jump_done(jump_written),.rng_jump_idle(jump_idle),
        .bios_load_clk(clk),.bios_load_reset(1'b0),.bios_load_write(1'b0),.bios_load_addr(12'd0),
        .bios_load_wdata(32'd0),
        .cart_rdata,.cart_ready,.cart_req,.cart_addr,.cart_streaming,
        .rng_read_tap(read_tap),.rng_write_tap(write_tap),.rng_ram_rdata(ram_rdata),.debug_pc);
    wire unlock,advance,back,seed,video_rng;
    wire [31:0] video_bcd;
    wire jump_request,jump_done,jump_ready,jump_step;
    wire [23:0] jump_target;
    reg bridge_wr=0;
    reg [31:0] bridge_addr=0,bridge_wr_data=0;
    gba_rng_jump_setting jump_setting(.host_clk,.bridge_wr,.bridge_endian_little(1'b0),.bridge_addr,
        .bridge_wr_data,.cpu_clk(clk),.request(jump_request),.target(jump_target),.done(jump_done));
    gba_rng_detector detector(.clk,.unlock,.read_tap,.write_tap,.ram_rdata,
        .jump_step,.jump_ready,.jump_index,.jump_value,.advance,.back,.seed);
    gba_frame_counter counter(.cpu_clk(clk),.reset(counter_reset),.pc(debug_pc),.guest_line(8'd0),
        .state_restore(1'b0),.show_rng(1'b1),.rng_advance(advance),.rng_back(back),.rng_seed(seed),.unlock,
        .jump_request,.jump_target,.jump_done,.frozen,.state_request(state_cpu_request),
        .jump_ready,.jump_idle,.jump_step,.jump_write,.jump_written,.jumping,
        .video_clk(clk),.video_bcd,.video_rng);

    localparam [31:0] MULTIPLIER=32'h41C64E6D,INCREMENT=32'h00006073,SEED=32'h00001234;
    localparam [12:0] RNG_INDEX=13'(32'h03005D80>>2);
    function automatic [31:0] lcg_steps(input [31:0] x,input integer steps);
        begin for(integer n=0;n<steps;n=n+1)x=x*MULTIPLIER+INCREMENT;lcg_steps=x;end
    endfunction
    function automatic [31:0] ram(input [12:0] index);ram=bus.memory.iwram_storage.mem[index];endfunction
    task automatic bridge_write(input [31:0] addr,input [31:0] data);
        begin @(negedge host_clk);bridge_addr=addr;bridge_wr_data=data;bridge_wr=1;@(negedge host_clk);bridge_wr=0;end
    endtask
    integer dma_during_jump=0,guest_ran=0,fetches=0;
    always @(posedge clk)begin
        if(jumping && bus.memory.dma_active)dma_during_jump<=dma_during_jump+1;
        if(jumping && !frozen)guest_ran<=guest_ran+1;
        if(!want_freeze && cart_ready)fetches<=fetches+1;
    end

    localparam integer TARGET=30;
    integer waited;
    // Start the program, wait for its four steps to lock, then freeze as a
    // DMA takes the bus from a CPU cartridge fetch.
    task automatic run_and_freeze;
        begin
            @(negedge clk);reset=1;counter_reset=1;want_freeze=0;
            repeat(20)@(negedge clk);reset=0;counter_reset=0;
            waited=0;
            while(!(detector.locked && counter.count==32'h4) && waited<200000)begin @(negedge clk);waited=waited+1;end
            if(waited>=200000)$fatal(1,"no lock after four steps");
            waited=0;
            do begin @(negedge clk);waited=waited+1;end
            while(!(bus.memory.dma_active && bus.memory.cart_port_busy && !bus.memory.cart_owner_dma) && waited<200000);
            if(waited>=200000)$fatal(1,"no DMA took the bus from a CPU cartridge fetch");
            want_freeze=1;
        end
    endtask
    initial begin
        // A 512-word DMA: the jump, asked for at once, arrives while it runs
        // and is ignored.
        rom[30]=32'ha6000200;
        run_and_freeze();
        begin
            reg active_at_request;
            bridge_write(32'h1000003C,0);bridge_write(32'h10000040,TARGET);bridge_write(32'h10000044,1);
            while(!jump_request)@(negedge clk);
            active_at_request=bus.memory.dma_active;
            waited=0;
            do begin
                @(negedge clk);waited=waited+1;
                if(jumping)$fatal(1,"a jump started while a DMA ran");
            end while((jump_request || jump_setting.outstanding) && waited<20000);
            if(!active_at_request)$fatal(1,"not the case under test: the DMA ended before the request arrived");
            if(counter.count!==32'h4)$fatal(1,"an ignored jump moved the count: %h",counter.count);
        end
        // The one-word DMA, as assembled: its cartridge response is kept.
        rom[30]=32'ha6000001;
        run_and_freeze();
        repeat(400)@(negedge clk);
        if(!frozen || bus.memory.dma_active || !bus.memory.cart_cpu_response_valid || bus.memory.state_transactions_idle)
            $fatal(1,"not the case under test: frozen %0d, DMA %0d, kept response %0d, map idle %0d",frozen,
                bus.memory.dma_active,bus.memory.cart_cpu_response_valid,bus.memory.state_transactions_idle);
        // The jump: claimed, exact, stored.
        bridge_write(32'h10000044,1);
        waited=0;
        do begin @(negedge clk);waited=waited+1;end while((jump_request || jump_setting.outstanding) && waited<20000);
        if(waited>=20000)$fatal(1,"the jump was not answered: jumping %0d, store %0d",jumping,jump_write);
        repeat(8)@(negedge clk);
        if(counter.count!==32'h30 || ram(RNG_INDEX)!==lcg_steps(SEED,TARGET) || detector.value!==ram(RNG_INDEX))
            $fatal(1,"jump with a kept cartridge response: count %h, word %h, value %h, model %h",
                counter.count,ram(RNG_INDEX),detector.value,lcg_steps(SEED,TARGET));
        // A Memories drain then completes, and the guest resumes once the
        // drain and the freeze end.
        @(negedge clk);state_cpu_request=1;state_dma_request=1;
        waited=0;
        while(!(state_cpu_quiescent && state_dma_quiescent) && waited<20000)begin @(negedge clk);waited=waited+1;end
        if(waited>=20000)$fatal(1,"the Memories drain did not complete after the jump");
        @(negedge clk);state_cpu_request=0;state_dma_request=0;fetches=0;want_freeze=0;
        repeat(5000)@(negedge clk);
        if(frozen || fetches<20)$fatal(1,"the guest did not resume: %0d cartridge fetches",fetches);
        if(dma_during_jump || guest_ran)$fatal(1,"%0d DMA clocks and %0d guest clocks during the jump",dma_during_jump,guest_ran);
        $display("PASS: RNG jump with a DMA-held cartridge response: ignored while the DMA runs, claimed on a free IWRAM port, exact at %0d, stored; Memories drain and resume after it",TARGET);
        $finish;
    end
    initial begin #(20_000_000);$fatal(1,"timeout");end
endmodule

// ------------------------------------------------ cartridge program
//     .arm
//     .global _start
// _start:
//     ldr r0,=0x03005D80      @ the generator's word
//     ldr r1,=0x1234          @ seed
//     str r1,[r0]
//     ldr r2,=0x41C64E6D
//     ldr r3,=0x6073
//     mov r7,#4
// step:                       @ four generator steps: the detector locks
//     ldr r1,[r0]
//     mul r4,r1,r2
//     add r4,r4,r3
//     str r4,[r0]
//     subs r7,r7,#1
//     bne step
//     ldr r5,=0x040000D4      @ DMA3: 0x03001000 to 0x03001100, one word,
//     ldr r6,=0x03001000      @ 32-bit, repeated at every HBlank
//     str r6,[r5]
//     ldr r6,=0x03001100
//     str r6,[r5,#4]
//     ldr r6,=0xA6000001
//     str r6,[r5,#8]
// loop:                       @ run from ROM, fetching from the cartridge
//     add r8,r8,#1
//     add r9,r9,#1
//     add r10,r10,#1
//     b loop
//     .ltorg
