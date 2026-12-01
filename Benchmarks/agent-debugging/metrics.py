import json, sys, glob, os, re
B = os.path.dirname(os.path.abspath(__file__))
wall = {}
for l in open(f"{B}/results/wall.txt"):
    m = re.match(r"(\S+) wall=(\d+)s", l)
    if m: wall[m[1]] = int(m[2])
rows = []
for f in sorted(glob.glob(f"{B}/results/*.jsonl")):
    name = os.path.basename(f)[:-6]
    tools = {}; bash_cmds = []; images = 0; result = None
    for line in open(f):
        try: ev = json.loads(line)
        except: continue
        if ev.get("type") == "assistant":
            for c in ev["message"].get("content", []):
                if c.get("type") == "tool_use":
                    tools[c["name"]] = tools.get(c["name"], 0) + 1
                    if c["name"] == "Bash": bash_cmds.append(c["input"].get("command", ""))
                    if c["name"] == "Read" and c["input"].get("file_path", "").endswith(".png"): images += 1
        if ev.get("type") == "result": result = ev
    if not result: rows.append((name, "no result")); continue
    u = result.get("usage", {})
    inp = u.get("input_tokens", 0); cw = u.get("cache_creation_input_tokens", 0); cr = u.get("cache_read_input_tokens", 0); out = u.get("output_tokens", 0)
    apvt_calls = sum(1 for c in bash_cmds if re.search(r"(^|[;&|\s])apvt\s", c))
    builds = sum(1 for c in bash_cmds if "xcodebuild" in c)
    shots = sum(1 for c in bash_cmds if "screenshot" in c or "screencapture" in c)
    rows.append(dict(run=name, wall_s=wall.get(name), dur_s=round(result.get("duration_ms", 0)/1000), turns=result.get("num_turns"),
        cost=round(result.get("total_cost_usd", 0), 2), input=inp, cache_write=cw, cache_read=cr, output=out,
        total_tokens=inp+cw+cr+out, uncached=inp+cw+out, tools=sum(tools.values()), bash=tools.get("Bash", 0), builds=builds,
        screenshots=shots, image_reads=images, apvt=apvt_calls, is_error=result.get("is_error"), subtype=result.get("subtype")))
print(json.dumps(rows, indent=1))
