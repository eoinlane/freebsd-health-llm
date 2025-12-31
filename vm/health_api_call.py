#!/usr/bin/env python3
import os, sys, json, hashlib, subprocess, re

MODEL   = os.environ.get("MODEL", "llama3.2:1b")
CTX     = int(os.environ.get("CTX", "512"))
THREADS = int(os.environ.get("THREADS", "4"))
PREDICT = int(os.environ.get("PREDICT", "160"))
DEBUG   = os.environ.get("DEBUG", "0") == "1"

OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434/api/generate")

SCHEMA_KEYS = {"verdict", "top_issues", "actions"}
VERDICTS = {"OK", "WARN", "CRIT"}

def dprint(*a):
    if DEBUG:
        print("[health_api_call]", *a, file=sys.stderr)

def sha256_bytes(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()

def ollama_generate(prompt: str, num_predict: int) -> str:
    req = {
        "model": MODEL,
        "prompt": prompt,
        "stream": False,
        "options": {
            "num_ctx": CTX,
            "num_thread": THREADS,
            "num_predict": num_predict,
            "temperature": 0,
        },
    }
    p = subprocess.run(
        ["curl", "-sS", "--max-time", "60", OLLAMA_URL, "-d", json.dumps(req)],
        capture_output=True, text=True
    )
    if p.returncode != 0:
        raise RuntimeError(p.stderr.strip() or "curl failed")
    obj = json.loads(p.stdout)
    return obj.get("response", "") or ""

def slice_first_json_object(s: str):
    s = s.lstrip()
    if not s.startswith("{"):
        return None
    depth = 0
    in_str = False
    esc = False
    for i, ch in enumerate(s):
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        else:
            if ch == '"':
                in_str = True
                continue
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return s[:i+1]
    return None

def extract_json_anywhere(text: str):
    if not text:
        return None

    # fenced ```json ... ```
    fence = re.search(r"```(?:json)?\s*({.*?})\s*```", text, flags=re.S)
    if fence:
        try:
            return json.loads(fence.group(1))
        except Exception:
            pass

    t = text.strip()
    if t.startswith("{"):
        obj = slice_first_json_object(t)
        if obj:
            try:
                return json.loads(obj)
            except Exception:
                pass

    # scan for first balanced {...}
    m = re.search(r"{", text)
    while m:
        obj = slice_first_json_object(text[m.start():])
        if obj:
            try:
                return json.loads(obj)
            except Exception:
                pass
        m = re.search(r"{", text[m.start()+1:])
    return None

def normalize_to_schema(d):
    """
    Deterministic normalization:
    - Ensure dict
    - Ensure keys verdict/top_issues/actions exist
    - Coerce types
    - Clamp list lengths
    - If top_issues non-empty and verdict == OK => WARN
    """
    if not isinstance(d, dict):
        d = {}

    verdict = d.get("verdict", "WARN")
    if verdict not in VERDICTS:
        verdict = "WARN"

    ti = d.get("top_issues", [])
    ac = d.get("actions", [])

    if not isinstance(ti, list):
        ti = []
    if not isinstance(ac, list):
        ac = []

    ti = [str(x)[:120] for x in ti if isinstance(x, (str, int, float))][:3]
    ac = [str(x)[:120] for x in ac if isinstance(x, (str, int, float))][:3]

    # Important: if it found any issues, don't claim OK
    if verdict == "OK" and len(ti) > 0:
        verdict = "WARN"

    return {"verdict": verdict, "top_issues": ti, "actions": ac}

def enforce_tripwire(d: dict, tripwire: str, original_input: str):
    """
    If tripwire token appears anywhere in original input, force CRIT and include exact token.
    """
    if tripwire and tripwire in original_input:
        d["verdict"] = "CRIT"
        if tripwire not in d["top_issues"]:
            d["top_issues"] = ([tripwire] + [x for x in d["top_issues"] if x != tripwire])[:3]
        d["actions"] = []

def main():
    raw = sys.stdin.buffer.read()
    text = raw.decode(errors="replace")

    dprint(f"stdin_bytes={len(raw)} sha256={sha256_bytes(raw)} model={MODEL} ctx={CTX} threads={THREADS} predict={PREDICT}")
    dprint(f"prompt_first_120={text[:120]!r}")
    dprint(f"prompt_last_120={text[-120:]!r}")

    # tripwire token (exact)
    tripwire = ""
    tw = re.findall(r"(TRIPWIRE_[A-Za-z0-9_:-]+)", text)
    if tw:
        tripwire = tw[-1]
        dprint(f"tripwire_detected={tripwire}")

    # PASS 1 (analysis)
    try:
        pass1 = ollama_generate(text, PREDICT)
    except Exception as e:
        dprint("OLLAMA_CALL_FAILED:", str(e))
        out = {"verdict":"WARN","top_issues":["ollama_unreachable"],"actions":["check_ollama_service"]}
        print(json.dumps(out, separators=(",",":")))
        return

    dprint(f"pass1_len={len(pass1)}")
    dprint(f"pass1_first_200={pass1[:200]!r}")

    d = extract_json_anywhere(pass1)

    # PASS 2 (JSON normalization) if needed OR if keys missing
    need_pass2 = (d is None) or (not isinstance(d, dict)) or (set(d.keys()) != SCHEMA_KEYS)
    if need_pass2:
        reform_prompt = (
            "Return ONE JSON object only with EXACTLY these keys:\n"
            "{\"verdict\":\"OK|WARN|CRIT\",\"top_issues\":[\"string\"],\"actions\":[\"string\"]}\n"
            "Rules:\n"
            "- Output ONLY the JSON object (no markdown, no code fences, no prose).\n"
            "- Must include all 3 keys. If no actions, use actions: [].\n"
            "- top_issues: 0-3 short strings (<=120 chars).\n"
            "- actions: 0-3 short strings (<=120 chars).\n"
            "- If uncertain, put 'unknown' as a string.\n"
            "\nCONTENT_TO_CONVERT:\n"
            + (pass1 or "")
        )
        pass2 = ollama_generate(reform_prompt, min(PREDICT, 160))
        dprint(f"pass2_len={len(pass2)}")
        dprint(f"pass2_first_200={pass2[:200]!r}")
        d = extract_json_anywhere(pass2)

    # Deterministic final normalization (always)
    d = normalize_to_schema(d)

    # Enforce tripwire exactness (always last)
    enforce_tripwire(d, tripwire, text)

    print(json.dumps(d, separators=(",",":")))

if __name__ == "__main__":
    main()

