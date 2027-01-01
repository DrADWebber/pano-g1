// Copyright (c) 2026 A D Webber
// SPDX-License-Identifier: Apache-2.0
//
// A tape for the ZX Spectrum. It reads blocks from the machine's memory and makes the signal that the Spectrum hears. The
// host writes them there, from a .tap or .tzx file. step_i is one T-state of the CPU.
//
// A block, with the low byte of each number first:
//    0 length of a pulse of the pilot tone      8 pulses of a 0      14 number of bytes, 3 bytes
//    2 number of such pulses                   10 pulses of a 1      17 bits in the last byte, or 0 at the end
//    4 length of the two pulses after it       12 silence, in ms     18 the bytes, highest bit first
// Two pulses for each bit. What has no length is left out.

module zx_tape (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        play_i,
  input  logic        rewind_i,        // works while the tape does not play

  input  logic        step_i,          // only when idle_o is 1
  output logic        idle_o,
  output logic        playing_o,
  output logic        ear_o,

  // Hold until ready, with the data in the same clock.
  output logic        mem_valid_o,
  output logic [19:0] mem_addr_o,
  input  logic        mem_ready_i,
  input  logic [7:0]  mem_rdata_i
);

  typedef enum logic [2:0] {StHead, StNext, StLength, StByte, StPulse, StEnd} state_e;
  typedef enum logic [2:0] {PhPilot, PhSync1, PhSync2, PhData, PhPause} phase_e;

  state_e      state_q;
  phase_e      phase_q;
  logic [19:0] at_q;
  logic [4:0]  head_q;
  logic [15:0] pilots_q, pause_q, left_q;
  logic [23:0] bytes_q;
  logic [3:0]  last_bits_q, bits_q;
  logic [7:0]  byte_q;
  logic        half_q, quiet_q, ear_q, play_q;

  // The lengths of the pulses: pilot, the two after it, 0 and 1
  logic [15:0] lengths [8];
  logic [2:0]  length_idx;
  logic [15:0] length;
  logic [7:0]  low_q;
  logic        length_we;

  assign length_we = (state_q == StHead) & mem_ready_i & head_q[0] & (head_q[4:1] < 4'd6);

  always_comb begin
    unique case (phase_q)
      PhPilot: length_idx = 3'd0;
      PhSync1: length_idx = 3'd2;
      PhSync2: length_idx = 3'd3;
      default: length_idx = byte_q[7] ? 3'd5 : 3'd4;
    endcase
    if (state_q == StHead) length_idx = head_q[3:1];
  end
  assign length = lengths[length_idx];
  always_ff @(posedge clk_i) begin
    if (length_we) lengths[length_idx] <= {mem_rdata_i, low_q};
  end

  assign mem_valid_o = play_q & (state_q inside {StHead, StByte});
  assign mem_addr_o  = at_q;
  assign idle_o      = ~play_q | (state_q inside {StPulse, StEnd});
  assign playing_o   = play_q & (state_q != StEnd);
  assign ear_o       = ear_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= StHead;
      phase_q     <= PhPilot;
      at_q        <= '0;
      head_q      <= '0;
      low_q       <= '0;
      pilots_q    <= '0;
      pause_q     <= '0;
      left_q      <= '0;
      bytes_q     <= '0;
      last_bits_q <= '0;
      bits_q      <= '0;
      byte_q      <= '0;
      half_q      <= 1'b0;
      quiet_q     <= 1'b0;
      ear_q       <= 1'b0;
      play_q      <= 1'b0;
    end else if (!play_q) begin
      play_q <= play_i;
      if (rewind_i) begin
        state_q <= StHead;
        at_q    <= '0;
        head_q  <= '0;
        ear_q   <= 1'b0;
      end
    end else begin
      // Not while it reads
      if (idle_o) play_q <= play_i;
      unique case (state_q)
        StHead: begin
          if (mem_ready_i) begin
            at_q   <= at_q + 20'd1;
            head_q <= head_q + 5'd1;
            low_q  <= mem_rdata_i;
            unique case (head_q)
              5'd3:  pilots_q       <= {mem_rdata_i, low_q};
              5'd13: pause_q        <= {mem_rdata_i, low_q};
              5'd14: bytes_q[7:0]   <= mem_rdata_i;
              5'd15: bytes_q[15:8]  <= mem_rdata_i;
              5'd16: bytes_q[23:16] <= mem_rdata_i;
              5'd17: begin
                last_bits_q <= mem_rdata_i[3:0];
                head_q      <= '0;
                bits_q      <= '0;
                half_q      <= 1'b0;
                quiet_q     <= 1'b0;
                phase_q     <= PhPilot;
                state_q     <= (mem_rdata_i[3:0] == '0) ? StEnd : StNext;
              end
              default: ;
            endcase
          end
        end

        // Which pulse is next?
        StNext: begin
          state_q <= StLength;
          unique case (phase_q)
            PhPilot: begin
              pilots_q <= pilots_q - 16'd1;
              if (pilots_q == '0) begin
                pilots_q <= '0;
                phase_q  <= PhSync1;
                state_q  <= StNext;
              end
            end
            PhData: begin
              if (!half_q && bits_q == '0) begin
                state_q <= StByte;
                if (bytes_q == '0) begin
                  phase_q <= PhPause;
                  state_q <= StNext;
                end
              end
            end
            PhPause: begin
              // The first millisecond ends the last pulse, and then the signal is low.
              left_q  <= 16'd3500;
              pause_q <= pause_q - 16'd1;
              quiet_q <= 1'b1;
              ear_q   <= ~quiet_q & ~ear_q;
              state_q <= StPulse;
              if (pause_q == '0) state_q <= StHead;
              if (pause_q == '0) ear_q <= ear_q;
            end
            default: ;
          endcase
        end
        StByte: begin
          if (mem_ready_i) begin
            at_q    <= at_q + 20'd1;
            byte_q  <= mem_rdata_i;
            bytes_q <= bytes_q - 24'd1;
            bits_q  <= (bytes_q == 24'd1) ? last_bits_q : 4'd8;
            state_q <= StLength;
          end
        end
        StLength: begin
          left_q  <= length;
          state_q <= StPulse;
          if (length == '0) state_q <= StNext;
          else ear_q <= ~ear_q;
          unique case (phase_q)
            PhSync1: phase_q <= PhSync2;
            PhSync2: phase_q <= PhData;
            PhData: begin
              half_q <= ~half_q;
              if (half_q) begin
                bits_q <= bits_q - 4'd1;
                byte_q <= {byte_q[6:0], 1'b0};
              end
            end
            default: ;
          endcase
        end
        StPulse: begin
          if (step_i && play_i) begin
            left_q <= left_q - 16'd1;
            if (left_q == 16'd1) state_q <= StNext;
          end
        end
        default: ;
      endcase
    end
  end

endmodule
