`timescale 1ns/1ps
// Frame counter: start/restart/tick/hold/saturation rules in the guest clock,
// the crossing to the video clock, the menu setting, and exact overlay pixels
// (alone, stacked with the clock/playtime lines, every digit count, and the
// "R" prefix of the RNG advance count). gba_rng_counter_tb covers that count.
module gba_frame_counter_tb;
    reg cpu_clk=0,video_clk=0,host_clk=0;
    always #12.5 cpu_clk=~cpu_clk;   // 40 MHz guest execution clock
    always #40.7 video_clk=~video_clk; // 12.288 MHz video clock
    always #6.7 host_clk=~host_clk;  // 74.25 MHz bridge clock

    // ---------------------------------------------------------------- counter
    reg counter_reset=1,state_restore=0;
    reg [31:0] pc=0;
    reg [7:0] guest_line=0;
    wire [31:0] video_bcd;
    wire video_rng,counter_unlock;
    gba_frame_counter counter(.cpu_clk,.reset(counter_reset),.pc,.guest_line,.state_restore,
        .show_rng(1'b0),.rng_advance(1'b0),.rng_back(1'b0),.rng_seed(1'b0),.unlock(counter_unlock),
        .video_clk,.video_bcd,.video_rng);
    task cpu_cycles(input integer count);
        repeat(count)@(negedge cpu_clk);
    endtask
    // One guest frame: a line before VBlank, the VBlank start, and later lines.
    // Lines last `hold` clocks; real lines last at least 1232 clocks.
    task guest_frame(input integer hold);
        guest_line=8'd158;cpu_cycles(hold);
        guest_line=8'd159;cpu_cycles(hold);
        guest_line=8'd160;cpu_cycles(hold);
        guest_line=8'd227;cpu_cycles(hold);
    endtask
    task guest_frames(input integer count,hold);
        repeat(count)guest_frame(hold);
    endtask
    task enter_cartridge;
        pc=32'h08000000;cpu_cycles(2);pc=32'h080000c0;cpu_cycles(2);
    endtask
    // The count in its own clock, and the same value after the crossing.
    task expect_count(input [31:0] value,input string what);
        cpu_cycles(4);
        if(counter.count!==value)$fatal(1,"%s: count %h, expected %h",what,counter.count,value);
        repeat(12)@(negedge video_clk);
        if(video_bcd!==value || video_rng!==0)
            $fatal(1,"%s: video copy %h (RNG %0d), expected frames %h",what,video_bcd,video_rng,value);
        cpu_cycles(1); // later stimulus changes on guest clock edges again
    endtask
    task preset(input [31:0] value);
        @(negedge cpu_clk);counter.count=value;
    endtask
    task test_counter;
        cpu_cycles(4);counter_reset=0;
        guest_frames(3,3);
        expect_count(0,"BIOS logo frames before the entry point");
        enter_cartridge();
        expect_count(0,"entry point");
        guest_frames(5,3);
        expect_count(5,"one per VBlank start");
        // Reading the header as data never moves PC to the entry point.
        pc=32'h080000ac;guest_frames(2,2);
        expect_count(7,"fast guest lines");
        // Paused guest: the line counter stands still, so the count does too.
        guest_line=8'd100;cpu_cycles(2000);
        guest_line=8'd160;cpu_cycles(2000);
        guest_line=8'd159;cpu_cycles(2000);
        expect_count(7,"held during a pause");
        // A line that jumps to 160 without passing 159 is not a VBlank start.
        guest_line=8'd100;cpu_cycles(3);guest_line=8'd160;cpu_cycles(3);
        expect_count(7,"jump to line 160");
        guest_line=8'd159;cpu_cycles(3);guest_line=8'd160;cpu_cycles(3);
        expect_count(8,"159 to 160");
        // In-game soft reset: BIOS SoftReset jumps back to the entry point.
        guest_frames(4,3);enter_cartridge();
        expect_count(0,"SoftReset");
        guest_frames(3,3);
        expect_count(3,"count after SoftReset");
        // Memory load: any guest register write from the state machine.
        state_restore=1;cpu_cycles(1);state_restore=0;
        expect_count(0,"state restore");
        guest_frames(2,3);
        expect_count(2,"count after state restore");
        // Core reset: zero, and held there until the game starts again.
        counter_reset=1;cpu_cycles(3);counter_reset=0;
        guest_frames(3,3);
        expect_count(0,"core reset");
        // Sleep/wake: the core restarts and a Memory is restored, no entry point.
        state_restore=1;cpu_cycles(1);state_restore=0;guest_frames(4,3);
        expect_count(4,"wake from sleep");
        // Decimal carries and saturation.
        preset(32'h00000009);guest_frame(3);expect_count(32'h00000010,"carry into tens");
        preset(32'h00099999);guest_frame(3);expect_count(32'h00100000,"carry across five digits");
        preset(32'h09999999);guest_frame(3);expect_count(32'h10000000,"carry into the eighth digit");
        preset(32'h99999998);guest_frame(3);expect_count(32'h99999999,"maximum");
        guest_frames(3,3);expect_count(32'h99999999,"saturated");
        enter_cartridge();expect_count(0,"restart after saturation");
        // Every value 0..1000 in order checks each digit's carry chain.
        for(integer n=1;n<=1000;n=n+1)begin
            guest_frame(2);
            if(counter.count!==32'(((n/1000)%10)<<12 | ((n/100)%10)<<8 | ((n/10)%10)<<4 | n%10))
                $fatal(1,"BCD count %h after %0d frames",counter.count,n);
        end
        expect_count(32'h00001000,"1000 frames");
    endtask

    // ---------------------------------------------------------------- setting
    // The merged "Frame counter" list: its corner in the video clock, frames
    // or RNG advances in the execution clock, readback in both word orders.
    reg video_reset=1,bridge_wr=0,endian_little=0;
    reg [31:0] bridge_addr=0,bridge_wr_data=0;
    wire [31:0] bridge_rdata;
    wire [1:0] setting_corner;
    wire setting_rng;
    gba_frame_counter_setting #(.ADDRESS(32'h10000034)) setting(.host_clk,.bridge_wr,
        .bridge_endian_little(endian_little),.bridge_addr,.bridge_wr_data,.bridge_rdata,
        .video_clk,.video_reset,.corner(setting_corner),.cpu_clk,.show_rng(setting_rng));
    task bridge_write(input [31:0] addr,data);
        @(negedge host_clk);bridge_addr=addr;bridge_wr_data=data;bridge_wr=1;
        @(negedge host_clk);bridge_wr=0;
    endtask
    // `value` is the list value read back; corner and count follow from it.
    task expect_setting(input [2:0] value,input string what);
        reg [31:0] wire_value;
        reg [1:0] expected_corner;
        @(negedge host_clk);bridge_addr=32'h10000034;
        @(negedge host_clk);
        wire_value=endian_little ? {5'd0,value,24'd0} : {29'd0,value};
        if(bridge_rdata!==wire_value)$fatal(1,"%s: readback %h, expected %h",what,bridge_rdata,wire_value);
        expected_corner=value==0 ? 2'd0 : value[0] ? 2'd1 : 2'd2;
        repeat(8)@(negedge video_clk);
        if(setting_corner!==expected_corner)
            $fatal(1,"%s: video corner %0d, expected %0d",what,setting_corner,expected_corner);
        if(setting_rng!==(value>=3))$fatal(1,"%s: RNG choice %0d in the execution clock",what,setting_rng);
    endtask
    task test_setting;
        repeat(3)@(negedge video_clk);video_reset=0;
        expect_setting(0,"default off");
        bridge_write(32'h10000034,2);expect_setting(2,"frames, bottom right");
        bridge_write(32'h10000030,1);expect_setting(2,"other address ignored");
        bridge_write(32'h10000034,1);expect_setting(1,"frames, bottom left");
        bridge_write(32'h10000034,3);expect_setting(3,"RNG advances, bottom left");
        bridge_write(32'h10000034,4);expect_setting(4,"RNG advances, bottom right");
        bridge_write(32'h10000034,5);expect_setting(0,"out of range is off");
        bridge_write(32'h10000034,4);expect_setting(4,"RNG advances, bottom right again");
        bridge_write(32'h10000034,32'h00000103);expect_setting(0,"wide value is off");
        bridge_write(32'h10000034,32'h80000001);expect_setting(0,"top bit set is off");
        bridge_write(32'h10000034,0);expect_setting(0,"off");
        endian_little=1;
        bridge_write(32'h10000034,32'h02000000);expect_setting(2,"little-endian frames, bottom right");
        bridge_write(32'h10000034,32'h03000000);expect_setting(3,"little-endian RNG advances, bottom left");
        bridge_write(32'h10000034,32'h04000000);expect_setting(4,"little-endian RNG advances, bottom right");
        bridge_write(32'h10000034,32'h00000001);expect_setting(0,"little-endian wide value");
        bridge_write(32'h10000034,32'h06000000);expect_setting(0,"little-endian out of range");
        bridge_write(32'h10000034,32'h01000000);expect_setting(1,"little-endian frames, bottom left");
        bridge_write(32'h10000034,32'h03000000);expect_setting(3,"little-endian RNG advances again");
        // A video reset clears the corner's copy; the persisted host value
        // returns. The execution clock's copy has no reset to lose.
        @(negedge video_clk);video_reset=1;@(negedge video_clk);
        if(setting_corner!==0)$fatal(1,"Video reset kept the corner");
        video_reset=0;expect_setting(3,"after video reset");
        endian_little=0;
        bridge_write(32'h10000034,0);expect_setting(0,"off again");
    endtask

    // ---------------------------------------------------------------- overlay
    reg reset=1;
    reg [23:0] rgb_in=24'h28486c;
    reg de_in=0,skip_in=0,hs_in=0,vs_in=0,short_frame=0;
    reg [2:0] show=0,corner=0;
    reg wall_valid=1;
    reg [15:0] wall_hhmm=16'h1234;
    reg [27:0] session_hhmm=28'h0000102,total_hhmm=28'h1230345;
    reg [1:0] frame_corner=0;
    reg [31:0] frame_bcd=0;
    reg frame_rng=0,rng_mode=0; // rng_mode: the count drawn is RNG advances
    wire [23:0] rgb;
    wire de,skip,hs,vs;
    gba_playtime_overlay #(.LOADING(0)) overlay(.clk(video_clk),.reset,.rgb_in,.de_in,.skip_in,.hs_in,.vs_in,
        .short_frame,.show,.corner,.wall_valid,.wall_hhmm,.session_hhmm,.total_hhmm,.frame_corner,.frame_bcd,
        .frame_rng,.loading(1'b0),.load_failed(1'b0),.load_missing(1'b0),.load_progress(8'd0),.rgb,.de,.skip,.hs,.vs);
    reg [23:0] expected=24'h28486c;
    integer frame_count=0,frame_pixels=0;
    integer preview_file=0;
    string preview_path;
    function automatic [14:0] glyph(input byte character);
        case(character)
            "0":glyph=15'b111_101_101_101_111;
            "1":glyph=15'b010_110_010_010_111;
            "2":glyph=15'b111_001_111_100_111;
            "3":glyph=15'b111_001_111_001_111;
            "4":glyph=15'b101_101_111_001_001;
            "5":glyph=15'b111_100_111_001_111;
            "6":glyph=15'b111_100_111_101_111;
            "7":glyph=15'b111_001_010_010_010;
            "8":glyph=15'b111_101_111_101_111;
            "9":glyph=15'b111_101_111_001_111;
            ":":glyph=15'b000_010_000_010_000;
            "C":glyph=15'b111_100_100_100_111;
            "T":glyph=15'b111_010_010_010_010;
            "d":glyph=15'b001_001_111_101_111;
            "h":glyph=15'b100_100_111_101_101;
            "m":glyph=15'b000_000_111_111_101;
            "F":glyph=15'b111_100_110_100_100;
            "R":glyph=15'b110_101_110_101_101;
            default:glyph=0;
        endcase
    endfunction
    // Independent oracle: lay out each text line from the rules in the docs.
    function automatic string frame_text(input [31:0] bcd,input bit rng);
        string text;
        integer digit;
        begin
            text=rng ? "R" : "F";digit=7;
            while(digit>0 && bcd[digit*4+:4]==0)digit=digit-1;
            for(;digit>=0;digit=digit-1)text={text,$sformatf("%0d",bcd[digit*4+:4])};
            frame_text=text;
        end
    endfunction
    // Glyph pixel at (lx,ly) of a text line: 0 none, 1 black edge, 2 white ink.
    function automatic integer text_pixel(input string text,input integer lx,ly);
        reg [14:0] bitmap;
        integer px;
        begin
            text_pixel=0;
            if(lx>=0 && lx<text.len()*5 && ly>=0 && ly<7)begin
                bitmap=glyph(text[lx/5]);px=lx%5;
                for(integer gy=0;gy<5;gy=gy+1)
                    for(integer gx=0;gx<3;gx=gx+1)
                        if(bitmap[14-gy*3-gx])begin
                            if(px==gx+1 && ly==gy+1)text_pixel=2;
                            else if(px>=gx && px<=gx+2 && ly>=gy && ly<=gy+2 && text_pixel==0)text_pixel=1;
                        end
            end
        end
    endfunction
    function automatic [23:0] pixel(input integer x,y,pos,flags,fpos,input [31:0] bcd,input integer short);
        integer count,slot,bottom,ox,oy,ink,box_hits,frame_ink;
        string text,line;
        begin
            ink=0;box_hits=0;count=0;slot=0;bottom=short ? 134 : 158;
            for(integer n=0;n<3;n=n+1)if(flags & (1<<n))count=count+1;
            oy=(pos==2 || pos==3 || pos==5) ? bottom-count*8 : 2;
            for(integer n=0;n<3;n=n+1)if(flags & (1<<n))begin
                line=n==0 ? "12:34" : n==1 ? "C01h 02m" : "T123d 03h 45m";
                ox=pos>=4 ? (240-line.len()*5)/2 : (pos&1) ? 238-line.len()*5 : 2;
                if(x-ox>=0 && x-ox<line.len()*5 && y-oy-slot*8>=0 && y-oy-slot*8<7)box_hits=box_hits+1;
                if(text_pixel(line,x-ox,y-oy-slot*8)>ink)ink=text_pixel(line,x-ox,y-oy-slot*8);
                slot=slot+1;
            end
            if(fpos==1 || fpos==2)begin
                text=frame_text(bcd,rng_mode);
                ox=fpos==2 ? 238-text.len()*5 : 2;
                // Same corner: the frame counter sits directly above the lines.
                oy=bottom-8-(((fpos==1 && pos==2) || (fpos==2 && pos==3)) ? count*8 : 0);
                if(x-ox>=0 && x-ox<text.len()*5 && y-oy>=0 && y-oy<7)box_hits=box_hits+1;
                frame_ink=text_pixel(text,x-ox,y-oy);
                if(frame_ink>ink)ink=frame_ink;
                if(x-ox>=0 && x-ox<text.len()*5 && y-oy>=0 && y-oy<7)frame_pixels=frame_pixels+1;
            end
            if(box_hits>1)$fatal(1,"Text boxes overlap at x=%0d y=%0d",x,y);
            pixel=ink==2 ? 24'hffffff : ink==1 ? 24'd0 : rgb_in;
        end
    endfunction
    task tick;
        @(posedge video_clk);#1;
        if(reset)begin
            if({rgb,de,skip,hs,vs}!==0)$fatal(1,"Reset output mismatch");
        end else begin
            if({de,skip,hs,vs}!=={de_in,skip_in,hs_in,vs_in})$fatal(1,"Changed APF control latency");
            if(rgb!==expected)$fatal(1,"Pixel mismatch frame=%0d x=%0d y=%0d got=%h expected=%h",
                frame_count,overlay.x,overlay.y,rgb,expected);
        end
        @(negedge video_clk);
    endtask
    task frame(input integer fpos,input [31:0] bcd,input integer pos,flags,short,input string preview="");
        frame_corner=2'(fpos);frame_bcd=bcd;frame_rng=rng_mode;corner=3'(pos);show=3'(flags);short_frame=1'(short);
        expected=rgb_in;vs_in=1;tick();vs_in=0;tick();
        if(preview!="" && $value$plusargs("preview_dir=%s",preview_path))begin
            preview_file=$fopen({preview_path,"/",preview,".ppm"},"wb");
            if(!preview_file)$fatal(1,"Cannot create preview");
            $fwrite(preview_file,"P6\n240 160\n255\n");
        end
        for(integer yy=0;yy<160;yy=yy+1)begin
            expected=rgb_in;hs_in=1;tick();hs_in=0;tick();
            for(integer xx=0;xx<240;xx=xx+1)begin
                de_in=1;expected=pixel(xx,yy,pos,flags,fpos,bcd,short);
                if((xx+yy)%7==0)begin skip_in=1;tick();tick();skip_in=0;end
                tick();
                if(preview_file)$fwrite(preview_file,"%c%c%c",rgb[23:16],rgb[15:8],rgb[7:0]);
                // Settings and digits must stay frozen until the next VS.
                if(xx==120 && yy==80)begin
                    frame_corner=2'(fpos+1);frame_bcd=~bcd;frame_rng=!rng_mode;corner=3'((pos+1)%6);show=~3'(flags);
                end
            end
            expected=rgb_in;de_in=0;tick();tick();
        end
        if(preview_file)begin $fclose(preview_file);preview_file=0;end
        frame_count=frame_count+1;
    endtask
    task test_overlay;
        integer pixels_before;
        repeat(2)tick();reset=0;tick();
        pixels_before=frame_pixels;
        frame(1,32'h00000000,0,0,0,"left_zero");
        if(frame_pixels==pixels_before)$fatal(1,"Frame counter was not drawn");
        frame(2,32'h00000007,0,0,0);
        frame(1,32'h00000042,2,0,0); // shared corner without lines: bottom line
        frame(1,32'h01234567,2,7,0,"left_stacked");
        frame(2,32'h99999999,3,7,0,"right_stacked_max");
        frame(2,32'h10000000,3,1,0);
        frame(2,32'h00000300,3,4,0);
        frame(1,32'h00012345,3,7,0,"left_other_corner");
        frame(2,32'h00000100,5,7,0,"right_with_centre");
        frame(2,32'h00000100,0,7,0);
        frame(1,32'h00099999,2,6,1,"left_stacked_zoom");
        frame(2,32'h00000890,3,3,1);
        // Every digit count from one to eight in both corners.
        for(integer digits=1;digits<=8;digits=digits+1)begin
            frame(1,32'h12345678>>((8-digits)*4),2,1,0);
            frame(2,32'h98765432>>((8-digits)*4),3,2,0);
        end
        // The RNG advance count: "R" instead of "F", same layout.
        rng_mode=1;
        frame(1,32'h00000000,0,0,0,"left_rng_zero");
        frame(2,32'h00004988,3,7,0,"right_rng_stacked");
        frame(1,32'h99999999,2,7,1);
        frame(2,32'h00000001,0,0,0);
        rng_mode=0;
        frame(2,32'h00004978,3,7,0); // and back to frames
        pixels_before=frame_pixels;
        frame(0,32'h12345678,2,7,0);
        frame(3,32'h12345678,3,7,0);
        if(frame_pixels!=pixels_before)$fatal(1,"Frame counter drawn while off");
        reset=1;tick();reset=0;tick();
        frame(2,32'h00000005,3,7,0);
    endtask

    initial begin
        fork
            test_counter();
            test_setting();
            test_overlay();
        join
        $display("PASS: frame counter start/restart/tick/hold/saturation, crossing, setting and %0d exact overlay frames",frame_count);
        $finish;
    end
    initial begin #400000000;$fatal(1,"Frame counter timeout");end
endmodule
