# msdata_parser — High-Speed MATLAB `.mzXML` & `.mzML` Parser

**`parse_msdata`** is a high-speed, zero-dependency LC-MS and LC-MS/MS raw file parser for MATLAB supporting both **`.mzXML`** and **`.mzML`** formats. Powered by a self-contained **C MEX engine** (`mex_parse_msdata.c` + amalgamated `miniz` zlib), it parses 100–150 MB raw files in **~0.3–0.6 seconds** (**70–80× faster** than legacy Java/DOM XML parsers) while remaining **100% Java-free and forward-compatible with MATLAB R2026a+**.

---

## Key Features

- **70–80× Faster Single-File Parsing**: Contiguous memory I/O (`fread`), zero-DOM C pointer scanning, fast Base64 decoding, and embedded `miniz` decompression.
- **Universal Format Support**: Reads both `.mzXML` and `.mzML` (32-bit & 64-bit precision, big- & little-endian byte order, `zlib`-compressed & uncompressed peak arrays).
- **Early MS2 Collision Energy Filtering**: Skips non-target MS2 scans *before* Base64 decoding and `zlib` inflation when a collision energy filter is specified.
- **100% Java-Free & Toolbox-Free**: No Bioinformatics Toolbox (`mzxmlread`) and no Java StAX dependencies—fully ready for MATLAB R2026a and beyond.
- **Cross-Platform & Portable**: Runs out-of-the-box on **Windows x64** (`.mexw64` included), **macOS Apple Silicon M1–M4** (`.mexmaca64` built automatically via GitHub Actions), **Intel macOS** (`.mexmaci64`), and **Linux** (`.mexa64`), with an automatic pure-MATLAB fallback if no MEX binary is present.

---

## Installation & Setup

Add the repository folder to your MATLAB path:
```matlab
addpath('/path/to/msdata_parser');
```

### Windows (x64)
Pre-compiled mex_parse_msdata.mexw64 is included directly in the repository (zero external DLL dependencies).
Minimal 2-file copy: parse_msdata.m + mex_parse_msdata.mexw64.

### macOS (Apple Silicon M1 / M2 / M3 / M4)
macOS (Apple Silicon M1 / M2 / M3 / M4) — Ready Out of the Box
Pre-compiled mex_parse_msdata.mexmaca64 is included directly in the repository (zero external .dylib dependencies).
Minimal 2-file copy: parse_msdata.m + mex_parse_msdata.mexmaca64.

### Linux / Intel Mac (or Rebuilding from Source)
Ensure a C compiler is configured in MATLAB (`gcc` on Linux, Xcode Command Line Tools on macOS, or MinGW-w64 Add-On on Windows) and run:
```matlab
compile_mex
```

---

## Usage Examples

```matlab
% 1. Parse a single .mzXML or .mzML file (MS1 + all MS2 scans)
[M, M1, scan] = parse_msdata('sample.mzML');

% 2. Filter MS2 scans by Collision Energy (e.g., 30 eV, or [20, 40] eV)
[M, M1, scan] = parse_msdata('sample.mzML', 30);
[M, M1, scan] = parse_msdata('sample.mzML', 'collisionEnergy', [20, 40]);

% 3. Interactive GUI file picker (supports single or multi-file selection)
[M, M1, scan] = parse_msdata();
[M, M1, scan] = parse_msdata(20);  % GUI picker + 20 eV MS2 filter

% 4. Fast multi-file batch loop into a single MS1 struct array
M1_cell = cell(1, numel(fileList));
for i = 1:numel(fileList)
    [~, M1_cell{i}] = parse_msdata(fileList{i});
end
M_batch = [M1_cell{:}];
```

---

## Output Data Structures

### 1. `M` (`1 × G struct`) — Grouped MS1 + MS2 Structure
- **`M(1)`**: Always contains full-scan **MS1** spectra (`.precursor = 0`, `.collisionEnergy = 0`).
- **`M(2:end)`**: Contains **MS2** scans grouped by targeted precursor `m/z` (`±0.005 Da`).

| Field | Type | Description |
| :--- | :--- | :--- |
| `.filename` | `char` | Source raw filename (e.g., `'sample.mzML'`). |
| `.data` | `cell [numScans × 3]` | `{rt, mz, intensity}` per scan (`rt` in minutes; `mz` and `intensity` as `[numPeaks × 1 double]` vectors). |
| `.rt` | `double [numScans × 1]` | Column vector of scan retention times in minutes. |
| `.precursor` | `double` | `0` for `M(1)` (MS1); target precursor `m/z` for `M(2:end)` (MS2). |
| `.collisionEnergy` | `double` | `0` for `M(1)` (MS1); collision energy (eV) for `M(2:end)` (MS2). |

### 2. `M1` (`struct`) — MS1 Full-Scan Structure
Equivalent to `M(1)`, containing only MS1 full-scan data.

### 3. `scan` (`numScans × 1 struct`) — Chronological Scan Array
Per-scan metadata and centroid/profile arrays in acquisition order:
- `.scanNum`, `.msLevel`, `.rt` (min), `.collisionEnergy` (eV), `.precursorMz`, `.scanType` (`'Full'` / `'MS2'`), `.ionMode` (`'+'` / `'-'`), `.scanEvent`, `.mz` (`[P × 1 double]`), `.intensity` (`[P × 1 double]`).

---

## Repository Files

| File | Description |
| :--- | :--- |
| `parse_msdata.m` | Main MATLAB entry point (dispatches to C MEX engine with pure-MATLAB fallback). |
| `mex_parse_msdata.c` | Cross-platform C MEX parser for `.mzXML` and `.mzML`. |
| `mex_parse_msdata.mexw64` | Pre-compiled 64-bit Windows MEX binary. |
| `compile_mex.m` | One-command MEX build helper for Windows, macOS, and Linux. |
| `miniz.c` / `miniz.h` | Amalgamated [miniz](https://github.com/richgel999/miniz) v3.0.2 lossless `zlib` inflation library (MIT License). |
| `.github/workflows/build_macos_mex.yml` | Automated GitHub Actions CI build & smoke test for Apple Silicon (`mexmaca64`). |
