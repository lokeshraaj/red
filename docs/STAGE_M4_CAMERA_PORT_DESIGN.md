# Stage M4 Technical Design — Redmi 5A (`riva`) Native Camera Port

**Target Device:** Xiaomi Redmi 5A (`riva`, Qualcomm MSM8917 / Snapdragon 425, ARM64, 2 GB RAM)  
**Target Kernel:** `linux-postmarketos-qcom-msm89x7` `v7.1.3-r1` (`msm89x7-mainline/linux` commit `50f9719b10cef792432485b0139fbcb913316e07`)  
**Repository Baseline:** `lokeshraaj/red` (`f09a9be`)  
**Scope Priority:** Rear 13 MP Samsung S5K3L8 (`s5k3l8_ofilm_riva`) first; front 5 MP Samsung S5K5E8 (`s5k5e8_ofilm_riva`) deferred to a separate follow-up phase.

> **Evidence Policy:** Every hardware assignment, register name, DT property, clock, regulator, GPIO, and kernel symbol below comes strictly from inspected `v7.1.3-r1` kernel source, `nura/pmaports` packaging, and the Redmi 5A's extracted downstream `crDroid 10.12` DTB (`boot-unpatched-crdroid-10.12.img`). Unverified S5K3L8 silicon details are explicitly marked `UNKNOWN` rather than guessed.

---

## 1. Existing Kernel Architecture (`v7.1.3-r1`)

### 1.1 Packaging & Kconfig Baseline (`nura/pmaports`)
From `device/testing/linux-postmarketos-qcom-msm89x7/APKBUILD` and `config-postmarketos-qcom-msm89x7.aarch64`:
- Kernel built with `ARCH=arm64 LLVM=1`, compressed kernel installed as `/boot/vmlinuz` and DTBs in `/boot/dtbs/qcom/msm8917-xiaomi-riva.dtb`.
- Camera-related Kconfig flags **already enabled** as modules/built-ins:
  - `CONFIG_VIDEO_QCOM_CAMSS=m`
  - `CONFIG_I2C_QCOM_CCI=m`
  - `CONFIG_VIDEO_V4L2_I2C=y`
  - `CONFIG_VIDEO_V4L2_SUBDEV_API=y`
  - `CONFIG_V4L2_FWNODE=m`
  - `CONFIG_V4L2_ASYNC=m`
  - `CONFIG_VIDEOBUF2_V4L2=m`
  - `CONFIG_QCOM_IOMMU=y`, `CONFIG_IOMMU_DMA=y`, `CONFIG_OF_IOMMU=y`
  - `CONFIG_LEDS_QCOM_FLASH_V1=m`
- **Gap in Kconfig & `drivers/media/i2c/`:**
  - `drivers/media/i2c/` contains `s5k2xx.c`, `s5k3m5.c`, `s5k5baf.c`, `s5k6a3.c`, `s5kjn1.c`, and VCM drivers `dw9714.c`, `dw9719.c`, `dw9768.c`, **but lacks `s5k3l8.c` and `s5k5e8.c`**.
  - `CONFIG_VIDEO_V4L2_CCI_I2C` (`drivers/media/v4l2-core/v4l2-cci.c`, `include/media/v4l2-cci.h`) is in-tree and auto-selected via `select V4L2_CCI_I2C` when a sensor Kconfig option enables it.

### 1.2 Upstream Reference Drivers in `v7.1.3-r1`
- Modern Samsung CCI sensor template in-tree: `drivers/media/i2c/s5k3m5.c` (uses `devm_cci_regmap_init_i2c()`, `CCI_REG8`/`CCI_REG16`, `devm_v4l2_sensor_clk_get()`, `regulator_bulk_*`, `pm_runtime` autosuspend, `v4l2_subdev_init_finalize()`, and `v4l2_async_register_subdev_sensor()`).
- Comparable MSM8937 Xiaomi DTS in-tree: `arch/arm64/boot/dts/qcom/msm8937-xiaomi-land.dts` (Redmi 3S, commit `f5b4bcc5` by Barnabás Czémán) defines `&camss`, `&cci`, `&cci_i2c0`, and `camera-sensor@10` with `compatible = "samsung,s5k3l8"`.

