`timescale 1ns / 1ps

module tb_cwss_m2_system;
    parameter N = 8192;
    parameter COSETS = 13;
    parameter TOTAL_SAMPLES = N * COSETS;

    reg clk; reg rst_n; reg en;
    reg [7:0] din_r;
    reg [7:0] din_i;

    // FINAL COOPERATIVE SYSTEM OUTPUT WIRES
    wire final_pu_present;
    wire [12:0] final_fk_out;
    wire [23:0] final_psd_out;
    wire system_early_stop;

    // Read directly from the frozen Frame 5 Snapshot Memory
    wire [19:0] crt_wideband_out = dut.node_1.crt_memory_buffer[final_fk_out];

    reg [15:0] input_mem [0:TOTAL_SAMPLES-1];
    integer final_file_out;
    integer i, coset, abs_idx;

    // ---------------------------------------------------------
    // INSTANTIATE THE M=2 COOPERATIVE TOP MODULE
    // ---------------------------------------------------------
    cwss_m2_system_top #(
        .DATA_RES(8),
        .CWSS_NB(24)
    ) dut (
        .sys_clk(clk),
        .sys_nrst(rst_n),
        .sys_en(en),
        .din_r_1(din_r),
        .din_i_1(din_i),
        .din_r_2(din_r),
        .din_i_2(din_i),

        .coop_pu_present(final_pu_present),
        .coop_fk_out(final_fk_out),
        .coop_psd_out(final_psd_out),
        .coop_early_stop(system_early_stop)
    );

    always #5 clk = ~clk;

    initial begin
        clk = 0; rst_n = 0; en = 0; din_r = 0; din_i = 0;

        $readmemh("D:/internship/codes/cwss_data.hex", input_mem);

        final_file_out = $fopen("D:/internship/codes/final_system_output.txt", "w");

        #200; rst_n = 1;
        #1000; en = 1;

        begin : STREAM_BLOCK
            for (coset = 0; coset < COSETS; coset = coset + 1) begin

                $display("Streaming Coset %d to BOTH nodes simultaneously...", coset);

                for (i = 0; i < N; i = i + 1) begin

                    // THE SMART ADC EMULATOR: Instant Hardware Interrupt Check
                    if (system_early_stop) begin
                        $display("================================================================");
                        $display("[POWER SAVE] High SNR Confirmed! Halting ADC at coset %d, sample %d.", coset, i);
                        $display("System entering deep sleep to save power.");
                        $display("================================================================");
                        disable STREAM_BLOCK;
                    end

                    abs_idx = (coset * N) + i;
                    din_r = input_mem[abs_idx][15:8];
                    din_i = input_mem[abs_idx][7:0];
                    @(negedge clk);
                end
            end
        end // STREAM_BLOCK

        $display("All cosets streamed. Waiting for CRT pipeline to flush...");
        din_r = 0; din_i = 0;

        // Massive pipeline flush guarantees safe extraction of all signals
        repeat(100000) @(posedge clk);

        $fclose(final_file_out);
        $display("Simulation Complete.");
        $stop;
    end

    // ---------------------------------------------------------
    // EVENT-DRIVEN CAPTURE BLOCK (UPGRADED FOR CLEAN LOGGING)
    // ---------------------------------------------------------
    integer final_count = 0;
    reg [12:0] last_logged_bin = 13'h1FFF; // Memory to prevent back-to-back duplicates

    always @(posedge clk) begin
        // GATE: Capture during the final coset stream, flush phase, or early stop
        if (rst_n && final_pu_present && final_fk_out != 0 && ((coset >= COSETS - 1) || system_early_stop)) begin

            // FILTER: Ensure we only log the peak once, ignoring trailing pulse duplicates
            if (final_fk_out != last_logged_bin) begin

                // Write cleanly to the text file for MATLAB
                $fdisplay(final_file_out, "%d %d %d %d", final_pu_present, final_fk_out, final_psd_out, crt_wideband_out);

                // Print cleanly to the TCL console
                $display("--> [CRT RADAR] FINAL DETECTION | Base Bin: %4d | WIDEBAND CRT: %5d | PSD: %d",
                          final_fk_out, crt_wideband_out, final_psd_out);

                // Update memory to block duplicates
                last_logged_bin = final_fk_out;
                final_count = final_count + 1;
            end
        end
    end

endmodule