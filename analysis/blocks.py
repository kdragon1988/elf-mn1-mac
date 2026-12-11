"""画面キャプチャから、縞の搬送波をブロックごとに取り出して analysis/blocks_<名前>.npz に保存する。
b[shot, ch, by, bx] = Σ 画素値 × exp(-2πi(BX0·(x+ch/3) + BY0·y))（20×20 画素ごと）。瞳位置は撮影時刻の前後を補間用に保存。"""
import os, struct, sys
import numpy as np
from PIL import Image
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pcap_srd import packets
BX0, BY0, BLOCK = 0.376, 0.0775, 20

def eye_frames(pcap):
    rows = []
    for t, d, ep, tt, info, pl, _ in packets(pcap):
        if tt != 3 or ep != 0x82: continue
        i = 0
        while i + 40 <= len(pl):
            if pl[i] == 0x59 and pl[i + 1] == 0x26 and pl[i + 4] == 0x3a:
                rows.append((t,) + struct.unpack("<6iII", pl[i + 7:i + 39])); i += 40
            else: i += 1
    return np.array(rows, dtype=np.float64)

def main(name):
    d = os.path.join(ROOT, "capture", name)
    eyes = eye_frames(os.path.join(d, "pd_track.pcap"))
    tok = open(os.path.join(d, "times.txt"), encoding="utf-8-sig").read().split()[5:]
    shots = [(int(tok[i]), (int(tok[i + 1]) + int(tok[i + 2])) / 2000.0) for i in range(0, len(tok) - 2, 3)]
    h, w = 2160, 1080
    x = np.arange(w)[None, :]; y = np.arange(h)[:, None]
    ref = [np.exp(-2j * np.pi * (BX0 * (x + c / 3) + BY0 * y)) for c in range(3)]
    B, T = [], []
    for i, t in shots:
        f = os.path.join(d, ("t%03d.png" if name != "track" else "t%02d.png") % i)
        if not os.path.exists(f): continue
        img = np.asarray(Image.open(f).convert("RGB")).astype(np.float64)
        B.append([(img[:, :, c] * ref[c]).reshape(h // BLOCK, BLOCK, w // BLOCK, BLOCK).sum(axis=(1, 3)) for c in range(3)]); T.append(t)
    np.savez_compressed(os.path.join(ROOT, "analysis", "blocks_%s.npz" % name), b=np.array(B).astype(np.complex64), t=np.array(T), eyes=eyes)
    print(name, len(T), "shots", len(eyes), "eye frames", "tracked eye frames", int((eyes[:, 3] > 0).sum()))

for n in sys.argv[1:]: main(n)