---

## 2. CAMSS and CCI Dependency Analysis

### 2.1 Qualcomm CAMSS (`drivers/media/platform/qcom/camss/`)
`camss.c:5651` binds `"qcom,msm8917-camss"` to `msm8917_resources` (`camss.c:5425-5434`, `CAMSS_8x17`):

| Hardware Block | Count | Base Address(es) | Driver Ops / Formats (`v7.1.3-r1`) | Key Dependencies |
|---|---|---|---|---|
| **CSIPHY** | 2 | `0x1b34000`, `0x1b35000` (+ mux `0x1b00030`, `0x1b00038`) | `csiphy_ops_3ph_1_0` (`camss-csiphy-3ph-1-0.c:1144`), `csiphy_formats_8x96` (`camss-csiphy.c:47-69`) | Clocks: `top_ahb`, `ispif_ahb`, `ahb`, `csiphy{0,1}_timer`; requires `V4L2_CID_LINK_FREQ` or `V4L2_CID_PIXEL_RATE` via `camss_get_link_freq()` (`camss-csiphy.c:148`) |
| **CSID** | 3 | `0x1b30000`, `0x1b30400`, `0x1b30800` | `csid_ops_4_1` (`camss-csid-4-1.c`), `csid_formats_4_1` (`camss-csid.c:54-175`) | Regulator: `vdda-supply` = `<&pm8937_l2>` (`1.2 V`); has built-in `csid_testgen_modes` (`camss-csid.c:40-52`) |
| **ISPIF** | 1 | `0x1b31000` (+ mux `0x1b00020`) | `ispif_res_8x17` (`camss.c:270-278`, `camss-ispif.c`) | Routes CSID CID0..3 streams to VFE `RDI0..2` or `PIX` |
| **VFE** | 2 | `0x1b10000`, `0x1b14000` | `vfe_ops_4_1` (`camss-vfe-4-1.c`), `line_num = 3` RDI + 1 PIX | `power-domains = <&gcc VFE0_GDSC>, <&gcc VFE1_GDSC>`; `iommus = <&apps_iommu 0x14>`; VBIF bus DMA (`vb2_dma_sg`) |

**Critical VFE Pixel vs. RDI Finding (`camss-vfe.c`):**
- **`formats_rdi_8x16` (`camss-vfe.c:40-75`):** Supports Raw Bayer 8-bit (`V4L2_PIX_FMT_S*8`) and **MIPI-packed 10-bit Raw Bayer** (`MEDIA_BUS_FMT_*10_1X10` -> `V4L2_PIX_FMT_S*10P`).
- **`formats_pix_8x16` (`camss-vfe.c:177-210`):** Supports **only** packed YUV422 inputs (`YUYV8_1X16`, `UYVY8_1X16`, etc.) converted to `NV12`/`NV21`/`NV16`/`NV61`. **There is no hardware Bayer-to-YUV debayer/ISP pipeline in `camss` for `msm8917`.**
- **Consequence:** S5K3L8 raw Bayer output must be captured from a `VFE RDI` video node as `S*10P` (or `S*8`), then converted to `NV12`/MJPEG in userspace (e.g., `libcamera` SoftISP or NEON CPU/GLES shader) before feeding `qcom-venus` (`/dev/video0` H.264 encoder).

### 2.2 Qualcomm CCI (`drivers/i2c/busses/i2c-qcom-cci.c`)
- `msm8917.dtsi:1328-1363` defines `cci@1b0c000` with `compatible = "qcom,msm8974-cci"` (`cci_v1_5_data`, `i2c-qcom-cci.c:831`), `clock-frequency = <400000>`, masters `cci_i2c0` (`gpio29`, `gpio30`) and `cci_i2c1` (`gpio31`, `gpio32`), and GCC clocks `camss_top_ahb`, `cci_ahb`, `cci` (`19.2 MHz`), `camss_ahb`.
- Downstream `crDroid` DTB routes **both** rear (`qcom,camera@0`) and front (`qcom,camera@2`) sensors through `qcom,cci-master = 0` (`&cci_i2c0`), matching `msm8937-xiaomi-land.dts` and `msm8917-xiaomi-rolex.dts` (so only `cci0_default` pinctrl needs activation unless hardware probing reveals `cci1` usage).

