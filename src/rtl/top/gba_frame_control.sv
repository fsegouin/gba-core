`ifdef GBK_FRAME_CONTROL
// Frame control (0x10000038): 0 off, 1 on. A host preference like the other
// Interact settings; it survives guest reset and is not save-state content.
//
// While on, the guest freezes at the start of line 159, one line before every
// VBlank start, so the picture is complete and each step crosses exactly one
// VBlank start. A press of the step button (X) runs one frame, from that point
// to the same point of the next frame; holding the run button (Y) runs at
// normal speed and freezes again at the next freeze point after release.
// While Y is held the guest passes its freeze points without stopping.
//
// The freeze is a pause register beside the native STOP resync pause: it holds
// the CPU and every guest peripheral the same way, but no guest register or
// interrupt changes, since the game never executed a STOP. It drives its own
// copy of the STOP resync handshake, so a resumed guest meets host scanout at
// the position where it froze. Unlike STOP it neither blanks the picture nor
// reports the guest stopped, so the frozen frame stays on screen and playtime
// keeps counting.
//
// Every GBA button pressed while frozen is collected. Leaving a freeze, with
// X or with Y, plays the collected presses together with the buttons held at
// that moment, constant for the whole next frame, freeze point to freeze
// point. After that frame, while Y stays held, and with the setting off, the
// keys pass through live; a Y resume with nothing collected or held is live
// at once. The guest never sees a key change while frozen.
module gba_frame_control(
    input wire host_clk,cpu_clk,video_clk,
    input wire reset,          // guest reset, formed in the host clock domain
    input wire in_menu,
    input wire step_button,    // X unless remapped on the Pocket
    input wire run_button,     // Y unless remapped
    input wire [9:0] keys_in,  // host clock, KEYINPUT order, low when pressed
    input wire bridge_wr,bridge_rd,endian_little,
    input wire [31:0] bridge_addr,bridge_wdata,
    output wire [31:0] bridge_rdata,
    output reg enabled=0,      // host clock
    // Execution clock. state_request asks the guest to drain for Memories or
    // sleep; state_hold parks it. A freeze yields to the first and resumes
    // after it, so the copy sees a quiescent machine.
    input wire state_request,state_hold,
    input wire [16:0] guest_position, // execution clock, {line,dot}
    input wire [16:0] host_position,  // video clock, {line,dot}
    output reg [9:0] guest_keys=10'h3ff, // execution clock, KEYINPUT order
`ifdef GBK_RNG_JUMP
    // Execution clock. An RNG jump claims the guest only while it is frozen
    // here; until the jump ends the freeze stands, whatever is asked of it.
    input wire jumping,
    output wire guest_frozen,
`endif
    output reg pause=0                   // execution clock
);
    localparam [31:0] SETTING_ADDRESS=32'h10000038;
    localparam [7:0] FREEZE_LINE=8'd159;
    reg [31:0] read_data=0;
    wire [31:0] setting_data=endian_little ?
        {bridge_wdata[7:0],bridge_wdata[15:8],bridge_wdata[23:16],bridge_wdata[31:24]} : bridge_wdata;
    always @(posedge host_clk)begin
        if(bridge_wr && bridge_addr==SETTING_ADDRESS)enabled<=setting_data[0];
        if(bridge_rd)read_data<=bridge_addr==SETTING_ADDRESS ? {31'd0,enabled} : 32'd0;
    end
    assign bridge_rdata=endian_little ?
        {read_data[7:0],read_data[15:8],read_data[23:16],read_data[31:24]} : read_data;

    // Host side. A frozen guest leaves its freeze only on a step request, from
    // an X press or from Y held. The request, its key vector and step_live
    // change together, only while the host sees the guest frozen; they then
    // stay put until a resume is accepted in the next freeze. The execution
    // clock reads them only after the request has crossed three synchronizer
    // stages and only until that next freeze, so they are stable.
    reg hold=0;
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] frozen_sync=0;
    wire frozen=frozen_sync[2];
    reg step_previous=0,step_request=0;
    reg [9:0] collected=0;          // high for each button pressed while frozen
    reg [9:0] step_keys=10'h3ff;    // low when pressed
    reg step_live=0;                // a Y resume with no keys to play: live at once
    wire [9:0] pressed=~keys_in;
    wire [9:0] played=collected | pressed;
    // Presses made in the Pocket menu belong to the menu, not the game.
    wire step_press=step_button && !step_previous && !in_menu && !run_button;
    wire run_resume=run_button && !in_menu;
    always @(posedge host_clk)begin
        frozen_sync<={frozen_sync[1:0],hold};
        step_previous<=step_button;
        if(!frozen)begin collected<=0;step_request<=0;end
        else if(!step_request)begin
            if(step_press || run_resume)begin
                step_request<=1;step_keys<=~played;step_live<=!step_press && played==0;
            end
            else if(!in_menu)collected<=played;
        end
    end
    // Registered before its synchronizer, like every other crossing request.
    reg run_request=0;
    always @(posedge host_clk)run_request<=enabled && run_button && !in_menu;

    // Execution side.
    wire cpu_reset;
    gba_reset_sync cpu_reset_sync(.clk(cpu_clk),.reset_in(reset),.reset_out(cpu_reset));
    (* preserve, dont_merge, altera_attribute="-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] enabled_sync=0,step_sync=0,run_sync=0;
    // Live buttons are independent, so each bit crosses on its own.
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [9:0] keys_sync1=10'h3ff,keys_sync2=10'h3ff,keys_sync3=10'h3ff;
    wire on=enabled_sync[2],step=step_sync[2],run=run_sync[2];
    wire at_freeze_line=guest_position[16:9]==FREEZE_LINE;
    reg armed=0,stepping=0,freeze=0;
    reg hold_next,armed_next;
    // Armed while the guest is away from the freeze line, so it reaches each
    // freeze point once, on the first clock of that line: it freezes there,
    // or with Y held passes it. A held guest that a Memories load moved off
    // the line runs on to the next freeze point. An RNG jump keeps both as
    // they are: a step, a run, the setting turned off and (masked before it
    // arrives here) a drain request all wait for the jump to end.
    always @*begin
        hold_next=hold;armed_next=armed;
`ifdef GBK_RNG_JUMP
        if(jumping)begin end
        else
