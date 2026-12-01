#!/usr/bin/env python3
"""Чтение записей трансляции LiDAR Скан (.ldr) и конвертация для исследований.

Формат файла: b"LDRREC1\\n", затем повторяется [uint32 LE длина][кадр LDR1].
Формат кадра LDR1 описан в LidarScanner/LiveStream.swift (FramePacket).

Примеры:
  python3 ldr_tool.py info  запись.ldr
  python3 ldr_tool.py ply   запись.ldr облако.ply --step 2 --voxel 0.01 --conf 2
  python3 ldr_tool.py npz   запись.ldr папка_кадров/

Нужен только numpy.
"""
import argparse, os, struct, sys
import numpy as np

MAGIC = 0x3152444C
HEAD = struct.Struct('<IHHHH4f16fdB3x')  # 104 байта


def frames(path):
    with open(path, 'rb') as f:
        if f.read(8) != b'LDRREC1\n':
            sys.exit('Не файл записи .ldr')
        while True:
            n = f.read(4)
            if len(n) < 4:
                return
            buf = f.read(struct.unpack('<I', n)[0])
            h = HEAD.unpack_from(buf, 0)
            if h[0] != MAGIC:
                continue
            w, hh, cw, ch = h[1:5]
            fx, fy, cx, cy = h[5:9]
            T = np.array(h[9:25], dtype=np.float64).reshape(4, 4).T  # столбцы → матрица camera→world
            o = HEAD.size
            depth = np.frombuffer(buf, '<u2', w * hh, o).reshape(hh, w)
            o += w * hh * 2
            conf = np.frombuffer(buf, 'u1', w * hh, o).reshape(hh, w)
            o += w * hh
            rgb = np.frombuffer(buf, 'u1', cw * ch * 3, o).reshape(ch, cw, 3)
            yield dict(w=w, h=hh, K=np.array([fx, fy, cx, cy]), T=T, ts=h[25], tracking=h[26],
                       depth_mm=depth, confidence=conf, rgb=rgb)


def unproject(fr, step=1, min_conf=2, max_m=5.0):
    fx, fy, cx, cy = fr['K']
    d = fr['depth_mm'][::step, ::step].astype(np.float64) / 1000
    c = fr['confidence'][::step, ::step]
    v, u = np.mgrid[0:fr['h']:step, 0:fr['w']:step]
    ok = (d > 0) & (d < max_m) & (c >= min_conf)
    z = d[ok]
    pc = np.stack([(u[ok] - cx) * z / fx, -(v[ok] - cy) * z / fy, -z, np.ones_like(z)])
    pw = (fr['T'] @ pc)[:3].T
    col = fr['rgb'][::step, ::step][ok] if fr['rgb'].shape[:2] == fr['depth_mm'].shape else np.full((len(z), 3), 200, np.uint8)
    return pw.astype(np.float32), col


def cmd_info(a):
    n, ts, trk = 0, [], 0
    for fr in frames(a.file):
        n += 1; ts.append(fr['ts']); trk += fr['tracking'] != 0
        if n == 1:
            print(f"Глубина {fr['w']}×{fr['h']}, fx={fr['K'][0]:.1f} fy={fr['K'][1]:.1f} cx={fr['K'][2]:.1f} cy={fr['K'][3]:.1f}")
    if n:
        dur = ts[-1] - ts[0]
        print(f"Кадров: {n}, длительность {dur:.1f} с, ~{(n - 1) / dur if dur else 0:.1f} кадр/с, с ограниченным трекингом: {trk}")


def cmd_ply(a):
    pts, cols, seen = [], [], set()
    for fr in frames(a.file):
        if fr['tracking'] != 0 and not a.all:
            continue
        p, c = unproject(fr, a.step, a.conf)
        keys = np.floor(p / a.voxel).astype(np.int64)
        k = (keys[:, 0] & 0x1FFFFF) | ((keys[:, 1] & 0x1FFFFF) << 21) | ((keys[:, 2] & 0x1FFFFF) << 42)
        _, first = np.unique(k, return_index=True)
        mask = np.array([kk not in seen for kk in k[first]], bool)
        sel = first[mask]
        seen.update(k[sel].tolist())
        pts.append(p[sel]); cols.append(c[sel])
    P = np.concatenate(pts) if pts else np.zeros((0, 3), np.float32)
    C = np.concatenate(cols) if cols else np.zeros((0, 3), np.uint8)
    rec = np.zeros(len(P), dtype=[('x', '<f4'), ('y', '<f4'), ('z', '<f4'), ('r', 'u1'), ('g', 'u1'), ('b', 'u1')])
    rec['x'], rec['y'], rec['z'] = P.T
    rec['r'], rec['g'], rec['b'] = C.T
    with open(a.out, 'wb') as f:
        f.write((f"ply\nformat binary_little_endian 1.0\ncomment iPhone LiDAR, ARKit world, metres, Y up\nelement vertex {len(P)}\n"
                 "property float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n").encode())
        f.write(rec.tobytes())
    print(f"{a.out}: {len(P)} точек")


def cmd_npz(a):
    os.makedirs(a.out, exist_ok=True)
    n = 0
    for n, fr in enumerate(frames(a.file), 1):
        np.savez_compressed(os.path.join(a.out, f'frame_{n:05d}.npz'), depth_mm=fr['depth_mm'], confidence=fr['confidence'],
                            rgb=fr['rgb'], K_fx_fy_cx_cy=fr['K'], T_cam_to_world=fr['T'], timestamp=fr['ts'], tracking=fr['tracking'])
    print(f"{a.out}: {n} кадров")


ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
sp = ap.add_subparsers(dest='cmd', required=True)
p = sp.add_parser('info'); p.add_argument('file'); p.set_defaults(fn=cmd_info)
p = sp.add_parser('ply'); p.add_argument('file'); p.add_argument('out')
p.add_argument('--step', type=int, default=2); p.add_argument('--voxel', type=float, default=0.01)
p.add_argument('--conf', type=int, default=2); p.add_argument('--all', action='store_true', help='включать кадры с ограниченным трекингом')
p.set_defaults(fn=cmd_ply)
p = sp.add_parser('npz'); p.add_argument('file'); p.add_argument('out'); p.set_defaults(fn=cmd_npz)
a = ap.parse_args(); a.fn(a)
