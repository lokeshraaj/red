#!/usr/bin/env python3
"""Host-side offline audit & USB ConfigFS/descriptor verification for alpine-ramboot.img.

Runs both in GitHub Actions CI (Linux + mock sysfs sandbox) and locally on Windows
without touching any connected Android/Redmi 5A device.
"""

import gzip
import hashlib
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import zlib


def parse_fdt(dtb: bytes):
    magic, totalsize, off_struct, off_strings, _, ver, _, _, sz_str, sz_st = struct.unpack(">10I", dtb[:40])
    assert magic == 0xD00DFEED, f"Bad FDT magic: {hex(magic)}"
    assert ver == 17 and totalsize == len(dtb), f"Bad FDT version/size: {ver}/{totalsize} vs {len(dtb)}"
    strs = dtb[off_strings : off_strings + sz_str]
    get_s = lambda o: strs[o : strs.find(b"\x00", o)].decode("utf-8", "replace")
    pos, end = off_struct, off_struct + sz_st
    stack, nodes = [], {}
    while pos < end:
        tok = struct.unpack(">I", dtb[pos : pos + 4])[0]
        pos += 4
        if tok == 1:
            z = dtb.find(b"\x00", pos)
            name = dtb[pos:z].decode("utf-8", "replace")
            pos = (z + 4) & ~3
            path = "/" if not stack else ("/" if stack[-1] == "/" else stack[-1] + "/") + name
            if not stack:
                path = "/"
            stack.append(path)
            nodes.setdefault(path, {})
        elif tok == 2:
            stack.pop()
        elif tok == 3:
            plen, noff = struct.unpack(">II", dtb[pos : pos + 8])
            pos += 8
            nodes[stack[-1]][get_s(noff)] = dtb[pos : pos + plen]
            pos = (pos + plen + 3) & ~3
        elif tok == 9:
            break
    return nodes


def extract_ikconfig(kernel_bytes: bytes):
    marker = b"IKCFG_ST"
    idx = kernel_bytes.find(marker)
    if idx == -1:
        return None
    gz_start = idx + len(marker)
    end_idx = kernel_bytes.find(b"IKCFG_ED", gz_start)
    if end_idx == -1:
        return None
    raw = zlib.decompress(kernel_bytes[gz_start:end_idx], 16 + zlib.MAX_WBITS).decode("utf-8", "replace")
    cfg = {}
    for line in raw.splitlines():
        if line.startswith("CONFIG_") and "=" in line:
            k, v = line.split("=", 1)
            cfg[k] = v
    return cfg


def parse_cpio(cpio_bytes: bytes):
    pos = 0
    entries = {}
    while pos + 110 <= len(cpio_bytes):
        hdr = cpio_bytes[pos : pos + 110]
        if hdr[:6] != b"070701":
            raise ValueError(f"Unsupported CPIO magic {hdr[:6]!r} at {pos}")
        mode = int(hdr[14:22], 16)
        uid = int(hdr[22:30], 16)
        gid = int(hdr[30:38], 16)
        filesize = int(hdr[54:62], 16)
        rmaj = int(hdr[78:86], 16)
        rmin = int(hdr[86:94], 16)
        namesize = int(hdr[94:102], 16)
        name = cpio_bytes[pos + 110 : pos + 110 + namesize - 1].decode("utf-8", "replace")
        dstart = (pos + 110 + namesize + 3) & ~3
        fdata = cpio_bytes[dstart : dstart + filesize]
        pos = (dstart + filesize + 3) & ~3
        if name == "TRAILER!!!":
            break
        entries[name] = (mode, uid, gid, filesize, rmaj, rmin, fdata)
    return entries


