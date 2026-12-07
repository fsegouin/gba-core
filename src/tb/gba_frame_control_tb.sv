`timescale 1ns/1ps
// Frame control against a model guest raster and free-running host scanout
// at the real clock ratios (execution clock = 3.25 x video clock, GBA cycles
// at 2048/4875 of the execution clock, one scanout dot per four GBA cycles).
// The guest raster only moves while the frame pause is low, as the memory map
// does. Covers freeze, single steps, long holds, menu presses, run on Y, key
// collection and stability, disable, reset and a Memories save/load. Presses
// collected while frozen play for the next frame whether X or Y leaves it.
// With GBK_RNG_JUMP: while an RNG jump runs, a step, a run and the setting
// turned off all wait for it, then take effect; guest_frozen is the freeze.
// Run: verilator --binary --timing -Wno-fatal +define+GBK_FRAME_CONTROL
//      --top-module gba_frame_control_tb src/tb/gba_frame_control_tb.sv
//      src/rtl/top/gba_frame_control.sv src/rtl/top/gba_stop_resync.sv
//      src/rtl/top/gba_reset_sync.sv (RNG jump: add +define+GBK_RNG_JUMP)
module gba_frame_control_tb;
    localparam integer FRAME_TICKS=280896,LINE_TICKS=1232;
    localparam integer FRAME_CLOCKS=FRAME_TICKS*4875/2048+1;   // execution clocks
    localparam real FRAME_NS=280896.0*4875.0/2048.0*4.0;     // one frame of sim time
    reg host_clk=0,cpu_clk=0,video_clk=0,reset=1;
    always #1.075 host_clk=~host_clk;   // 74.4 MHz, asynchronous
    always #2 cpu_clk=~cpu_clk;          // execution clock
    always #6.5 video_clk=~video_clk;    // 3.25 execution clocks

    reg in_menu=0,step_button=0,run_button=0;
    reg [9:0] pressed=0;                 // test-side: high when pressed
    reg bridge_wr=0,bridge_rd=0;
    reg [31:0] bridge_addr=0,bridge_wdata=0;
    wire [31:0] bridge_rdata;
    wire enabled;
    reg state_request=0,state_hold=0;
    wire [9:0] guest_keys;
    wire pause;
`ifdef GBK_RNG_JUMP
    reg jumping=0;
    wire guest_frozen;
    // Frozen for `frames` with a jump running: nothing may move.
    task automatic expect_held(input real frames,input string where);
        reg [16:0] position;
        begin
            position=guest_position;
            wait_frames(frames);
            if(!(pause && dut.hold && guest_frozen) || guest_position!==position)
                fail({where,": the freeze did not wait for the jump"});
        end
    endtask
`endif

    // Guest raster: GBA cycles from the scheduler ratio, frozen by the pause
    // or a parked Memories copy, as the memory map's display counter is.
    reg [12:0] tick_phase=0;
    wire tick=tick_phase>=13'd4875-13'd2048;
    reg [10:0] dot=0;
    reg [7:0] line=0;
    integer ticks=0,vblank_starts=0;
    reg load_jump=0;
    always @(posedge cpu_clk) begin
        tick_phase<=tick ? tick_phase-(13'd4875-13'd2048) : tick_phase+13'd2048;
        if(reset) begin dot<=0;line<=0;end
        else if(load_jump) begin dot<=11'd100;line<=8'd50;end
        else if(tick && !pause && !state_hold) begin
            ticks<=ticks+1;
            if(dot==LINE_TICKS-1) begin
                dot<=0;line<=line==227 ? 8'd0 : line+1'b1;
                if(line==159) vblank_starts<=vblank_starts+1;
            end else dot<=dot+1'b1;
        end
    end
    wire [16:0] guest_position={line,dot[10:2]};
    // Host scanout: 128/375 of a dot per video clock, never paused.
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
    wire [16:0] host_position={host_line,host_dot};

    gba_frame_control dut(.host_clk,.cpu_clk,.video_clk,.reset,.in_menu,.step_button,.run_button,
        .keys_in(~pressed),.bridge_wr,.bridge_rd,.endian_little(1'b1),.bridge_addr,.bridge_wdata,
        .bridge_rdata,.enabled,.state_request,.state_hold,.guest_position,.host_position,
`ifdef GBK_RNG_JUMP
        .jumping,.guest_frozen,
