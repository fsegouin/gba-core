`ifdef GBK_FAST_FORWARD
// Host preference survives guest reset like the other Interact settings.
// Only a synchronized request enters the execution domain. Speed is a host
// control, not architectural state and does not change the save image layout.
//
// Fast-forward mode (0x10000010): 0 hold the button, 1 always on, 2 each press
// toggles. Values 0 and 1 keep the meaning of the former on/off checkbox.
// Turbo (0x10000028): 0 off, 1 A, 2 B. While its button is held the chosen
// GBA button is pressed for TURBO_FRAMES frames and released for as many,
// counted on the displayed frame start; a new press starts pressed at once.
// The Pocket's Controls page can move either function to another button.
module gba_fast_forward #(parameter integer TURBO_FRAMES=2)(
    input wire host_clk,cpu_clk,reset,in_menu,suspended,
    input wire cancel_toggle, // host clock: drop a toggled fast-forward (frame control on)
    input wire hold_button,  // Fast-forward: X unless remapped on the Pocket
    input wire turbo_button, // Turbo: Y unless remapped
    input wire frame_start,  // video clock; one displayed frame per pulse
    output reg turbo_a=0,
    output reg turbo_b=0,
    input wire bridge_wr,bridge_rd,endian_little,
    input wire [31:0] bridge_addr,bridge_wdata,
    output wire [31:0] bridge_rdata,
    output wire active,realign,mute_audio,
    output wire [1:0] speed
);
    reg [1:0] menu_mode=0,turbo_mode=0;
    reg menu_mute=0;
    reg [1:0] menu_speed=1;
    reg [31:0] read_data=0;
    wire [31:0] setting_data=endian_little ?
        {bridge_wdata[7:0],bridge_wdata[15:8],bridge_wdata[23:16],bridge_wdata[31:24]} : bridge_wdata;
    always @(posedge host_clk)begin
        if(bridge_wr && bridge_addr==32'h10000010)menu_mode<=setting_data<=2 ? setting_data[1:0] : 2'd0;
        if(bridge_wr && bridge_addr==32'h10000028)turbo_mode<=setting_data<=2 ? setting_data[1:0] : 2'd0;
        if(bridge_wr && bridge_addr==32'h10000018)menu_mute<=setting_data[0];
        if(bridge_wr && bridge_addr==32'h10000014)
            menu_speed<=setting_data<=2 ? setting_data[1:0] : 2'd1;
        if(bridge_rd)begin
            case(bridge_addr)
                32'h10000010:read_data<={30'd0,menu_mode};
                32'h10000028:read_data<={30'd0,turbo_mode};
                32'h10000014:read_data<={30'd0,menu_speed};
                32'h10000018:read_data<={31'd0,menu_mute};
                default:read_data<=0;
            endcase
        end
    end
    wire forward_button=hold_button;
    wire repeat_button=turbo_button;
    reg forward_previous=0,forward_toggled=0,forward_wanted=0,forward_request=0;
    reg repeat_previous=0,repeat_phase=0;
    reg [$clog2(TURBO_FRAMES+1)-1:0] repeat_count=0;
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] frame_sync=0;
    wire frame_tick=frame_sync[1] && !frame_sync[2];
    always @(posedge host_clk)begin
        forward_previous<=forward_button;
        // A toggle starts off and is dropped when the mode changes, or while
        // frame control owns the button, so turning that off never resumes it.
        if(menu_mode!=2 || cancel_toggle)forward_toggled<=0;
        else if(forward_button && !forward_previous && !in_menu)forward_toggled<=!forward_toggled;
        forward_wanted<=menu_mode==1 || (menu_mode==2 ? forward_toggled : forward_button);
        // One register in front of the synchronizer: no combinational glitch
        // between independent host terms can be sampled.
        forward_request<=forward_wanted && !in_menu && !suspended;
        frame_sync<={frame_sync[1:0],frame_start};
        repeat_previous<=repeat_button;
        if(repeat_button && !repeat_previous)begin repeat_phase<=1;repeat_count<=0;end
        else if(frame_tick)begin
            if(repeat_count==TURBO_FRAMES-1)begin repeat_count<=0;repeat_phase<=!repeat_phase;end
            else repeat_count<=repeat_count+1'b1;
        end
        turbo_a<=turbo_mode==1 && repeat_button && repeat_phase;
        turbo_b<=turbo_mode==2 && repeat_button && repeat_phase;
    end
    assign bridge_rdata=endian_little ?
        {read_data[7:0],read_data[15:8],read_data[23:16],read_data[31:24]} : read_data;
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] request_sync;
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] mute_sync;
    assign mute_audio=mute_sync[2];
    // Menu writes happen while acceleration is suspended. Each bit crosses
    // three stages like the request; all intermediate codes are bounded rates.
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [2:0] speed_low_sync,speed_high_sync;
    assign speed={speed_high_sync[2],speed_low_sync[2]};
    reg realign_pulse;
    assign active=request_sync[2];
    // A one-clock synthetic STOP uses the proven frozen-raster handshake to
    // reacquire normal scanout phase after any accelerated interval. It is
    // registered (the falling edge of active, in the same clock) so the guest
    // pause it joins stays a single LUT of registers.
    assign realign=realign_pulse;
    wire cpu_reset;
    gba_reset_sync cpu_reset_sync(.clk(cpu_clk),.reset_in(reset),.reset_out(cpu_reset));
    always @(posedge cpu_clk)begin
        if(cpu_reset)begin
            request_sync<=0;realign_pulse<=0;mute_sync<=0;
            speed_low_sync<=3'b111;speed_high_sync<=0;
        end
        else begin
            request_sync<={request_sync[1:0],forward_request};
            mute_sync<={mute_sync[1:0],menu_mute};
            speed_low_sync<={speed_low_sync[1:0],menu_speed[0]};
            speed_high_sync<={speed_high_sync[1:0],menu_speed[1]};
            realign_pulse<=active && !request_sync[1];
        end
    end
endmodule
`endif
