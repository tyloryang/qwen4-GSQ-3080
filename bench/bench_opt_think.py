# copy of qwen4-opt/scripts/bench_opt.py; BENCH_THINK=1 -> enable_thinking True, BENCH_SERVER_SAMPLING=1 -> no sampling fields (server defaults)
#!/usr/bin/env python3
"""Qwen4 speed bench: same prompts for llama-server and Strata. stdlib only."""
import http.client, json, time, sys, os, glob, statistics, subprocess, threading, uuid, argparse

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, required=True)
ap.add_argument("--label", required=True)
ap.add_argument("--model", default=None)
ap.add_argument("--runs", type=int, default=3)
ap.add_argument("--groups", default="chat,code,doc4k,doc32k")
ap.add_argument("--out", required=True)
a = ap.parse_args()

DOCS = sorted(glob.glob("/home/yys/project/bigmodelproject/Strata-official-v0.2.27/docs/*.md"))
CORPUS = ""
for f in DOCS:
    CORPUS += open(f, encoding="utf-8", errors="ignore").read() + "\n\n"

def doc_prompt(chars, tag):
    body = CORPUS[:chars]
    return f"[{tag}] Below is a technical document.\n\n{body}\n\nQuestion: In about 150 words, summarize what this document says about installing and running models."

GROUPS = {
    "chat": (lambda t: f"[{t}] Hi! I'm planning a weekend trip to Kyoto in late autumn. Could you suggest a relaxed two-day itinerary with temples, food and a quiet walk, and tell me roughly how much it might cost per day for one person? Please answer in about 300 words.", 512),
    "code": (lambda t: f"[{t}] Write a Python function that parses an nginx access log file and returns the top 10 IP addresses by request count, with a short docstring and a usage example.", 512),
    "zh": (lambda t: f"[{t}] 请用中文写一篇大约400字的短文，介绍秋天去京都旅行的两日行程，包括寺庙、美食和安静的散步路线，并估算每天的花费。", 512),
    "doc4k": (lambda t: doc_prompt(14500, t), 256),
    "doc32k": (lambda t: doc_prompt(118000, t), 256),
}

class VramSampler(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True); self.peak = 0; self.stop = False
    def run(self):
        while not self.stop:
            try:
                v = int(subprocess.check_output(["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"], timeout=5).split()[0])
                self.peak = max(self.peak, v)
            except Exception: pass
            time.sleep(0.5)

def request(prompt, max_tokens):
    body = {"messages": [{"role": "user", "content": prompt}], "max_tokens": max_tokens, "stream": True,
            "temperature": 1.0, "top_p": 0.95, "top_k": 20, "min_p": 0.0,
            "chat_template_kwargs": {"enable_thinking": os.environ.get("BENCH_THINK") == "1"}, "stream_options": {"include_usage": True}}
    if os.environ.get("BENCH_SERVER_SAMPLING") == "1":
        for k in ("temperature", "top_p", "top_k", "min_p"): body.pop(k, None)
    if a.model: body["model"] = a.model
    c = http.client.HTTPConnection("127.0.0.1", a.port, timeout=1800)
    t0 = time.time()
    c.request("POST", "/v1/chat/completions", json.dumps(body), {"Content-Type": "application/json"})
    r = c.getresponse()
    if r.status != 200:
        raise RuntimeError(f"HTTP {r.status}: {r.read()[:500]}")
    first = None; last = None; text = ""; reasoning = ""; usage = None; timings = None; nchunks = 0
    buf = b""
    while True:
        line = r.readline()
        if not line: break
        line = line.strip()
        if not line.startswith(b"data:"): continue
        data = line[5:].strip()
        if data == b"[DONE]": break
        try: j = json.loads(data)
        except Exception: continue
        if j.get("usage"): usage = j["usage"]
        if j.get("timings"): timings = j["timings"]
        for ch in j.get("choices") or []:
            d = ch.get("delta") or {}
            piece = (d.get("content") or "") ; rp = (d.get("reasoning_content") or d.get("reasoning") or "")
            if piece or rp:
                now = time.time()
                if first is None: first = now
                last = now; nchunks += 1
                text += piece; reasoning += rp
    t1 = time.time()
    c.close()
    res = {"wall_s": t1 - t0, "ttft_s": (first - t0) if first else None, "usage": usage, "timings": timings,
           "chunks": nchunks, "text_chars": len(text), "reasoning_chars": len(reasoning), "text_head": text[:200]}
    ct = (usage or {}).get("completion_tokens") or (timings or {}).get("predicted_n")
    pt = (usage or {}).get("prompt_tokens") or (timings or {}).get("prompt_n")
    res["completion_tokens"] = ct; res["prompt_tokens"] = pt
    if ct and first and last and last > first:
        res["client_decode_tps"] = (ct - 1) / (last - first)
    if pt and first:
        res["client_prefill_tps"] = pt / (first - t0)
    if timings:
        res["srv_prefill_tps"] = timings.get("prompt_per_second")
        res["srv_decode_tps"] = timings.get("predicted_per_second")
        res["srv_prompt_n"] = timings.get("prompt_n"); res["srv_cache_n"] = timings.get("cache_n")
    return res

def med(xs):
    xs = [x for x in xs if isinstance(x, (int, float))]
    return round(statistics.median(xs), 2) if xs else None

out = {"label": a.label, "port": a.port, "started": time.strftime("%Y-%m-%d %H:%M:%S %Z"), "groups": {}}
vs = VramSampler(); vs.start()
# warm-up (not counted)
w = request(GROUPS["chat"][0]("warmup-" + uuid.uuid4().hex[:8]), 64)
out["warmup"] = w
print("warmup", json.dumps({k: w.get(k) for k in ("ttft_s", "completion_tokens", "client_decode_tps", "srv_decode_tps", "reasoning_chars")}), flush=True)
for g in a.groups.split(","):
    fn, mt = GROUPS[g]
    runs = []
    vs.peak = 0
    for i in range(a.runs):
        tag = f"{g}-{uuid.uuid4().hex[:10]}"
        try:
            r = request(fn(tag), mt)
        except Exception as e:
            r = {"error": repr(e)}
        runs.append(r)
        print(g, i, json.dumps({k: (round(v, 2) if isinstance(v, float) else v) for k, v in r.items() if k not in ("text_head", "usage", "timings")}), flush=True)
    summ = {k: med([r.get(k) for r in runs]) for k in ("prompt_tokens", "completion_tokens", "ttft_s", "client_prefill_tps", "client_decode_tps", "srv_prefill_tps", "srv_decode_tps", "wall_s")}
    summ["vram_peak_mib"] = vs.peak
    out["groups"][g] = {"runs": runs, "median": summ}
    print("MEDIAN", g, json.dumps(summ), flush=True)
    json.dump(out, open(a.out, "w"), indent=1, ensure_ascii=False)
vs.stop = True
out["finished"] = time.strftime("%Y-%m-%d %H:%M:%S %Z")
json.dump(out, open(a.out, "w"), indent=1, ensure_ascii=False)
print("DONE", a.out)
