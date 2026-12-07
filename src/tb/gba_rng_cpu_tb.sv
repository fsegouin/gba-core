`timescale 1ns/1ps
// RNG advance counter on the real CPU: the ARM core, bus and memory map with
// the production parameters run a generator program from a cartridge model,
// with gba_rng_detector and gba_frame_counter on the real taps. Oracle: the
// count must equal the generator's position, the LCG distance from the last
// seed (or Memory load) to the word's contents. Covered: compiled Thumb calls
// back to back, a tight inline pair, a multiply-accumulate pair run from
// IWRAM (the closest two steps can be), normal speed and fast-forward,
// generator loads that hit and miss the IWRAM cache, timer interrupts that
// read IWRAM and step the generator once or twice inside a main-side call,
// a seed, Memory loads of the running machine at random points (half of
// them between a call's load and its store, some with the generator one
// step further on, as a Memory saved one call later), and a guest reset
// after which code run from IWRAM is the first to step the generator. A load
// rewrites IWRAM through the state port while the guest is held.
//
// A load that catches a call raced by two interrupt steps puts the generator
// one step behind the loaded value when the call's late store lands. The
// count cannot go below 0, so it then stays one ahead; the bench checks that
// exact offset for those loads and reports how many there were.
//
// With GBK_RNG_JUMP the RNG jump runs on the same machine afterwards: the
// jump setting, the frame counter's jump and the detector's steps wired as
// core_top wires them, the store through the bus's state port, and frame
// control modelled by its freeze (the guest pause), which a jump holds and
// which yields to a Memories drain only when no jump masks it (the mask is
// registered, as in core_top). The guest
// freezes at random points of the program, jumps to random targets, then
// resumes. Exact: the word holds the model's value at the target, the count
// reads the target, and the routine's next call stores the step after it and
// counts target + 1. A freeze between a call's load and its store refuses
// the jump (the late store would undo it); the bench checks that each refusal
// is one of those and that nothing changed. Also: a step (the freeze lifted)
// and a Memory load asked for while a jump runs wait for it, and the guest
// never runs while a jump does. With interrupts stepping the generator inside
// a main-side call, a freeze after the interrupt's store and before the
// call's late store cannot be seen: that late store then undoes the jump and
// counts as a seed. The bench counts those and checks each is exactly that.
//
// Run from the repository root: verilator --binary --timing -Wno-fatal +define+GBK_SIM +define+GBK_POCKET
//     +define+GBK_SAVESTATE +define+GBK_FAST_FORWARD +define+GBK_CPU_OVERLAP
//     +define+GBK_SHARED_ARM_SHIFT +define+GBK_SHARED_ARM_ADD
//     +define+GBK_SHARED_THUMB_SHIFT +define+GBK_DMA_WORD_REUSE
//     +define+GBK_RNG_COUNTER +define+GBK_FRAME_COUNTER +libext+.sv
//     -y <each src/rtl subdirectory> --top-module gba_rng_cpu_tb src/tb/gba_rng_cpu_tb.sv
//     (RNG jump: add +define+GBK_RNG_JUMP)
module gba_rng_cpu_tb;
    reg clk=0;
    always #12.5 clk=~clk;
    reg reset=1;
    reg fast_forward=0;
    reg [1:0] fast_forward_speed=2;
    // The cartridge program and the BIOS's interrupt entry, assembled from
    // the sources at the end of this file (arm-none-eabi-as -mcpu=arm7tdmi,
    // linked at 0x08000000 and 0x00000000).
    reg [31:0] rom[0:4095];
    reg [31:0] bios[0:4095];
    initial begin
        for(integer n=0;n<4096;n=n+1)begin rom[n]=0;bios[n]=0;end
        rom[0]=32'hea00002e;rom[1]=32'h00000000;rom[2]=32'h00000000;rom[3]=32'h00000000;rom[4]=32'h00000000;rom[5]=32'h00000000;rom[6]=32'h00000000;rom[7]=32'h00000000;
        rom[8]=32'h00000000;rom[9]=32'h00000000;rom[10]=32'h00000000;rom[11]=32'h00000000;rom[12]=32'h00000000;rom[13]=32'h00000000;rom[14]=32'h00000000;rom[15]=32'h00000000;
        rom[16]=32'h00000000;rom[17]=32'h00000000;rom[18]=32'h00000000;rom[19]=32'h00000000;rom[20]=32'h00000000;rom[21]=32'h00000000;rom[22]=32'h00000000;rom[23]=32'h00000000;
        rom[24]=32'h00000000;rom[25]=32'h00000000;rom[26]=32'h00000000;rom[27]=32'h00000000;rom[28]=32'h00000000;rom[29]=32'h00000000;rom[30]=32'h00000000;rom[31]=32'h00000000;
        rom[32]=32'h00000000;rom[33]=32'h00000000;rom[34]=32'h00000000;rom[35]=32'h00000000;rom[36]=32'h00000000;rom[37]=32'h00000000;rom[38]=32'h00000000;rom[39]=32'h00000000;
        rom[40]=32'h00000000;rom[41]=32'h00000000;rom[42]=32'h00000000;rom[43]=32'h00000000;rom[44]=32'h00000000;rom[45]=32'h00000000;rom[46]=32'h00000000;rom[47]=32'h00000000;
        rom[48]=32'he3a000d2;rom[49]=32'he121f000;rom[50]=32'he59fd0d8;rom[51]=32'he3a0001f;rom[52]=32'he121f000;rom[53]=32'he59fd0d0;rom[54]=32'he59f00d0;rom[55]=32'he59f10d0;
        rom[56]=32'he5801000;rom[57]=32'he59f00cc;rom[58]=32'he59f10cc;rom[59]=32'he59f20cc;rom[60]=32'he4903004;rom[61]=32'he4813004;rom[62]=32'he1500002;rom[63]=32'h3afffffb;
        rom[64]=32'he59f00bc;rom[65]=32'he12fff10;rom[66]=32'he5921000;rom[67]=32'he0216195;rom[68]=32'he5821000;rom[69]=32'he0216195;rom[70]=32'he5821000;rom[71]=32'he12fff1e;
        rom[72]=32'he3a03301;rom[73]=32'he2833c02;rom[74]=32'he5932000;rom[75]=32'he0021822;rom[76]=32'he1c310b2;rom[77]=32'he59f008c;rom[78]=32'he5901000;rom[79]=32'he2811001;
        rom[80]=32'he5801000;rom[81]=32'he59f2080;rom[82]=32'he0020291;rom[83]=32'he1a02b22;rom[84]=32'he2622000;rom[85]=32'he24220c8;rom[86]=32'he3a03301;rom[87]=32'he2833c01;
        rom[88]=32'he1c320b0;rom[89]=32'he59f0064;rom[90]=32'he5900000;rom[91]=32'he59f0060;rom[92]=32'he5900000;rom[93]=32'he3500000;rom[94]=32'h012fff1e;rom[95]=32'he3110003;
        rom[96]=32'h112fff1e;rom[97]=32'he92d4010;rom[98]=32'he1a04000;rom[99]=32'he59f0044;rom[100]=32'he1a0e00f;rom[101]=32'he12fff10;rom[102]=32'he2544001;rom[103]=32'h1afffffa;
        rom[104]=32'he8bd4010;rom[105]=32'he12fff1e;rom[106]=32'h03007fa0;rom[107]=32'h03007f00;rom[108]=32'h03007ffc;rom[109]=32'h08000120;rom[110]=32'h08000108;rom[111]=32'h03000400;
        rom[112]=32'h08000120;rom[113]=32'h080001dd;rom[114]=32'h03005d90;rom[115]=32'h9e3779b1;rom[116]=32'h03007e40;rom[117]=32'h03005d8c;rom[118]=32'h08000299;rom[119]=32'h2100481b;
        rom[120]=32'hc0022240;rom[121]=32'hd1fc3a01;rom[122]=32'h491a4819;rom[123]=32'h481a6001;rom[124]=32'h80012108;rom[125]=32'h21014819;rom[126]=32'h4a198001;rom[127]=32'h29006811;
        rom[128]=32'h2300d003;rom[129]=32'h4a176013;rom[130]=32'h4a176011;rom[131]=32'h29006811;rom[132]=32'hf000d10b;rom[133]=32'h1c04f841;rom[134]=32'hf83ef000;rom[135]=32'h43200400;
        rom[136]=32'h68134a10;rom[137]=32'hf838f000;rom[138]=32'h2902e7e7;rom[139]=32'h4a0dd024;rom[140]=32'h4e0f4d0e;rom[141]=32'h43696811;rom[142]=32'h60111989;rom[143]=32'h19894369;
        rom[144]=32'h4a0c6011;rom[145]=32'h31026811;rom[146]=32'he7d66011;rom[147]=32'h03005d00;rom[148]=32'h04000100;rom[149]=32'h00c0fc00;rom[150]=32'h04000200;rom[151]=32'h04000208;
        rom[152]=32'h03005d98;rom[153]=32'h03005d80;rom[154]=32'h03005d94;rom[155]=32'h41c64e6d;rom[156]=32'h00006073;rom[157]=32'h03005d88;rom[158]=32'h4d044a03;rom[159]=32'h48054e04;
        rom[160]=32'hf801f000;rom[161]=32'h4700e7b9;rom[162]=32'h03005d80;rom[163]=32'h41c64e6d;rom[164]=32'h00006073;rom[165]=32'h03000400;rom[166]=32'h68114a06;rom[167]=32'h43484806;
        rom[168]=32'h18404906;rom[169]=32'h4a066010;rom[170]=32'h31016811;rom[171]=32'h0c006011;rom[172]=32'h00004770;rom[173]=32'h03005d80;rom[174]=32'h41c64e6d;rom[175]=32'h00006073;
        rom[176]=32'h03005d88;
        bios[0]=32'heafffffe;bios[1]=32'heafffffe;bios[2]=32'heafffffe;bios[3]=32'heafffffe;bios[4]=32'heafffffe;bios[5]=32'heafffffe;bios[6]=32'hea000042;bios[7]=32'heafffffe;
        bios[8]=32'h00000000;bios[9]=32'h00000000;bios[10]=32'h00000000;bios[11]=32'h00000000;bios[12]=32'h00000000;bios[13]=32'h00000000;bios[14]=32'h00000000;bios[15]=32'h00000000;
        bios[16]=32'h00000000;bios[17]=32'h00000000;bios[18]=32'h00000000;bios[19]=32'h00000000;bios[20]=32'h00000000;bios[21]=32'h00000000;bios[22]=32'h00000000;bios[23]=32'h00000000;
        bios[24]=32'h00000000;bios[25]=32'h00000000;bios[26]=32'h00000000;bios[27]=32'h00000000;bios[28]=32'h00000000;bios[29]=32'h00000000;bios[30]=32'h00000000;bios[31]=32'h00000000;
        bios[32]=32'h00000000;bios[33]=32'h00000000;bios[34]=32'h00000000;bios[35]=32'h00000000;bios[36]=32'h00000000;bios[37]=32'h00000000;bios[38]=32'h00000000;bios[39]=32'h00000000;
        bios[40]=32'h00000000;bios[41]=32'h00000000;bios[42]=32'h00000000;bios[43]=32'h00000000;bios[44]=32'h00000000;bios[45]=32'h00000000;bios[46]=32'h00000000;bios[47]=32'h00000000;
        bios[48]=32'h00000000;bios[49]=32'h00000000;bios[50]=32'h00000000;bios[51]=32'h00000000;bios[52]=32'h00000000;bios[53]=32'h00000000;bios[54]=32'h00000000;bios[55]=32'h00000000;
        bios[56]=32'h00000000;bios[57]=32'h00000000;bios[58]=32'h00000000;bios[59]=32'h00000000;bios[60]=32'h00000000;bios[61]=32'h00000000;bios[62]=32'h00000000;bios[63]=32'h00000000;
        bios[64]=32'h00000000;bios[65]=32'h00000000;bios[66]=32'h00000000;bios[67]=32'h00000000;bios[68]=32'h00000000;bios[69]=32'h00000000;bios[70]=32'h00000000;bios[71]=32'h00000000;
        bios[72]=32'h00000000;bios[73]=32'h00000000;bios[74]=32'he92d500f;bios[75]=32'he3a00301;bios[76]=32'he28fe000;bios[77]=32'he510f004;bios[78]=32'he8bd500f;bios[79]=32'he25ef004;
    end
    wire cart_req,cart_streaming;
    wire [31:0] cart_addr;
    reg cart_ready=0;
    reg [31:0] cart_rdata=0;
    always @(posedge clk)begin
        cart_ready<=cart_req && !cart_ready;
        cart_rdata<=rom[cart_addr[13:2]];
    end
    reg bios_write=0;
    reg [11:0] bios_addr=0;
    reg [31:0] bios_wdata=0;
    reg state_cpu_request=0,state_dma_request=0,state_hold=0;
    reg state_bulk_valid=0,state_bulk_write=0,state_bulk_response_ready=0;
    reg [31:0] state_bulk_addr=0,state_bulk_wdata=0;
    wire state_cpu_quiescent,state_dma_quiescent,state_held;
    wire state_bulk_ready,state_bulk_response;
    wire [6:0] read_tap;
    wire [50:0] write_tap;
    wire [31:0] ram_rdata,debug_pc;
`ifdef GBK_RNG_JUMP
    wire [31:0] bulk_rdata;
    // Frame control's freeze, modelled: `want_freeze` is the user (frozen
    // or stepping); `hold` follows it except while a jump runs; the guest
    // pause and `frozen` are its register, low while a drain is let through.
    reg host_clk=0;
    always #6.7 host_clk=~host_clk;
    reg want_freeze=0,hold=0,frozen=0;
    wire jumping,jump_write,jump_written,jump_idle;
    wire [12:0] jump_index;
    wire [31:0] jump_value;
    reg masked_request=0; // registered, as core_top
    always @(posedge clk)masked_request<=state_cpu_request && !jumping;
    wire hold_next=jumping ? hold : want_freeze;
    always @(posedge clk)begin hold<=hold_next;frozen<=hold_next && !masked_request;end
    wire guest_pause=frozen;