`endif
        .guest_keys,.pause);

    integer errors=0;
    task automatic fail(input string what);
        begin $display("FAIL at %0t: %s",$time,what);errors=errors+1;end
    endtask

    // While paused the guest must never see its keys change; a paused span is
    // the only time the raster is still, so this also checks the pause.
    reg pause_previous=0;
    reg [9:0] keys_previous=10'h3ff;
    reg [16:0] position_previous=0;
    integer frozen_key_changes=0,frozen_moves=0,misaligned_resumes=0,resumes=0;
    always @(posedge cpu_clk) begin
        pause_previous<=pause;keys_previous<=guest_keys;position_previous<=guest_position;
        if(pause && pause_previous) begin
            if(guest_keys!==keys_previous) frozen_key_changes=frozen_key_changes+1;
            if(guest_position!==position_previous) frozen_moves=frozen_moves+1;
        end
        // Resume where scanout is: host and guest within one dot.
        if(pause_previous && !pause && !state_hold && !reset) begin
            resumes=resumes+1;
            if(host_position!==guest_position && host_position!==guest_position+17'd1 &&
               !(host_dot==0 && guest_position[8:0]==307)) begin
                misaligned_resumes=misaligned_resumes+1;
                $display("resume misaligned: host %0d/%0d guest %0d/%0d",host_line,host_dot,line,dot[10:2]);
            end
        end
    end

    task automatic host_write(input [31:0] addr,input [31:0] value);
        begin
            @(negedge host_clk);bridge_addr=addr;
            bridge_wdata={value[7:0],value[15:8],value[23:16],value[31:24]};bridge_wr=1;
            @(negedge host_clk);bridge_wr=0;
        end
    endtask
    task automatic host_read(input [31:0] addr,output [31:0] value);
        begin
            @(negedge host_clk);bridge_addr=addr;bridge_rd=1;
            @(negedge host_clk);bridge_rd=0;
            value={bridge_rdata[7:0],bridge_rdata[15:8],bridge_rdata[23:16],bridge_rdata[31:24]};
        end
    endtask
    task automatic wait_frames(input real n);
        begin #(n*FRAME_NS);end
    endtask
    // Wait for the guest to freeze, then check it sits at the freeze point.
    task automatic expect_frozen(input string where);
        integer waited;
        begin
            waited=0;
            while(!(pause && dut.hold) && waited<3*FRAME_CLOCKS) begin @(posedge cpu_clk);waited=waited+1;end
            repeat(20) @(posedge cpu_clk);
            if(!(pause && dut.hold)) fail({where,": did not freeze"});
            else if(line!=159 || dot>1) begin
                $display("frozen at line %0d dot %0d",line,dot);
                fail({where,": froze away from the start of line 159"});
            end
        end
    endtask
    task automatic tap_step(input real frames);
        begin step_button=1;#(frames*FRAME_NS);step_button=0;end
    endtask
    // One step: counts the GBA cycles run until the guest is frozen again.
    // Exact unless the guest was moved off the freeze point by a Memories copy.
    task automatic step_frame(input real hold_frames,input string where,input bit exact=1);
        integer start_ticks,start_vblanks;
        begin
            start_ticks=ticks;start_vblanks=vblank_starts;
            fork tap_step(hold_frames); join_none
            wait(!pause);
            expect_frozen(where);
            wait(!step_button);
            if((exact && ticks-start_ticks<FRAME_TICKS-1) || ticks-start_ticks>FRAME_TICKS+1) begin
                $display("%s: ran %0d GBA cycles",where,ticks-start_ticks);
                fail({where,": a step is not one frame"});
            end
            if(vblank_starts-start_vblanks!=1) fail({where,": a step must cross one VBlank start"});
            $display("%0t %s: stepped %0d GBA cycles",$time,where,ticks-start_ticks);
        end
    endtask

    // During a stepped frame the guest keys must stay at the step's value.
    reg [9:0] step_expect=10'h3ff;
    reg checking_step=0;
    integer step_key_errors=0;
    always @(posedge cpu_clk) if(checking_step && !pause && guest_keys!==step_expect) step_key_errors=step_key_errors+1;
    // GBA cycles the guest runs with A pressed.
    integer a_ticks=0;
    always @(posedge cpu_clk) if(tick && !pause && !state_hold && !reset && !guest_keys[0]) a_ticks<=a_ticks+1;

    // Leave a freeze with Y held: `played` must be seen for exactly the first
    // frame, freeze point to freeze point, then the keys are live while Y
    // stays held and the guest passes the freeze point without stopping.
    task automatic run_resume(input [9:0] played,input [9:0] live_after,input string where);
        integer start_vblanks,start_a;
        begin
            start_a=a_ticks;
            run_button=1;wait(!pause);
            start_vblanks=vblank_starts;
            step_expect=~played;step_key_errors=0;checking_step=1;
            wait(vblank_starts==start_vblanks+1);wait(line==159);
            checking_step=0;
            repeat(50) @(posedge cpu_clk);
            if(step_key_errors) fail({where,": the first frame on Y did not hold the collected keys"});
            if(pause) fail({where,": froze at the freeze point with Y held"});
            if(guest_keys!==~live_after) fail({where,": keys not live after the first frame on Y"});
            if(played[0] && (a_ticks-start_a<FRAME_TICKS-1 || a_ticks-start_a>FRAME_TICKS+1)) begin
                $display("%s: A pressed for %0d GBA cycles",where,a_ticks-start_a);
                fail({where,": A not pressed for exactly the first frame"});
            end
            if(!played[0] && !live_after[0] && a_ticks!=start_a) fail({where,": A played though never collected"});
            pressed=live_after|10'h040;#600;
            if(guest_keys!==~(live_after|10'h040)) fail({where,": keys not live while Y is held"});
            pressed=0;run_button=0;
            expect_frozen(where);
        end
    endtask

    reg [31:0] value;
    integer start_ticks;
    initial begin
        repeat(10) @(posedge cpu_clk);
        @(negedge cpu_clk);reset=0;
        // Off: the guest runs and keys pass through live.
        wait_frames(1.5);
        if(pause) fail("paused while off");
        pressed=10'h001;#300;
        if(guest_keys!==10'h3fe) fail("live keys do not pass through while off");
        pressed=0;#300;
        host_write(32'h10000038,1);
        host_read(32'h10000038,value);
        if(value!==1 || !enabled) fail("setting readback");
        host_read(32'h10000034,value);
        if(value!==0) fail("other addresses must read zero");

        // Freeze at the start of line 159; scanout keeps going while held.
        expect_frozen("enable");
        start_ticks=ticks;
        wait_frames(2.3);
        if(!pause || ticks!=start_ticks) fail("did not stay frozen");
        if(frozen_moves) fail("guest moved while frozen");

        // One press is one frame, however long it is held.
        step_frame(0.02,"short press");
        step_frame(3.0,"held press");       // held over three frames
        wait_frames(2.0);
        if(!pause) fail("held press stepped more than once");

        // A press in the Pocket menu is ignored.
        start_ticks=ticks;
        in_menu=1;tap_step(0.2);wait_frames(0.2);in_menu=0;
        wait_frames(2.0);
        if(ticks!=start_ticks) fail("menu press stepped the game");

        // Y runs while held and freezes at the next freeze point after release.
        start_ticks=vblank_starts;
        run_button=1;wait_frames(3.4);
        if(vblank_starts-start_ticks<2) fail("run button did not run");
        run_button=0;
        start_ticks=ticks;
        expect_frozen("after run");
        if(ticks-start_ticks>FRAME_TICKS+1) fail("froze later than the next freeze point after release");
        // Keys pass through live while running on Y.
        run_button=1;wait_frames(1.5);
        pressed=10'h020;#400;
        if(guest_keys!==10'h3df) fail("keys not live while running on Y");
        pressed=0;run_button=0;
        expect_frozen("after run 2");

        // A tapped A before the step plays for exactly the stepped frame.
        pressed=10'h001;wait_frames(0.7);pressed=0;wait_frames(0.7);
        if(guest_keys!==10'h3ff) fail("keys changed while frozen");
        step_expect=10'h3fe;checking_step=1;
        // B pressed and released while the stepped frame runs.
        fork begin wait(!pause);wait_frames(0.3);pressed=10'h002;wait_frames(0.2);pressed=0;end join_none
        step_frame(0.02,"tapped A");
        checking_step=0;
        if(guest_keys!==10'h3fe) fail("stepped keys must stay while frozen");
        // The next step without input releases A; the mid-frame B is dropped.
        step_expect=10'h3ff;checking_step=1;
        step_frame(0.02,"no input");
        checking_step=0;

        // A held Right is pressed on every step.
        pressed=10'h010;wait_frames(0.4);
        step_expect=10'h3ef;checking_step=1;
        step_frame(0.02,"held right 1");
        step_frame(0.02,"held right 2");
        checking_step=0;
        if(step_key_errors) fail("stepped keys changed during the frame");
        // Right was still held when the guest froze, so releasing it now
        // still plays it once: it was pressed during this frozen frame.
        pressed=0;wait_frames(0.3);
        step_expect=10'h3ef;checking_step=1;
        step_frame(0.02,"released right");
        checking_step=0;
        if(step_key_errors) fail("a button released while frozen was not played");

        // Menu presses are not collected.
        in_menu=1;pressed=10'h008;wait_frames(0.7);pressed=0;in_menu=0;wait_frames(0.4);
        step_expect=10'h3ff;checking_step=1;
        step_frame(0.02,"menu key");
        checking_step=0;
        if(step_key_errors) fail("a key pressed in the menu was played");

        // Y leaves a freeze like a step: a tapped A plays for exactly the
        // first frame, then the keys are live while Y stays held.
        pressed=10'h001;wait_frames(0.5);pressed=0;wait_frames(0.3);
        run_resume(10'h001,10'h000,"tapped A then Y");
        // A held Right and a tapped A, then Y: both for the first frame,
        // then the still held Right live.
        pressed=10'h011;wait_frames(0.5);pressed=10'h010;wait_frames(0.3);
        run_resume(10'h011,10'h010,"held Right and tapped A then Y");
        // Nothing collected or held: Y is live at once, as before.
        wait_frames(0.5);
        start_ticks=a_ticks;
        run_button=1;wait(!pause);repeat(200) @(posedge cpu_clk);
        pressed=10'h002;#600;
        if(guest_keys!==10'h3fd) fail("an empty Y resume is not live at once");
        pressed=0;run_button=0;
        expect_frozen("empty Y resume");
        // Y in the Pocket menu neither resumes nor collects; a menu press of A
        // is not played when Y is then held outside the menu.
        in_menu=1;pressed=10'h001;run_button=1;wait_frames(0.6);
        if(!pause || !dut.hold) fail("Y in the menu resumed the game");
        pressed=0;wait_frames(0.2);in_menu=0;
        run_resume(10'h000,10'h000,"menu A then Y");
        // A brief Y tap, shorter than a frame, plays the collected A for one
        // frame and freezes again at the next freeze point.
        pressed=10'h001;wait_frames(0.4);pressed=0;wait_frames(0.3);
        start_ticks=ticks;value=a_ticks;
        run_button=1;wait_frames(0.05);run_button=0;
        wait(!pause);expect_frozen("brief Y");
        if(ticks-start_ticks<FRAME_TICKS-1 || ticks-start_ticks>FRAME_TICKS+1) fail("brief Y: not one frame");
        if(a_ticks-value<FRAME_TICKS-1 || a_ticks-value>FRAME_TICKS+1) fail("brief Y: A not played for the frame");
        // X and Y on the same clock: one Y resume, X ignored.
        pressed=10'h001;wait_frames(0.4);pressed=0;wait_frames(0.3);
        start_ticks=ticks;value=a_ticks;
        @(negedge host_clk);step_button=1;run_button=1;wait_frames(0.05);step_button=0;run_button=0;
        wait(!pause);expect_frozen("X and Y together");
        if(ticks-start_ticks<FRAME_TICKS-1 || ticks-start_ticks>FRAME_TICKS+1) fail("X and Y together: not one frame");
        if(a_ticks-value<FRAME_TICKS-1 || a_ticks-value>FRAME_TICKS+1) fail("X and Y together: A not played");
        wait_frames(2.0);
        if(!pause || ticks-start_ticks>FRAME_TICKS+1) fail("X and Y together stepped twice");
        // Y pressed while a step is in flight: the step's keys last its whole
        // frame, then Y runs on live without freezing.
        pressed=10'h001;wait_frames(0.4);pressed=0;wait_frames(0.3);
        value=a_ticks;start_ticks=vblank_starts;
        step_expect=10'h3fe;step_key_errors=0;checking_step=1;
        fork tap_step(0.02); join_none
        wait(!pause);wait_frames(0.3);run_button=1;
        wait(vblank_starts==start_ticks+1);wait(line==159);
        checking_step=0;repeat(50) @(posedge cpu_clk);
        if(step_key_errors) fail("Y during a step changed the step's keys");
        if(a_ticks-value<FRAME_TICKS-1 || a_ticks-value>FRAME_TICKS+1) fail("Y during a step: A not played for the frame");
        if(pause || guest_keys!==10'h3ff) fail("Y during a step: not running live after the step");
        run_button=0;expect_frozen("Y during a step");

        // Memories save while frozen: the freeze yields so the guest drains,
        // then holds again at the same point.
        state_request=1;
        wait(!pause);
        repeat(150) @(posedge cpu_clk);   // drain, then the copier parks
        state_hold=1;
        if(line!=159) fail("save drain left the freeze line");
        repeat(2000) @(posedge cpu_clk);
        state_hold=0;state_request=0;
        repeat(4) @(posedge cpu_clk);
        if(!pause) fail("did not refreeze after a save");
        step_frame(0.02,"after save",0);

        // Memories load of a mid-frame state: run on to the next freeze point.
        state_request=1;
        wait(!pause);
        state_hold=1;
        @(negedge cpu_clk);load_jump=1;@(negedge cpu_clk);load_jump=0;
        repeat(2000) @(posedge cpu_clk);
        state_hold=0;state_request=0;
        repeat(40) @(posedge cpu_clk);
        if(pause) fail("froze at a loaded mid-frame point");
        start_ticks=ticks;
        expect_frozen("after load");
        if(ticks-start_ticks>FRAME_TICKS) fail("load did not freeze at the next freeze point");

        // Reset while frozen does not hang, and the guest freezes again.
        wait_frames(1.0);
        reset=1;#(1e3);
        if(pause) fail("pause held through reset");
        @(negedge cpu_clk);reset=0;
        expect_frozen("after reset");

`ifdef GBK_RNG_JUMP
        // A step, a run and the setting turned off each wait for a jump.
        if(!guest_frozen) fail("guest_frozen low while frozen");
        @(negedge cpu_clk);jumping=1;
        tap_step(0.02);
        expect_held(2.0,"step during a jump");
        start_ticks=ticks;
        @(negedge cpu_clk);jumping=0;
        wait(!pause);
        if(guest_frozen) fail("guest_frozen high while running");
        expect_frozen("step after a jump");
        if(ticks-start_ticks<FRAME_TICKS-1 || ticks-start_ticks>FRAME_TICKS+1) fail("the waiting step is not one frame");
        @(negedge cpu_clk);jumping=1;
        run_button=1;
        expect_held(1.5,"run during a jump");
        @(negedge cpu_clk);jumping=0;
        wait(!pause);
        wait_frames(1.5);
        if(pause) fail("froze with Y held after a jump");
        run_button=0;
        expect_frozen("after a run that waited");
        @(negedge cpu_clk);jumping=1;
        host_write(32'h10000038,0);
        expect_held(1.5,"setting off during a jump");
        @(negedge cpu_clk);jumping=0;
        wait(!pause);
        wait_frames(1.0);
        if(pause) fail("frozen after the setting was turned off");
        host_write(32'h10000038,1);
        expect_frozen("on again after a jump");
`endif
        // Turning the setting off resumes normal play.
        pressed=10'h040;
        host_write(32'h10000038,0);
        wait(!pause);
        #500;
        if(guest_keys!==10'h3bf) fail("keys not live after disabling");
        start_ticks=vblank_starts;
        wait_frames(3.0);
        if(pause || vblank_starts-start_ticks<2) fail("did not resume after disabling");

        if(frozen_key_changes) fail("guest keys changed while frozen");
        if(frozen_moves) fail("guest moved while frozen");
        if(misaligned_resumes) fail("guest resumed out of step with scanout");
        if(resumes<10) fail("too few resumes checked");
        if(errors) $fatal(1,"%0d frame control checks failed",errors);
        $display("PASS: frame control froze, stepped one frame per press, ran on Y, latched keys and yielded to Memories (%0d resumes aligned)",resumes);
        $finish;
    end
    initial begin #(150*FRAME_NS);$fatal(1,"frame control timeout");end
endmodule
