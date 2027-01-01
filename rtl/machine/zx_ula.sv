// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// The picture of the ZX Spectrum: where the beam is, 320x240 pixels of it, the interrupt, and when the CPU has to wait
// for its memory. step_i lets it run for one T-state of the CPU, which is two pixels.
//
// It reads the memory in the same T-state as the original. So programs that change colours in time with the beam look
// right.

module zx_ula (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        big_i,          // a Spectrum 128

  input  logic        step_i,         // only when idle_o is 1
  output logic        idle_o,         // it does not use the memory, and may do the next step
  output logic        wait_o,         // an access to its memory would have to wait now
  output logic        irq_o,
  output logic [7:0]  bus_o,          // what it read in the last T-state, or 0xFF
  input  logic [2:0]  border_i,

  // Hold until ready, with the data in the same clock. The address is from the start of the picture's 6,912 bytes.
  output logic        mem_valid_o,
  output logic [12:0] mem_addr_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i,

  output logic        pix_valid_o,
  output logic [7:0]  pix_y_o,
  output logic [8:0]  pix_x_o,        // 0 to 319
  output logic [11:0] pix_rgb_o,
  input  logic        pix_ready_i,
  output logic        frame_o
);

  // Rows and T-states from the first pixel that is shown: 24 rows of border, then the picture, also with 16 T-states of
  // border before it. The CPU's interrupt comes at row 272, T-state 16.
  logic [8:0] row_q, row_last;
  logic [7:0] beam_q, beam_last, place;
  logic [4:0] frame_q;
  logic       in_rows, in_paper, in_border, fetches;

  assign row_last  = big_i ? 9'd310 : 9'd311;
  assign beam_last = big_i ? 8'd227 : 8'd223;
  assign in_rows   = (row_q >= 9'd24) & (row_q < 9'd216);
  assign in_border = (row_q < 9'd240) & (beam_q < 8'd160) &
                     ~(in_rows & (beam_q >= 8'd16) & (beam_q < 8'd144));

  // The chip looks at its memory a little before the pixels. Of 8 T-states, it reads in four, for 16 pixels, and lets
  // the CPU in for two.
  assign place    = beam_q - (big_i ? 8'd13 : 8'd15);
  assign in_paper = in_rows & ~place[7];
  assign wait_o   = in_paper & (place[2:1] != 2'd3);
  assign fetches  = in_paper & (place[2:0] >= 3'd3) & (place[2:0] != 3'd7);
  assign irq_o    = (row_q == 9'd272) & (beam_q >= 8'd16) & (beam_q < (big_i ? 8'd52 : 8'd48));

  typedef enum logic [1:0] {StIdle, StFetch, StDraw} state_e;
  state_e     state_q;
  logic       colours_q;              // it reads colours, and not pixels
  logic [4:0] column_q;
  logic [7:0] line, bits_q, colours_byte_q;

  assign line        = 8'(row_q - 9'd24);
  assign mem_valid_o = (state_q == StFetch);
  assign mem_addr_o  = colours_q ? {3'b110, line[7:3], column_q} :
                                   {line[7:6], line[2:0], line[5:3], column_q};

  // Pixels on their way out: 8 of the picture, or 2 of the border
  logic [7:0] shift_q;
  logic [3:0] left_q, ink_q, paper_q, shown;
  logic       flash, take;
  logic [7:0] y_q;
  logic [8:0] x_q;
  assign flash  = colours_byte_q[7] & frame_q[4];
  assign take   = (left_q != '0) & (~pix_valid_o | pix_ready_i);
  assign shown  = shift_q[7] ? ink_q : paper_q;
  assign idle_o = (state_q == StIdle) & (~in_border | (left_q == '0));

  // 3 bright, 2 green, 1 red, 0 blue
  function automatic logic [11:0] colour(logic [3:0] i);
    logic [3:0] on;
    on = i[3] ? 4'hF : 4'hD;
    return {on & {4{i[1]}}, on & {4{i[2]}}, on & {4{i[0]}}};
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q        <= StIdle;
      row_q          <= 9'd272;
      beam_q         <= 8'd16;
      frame_q        <= '0;
      frame_o        <= 1'b0;
      colours_q      <= 1'b0;
      column_q       <= '0;
      bits_q         <= '0;
      colours_byte_q <= '0;
      bus_o          <= '1;
      shift_q        <= '0;
      left_q         <= '0;
      ink_q          <= '0;
      paper_q        <= '0;
      pix_valid_o    <= 1'b0;
      pix_y_o        <= '0;
      pix_x_o        <= '0;
      x_q            <= '0;
      y_q            <= '0;
      pix_rgb_o      <= '0;
    end else begin
      frame_o <= 1'b0;

      if (pix_ready_i) pix_valid_o <= 1'b0;
      if (take) begin
        pix_valid_o <= 1'b1;
        pix_x_o     <= x_q;
        pix_y_o     <= y_q;
        x_q         <= x_q + 9'd1;
        pix_rgb_o   <= colour(shown);
        shift_q     <= {shift_q[6:0], 1'b0};
        left_q      <= left_q - 4'd1;
      end

      if (step_i) begin
        bus_o     <= '1;
        colours_q <= ~place[0];
        column_q  <= {place[6:3], place[2:0] >= 3'd5};
        if (fetches) state_q <= StFetch;
        if (in_border) begin
          ink_q   <= {1'b0, border_i};
          paper_q <= {1'b0, border_i};
          left_q  <= 4'd2;
        end
        // A row begins with its border. The pixels then follow without a gap.
        if (beam_q == '0 && row_q < 9'd240) begin
          x_q <= '0;
          y_q <= row_q[7:0];
        end
        beam_q <= beam_q + 8'd1;
        if (beam_q == beam_last) begin
          beam_q <= '0;
          row_q  <= (row_q == row_last) ? '0 : row_q + 9'd1;
        end
        if (row_q == 9'd272 && beam_q == 8'd15) begin
          frame_q <= frame_q + 5'd1;
          frame_o <= 1'b1;
        end
      end

      unique case (state_q)
        StFetch: begin
          if (mem_ready_i) begin
            bus_o   <= mem_rdata_i;
            state_q <= StIdle;
            if (colours_q) begin
              colours_byte_q <= mem_rdata_i;
              state_q        <= StDraw;
            end else begin
              bits_q <= mem_rdata_i;
            end
          end
        end
        StDraw: begin
          if (left_q == '0) begin
            shift_q <= bits_q ^ {8{flash}};
            ink_q   <= {colours_byte_q[6], colours_byte_q[2:0]};
            paper_q <= colours_byte_q[6:3];
            left_q  <= 4'd8;
            state_q <= StIdle;
          end
        end
        default: ;
      endcase
    end
  end

endmodule
