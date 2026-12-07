`timescale 1ns/1ps
// RNG jump, unit level: gba_rng_jump_setting (the two target sliders, their
// digit table and the action, in the bridge clock), gba_frame_counter (the
// jump and the BCD count), gba_rng_detector (the generator and its own steps)
// and gba_state_memory_access (the store), with the memory map's taps and its
// CPU-side port modelled as in gba_rng_counter_tb, the real Frame counter
// setting for the count choice, and frame control's freeze and the Memories
// drain request as bench signals. The oracle is a software model of the
// generator.
//
// Checks: every slider value from 0 to 1099 and wide ones in both word
// orders against min(value, 999) in BCD, writes ignored while a jump is
// outstanding, the action only for its value; jumps from several counts to
// several targets (count + 1, 999999, random ones), each leaving the
// detector's value, the value before it, the word in RAM and the BCD count
// exactly where the game's own steps would, so its next step counts as
// target + 1 and a step back as target - 1; a game step whose advance is
// reported in the claim clock, one and two below the target; a request
// arriving in the same clock as a change from RNG to Frames or Off, answered
// at once with nothing changed, the change then counting frames; jumps ignored
// with the target at or below the count, without a lock, without a freeze,
// with a drain asked for, with a load of the word waiting for its store,
// with the IWRAM port busy, with frames counted, before the count has
// started and past 999999; the freeze lost in the claim clock; a guest reset,
// the entry point and a Memory load arriving mid-jump; the store waiting for
// a busy memory map and for a presented CPU request.
// Run: verilator --binary --timing -Wno-fatal +define+GBK_RNG_JUMP --top-module gba_rng_jump_tb
//      src/rtl/overlay/*.sv src/rtl/state/gba_state_memory_access.sv src/tb/gba_rng_jump_tb.sv
module gba_rng_jump_tb;
    reg cpu_clk=0,video_clk=0,host_clk=0;
    always #12.5 cpu_clk=~cpu_clk;   // 40 MHz guest execution clock
    always #40.7 video_clk=~video_clk; // 12.288 MHz video clock
    always #6.7 host_clk=~host_clk;  // 74.25 MHz bridge clock

    localparam [31:0] MULTIPLIER=32'h41C64E6D,INCREMENT=32'h00006073;
    function automatic [31:0] lcg(input [31:0] x);
        lcg=x*MULTIPLIER+INCREMENT;
    endfunction
    function automatic [31:0] lcg_steps(input [31:0] x,input integer steps);
        begin for(integer n=0;n<steps;n=n+1)x=lcg(x);lcg_steps=x;end
    endfunction
    function automatic [31:0] bcd(input integer value);
        bcd=0;
        for(integer digit=0;digit<8;digit=digit+1)begin bcd[digit*4+:4]=4'(value%10);value=value/10;end
    endfunction
    function automatic integer decimal(input [31:0] value);
        decimal=0;
        for(integer digit=7;digit>=0;digit=digit-1)decimal=decimal*10+integer'(value[digit*4+:4]);
    endfunction

    // ------------------------------------------------------------ the design
    reg hold=0;
    reg [6:0] read_tap=0;
    reg [50:0] write_tap=0;
    reg [31:0] ram_rdata=0;
    reg counter_reset=1,state_restore=0,frozen=0,state_request=0;
    reg [7:0] guest_line=0;
    wire show_rng;
    reg [31:0] pc=0;
    wire unlock,advance,back,seed,video_rng;
    wire [31:0] video_bcd;
    wire jump_request,jump_done,jump_ready,jump_step,jump_write,jumping;
    wire jump_written;
    wire [23:0] jump_target;
    wire [12:0] jump_index;
    wire [31:0] jump_value;
    wire [50:0] tap;
    gba_rng_detector detector(.clk(cpu_clk),.unlock,.read_tap,.write_tap({hold,tap[49:0]}),.ram_rdata,
        .jump_step,.jump_ready,.jump_index,.jump_value,.advance,.back,.seed);
    gba_frame_counter counter(.cpu_clk,.reset(counter_reset),.pc,.guest_line,.state_restore,
        .show_rng,.rng_advance(advance),.rng_back(back),.rng_seed(seed),.unlock,
        .jump_request,.jump_target,.jump_done,.frozen,.state_request,.jump_ready,.jump_idle(map_idle),
        .jump_step,.jump_write,.jump_written,.jumping,.video_clk,.video_bcd,.video_rng);
    reg bridge_wr=0,endian_little=0;
    reg [31:0] bridge_addr=0,bridge_wr_data=0;
    gba_rng_jump_setting setting(.host_clk,.bridge_wr,.bridge_endian_little(endian_little),.bridge_addr,
        .bridge_wr_data,.cpu_clk,.request(jump_request),.target(jump_target),.done(jump_done));
    localparam [31:0] THOUSANDS=32'h1000003C,UNITS=32'h10000040,ACTION=32'h10000044,FRAME_COUNTER=32'h10000034;
    // The count's choice comes from the real "Frame counter" setting.
    gba_frame_counter_setting #(.ADDRESS(FRAME_COUNTER)) frame_counter_setting(.host_clk,.bridge_wr,
        .bridge_endian_little(endian_little),.bridge_addr,.bridge_wr_data,.bridge_rdata(),
        .video_clk,.video_reset(1'b0),.corner(),.cpu_clk,.show_rng);
    // A request reaching the execution clock in the same clock as a change
    // of the count's choice, and any claim since `claimed` was cleared.
    reg same_clock=0,claimed=0,request_seen=0;
    always @(posedge cpu_clk)begin
        request_seen<=jump_request;
        if(jump_request && !request_seen && counter.mode_change)same_clock<=1;
        if(jumping)claimed<=1;
    end
    // Requests that reached the execution clock, and claims made in the
    // clock a game step's advance is reported.
    integer requests=0,claim_advances=0;
    reg request_previous=0;
    always @(posedge cpu_clk)begin
        request_previous<=jump_request;if(jump_request && !request_previous)requests=requests+1;
        if(counter.jump_start && !jumping && advance)claim_advances=claim_advances+1;
    end

    // ------------------------------------------------------------- bus model
    localparam [31:0] VAR_A=32'h03005D80,OTHER=32'h03001230;
    localparam [31:0] LITERAL_M=32'h08000100,LITERAL_C=32'h08000104;
    reg [31:0] iwram[0:8191];
    initial for(integer n=0;n<8192;n=n+1)iwram[n]=32'h0BAD0000^(n*32'h9E3779B9);
    function automatic [6:0] read_port(input bit req,write,ready,fetch,input [1:0] size,input [31:0] addr);
        read_port={req,write,ready,fetch,size,addr[31:24]==8'h03};
    endfunction
    function automatic [50:0] ram_port(input bit write,input [31:0] addr,input [3:0] lanes,input [31:0] data);
        ram_port={1'b0,write,addr[14:2],lanes,data};
    endfunction
    always @(posedge cpu_clk)ram_rdata<=iwram[tap[48:36]];
    task automatic bus_idle(input integer cycles);
        begin read_tap=0;write_tap=ram_port(0,32'd0,4'd0,32'd0);repeat(cycles)@(negedge cpu_clk);end
    endtask
    task automatic cpu_read(input [31:0] addr,output [31:0] data);
        begin
            data=addr[31:24]==8'h03 ? iwram[addr[14:2]] : addr==LITERAL_M ? MULTIPLIER : INCREMENT;
            write_tap=ram_port(0,addr,4'd0,32'd0);
            read_tap=read_port(1,0,0,0,2,addr);@(negedge cpu_clk);
            read_tap=read_port(1,0,1,0,2,addr);@(negedge cpu_clk);
            read_tap=0;
        end
    endtask
    task automatic cpu_write(input [31:0] addr,data);
        begin
            if(addr[31:24]==8'h03)iwram[addr[14:2]]=data;
            read_tap=read_port(1,1,1,0,2,addr);
            write_tap=ram_port(addr[31:24]==8'h03,addr,4'b1111,data);
            @(negedge cpu_clk);
            read_tap=0;write_tap=ram_port(0,32'd0,4'd0,32'd0);
        end
    endtask
    reg [31:0] scratch;
    task automatic step_load(output [31:0] x);
        begin cpu_read(VAR_A,x);cpu_read(LITERAL_M,scratch);bus_idle(3);end
    endtask
    task automatic step_store(input [31:0] x);
        begin cpu_read(LITERAL_C,scratch);bus_idle(1);cpu_write(VAR_A,lcg(x));bus_idle(2);end
    endtask
    task automatic plain_step;
        reg [31:0] x;
        begin step_load(x);step_store(x);end
    endtask
    task automatic enter_cartridge;
        begin pc=32'h08000000;bus_idle(2);pc=32'h080000c0;bus_idle(2);end
    endtask

    // ----------------------------------------------------- the state port
    // The memory map behind the state port: its IWRAM port busy while
    // `port_busy`, and for `store_wait` clocks after each advance, so for that
    // long after the last one when the frame counter asks for the store. Like
    // the real map's idle, that does not cover a CPU request just presented,
    // which the port itself waits for. It answers a request in the next clock
    // and puts a store on the write tap as it lands in RAM.
    integer store_wait=0,stores=0,busy=0;
    reg cpu_req=0,map_ready=0,store_tap_valid=0,idle_previous=1,cpu_previous=0,port_busy=0;
    reg [50:0] store_tap=0;
    reg [31:0] started_addr=0;
    reg started_write=0;
    wire map_idle=busy==0 && !port_busy;
    wire map_req,map_write;
    wire [1:0] map_size;
    wire [31:0] map_addr,map_wdata;
    gba_state_memory_access port(.clk(cpu_clk),.reset(counter_reset),.held(1'b0),
        .jump_write,.jump_index,.jump_data(jump_value),.memory_idle(map_idle),.jump_done(jump_written),
        .state_valid(1'b0),.state_write(1'b0),.state_addr(32'd0),.state_wdata(32'd0),.state_ready(),
        .state_response(),.state_error(),.busy(),.state_rdata(),.state_response_ready(1'b0),
        .cpu_req,.cpu_write(1'b0),.cpu_size(2'd2),.cpu_addr(32'h08000000),.cpu_wdata(32'd0),.cpu_ready(),.cpu_rdata(),
        .memory_req(map_req),.memory_write(map_write),.memory_size(map_size),.memory_addr(map_addr),
        .memory_wdata(map_wdata),.memory_ready(map_ready),.memory_rdata(32'd0));
    assign tap=store_tap_valid ? store_tap : write_tap;
    always @(posedge cpu_clk)begin
        idle_previous<=map_idle;cpu_previous<=cpu_req;
        if(advance)busy<=store_wait;
        else if(busy>0)busy<=busy-1;
        map_ready<=map_req && !map_ready;
        started_addr<=map_addr;started_write<=map_write;
        // Each answer belongs to the access that asked for it.
        if(map_req && map_ready && (map_addr!==started_addr || map_write!==started_write))
            $fatal(1,"the map's answer went to another access");
        store_tap_valid<=0;
        if(map_req && map_write)begin
            // Only the jump stores here: it starts only with the map idle
            // and no CPU request, as one full word into IWRAM.
            if(!map_ready && (!idle_previous || cpu_previous))$fatal(1,"the store started with the map busy");
            if(map_addr[31:24]!=8'h03 || map_size!=2'd2 || map_addr[1:0]!=0)$fatal(1,"the store is not an IWRAM word");
            if(map_ready)begin
                iwram[map_addr[14:2]]=map_wdata;stores=stores+1;
                store_tap_valid<=1;store_tap<={1'b0,1'b1,map_addr[14:2],4'b1111,map_wdata};
            end
        end
    end

    // ------------------------------------------------------------- the bridge
    task automatic bridge_write(input [31:0] addr,data);
        begin
            @(negedge host_clk);bridge_addr=addr;bridge_wr_data=endian_little ?
                {data[7:0],data[15:8],data[23:16],data[31:24]} : data;bridge_wr=1;
            @(negedge host_clk);bridge_wr=0;
        end
    endtask
    // Two setting writes in consecutive bridge clocks.
    task automatic bridge_write_pair(input [31:0] addr0,data0,addr1,data1);
        begin
            @(negedge host_clk);bridge_addr=addr0;bridge_wr=1;
            bridge_wr_data=endian_little ? {data0[7:0],data0[15:8],data0[23:16],data0[31:24]} : data0;
            @(negedge host_clk);bridge_addr=addr1;
            bridge_wr_data=endian_little ? {data1[7:0],data1[15:8],data1[23:16],data1[31:24]} : data1;
            @(negedge host_clk);bridge_wr=0;
        end
    endtask
    // A Frame counter choice, once it has reached the execution clock.
    task automatic choose(input [31:0] value);
        begin bridge_write(FRAME_COUNTER,value);repeat(8)@(negedge cpu_clk);end
    endtask
    // One guest frame: VCOUNT from 159 to 160.
    task automatic guest_frame;
        begin guest_line=8'd159;bus_idle(3);guest_line=8'd160;bus_idle(3);guest_line=8'd0;bus_idle(2);end
    endtask
    integer checks=0;
    // The target the execution clock reads: each slider's value, above 999
    // counted as 999, in BCD, one bridge clock after its write.
    task automatic expect_target(input [31:0] thousands,units,input string what);
        reg [23:0] expected;
        begin
            @(negedge host_clk);@(negedge host_clk);
            expected={bcd(thousands>999 ? 999 : thousands)[11:0],bcd(units>999 ? 999 : units)[11:0]};
            if(jump_target!==expected)$fatal(1,"%s: target %h, expected %h",what,jump_target,expected);
            checks=checks+1;
        end
    endtask
    // The request has been answered in both clocks.
    task automatic wait_answered;
        integer waited;
        begin
            waited=0;
            do begin @(negedge cpu_clk);waited=waited+1;end
            while((jump_request || setting.outstanding) && waited<10000);
            if(waited>=10000)$fatal(1,"request not answered: jumping %0d, write %0d, count %h, target %h",
                jumping,counter.jump_write,counter.count,jump_target);
        end
    endtask

    // ------------------------------------------------------------- the jumps
    // The model's position: steps from `base` (the seed) to the word.
    reg [31:0] base=0;
    task automatic expect_state(input integer count,input string what);
        reg [31:0] x;
        begin
            x=lcg_steps(base,count);
            bus_idle(6);
            if(!counter.mode || counter.count!==bcd(count))
                $fatal(1,"%s: count %0d (mode %0d), expected %0d",what,decimal(counter.count),counter.mode,count);
            if(!detector.locked || detector.index!==VAR_A[14:2])$fatal(1,"%s: lock lost",what);
            if(detector.value!==x || iwram[VAR_A[14:2]]!==x)
                $fatal(1,"%s: value %h, RAM %h, model %h",what,detector.value,iwram[VAR_A[14:2]],x);
            if(count>0 && detector.previous!==lcg_steps(base,count-1))
                $fatal(1,"%s: previous %h, model %h",what,detector.previous,lcg_steps(base,count-1));
            checks=checks+1;
        end
    endtask
    // A jump to `target` while frozen; `carried` says whether it should run.
    task automatic jump(input integer target,input bit carried,input string what);
        integer count0,stores_before,clocks;
        begin
            count0=decimal(counter.count);stores_before=stores;
            bridge_write(THOUSANDS,target/1000);bridge_write(UNITS,target%1000);
            expect_target(target/1000,target%1000,what);
            while(busy>0)@(negedge cpu_clk);
            bridge_write(ACTION,1);
            clocks=0;
            while(!jumping && clocks<12)begin @(negedge cpu_clk);clocks=clocks+1;end
            if(jumping!==carried)$fatal(1,"%s: jump started %0d, expected %0d",what,jumping,carried);
            clocks=0;
            while(jumping)begin
                @(negedge cpu_clk);clocks=clocks+1;
            end
            wait_answered();
            if(carried)begin
                if(stores!==stores_before+1)$fatal(1,"%s: %0d stores",what,stores-stores_before);
                if(clocks>2*(target-count0)+store_wait+20)$fatal(1,"%s: %0d clocks for %0d steps",what,clocks,target-count0);
                expect_state(target,what);
            end else begin
                if(stores!==stores_before)$fatal(1,"%s: an ignored jump stored",what);
                if(detector.locked)expect_state(count0,what);
                else if(counter.count!==bcd(count0))$fatal(1,"%s: the count moved",what);
            end
        end
    endtask
    // A game step whose store lands as the request arrives: its advance is
    // reported in the claim clock, before the count shows it, and the jump
    // still stops exactly at the target, `ahead` above the count before.
    task automatic claim_race(input integer ahead,input string what);
        integer count0,stores_before,claims_before;
        reg [31:0] x;
        begin
            count0=decimal(counter.count);stores_before=stores;claims_before=claim_advances;
            bridge_write(THOUSANDS,(count0+ahead)/1000);bridge_write(UNITS,(count0+ahead)%1000);
            expect_target((count0+ahead)/1000,(count0+ahead)%1000,what);
            step_load(x);cpu_read(LITERAL_C,scratch);bus_idle(1);
            fork
                bridge_write(ACTION,1);
                begin
                    @(negedge cpu_clk);
                    while(!(setting.request_sync[1]!==setting.done_toggle && setting.request_sync[2]===setting.done_toggle))
                        @(negedge cpu_clk);
                    cpu_write(VAR_A,lcg(x));
                end
            join
            wait_answered();
            if(claim_advances!==claims_before+1)$fatal(1,"%s: the advance was not in the claim clock",what);
            if(stores!==stores_before+1)$fatal(1,"%s: %0d stores",what,stores-stores_before);
            expect_state(count0+ahead,what);
        end
    endtask
    // The game's next step after a jump counts as target + 1.
    task automatic game_step(input string what);
        integer count0;
        begin
            count0=decimal(counter.count);
            plain_step();expect_state(count0+1,what);
        end
    endtask

    integer target;
    initial begin
        bus_idle(4);counter_reset=0;
        choose(3);  // RNG, left
        // ------------------------------------------------ sliders and action
        expect_target(0,0,"sliders default to 0");
        // Every value up to 1099 on both sliders, then wide ones, in both
        // word orders.
        for(integer n=0;n<1100;n=n+1)begin
            bridge_write(THOUSANDS,n);bridge_write(UNITS,1099-n);expect_target(n,1099-n,"slider value");
        end
        for(integer order=0;order<2;order=order+1)begin
            reg [31:0] wide[0:11];
            endian_little=order;
            wide='{32'd999,32'd1000,32'd1023,32'd1024,32'd1025,32'd2047,32'h0000FFFF,32'h00010000,
                32'h7FFFFFFF,32'h80000000,32'h80000005,32'hFFFFFFFF};
            for(integer n=0;n<12;n=n+1)begin
                bridge_write(THOUSANDS,wide[n]);bridge_write(UNITS,wide[11-n]);
                expect_target(wide[n],wide[11-n],"wide slider value");
                bridge_write(THOUSANDS,n*83);bridge_write(UNITS,wide[n]);
                expect_target(n*83,wide[n],"wide units value");
            end
        end
        endian_little=0;
        bridge_write(THOUSANDS,120);bridge_write(UNITS,813);expect_target(120,813,"slider values");
        bridge_write(32'h10000038,7);expect_target(120,813,"other address ignored");
        // Frozen with no generator: requests are answered as ignored. An
        // action write of another value is no request at all.
        frozen=1;
        requests=0;
        bridge_write(ACTION,2);bridge_write(ACTION,0);bridge_write(ACTION,32'h01000000);
        repeat(20)@(negedge cpu_clk);
        if(requests || jump_request || setting.outstanding)$fatal(1,"an action write of another value made a request");
        jump(500,0,"no lock");

        // ------------------------------------------------ lock, start
        // Before the entry point the count has not started: a lock alone is
        // not enough.
        for(integer n=0;n<16;n=n+1)cpu_write(32'h03005D60+4*n,0);
        plain_step();
        if(!detector.locked)$fatal(1,"no lock before the entry point");
        base=iwram[VAR_A[14:2]]; // the count holds at 0 until the entry point
        jump(10,0,"count not started");
        enter_cartridge();
        for(integer n=0;n<16;n=n+1)cpu_write(32'h03005D60+4*n,0);
        base=0;
        plain_step();expect_state(1,"first step after the entry point");
        // Not frozen, a drain asked for, the IWRAM port busy, frames counted,
        // a load waiting for its store.
        frozen=0;jump(20,0,"not frozen");frozen=1;
        state_request=1;jump(20,0,"drain asked for");state_request=0;
        port_busy=1;jump(20,0,"IWRAM port busy");port_busy=0;
        // Frames counted: the count restarts at 0 and no jump starts. Back to
        // RNG advances, the count restarts again, from the generator's place.
        choose(1);
        if(counter.mode || counter.count!==0)$fatal(1,"frames chosen: mode %0d, count %h",counter.mode,counter.count);
        begin
            integer stores_before;
            stores_before=stores;
            bridge_write(THOUSANDS,0);bridge_write(UNITS,20);bridge_write(ACTION,1);
            wait_answered();
            if(stores!==stores_before || counter.count!==0 || detector.value!==iwram[VAR_A[14:2]])
                $fatal(1,"a jump ran with frames counted");
            checks=checks+1;
        end
        choose(3);
        base=iwram[VAR_A[14:2]];
        expect_state(0,"RNG advances chosen again");
        plain_step();expect_state(1,"first step after choosing RNG again");
        begin
            reg [31:0] x;
            step_load(x);
            jump(20,0,"a load waiting for its store");
            step_store(x);expect_state(2,"the step frozen inside its call");
        end
        // A game step reported in the claim clock: count + 1 and count + 2.
        claim_race(1,"claim clock advance, target count + 1");
        claim_race(2,"claim clock advance, target count + 2");
        jump(6,1,"count + 1");
        game_step("game step after count + 1");
        jump(7,0,"target equal to the count");
        jump(2,0,"target below the count");
        jump(1234,1,"to 1234");
        game_step("game step after 1234");
        // A store of the value before the last advance is a step back.
        cpu_write(VAR_A,detector.previous);
        bus_idle(6);
        if(counter.count!==bcd(1234))$fatal(1,"step back after a jump: %h",counter.count);
        game_step("step after the step back");
        store_wait=7;
        for(integer n=0;n<12;n=n+1)begin
            target=decimal(counter.count)+1+$urandom%(n<6 ? 40 : 3000);
            jump(target,1,"random target");
            store_wait=$urandom%9;
            repeat($urandom%3)game_step("game steps between jumps");
        end
        // A CPU request presented as the store is due: the store waits for it.
        store_wait=0;
        fork
            jump(decimal(counter.count)+30,1,"store behind a CPU request");
            begin wait(jumping);@(negedge cpu_clk);cpu_req=1;wait(counter.jump_write);repeat(12)@(negedge cpu_clk);cpu_req=0;end
        join
        // Slider writes while a jump is outstanding are ignored, then too.
        begin
            integer long_target;
            long_target=decimal(counter.count)+20000;
            bridge_write(THOUSANDS,long_target/1000);bridge_write(UNITS,long_target%1000);
            expect_target(long_target/1000,long_target%1000,"before a long jump");
            bridge_write(ACTION,1);
            while(!jumping)@(negedge cpu_clk);
            bridge_write(THOUSANDS,3);bridge_write(UNITS,4);
            expect_target(long_target/1000,long_target%1000,"slider writes during a jump");
            while(jumping)@(negedge cpu_clk);
            wait_answered();
            expect_target(long_target/1000,long_target%1000,"slider writes during a jump stay ignored");
            expect_state(long_target,"jump with slider writes during it");
        end
        // Frames chosen while a jump runs: the jump still counts RNG advances
        // to its target, and the count restarts on frames only after it.
        begin
            integer long_target;
            long_target=decimal(counter.count)+5000;
            bridge_write(THOUSANDS,long_target/1000);bridge_write(UNITS,long_target%1000);
            expect_target(long_target/1000,long_target%1000,"before frames are chosen mid-jump");
            bridge_write(ACTION,1);
            while(!jumping)@(negedge cpu_clk);
            repeat(100)@(negedge cpu_clk);
            bridge_write(FRAME_COUNTER,1);
            while(jumping)begin
                if(!counter.mode)$fatal(1,"the count left RNG advances during a jump");
                @(negedge cpu_clk);
            end
            wait_answered();
            bus_idle(2);
            if(counter.mode || counter.count!==0 || iwram[VAR_A[14:2]]!==lcg_steps(base,long_target))
                $fatal(1,"frames chosen mid-jump: mode %0d, count %h, word %h",counter.mode,counter.count,iwram[VAR_A[14:2]]);
            choose(3);
            base=iwram[VAR_A[14:2]];
            expect_state(0,"RNG chosen again after the jump");
            checks=checks+1;
        end
        // The request and a change from RNG to Frames, or to Off, reaching
        // the execution clock in the same clock: the request is answered at
        // once with nothing changed, the change then restarts the count on
        // frames, and a jump works again once RNG is chosen. The two writes
        // land in consecutive bridge clocks; tries repeat until both arrive
        // in the same execution clock.
        for(integer choice=1;choice>=0;choice=choice-1)begin
            integer tries,stores_before;
            reg [31:0] word0,value0;
            tries=0;
            do begin
                choose(1);choose(3);  // the count restarts on RNG
                base=iwram[VAR_A[14:2]];
                plain_step();expect_state(1,"RNG chosen before the race");
                bridge_write(THOUSANDS,0);bridge_write(UNITS,50);expect_target(0,50,"race target");
                word0=iwram[VAR_A[14:2]];value0=detector.value;stores_before=stores;
                @(negedge cpu_clk);same_clock=0;claimed=0;
                bridge_write_pair(FRAME_COUNTER,choice,ACTION,1);
                wait_answered();
                while(jumping)@(negedge cpu_clk);
                bus_idle(4);
                tries=tries+1;
            end while(!same_clock && tries<60);
            if(!same_clock)$fatal(1,"the request and the change of choice %0d never met in one clock",choice);
            if(claimed || stores!==stores_before || detector.value!==value0 || iwram[VAR_A[14:2]]!==word0)
                $fatal(1,"choice %0d with the request: claimed %0d, %0d stores, value %h, word %h",
                    choice,claimed,stores-stores_before,detector.value,iwram[VAR_A[14:2]]);
            if(counter.mode || counter.count!==0)
                $fatal(1,"choice %0d with the request: mode %0d, count %h",choice,counter.mode,counter.count);
            guest_frame();guest_frame();
            if(counter.mode || counter.count!==2)$fatal(1,"choice %0d: %h frames counted, expected 2",choice,counter.count);
            choose(3);
            base=iwram[VAR_A[14:2]];
            expect_state(0,"RNG chosen after the race");
            plain_step();
            jump(30,1,"jump after the race");
            checks=checks+1;
        end
        // A thousands-only target and a units-only change.
        target=(decimal(counter.count)/1000+2)*1000;
        jump(target,1,"whole thousands");
        jump(target+999,1,"units 999");
        game_step("game step after units 999");
        jump(999999,1,"to 999999");
        jump(999999,0,"999999 again");
        game_step("game step to 1000000");
        jump(999999,0,"count past 999999");
        // The freeze lost in the claim clock (a step accepted in the same
        // clock as the claim): nothing changes. The game restarts first.
        enter_cartridge();
        for(integer n=0;n<16;n=n+1)cpu_write(32'h03005D60+4*n,0);
        base=0;plain_step();expect_state(1,"lock after a second entry");
        bridge_write(THOUSANDS,0);bridge_write(UNITS,900);
        bridge_write(ACTION,1);
        while(!jumping)@(negedge cpu_clk);
        frozen=0;           // the guest then runs its frame
        wait_answered();
        frozen=1;
        expect_state(1,"freeze lost in the claim clock");

        // ------------------------------------------------ cut short
        // A guest reset mid-jump: unlocked, count zero, the word untouched.
        begin
            reg [31:0] word;
            integer stores_before;
            word=iwram[VAR_A[14:2]];stores_before=stores;
            bridge_write(THOUSANDS,50);bridge_write(UNITS,0);bridge_write(ACTION,1);
            while(!jumping)@(negedge cpu_clk);
            repeat(2000)@(negedge cpu_clk);
            counter_reset=1;repeat(3)@(negedge cpu_clk);
            if(jumping || counter.jump_write)$fatal(1,"reset left the jump running");
            counter_reset=0;
            wait_answered();
            bus_idle(4);
            if(detector.locked || counter.count!==0 || iwram[VAR_A[14:2]]!==word || stores!==stores_before)
                $fatal(1,"reset mid-jump: lock %0d, count %h, word %h",detector.locked,counter.count,iwram[VAR_A[14:2]]);
        end
        // The entry point mid-jump (the game frozen at the entry point).
        enter_cartridge();
        for(integer n=0;n<16;n=n+1)cpu_write(32'h03005D60+4*n,0);
        base=0;plain_step();expect_state(1,"lock after the reset");
        begin
            reg [31:0] word;
            integer stores_before;
            word=iwram[VAR_A[14:2]];stores_before=stores;
            bridge_write(THOUSANDS,50);bridge_write(UNITS,0);bridge_write(ACTION,1);
            while(!jumping)@(negedge cpu_clk);
            repeat(1500)@(negedge cpu_clk);
            pc=32'h08000000;repeat(3)@(negedge cpu_clk);
            if(jumping || counter.jump_write)$fatal(1,"the entry point left the jump running");
            wait_answered();pc=32'h080000c0;
            bus_idle(4);
            if(detector.locked || counter.count!==0 || iwram[VAR_A[14:2]]!==word || stores!==stores_before)
                $fatal(1,"entry mid-jump: lock %0d, count %h, word %h",detector.locked,counter.count,iwram[VAR_A[14:2]]);
        end
        // A Memory load mid-jump (the state machine cannot take the guest
        // then; this is the counter's own guard): the count restarts and the
        // loaded word is the generator, as after any load.
        base=0;
        for(integer n=0;n<16;n=n+1)cpu_write(32'h03005D60+4*n,0);
        plain_step();expect_state(1,"lock after the entry point");
        begin
            integer stores_before;
            stores_before=stores;
            bridge_write(THOUSANDS,50);bridge_write(UNITS,0);bridge_write(ACTION,1);
            while(!jumping)@(negedge cpu_clk);
            repeat(1500)@(negedge cpu_clk);
            hold=1;state_restore=1;@(negedge cpu_clk);state_restore=0;@(negedge cpu_clk);
            if(jumping || counter.jump_write)$fatal(1,"a Memory load left the jump running");
            base=32'h5EED0001;cpu_write(VAR_A,base);hold=0;
            wait_answered();
            if(stores!==stores_before)$fatal(1,"a load mid-jump still stored");
            expect_state(0,"Memory load mid-jump");
            game_step("game step after the load");
        end
        $display("PASS: RNG jump: every slider value and the clamp, writes ignored mid-jump and the action; %0d checks of jumps against the generator model, ignored jumps, the game's advance in the claim clock, a count choice changed in the claim clock, claim, reset, entry point and Memory load mid-jump, the store waiting for a busy map and a CPU request",checks);
        $finish;
    end
    initial begin #200000000;$fatal(1,"RNG jump timeout");end
endmodule
