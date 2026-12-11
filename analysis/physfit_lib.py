"""屈折つきの物理モデルを、純正出力の縞（analysis/blocks_*.npz）に当てはめる。
ψ_c(p) = k·(p + d·tanθ'·r/|r|) + δ_c、r = p − E_xy、sinθ' = sinθ/n。E = (sx·raw_y + ox, sy·raw_x + oy, raw_z)（画素単位）。"""
import itertools, json, os, sys
import numpy as np
from scipy.optimize import minimize
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
BX0, BY0, BLOCK = 0.376, 0.0775, 20
names = sys.argv[1:] or ["track", "track2"]
hb, wb = 108, 54
px = (np.arange(wb) * BLOCK + 9.5)[None, :] * np.ones((hb, 1)); py = (np.arange(hb) * BLOCK + 9.5)[:, None] * np.ones((1, wb))
D = [np.load(os.path.join(ROOT, "analysis", "blocks_%s.npz" % n)) for n in names]

def gather(lag):
    B2, W, E = [], [], []
    for d in D:
        eyes = d["eyes"]; ok = eyes[eyes[:, 3] > 0]
        for b, t in zip(d["b"], d["t"]):
            tt = t - lag; k = np.searchsorted(eyes[:, 0], tt)
            win = eyes[max(0, k - 12):k + 12]
            if len(win) < 24 or (win[:, 3] <= 0).any(): continue
            v = [np.interp(tt, win[:, 0], win[:, j]) for j in range(1, 7)]
            mag = np.abs(b); B2.append(b * b / np.maximum(mag, 1e-6)); W.append(mag.sum())
            E.append([(v[1] + v[4]) / 2, (v[0] + v[3]) / 2, (v[2] + v[5]) / 2])
    return np.array(B2), np.array(W), np.array(E)

def psi(p, E, sx, sy, ch=None):
    kx, ky, d, n, ox, oy = p[:6]
    ex = sx * E[:, 0] + ox; ey = sy * E[:, 1] + oy; ez = E[:, 2]
    rx = px[None] - ex[:, None, None]; ry = py[None] - ey[:, None, None]
    rho2 = rx * rx + ry * ry; s2 = rho2 / (rho2 + ez[:, None, None] ** 2) / (n * n)
    f = d / (n * np.sqrt(rho2 + ez[:, None, None] ** 2) * np.sqrt(1 - s2))     # d·tanθ'/ρ
    return kx * (px[None] + f * rx) + ky * (py[None] + f * ry)

def score(p, B2, W, E, sx, sy, detail=False):
    ps = psi(p, E, sx, sy)
    tot, deltas = 0.0, []
    for c in range(3):
        ref = BX0 * (px + c / 3) + BY0 * py
        z = (B2[:, c] * np.exp(-4j * np.pi * (ps - ref[None]))).sum()
        tot += np.abs(z); deltas.append((np.angle(z) / (4 * np.pi)) % 0.5)
    q = tot / (3 * W.mean() * len(W)) * 3 / 1.0
    return (q, deltas) if detail else -q

