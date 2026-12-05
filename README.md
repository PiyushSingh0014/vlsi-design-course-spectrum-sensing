# Cooperative Wideband Spectrum Sensing (CWSS) — VLSI Design Project

Hardware architecture, FPGA prototyping, and ASIC synthesis implementation of a **Cooperative Wideband Spectrum Sensing (CWSS)** system developed as a VLSI Design course project.

## Repository Structure

```text
vlsi-design-course-spectrum-sensing/
├── ASIC/                     # ASIC synthesis scripts, constraints, and reports (cwss_m2_asic_top)
├── spectrum_sensing/         # Xilinx Vivado FPGA project (archt.xpr) and Verilog RTL sources
│   └── archt.srcs/
│       └── sources_1/new/    # Core RTL modules (twiddle, accumulator, ROM, RAM, display)
├── cwss_report.pdf           # Complete project report, architecture details, and results
└── .gitignore                # Excludes large generated EDA netlists (.g, .sdf) and logs
```

## Key Hardware Modules

The RTL implementation under `spectrum_sensing/archt.srcs/sources_1/new/` includes:

- **`nexys_cwss_top` / `cwss_m2_asic_top`** — Top-level wrappers for FPGA board integration and ASIC synthesis.
- **`twiddle_mod.v`** — Twiddle factor generation/modulation stage for spectral processing.
- **`vector_accumulator.v`** — Vector accumulation unit for energy/feature aggregation.
- **`von_mises_rom.v`** — Precomputed lookup table (ROM) for statistical/thresholding parameters.
- **`xilinx_simple_dual_port_2_clock_ram.v`** — Dual-port, dual-clock BRAM interface for buffering across clock domains.
- **`seven_segment_controller.v`** — On-board 7-segment display driver for real-time status readout on the Nexys FPGA.

## Design & Implementation Flow

### 1. FPGA Prototyping (Xilinx Vivado)
- **Project file:** `spectrum_sensing/archt.xpr`
- **Target Board:** Digilent Nexys (Artix-7 FPGA)
- Open `archt.xpr` in Vivado to run behavioral simulation, synthesis, implementation, and bitstream generation.

### 2. ASIC Synthesis (Cadence)
- **Top Module:** `cwss_m2_asic_top`
- **Directory:** `ASIC/asic/syn/`
- *Note:* Large generated post-synthesis netlists (`.g`, `.v`) and timing annotation files (`.sdf`) exceeding GitHub's file size limits are excluded via `.gitignore` and can be regenerated using the synthesis scripts.

## Results Summary

> Fill in the final metrics from [`cwss_report.pdf`](./cwss_report.pdf).

| Metric | FPGA (Nexys) | ASIC Synthesis |
| :--- | :---: | :---: |
| **Target Technology / Device** | Artix-7 (Nexys) | `[e.g., 45nm CMOS]` |
| **Clock Frequency** | `[MHz]` | `[MHz]` |
| **Resource Usage / Area** | `[LUTs / FFs / DSPs / BRAM]` | `[µm²]` |
| **Total Power** | `[mW]` | `[mW]` |

## Documentation

For the full mathematical background, block diagrams, timing analysis, and verification waveforms, see [`cwss_report.pdf`](./cwss_report.pdf).

## Author

**Piyush Singh**  
GitHub: [@PiyushSingh0014](https://github.com/PiyushSingh0014)