### 2.3 Remaining Runtime Dependencies (`msm8917-xiaomi-wingtech.dtsi`)
- **PMIC LDO parent chain:** All camera LDOs are managed over RPM (`qcom,rpm-pm8937-regulators`):
  - `pm8937_l2` (`1.2 V`, `vdd_l2_l23-supply = <&pm8937_s3>`): shared with `mdss_dsi0` and `usb_hs_phy`.
  - `pm8937_l6` (`1.8 V`, `vdd_l4_l5_l6_l7_l16-supply = <&pm8937_s4>`): shared with `mdss_dsi0`/`mdss_dsi0_phy`.
  - `pm8937_l22` (`2.8 V`, `vdd_l8_l11_l12_l17_l22-supply = <&vph_pwr>`): analog camera supply (`cam_vana`).
  - `pm8937_l23` (`1.2 V`, `vdd_l2_l23-supply = <&pm8937_s3>`): digital core camera supply (`cam_vdig`).
  - `pm8937_l17` (`2.8–2.9 V` in `wingtech.dtsi`, `2.85 V` in `crDroid`, `vdd_l8_l11_l12_l17_l22-supply = <&vph_pwr>`): rear AF VCM supply (`cam_vaf`).
- Because `pm8937_l2` and `pm8937_l6` are shared with display and USB HS PHY, the CAMSS and sensor drivers must keep regulator enable/disable balanced across every error path so `pm_runtime_put()` never leaves a shared rail imbalanced.

---

## 3. Sensor Driver Architecture

### 3.1 Priority Target: `drivers/media/i2c/s5k3l8.c` (Rear 13 MP)
Designed after mainline `drivers/media/i2c/s5k3m5.c` and the active `patchwork.linuxtv.org` `#175732` `s5k5e8.c` submission:
- **Bus & Regmap:** `i2c_driver` matching `"samsung,s5k3l8"`, initialized with `devm_cci_regmap_init_i2c(client, 16)` (16-bit register address width).
- **Resources (`probe`):**
  - Clock: `devm_v4l2_sensor_clk_get(dev, NULL)`, verified `clk_get_rate(mclk) == 24000000`.
  - Supplies: `regulator_bulk_data` for `"vdda"` (`avdd`/`pm8937_l22`), `"vddd"` (`dvdd`/`pm8937_l23`), `"vddio"` (`vio`/`pm8937_l6`), plus optional `"afvdd"` (`aux`/`pm8937_l17` until dedicated VCM driver is bound).
  - GPIOs: `reset-gpios` (`gpio35`, active low per DT convention) and optional `standby-gpios` / `powerdown-gpios` (`gpio36`).
  - Endpoint validation via `v4l2_fwnode_endpoint_alloc_parse()` verifying MIPI CSI-2 lane count and matching `link-frequencies` against `camss_get_link_freq()`.
- **Subdevice & Controls:**
  - `V4L2_SUBDEV_FL_HAS_DEVNODE`, `MEDIA_ENT_F_CAM_SENSOR`, single `MEDIA_PAD_FL_SOURCE` pad, `v4l2_subdev_init_finalize()`, `v4l2_async_register_subdev_sensor()`.
  - Mandatory controls: `V4L2_CID_LINK_FREQ` (menu, read-only), `V4L2_CID_PIXEL_RATE` (64-bit, read-only), `V4L2_CID_HBLANK`, `V4L2_CID_VBLANK`, `V4L2_CID_EXPOSURE`, `V4L2_CID_ANALOGUE_GAIN`, `V4L2_CID_TEST_PATTERN`, and `V4L2_CID_HFLIP` / `V4L2_CID_VFLIP`.
