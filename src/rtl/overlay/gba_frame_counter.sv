// Emulated frames since the game last started, as eight BCD digits for the
// overlay. All counting is in the guest execution clock, so fast-forward
// advances it with the guest, and anything that pauses the guest (STOP, a
// save-state freeze, a frame-control pause) holds it, because the tick is the
// guest's own display line counter.
//
// Start: the CPU at the cartridge entry point 0x08000000. The BIOS boot path
// jumps there for ROM files and Play Cartridge alike, and so does the BIOS
// SoftReset that games call for Start+Select+A+B. PC is the address of the
// instruction being fetched or executed, never a data access, so a game
// reading its own header does not restart the count. A save-state restore
// (any guest register write from the state machine) also restarts it: the
// state image has no spare field to carry the count. Until either happens
// after a guest reset (the BIOS logo) the count holds at zero.
//
// Tick: guest VCOUNT stepping from 159 to 160, the start of VBlank. The count
// saturates at 99999999 (about 465 hours at 59.73 frames per second).
//
// One counter serves two counts. With show_rng it counts random number
// generator advances (gba_rng_detector) instead of frames, with the same
// start, hold and saturation rules; a generator seed also restarts it, and a
// step back takes one off (never below 0, and not once saturated). Changing
// show_rng restarts it at 0, so after a change mid-game it counts from the
// change. The detector follows the generator either way, so its lock is
// kept. The mode travels with the digits, so the prefix letter and the
// number on screen always belong together.
//
// With GBK_RNG_JUMP the RNG count also drives the RNG jump: the detector
// steps the generator itself, one step at a time, each counted here like the
// game's own, until the count reaches the target, and the state port then
// writes the result into the generator's word (see the jump below).
module gba_frame_counter(
    input wire cpu_clk,
    input wire reset,       // cpu_clk: guest reset, already synchronized
    input wire [31:0] pc,   // cpu_clk: address of the current instruction
    input wire [7:0] guest_line, // cpu_clk: guest VCOUNT
    input wire state_restore, // cpu_clk: save-state register write strobe
    input wire show_rng,    // cpu_clk, synchronized: count RNG advances, not frames
    input wire rng_advance,rng_back,rng_seed, // cpu_clk: gba_rng_detector events
    output wire unlock,     // cpu_clk: the game (re)starts; releases the detector
`ifdef GBK_RNG_JUMP
    // RNG jump, all cpu_clk. gba_rng_jump_setting holds a request and its
    // target until jump_done; the rest come from frame control, the
    // detector and the memory map's state port.
    input wire jump_request,      // "Jump to RNG target" waits for jump_done
    input wire [23:0] jump_target,// six BCD digits, stable while jump_request
    output wire jump_done,        // the request is carried out or ignored
    input wire frozen,            // frame control holds the guest at its freeze point
    input wire state_request,     // a Memories or sleep drain is asked for (unmasked)
    input wire jump_ready,        // detector locked, no load of its word awaits a store
    input wire jump_idle,         // the memory map would write the store at once
    output wire jump_step,        // the detector takes one generator step
    output reg jump_write=0,      // write the detector's value into its word
    input wire jump_written,      // that write has reached IWRAM
    output reg jumping=0,         // a jump owns the frozen guest
`endif
    input wire video_clk,
    output reg [31:0] video_bcd=0,
    output reg video_rng=0  // video_bcd is the RNG advance count
);
    // One register stage on every tap keeps the wide PC compare and the line
    // decode off the CPU and bus paths.
    reg entry=0,restored=0,line_159=0,was_159=0,line_160=0;
    always @(posedge cpu_clk)begin
        entry<=pc==32'h08000000;
        restored<=state_restore;
        line_159<=guest_line==8'd159;
        was_159<=line_159;
        line_160<=guest_line==8'd160;
    end
    wire vblank_start=line_160 && was_159;
    function automatic [31:0] bcd_increment(input [31:0] value);
        reg carry;
        begin
            carry=1;
            for(integer digit=0;digit<8;digit=digit+1)begin
                bcd_increment[digit*4+:4]=!carry ? value[digit*4+:4] :
                    value[digit*4+:4]==4'd9 ? 4'd0 : value[digit*4+:4]+4'd1;
                carry=carry && value[digit*4+:4]==4'd9;
            end
        end
    endfunction
    function automatic [31:0] bcd_decrement(input [31:0] value);
        reg borrow;
        begin
            borrow=1;
            for(integer digit=0;digit<8;digit=digit+1)begin
                bcd_decrement[digit*4+:4]=!borrow ? value[digit*4+:4] :
                    value[digit*4+:4]==4'd0 ? 4'd9 : value[digit*4+:4]-4'd1;
                borrow=borrow && value[digit*4+:4]==4'd0;
            end
        end
    endfunction
    // mode: the count is of RNG advances. It follows show_rng, except while a
    // jump runs: the jump needs the RNG count until it ends.
    reg armed=0,mode=0;
    reg [31:0] count=0;
    wire mode_change=mode!=show_rng
