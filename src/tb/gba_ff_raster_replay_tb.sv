`timescale 1ns/1ps
// A guest raster runs faster than scanout, setting per-line affine values
// that freeze in its VBlank. While accelerated, every visible scanout line
// must see the values of its own line number; at 1x the live values pass.
// A frame-control freeze redraws the frozen frame from its records, but only
// once a whole frame has been recorded since the last reset or Memory load:
// after a load, or with the first frame after reset, the records must not
// show another frame's values.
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
    reg accelerated=0,frozen=0,parked=0,restore=0;
    reg [7:0] next,f;
    always @(posedge cpu_clk) if(!reset && !frozen && !parked) begin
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
    gba_ff_raster_replay #(.WIDTH(176)) dut(.cpu_clk,.cpu_reset(reset),.guest_line,.accelerated,.frozen,.restore,
        .live({bg2x,bg2y,bg3x,bg3y,bg2pa,bg2pc,bg3pa,bg3pc}),
        .video_clk,.video_reset(reset),.host_position({y,x}),
        .drawn({o2x,o2y,o3x,o3y,o2pa,o2pc,o3pa,o3pc}));

    // Check visible pixels: every output field belongs to line y, one frame.
    integer errors=0,checked=0,live_errors=0,live_wrong=0,stale=0;
    reg checking=0,checking_live=0;
    reg [7:0] frozen_frame=0;
    // A frozen frame: every line also carries the frozen frame's own tag.
    always @(posedge video_clk) if(checking && frozen && x<240 && y<160 && o2pa[15:8]!==frozen_frame) begin
        if(errors<5) $display("line %0d drawn from frame %h, frozen frame %h",y,o2pa[15:8],frozen_frame);
        errors=errors+1;
    end
    // Records that hold no whole frame: the live registers are drawn.
    always @(posedge video_clk) if(checking_live && x<240 && y<160 && (o2x!==bg2x || o3pc!==bg3pc)) begin
        if(stale<5) $display("line %0d drawn from records %h, live %h",y,o2x,bg2x);
        stale=stale+1;
    end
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
    task automatic set_live(input [7:0] f,input [7:0] l);
        begin
            frame=f;guest_line=l;
            bg2x={12'h2a0,f,l}; bg2y={12'h2b0,f,l}; bg3x={12'h3a0,f,l}; bg3y={12'h3b0,f,l};
            bg2pa={f,l}; bg2pc={f,l}^16'h5555; bg3pa={f,l}^16'h00ff; bg3pc={f,l}^16'hff00;
        end
    endtask
    // Freeze at the start of line 159, as frame control does.
    task automatic freeze;
        begin
            wait(guest_line==159); @(posedge cpu_clk); frozen=1; frozen_frame=frame;
        end
    endtask
    // A step: one frame from line 159 to line 159.
    task automatic step;
        begin
            frozen=0; wait(guest_line==160); freeze();
        end
    endtask
    task automatic expect_replayed(input string where);
        begin
            run_frames(1); checking=1; run_frames(2); checking=0;
            if(errors) begin $display("FAIL: %s: frozen frame replay errors %0d of %0d",where,errors,checked); $finish; end
        end
    endtask
    task automatic expect_live(input string where);
        begin
            run_frames(1); checking_live=1; run_frames(2); checking_live=0;
            if(stale) begin $display("FAIL: %s: %0d pixels drawn from stale records",where,stale); $finish; end
        end
    endtask
    // A Memory load: the guest is parked, and its line and registers are
    // replaced while the restore is in progress.
    task automatic load(input [7:0] f,input [7:0] l);
        begin
            frozen=0; parked=1; @(negedge cpu_clk); restore=1;
            repeat(20) @(negedge cpu_clk); set_live(f,l);
            repeat(20) @(negedge cpu_clk); restore=0; parked=0;
        end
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
        // Frame control: the guest freezes at the start of line 159 and the
        // frozen frame is redrawn from its recorded lines, frame after frame.
        freeze(); expect_replayed("frozen");
        step(); expect_replayed("stepped");
        // A Memory saved while frozen, loaded while frozen: the guest stays on
        // line 159 and freezes again with nothing of the loaded frame recorded.
        load(8'hc0,8'd159); @(negedge cpu_clk); frozen=1;
        expect_live("loaded on the freeze line");
        step(); expect_replayed("first step after the load");
        // A mid-frame load runs on to the freeze line, half a frame recorded.
        load(8'hd0,8'd100); freeze();
        expect_live("loaded mid-frame");
        step(); expect_replayed("first step after the mid-frame load");
        // Reset: the guest restarts at line 0, which must be recorded too.
        frozen=0; reset=1; repeat(5) @(posedge video_clk); set_live(8'he0,8'd0);
        repeat(5) @(posedge video_clk); reset=0;
        freeze(); expect_replayed("first frame after reset");
        frozen=0; run_frames(1);
        // Negative control: the live registers alone would have shown wrong rows.
        if(live_wrong==0) begin $display("FAIL: negative control saw no live errors"); $finish; end
        $display("PASS: ff raster replay, %0d visible pixels checked; live registers wrong on %0d",checked,live_wrong);
        $finish;
    end
endmodule