- **Stream Control:** Implement `.enable_streams` / `.disable_streams` (or `s_stream` compatible with `v7.1.3-r1`) writing `init` + mode table via `cci_multi_reg_write()` and toggling streaming control register (`0x0100`, once confirmed from verified register data).
- **Prerequisite Before Coding Register Tables:** Resolve **UNKNOWN** items in Section 12 — specifically exact S5K3L8 init/mode register arrays, PLL link frequency, pixel rate, `CHIP_ID`, and 7-bit CCI slave address — before emitting `s5k3l8.c` mode tables. Zero register guessing will be done.

### 3.2 Separate Follow-Up Target: Front `S5K5E8` (`s5k5e8.c`)
- Kept completely separate per Stage M4 plan.
- Notably, upstream `patchwork.linuxtv.org` v4 (`#175732`) / v5 (`#174868`) already supplies a reviewed `drivers/media/i2c/s5k5e8.c` (`CHIP_ID = 0x5e80`, `24 MHz` MCLK, `420 MHz` link freq, 2-lane CSI-2), and `crDroid` DTB gives exact `riva` front wiring (`reg = <0x2d>`, `csiphy1`/`csid1`, `gpio28` MCLK2, `gpio40` reset, `gpio39` standby). This remains an independent fallback/follow-up track.

---

## 4. Device-Tree Changes (`arch/arm64/boot/dts/qcom/`)

Changes target `msm8917-xiaomi-riva.dts` (with board-common pin/LDO hygiene verified against `msm8917-xiaomi-wingtech.dtsi`):

```dts
/* In msm8917-xiaomi-riva.dts (planned Step 1 & Step 2) */

&camss {
	vdda-supply = <&pm8937_l2>;
	status = "okay";

	ports {
		port@0 {
			reg = <0>;

			csiphy0_ep: endpoint {
				clock-lanes = <7>;
				data-lanes = <0 1 2 3>; /* Verify against riva PCB before capture */
				remote-endpoint = <&rear_cam_ep>;
			};
		};
	};
};

&cci {
	pinctrl-0 = <&cci0_default>;
	pinctrl-names = "default";
	status = "okay";
};

&cci_i2c0 {
	camera-sensor@10 { /* Confirm 0x10 vs 0x2d via CCI probe / sensor lib */
		compatible = "samsung,s5k3l8";
		reg = <0x10>;

		clocks = <&gcc GCC_CAMSS_MCLK0_CLK>;
		clock-frequency = <24000000>;

		pinctrl-0 = <&cam_sensor_rear_default>, <&camss_mclk0_default>;
		pinctrl-names = "default";

		reset-gpios = <&tlmm 35 GPIO_ACTIVE_LOW>;
		/* standby-gpios = <&tlmm 36 GPIO_ACTIVE_HIGH>; -- check polarity before binding */

		vdda-supply = <&pm8937_l22>;
		vddd-supply = <&pm8937_l23>;
		vddio-supply = <&pm8937_l6>;
		afvdd-supply = <&pm8937_l17>;

		orientation = <1>; /* Rear facing */
		rotation = <90>;   /* crDroid qcom,mount-angle = 0x5a */

		port {
			rear_cam_ep: endpoint {
				data-lanes = <0 1 2 3>;
				remote-endpoint = <&csiphy0_ep>;
				/* link-frequencies = /bits/ 64 <...>; -- TBD from verified PLL table */
			};
		};
	};
};

&tlmm {
	cam_sensor_rear_default: cam-sensor-rear-default-state {
		pins = "gpio35", "gpio36";
		function = "gpio";
		drive-strength = <2>;
		bias-disable;
	};
};
```

> **Stepwise Bring-Up Note:** Because `v4l2_async_nf_complete()` only waits for sensors referenced by `&camss` `ports`, Phase C Step 1 can test `&cci` + `&camss` CSID Test Pattern Generator first (or bind `i2c-dev` on `&cci_i2c0`) before enabling the `camera-sensor` subnode.

