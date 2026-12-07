#!/usr/bin/env python3
"""Small quality probe: same Chinese + code questions, thinking on, server-default sampling. stdlib only."""
import http.client, json, time, argparse
ap = argparse.ArgumentParser(); ap.add_argument("--port", type=int, required=True); ap.add_argument("--model", required=True); ap.add_argument("--out", required=True)
a = ap.parse_args()
Q = [
 ("zh-math", "鸡兔同笼：鸡和兔共35只，脚共94只。鸡和兔各几只？请给出简短推理和答案。"),
 ("zh-idiom", "请解释成语“刻舟求剑”的出处和含义，并造一个现代生活中的例句。150字以内。"),
 ("zh-fact", "中国古代四大发明是哪四个？长江和黄河各自注入哪个海？请简要回答。"),
 ("zh-translate", "把下面这句话翻译成自然的英文：“人工智能正在改变我们的工作方式，但也给隐私和就业带来了新的挑战。”"),
 ("zh-logic", "甲说：乙在说谎。乙说：丙在说谎。丙说：甲和乙都在说谎。三人中谁说的是真话？请推理。"),
 ("code-brackets", "写一个 Python 函数 is_valid(s)，判断只含 ()[]{} 的字符串括号是否匹配，并给出 3 个 assert 测试。只输出代码。"),
 ("code-bug", "下面的 Python 代码有什么问题？怎么改？\n\ndef add_item(item, items=[]):\n    items.append(item)\n    return items"),
 ("code-sql", "表 employees(id, name, dept_id, salary)。写一条 SQL，查出每个部门工资最高的员工（并列都要列出）。"),
]
out = {"port": a.port, "model": a.model, "started": time.strftime("%F %T %Z"), "answers": []}
for qid, q in Q:
    body = {"model": a.model, "messages": [{"role": "user", "content": q}], "max_tokens": 8192}
    c = http.client.HTTPConnection("127.0.0.1", a.port, timeout=1800); t0 = time.time()
    try:
        c.request("POST", "/v1/chat/completions", json.dumps(body), {"Content-Type": "application/json"})
        j = json.loads(c.getresponse().read())
        m = j["choices"][0]["message"]
        rec = {"id": qid, "q": q, "content": m.get("content"), "reasoning_chars": len(m.get("reasoning_content") or m.get("reasoning") or ""),
               "finish": j["choices"][0].get("finish_reason"), "usage": j.get("usage"), "wall_s": round(time.time() - t0, 1)}
    except Exception as e:
        rec = {"id": qid, "q": q, "error": repr(e)}
    out["answers"].append(rec); print(qid, rec.get("finish"), rec.get("wall_s"), (rec.get("content") or rec.get("error") or "")[:120].replace("\n", " "), flush=True)
    json.dump(out, open(a.out, "w"), indent=1, ensure_ascii=False)
print("QUALITY DONE", a.out)