`ifdef GBK_RNG_JUMP
        && !jumping
`endif
        ;
    wire up=mode ? rng_advance : vblank_start;
    always @(posedge cpu_clk)begin
        if(mode_change)mode<=show_rng;
        if(reset)begin count<=0;armed<=0;end
        else if(entry || restored || mode_change)begin count<=0;armed<=armed || entry || restored;end
        else if(mode && rng_seed)count<=0;
        else if(armed && up && count!=32'h99999999)count<=bcd_increment(count);
        else if(armed && mode && rng_back && count!=0 && count!=32'h99999999)count<=bcd_decrement(count);
    end
    // A Memory load zeroes the count but keeps the detector's generator: the
    // load rewrites its word, which the detector takes as the new value.
    assign unlock=reset || entry;

`ifdef GBK_RNG_JUMP
    // RNG jump. It starts only in RNG mode, while frame control holds the
    // guest at its freeze point with no Memories or sleep drain asked for,
    // the detector locked with no load of its word waiting for the store, the
    // IWRAM port free (no DMA or guest read in flight; none can start while
    // the guest is frozen, so the store is written at once and nothing else
    // moves the generator meanwhile), and the count started, at most 999999
    // and below the target (forward only).
    // BCD digits order like binary ones, so the count and the target compare
    // as they are. A request that finds any of this false is answered at once.
    //
    // The first clock claims the guest: jumping holds frame control and masks
    // the drain request from the next clock on, so that clock checks again
    // that the guest is still frozen and the detector ready, and gives up
    // having changed nothing if a step or a drain was accepted meanwhile.
    // From then the guest cannot run, and no Memories copy can take it, until
    // the jump ends; the clock before each later step checks the same, which
    // then stays true.
    //
    // Then, every other clock, one comparison decides: below the target, the
    // detector takes one step, which it reports as an advance in the next
    // clock and this count follows at the end of that clock; at the target,
    // the detector's value is written into its word, and the jump ends once
    // that write has reached IWRAM. The comparison always sees the count with
    // every advance so far, the game's own included (one stored just before
    // the claim is counted in the claim's clock), so the count stops exactly
    // at the target. The generator's next value is ready one clock after each
    // step, which this pacing leaves; 999999 steps take 50 ms, inside the
    // Memories drain timeout. A guest reset, the entry point or a Memory load
    // ends the jump at once and answers its request: they unlock the detector
    // or rewrite its word themselves.
    wire below=count[31:24]==0 && count[23:0]<jump_target;
    wire jump_start=jump_request && mode && !mode_change && frozen && !state_request && jump_ready && jump_idle && armed && below;
    wire jump_cut=reset || entry || restored;
    assign jump_done=jump_request && (jumping ? jump_cut : !jump_start);
    reg step=0;
    assign jump_step=step && below && !jump_cut;
    always @(posedge cpu_clk)begin
        step<=0;
        if(jump_cut)begin jumping<=0;jump_write<=0;end
        else if(!jumping)jumping<=jump_start;
        else if(jump_write)begin
            if(jump_written)begin jump_write<=0;jumping<=0;end
        end else if(step)begin
            if(!below)jump_write<=1;
        end else if(frozen && jump_ready)step<=1;
        else jumping<=0;
    end
`endif

    // Toggle handshake into the video clock: the held copy stays still from
    // its publish until the video side has taken it and acknowledged. The
    // handshake is never reset, so the two sides cannot lose step.
    reg [31:0] held=0;
    reg held_rng=0,publish=0,video_ack=0;
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] ack_sync=0;
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] event_sync=0;
    always @(posedge cpu_clk)begin
        ack_sync<={ack_sync[1:0],video_ack};
        if(ack_sync[2]==publish)begin
            held<=count;held_rng<=mode;publish<=~publish;
        end
    end
    always @(posedge video_clk)begin
        event_sync<={event_sync[1:0],publish};
        if(event_sync[2]!=video_ack)begin video_bcd<=held;video_rng<=held_rng;video_ack<=event_sync[2];end
    end