---

## 5. Power Sequencing

From downstream `crDroid` DTB node `/soc/qcom,cci@1b0c000/qcom,eeprom@5` (`s5k3l8_ofilm_riva`):

| Step | Resource | Action / Value | Delay After Step | Target Rail / Pin |
|---|---|---|---|---|
| 1 | `reset-gpios` | Assert reset (`val = 0`, active-low `gpiod_set_value(1)`) | `5 ms` | TLMM `gpio35` |
| 2 | `cam_vana` (`vdda`) | Enable `2.8 V` (`0x2ab980` uV) | `1 ms` | `pm8937_l22` |
| 3 | `cam_vdig` (`vddd`) | Enable `1.2 V` (`0x124f80` uV) | `1 ms` | `pm8937_l23` |
| 4 | `cam_vio` (`vddio`) | Enable `1.8 V` (`0x1b7740` uV) | `1 ms` | `pm8937_l6` |
| 5 | `cam_vaf` (`afvdd`) | Enable `2.85 V` (`0x2b7cd0` uV) *(2.8–2.9 V range in `wingtech.dtsi`)* | `1 ms` | `pm8937_l17` |
| 6 | `mclk` | Enable `24 MHz` (`0x16e3600` Hz) | `1 ms` | TLMM `gpio26` (`GCC_CAMSS_MCLK0_CLK`) |
| 7 | `reset-gpios` | Deassert reset (`val = 1`, active-low `gpiod_set_value(0)`) | `10 ms` | TLMM `gpio35` |

Power-off reverses the sequence (assert reset -> disable MCLK -> disable regulators).

---

## 6. Clock Configuration

- **Sensor MCLK:** `GCC_CAMSS_MCLK0_CLK` driven at `24000000` Hz (`24 MHz`) onto TLMM `gpio26` (`camss_mclk0_default` already defined in `msm8917.dtsi:887-892`).
- **CCI Clocks (`msm8917.dtsi:1334-1344`):** `GCC_CAMSS_TOP_AHB_CLK`, `GCC_CAMSS_CCI_AHB_CLK` (`80 MHz`), `GCC_CAMSS_CCI_CLK` (`19.2 MHz`), `GCC_CAMSS_AHB_CLK`.
- **CAMSS Internal Clocks (`camss.c:170-329`):**
  - `csiphy0_timer`: `{100, 160, 200, 266.67} MHz` (selected by `link_freq / 4` + margin).
  - `csi0`: `{100, 160, 200, 266.67} MHz`.
  - `vfe0` / `vfe1`: `{50, 80, 100, 133.33, 160, 177.78, 200, 266.67, 308.57, 320, 329.14, 360} MHz`.
- Note: `camss` needs an explicit `link-frequencies` DT property (and sensor `V4L2_CID_LINK_FREQ` / `V4L2_CID_PIXEL_RATE`) so `csiphy_set_clock_rates()` does not fall back blindly to max frequency or mis-rate D-PHY timers.

---

## 7. GPIO Configuration

| Function | SoC TLMM Pin | Downstream State (`crDroid`) | Mainline TLMM State | Notes |
|---|---|---|---|---|
| Rear MCLK0 | `gpio26` | `cam_sensor_mclk0_default` (`cam_mclk`, `2 mA`, `bias-disable`) | `camss_mclk0_default` (`msm8917.dtsi:887`) | Already in mainline DTSI |
| Rear Reset (`MCAM_RESET0`) | `gpio35` | `cam_sensor_rear_default` (`gpio`, `2 mA`, `bias-disable`) | Add `cam_sensor_rear_default` to `riva.dts` | Active-low (`0` in seq, `1` post-powerup) |
| Rear Standby (`MCAM_STANDBY0`) | `gpio36` | `cam_sensor_rear_default` (`gpio`, `2 mA`, `bias-disable`) | Included in `cam_sensor_rear_default` | Downstream seq didn't toggle; check strapped state |
| CCI I2C Bus 0 (SCL/SDA) | `gpio29`, `gpio30` | `cci0_active` (`cci_i2c`, `2 mA`, `bias-disable`) | `cci0_default` (`msm8917.dtsi:908`) | Shared I2C master for rear + front |
| Front MCLK2 / RST / PWDN | `gpio28`, `gpio40`, `gpio39` | `cam_sensor_mclk2_*`, `cam_sensor_front1_*` | Deferred to S5K5E8 follow-up | Documented for pin conflict avoidance |

