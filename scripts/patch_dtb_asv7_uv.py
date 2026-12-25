#!/usr/bin/env python3
"""Patch decompiled exynos5433-gts210wifi-safe.dts for ASV Group 7 full-GHz
(A53 1.3 GHz, A57 1.9 GHz, G3D 700 MHz) with configurable undervolt.

Usage:
    python3 patch_dtb_asv7_uv.py <in.dts> <out.dts> [--uv-uv 25000]
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path

STEP_UV = 6250

# Samsung v3 Group-7 stock voltages (uV), verified against ASV-STUDY.md R2.2
# and R2.1.3 (+25 mV NEON workaround kept on A57 800/900 MHz).
A53_G7_STOCK = {
    400000000: 800000,
    500000000: 837500,
    600000000: 862500,
    800000000: 925000,
    900000000: 950000,
    1000000000: 1012500,
    1100000000: 1050000,
    1200000000: 1087500,
    1300000000: 1137500,
}

A57_G7_STOCK = {
    800000000: 925000,   # +25 mV NEON workaround included
    900000000: 937500,   # +25 mV NEON workaround included
    1000000000: 937500,
    1100000000: 962500,
    1200000000: 987500,
    1300000000: 1012500,
    1400000000: 1037500,
    1500000000: 1062500,
    1600000000: 1100000,
    1700000000: 1150000,
    1800000000: 1187500,
    1900000000: 1225000,
}

G3D_G7_STOCK = {
    160000000: 800000,
    266000000: 812500,
    350000000: 837500,
    420000000: 862500,
    500000000: 887500,
    550000000: 925000,
    600000000: 975000,
    700000000: 1062500,
}


def find_block_span(text: str, start_idx: int) -> tuple[int, int]:
    """Given index of opening '{', return (open_brace_idx, close_brace_idx)."""
    assert text[start_idx] == "{"
    depth = 0
    for i in range(start_idx, len(text)):
        c = text[i]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return start_idx, i
    raise ValueError(f"Unclosed block starting at {start_idx}")


def replace_unique_node(text: str, node_name: str, transform) -> str:
    pattern = re.compile(rf"(?m)^(\s*){re.escape(node_name)}\s*\{{")
    matches = list(pattern.finditer(text))
    if len(matches) != 1:
        raise AssertionError(f"Expected 1 node '{node_name}', found {len(matches)}")
    m = matches[0]
    brace_open = text.index("{", m.start())
    _, brace_close = find_block_span(text, brace_open)
    indent = m.group(1)
    body = text[brace_open + 1 : brace_close]
    new_body = transform(body, indent)
    return text[: brace_open + 1] + new_body + text[brace_close:]


def patch_opp_volt(body: str, hz: int, new_uv: int) -> str:
    node = f"opp-{hz}"
    pat = re.compile(rf"(?m)^(\s*){re.escape(node)}\s*\{{([^}}]*)\}};")
    matches = list(pat.finditer(body))
    if len(matches) != 1:
        raise AssertionError(f"Expected 1 OPP '{node}', found {len(matches)}")
    m = matches[0]
    inner = m.group(2)
    uv_pat = re.compile(r"(opp-microvolt\s*=\s*)[^;]+(;)")
    uv_matches = list(uv_pat.finditer(inner))
    if len(uv_matches) != 1:
        raise AssertionError(f"Expected 1 opp-microvolt in '{node}', found {len(uv_matches)}")
    new_inner = uv_pat.sub(rf"\g<1><0x{new_uv:x}>\g<2>", inner, count=1)
    return body[: m.start(2)] + new_inner + body[m.end(2) :]


def append_opp_node(body: str, indent: str, hz: int, uv: int, latency_ns: int | None = 100000) -> str:
    assert hz <= 0xFFFFFFFF
    child_indent = indent + "\t"
    prop_indent = child_indent + "\t"
    lines = [
        f"\n{child_indent}opp-{hz} {{",
        f"{prop_indent}opp-hz = <0x00 0x{hz:x}>;",
        f"{prop_indent}opp-microvolt = <0x{uv:x}>;",
    ]
    if latency_ns is not None:
        lines.append(f"{prop_indent}clock-latency-ns = <0x{latency_ns:x}>;")
    lines.append(f"{child_indent}}};\n")
    return body.rstrip("\n") + "\n" + "\n".join(lines) + indent


def patch_reg_bounds(body: str, min_uv: int, max_uv: int) -> str:
    min_pat = re.compile(r"(regulator-min-microvolt\s*=\s*)[^;]+(;)")
    max_pat = re.compile(r"(regulator-max-microvolt\s*=\s*)[^;]+(;)")
    assert len(min_pat.findall(body)) == 1, "regulator-min-microvolt missing/ambiguous"
    assert len(max_pat.findall(body)) == 1, "regulator-max-microvolt missing/ambiguous"
    body = min_pat.sub(rf"\g<1><0x{min_uv:x}>\g<2>", body, count=1)
    body = max_pat.sub(rf"\g<1><0x{max_uv:x}>\g<2>", body, count=1)
    return body


def rewrite_cooling_device(node_body: str, old_lo: int, old_hi: int, new_lo: int, new_hi: int) -> str:
    pat = re.compile(r"(cooling-device\s*=\s*<)([^>]+)(>;)")
    matches = list(pat.finditer(node_body))
    if len(matches) != 1:
        raise AssertionError(f"Expected 1 cooling-device property, found {len(matches)}")
    tokens = matches[0].group(2).split()
    assert len(tokens) % 3 == 0, f"Unexpected cooling-device cell count: {tokens}"
    out = []
    for i in range(0, len(tokens), 3):
        ph, lo_s, hi_s = tokens[i], tokens[i + 1], tokens[i + 2]
        lo = int(lo_s, 0)
        hi = int(hi_s, 0)
        assert lo == old_lo and hi == old_hi, (
            f"Expected cooling state ({old_lo}, {old_hi}), got ({lo}, {hi}) in {tokens}"
        )
        out.extend([ph, f"0x{new_lo:02x}", f"0x{new_hi:02x}"])
    new_val = " ".join(out)
    return node_body[: matches[0].start(2)] + new_val + node_body[matches[0].end(2) :]


def patch_cooling_maps(thermal_body: str, updates: dict[str, tuple[int, int, int, int]]) -> str:
    return replace_unique_node(
        thermal_body,
        "cooling-maps",
        lambda maps_body, _indent: _patch_maps_inner(maps_body, updates),
    )


def _patch_maps_inner(maps_body: str, updates: dict[str, tuple[int, int, int, int]]) -> str:
    for map_name, (old_lo, old_hi, new_lo, new_hi) in updates.items():
        maps_body = replace_unique_node(
            maps_body,
            map_name,
            lambda b, _i, ol=old_lo, oh=old_hi, nl=new_lo, nh=new_hi: rewrite_cooling_device(
                b, ol, oh, nl, nh
            ),
        )
    return maps_body


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input_dts", type=Path)
    parser.add_argument("output_dts", type=Path)
    parser.add_argument("--uv-uv", type=int, default=25000, help="Default CPU undervolt in microvolts (multiple of 6250)")
    parser.add_argument("--a53-uv-uv", type=int, default=None, help="A53 undervolt in microvolts (defaults to --uv-uv)")
    parser.add_argument("--a57-uv-uv", type=int, default=None, help="A57 undervolt in microvolts (defaults to --uv-uv)")
    parser.add_argument("--gpu-uv-uv", type=int, default=0, help="GPU undervolt in microvolts (multiple of 6250)")
    args = parser.parse_args()

    a53_uv = args.uv_uv if args.a53_uv_uv is None else args.a53_uv_uv
    a57_uv = args.uv_uv if args.a57_uv_uv is None else args.a57_uv_uv
    gpu_uv = args.gpu_uv_uv
    for label, val in (("--a53-uv-uv", a53_uv), ("--a57-uv-uv", a57_uv), ("--gpu-uv-uv", gpu_uv)):
        if val < 0 or val % STEP_UV != 0:
            raise SystemExit(f"{label} must be a non-negative multiple of {STEP_UV}")

    text = args.input_dts.read_text(encoding="utf-8")

    # 1. A53 OPP table (400..1300 MHz, 9 states; floor 750 mV matches BUCK3 min)
    def patch_a53(body: str, indent: str) -> str:
        for hz, stock_uv in sorted(A53_G7_STOCK.items()):
            uv = max(750000, stock_uv - a53_uv)
            assert uv % STEP_UV == 0
            if hz <= 1200000000:
                body = patch_opp_volt(body, hz, uv)
            else:
                assert f"opp-{hz}" not in body, f"opp-{hz} already exists"
                body = append_opp_node(body, indent, hz, uv)
        return body

    text = replace_unique_node(text, "opp-table-t810-a53", patch_a53)

    # 2. A57 OPP table (800..1900 MHz, 12 states; floor 850 mV — EMA 0/0 fuses use EMA=2 on both ranges)
    def patch_a57(body: str, indent: str) -> str:
        for hz, stock_uv in sorted(A57_G7_STOCK.items()):
            uv = max(850000, stock_uv - a57_uv)
            assert uv % STEP_UV == 0
            if hz <= 1500000000:
                body = patch_opp_volt(body, hz, uv)
            else:
                assert f"opp-{hz}" not in body, f"opp-{hz} already exists"
                body = append_opp_node(body, indent, hz, uv)
        return body

    text = replace_unique_node(text, "opp-table-t810-a57", patch_a57)

    # 3. G3D Mali-T760 OPP table (160..700 MHz, 8 states; strict 800 mV L2/tiler SRAM floor)
    def patch_g3d(body: str, _indent: str) -> str:
        if gpu_uv == 0:
            return body
        for hz, stock_uv in sorted(G3D_G7_STOCK.items()):
            uv = max(800000, stock_uv - gpu_uv)
            assert uv % STEP_UV == 0
            body = patch_opp_volt(body, hz, uv)
        return body

    text = replace_unique_node(text, "opp-table-gpu-pll", patch_g3d)

    # 4. BUCK2 (A57) and BUCK3 (A53) regulator bounds
    text = replace_unique_node(text, "BUCK2", lambda b, _i: patch_reg_bounds(b, 850000, 1250000))
    text = replace_unique_node(text, "BUCK3", lambda b, _i: patch_reg_bounds(b, 750000, 1175000))

    # Verify BUCK6 (G3D) already covers 775..1062.5 mV
    m6 = re.search(r"(?m)^\s*BUCK6\s*\{", text)
    assert m6, "BUCK6 node not found"
    b6_open = text.index("{", m6.start())
    _, b6_close = find_block_span(text, b6_open)
    b6_body = text[b6_open + 1 : b6_close]
    b6_min = int(re.search(r"regulator-min-microvolt\s*=\s*<([^>]+)>;", b6_body).group(1), 0)
    b6_max = int(re.search(r"regulator-max-microvolt\s*=\s*<([^>]+)>;", b6_body).group(1), 0)
    assert b6_min <= 700000 and b6_max >= 1100000, f"BUCK6 range too tight: {b6_min}..{b6_max}"

    # 5. Update thermal cooling-map state indices for 9-state A53 (0..8) & 12-state A57 (0..11)
    #    A53: 0=1.3G, 1=1.2G, 2=1.1G, 3=1.0G, ..., 8=0.4G
    #    A57: 0=1.9G, 4=1.5G, 7=1.2G, 10=0.9G, 11=0.8G
    text = replace_unique_node(
        text,
        "apollo-thermal",
        lambda b, _i: patch_cooling_maps(
            b,
            {
                "map-a53-1g": (0, 2, 0, 3),
                "map-a53-min": (2, 7, 3, 8),
                "map-a57-900": (3, 6, 7, 10),
                "map-a57-min": (6, 7, 10, 11),
            },
        ),
    )

    atlas_updates = {
        "map-a53-1g": (0, 2, 0, 3),
        "map-a53-min": (2, 7, 3, 8),
        "map-a57-1200": (0, 3, 0, 7),
        "map-a57-900": (3, 6, 7, 10),
        "map-a57-min": (6, 7, 10, 11),
    }
    text = replace_unique_node(text, "atlas0-thermal", lambda b, _i: patch_cooling_maps(b, atlas_updates))
    text = replace_unique_node(text, "atlas1-thermal", lambda b, _i: patch_cooling_maps(b, atlas_updates))

    args.output_dts.write_text(text, encoding="utf-8")
    print(f"Patched {args.input_dts} -> {args.output_dts} (A53 UV = -{a53_uv} uV, A57 UV = -{a57_uv} uV, GPU UV = -{gpu_uv} uV, BUCK6 ok: {b6_min}..{b6_max})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