endmodule

// "Frame counter" (0x10000034), one list setting for the corner and the
// count: 0 off, 1 frames bottom left, 2 frames bottom right, 3 RNG advances
// bottom left, 4 RNG advances bottom right. Values 1 and 2 keep the meaning
// they had before the RNG choices joined the list, so a stored setting stays
// valid; values above 4 are stored as 0. The corner goes to the overlay in
// the video clock, the choice of count to gba_frame_counter in the execution
// clock: RNG advances for 3 and 4, frames otherwise (Off counts frames
// unseen, so turning a Frames choice off and on again keeps its count). Like
// the other Interact settings it survives guest reset.
module gba_frame_counter_setting #(
    parameter [31:0] ADDRESS=32'h10000034
)(
    input wire host_clk,
    input wire bridge_wr,bridge_endian_little,
    input wire [31:0] bridge_addr,bridge_wr_data,
    output wire [31:0] bridge_rdata,
    input wire video_clk,video_reset,
    output reg [1:0] corner=0, // video_clk: 0 off, 1 bottom left, 2 bottom right
    input wire cpu_clk,
    output wire show_rng       // cpu_clk: count RNG advances instead of frames
);
    // Interact scalars use network word order, unlike little-endian file data.
    wire [31:0] setting_data=bridge_endian_little ?
        {bridge_wr_data[7:0],bridge_wr_data[15:8],bridge_wr_data[23:16],bridge_wr_data[31:24]} : bridge_wr_data;
    // Stored decoded, so each receiving clock gets a register of its own
    // field. Odd values are the left corner, even ones the right.
    reg [1:0] corner_host=0;
    reg rng_host=0;
    always @(posedge host_clk)
        if(bridge_wr && bridge_addr==ADDRESS)begin
            corner_host<=setting_data==0 || setting_data>4 ? 2'd0 : setting_data[0] ? 2'd1 : 2'd2;
            rng_host<=setting_data==3 || setting_data==4;
        end
    // Read back from the stored registers, which only a write changes.
    wire [2:0] value_host={1'b0,rng_host,1'b0}+{1'b0,corner_host};
    assign bridge_rdata=bridge_endian_little ? {5'd0,value_host,24'd0} : {29'd0,value_host};

    // Multi-bit corner: accept it only when two synchronized samples agree.
    // The overlay latches it at its frame boundary.
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] corner_sync0=0,corner_sync1=0;
    reg [1:0] corner_sync2=0;
    always @(posedge video_clk)begin
        if(video_reset)begin
            corner_sync0<=0;corner_sync1<=0;corner_sync2<=0;corner<=0;
        end else begin
            corner_sync0<=corner_host;corner_sync1<=corner_sync0;corner_sync2<=corner_sync1;
            if(corner_sync2==corner_sync1)corner<=corner_sync2;
        end
    end
    // One bit: three stages. The counter latches it with the digits it
    // publishes.
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] rng_sync=0;
    always @(posedge cpu_clk)rng_sync<={rng_sync[1:0],rng_host};
    assign show_rng=rng_sync[2];
