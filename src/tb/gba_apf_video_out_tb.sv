`timescale 1ns/1ps
// Scaler slot word, zoom crop timing and dock gating for the aspect setting.
module gba_apf_video_out_tb #(parameter bit ENDIAN_LITTLE=0);
    reg clk=0,host_clk=0,reset=1;
    always #5 clk=~clk;
    always #3 host_clk=~host_clk;
    reg [8:0] x=0,y=0;
    wire de_in=x<240 && y<160;
    wire hs_region=x>=250 && x<260;
    wire vs_region=y>=160 && y<163;
    always @(posedge clk) if(!reset) begin
        if(x==307) begin x<=0; y<=y==227 ? 9'd0 : y+1'b1; end else x<=x+1'b1;
    end
    wire [23:0] rgb_in={15'd0,x};
    reg bridge_wr=0,bridge_rd=0,docked=0;
    reg [31:0] bridge_addr=0,bridge_wr_data=0;
    wire [31:0] bridge_rdata;
    wire [2:0] slot;
    wire [23:0] rgb;
    wire de,skip,hs,vs,crop;
    gba_aspect_setting setting(.host_clk(host_clk),.video_clk(clk),.video_reset(reset),
        .bridge_wr(bridge_wr),.bridge_rd(bridge_rd),.bridge_endian_little(ENDIAN_LITTLE[0]),
        .bridge_addr(bridge_addr),.bridge_wr_data(bridge_wr_data),.bridge_rdata(bridge_rdata),
        .docked(docked),.slot(slot));
    gba_apf_video_out out(.clk(clk),.reset(reset),.rgb_in(rgb_in),.de_in(de_in),.skip_in(1'b0),
        .hs_region(hs_region),.vs_region(vs_region),.slot_request(slot),
        .rgb(rgb),.de(de),.skip(skip),.hs(hs),.vs(vs),.crop(crop));

    // Per-frame observations, closed at each VS.
    integer lines=0,words_bad=0,first_x=-1;
    reg [2:0] frame_word=0;
    reg de_d=0,word_seen=0;
    integer frame_lines,frame_bad;
    reg [2:0] frame_slot_word;
    reg frame_done=0;
    always @(posedge clk) begin
        frame_done<=0;
        de_d<=de;
        if(de && !de_d) lines<=lines+1;
        if(de_d && !de) begin
            if(rgb[12:0]!=0 || rgb[23:16]!=0) words_bad<=words_bad+1;
            if(word_seen && rgb[15:13]!=frame_word) words_bad<=words_bad+1;
            frame_word<=rgb[15:13];word_seen<=1;
        end
        if(!de && !(de_d && !de) && rgb!=0) words_bad<=words_bad+1;
        if(vs) begin
            frame_lines=lines;frame_bad=words_bad;frame_slot_word=frame_word;frame_done<=1;
            lines<=0;words_bad<=0;word_seen<=0;
        end
    end
    task automatic next_frame(output integer l,output reg [2:0] w);
        @(posedge clk); while(!frame_done) @(posedge clk);
        l=frame_lines;w=frame_slot_word;
        if(frame_bad!=0) begin $display("FAIL: malformed blanking words"); $finish; end
    endtask
    task automatic expect_frame(input integer l_exp,input [2:0] w_exp,input string what);
        integer l; reg [2:0] w;
        next_frame(l,w);
        if(l!=l_exp || w!=w_exp) begin
            $display("FAIL: %s: %0d lines slot %0d, expected %0d lines slot %0d",what,l,w,l_exp,w_exp);
            $finish;
        end
    endtask
    task automatic write(input [31:0] address,input [1:0] value);
        @(posedge host_clk);
        bridge_addr<=address;bridge_wr<=1;
        bridge_wr_data<=ENDIAN_LITTLE ? {6'd0,value,24'd0} : {30'd0,value};
        @(posedge host_clk); bridge_wr<=0;
    endtask
    task automatic read_expect(input [31:0] address,input [1:0] value);
        @(posedge host_clk); bridge_addr<=address;bridge_rd<=1;
        @(posedge host_clk); bridge_rd<=0;
        @(posedge host_clk);
        if(bridge_rdata!==(ENDIAN_LITTLE ? {6'd0,value,24'd0} : {30'd0,value})) begin
            $display("FAIL: readback %h = %h",address,bridge_rdata); $finish;
        end
    endtask
    integer l; reg [2:0] w;
    initial begin
        repeat(4) @(posedge clk); reset<=0;
        next_frame(l,w);
        expect_frame(160,0,"default native");
        // Stretch selected but handheld and docked-only: stays native.
        write(32'h1000002c,2); read_expect(32'h1000002c,2);
        expect_frame(160,0,"handheld docked-only");
        expect_frame(160,0,"handheld docked-only 2");
        // Docking applies it at a frame boundary.
        docked<=1;
        next_frame(l,w);
        expect_frame(160,2,"docked stretch");
        // Zoom: the slot word leads; the crop follows one frame later.
        write(32'h1000002c,3);
        next_frame(l,w);
        if(w!=3) expect_frame(160,3,"zoom request");
        expect_frame(136,3,"zoom cropped");
        if(!crop) begin $display("FAIL: crop flag"); $finish; end
        expect_frame(136,3,"zoom cropped 2");
        // Undocking: native word is sent first, then full height returns.
        docked<=0;
        next_frame(l,w);
        if(w!=0) next_frame(l,w);
        if(l!=136) begin $display("FAIL: crop released early"); $finish; end
        expect_frame(160,0,"undocked native");
        // Handheld aspect: 4:3 is slot 4, Fill slot 5, unused value 3 native.
        write(32'h10000030,1); read_expect(32'h10000030,1);
        next_frame(l,w); if(w!=4) expect_frame(160,4,"handheld 4:3");
        expect_frame(160,4,"handheld 4:3 steady");
        write(32'h10000030,3);
        next_frame(l,w); if(w!=0) expect_frame(160,0,"handheld unused value");
        write(32'h10000030,2);
        next_frame(l,w); if(w!=5) expect_frame(160,5,"handheld fill");
        expect_frame(160,5,"handheld fill steady");
        // Docking switches to the TV choice (zoom), undocking back to fill.
        docked<=1;
        next_frame(l,w); if(w!=3) expect_frame(160,3,"dock to zoom");
        expect_frame(136,3,"dock zoom cropped");
        docked<=0;
        next_frame(l,w); if(w!=5) next_frame(l,w);
        if(w!=5 || l!=136) begin $display("FAIL: undock to fill"); $finish; end
        expect_frame(160,5,"undock fill full height");
        $display("PASS: aspect slot, crop and dock gating (endian %0d)",ENDIAN_LITTLE);
        $finish;
    end
    initial begin #50000000; $display("FAIL: timeout"); $finish; end
endmodule
