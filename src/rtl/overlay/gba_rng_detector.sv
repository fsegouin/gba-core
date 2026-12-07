// Pseudo-random number generator advances, for the frame counter's RNG mode.
//
// Several games step one 32-bit linear congruential generator held in a
// single IWRAM word: state = state * 0x41C64E6D + 0x6073 (mod 2^32). Each step
// is a 32-bit load of the word, the multiply and add in registers, and a
// 32-bit store of the result back to the same word. The word's address
// differs between games, languages and revisions, so the generator is found
// by that arithmetic, not from an address table.
//
// Unlocked: the most recent 32-bit CPU data read from IWRAM is remembered
// (instruction fetches and byte or halfword reads are not data for this). A
// 32-bit store to that word of exactly the next generator value locks onto
// the word and is the first advance. Any other access is ignored, so the RAM
// clear after the entry point and a seed stored before the first step leave
// it unlocked, and the first step after them is advance 1. This first step
// is the only one that depends on reads: an interrupt whose handler reads
// IWRAM between its load and its store hides it, and counting starts one
// step late (unless the handler steps the generator itself, which locks).
//
// Locked on word A, only stores to A matter and reads are no longer used, so
// an interrupt landing between a step's load and its store cannot hide it:
//   - a 32-bit store of the next generator value is one advance;
//   - a store that leaves A as it was is nothing: a store repeated while the
//     bus waits, or the late store of a step during which an interrupt
//     stepped the generator once itself (it writes the value already there:
//     the generator moved one step, not two);
//   - a store of the value A held before its last advance is one step back:
//     the late store of a step during which an interrupt stepped the
//     generator twice puts the generator back one step;
//   - any other change is a new seed: the count restarts at 0. That includes
//     full-word DMA writes into A (the write port carries them too), so the
//     next step counts from the value stored. A late store after three or
//     more interrupt steps is such a change;
//   - a byte or halfword store into A (or a halfword DMA) is a new seed too,
//     and releases the lock: the generator is found again from its next
//     step, as after the game starts. The games this is for never do it.
// Stores to other words, such as a second generator, are ignored.
//
// unlock (guest reset or the entry point) releases the lock. A Memory load
// keeps it: the frame counter zeroes the count, and the state machine, which
// copies RAM through the same port while the guest is held, rewrites A with
// the loaded value (whole words), which these held writes set without
// counting. So the
// first step after a load is found from its store alone. Held reads (a
// Memories save) are ignored, so a save between a step's load and its store
// does not hide the step. Like the frame counter, the detector sees only
// guest bus activity, so it stands still whenever the guest is paused.
//
// RNG jump (GBK_RNG_JUMP): while frame control holds the guest, each
// jump_step moves the locked generator one step exactly as a stored step
// would (value, previous and one advance), from the multiplier's registered
// products, which the frame counter's pacing leaves a clock to follow value.
// The state port then stores value into the word: a store that leaves the
// word as it is, which is nothing here. So after a jump the detector is in
// the state the game itself would have left at that advance. A jump needs a
// lock and no load of the word waiting for its store: a step frozen between
// its load and its store would store the step of the old value afterwards
// and undo the jump.
module gba_rng_detector(
    input wire clk,                // guest execution clock
    input wire unlock,             // guest reset or entry point: release the lock
    input wire [6:0] read_tap,     // gba_memory_map rng_read_tap
    input wire [50:0] write_tap,   // gba_memory_map rng_write_tap
    input wire [31:0] ram_rdata,   // gba_memory_map rng_ram_rdata
`ifdef GBK_RNG_JUMP
    input wire jump_step,          // take one generator step (only while locked)
    output wire jump_ready,        // locked, and no load of the word awaits its store
    output wire [12:0] jump_index, // the generator's word
    output wire [31:0] jump_value, // and its value
`endif
    output reg advance=0,          // one generator step (the first one also locks)
    output reg back=0,             // the generator went back one step
    output reg seed=0              // the locked word took any other new value
);
    localparam [31:0] MULTIPLIER=32'h41C64E6D,INCREMENT=32'h00006073;
    // Tap layout, as registered by gba_memory_map.
    wire read_req=read_tap[6],read_write=read_tap[5],read_ready=read_tap[4],read_fetch=read_tap[3];
    wire [1:0] read_size=read_tap[2:1];
    wire read_iwram=read_tap[0];
    wire held=write_tap[50],write_strobe=write_tap[49];
    wire [12:0] port_index=write_tap[48:36]; // a store's word, or a CPU read's
    wire [3:0] write_lanes=write_tap[35:32];
    wire [31:0] write_data=write_tap[31:0];
    // A 32-bit CPU data read from IWRAM completed; its word leaves the RAM's
    // output register one clock after this tap.
    wire word_read=read_req && !read_write && read_ready && read_iwram && !read_fetch && read_size==2'd2 && !held;

    // Locked: the generator word, its value and the value before its last
    // advance. Unlocked: the last word read and its contents.
    reg locked=0,primed=0,reading=0;
    reg [12:0] index=0;
    reg [31:0] value=0,previous=0;

    // Next generator value of `value`. With 16-bit halves,
    // x*M mod 2^32 = xl*Ml + ((xh*Ml + xl*Mh) mod 2^16)*2^16: three 16x16
    // products in hard multipliers, registered at their outputs (the
    // high-by-high term only reaches bit 32 and above), then one addition.
    (* multstyle="dsp" *) reg [31:0] product_low=0;
    (* multstyle="dsp" *) reg [15:0] product_cross=0;
    always @(posedge clk)begin
        product_low<=value[15:0]*MULTIPLIER[15:0];
        product_cross<=value[31:16]*MULTIPLIER[15:0]+value[15:0]*MULTIPLIER[31:16];
    end
    wire [31:0] expected=product_low+{product_cross,16'd0}+INCREMENT;
    // The products follow `value` one clock after it changes. Steps are much
    // further apart than that, so a store to A in the clock right after a
    // change cannot be a step and is a new seed.
    reg settling=0;

    wire to_word=write_strobe && port_index==index;
    wire whole=write_lanes==4'b1111;
    wire steps=whole && !settling && write_data==expected;
    always @(posedge clk)begin
        advance<=0;back<=0;seed<=0;settling<=0;reading<=0;
        if(unlock)begin locked<=0;primed<=0;end
        else if(to_word && held)begin
            // A Memory load rewriting the word sets its value, neither a step
            // nor a seed. `previous` keeps its old value: the load has zeroed
            // the count first, so a step back to it would change nothing.
            value<=write_data;settling<=1;
        end else if(locked)begin
`ifdef GBK_RNG_JUMP
            if(jump_step)begin
                value<=expected;previous<=value;settling<=1;advance<=1;
            end else
`endif
            if(to_word && !whole)begin locked<=0;primed<=0;seed<=1;end
            else if(to_word && write_data!=value)begin
                value<=write_data;settling<=1;
                if(steps)begin advance<=1;previous<=value;end
                else if(write_data==previous)back<=1;
                else seed<=1;
            end
        end else if(to_word && primed && steps)begin
            locked<=1;value<=write_data;previous<=value;settling<=1;advance<=1;
        end else begin
            if(reading)begin value<=ram_rdata;settling<=1;end
            if(word_read)begin index<=port_index;reading<=1;primed<=0;end
            else if(reading)primed<=1;
        end
    end
`ifdef GBK_RNG_JUMP
    // A CPU load of the word since its last store (or rewrite). It ends at
    // the next store to the word, so a load that is never followed by one
    // refuses jumps only until the game's next step.
    reg loaded=0;
    always @(posedge clk)
        if(unlock || to_word)loaded<=0;
        else if(word_read && port_index==index)loaded<=1;
    assign jump_ready=locked && !loaded;
    assign jump_index=index;
    assign jump_value=value;
`endif
endmodule
