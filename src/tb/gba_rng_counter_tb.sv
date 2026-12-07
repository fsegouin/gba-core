`timescale 1ns/1ps
// RNG advance counter: gba_rng_detector fed in the memory map's tap format,
// counted by gba_frame_counter when the "Frame counter" setting chooses them.
// A bus model replays a program: the generator step's exact access pattern
// (32-bit load, two ROM literal loads, multiply, add, 32-bit store) amid other
// IWRAM traffic, interrupts, DMA, Memories copies and resets. The oracle is a
// software model of the generator: the count must equal the number of steps
// from the last seed (or from the RAM clear, for a game that never seeds) to
// the variable's current value, found by stepping the model, as an external
// tool would. That includes the races in which an interrupt steps the
// generator once or twice between a call's load and its store, so the late
// store leaves the generator where it was or puts it back one step.
// Run: verilator --binary --timing -Wno-fatal --top-module gba_rng_counter_tb
//      src/rtl/overlay/*.sv src/tb/gba_rng_counter_tb.sv
module gba_rng_counter_tb;
    reg cpu_clk=0,video_clk=0,host_clk=0;
    always #12.5 cpu_clk=~cpu_clk;   // 40 MHz guest execution clock
    always #40.7 video_clk=~video_clk; // 12.288 MHz video clock
    always #6.7 host_clk=~host_clk;  // 74.25 MHz bridge clock

    localparam [31:0] MULTIPLIER=32'h41C64E6D,INCREMENT=32'h00006073;
    function automatic [31:0] lcg(input [31:0] x);
        lcg=x*MULTIPLIER+INCREMENT;
    endfunction
    // Steps from `from` to `to`, or -1 beyond `limit`.
    function automatic integer lcg_distance(input [31:0] from,to,input integer limit);
        reg [31:0] x;
        begin
            lcg_distance=-1;x=from;
            for(integer n=0;n<=limit && lcg_distance<0;n=n+1)begin
                if(x==to)lcg_distance=n;
                x=lcg(x);
            end
        end
    endfunction
    function automatic [31:0] bcd(input integer value);
        bcd=0;
        for(integer digit=0;digit<8;digit=digit+1)begin bcd[digit*4+:4]=4'(value%10);value=value/10;end
    endfunction

    // ------------------------------------------------------------ the design
    reg hold=0; // the Memories state machine owns the bus
    reg [6:0] read_tap=0;
    reg [50:0] write_tap=0;
    reg [31:0] ram_rdata=0;
    reg counter_reset=1,state_restore=0;
    reg [31:0] pc=0;
    reg [7:0] guest_line=0;
    wire unlock,advance,back,seed,video_rng;
    wire [31:0] video_bcd;
    wire [1:0] corner;
    wire shows;
    // The hold bit travels in the write tap, as the memory map registers it.
    gba_rng_detector detector(.clk(cpu_clk),.unlock,.read_tap,.write_tap({hold,write_tap[49:0]}),.ram_rdata,
        .advance,.back,.seed);
    gba_frame_counter counter(.cpu_clk,.reset(counter_reset),.pc,.guest_line,.state_restore,
        .show_rng(shows),.rng_advance(advance),.rng_back(back),.rng_seed(seed),.unlock,
        .video_clk,.video_bcd,.video_rng);
    reg out_reset=1,bridge_wr=0,endian_little=0;
    reg [31:0] bridge_addr=0,bridge_wr_data=0;
    wire [31:0] bridge_rdata;
    gba_frame_counter_setting #(.ADDRESS(32'h10000034)) shows_setting(.host_clk,.bridge_wr,
        .bridge_endian_little(endian_little),.bridge_addr,.bridge_wr_data,.bridge_rdata,
        .video_clk,.video_reset(out_reset),.corner,.cpu_clk,.show_rng(shows));

    // ------------------------------------------------------------- bus model
    localparam [31:0] VAR_A=32'h03005D80,VAR_B=32'h03005D84,VAR_C=32'h03004818; // generator words
    localparam [31:0] STACK=32'h03007F00,TABLE=32'h03007E40,CODE=32'h03000400,OTHER=32'h03001230;
    localparam [31:0] LITERAL_M=32'h08000100,LITERAL_C=32'h08000104;
    reg [31:0] iwram[0:8191];
    initial for(integer n=0;n<8192;n=n+1)iwram[n]=32'h0BAD0000^(n*32'h9E3779B9); // power-on contents
    function automatic [31:0] rom(input [31:0] addr);
        rom=addr==LITERAL_M ? MULTIPLIER : addr==LITERAL_C ? INCREMENT : addr^32'h5A5A5A5A;
    endfunction
    // As gba_memory_map registers its CPU read handshake and its IWRAM port:
    // the port's word index is the CPU's address whenever DMA does not own it.
    function automatic [6:0] read_port(input bit req,write,ready,fetch,input [1:0] size,input [31:0] addr);
        read_port={req,write,ready,fetch,size,addr[31:24]==8'h03};
    endfunction
    function automatic [50:0] ram_port(input bit write,input [31:0] addr,input [3:0] lanes,input [31:0] data);
        ram_port={1'b0,write,addr[14:2],lanes,data};
    endfunction
    // The RAM's registered read port: the word at the port's address, one
    // clock after the tap that carries that address.
    always @(posedge cpu_clk)ram_rdata<=iwram[write_tap[48:36]];
    task automatic bus_idle(input integer cycles);
        begin read_tap=0;write_tap=ram_port(0,32'd0,4'd0,32'd0);repeat(cycles)@(negedge cpu_clk);end
    endtask
    // A CPU read that completes after `waits` stalled clocks.
    task automatic cpu_read(input [31:0] addr,input [1:0] size,input bit fetch,input integer waits,output [31:0] data);
        begin
            data=addr[31:24]==8'h03 ? iwram[addr[14:2]] : rom(addr);
            write_tap=ram_port(0,addr,4'd0,32'd0);
            repeat(waits)begin read_tap=read_port(1,0,0,fetch,size,addr);@(negedge cpu_clk);end
            read_tap=read_port(1,0,1,fetch,size,addr);@(negedge cpu_clk);
            read_tap=0;
        end
    endtask
    function automatic [3:0] lanes_of(input [1:0] size,input [1:0] low);
        lanes_of=size==0 ? 4'b0001<<low : size==1 ? (low[1] ? 4'b1100 : 4'b0011) : 4'b1111;
    endfunction
    // Narrow data arrives right-justified and leaves lane-aligned, as the port does.
    function automatic [31:0] aligned(input [31:0] data,input [1:0] size,input [1:0] low);
        aligned=size==0 ? {24'd0,data[7:0]}<<(low*8) : size==1 ? {16'd0,data[15:0]}<<(low[1]*16) : data;
    endfunction
    task automatic store_iwram(input [31:0] addr,input [3:0] lanes,input [31:0] data);
        for(integer lane=0;lane<4;lane=lane+1)if(lanes[lane])iwram[addr[14:2]][lane*8+:8]=data[lane*8+:8];
    endtask
    // A CPU store; a stalled store presents the write port for `cycles` clocks.
    task automatic cpu_write(input [31:0] addr,data,input [1:0] size,input integer cycles);
        reg [3:0] lanes;
        begin
            lanes=lanes_of(size,addr[1:0]);
            if(addr[31:24]==8'h03)store_iwram(addr,lanes,aligned(data,size,addr[1:0]));
            read_tap=read_port(1,1,1,0,size,addr);
            write_tap=ram_port(addr[31:24]==8'h03,addr,lanes,aligned(data,size,addr[1:0]));
            repeat(cycles)@(negedge cpu_clk);
            read_tap=0;write_tap=ram_port(0,32'd0,4'd0,32'd0);
        end
    endtask
    // DMA writes reach the IWRAM port only; the CPU port is idle.
    task automatic dma_write(input [31:0] addr,data,input [1:0] size);
        reg [3:0] lanes;
        begin
            lanes=lanes_of(size,addr[1:0]);
            store_iwram(addr,lanes,aligned(data,size,addr[1:0]));
            read_tap=0;
            write_tap=ram_port(1,addr,lanes,aligned(data,size,addr[1:0]));
            @(negedge cpu_clk);
            write_tap=ram_port(0,32'd0,4'd0,32'd0);
        end
    endtask

    reg [31:0] scratch;
    // Unrelated guest traffic that never touches the generator words.
    function automatic [31:0] other_word(input integer pick);
        reg [31:0] addr;
        begin
            addr={17'h00600,13'(pick),2'b00};
            if(addr[14:2]==VAR_A[14:2] || addr[14:2]==VAR_B[14:2] || addr[14:2]==VAR_C[14:2])addr=OTHER;
            other_word=addr;
        end
    endfunction
    task automatic noise(input integer accesses);
        reg [31:0] addr;
        begin
            for(integer n=0;n<accesses;n=n+1)begin
                addr=other_word($urandom);
                case($urandom%9)
                    0:cpu_read(addr,2,0,$urandom%3,scratch);
                    1:cpu_read({addr[31:2],2'b00}|($urandom&2),1,0,0,scratch);
                    2:cpu_read(addr|($urandom&3),0,0,0,scratch);
                    3:cpu_write(addr,$urandom,2,1);
                    4:cpu_write(addr|($urandom&3),$urandom,0,1);
                    5:cpu_write({addr[31:2],2'b00}|($urandom&2),$urandom,1,1);
                    6:dma_write(addr,$urandom,2);
                    7:cpu_read(CODE+($urandom&32'hfc),2,1,0,scratch); // code in IWRAM
                    default:cpu_read(32'h08001000+($urandom&32'hffc),2,0,2,scratch);
                endcase
                if($urandom%4==0)bus_idle(1+$urandom%3);
            end
        end
    endtask
    // One call of the generator, as compiled: ldr r2,=var; ldr r1,[r2];
    // ldr r0,=M; mul r0,r1 | ldr r1,=C; add r0,r1; str r0,[r2]; lsr; bx lr.
    // The store writes lcg of the value loaded, whatever happened since.
    task automatic step_load(input [31:0] variable,input bit code_in_iwram,output [31:0] x);
        reg [31:0] literal;
        begin
            cpu_read(variable,2,0,1,x);
            if(code_in_iwram)cpu_read(CODE+32'h40,2,1,0,scratch);
            cpu_read(LITERAL_M,2,0,3,literal);
            if(literal!==MULTIPLIER)$fatal(1,"ROM model");
            bus_idle(3);
        end
    endtask
    task automatic step_store(input [31:0] variable,input bit code_in_iwram,input [31:0] x);
        begin
            if(code_in_iwram)cpu_read(CODE+32'h44,2,1,0,scratch);
            cpu_read(LITERAL_C,2,0,3,scratch);
            bus_idle(1);
            cpu_write(variable,lcg(x),2,1);
            bus_idle(2);
        end
    endtask
    task automatic plain_step(input [31:0] variable);
        reg [31:0] x;
        begin step_load(variable,0,x);step_store(variable,0,x);end
    endtask
    // An interrupt taken between instructions: register pushes, the handler
    // table, handler code in IWRAM, I/O, other variables, then the pops.
    // steps: how many times the handler calls the generator itself.
    task automatic interrupt(input integer words,input integer steps);
        begin
            for(integer n=0;n<words;n=n+1)cpu_write(STACK-4*n,$urandom,2,1);
            cpu_read(TABLE,2,0,1,scratch);
            cpu_read(32'h04000200,2,0,0,scratch);
            for(integer n=0;n<4;n=n+1)cpu_read(CODE+4*n,2,1,0,scratch);
            cpu_write(OTHER,$urandom,2,1);cpu_write(OTHER+2,$urandom,1,1);
            cpu_read(OTHER,2,0,0,scratch);
            repeat(steps)plain_step(VAR_A);
            for(integer n=words-1;n>=0;n=n-1)cpu_read(STACK-4*n,2,0,0,scratch);
        end
    endtask
    // A step with an interrupt (`burst` pushed words) between load and store.
    task automatic generator_step(input [31:0] variable,input bit code_in_iwram,input integer burst,input integer nested);
        reg [31:0] x;
        begin
            step_load(variable,code_in_iwram,x);
            if(burst>0 || nested>0)interrupt(burst,nested);
            step_store(variable,code_in_iwram,x);
        end
    endtask
    task automatic ram_clear;
        for(integer n=0;n<8192;n=n+1)cpu_write(32'h03000000+4*n,0,2,1);
    endtask

    // ------------------------------------------------------------- checks
    integer checks=0;
    function automatic integer decimal(input [31:0] value);
        decimal=0;
        for(integer digit=7;digit>=0;digit=digit-1)decimal=decimal*10+integer'(value[digit*4+:4]);
    endfunction
    task automatic expect_advances(input integer expected,input string what);
        begin
            bus_idle(6);
            if(!counter.mode || counter.count!==bcd(expected))
                $fatal(1,"%s: %0d advances counted (mode %0d), expected %0d",what,decimal(counter.count),counter.mode,expected);
            checks=checks+1;
        end
    endtask
    // The model's verdict: steps from the seed to the variable's value now.
    task automatic expect_from(input [31:0] seed_value,input [31:0] variable,input string what);
        integer steps;
        begin
            steps=lcg_distance(seed_value,iwram[variable[14:2]],20000);
            if(steps<0)$fatal(1,"%s: the model cannot reach the variable from the seed",what);
            expect_advances(steps,what);
        end
    endtask
    task automatic expect_locked(input bit locked,input [31:0] variable,input string what);
        begin
            if(detector.locked!==locked || (locked && detector.index!==variable[14:2]))
                $fatal(1,"%s: lock %0d on word %h",what,detector.locked,detector.index);
            checks=checks+1;
        end
    endtask
    // The value and the letter the overlay receives, after the crossing.
    task automatic expect_video(input [31:0] value,input bit rng,input string what);
        begin
            read_tap=0;write_tap=ram_port(0,32'd0,4'd0,32'd0);
            repeat(30)@(negedge video_clk);
            if(video_bcd!==value || video_rng!==rng)
                $fatal(1,"%s: video %h rng %0d, expected %h rng %0d",what,video_bcd,video_rng,value,rng);
            @(negedge cpu_clk);
            checks=checks+1;
        end
    endtask
    task automatic bridge_write(input [31:0] addr,data);
        begin
            @(negedge host_clk);bridge_addr=addr;bridge_wr_data=data;bridge_wr=1;
            @(negedge host_clk);bridge_wr=0;
        end
    endtask
    // `value` is the list value read back; RNG advances for 3 and 4.
    task automatic expect_setting(input [2:0] value,input string what);
        reg [31:0] wire_value;
        begin
            @(negedge host_clk);bridge_addr=32'h10000034;
            @(negedge host_clk);
            wire_value=endian_little ? {5'd0,value,24'd0} : {29'd0,value};
            if(bridge_rdata!==wire_value)$fatal(1,"%s: readback %h, expected %h",what,bridge_rdata,wire_value);
            repeat(8)@(negedge cpu_clk);
            if(shows!==(value>=3))$fatal(1,"%s: RNG choice %0d in the execution clock",what,shows);
            checks=checks+1;
        end
    endtask
    task automatic guest_frames(input integer count);
        repeat(count)begin
            guest_line=8'd159;bus_idle(3);guest_line=8'd160;bus_idle(3);guest_line=8'd0;bus_idle(3);
        end
    endtask
    task automatic enter_cartridge;
        begin pc=32'h08000000;bus_idle(2);pc=32'h080000c0;bus_idle(2);end
    endtask
    // The guest is held while the state machine rewrites RAM and registers.
    // Its copies, in either order around the register writes and even a read
    // and store of the generator's own step, are not the game's.
    task automatic memory_load(input [31:0] value);
        reg [31:0] x;
        begin
            hold=1;
            for(integer n=0;n<16;n=n+1)cpu_read(32'h03005D00+4*n,2,0,0,scratch);
            cpu_write(VAR_A,value,2,1);
            for(integer n=0;n<16;n=n+1)cpu_write(32'h03005D00+4*n+32'h100,$urandom,2,1);
            state_restore=1;bus_idle(1);state_restore=0;
            cpu_read(VAR_A,2,0,0,x);bus_idle(4);cpu_write(VAR_A,lcg(x),2,1);
            hold=0;bus_idle(2);
        end
    endtask

    // A Memory load whose image holds `value` in the generator word: the
    // state machine rewrites RAM after the registers, the guest held.
    task automatic memory_image(input [31:0] value);
        begin
            hold=1;bus_idle(2);
            state_restore=1;bus_idle(1);state_restore=0;
            for(integer n=0;n<8;n=n+1)cpu_write(32'h03005D60+4*n,$urandom,2,1);
            cpu_write(VAR_A,value,2,1);
            for(integer n=0;n<8;n=n+1)cpu_write(32'h03005DA0+4*n,$urandom,2,1);
            hold=0;bus_idle(2);
            expect_advances(0,"Memory image loaded");
        end
    endtask
    reg [31:0] seed_a,value;
    integer steps_before;
    initial begin
        bus_idle(4);counter_reset=0;out_reset=0;
        // ------------------------------------------------ the setting
        expect_setting(0,"Frame counter defaults to off");
        bridge_write(32'h10000034,3);expect_setting(3,"RNG advances, left");
        bridge_write(32'h10000038,0);expect_setting(3,"other address ignored");
        bridge_write(32'h10000034,2);expect_setting(2,"frames, right");
        bridge_write(32'h10000034,4);expect_setting(4,"RNG advances, right");
        bridge_write(32'h10000034,7);expect_setting(0,"out of range is off");
        bridge_write(32'h10000034,32'h00000103);expect_setting(0,"wide value is off");
        endian_little=1;
        bridge_write(32'h10000034,32'h03000000);expect_setting(3,"little-endian RNG advances");
        bridge_write(32'h10000034,32'h00000003);expect_setting(0,"little-endian wide value");
        bridge_write(32'h10000034,32'h04000000);expect_setting(4,"little-endian RNG advances again");
        // The execution clock's copy has no reset: a video reset leaves it.
        @(negedge cpu_clk);out_reset=1;@(negedge cpu_clk);
        if(shows!==1)$fatal(1,"Video reset changed the count choice");
        out_reset=0;expect_setting(4,"setting after a video reset");

        // ------------------------------------------------ BIOS, entry, Emerald
        // Generator-like activity before the entry point is not counted.
        generator_step(VAR_A,0,0,0);generator_step(VAR_A,0,0,0);
        expect_advances(0,"before the entry point");
        enter_cartridge();
        expect_locked(0,VAR_A,"entry point releases the lock");
        // RAM clear: zero stores everywhere, nothing read first.
        ram_clear();
        expect_advances(0,"RAM clear");
        expect_locked(0,VAR_A,"RAM clear does not lock");
        noise(200);
        // No seed: the first step goes from 0, and locks.
        generator_step(VAR_A,0,0,0);
        expect_locked(1,VAR_A,"first step locks");
        expect_advances(1,"first step from the clear");
        repeat(20)begin noise(10);generator_step(VAR_A,0,0,0);end
        expect_from(0,VAR_A,"steps with unrelated traffic");
        expect_video(bcd(21),1,"RNG advances on screen");

        // Interrupts between a step's load and its store, once locked.
        repeat(10)generator_step(VAR_A,0,6,0);
        expect_from(0,VAR_A,"interrupts inside steps");
        // An interrupt that steps the generator inside a main-loop step: the
        // late store rewrites the interrupt's result, one step in all.
        value=iwram[VAR_A[14:2]];
        generator_step(VAR_A,0,4,1);
        if(lcg_distance(value,iwram[VAR_A[14:2]],2)!=1)$fatal(1,"nested step model");
        expect_from(0,VAR_A,"step inside a step");
        // Two interrupt steps inside a main-loop step: the late store puts the
        // generator back one step, and the count follows it down.
        value=iwram[VAR_A[14:2]];
        generator_step(VAR_A,0,4,2);
        if(lcg_distance(value,iwram[VAR_A[14:2]],2)!=1)$fatal(1,"double step model");
        expect_from(0,VAR_A,"two interrupt steps inside a step");
        // Both calls of a 32-bit value raced that way, back to back.
        generator_step(VAR_A,0,0,2);generator_step(VAR_A,0,2,2);
        expect_from(0,VAR_A,"two raced calls");
        // One interrupt step inside a call and one right after its store.
        generator_step(VAR_A,0,0,1);plain_step(VAR_A);
        expect_from(0,VAR_A,"interrupt steps either side of a store");
        // Two interrupts inside one call, one step each.
        step_load(VAR_A,0,value);interrupt(2,1);interrupt(3,1);step_store(VAR_A,0,value);
        expect_from(0,VAR_A,"two interrupts inside a call");
        // An interrupt's own call raced by a nested interrupt that steps
        // twice: the interrupt's store goes back one step, the main store
        // then leaves the generator where it is.
        begin : nested_race
            reg [31:0] inner;
            step_load(VAR_A,0,value);
            step_load(VAR_A,0,inner);plain_step(VAR_A);plain_step(VAR_A);step_store(VAR_A,0,inner);
            step_store(VAR_A,0,value);
        end
        expect_from(0,VAR_A,"nested race");
        // A store repeated while the bus waits is one step.
        cpu_read(VAR_A,2,0,0,value);bus_idle(8);cpu_write(VAR_A,lcg(value),2,4);
        expect_from(0,VAR_A,"stalled store");
        // Generator code running from IWRAM: its fetches are not data.
        repeat(3)generator_step(VAR_A,1,0,0);
        expect_from(0,VAR_A,"code in IWRAM");
        // The guest pauses: no bus activity, nothing moves.
        steps_before=decimal(counter.count);
        bus_idle(5000);
        expect_advances(steps_before,"paused guest");

        // Second generator elsewhere: seeded and stepped, never counted.
        cpu_write(VAR_B,32'h12345678,2,1);
        repeat(5)begin generator_step(VAR_B,0,0,0);generator_step(VAR_A,0,0,0);end
        expect_from(0,VAR_A,"second generator ignored");
        expect_locked(1,VAR_A,"stays on the first generator");

        // ------------------------------------------------ reseeds
        seed_a=32'hCAFEF00D;cpu_write(VAR_A,seed_a,2,1);
        expect_advances(0,"reseed");
        repeat(7)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"steps after a reseed");
        // Storing the value already there is not a new seed.
        cpu_write(VAR_A,iwram[VAR_A[14:2]],2,1);
        expect_from(seed_a,VAR_A,"same value stored again");
        // Byte and halfword stores give the word a new value: a new seed that
        // also releases the lock; the next step finds the generator again
        // and counts from the value it loads.
        cpu_write(VAR_A+1,32'h000000A5,0,1);
        seed_a=iwram[VAR_A[14:2]];
        expect_advances(0,"byte store");
        expect_locked(0,VAR_A,"byte store releases the lock");
        generator_step(VAR_A,0,0,0);
        expect_locked(1,VAR_A,"step after a byte store locks again");
        expect_from(seed_a,VAR_A,"step after a byte store");
        cpu_write(VAR_A+2,32'h00005AA5,1,1);
        seed_a=iwram[VAR_A[14:2]];
        expect_advances(0,"halfword store");
        expect_locked(0,VAR_A,"halfword store releases the lock");
        repeat(2)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"steps after a halfword store");
        // The same value stored again in one byte still releases the lock.
        cpu_write(VAR_A,{24'd0,iwram[VAR_A[14:2]][7:0]},0,1);
        expect_advances(0,"unchanged byte store");
        expect_locked(0,VAR_A,"unchanged byte store releases the lock");
        seed_a=iwram[VAR_A[14:2]];
        generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"step after an unchanged byte store");
        // DMA into the word: a new value is a seed, the next value is a step.
        seed_a=32'h0BADCAFE;dma_write(VAR_A,seed_a,2);
        expect_advances(0,"DMA seed");
        dma_write(VAR_A,lcg(seed_a),2);
        generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"DMA step");
        // Two stores in consecutive clocks: the second is judged against the
        // first, never against the value before it.
        value=iwram[VAR_A[14:2]];
        cpu_write(VAR_A,32'h13572468,2,1);cpu_write(VAR_A,lcg(value),2,1);
        seed_a=lcg(value);
        expect_advances(0,"back-to-back stores");
        generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"step after back-to-back stores");
        // A raced call right after a seed counts from the seed.
        seed_a=32'h2468ACE0;cpu_write(VAR_A,seed_a,2,1);
        generator_step(VAR_A,0,0,2);generator_step(VAR_A,0,1,1);
        expect_from(seed_a,VAR_A,"raced calls after a seed");
        // Three interrupt steps inside one call are beyond what the count
        // follows: the late store is a new seed and the count restarts.
        step_load(VAR_A,0,value);repeat(3)plain_step(VAR_A);step_store(VAR_A,0,value);
        seed_a=iwram[VAR_A[14:2]];
        expect_advances(0,"three interrupt steps inside a call");
        repeat(2)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"steps after a late store three steps back");
        // A step back never goes below 0: the value before the last advance
        // stored right after a seed.
        plain_step(VAR_A);
        begin : back_at_zero
            reg [31:0] before_step;
            before_step=detector.previous;
            cpu_write(VAR_A,32'h55AA55AA,2,1);
            expect_advances(0,"seed before a step back");
            cpu_write(VAR_A,before_step,2,1);
            expect_advances(0,"step back at 0");
            seed_a=before_step;
        end
        repeat(2)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"steps after a step back at 0");
        // A RAM clear while locked (a hard reset that skips the entry point).
        ram_clear();
        expect_advances(0,"RAM clear while locked");
        generator_step(VAR_A,0,0,0);
        expect_from(0,VAR_A,"step after a clear while locked");

        // ------------------------------------------------ Memories
        // A restore zeroes the count and keeps the generator.
        state_restore=1;bus_idle(1);state_restore=0;
        expect_advances(0,"restore zeroes");
        expect_locked(1,VAR_A,"restore keeps the lock");
        seed_a=iwram[VAR_A[14:2]];
        generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"step after a restore");
        // A save copies RAM while the guest is held, here between a step's
        // load and store before the first lock: unseen, the step still locks.
        enter_cartridge();ram_clear();
        cpu_read(VAR_A,2,0,1,value);
        hold=1;for(integer n=0;n<32;n=n+1)cpu_read(32'h03000000+4*n,2,0,0,scratch);hold=0;
        bus_idle(4);cpu_write(VAR_A,lcg(value),2,1);
        expect_locked(1,VAR_A,"a Memories save between load and store");
        expect_advances(1,"step across a Memories save");
        // A load rewrites the variable while held and zeroes the count; the
        // first step after it counts even with an interrupt inside it.
        memory_load(32'h76543210);
        seed_a=iwram[VAR_A[14:2]];
        expect_advances(0,"Memory load");
        expect_locked(1,VAR_A,"Memory load keeps the lock");
        generator_step(VAR_A,0,5,0);
        repeat(2)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"steps after a Memory load");
        // A Memory saved between a step's load and its store, then loaded:
        // the store that follows the load is one step.
        step_load(VAR_A,0,value);
        memory_image(value);
        interrupt(4,0);
        step_store(VAR_A,0,value);
        expect_from(value,VAR_A,"Memory saved inside a step");
        // A Memory saved before the generator was first called: the load
        // rewrites the word with the cleared value and steps count from it.
        memory_image(32'h00000000);
        repeat(3)generator_step(VAR_A,0,0,0);
        expect_from(0,VAR_A,"Memory saved before the first step");
        // Loaded before this session's first step (nothing locked yet): the
        // next call is found from its load, as after the entry point.
        enter_cartridge();ram_clear();
        memory_load(32'h00ABCDEF);
        seed_a=iwram[VAR_A[14:2]];
        expect_locked(0,VAR_A,"load before the first step");
        repeat(3)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"steps after a load before the first step");
        // Before the first lock, halfword reads and stores between a step's
        // load and its store are not data reads, so the step still locks.
        enter_cartridge();ram_clear();
        step_load(VAR_A,0,value);
        cpu_read(32'h03007E42,2'd1,0,0,scratch);cpu_write(32'h03007E40,32'h12345678,2,1);
        step_store(VAR_A,0,value);
        expect_locked(1,VAR_A,"halfword read and store inside the first step");
        expect_from(value,VAR_A,"first step around a halfword read and a store");
        // A generator load that hits the cache right after a read of another
        // word: its contents come from the RAM's output a clock after the
        // tap, not from the word read before, so the step still locks.
        enter_cartridge();ram_clear();
        cpu_write(VAR_B,32'h13572468,2,1);
        cpu_read(VAR_B,2,0,0,scratch);cpu_read(VAR_A,2,0,0,value);
        cpu_read(LITERAL_M,2,0,3,scratch);bus_idle(3);
        cpu_write(VAR_A,lcg(value),2,1);
        expect_locked(1,VAR_A,"zero-wait load after another read");
        expect_from(value,VAR_A,"step with a zero-wait load");
        // Unlocked, with the variable the last word read: the load's rewrite
        // keeps the remembered contents right, so the restored step's store
        // still locks.
        enter_cartridge();ram_clear();
        step_load(VAR_A,0,value);
        memory_image(32'h0BEEF123);
        step_store(VAR_A,0,32'h0BEEF123);
        expect_locked(1,VAR_A,"restored step locks");
        expect_from(32'h0BEEF123,VAR_A,"restored step before the first lock");

        // ------------------------------------------------ boot orderings
        // Seed before the first step (seeded at boot).
        enter_cartridge();ram_clear();noise(50);
        seed_a=32'h00004A7B;cpu_write(VAR_A,seed_a,2,1);
        noise(50);
        expect_advances(0,"seed before the first step");
        expect_locked(0,VAR_A,"a seed alone does not lock");
        generator_step(VAR_A,1,0,0); // its fetches from IWRAM do not hide the load
        expect_advances(1,"first step after a boot seed");
        repeat(9)generator_step(VAR_A,1,3,0);
        expect_from(seed_a,VAR_A,"steps after a boot seed");
        // Seed after a few steps (seeded later, on a title screen).
        enter_cartridge();ram_clear();
        repeat(4)generator_step(VAR_A,0,0,0);
        expect_from(0,VAR_A,"steps before the title-screen seed");
        seed_a=32'h0000BEEF;cpu_write(VAR_A,seed_a,2,1);
        expect_advances(0,"title-screen seed");
        repeat(6)generator_step(VAR_A,0,2,0);
        expect_from(seed_a,VAR_A,"steps after the title-screen seed");
        // An interrupt between load and store before the lock hides that
        // step (documented); the next step locks and counts from there.
        enter_cartridge();ram_clear();
        generator_step(VAR_A,0,3,0);
        expect_advances(0,"interrupted first step");
        generator_step(VAR_A,0,0,0);
        expect_advances(1,"step after an interrupted first step");

        // Guest reset, then a game whose generator is elsewhere: the lock
        // from before must not survive.
        counter_reset=1;bus_idle(3);counter_reset=0;
        expect_advances(0,"guest reset");
        expect_locked(0,VAR_A,"guest reset releases the lock");
        generator_step(VAR_C,0,0,0);
        expect_advances(0,"BIOS after a reset");
        enter_cartridge();ram_clear();
        repeat(5)generator_step(VAR_C,0,0,0);
        expect_from(0,VAR_C,"another game's generator");
        expect_locked(1,VAR_C,"locked on the new word");
        // The entry point releases the lock too.
        enter_cartridge();ram_clear();
        repeat(2)generator_step(VAR_A,0,0,0);
        expect_from(0,VAR_A,"generator moved after a soft reset");
        // A Memory load does not: Memories of another game are refused by the
        // image's identity check, so the generator's word stays the same.
        memory_load(32'h00000000);
        seed_a=iwram[VAR_A[14:2]];
        expect_locked(1,VAR_A,"Memory load keeps the generator");
        repeat(3)generator_step(VAR_A,0,0,0);
        expect_from(seed_a,VAR_A,"generator kept through a Memory load");

        // ------------------------------------------------ long run
        // Random traffic, interrupts (some stepping the generator themselves),
        // code in IWRAM and a second generator. The first step is plain: an
        // interrupt inside it would hide it, as checked above.
        enter_cartridge();ram_clear();
        for(integer n=1;n<=3000;n=n+1)begin
            if($urandom%3==0)noise(1+$urandom%6);
            if(n==1)generator_step(VAR_A,0,0,0);
            else generator_step(VAR_A,$urandom%5==0,($urandom%4==0) ? 1+$urandom%5 : 0,
                ($urandom%25==0) ? 1+$urandom%2 : 0);
            if($urandom%40==0)generator_step(VAR_B,0,0,0);
            if(n%250==0)expect_from(0,VAR_A,"long run");
        end
        if(lcg_distance(0,iwram[VAR_A[14:2]],20000)<3000)$fatal(1,"long run too short");

        // ------------------------------------------------ count limits
        @(negedge cpu_clk);counter.count=32'h00000009;
        generator_step(VAR_A,0,0,0);expect_advances(10,"carry into tens");
        @(negedge cpu_clk);counter.count=32'h99999998;
        generator_step(VAR_A,0,0,0);expect_advances(99999999,"maximum");
        generator_step(VAR_A,0,0,0);expect_advances(99999999,"saturated");
        generator_step(VAR_A,0,0,2);expect_advances(99999999,"no step back once saturated");
        cpu_write(VAR_A,32'h00000001,2,1);expect_advances(0,"seed after saturation");

        // ------------------------------------------------ choosing the count
        // One count: of RNG advances or of frames, as chosen. A change
        // restarts it at 0; the detector keeps its lock either way.
        enter_cartridge();ram_clear();
        repeat(3)begin guest_frames(1);generator_step(VAR_A,0,0,0);generator_step(VAR_A,0,0,0);end
        expect_advances(6,"frames are not counted with RNG chosen");
        expect_video(32'h6,1,"RNG advances selected");
        bridge_write(32'h10000034,32'h02000000);
        expect_video(32'h0,0,"frames selected: the count restarts");
        generator_step(VAR_A,0,0,0);guest_frames(2);
        expect_video(32'h2,0,"frames counted, advances not");
        // A seed does not clear the frame count.
        cpu_write(VAR_A,32'h00ABCDEF,2,1);bus_idle(6);
        if(counter.mode || counter.count!==32'h2)$fatal(1,"a seed moved the frame count: %h",counter.count);
        repeat(2)generator_step(VAR_A,0,0,0);
        expect_locked(1,VAR_A,"lock kept while frames are counted");
        bridge_write(32'h10000034,32'h00000000);
        guest_frames(1);
        if(counter.mode || counter.count!==32'h3)$fatal(1,"Off counts frames: mode %0d count %h",counter.mode,counter.count);
        bridge_write(32'h10000034,32'h04000000);
        expect_video(32'h0,1,"RNG chosen again: the count restarts");
        generator_step(VAR_A,0,0,0);generator_step(VAR_A,0,0,0);
        expect_advances(2,"advances counted from the change");
        $display("PASS: RNG advance counter: lock, %0d count checks against the generator model, raced calls and steps back, seeds, partial and DMA stores, second generator, Memories, restarts, limits and the setting",checks);
        $finish;
    end
    initial begin #2000000000;$fatal(1,"RNG counter timeout");end
endmodule
