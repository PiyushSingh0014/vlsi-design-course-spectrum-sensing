# Cooperative Wideband Spectrum Sensing (CWSS / CoMPASS) — Sub-Nyquist Sparse FFT

Hardware architecture, FPGA deployment (Xilinx ZCU104), and 45 nm ASIC implementation of a **Cooperative Wideband Spectrum Sensing (CWSS)** system based on a **Sub-Nyquist Sparse Fast Fourier Transform (sFFT)**.

Developed as a **VLSI Design** course project at the **Indian Institute of Information Technology, Design and Manufacturing (IIITDM), Kurnool**.

> **Reference Paper:** A. López-Parrado and J. Velasco-Medina, *"Cooperative wideband spectrum sensing based on sub-Nyquist sparse fast Fourier transform,"* IEEE Transactions on Circuits and Systems II: Express Briefs, vol. 63, no. 1, pp. 39–43, Jan. 2016.

---

## Overview

Traditional wideband spectrum sensing requires high-speed, power-hungry Nyquist-rate ADCs. This project implements a fully pipelined, fixed-point **CoMPASS** cooperative sensing architecture that combines:

- **Multi-Coset Sub-Nyquist Sampling (MCS):** 13 parallel coset branches per node without random sampling or complex analog sorting front-ends.
- **Relatively Prime Subsampling Rates:** Two cooperating nodes ($M = 2$) with $L_0 = 21$ and $L_1 = 23$ to suppress aliasing collisions.
- **Directional-Statistics Frequency Location:** Phase-difference circular mean across consecutive cosets with circular-variance thresholding to reject colliding bins.
- **Cooperative Median Fusion:** Reporting-channel frequency union and Batcher-based median estimation across nodes to reconstruct the wideband Power Spectral Density (PSD).

---

## Repository Structure

```text
vlsi-design-course-spectrum-sensing/
├── ASIC/                     # 45 nm GPDK045 ASIC flow (Cadence Genus synthesis & Innovus P&R)
├── spectrum_sensing/         # Xilinx Vivado 2025.2 FPGA project (archt.xpr) and Verilog RTL
│   └── archt.srcs/
│       └── sources_1/new/    # Core RTL modules (FFT, CORDIC, PSD, FIFO, fusion, wrappers)
├── cwss_report.pdf           # Full technical report (algorithm, architecture, FPGA/ILA & ASIC results)
└── .gitignore                # Excludes large generated synthesis netlists (.g, .sdf) and EDA logs
```

*Note: Post-synthesis gate-level netlists (`.g`, `.v`) and timing annotation files (`.sdf`) exceeding GitHub's 100 MB limit are excluded via `.gitignore` and can be regenerated using the Cadence scripts in `ASIC/`.*

---

## Hardware Architecture (CoMPASS Datapath)

The implemented RTL datapath consists of six core hardware blocks:

1. **8192-Point $R2^2\text{SDF}$ FFT Block**
   - Processes 8-bit $I/Q$ samples over a 21-bit internal datapath.
   - Built from a radix-2 butterfly (`bf2i`) extending a 6-stage 4096-point radix-$2^2$ SDF core with feedback delay lines (2048/1024 down to 2/1).
   - Generates 17-bit `Q1.16` twiddle factors on the fly using a 16-stage CORDIC and a 16-entry $\arctan(2^{-i})$ ROM.
2. **CORDIC Phase Engine**
   - Vectoring-mode CORDIC with pre-rotation and 16 pipelined stages (23-bit $X/Y$, 16-bit $Z$) producing a 16-bit binary angle (`phase_out`) per FFT bin.
3. **PSD-Energy Unit**
   - Computes 24-bit $|Y_k|^2$ (`energy_out`) using $21 \times 21$ signed squarers (DSP48E2 + fabric partial product), 43-bit accumulation, 6-bit truncation, and saturation at `24'hFFFFFF`.
4. **Multi-Lag FIFO Buffer**
   - Three parallel $8192 \times 16$-bit RAMs (`L1`, `L2`, `L3`) performing cascade write-back and simultaneous 3-lag phase-difference subtraction (`phase_diff_L1/L2/L3`).
5. **Lag-Sum Adder Tree**
   - Zero-extends the 16-bit lag vector magnitudes ($|V_1|, |V_2|, |V_3|$) and combines them into an 18-bit unsigned magnitude.
6. **Cooperative Median Estimator**
   - Fusion FSM walking the union of Node 1 ($L_m = 21$) and Node 2 ($L_m = 23$) frequency lists (`MATCH_TOL = 24`), reading aliased bins from dual-port PSD RAMs, and computing the 24-bit recovered PSD (`med_out`) via `median_unit_batcher`.

---

## Verification

- **Behavioral Simulation (Vivado 2025.2 — `tb_cwss_m2_system`):**
  - Streams all 13 cosets simultaneously to both nodes and flushes the CRT pipeline (`2,066,145 ns` total simulation time).
  - Verified final CRT detections: Base bins `4144`, `2756`, `1516` mapping to Wideband CRT bins `12336` (PSD `768`), `10948` (PSD `681`), and `42476` (PSD `707`).
- **In-Hardware FPGA Verification (Vivado ILA — `hw_ila_1`):**
  - Deployed on a **Xilinx ZCU104** (Zynq UltraScale+ `XCZU7EV-2`) and verified over an 8192-sample ILA capture window triggered on `fusion_done == 1`, probing `coop_freq[15:0]`, `coop_agree`, `coop_pu_present`, `coop_valid`, and `fusion_done`.

---

## Implementation Results (FPGA vs. 45 nm ASIC)

| Metric | ZCU104 (FPGA) | 45 nm (ASIC) |
| :--- | :---: | :---: |
| **Target Technology / Device** | XCZU7EV-2 (Vivado 2025.2) | GPDK045, 10 ML (Genus + Innovus) |
| **LUTs / Standard Cells** | 17,919 LUTs | 265,265 cells |
| **Flip-Flops (FF)** | 16,469 | — |
| **DSP Slices** | 42 | — |
| **On-Chip Memory** | 4.35 Mbit | 3.48 Mbit |
| **Area** | — | 5.086 / 4.907 mm² |
| **Max Clock Frequency ($f_{\max}$)** | 307.6 MHz | 301.4 MHz |
| **Sensing Period** | 373.1 µs | 380.7 µs |
| **Sensed Bandwidth** | 6.46 GHz | 6.33 GHz |
| **Power / Energy** | 1.877 W (dynamic) | 67.6 mW (25.7 µJ / sensing run) |
| **N1, N3, N4 Overhead** | 716 LUTs, 0 DSP | 4.4% of cell area |
| **Signoff / Checks** | Timing met, ILA verified | DRC & LVS clean |

---

## Documentation

See [`cwss_report.pdf`](./cwss_report.pdf) for the complete mathematical formulation, detailed block diagrams, ADC word-length sweeps, Vivado simulation/ILA captures, and the 45 nm ASIC die layout.

---

## Contributors

- **Piyush Singh** (`524ec0014`) — [@PiyushSingh0014](https://github.com/PiyushSingh0014)
- **Aryan Anand** (`524ec0007`)

**Course:** VLSI Design, IIITDM Kurnool  
**Advisor:** Prof. Dr. P. Ranga Babu
