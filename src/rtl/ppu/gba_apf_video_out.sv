// APF VIDEO is a pixel stream with one-clock sync events, not raster sync
// regions. Register all data/control together before the APF DDR serializer.
//
// Scaler slot (video.json scaler_modes index): the first clock after each
// active line carries the APF end-of-line word "set scaler slot"
// (RGB[23:13] slot, [12:3] zero, [2:0] function 0), which takes effect on
// the next frame. Slot 0 sends an all-zero word, the previous blanking value.
// Slot CROP_SLOT is 240x136: its frames drop CROP_LINES lines at the top and
// bottom. The crop follows the slot sent during the previous frame, so the
// active height always matches the slot the scaler is using.
module gba_apf_video_out #(parameter [2:0] CROP_SLOT=3'd3, parameter [7:0] CROP_LINES=8'd12) (
    input  wire clk, reset,
    input  wire [23:0] rgb_in,
    input  wire de_in, skip_in, hs_region, vs_region,
    input  wire [2:0] slot_request,
    output reg [23:0] rgb,
    output reg de, skip, hs, vs,
    output reg crop
);
    reg hs_previous,vs_previous;
    wire hs_start=hs_region && !hs_previous;
    wire vs_start=vs_region && !vs_previous;
    reg [2:0] slot;
    reg [7:0] line;
    reg de_previous,visible_previous;
    wire line_cropped=crop && (line<CROP_LINES || line>=8'd160-CROP_LINES);
    wire visible=de_in && !line_cropped;
    always @(posedge clk) begin
        if(reset) begin
            rgb<=0;de<=0;skip<=0;hs<=0;vs<=0;
            hs_previous<=0;vs_previous<=0;
            slot<=0;crop<=0;line<=0;de_previous<=0;visible_previous<=0;
        end else begin
            de_previous<=de_in;
            visible_previous<=visible;
            if(de_previous && !de_in) line<=line+1'b1;
            if(vs_start) begin
                line<=0;
                crop<=slot==CROP_SLOT;
                slot<=slot_request;
            end
            rgb<=visible ? rgb_in : visible_previous ? {8'd0,slot,13'd0} : 24'd0;
            de<=visible;
            // SKIP only suppresses active pixels. Raster counters advance
            // on a dot-enable edge, so their sync region rises immediately
            // before a held/skipped dot. Forwarding that skip marked every
            // one-clock HS/VS event as skipped. Keep blanking and sync events
            // explicitly valid for receivers that qualify control by SKIP.
            skip<=visible && skip_in && !hs_start && !vs_start;
            // Sync is independent of pixel acceptance. SKIP is meaningful
            // during DE; it must never suppress a line or frame event.
            hs<=hs_start;
            vs<=vs_start;
            hs_previous<=hs_region;
            vs_previous<=vs_region;
        end
    end
endmodule

// Apply mild desaturation before APF output and the playtime overlay.
module gba_soft_colors (
    input wire host_clk,video_clk,video_reset,
    input wire bridge_wr,bridge_rd,bridge_endian_little,
    input wire [31:0] bridge_addr,bridge_wr_data,
    output wire [31:0] bridge_rdata,
    input wire frame_start,
    input wire [23:0] rgb_in,
    output wire [23:0] rgb_out
);
    localparam [31:0] SETTING_ADDRESS=32'h1000001c;
    reg enabled_host=0,readback=0;
    always @(posedge host_clk) begin
        if(bridge_wr && bridge_addr==SETTING_ADDRESS)
            enabled_host<=bridge_endian_little ? bridge_wr_data[24] : bridge_wr_data[0];
        if(bridge_rd && bridge_addr==SETTING_ADDRESS)
            readback<=enabled_host;
    end
    assign bridge_rdata=bridge_endian_little ? {7'd0,readback,24'd0} : {31'd0,readback};

    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [2:0] enabled_sync;
    reg enabled_frame;
    always @(posedge video_clk) begin
        if(video_reset) begin
            enabled_sync<=0;
            enabled_frame<=0;
        end else begin
            enabled_sync<={enabled_sync[1:0],enabled_host};
            if(frame_start) enabled_frame<=enabled_sync[2];
        end
    end

    wire [7:0] red=rgb_in[23:16],green=rgb_in[15:8],blue=rgb_in[7:0];
    // floor((R + 2G + B) / 16) is a quarter of the weighted gray level.
    wire [9:0] weighted_sum={2'b0,red}+{1'b0,green,1'b0}+{2'b0,blue};
    wire [7:0] gray_quarter={2'b0,weighted_sum[9:4]};
    wire [7:0] red_soft=red-{2'b0,red[7:2]}+gray_quarter;
    wire [7:0] green_soft=green-{2'b0,green[7:2]}+gray_quarter;
    wire [7:0] blue_soft=blue-{2'b0,blue[7:2]}+gray_quarter;
    assign rgb_out=enabled_frame ? {red_soft,green_soft,blue_soft} : rgb_in;
endmodule

// Aspect settings, one per screen; OS Notify 0x00B2 reports the dock state.
// TV aspect 0..3 picks scaler slot 0..3 (video.json): native 3:2, wide 5:3,
// stretch 16:9, zoom 16:9 (crop). Handheld aspect 0..2 picks slot 0, 4
// (4:3) or 5 (fill, 10:9). The handheld value 3 is unused and reads native.
module gba_aspect_setting (
    input wire host_clk,video_clk,video_reset,
    input wire bridge_wr,bridge_rd,bridge_endian_little,
    input wire [31:0] bridge_addr,bridge_wr_data,
    output wire [31:0] bridge_rdata,
    input wire docked,
    output reg [2:0] slot
);
    localparam [31:0] TV_ADDRESS=32'h1000002c,HANDHELD_ADDRESS=32'h10000030;
    reg [1:0] tv_host=0,handheld_host=0,readback=0;
    reg [2:0] slot_host=0;
    wire [1:0] write_value=bridge_endian_little ? bridge_wr_data[25:24] : bridge_wr_data[1:0];
    always @(posedge host_clk) begin
        if(bridge_wr && bridge_addr==TV_ADDRESS) tv_host<=write_value;
        if(bridge_wr && bridge_addr==HANDHELD_ADDRESS) handheld_host<=write_value;
        if(bridge_rd && bridge_addr==TV_ADDRESS) readback<=tv_host;
        if(bridge_rd && bridge_addr==HANDHELD_ADDRESS) readback<=handheld_host;
        slot_host<=docked ? {1'b0,tv_host} :
            handheld_host==2'd1 ? 3'd4 : handheld_host==2'd2 ? 3'd5 : 3'd0;
    end
    assign bridge_rdata=bridge_endian_little ? {6'd0,readback,24'd0} : {30'd0,readback};

    // Multi-bit value: accept it only when two synchronized samples agree.
    // gba_apf_video_out latches the result at its frame boundary.
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [2:0] slot_sync0,slot_sync1;
    reg [2:0] slot_sync2;
    always @(posedge video_clk) begin
        if(video_reset) begin
            slot_sync0<=0;slot_sync1<=0;slot_sync2<=0;slot<=0;
        end else begin
            slot_sync0<=slot_host;slot_sync1<=slot_sync0;slot_sync2<=slot_sync1;
            if(slot_sync2==slot_sync1) slot<=slot_sync2;
        end
    end
endmodule