---

## 8. I2C / CCI Communication Requirements

- **Controller:** `cci@1b0c000`, `cci_v1_5_data` (`i2c-qcom-cci.c`), `400 kHz` Fast Mode (`i2c-bus@0`), `max_write_len = 10` bytes (`cci_v1_data` / `cci_v1_5_data` quirk — verify `max_write_len` in `i2c-qcom-cci.c` before burst writes).
- **Transaction Handling:** Use `v4l2-cci` (`devm_cci_regmap_init_i2c(client, 16)`) so multi-byte writes respect adapter `max_write_len` quirks cleanly instead of exceeding CCI FIFO limits.
- **Target Addresses (7-bit):**
  - Rear EEPROM (`qcom,eeprom@5`): `0x50` (8-bit `0xa0`) — useful as a known-alive sanity check on `cci_i2c0` once regulators are enabled!
  - Rear S5K3L8 Sensor: `UNKNOWN` (`0x10` in `msm8937-xiaomi-land.dts`; alternate Samsung I2C strap `0x2d`).
  - Rear VCM Actuator (`qcom,actuator@0`): `UNKNOWN`.

---

## 9. CSI-2 Configuration

- **Receiver:** `CSIPHY0` (`csiphy_ops_3ph_1_0` at `0x1b34000`) wired via `&camss/ports/port@0` (`reg = <0>`).
- **Lanes:** Assumed 4 data lanes (`data-lanes = <0 1 2 3>`, `clock-lanes = <7>`) matching `msm8937-xiaomi-land.dts`; exact `riva` PCB lane assignment and link frequency remain `UNKNOWN` until verified from `libmmcamera_s5k3l8_ofilm_riva.so` or live MIPI capture.
- **Data Type & Format:** 10-bit Raw Bayer (`MIPI_CSI2_DT_RAW10`, `MEDIA_BUS_FMT_SRGGB10_1X10` / `SGRBG10_1X10` — exact Bayer phase depends on H/V flip and sensor orientation, verify against first captured RAW frames).

---

## 10. V4L2 Media Graph

Expected active Media Controller topology for Rear RDI Raw capture:

```text
[s5k3l8 16-0010] (pad 0: SRC)
       |  (MEDIA_BUS_FMT_SGRBG10_1X10 / SRGGB10_1X10)
       v
[msm_csiphy0] (pad 0: SINK -> pad 1: SRC)
       |
       v
[msm_csid0]   (pad 0: SINK -> pad 1: SRC)
       |
       v
[msm_ispif0]  (pad 0: SINK -> pad 1: SRC)
       |
       v
[msm_vfe0_rdi0] (pad 0: SINK -> pad 1: SRC)
       |
       v
[msm_vfe0_video0 (/dev/videoX)]  --> vb2_dma_sg (V4L2_PIX_FMT_SGRBG10P / SRGGB10P)
```

*(Other inactive links CSIPHY0->CSID1/2, CSID->ISPIF1/2, ISPIF->VFE1/PIX remain created by `camss_link_entities()` with flags = 0 until enabled via `media-ctl -l`.)*

---

## 11. Required Firmware

