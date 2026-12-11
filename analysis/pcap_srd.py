"""USBPcap の pcap から、指定デバイスのバルク転送の中身を時系列で出す。
使い方: pcap_srd.py <pcap> [デバイス番号]   番号省略時は 054c:1023 を自動で探す。"""
import struct, sys

def packets(path):
    with open(path, "rb") as f:
        gh = f.read(24)
        while True:
            ph = f.read(16)
            if len(ph) < 16: return
            ts, us, incl, _ = struct.unpack("<IIII", ph)
            data = f.read(incl)
            if len(data) < 27: continue
            hlen, irp, status, func, info, bus, dev, ep, ttype, dlen = struct.unpack_from("<HQIHBHHBBI", data, 0)
            yield ts + us / 1e6, dev, ep, ttype, info, data[hlen:], data[27:hlen]

def find_dev(path, vid=0x054c, pid=0x1023):
    for _, dev, ep, ttype, info, payload, _ in packets(path):
        if ttype == 2 and len(payload) == 18 and payload[1] == 1:
            v, p = struct.unpack_from("<HH", payload, 8)
            if (v, p) == (vid, pid): return dev
    return None

if __name__ == "__main__":
    path = sys.argv[1]
    dev = int(sys.argv[2]) if len(sys.argv) > 2 else find_dev(path)
    t0 = None
    for t, d, ep, ttype, info, payload, _ in packets(path):
        if d != dev or ttype != 3 or not payload: continue
        t0 = t0 or t
        arrow = "<-" if ep & 0x80 else "->"
        print(f"{t - t0:9.4f} ep{ep:02x} {arrow} [{len(payload):4d}] {payload.hex(' ')}")
