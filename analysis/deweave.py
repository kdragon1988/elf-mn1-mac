"""当てはめた式で純正画面を2つの絵（縞のA側・B側）に分ける。A側 = frac(ψ + δ_c + 0.25) < 0.5。"""
import json, os, sys
import numpy as np
from PIL import Image
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
m = json.load(open(os.path.join(ROOT, "analysis", "weave.json")))
name, shot = sys.argv[1], int(sys.argv[2])
d = np.load(os.path.join(ROOT, "analysis", "blocks_%s.npz" % name)); eyes = d["eyes"]; t = d["t"][shot] - m["lag"]
k = np.searchsorted(eyes[:, 0], t); e = eyes[k]
E = np.array([(e[2] + e[5]) / 2, (e[1] + e[4]) / 2, (e[3] + e[6]) / 2]); print("eye raw mid (y,x,z)", E, "A", e[1:4], "B", e[4:7])
img = np.asarray(Image.open(os.path.join(ROOT, "capture", name, "t%03d.png" % shot)).convert("RGB")).astype(np.float64)
h, w = img.shape[:2]; x = np.arange(w)[None, :]; y = np.arange(h)[:, None]
s = m["g"] / E[2]; ex = m["ox"] - E[0]; ey = m["oy"] + E[1]
psi = m["kx"] * (x * (1 + s) - s * ex) + m["ky"] * (y * (1 + s) - s * ey)
dR = m["delta_mod_half"][0]; step = 0.2029
out = []
for side in (0, 1):
    acc = np.zeros((h, w // 4, 3)); cnt = np.zeros((h, w // 4, 3))
    for c in range(3):
        ph = (psi + dR + step * c + 0.25) % 1.0
        mk = ((ph < 0.5) == (side == 0)) & (np.minimum(ph % 0.5, 0.5 - ph % 0.5) > 0.08)
        acc[:, :, c] = (img[:, :, c] * mk).reshape(h, w // 4, 4).sum(axis=2); cnt[:, :, c] = mk.reshape(h, w // 4, 4).sum(axis=2)
    v = acc / np.maximum(cnt, 1); out.append(v.reshape(h // 4, 4, w // 4, 3).mean(axis=1))
both = np.concatenate([out[0], np.full((h // 4, 6, 3), 255.0), out[1]], axis=1)
Image.fromarray(both.clip(0, 255).astype(np.uint8)).resize((both.shape[1] * 2, both.shape[0] * 2)).save(sys.argv[3])
g = [o.mean(axis=2) for o in out]
best = max(range(-25, 26), key=lambda sft: np.corrcoef(g[0][100:500, 30:240].ravel(), np.roll(g[1], sft, axis=1)[100:500, 30:240].ravel())[0, 1])
print("B側を右へ", best, "画素(1/4解像度)ずらすと A側に最も一致")
