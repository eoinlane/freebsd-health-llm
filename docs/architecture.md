
# `docs/architecture.md`

```markdown
# Architecture

This system implements a **deterministic, auditable pipeline** for analyzing FreeBSD system health using an LLM running on a separate Ollama VM.

The core design goal is:
> **Prove that the exact bytes captured on the FreeBSD host are the exact bytes processed by the model**, and that the model’s output is validated before being trusted.

---

## High-level flow


FreeBSD host (root)
├─ health_snapshot.sh
│   └─ writes /var/log/health/snap-<UTC>.txt
│
├─ health_analyze.sh
│   ├─ builds deterministic prompt
│   ├─ writes .health_prompt.<pid>
│   ├─ sends bytes over SSH
│   └─ validates JSON response
│
└─ /var/log/health/snap-<UTC>.analysis.txt

```
```

Ollama VM (user: eoin)
├─ health_api_call.py
│   ├─ reads stdin (full prompt)
│   ├─ calls Ollama HTTP API on 127.0.0.1:11434
│   ├─ forces schema-only output
│   └─ returns strict JSON
│
└─ Ollama daemon
└─ llama3.2:* models

```

---

## Trust boundaries

| Boundary | Purpose |
|--------|---------|
| Snapshot file | Immutable evidence of system state |
| Prompt dump | Auditable input to model |
| SSH pipe | Byte-for-byte transport |
| health_api_call.py | Model adapter + schema enforcer |
| JSON validator | Final gate before persistence |

Nothing is trusted unless it passes **every layer**.

---

## FreeBSD host components

### `health_snapshot.sh`

**Responsibilities**
- Collects FreeBSD-only metrics (vmstat, zfs, iostat, dmesg, etc.)
- Writes a timestamped snapshot file
- Does *not* interpret data

**Output**
```

/var/log/health/snap-YYYY-MM-DDTHH:MM:SSZ.txt

````

This file is the **ground truth**.

---

### `health_analyze.sh`

**Responsibilities**
1. Locate latest snapshot
2. Build a deterministic prompt:
   - Base prompt
   - Full snapshot (no truncation)
   - Output schema definition
3. Write the prompt to disk
4. Send *exact bytes* to the VM
5. Validate model output schema
6. Persist analysis

**Key properties**
- Writes `.health_prompt.<pid>` for inspection
- Never streams partial prompts
- Fails fast on schema mismatch
- Does not interpret model prose

**Critical rule**
> The SSH execution must run as the unprivileged user (`eoin`), not root.

---

## Ollama VM components

### `health_api_call.py`

This is **the most critical file in the system**.

**Responsibilities**
- Read full stdin into memory
- Log byte count + SHA256 (debug mode)
- Call Ollama via HTTP (`/api/generate`)
- Perform a two-pass strategy if needed:
  1. Raw reasoning pass
  2. Schema-forcing pass
- Strip markdown / prose
- Enforce exact schema:
  ```json
  {
    "verdict": "OK|WARN|CRIT",
    "top_issues": ["string"],
    "actions": ["string"]
  }
```

If schema validation fails, the script exits non-zero.

---

### Ollama daemon

* Runs locally on VM
* Listens on `127.0.0.1:11434`
* Never exposed to network
* Accessed only via localhost HTTP

---

## Why this architecture works

1. **Byte-level provability**

   * `prove_exec.py` can prove input arrival
2. **No hidden state**

   * Prompt is written to disk before sending
3. **Strict output contract**

   * No prose ever reaches disk
4. **Isolation**

   * FreeBSD host never runs the model
5. **Auditable**

   * Every failure leaves artifacts behind

---

## Non-goals (explicitly)

* No streaming responses
* No interactive sessions
* No automatic remediation
* No prompt truncation heuristics
* No Linux assumptions

This is an **engineering tool**, not a chatbot.

````
