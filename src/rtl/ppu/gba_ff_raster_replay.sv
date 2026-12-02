// Fast-forward raster replay for affine backgrounds.
//
// The affine references (BG2X/Y, BG3X/Y) step on the guest's own line count
// and HBlank DMA rewrites PA/PC per guest line, but the PPU draws Pocket
// scanout lines from the live registers. At 1x the two rasters are locked.
// During fast-forward the guest runs ahead and spends part of each scanout
// frame in its own VBlank, where the references stop stepping, so many
// scanout lines repeat one row (perspective maps such as FF IV's world map).
//
// Record each guest line's affine state at the start of that line, and while
// accelerated give scanout line y the state recorded for guest line y. At 1x
// the live registers pass straight through, unchanged.
//
// The write side runs on the guest execution clock, the read side on the
// raster clock. Like the live registers, the replayed values change only in
// HBlank: the next line's entry is latched at dot REPLAY_DOT, just after the
// guest HBlank edge (dot 252) where the live values step at 1x. A write that
// lands on the entry being latched in that same instant can corrupt one line
// of one fast-forward frame.
module gba_ff_raster_replay #(parameter integer REPLAY_DOT=254) (
    input wire cpu_clk,cpu_reset,
    input wire [7:0] guest_line,
    input wire accelerated, // cpu_clk: fast-forward or its release realignment
    input wire [27:0] bg2x_in,bg2y_in,bg3x_in,bg3y_in,
    input wire [15:0] bg2pa_in,bg2pc_in,bg3pa_in,bg3pc_in,
    input wire video_clk,video_reset,
    input wire [16:0] host_position, // {line, dot}, video_clk
    output wire [27:0] bg2x,bg2y,bg3x,bg3y,
    output wire [15:0] bg2pa,bg2pc,bg3pa,bg3pc
);
    localparam integer WIDTH=4*28+4*16;
    wire [WIDTH-1:0] live={bg2x_in,bg2y_in,bg3x_in,bg3y_in,bg2pa_in,bg2pc_in,bg3pa_in,bg3pc_in};

    // One entry per visible guest line, written as the line begins: the
    // frame reload and the previous line's step have landed by then.
    (* ramstyle = "M10K, no_rw_check" *) reg [WIDTH-1:0] lines[0:255];
    reg [7:0] guest_line_previous=0;
    always @(posedge cpu_clk) begin
        guest_line_previous<=cpu_reset ? 8'd0 : guest_line;
        if(!cpu_reset && guest_line!=guest_line_previous && guest_line<8'd160)
            lines[guest_line]<=live;
    end

    wire [7:0] host_line=host_position[16:9];
    wire [8:0] host_dot=host_position[8:0];
    // From REPLAY_DOT on, the PPU's next line is the one to prepare.
    wire [7:0] read_line=host_dot>=9'(REPLAY_DOT) ? (host_line>=8'd227 ? 8'd0 : host_line+1'b1) : host_line;
    reg [WIDTH-1:0] read_data,replay;
    reg accelerated_cpu=0;
    always @(posedge cpu_clk) accelerated_cpu<=cpu_reset ? 1'b0 : accelerated;
    (* altera_attribute="-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] accelerated_sync;
    reg use_replay;
    always @(posedge video_clk) begin
        read_data<=lines[read_line];
        if(video_reset) begin
            accelerated_sync<=0;use_replay<=0;replay<=0;
        end else begin
            accelerated_sync<={accelerated_sync[0],accelerated_cpu};
            // Two clocks after the address moves, the RAM output is settled.
            if(host_dot==9'(REPLAY_DOT+2)) begin
                replay<=read_data;
                use_replay<=accelerated_sync[1];
            end
        end
    end
    assign {bg2x,bg2y,bg3x,bg3y,bg2pa,bg2pc,bg3pa,bg3pc}=use_replay ? replay : live;
endmodule
