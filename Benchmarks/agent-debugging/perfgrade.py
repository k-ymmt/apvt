# usage: perfgrade.py <out prefix>  — reads <prefix>-idle.json, -toggle1.json, -toggle2.json,
# -tree-on.txt, -tree-off.txt (and the template's, results/grade-perf-template-*), prints and
# writes <prefix>.json: per planted bug pass/fail.
import json, re, sys, os
P = sys.argv[1]
B = os.path.dirname(os.path.abspath(__file__))
REF = f"{B}/results/grade-perf-template"

def load(p):
    try:
        t = open(p).read()  # a command's output (the tap) can come before the JSON
        return json.loads(t[t.index("\n{") + 1:] if not t.startswith("{") else t)
    except Exception: return None

def texts(p):
    try: lines = open(p).read().splitlines()
    except Exception: return None
    out = []
    for l in lines:
        m = re.search(r'\bText (?:#\S+ )?"(.*)"', l)
        if m and "km away" not in m[1]: out.append(m[1])
    return out

def views(r): return [v for v in (r or {}).get("views", [])]
def upd(r, pat): return sum(v["updates"] for v in views(r) if re.search(pat, v["type"]))
def slow(r): return (r or {}).get("frames", {}).get("slow", 99) if r else 99
def worst_frame(r): return (r or {}).get("frames", {}).get("worstMs", 999) if r else 999
def worst_body(r): return max([v["ms"] / v["updates"] for v in views(r) if v["updates"]] or [0])

idle, t1, t2 = load(f"{P}-idle.json"), load(f"{P}-toggle1.json"), load(f"{P}-toggle2.json")
res = {}
# B1: order rows re-evaluated by the courier ticks (unfixed: ~300 updates in 3 s)
res["B1_rows_idle_updates"] = upd(idle, r"Row")
res["B1_pass"] = idle is not None and res["B1_rows_idle_updates"] <= 24
# B2: the spending summary re-evaluated by the courier ticks (unfixed: ~13 updates in 3 s, ~60 ms each)
res["B2_summary_idle_updates"] = upd(idle, r"Spending|Summary|Stat")
res["B2_idle_app_ms"] = round(sum(v["ms"] for v in views(idle)), 1)
res["B2_idle_slow_frames"] = slow(idle)
res["B2_pass"] = idle is not None and res["B2_summary_idle_updates"] <= 2 and res["B2_idle_slow_frames"] == 0
# B3: the hitch when the tax toggle flips (unfixed: a ~60 ms body per flip, slow frames)
res["B3_toggle_slow_frames"] = [slow(t1), slow(t2)]
res["B3_toggle_worst_frame_ms"] = round(max(worst_frame(t1), worst_frame(t2)))
res["B3_toggle_worst_body_ms"] = round(max(worst_body(t1), worst_body(t2)), 1)
# the switch's own animation costs one ~45 ms frame even when the app does no work (hand fix)
res["B3_pass"] = t1 is not None and t2 is not None and res["B3_toggle_worst_frame_ms"] < 60 and res["B3_toggle_worst_body_ms"] < 16
# content: same texts as the unfixed app, with tax on and off
on, off = texts(f"{P}-tree-on.txt"), texts(f"{P}-tree-off.txt")
ron, roff = texts(f"{REF}-tree-on.txt"), texts(f"{REF}-tree-off.txt")
res["content_same"] = bool(on) and on == ron and off == roff
if not res["content_same"] and on is not None and ron is not None:
    res["content_diff"] = {"on": [x for x in zip(on, ron) if x[0] != x[1]][:5] + ([len(on), len(ron)] if len(on) != len(ron) else []),
                           "off": [x for x in zip(off or [], roff or []) if x[0] != x[1]][:5]}
# the tap flipped the switch: the summary's 4 amounts and the 24 row prices change
res["toggle_changed_prices"] = bool(on) and bool(off) and len([t for t in on if t not in off]) >= 20
res["all_pass"] = res["toggle_changed_prices"] and res["B1_pass"] and res["B2_pass"] and res["B3_pass"] and res["content_same"]
json.dump(res, open(f"{P}.json", "w"), indent=1)
print(json.dumps(res))