- **For Camera Capture (`qcom-camss` + `s5k3l8`):** **Zero proprietary DSP/Hexagon firmware blobs are required** by `qcom-camss` or `i2c-qcom-cci`! Unlike downstream Android (`mm-qcamera-daemon`), Linux `camss` programs CSIPHY/CSID/ISPIF/VFE directly via MMIO and `apps_iommu` (`QCOM_IOMMU`).
- **For Hardware H.264 Encoding (`qcom-venus`, already verified in Stage M3):** Requires `/lib/firmware/venus.mdt` + `venus.b00`–`b04` (or `venus.mbn`) from `linux-firmware-qcom` / local device `/vendor/firmware` extraction (never committed to GitHub).
- **For Wi-Fi (`wcn36xx`, already verified in Stage M3):** Requires `wcnss.mdt` + `wcnss.b00`–`b12` + `WCNSS_qcom_wlan_nv.bin` (local only, never committed to GitHub).

---

## 12. Expected Limitations & Unresolved Information (`UNKNOWN`)

1. **`UNKNOWN` — S5K3L8 Silicon Register Tables & PLL Settings:** Missing init sequence, mode register tables (full 13 MP / binned 1080p/720p), MIPI link frequency, pixel rate, HTS/VTS constants, and expected `CHIP_ID` (`0x0000`) value. Must be obtained legally & safely (e.g., user-approved `adb pull` / disassembly of Redmi 5A's `libmmcamera_s5k3l8_ofilm_riva.so` or open Xiaomi stock ROM package, or fallback testing on S5K5E8 first).
2. **`UNKNOWN` — S5K3L8 7-bit I2C Address & Exact CSI Lane Mapping on `riva`:** Likely `0x10` and `data-lanes = <0 1 2 3>, clock-lanes = <7>` per `land.dts`, pending probe/verification.
3. **`UNKNOWN` — Autofocus VCM Actuator IC (`qcom,actuator@0`):** Downstream DTB omits IC part name and I2C address; until identified/driven (or powered at safe default), macro/near focus distance may be fixed or soft.
4. **No Hardware ISP on `vfe-4-1`:** Output is MIPI-packed RAW10 (`V4L2_PIX_FMT_S*10P`). On a 4× Cortex-A53 Snapdragon 425, 13 MP @ 30 fps software debayering is CPU-prohibitive; practical IP camera streaming will target **2×2 binned sensor mode (e.g., 2104×1560 or 1080p/720p @ 15–30 fps)** feeding NEON/SoftISP debayer -> `NV12` -> `qcom-venus` H.264.
5. **RAM-Boot Size Budget (`lk2nd`):** Current compressed `alpine-ramboot-m3.img` sits ~`5.5 MiB` below `qseecom_mem` (`0x84A00000`). Keeping camera test userspace minimal (`v4l-utils`, `media-ctl`, tiny static capture binary) avoids overflowing RAM-boot limits during Stage M4 testing.

---

## 13. Test Plan Summary

Full step-by-step verification procedures (host cloud checks + gated RAM-only phone checks) are specified in [`docs/STAGE_M4_CAMERA_TEST_PLAN.md`](file:///d:/redmi/redmi-ipcam-cloud/docs/STAGE_M4_CAMERA_TEST_PLAN.md):
1. **Cloud Validation:** DTB schema/syntax & `qcom,msm8917-camss`/`qcom,msm8974-cci` node verification + ARM64 kernel/module compilation + boot-image memory layout audit.
2. **Phone Gate 1 (No Sensor Driver Needed):** Verify `&cci` (`cci_i2c0`) probe, regulator voltage enable, and `msm_csid0` hardware Test Pattern Generator capture (`RDI0` -> `v4l2-ctl` non-zero changing frames) + `i2cdetect` / `CHIP_ID` probe on `0x10` / `0x2d` / `0x50`.
3. **Phone Gate 2 (`s5k3l8.ko` Loaded):** Subdevice registration, `media-ctl -p` graph check, CSIPHY/CSID error counter clean, sustained RAW10 Bayer frame capture (`> 30` valid frames).
4. **Phone Gate 3 (End-to-End Visual Verification):** Convert captured RAW10 frame to PNG/JPEG on laptop/device, confirm non-black, properly debayered, sharp image -> only then consider camera bring-up complete.