def inspect_elf64(data: bytes):
    cls = data[4]
    e_machine = struct.unpack("<H", data[18:20])[0]
    e_phoff = struct.unpack("<Q", data[32:40])[0]
    e_shoff = struct.unpack("<Q", data[40:48])[0]
    e_phentsize, e_phnum, e_shentsize, e_shnum = struct.unpack("<HHHH", data[54:62])
    interp = None
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, _, p_offset, _, _, p_filesz, _, _ = struct.unpack("<IIQQQQQQ", data[off : off + 56])
        if p_type == 3:
            interp = data[p_offset : p_offset + p_filesz].rstrip(b"\x00").decode("utf-8", "replace")
    sections = [
        struct.unpack("<IIQQQQIIQQ", data[e_shoff + i * e_shentsize : e_shoff + (i + 1) * e_shentsize])
        for i in range(e_shnum)
    ]
    needed = []
    for sh in sections:
        if sh[1] == 6:  # SHT_DYNAMIC
            dyn_off, dyn_sz, str_idx = sh[4], sh[5], sh[6]
            str_off, str_sz = sections[str_idx][4], sections[str_idx][5]
            dynstr = data[str_off : str_off + str_sz]
            for j in range(0, dyn_sz, 16):
                d_tag, d_val = struct.unpack("<qQ", data[dyn_off + j : dyn_off + j + 16])
                if d_tag == 0:
                    break
                if d_tag == 1:
                    needed.append(dynstr[d_val : dynstr.find(b"\x00", d_val)].decode("utf-8", "replace"))
    return cls, e_machine, interp, needed


def validate_mac(mac_str: str):
    parts = mac_str.strip().split(":")
    assert len(parts) == 6, f"Bad MAC format: {mac_str}"
    first = int(parts[0], 16)
    assert (first & 0x01) == 0, f"MAC must be unicast (bit 0 == 0): {mac_str}"
    assert (first & 0x02) == 0x02, f"MAC should be locally administered (bit 1 == 1): {mac_str}"


def build_and_check_usb_descriptors(cfg: dict):
    vid = int(cfg["idVendor"], 16)
    pid = int(cfg["idProduct"], 16)
    bcd_usb = int(cfg["bcdUSB"], 16)
    bcd_dev = int(cfg["bcdDevice"], 16)
    b_cls = int(cfg["bDeviceClass"], 16)
    b_sub = int(cfg["bDeviceSubClass"], 16)
    b_proto = int(cfg["bDeviceProtocol"], 16)

    assert (vid, pid) != (0x18D1, 0x4EE7), "Must NOT reuse Google ADB VID:PID 18d1:4ee7!"
    assert (vid, pid) == (0x1D6B, 0x0104), f"Unexpected VID:PID {hex(vid)}:{hex(pid)}"
    assert (b_cls, b_sub, b_proto) == (0xEF, 0x02, 0x01), (
        f"CDC-NCM IAD device class must be 0xEF/0x02/0x01, got {hex(b_cls)}/{hex(b_sub)}/{hex(b_proto)}"
    )

    # Assemble real 18-byte USB 2.0 Device Descriptor + 8-byte IAD for CDC-NCM
    dev_desc = struct.pack(
        "<BBHBBBBHHHBBBB",
        18, 0x01, bcd_usb, b_cls, b_sub, b_proto, 64, vid, pid, bcd_dev, 1, 2, 3, 1,
    )
    iad_desc = struct.pack("<BBBBBBBB", 8, 0x0B, 0, 2, 0x02, 0x0D, 0x00, 0)
    assert len(dev_desc) == 18 and dev_desc[1] == 0x01
    assert len(iad_desc) == 8 and iad_desc[1] == 0x0B and (iad_desc[4], iad_desc[5]) == (0x02, 0x0D)
    validate_mac(cfg["dev_addr"])
    validate_mac(cfg["host_addr"])
    assert cfg["dev_addr"] != cfg["host_addr"], "dev_addr and host_addr must differ"