endmodule

`ifdef GBK_RNG_JUMP
// RNG jump settings. Two write-only sliders, "RNG target x1000" (0x1000003C)
// and "RNG target +" (0x10000040), each 0 to 999 (values above 999 count as
// 999), give the target thousands * 1000 + units; the action "Jump to RNG
// target" writes 1 to 0x10000044. Nothing is read back: the Pocket keeps the
// sliders' values itself and writes them again when the core starts. Like the
// other Interact settings the sliders survive guest reset.
//
// Each slider is stored as written, saturated to 1023, and a block RAM table
// turns it into three BCD digits, min(n, 999), one clock later. An action
// write that finds no jump outstanding toggles a request into the execution
// clock, where gba_frame_counter carries it out or ignores it and answers
// with done, which toggles back. While a request is outstanding the sliders
// ignore writes, so the digits, which the execution clock reads raw only
// between the request's arrival and its answer, stand still all that time;
// the request takes three of its clocks to arrive, long after the digits of
// a slider written just before the action. The handshake is never reset, so
// the two sides cannot lose step.
module gba_rng_jump_setting #(
    parameter [31:0] THOUSANDS_ADDRESS=32'h1000003C,UNITS_ADDRESS=32'h10000040,ACTION_ADDRESS=32'h10000044
)(
    input wire host_clk,
    input wire bridge_wr,bridge_endian_little,
    input wire [31:0] bridge_addr,bridge_wr_data,
    input wire cpu_clk,
    output wire request,       // cpu_clk: a jump waits for done
    output wire [23:0] target, // the target as six BCD digits, stable while request
    input wire done            // cpu_clk: the request is carried out or ignored
);
    wire [31:0] setting_data=bridge_endian_little ?
        {bridge_wr_data[7:0],bridge_wr_data[15:8],bridge_wr_data[23:16],bridge_wr_data[31:24]} : bridge_wr_data;
    wire [9:0] slider=setting_data[31:10]!=0 ? 10'd1023 : setting_data[9:0];
    reg [9:0] thousands=0,units=0;
    reg request_toggle=0,done_toggle=0;
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] done_sync=0;
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] request_sync=0;
    wire outstanding=request_toggle!=done_sync[2];
    always @(posedge host_clk)begin
        done_sync<={done_sync[1:0],done_toggle};
        if(bridge_wr && !outstanding)begin
            if(bridge_addr==THOUSANDS_ADDRESS)thousands<=slider;
            if(bridge_addr==UNITS_ADDRESS)units<=slider;
            if(bridge_addr==ACTION_ADDRESS && setting_data==32'd1)request_toggle<=~request_toggle;
        end
    end
    // min(n, 999) as three BCD digits, one table read by both sliders.
    function automatic [11:0] three_digits(input integer value);
        three_digits={4'(value/100),4'((value/10)%10),4'(value%10)};
    endfunction
    (* romstyle="M10K" *) reg [11:0] digits[0:1023];
    initial for(integer n=0;n<1024;n=n+1)digits[n]=three_digits(n>999 ? 999 : n);
    reg [11:0] thousands_digits=0,units_digits=0;
    always @(posedge host_clk)begin
        thousands_digits<=digits[thousands];
        units_digits<=digits[units];
    end
    assign target={thousands_digits,units_digits};

    always @(posedge cpu_clk)begin
        request_sync<={request_sync[1:0],request_toggle};
        if(done)done_toggle<=request_sync[2];
    end
    assign request=request_sync[2]!=done_toggle;
endmodule
`endif
