`timescale 1ns/1ps
// A guest raster runs faster than scanout, setting per-line affine values
// that freeze in its VBlank. While accelerated, every visible scanout line
// must see the values of its own line number; at 1x the live values pass.
module gba_ff_raster_replay_tb;
    reg cpu_clk=0,video_clk=0,reset=1;
    always #3 cpu_clk=~cpu_clk;   // asynchronous to the raster clock
    always #10 video_clk=~video_clk;

    // Scanout: 308 dots x 228 lines, one dot per raster clock.
    reg [8:0] x=0; reg [7:0] y=0;
    always @(posedge video_clk) if(!reset) begin
        if(x==307) begin x<=0; y<=y==227 ? 8'd0 : y+1'b1; end else x<=x+1'b1;
    end

    // Guest: a line every GUEST_LINE cpu clocks; values tag {frame,line}.
    integer guest_line_clocks=0;
    integer GUEST_LINE=1000;
    reg [7:0] guest_line=0,frame=0;
    reg [27:0] bg2x=0,bg2y=0,bg3x=0,bg3y=0;
    reg [15:0] bg2pa=0,bg2pc=0,bg3pa=0,bg3pc=0;
    reg accelerated=0;
    reg [7:0] next,f;
    always @(posedge cpu_clk) if(!reset) begin
        if(guest_line_clocks>=GUEST_LINE-1) begin
            guest_line_clocks<=0;
            guest_line<=guest_line==227 ? 8'd0 : guest_line+1'b1;
            if(guest_line==227) frame<=frame+1'b1;
            // HBlank DMA and reference steps: values change only for the
            // visible lines; VBlank keeps the last line's values.
            if(guest_line==227 || guest_line<159) begin
                next=guest_line==227 ? 8'd0 : guest_line+1'b1;
                f=guest_line==227 ? frame+1'b1 : frame;
                bg2x<={12'h2a0,f,next}; bg2y<={12'h2b0,f,next};
                bg3x<={12'h3a0,f,next}; bg3y<={12'h3b0,f,next};
                bg2pa<={f,next}; bg2pc<={f,next}^16'h5555;
                bg3pa<={f,next}^16'h00ff; bg3pc<={f,next}^16'hff00;
            end
        end else guest_line_clocks<=guest_line_clocks+1;
    end

    wire [27:0] o2x,o2y,o3x,o3y; wire [15:0] o2pa,o2pc,o3pa,o3pc;
    gba_ff_raster_replay dut(.cpu_clk,.cpu_reset(reset),.guest_line,.accelerated,
        .bg2x_in(bg2x),.bg2y_in(bg2y),.bg3x_in(bg3x),.bg3y_in(bg3y),
        .bg2pa_in(bg2pa),.bg2pc_in(bg2pc),.bg3pa_in(bg3pa),.bg3pc_in(bg3pc),
        .video_clk,.video_reset(reset),.host_position({y,x}),
        .bg2x(o2x),.bg2y(o2y),.bg3x(o3x),.bg3y(o3y),
        .bg2pa(o2pa),.bg2pc(o2pc),.bg3pa(o3pa),.bg3pc(o3pc));

    // Check visible pixels: every output field belongs to line y, one frame.
    integer errors=0,checked=0,live_errors=0,live_wrong=0;
    reg checking=0;
    always @(posedge video_clk) if(checking && x<240 && y<160) begin
        checked=checked+1;
        if(bg2x[7:0]!==y) live_wrong=live_wrong+1; // what the live registers would show
        if(o2x[7:0]!==y || o2y[7:0]!==y || o3x[7:0]!==y || o3y[7:0]!==y ||
           o2pa[7:0]!==y || (o2pc^16'h5555)!=={o2pa} || (o3pa^16'h00ff)!=={o2pa} ||
           (o3pc^16'hff00)!=={o2pa} || o2x[15:8]!==o2pa[15:8] || o3y[15:8]!==o2pa[15:8] ||
           o2x[27:16]!==12'h2a0 || o2y[27:16]!==12'h2b0 || o3x[27:16]!==12'h3a0 || o3y[27:16]!==12'h3b0) begin
            if(errors<5) $display("mismatch at line %0d dot %0d: bg2x %h pa %h",y,x,o2x,o2pa);
            errors=errors+1;
        end
    end
    // At 1x the outputs are the live registers, whatever the raster says.
    always @(posedge video_clk) if(!accelerated && !reset && dut.use_replay==0) begin
        if(o2x!==bg2x || o3pc!==bg3pc) live_errors=live_errors+1;
    end
    task automatic run_frames(input integer n);
        repeat(n*228*308) @(posedge video_clk);
    endtask
    initial begin
        repeat(5) @(posedge video_clk); reset=0;
        // 1x: passthrough. Then 2x (154 raster clocks a line) and 1.5x.
        GUEST_LINE=1000; run_frames(2);
        if(live_errors) begin $display("FAIL: 1x passthrough %0d",live_errors); $finish; end
        accelerated=1; GUEST_LINE=308*20/6/2; run_frames(1);
        checking=1; run_frames(4); checking=0;
        if(errors||checked==0) begin $display("FAIL: 2x replay errors %0d of %0d",errors,checked); $finish; end
        GUEST_LINE=308*20/6*2/3; run_frames(1);
        checking=1; run_frames(4); checking=0;
        if(errors) begin $display("FAIL: 1.5x replay errors %0d of %0d",errors,checked); $finish; end
        // Release: back to live values at a line boundary.
        accelerated=0; run_frames(1);
        if(dut.use_replay!==0) begin $display("FAIL: replay still selected"); $finish; end
        // Negative control: the live registers alone would have shown wrong rows.
        if(live_wrong==0) begin $display("FAIL: negative control saw no live errors"); $finish; end
        $display("PASS: ff raster replay, %0d visible pixels checked; live registers wrong on %0d",checked,live_wrong);
        $finish;
    end
endmodule