def run_posix_gadget_sandbox(usb_script: str):
    if os.name != "posix" or not shutil.which("sh"):
        return "SKIPPED (non-POSIX host; static descriptor & script checks ran instead)"
    with tempfile.TemporaryDirectory(prefix="ramboot_usb_test_") as tmp:
        mock_bin = os.path.join(tmp, "bin")
        sys_dir = os.path.join(tmp, "sys")
        run_dir = os.path.join(tmp, "run")
        os.makedirs(mock_bin)
        os.makedirs(os.path.join(sys_dir, "kernel", "config", "usb_gadget"))
        os.makedirs(os.path.join(sys_dir, "class", "udc", "ci_hdrc.0", "device"))
        os.symlink("/sys/bus/platform/drivers/ci_hdrc", os.path.join(sys_dir, "class", "udc", "ci_hdrc.0", "device", "driver"))
        os.makedirs(os.path.join(sys_dir, "class", "net", "usb0"))
        os.makedirs(run_dir)
        log_file = os.path.join(tmp, "calls.log")

        def mk_tool(name, body):
            p = os.path.join(mock_bin, name)
            with open(p, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\n" + body + "\n")
            os.chmod(p, 0o755)

        mk_tool("modprobe", f'echo "modprobe $*" >> "{log_file}"')
        mk_tool("mount", f'echo "mount $*" >> "{log_file}"')
        mk_tool("ip", f'echo "ip $*" >> "{log_file}"\nif [ "$1" = "addr" ] && [ "$2" = "show" ]; then echo "inet 172.16.42.1/24 dev usb0"; fi')
        mk_tool("udhcpd", f'echo "udhcpd $*" >> "{log_file}"\n[ -f "{run_dir}/udhcpd.leases" ] || exit 1')

        script_path = os.path.join(tmp, "ramboot-usb-net")
        with open(script_path, "w", encoding="utf-8") as f:
            f.write(usb_script)
        os.chmod(script_path, 0o755)

        env = os.environ.copy()
        env["PATH"] = mock_bin + ":" + env.get("PATH", "")
        env["RAMBOOT_SYS_DIR"] = sys_dir
        env["RAMBOOT_RUN_DIR"] = run_dir
        env["RAMBOOT_UDC_WAIT"] = "2"

        res = subprocess.run([script_path], env=env, capture_output=True, text=True, check=True)

        g1 = os.path.join(sys_dir, "kernel", "config", "usb_gadget", "g1")
        for req in ("idVendor", "idProduct", "bcdUSB", "bcdDevice", "bDeviceClass", "bDeviceSubClass", "bDeviceProtocol", "UDC"):
            assert os.path.isfile(os.path.join(g1, req)), f"Missing ConfigFS attr {req}"
        link_p = os.path.join(g1, "configs", "c.1", "ncm.usb0")
        assert os.path.islink(link_p), "configs/c.1/ncm.usb0 must be a symlink"
        assert os.path.exists(link_p), f"configs/c.1/ncm.usb0 symlink is broken -> {os.readlink(link_p)}"
        with open(os.path.join(g1, "UDC"), encoding="utf-8") as f:
            assert f.read().strip() == "ci_hdrc.0"
        with open(os.path.join(run_dir, "udhcpd.conf"), encoding="utf-8") as f:
            dhcp = f.read()
        for expected in ("interface usb0", "start 172.16.42.2", "end 172.16.42.10", "option subnet 255.255.255.0", "lease_file "):
            assert expected in dhcp, f"Missing '{expected}' in udhcpd.conf"
        with open(log_file, encoding="utf-8") as f:
            calls = f.read()
        assert "modprobe libcomposite" in calls
        assert "modprobe usb_f_ncm" in calls
        assert "ip addr add 172.16.42.1/24 dev usb0" in calls
        assert "ip link set usb0 up" in calls
        assert f"udhcpd -S {run_dir}/udhcpd.conf" in calls
        return f"PASS (sandbox bound ci_hdrc.0, symlink ok, 172.16.42.1/24 + udhcpd verified)"


def main():
    args = [a for a in sys.argv[1:] if a != "--m4-camera"]
    m4_camera = "--m4-camera" in sys.argv[1:]
    if len(args) != 1:
        print(f"Usage: {sys.argv[0]} [--m4-camera] <path/to/alpine-ramboot.img>", file=sys.stderr)
        sys.exit(2)

    img_path = args[0]
    with open(img_path, "rb") as f:
        data = f.read()

    sha256 = hashlib.sha256(data).hexdigest()
    magic, ksize, kaddr, rsize, raddr, ssize, saddr, tags, pgsize, hdr_ver, _ = struct.unpack("<8s10I", data[:48])
    cmdline = data[64:576].split(b"\x00", 1)[0].decode("utf-8", "replace")
    id_bytes = data[576:608]
    assert magic == b"ANDROID!" and hdr_ver == 0 and pgsize == 2048
    assert (kaddr, tags, raddr) == (0x80200000, 0x83400000, 0x83600000), f"Unexpected addrs {(hex(kaddr), hex(tags), hex(raddr))}"
    assert len(data) < 0x1FF00000

    align = lambda n: ((n + pgsize - 1) // pgsize) * pgsize
    k_blob = data[pgsize : pgsize + ksize]
    r_blob = data[pgsize + align(ksize) : pgsize + align(ksize) + rsize]

    h = hashlib.sha1()
    h.update(k_blob); h.update(struct.pack("<I", ksize))
    h.update(r_blob); h.update(struct.pack("<I", rsize))
    h.update(b""); h.update(struct.pack("<I", ssize))
    assert id_bytes[:20] == h.digest(), "Boot header SHA-1 ID mismatch!"

    dtb_idx = k_blob.rfind(b"\xd0\x0d\xfe\xed")
    assert dtb_idx > 0
    dtb_len = len(k_blob) - dtb_idx
    k_uncomp = gzip.decompress(k_blob[:dtb_idx])
    assert k_uncomp[0x38:0x3C] == b"ARMd"
    text_off, img_size, _ = struct.unpack("<QQQ", k_uncomp[8:32])
    assert (kaddr & 0x1FFFFF) == (text_off & 0x1FFFFF), f"ARM64 2MiB alignment mismatch: kaddr={hex(kaddr)} text_offset={hex(text_off)}"
    assert kaddr + img_size < tags, "Uncompressed kernel overlaps tags_addr (DTB)!"
    assert tags + dtb_len + 0x40000 < raddr, "DTB at tags_addr overlaps ramdisk!"
    assert raddr + rsize < 0x84A00000 and (0x83600000 + rsize) < 0x84A00000, "Ramdisk exceeds safe <20 MiB window before qseecom@84a00000!"

    ikcfg = extract_ikconfig(k_uncomp)
    assert ikcfg is not None, "IKCONFIG missing"
    req_kcfg = [
        "CONFIG_BLK_DEV_INITRD",
        "CONFIG_DEVTMPFS",
        "CONFIG_TMPFS",
        "CONFIG_RD_GZIP",
        "CONFIG_USB_CHIPIDEA",
        "CONFIG_PHY_QCOM_USB_HS",
        "CONFIG_USB_CONFIGFS_NCM",
        "CONFIG_MODULE_COMPRESS_ZSTD",
    ]
    if m4_camera:
        req_kcfg.extend([
            "CONFIG_VIDEO_QCOM_CAMSS",
            "CONFIG_I2C_QCOM_CCI",
            "CONFIG_I2C_CHARDEV",
            "CONFIG_VIDEO_S5K3L8",
            "CONFIG_V4L2_CCI_I2C",
            "CONFIG_VIDEO_V4L2_SUBDEV_API",
            "CONFIG_MEDIA_CONTROLLER",
            "CONFIG_QCOM_IOMMU",
        ])
    for k in req_kcfg:
        assert ikcfg.get(k) in ("y", "m"), f"{k} disabled ({ikcfg.get(k)})"

    nodes = parse_fdt(k_blob[dtb_idx:])
    compat = nodes["/"]["compatible"].rstrip(b"\x00").decode("utf-8", "replace")
    assert "xiaomi,riva" in compat and "qcom,msm8917" in compat
    usb_node = nodes["/soc@0/usb@78db000"]
    assert usb_node["dr_mode"].rstrip(b"\x00") == b"peripheral"
    assert usb_node["status"].rstrip(b"\x00") == b"okay"
    assert nodes["/soc@0/phy@6c000"]["status"].rstrip(b"\x00") == b"okay"
    if m4_camera:
        camss_node = nodes["/soc@0/camss@1b34000"]
        assert camss_node["status"].rstrip(b"\x00") == b"okay", "camss@1b34000 is not okay!"
        assert b"qcom,msm8917-camss" in camss_node["compatible"], "Missing qcom,msm8917-camss compatible"
        assert "vdda-supply" in camss_node, "camss@1b34000 missing vdda-supply!"
        cci_node = nodes["/soc@0/cci@1b0c000"]
        assert cci_node["status"].rstrip(b"\x00") == b"okay", "cci@1b0c000 is not okay!"
        assert b"qcom,msm8974-cci" in cci_node["compatible"], "Missing qcom,msm8974-cci compatible"
        rear_pinctrl = nodes["/soc@0/pinctrl@1000000/cam-sensor-rear-default-state"]
        assert b"gpio35" in rear_pinctrl["pins"] and b"gpio36" in rear_pinctrl["pins"]
        s5k3l8_node = nodes["/soc@0/cci@1b0c000/i2c-bus@0/camera-sensor@10"]
        assert b"samsung,s5k3l8" in s5k3l8_node["compatible"], "Missing samsung,s5k3l8 compatible!"
        assert "remote-endpoint" in nodes["/soc@0/camss@1b34000/ports/port@0/endpoint"]

    cpio_raw = gzip.decompress(r_blob)
    entries = parse_cpio(cpio_raw)

    # Scan ALL ELF binaries inside CPIO for ARM64 & valid shared library linkage
    lib_basenames = {k.split("/")[-1] for k in entries if k.startswith("usr/lib/") or k.startswith("lib/")}
    elf_count = 0
    for name, (mode, _, _, _, _, _, fdata) in entries.items():
        if name.startswith(("usr/lib/firmware/", "lib/firmware/")):
            continue
        if (mode & 0o170000) == 0o100000 and fdata[:4] == b"\x7fELF":
            elf_count += 1
            cls, mach, interp, needed = inspect_elf64(fdata)
            assert cls == 2 and mach == 0xB7, f"Non-ARM64 ELF in CPIO: {name} cls={cls} mach={hex(mach)}"
            if interp:
                assert interp == "/lib/ld-musl-aarch64.so.1", f"Unexpected PT_INTERP {interp} in {name}"
                assert "usr/lib/ld-musl-aarch64.so.1" in entries
            missing = [lib for lib in needed if lib not in lib_basenames]
            assert not missing, f"Missing DT_NEEDED libs for {name}: {missing}"

    # Verify modules & modules.dep
    mdep = entries["usr/lib/modules/7.1.3-msm89x7/modules.dep"][6].decode("utf-8", "replace")
    assert "usb_f_ncm.ko.zst:" in mdep and "libcomposite.ko.zst" in mdep and "u_ether.ko.zst" in mdep
    if m4_camera:
        for req_mod in ("qcom-camss.ko.zst", "i2c-qcom-cci.ko.zst", "i2c-dev.ko.zst", "s5k3l8.ko.zst"):
            assert any(req_mod in ln for ln in mdep.splitlines()), f"Missing {req_mod} in modules.dep!"
            assert any(k.endswith(req_mod) for k in entries), f"Missing {req_mod} file in CPIO!"
        for req_bin in ("usr/bin/media-ctl", "usr/bin/v4l2-ctl"):
            assert req_bin in entries, f"Missing {req_bin} in CPIO!"
        assert any(k.endswith("/i2cdetect") for k in entries), "Missing i2cdetect in CPIO!"
        m_kver = re.search(rb"Linux version (\S+)", k_uncomp)
        assert m_kver and m_kver.group(1).decode("ascii", "replace") == "7.1.3-msm89x7", (
            f"Kernel release mismatch: {m_kver.group(1) if m_kver else None}"
        )

    # Inspect /init & /usr/bin/ramboot-usb-net ordering and guards
    init_txt = entries["init"][6].decode("utf-8", "replace")
    usb_txt = entries["usr/bin/ramboot-usb-net"][6].decode("utf-8", "replace")
    assert "mount -t tmpfs tmpfs /run" in init_txt
    p_tmpfs = init_txt.index("mount -t tmpfs tmpfs /run")
    p_sshd_dir = init_txt.index("mkdir -p /run/sshd")
    p_usb_call = init_txt.index("/usr/bin/ramboot-usb-net")
    p_sshd_bin = init_txt.index("/usr/sbin/sshd")
    p_wcnss = init_txt.index("qcom_wcnss_pil")
    assert p_tmpfs < p_sshd_dir < p_usb_call < p_sshd_bin < p_wcnss, (
        "Ordering violation in /init! Expected tmpfs(/run) -> mkdir /run/sshd -> usb-net -> sshd -> optional wcnss"
    )

    for k, (mode, _, _, sz, _, _, fd) in entries.items():
        if (k == "init" or k == "usr/bin/ramboot-usb-net" or k.startswith("etc/")) and sz < 65536 and (mode & 0o170000) == 0o100000:
            t = fd.decode("utf-8", "replace")
            for ln in t.splitlines():
                s = ln.strip()
                if s.startswith("#"):
                    continue
                assert not re.search(r"\b(mount|fsck|mkfs|dd|parted)\b.*mmcblk", s), f"Unsafe eMMC command in {k}: {s}"

    # Extract USB ConfigFS parameters from /usr/bin/ramboot-usb-net and validate USB descriptor structure
    extracted = {}
    for attr in ("idVendor", "idProduct", "bcdUSB", "bcdDevice", "bDeviceClass", "bDeviceSubClass", "bDeviceProtocol", "dev_addr", "host_addr"):
        m = re.search(rf'echo\s+"?([^"\s]+)"?\s*>\s*[^>\n]*{attr}\b', usb_txt)
        assert m, f"Could not find ConfigFS write for {attr}"
        extracted[attr] = m.group(1)
    assert "ncm.usb0" in usb_txt and "rndis.usb0" not in usb_txt and "18d1" not in usb_txt
    assert "172.16.42.1/24" in usb_txt and "udhcpd" in usb_txt and "172.16.42.2" in usb_txt
    assert 'ln -s "$G/functions/ncm.usb0" "$G/configs/c.1/ncm.usb0"' in usb_txt
    build_and_check_usb_descriptors(extracted)

    # Check SSH config & host keys
    assert "var/empty" in entries
    for kname in ("ecdsa", "ed25519", "mldsa44_ed25519", "rsa"):
        assert (entries[f"etc/ssh/ssh_host_{kname}_key"][0] & 0o777) == 0o600

    sandbox_status = run_posix_gadget_sandbox(usb_txt)

    print(f"VERIFY_RAMBOOT_IMG      : PASS")
    if m4_camera:
        print("M4_CAMERA_DTB_KCFG_MODS : PASS (camss@1b34000=okay, cci@1b0c000=okay, qcom-camss/cci/i2c-dev/media-ctl)")
    print(f"SHA256                  : {sha256}")
    print(f"ALL_ELF_AARCH64_CHECKED : {elf_count} binaries (0 missing shared libs)")
    print(f"USB_GADGET_CONFIG       : CDC-NCM (VID={extracted['idVendor']}, PID={extracted['idProduct']}, cls={extracted['bDeviceClass']}/{extracted['bDeviceSubClass']}/{extracted['bDeviceProtocol']}, IP=172.16.42.1/24)")
    print(f"INIT_ORDERING_GUARD     : PASS (tmpfs /run -> /run/sshd -> usb-net -> sshd -> optional modules)")
    print(f"USB_SANDBOX_SIMULATION  : {sandbox_status}")


if __name__ == "__main__":
    main()