`else
    wire masked_request=state_cpu_request,guest_pause=1'b0;
`endif
    gba_bus #(.RESET_PC(32'h08000000),.EXTERNAL_EWRAM(1'b0),.RENDER_SCHEDULER(1'b1),.NATIVE_TIMING(1'b1),
        .BLOCK_OAM(1'b1),.FAST_CPU(1),.EXECUTION_LOOKAHEAD(16),.EARLY_CART_RESPONSE(1)) bus(
        .clk,.render_clk(clk),.reset,
        .fast_forward,.fast_forward_speed,
        .state_cpu_request(masked_request),.state_dma_request,.state_hold,.state_reg_write(1'b0),
        .state_cpu_quiescent,.state_dma_quiescent,.state_held,
        .state_bulk_valid,.state_bulk_write,.state_bulk_response_ready,.state_bulk_addr,.state_bulk_wdata,
        .state_bulk_ready,.state_bulk_response,
`ifdef GBK_RNG_JUMP
        .state_bulk_rdata(bulk_rdata),
`endif
        .stop_resync_pause(guest_pause),
`ifdef GBK_RNG_JUMP
        .rng_jump_write(jump_write),.rng_jump_index(jump_index),.rng_jump_value(jump_value),
        .rng_jump_done(jump_written),.rng_jump_idle(jump_idle),
`endif
        .bios_load_clk(clk),.bios_load_reset(1'b0),.bios_load_write(bios_write),.bios_load_addr(bios_addr),
        .bios_load_wdata(bios_wdata),
        .cart_rdata,.cart_ready,.cart_req,.cart_addr,.cart_streaming,
        .rng_read_tap(read_tap),.rng_write_tap(write_tap),.rng_ram_rdata(ram_rdata),
        .debug_pc);
    wire unlock,advance,back,seed,video_rng;
    wire [31:0] video_bcd;
    reg state_restore=0,counter_reset=1;
`ifdef GBK_RNG_JUMP
    wire jump_request,jump_done,jump_ready,jump_step;
    wire [23:0] jump_target;
    reg bridge_wr=0;
    reg [31:0] bridge_addr=0,bridge_wr_data=0;
    gba_rng_jump_setting jump_setting(.host_clk,.bridge_wr,.bridge_endian_little(1'b0),.bridge_addr,
        .bridge_wr_data,.cpu_clk(clk),.request(jump_request),
        .target(jump_target),.done(jump_done));
    gba_rng_detector detector(.clk,.unlock,.read_tap,.write_tap,.ram_rdata,
        .jump_step,.jump_ready,.jump_index,.jump_value,.advance,.back,.seed);
    gba_frame_counter counter(.cpu_clk(clk),.reset(counter_reset),.pc(debug_pc),.guest_line(8'd0),
        .state_restore,.show_rng(1'b1),.rng_advance(advance),.rng_back(back),.rng_seed(seed),.unlock,
        .jump_request,.jump_target,.jump_done,.frozen,.state_request(state_cpu_request),
        .jump_ready,.jump_idle,.jump_step,.jump_write,.jump_written,.jumping,
        .video_clk(clk),.video_bcd,.video_rng);
`else
    gba_rng_detector detector(.clk,.unlock,.read_tap,.write_tap,.ram_rdata,.advance,.back,.seed);
    gba_frame_counter counter(.cpu_clk(clk),.reset(counter_reset),.pc(debug_pc),.guest_line(8'd0),
        .state_restore,.show_rng(1'b1),.rng_advance(advance),.rng_back(back),.rng_seed(seed),.unlock,
        .video_clk(clk),.video_bcd,.video_rng);
`endif

    localparam [31:0] MULTIPLIER=32'h41C64E6D,INCREMENT=32'h00006073;
    localparam [31:0] RNG=32'h03005D80;
    localparam [12:0] RNG_INDEX=13'(RNG>>2);
    function automatic [31:0] lcg(input [31:0] x);lcg=x*MULTIPLIER+INCREMENT;endfunction
`ifdef GBK_RNG_JUMP
    localparam integer DISTANCE_LIMIT=1100000; // jumps reach 999999
`else
    localparam integer DISTANCE_LIMIT=60000;
`endif
    function automatic integer distance(input [31:0] from,to);
        reg [31:0] x;
        begin
            distance=-1;x=from;
            for(integer n=0;n<=DISTANCE_LIMIT && distance<0;n=n+1)begin if(x==to)distance=n;x=lcg(x);end
        end
    endfunction
    function automatic integer decimal(input [31:0] value);
        decimal=0;
        for(integer digit=7;digit>=0;digit=digit-1)decimal=decimal*10+integer'(value[digit*4+:4]);
    endfunction
    function automatic [31:0] ram(input [31:0] addr);ram=bus.memory.iwram_storage.mem[addr[14:2]];endfunction

    // Spacing on the real taps, in execution clocks.
    integer now=0,last_read=-1000000,last_store=-1000000,min_read_to_store=1000000,min_store_to_store=1000000;
    integer steps_seen=0,backs=0,hit_reads=0,miss_reads=0,bad_reads=0;
    wire tap_read=detector.word_read && write_tap[48:36]==RNG_INDEX;
    wire tap_store=write_tap[49] && write_tap[48:36]==RNG_INDEX && !write_tap[50];
    reg [31:0] stored=0,first_store=0;
    reg hit_d=0,watch=0;
    always @(posedge clk)begin
        now<=now+1;
        hit_d<=bus.memory.iwram_cache_hit;
        if(tap_read)begin
            last_read<=now;
            if(hit_d)hit_reads<=hit_reads+1;else miss_reads<=miss_reads+1;
        end
        if(detector.reading && detector.index==RNG_INDEX && ram_rdata!==ram(RNG))bad_reads<=bad_reads+1;
        if(tap_store)begin
            if(write_tap[31:0]==lcg(stored))begin
                steps_seen<=steps_seen+1;
                if(now-last_read<min_read_to_store)min_read_to_store<=now-last_read;
                if(now-last_store<min_store_to_store)min_store_to_store<=now-last_store;
            end
            stored<=write_tap[31:0];last_store<=now;
            if(watch)begin first_store<=write_tap[31:0];watch<=0;end
        end
        if(back)backs<=backs+1;
    end

    integer errors=0;
    reg [31:0] base=0;
    task automatic check(input string where);
        integer expected,shown;
        begin
            repeat(8)@(posedge clk);
            while(now-last_store<8 || ram(RNG)!==stored)@(posedge clk);
            expected=distance(base,ram(RNG));shown=decimal(counter.count);
            if(shown!==expected)begin
                $display("%s: count %0d, generator position %0d (locked %0d)",where,shown,expected,detector.locked);
                errors=errors+1;
            end
        end
    endtask
    task automatic report(input string what);
        $display("%s: position %0d, steps back %0d, closest load-to-store %0d, step-to-step %0d clocks",
            what,distance(base,ram(RNG)),backs,min_read_to_store,min_store_to_store);
    endtask
    task automatic poke(input [31:0] addr,input [31:0] value);
        begin
            @(negedge clk);
            bus.memory.iwram_storage.mem[addr[14:2]]=value;
            bus.memory.iwram_cache_valid=0;
        end
    endtask
    task automatic bulk_write(input [31:0] addr,input [31:0] value);
        begin
            @(negedge clk);
            while(!state_bulk_ready)@(negedge clk);
            state_bulk_valid=1;state_bulk_write=1;state_bulk_addr=addr;state_bulk_wdata=value;
            @(negedge clk);state_bulk_valid=0;
            while(!state_bulk_response)@(negedge clk);
            state_bulk_response_ready=1;@(negedge clk);state_bulk_response_ready=0;
        end
    endtask
    // A Memory load of the machine as it is, or with the generator one step
    // further on (a Memory saved one call later; only while interrupts leave
    // the generator alone and no call is between its load and its store, so
    // the image stays one a real save could make): the guest drains and is
    // held, the register restore zeroes the count, then RAM is rewritten
    // through the state port. Returns with the guest running again.
    task automatic restore(input bit inside_call,input bit step_ahead);
        begin
            if(inside_call)while(!(last_read>last_store && now-last_read<8))@(posedge clk);
            @(negedge clk);state_cpu_request=1;state_dma_request=1;
            while(!(state_cpu_quiescent && state_dma_quiescent))@(negedge clk);
            state_hold=1;
            while(!state_held)@(negedge clk);
            if(inside_call && last_read>last_store)restores_inside=restores_inside+1;
            base=step_ahead && last_store>last_read ? lcg(ram(RNG)) : ram(RNG);restore_time=now;
            if(base!=ram(RNG))restores_ahead=restores_ahead+1;
            // The first register write reaches the guest through the state
            // machine's clock crossings, well after the hold is granted; the
            // guest's last store has long reached the counter by then.
            repeat(4)@(negedge clk);
            state_restore=1;@(negedge clk);state_restore=0;
            for(integer n=-4;n<=4;n=n+1)bulk_write(RNG+4*n,n==0 ? base : ram(RNG+4*n));
            watch=1;
            @(negedge clk);state_hold=0;state_cpu_request=0;state_dma_request=0;
        end
    endtask
`ifdef GBK_RNG_JUMP
    // ------------------------------------------------------------ RNG jump
    localparam [31:0] THOUSANDS=32'h1000003C,UNITS=32'h10000040,ACTION=32'h10000044;
    function automatic [31:0] lcg_steps(input [31:0] x,input integer steps);
        begin for(integer n=0;n<steps;n=n+1)x=lcg(x);lcg_steps=x;end
    endfunction
    // The guest never runs while a jump does.
    integer guest_ran=0;
    always @(posedge clk)if(jumping && (!guest_pause || bus.cpu_req))guest_ran<=guest_ran+1;
    task automatic bridge_write(input [31:0] addr,input [31:0] data);
        begin
            @(negedge host_clk);bridge_addr=addr;bridge_wr_data=data;bridge_wr=1;
            @(negedge host_clk);bridge_wr=0;
        end
    endtask
    task automatic wait_answered;
        begin do @(negedge clk);while(jump_request || jump_setting.outstanding);end
    endtask
    task automatic freeze;
        begin @(negedge clk);want_freeze=1;while(!frozen)@(negedge clk);repeat(8)@(negedge clk);end
    endtask
    task automatic ask_jump(input integer target);
        begin bridge_write(THOUSANDS,target/1000);bridge_write(UNITS,target%1000);bridge_write(ACTION,1);end
    endtask
    integer jumps=0,refused=0,undone=0,step_races=0,save_races=0,load_races=0,freeze_races=0;
    // Where each jump was claimed from (its first clock), and how many
    // stores the state port made for jumps. A guest step stored in the clock
    // before the claim is reported as an advance in the claim's clock: `value`
    // has moved and the count follows at the end of it, one higher.
    reg [31:0] claim_value=0,claim_count=0;
    reg claim_advance=0;
    integer claim_advances=0;
    integer jump_stores=0;
    // A guest load of the word that lands while a jump runs would be stored
    // back after it and undo it; the claim's second clock must have seen any
    // such load. A guest store landing then is a real step and is counted.
    integer late_stores=0;
    always @(posedge clk)if(jumping && !jump_write && !counter.jump_write)begin
        if(detector.word_read && detector.port_index==detector.index)begin
            $display("a load of the generator landed during a jump");errors=errors+1;
        end
    end
    always @(posedge clk)if(jumping && !jump_written && detector.to_word && !detector.held)late_stores<=late_stores+1;
    always @(posedge clk)begin
        if(counter.jump_start && !jumping)begin
            claim_value<=detector.value;claim_count<=counter.count;claim_advance<=advance;
            if(advance)claim_advances<=claim_advances+1;
            if(back || seed)begin $display("claimed with a step back or seed pending");errors=errors+1;end
        end
        if(jump_written)jump_stores<=jump_stores+1;
    end
    reg [31:0] word0;
    integer count0;
    bit in_call;
    // After a jump decided (carried or refused), resume and follow the next
    // call. `irq_phase`: interrupts step the generator inside calls.
    task automatic settle_jump(input integer target,input bit irq_phase,input string where);
        reg [31:0] expected;
        begin
            repeat(8)@(negedge clk);
            if(decimal(counter.count)==target && target!=count0)begin
                expected=lcg_steps(word0,target-count0);
                if(ram(RNG)!==expected || detector.value!==expected || detector.previous!==lcg_steps(word0,target-count0-1))begin
                    $display("%s: word %h, value %h, model %h",where,ram(RNG),detector.value,expected);errors=errors+1;
                end
                if(in_call)begin $display("%s: jumped inside a call",where);errors=errors+1;end
                jumps=jumps+1;
                watch=1;want_freeze=0;
                while(watch)@(posedge clk);
                repeat(8)@(posedge clk);
                if(first_store==lcg(expected))begin
                    if(decimal(counter.count)<target+1 || distance(expected,ram(RNG))!=decimal(counter.count)-target)begin
                        $display("%s: count %0d after the first call, target %0d",where,decimal(counter.count),target);
                        errors=errors+1;
                    end
                end else if(irq_phase && lcg(first_store)===expected &&
                    distance(first_store,ram(RNG))==decimal(counter.count)-(target-1))begin
                    // An interrupt's step stored before the freeze, the
                    // call's late store after it, one step behind the jump:
                    // a step back, counted.
                    undone=undone+1;
                end else if(irq_phase && distance(first_store,ram(RNG))==decimal(counter.count))begin
                    // The same, further behind: a seed, the count restarts.
                    undone=undone+1;base=first_store;
                end else begin
                    $display("%s: first call stored %h, expected %h",where,first_store,lcg(expected));errors=errors+1;
                end
            end else begin
                if(!in_call)begin $display("%s: refused outside a call",where);errors=errors+1;end
                if(decimal(counter.count)!=count0 || ram(RNG)!==word0)begin
                    $display("%s: a refused jump changed something",where);errors=errors+1;
                end
                refused=refused+1;want_freeze=0;
            end
            repeat(100+$urandom%2000)@(posedge clk);
        end
    endtask
    task automatic jump_at_random(input integer most,input bit irq_phase,input string where);
        integer target;
        begin
            freeze();
            count0=decimal(counter.count);word0=ram(RNG);in_call=detector.loaded;
            target=count0+1+$urandom%most;
            ask_jump(target);wait_answered();
            settle_jump(target,irq_phase,where);
        end
    endtask
    // A Memories save of the frozen machine: the drain, the park, the word
    // read through the state port as the save reads it.
    task automatic save_word(output [31:0] word);
        begin
            @(negedge clk);state_cpu_request=1;state_dma_request=1;
            while(!(state_cpu_quiescent && state_dma_quiescent))@(negedge clk);
            state_hold=1;
            while(!state_held)@(negedge clk);
            if(jumping)begin $display("Memories hold granted during a jump");errors=errors+1;end
            while(!state_bulk_ready)@(negedge clk);
            state_bulk_valid=1;state_bulk_write=0;state_bulk_addr=RNG;
            @(negedge clk);state_bulk_valid=0;
            while(!state_bulk_response)@(negedge clk);
            word=bulk_rdata;
            state_bulk_response_ready=1;@(negedge clk);state_bulk_response_ready=0;
            @(negedge clk);state_hold=0;state_cpu_request=0;state_dma_request=0;
        end
    endtask
    task automatic jump_checks;
        integer target,offset;
        reg [31:0] word;
        begin
            poke(32'h03005D94,0);poke(32'h03005D8C,0);
            repeat(20000)@(posedge clk);
            check("before the jumps");
            // Frozen at random points of the program: near and far targets,
            // including the next advance.
            for(integer n=0;n<150;n=n+1)jump_at_random(n%3==0 ? 1 : n%3==1 ? 50 : 4000,0,"random freeze");
            check("after random jumps");
            // A step (the freeze lifted) racing the claim, a few clocks either
            // side: the jump runs with the guest held, or is not started.
            for(integer n=0;n<40;n=n+1)begin
                freeze();
                count0=decimal(counter.count);word0=ram(RNG);in_call=detector.loaded;
                target=count0+1+$urandom%3000;
                bridge_write(THOUSANDS,target/1000);bridge_write(UNITS,target%1000);
                offset=$urandom%12;
                fork
                    bridge_write(ACTION,1);
                    begin repeat(6+offset)@(negedge clk);want_freeze=0;end
                join
                wait_answered();
                if(decimal(counter.count)==target)step_races=step_races+1;
                else if(decimal(counter.count)!=count0 || ram(RNG)!==word0)begin
                    $display("step race: count %0d from %0d, target %0d",decimal(counter.count),count0,target);
                    errors=errors+1;
                end
                @(negedge clk);want_freeze=1;
                settle_jump(target,0,"step race");
            end
            check("after step races");
            // The request arriving in the very clock the freeze lands, a few
            // clocks either side: the guest's last bus access may still be
            // in flight in the memory map, which refuses the jump until the
            // IWRAM port is free, and its store may land in the claim clock.
            for(integer n=0;n<300;n=n+1)begin
                integer stores_before,offset;
                stores_before=jump_stores;
                count0=decimal(counter.count);
                target=count0+1+$urandom%3;
                bridge_write(THOUSANDS,target/1000);bridge_write(UNITS,target%1000);
                offset=$urandom%5;
                fork
                    bridge_write(ACTION,1);
                    begin
                        @(negedge clk);
                        while(jump_setting.request_sync[1]==jump_setting.request_sync[2])@(negedge clk);
                        if(offset<2)want_freeze=1;
                        repeat(offset)@(negedge clk);
                        want_freeze=1;
                    end
                join
                wait_answered();
                if(jump_stores!=stores_before)begin
                    count0=decimal(claim_count)+claim_advance;word0=claim_value;in_call=0;
                    // That guest step alone reached the target: the jump took
                    // no step and stored the value as it was.
                    if(count0==target)begin count0=target-1;word0=detector.previous;end
                    freeze_races=freeze_races+1;
                    settle_jump(target,0,"freeze race");
                end else begin
                    @(negedge clk);want_freeze=0;
                    repeat(100+$urandom%2000)@(posedge clk);
                end
            end
            check("after freeze races");
            // A Memories save asked for while a jump runs waits for it and
            // saves the jumped word; a load asked for during one waits too,
            // then loads that word and restarts the count from it.
            for(integer n=0;n<40;n=n+1)begin
                freeze();
                count0=decimal(counter.count);word0=ram(RNG);in_call=detector.loaded;
                target=count0+20000+$urandom%3000;
                ask_jump(target);
                while(!jumping && (jump_request || jump_setting.outstanding))@(negedge clk);
                if(!jumping)begin
                    if(!in_call)begin $display("Memories race: jump refused outside a call");errors=errors+1;end
                end else if(n%2==0)begin
                    save_word(word);
                    if(jumping || decimal(counter.count)!=target || word!==lcg_steps(word0,target-count0))begin
                        $display("save raced a jump: saved %h, count %0d, target %0d",word,decimal(counter.count),target);
                        errors=errors+1;
                    end
                    save_races=save_races+1;
                end else begin
                    restore(0,0);
                    if(jumping || base!==lcg_steps(word0,target-count0))begin
                        $display("load raced a jump: loaded %h",base);errors=errors+1;
                    end
                    load_races=load_races+1;
                end
                wait_answered();
                @(negedge clk);want_freeze=0;
                repeat(2000)@(posedge clk);
                check("after a Memories race");
            end
            // One jump to 999999.
            freeze();
            count0=decimal(counter.count);word0=ram(RNG);in_call=detector.loaded;
            while(in_call)begin
                want_freeze=0;repeat(1000+$urandom%1000)@(negedge clk);freeze();
                count0=decimal(counter.count);word0=ram(RNG);in_call=detector.loaded;
            end
            ask_jump(999999);wait_answered();
            repeat(8)@(negedge clk);
            if(decimal(counter.count)!=999999 || ram(RNG)!==lcg_steps(word0,999999-count0))begin
                $display("999999: count %0d, word %h",decimal(counter.count),ram(RNG));errors=errors+1;
            end
            watch=1;want_freeze=0;
            while(watch)@(posedge clk);
            repeat(8)@(posedge clk);
            if(first_store!==lcg(lcg_steps(word0,999999-count0)) || decimal(counter.count)<1000000)begin
                $display("after 999999: stored %h, count %0d",first_store,decimal(counter.count));errors=errors+1;
            end
            // Past 999999: refused.
            freeze();word0=ram(RNG);count0=decimal(counter.count);
            ask_jump(999999);wait_answered();
            if(ram(RNG)!==word0 || decimal(counter.count)!=count0)errors=errors+1;
            want_freeze=0;
            // Interrupts stepping the generator inside main-side calls.
            @(negedge clk);counter_reset=1;reset=1;repeat(20)@(negedge clk);reset=0;counter_reset=0;
            base=0;
            repeat(20000)@(posedge clk);
            poke(32'h03005D8C,1);
            repeat(20000)@(posedge clk);
            for(integer n=0;n<100;n=n+1)jump_at_random(n%2 ? 3 : 2000,1,"interrupts stepping");
            check("after jumps with interrupts stepping");
            $display("RNG jump: %0d carried, %0d refused inside a call, %0d undone by a call's late store after an interrupt step, %0d step races carried, %0d jumps claimed as the freeze landed (%0d with the guest's own step counted in the claim clock), %0d guest stores counted mid-jump, %0d saves and %0d loads asked for mid-jump; guest ran during a jump %0d times",
                jumps,refused,undone,step_races,freeze_races,claim_advances,late_stores,save_races,load_races,guest_ran);
            if(save_races<5 || load_races<5 || freeze_races<20)errors=errors+1;
            if(guest_ran)errors=errors+1;
        end
    endtask
`endif
    parameter integer RESTORES=1000;
    integer restores_inside=0,restores_ahead=0,misses=0,behind=0,restore_time=0;
    initial begin
        for(integer n=0;n<4096;n=n+1)begin
            @(negedge clk);bios_write=1;bios_addr=n[11:0];bios_wdata=bios[n];
        end
        @(negedge clk);bios_write=0;
        repeat(20)@(posedge clk);
        @(negedge clk);reset=0;counter_reset=0;
        repeat(20000)@(posedge clk);
        check("normal speed");report("normal");
        fast_forward=1;
        repeat(40000)@(posedge clk);
        check("fast-forward max");report("ff max");
        poke(32'h03005D8C,1);
        repeat(150000)@(posedge clk);
        check("interrupts stepping once");report("ff, interrupts stepping once");
        poke(32'h03005D8C,2);
        repeat(300000)@(posedge clk);
        check("interrupts stepping twice");report("ff, interrupts stepping twice");
        fast_forward=0;
        repeat(200000)@(posedge clk);
        check("interrupts stepping twice, normal speed");report("normal, interrupts stepping twice");
        fast_forward=1;
        poke(32'h03005D94,1);
        repeat(100000)@(posedge clk);
        check("tight pairs");report("ff, tight pairs");
        min_read_to_store=1000000;min_store_to_store=1000000;
        poke(32'h03005D94,2);
        repeat(100000)@(posedge clk);
        check("IWRAM multiply-accumulate pairs");report("ff, IWRAM MLA pairs");
        poke(32'h03005D94,0);
        base=32'h12345678;poke(32'h03005D98,base);
        repeat(30000)@(posedge clk);
        check("after a seed");report("after a seed");
        // Memory loads of the running machine at many points, some inside a
        // generator call, interrupts stepping it twice meanwhile.
        for(integer n=0;n<RESTORES;n=n+1)begin
            repeat(200+($urandom%3000))@(posedge clk);
            // The second half: interrupts no longer step the generator, and
            // half the loads outside a call are one step ahead.
            if(n==RESTORES/2)poke(32'h03005D8C,0);
            restore(n%2,n>=RESTORES/2);
            repeat(3000)@(posedge clk);
            // Compare when no store is on its way through the taps.
            while(now-last_store<8 || ram(RNG)!==stored)@(posedge clk);
            if(lcg(first_store)==base)begin
                // The load caught a call whose late store then put the
                // generator one step behind the loaded value (an interrupt
                // had stepped it twice): the count cannot go below 0, so it
                // stays one ahead of the position from then on.
                behind=behind+1;
                if(decimal(counter.count)!==distance(base,ram(RNG))+1)misses=misses+1;
            end else if(decimal(counter.count)!==distance(base,ram(RNG)))begin
                misses=misses+1;
                if(misses<6)$display("restore %0d at %0d: count %0d, position %0d since the load",n,restore_time,
                    decimal(counter.count),distance(base,ram(RNG)));
            end
        end
        $display("restores: %0d (%0d inside a call, %0d one step ahead), %0d with a wrong count, %0d left the generator behind the load",
            RESTORES,restores_inside,restores_ahead,misses,behind);
        // A guest reset, then code run from IWRAM is the first to step the
        // generator: its instruction fetches between the load and the store
        // are not data reads, so the first step still locks.
        @(negedge clk);reset=1;counter_reset=1;
        repeat(20)@(negedge clk);
        reset=0;counter_reset=0;
        while(!(write_tap[49] && write_tap[48:36]==13'(32'h03005DFC>>2)))@(posedge clk);
        poke(32'h03005D94,2);
        base=0;
        repeat(20000)@(posedge clk);
        check("IWRAM code first after a reset");report("IWRAM MLA pairs from a reset");
        if(!detector.locked)errors=errors+1;
`ifdef GBK_RNG_JUMP
        jump_checks();
`endif
        $display("generator loads at the taps: %0d cache hits, %0d misses, %0d read data mismatches; %0d steps, %0d steps back",
            hit_reads,miss_reads,bad_reads,steps_seen,backs);
        if(bad_reads || misses)errors=errors+1;
        if(errors)$fatal(1,"%0d exactness checks failed",errors);
        $display("PASS");
        $finish;
    end
    initial begin #(400_000_000);$fatal(1,"timeout");end
endmodule

// ------------------------------------------------ cartridge program
// @ Real-CPU exercise for gba_rng_detector: the generator step as compiled
// @ code performs it (Thumb, ROM), back-to-back calls, a tight inline pair,
// @ interrupts that read IWRAM and sometimes step the generator themselves,
// @ and extra loads so the step's load is sometimes an IWRAM cache hit.
//     .syntax unified
//     .equ RNG,      0x03005D80
//     .equ RNG2,     0x03005D84
//     .equ CALLS,    0x03005D88   @ generator calls made by main code
//     .equ IRQFLAG,  0x03005D8C   @ nonzero: the handler steps the generator
//     .equ IRQCOUNT, 0x03005D90
//     .equ MODE,     0x03005D94   @ set by the bench: 0 normal, 1 tight pairs
//     .equ SEEDREQ,  0x03005D98   @ set by the bench: store this seed once
//     .section .text
//     .arm
// start:
//     b init
//     .space 0xBC
// init:
//     mov r0,#0xD2
//     msr cpsr_c,r0
//     ldr sp,=0x03007FA0
//     mov r0,#0x1F
//     msr cpsr_c,r0
//     ldr sp,=0x03007F00
//     ldr r0,=0x03007FFC
//     ldr r1,=irq_main
//     str r1,[r0]
//     @ copy the IWRAM routine
//     ldr r0,=iw_start
//     ldr r1,=0x03000400
//     ldr r2,=iw_end
// 3:  ldr r3,[r0],#4
//     str r3,[r1],#4
//     cmp r0,r2
//     blo 3b
//     ldr r0,=main+1
//     bx r0
//
// @ ARM, run from IWRAM: two steps as close as they can be (multiply-accumulate).
// iw_start:
//     ldr r1,[r2]
//     mla r1,r5,r1,r6
//     str r1,[r2]
//     mla r1,r5,r1,r6
//     str r1,[r2]
//     bx lr
// iw_end:
//
// @ IRQ handler, ARM, entered from the BIOS stub in IRQ mode.
// irq_main:
//     mov r3,#0x04000000
//     add r3,r3,#0x200
//     ldr r2,[r3]
//     and r1,r2,r2,lsr #16
//     strh r1,[r3,#2]
//     @ vary the next timer period
//     ldr r0,=IRQCOUNT
//     ldr r1,[r0]
//     add r1,r1,#1
//     str r1,[r0]
//     ldr r2,=0x9E3779B1
//     mul r2,r1,r2
//     mov r2,r2,lsr #22
//     rsb r2,r2,#0
//     sub r2,r2,#200
//     mov r3,#0x04000000
//     add r3,r3,#0x100
//     strh r2,[r3]
//     @ IWRAM reads like an interrupt dispatcher's
//     ldr r0,=0x03007E40
//     ldr r0,[r0]
//     ldr r0,=IRQFLAG
//     ldr r0,[r0]
//     cmp r0,#0
//     bxeq lr
//     @ every fourth interrupt steps the generator IRQFLAG times (1 or 2), as
//     @ a VBlank handler with a scene callback that also steps it does
//     tst r1,#3
//     bxne lr
//     stmfd sp!,{r4,lr}
//     mov r4,r0
// 1:  ldr r0,=Random+1
//     mov lr,pc
//     bx r0
//     subs r4,r4,#1
//     bne 1b
//     ldmfd sp!,{r4,lr}
//     bx lr
//     .ltorg
//
//     .thumb
//     .thumb_func
// main:
//     @ RAM clear around the generator (stores while unlocked)
//     ldr r0,=0x03005D00
//     movs r1,#0
//     movs r2,#64
// 1:  stmia r0!,{r1}
//     subs r2,#1
//     bne 1b
//     @ timer 0 interrupt
//     ldr r0,=0x04000100
//     ldr r1,=0x00C0FC00
//     str r1,[r0]
//     ldr r0,=0x04000200
//     movs r1,#8
//     strh r1,[r0]
//     ldr r0,=0x04000208
//     movs r1,#1
//     strh r1,[r0]
// loop:
//     ldr r2,=SEEDREQ
//     ldr r1,[r2]
//     cmp r1,#0
//     beq 2f
//     movs r3,#0
//     str r3,[r2]
//     ldr r2,=RNG
//     str r1,[r2]
// 2:  ldr r2,=MODE
//     ldr r1,[r2]
//     cmp r1,#0
//     bne tight
//     bl Random
//     adds r4,r0,#0
//     bl Random          @ a 32-bit value from two consecutive calls
//     lsls r0,#16
//     orrs r0,r4
//     ldr r2,=RNG
//     ldr r3,[r2]        @ another load, so the next step may hit the cache
//     bl Random
//     b loop
// tight:
//     cmp r1,#2
//     beq iwram_pair
//     @ Two steps close together in Thumb: constants preloaded, no calls.
//     ldr r2,=RNG
//     ldr r5,=0x41C64E6D
//     ldr r6,=0x00006073
//     ldr r1,[r2]
//     muls r1,r5
//     adds r1,r6
//     str r1,[r2]
//     muls r1,r5
//     adds r1,r6
//     str r1,[r2]
//     ldr r2,=CALLS
//     ldr r1,[r2]
//     adds r1,#2
//     str r1,[r2]
//     b loop
//     .ltorg
//
// iwram_pair:
//     ldr r2,=RNG
//     ldr r5,=0x41C64E6D
//     ldr r6,=0x00006073
//     ldr r0,=0x03000400
//     bl call_r0
//     b loop
// call_r0:
//     bx r0
//     .ltorg
//
//     .thumb_func
// Random:
//     ldr r2,=RNG
//     ldr r1,[r2]
//     ldr r0,=0x41C64E6D
//     muls r0,r1
//     ldr r1,=0x00006073
//     adds r0,r1
//     str r0,[r2]
//     ldr r2,=CALLS
//     ldr r1,[r2]
//     adds r1,#1
//     str r1,[r2]
//     lsrs r0,#16
//     bx lr
//     .ltorg
//
// ------------------------------------------------ BIOS interrupt entry
// @ Minimal BIOS: the IRQ vector and the standard IRQ dispatcher.
//     .syntax unified
//     .arm
//     .section .text
//     b .            @ 0x00
//     b .            @ 0x04
//     b .            @ 0x08
//     b .            @ 0x0C
//     b .            @ 0x10
//     b .            @ 0x14
//     b irq          @ 0x18
//     b .            @ 0x1C
//     .space 0x128-0x20
// irq:
//     stmfd sp!,{r0-r3,r12,lr}
//     mov r0,#0x04000000
//     add lr,pc,#0
//     ldr pc,[r0,#-4]
//     ldmfd sp!,{r0-r3,r12,lr}
//     subs pc,lr,#4
