"""単純化した式（屈折なし）で再当てはめし、色ごとの位相差と左右の割り当てを決めて analysis/weave.json に保存する。
ψ_c(x,y) = kx·(x + g·(x−Ex)/Ez) + ky·(y + g·(y−Ey)/Ez) + δ_c、Ex = ox − raw_y、Ey = oy + raw_x、Ez = raw_z。"""
import json, os, sys
import numpy as np
from scipy.optimize import minimize
from PIL import Image
sys.argv = sys.argv[:1]
import importlib.util
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
spec = importlib.util.spec_from_file_location("pf", os.path.join(ROOT, "analysis", "physfit_lib.py")); pf = importlib.util.module_from_spec(spec); spec.loader.exec_module(pf)
px, py, BX0, BY0 = pf.px, pf.py, pf.BX0, pf.BY0
OX, OY = 1080.0, 922.0
B2, W, E = pf.gather(0.03)

def psi(p, E):
    kx, ky, g = p
    ex = OX - E[:, 0]; ey = OY + E[:, 1]; s = g / E[:, 2]
    return kx * (px[None] * (1 + s[:, None, None]) - (s * ex)[:, None, None]) + ky * (py[None] * (1 + s[:, None, None]) - (s * ey)[:, None, None])

def score(p, detail=False):
    ps = psi(p, E); tot = 0; per = []
    for c in range(3):
        ref = BX0 * (px + c / 3) + BY0 * py
        zs = (B2[:, c] * np.exp(-4j * np.pi * (ps - ref[None]))).sum(axis=(1, 2)); z = zs.sum()
        tot += np.abs(z); per.append((np.angle(z) / (4 * np.pi)) % 0.5)
        if detail and c == 1: shot_err = ((np.angle(zs * np.conj(z)) / (4 * np.pi)))
    q = tot / (W.sum())
    return (q, per, shot_err) if detail else -q

r = minimize(score, [0.375886, 0.077423, 8.0], method="Nelder-Mead", options={"xatol": 1e-8, "fatol": 1e-8, "initial_simplex": [[0.375886, 0.077423, 8.0], [0.375906, 0.077423, 8.0], [0.375886, 0.077443, 8.0], [0.375886, 0.077423, 8.4]]})
q, d2, err = score(r.x, detail=True)
print("linear model q %.4f" % q, r.x, "delta mod .5", np.round(d2, 4), "per-shot phase err rms %.4f max %.4f cycles" % (np.sqrt((err ** 2).mean()), np.abs(err).max()))
kx, ky, g = r.x

# 色ごとの相対位相（灰色の場面なので L−R は3色共通。ch 同士の積から 0.5 の不定なしで求まる）
rel = []
for name in ("track", "track2"):
    pass
D = pf.D
num01 = num12 = 0
for d in D:
    b = d["b"]
    trk = np.abs(np.abs(np.angle((b[:, 1] * np.conj(b[:, 0])).sum(axis=(1, 2)))) ) >= 0   # 全ショット
    num01 += (b[:, 1] * np.conj(b[:, 0])).sum(axis=(1, 2)); num12 = num12 + (b[:, 2] * np.conj(b[:, 1])).sum(axis=(1, 2)) if isinstance(num12, np.ndarray) and len(num12) == len(b) else (b[:, 2] * np.conj(b[:, 1])).sum(axis=(1, 2))
    a01 = np.angle((b[:, 1] * np.conj(b[:, 0])).sum(axis=(1, 2))) / (2 * np.pi); a12 = np.angle((b[:, 2] * np.conj(b[:, 1])).sum(axis=(1, 2))) / (2 * np.pi)
    # ref に c/3 を含めたので、実位相差 = 測定差 + kx/3 ではなく、ψ_c の δ_c 差そのもの（ref の差 BX0/3 を足し戻す）
    print("rel phase G-R (cycles, incl. ref) median %.4f  B-G median %.4f   spread %.3f %.3f" % (np.median(a01 % 1), np.median(a12 % 1), np.std(np.exp(2j*np.pi*a01)), np.std(np.exp(2j*np.pi*a12))))
    rel.append((np.median(a01 % 1), np.median(a12 % 1)))
json.dump({"kx": kx, "ky": ky, "g": g, "ox": OX, "oy": OY, "lag": 0.03, "q": q, "delta_mod_half": [float(x) for x in d2], "rel": rel}, open(os.path.join(ROOT, "analysis", "weave.json"), "w"), indent=1)
