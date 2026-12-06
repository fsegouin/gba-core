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
// A second count, of random number generator advances (gba_rng_detector),
// runs beside it with the same start, hold and saturation rules; a generator
// seed also restarts it, and a step back takes one off (never below 0, and
// not once saturated). Both always run, and show_rng only chooses which one
// is sent to the overlay, so changing the setting mid-game shows a correct
// number at once. The choice travels with the digits, so the prefix letter
// and the number on screen always belong together.
module gba_frame_counter(
    input wire cpu_clk,
    input wire reset,       // cpu_clk: guest reset, already synchronized
    input wire [31:0] pc,   // cpu_clk: address of the current instruction
    input wire [7:0] guest_line, // cpu_clk: guest VCOUNT
    input wire state_restore, // cpu_clk: save-state register write strobe
    input wire show_rng,    // cpu_clk, synchronized: send the RNG advance count
    input wire rng_advance,rng_back,rng_seed, // cpu_clk: gba_rng_detector events
    output wire unlock,     // cpu_clk: the game (re)starts; releases the detector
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
    reg armed=0;
    reg [31:0] count=0,advances=0;
    always @(posedge cpu_clk)begin
        if(reset)begin count<=0;advances<=0;armed<=0;end
        else if(entry || restored)begin count<=0;advances<=0;armed<=1;end
        else begin
            if(armed && vblank_start && count!=32'h99999999)count<=bcd_increment(count);
            if(rng_seed)advances<=0;
            else if(armed && rng_advance && advances!=32'h99999999)advances<=bcd_increment(advances);
            else if(armed && rng_back && advances!=0 && advances!=32'h99999999)advances<=bcd_decrement(advances);
        end
    end
    // A Memory load zeroes the counts but keeps the detector's generator: the
    // load rewrites its word, which the detector takes as the new value.
    assign unlock=reset || entry;

    // Toggle handshake into the video clock: the held copy stays still from
    // its publish until the video side has taken it and acknowledged. The
    // handshake is never reset, so the two sides cannot lose step.
    reg [31:0] held=0;
    reg held_rng=0,publish=0,video_ack=0;
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] ack_sync=0;
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] event_sync=0;
    always @(posedge cpu_clk)begin
        ack_sync<={ack_sync[1:0],video_ack};
        if(ack_sync[2]==publish)begin
            held<=show_rng ? advances : count;held_rng<=show_rng;publish<=~publish;
        end
    end
    always @(posedge video_clk)begin
        event_sync<={event_sync[1:0],publish};
        if(event_sync[2]!=video_ack)begin video_bcd<=held;video_rng<=held_rng;video_ack<=event_sync[2];end
    end
endmodule

// One frame counter list setting, synchronized into the clock that uses it:
// "Frame counter" (0x10000034: 0 off, 1 bottom left, 2 bottom right) for the
// overlay in the video clock, and "Counter shows" (0x1000003C: 0 frames,
// 1 RNG advances) for gba_frame_counter in the execution clock. Values above
// LAST are stored as 0. Like the other Interact settings they survive guest
// reset.
module gba_frame_counter_setting #(
    parameter [31:0] ADDRESS=32'h10000034,
    parameter [1:0] LAST=2'd2
)(
    input wire host_clk,out_clk,out_reset,
    input wire bridge_wr,bridge_rd,bridge_endian_little,
    input wire [31:0] bridge_addr,bridge_wr_data,
    output wire [31:0] bridge_rdata,
    output reg [1:0] value=0 // out_clk
);
    // Interact scalars use network word order, unlike little-endian file data.
    wire [31:0] setting_data=bridge_endian_little ?
        {bridge_wr_data[7:0],bridge_wr_data[15:8],bridge_wr_data[23:16],bridge_wr_data[31:24]} : bridge_wr_data;
    reg [1:0] value_host=0,readback=0;
    always @(posedge host_clk)begin
        if(bridge_wr && bridge_addr==ADDRESS)
            value_host<=setting_data<={30'd0,LAST} ? setting_data[1:0] : 2'd0;
        if(bridge_rd && bridge_addr==ADDRESS)readback<=value_host;
    end
    assign bridge_rdata=bridge_endian_little ? {6'd0,readback,24'd0} : {30'd0,readback};

    // Multi-bit value: accept it only when two synchronized samples agree.
    // The overlay latches the position at its frame boundary; the counter
    // latches the choice with the digits it publishes.
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] value_sync0=0,value_sync1=0;
    reg [1:0] value_sync2=0;
    always @(posedge out_clk)begin
        if(out_reset)begin
            value_sync0<=0;value_sync1<=0;value_sync2<=0;value<=0;
        end else begin
            value_sync0<=value_host;value_sync1<=value_sync0;value_sync2<=value_sync1;
            if(value_sync2==value_sync1)value<=value_sync2;
        end
    end
endmodule