`endif
        if(!on)begin hold_next=0;armed_next=0;end
        else if(hold)begin
            if(state_request)begin end
            else if(!at_freeze_line)begin hold_next=0;armed_next=1;end
            else if(step)begin hold_next=0;armed_next=0;end
        end
        else if(!at_freeze_line)armed_next=1;
        else if(armed && !state_request)begin
            if(run)armed_next=0;
            else hold_next=1;
        end
    end
    wire step_taken=hold && !hold_next && at_freeze_line && step;
    // The played keys last from the resume to the next freeze point, frozen
    // at or passed with Y held; a drain on the way does not end them.
    wire freeze_point=!hold && armed && at_freeze_line && !state_request;
    wire stepping_next=(step_taken && !step_live) || (stepping && on && !freeze_point);
    wire freeze_next=hold_next && !state_request;
`ifdef GBK_RNG_JUMP
    // Registered: high exactly while the guest is held at its freeze point
    // and not yielding to a drain.
    assign guest_frozen=freeze;
`endif
    wire resync_pause;
    wire pause_next=freeze_next || resync_pause;
    always @(posedge cpu_clk)begin
        enabled_sync<={enabled_sync[1:0],enabled};
        step_sync<={step_sync[1:0],step_request};
        run_sync<={run_sync[1:0],run_request};
        keys_sync1<=keys_in;keys_sync2<=keys_sync1;keys_sync3<=keys_sync2;
        if(cpu_reset)begin
            hold<=0;armed<=0;stepping<=0;freeze<=0;pause<=0;guest_keys<=10'h3ff;
        end else begin
            hold<=hold_next;armed<=armed_next;stepping<=stepping_next;
            freeze<=freeze_next;
            // One register into the guest pause. It rises with the freeze and
            // holds through the resync handshake, falling one clock after it.
            pause<=pause_next;
            // The guest keys move only on clocks the guest runs, so it never
            // sees a change while frozen; a step's keys appear as it resumes.
            // A freeze that yields to a Memories drain still holds them: the
            // guest runs then, but the user has not stepped.
            // step_keys is read raw: it changes only on a resume accepted while
            // frozen, and frozen stays low from the resume until the next
            // freeze, which ends stepping before the host can see it.
            if(!pause_next && !hold)guest_keys<=stepping_next ? step_keys : keys_sync3;
        end
    end
    // Reuse the STOP resync handshake for alignment only: its blank output is
    // the acknowledge, never shown, so the frozen frame stays on screen.
    gba_stop_resync resync(.cpu_clk,.video_clk,.reset(cpu_reset || state_hold),.raw_stop(freeze),
        .guest_position,.host_position,.cpu_pause(resync_pause),.video_blank());
endmodule
`endif
