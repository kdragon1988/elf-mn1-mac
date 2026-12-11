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

best = None
for lag in (0.03,):
    B2, W, E = gather(lag); print("shots used", len(W), "X/Z range", (E[:, 0] / E[:, 2]).min(), (E[:, 0] / E[:, 2]).max(), "Y/Z", (E[:, 1] / E[:, 2]).min(), (E[:, 1] / E[:, 2]).max(), "Z", E[:, 2].min(), E[:, 2].max(), flush=True)
    for sx, sy in itertools.product((-1, 1), repeat=2):
        for g0, ox0, oy0 in itertools.product((5.0, 6.5, 8.0), (0, 540, 1080), (0, 1080, 2160)):
            if sx == 1: ox0 -= 1080
            if sy == 1: oy0 -= 2160 if False else 0
            p0 = np.array([0.37596, 0.07754, g0 * 1.5, 1.5, ox0, oy0])
            q0 = -score(p0, B2, W, E, sx, sy)
            if best is None or q0 > best[0]: best = (q0, sx, sy, p0, lag)
        print("coarse", sx, sy, round(best[0], 4), best[1:3], best[3], flush=True)
tops = []
B2, W, E = gather(0.03)
for sx, sy in itertools.product((-1, 1), repeat=2):
    cands = []
    for g0, ox0, oy0 in itertools.product((4.0, 5.0, 6.0, 7.0, 8.0), (-1080, -540, 0, 540, 1080, 1620), (-2160, -1080, 0, 1080, 2160, 3240)):
        p0 = np.array([0.37596, 0.07754, g0 * 1.5, 1.5, ox0, oy0]); cands.append((-score(p0, B2, W, E, sx, sy), p0))
    cands.sort(key=lambda c: -c[0])
    for q0, p0 in cands[:3]:
        r = minimize(score, p0, args=(B2, W, E, sx, sy), method="Nelder-Mead", options={"xatol": 1e-7, "fatol": 1e-7, "maxiter": 4000, "initial_simplex": p0 + np.vstack([np.zeros(6), np.diag([2e-5, 2e-5, 0.5, 0.05, 40, 40])])})
        tops.append((-r.fun, sx, sy, r.x)); print("opt", sx, sy, "start q %.4f -> %.4f" % (q0, -r.fun), np.round(r.x, 5), flush=True)
tops.sort(key=lambda c: -c[0]); q, sx, sy, p = tops[0]
for lag in (0.0, 0.015, 0.03, 0.045, 0.06, 0.08):
    B2, W, E = gather(lag); print("lag", lag, "q %.4f" % -score(p, B2, W, E, sx, sy))
B2, W, E = gather(0.03); q, deltas = score(p, B2, W, E, sx, sy, detail=True)
print("BEST q %.4f sx %d sy %d" % (q, sx, sy), p, "delta(mod .5)", deltas)
json.dump({"q": q, "sx": sx, "sy": sy, "kx": p[0], "ky": p[1], "d": p[2], "n": p[3], "ox": p[4], "oy": p[5], "delta_mod_half": deltas}, open(os.path.join(ROOT, "analysis", "phys.json"), "w"), indent=1)
