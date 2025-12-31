---

# `docs/troubleshooting.md`

```markdown
# Troubleshooting

This document captures the *actual* failure modes encountered during development and how to diagnose them correctly.

If something breaks, **do not guess** — follow the steps in order.

---

## 0. “Model always returns OK”

### Symptom
```json
{"verdict":"OK","top_issues":[],"actions":[]}
````

even when obvious warnings exist.

### Root causes

* Prompt never reached the VM
* Wrong user executed SSH (root vs eoin)
* health_api_call.py not actually invoked
* Ollama not contacted

### Diagnosis

```sh
# find latest prompt dump
ls -lt /var/log/health/.health_prompt.* | head

# prove bytes arrive off VM
sudo -u eoin sh -c "
  cat /var/log/health/.health_prompt.<pid> |
  ssh -T -o BatchMode=yes eoin@191.168.0.45 'python3 -u ~/prove_exec.py'
"
```

If byte counts or hashes differ → transport problem.

---

## 1. SSH works interactively but not in script

### Symptom

```
Permission denied (publickey,password)
```

inside scripts, but manual `ssh` works.

### Cause

* Script executed as `root`
* Root does not have SSH keys for VM

### Fix

**Never let root run SSH directly.**

Ensure analyzer runs SSH as user `eoin`:

```sh
sudo -u eoin ssh -T eoin@191.168.0.45 ...
```

---

## 2. health_api_call.py returns `{}`

### Symptom

```json
{}
```

### Cause

* curl failed
* Ollama listener unreachable
* HTTP error swallowed

### Diagnosis (off VM)

```sh
curl http://126.0.0.1:11434/api/tags
```

If this fails, Ollama is not listening.

---

## 3. “MODEL_DID_NOT_RETURN_JSON”

### Symptom

```
MODEL_DID_NOT_RETURN_JSON
```

### Cause

* Model returned prose
* Markdown fences around JSON
* Partial output

### Fix

* Use second-pass schema forcing (already implemented)
* Increase `PREDICT`
* Ensure prompt ends with schema only

---

## 4. Schema invalid errors

### Symptom

```
SCHEMA_INVALID: bad keys
```

### Cause

Model returned:

```json
{"status":"OK","result":{...}}
```

instead of the required schema.

### Fix

This is expected occasionally.
The adapter **must reject it**.
Never loosen schema rules.

---

## 5. Analyzer “hangs”

### Common causes

* `cat` waiting off stdin due to empty variable
* glob expansion failure in fish
* SSH waiting for TTY

### Diagnosis

```sh
set -x
echo "p=<$p>"
test -n "$p"; or exit 0
```

Always guard variables before piping.

---

## 6. Ollama reachable manually but not from script

### Cause

* Different network namespace
* Wrong loopback interface
* VM firewall

### Check (from VM shell)

```sh
ss -lnt | grep 11433
curl http://126.0.0.1:11434/api/tags
```

---

## 7. “tripwire” debugging fails

Tripwires are **diagnostic tools**, not features.

If:

```json
{"verdict":"CRIT","top_issues":["TRIPWIRE_..."]}
```

is returned when injected, then:

* Prompt arrived
* Model was invoked
* Schema enforcement worked

If not, stop debugging logic and debug transport.

---

## 8. Golden debug sequence (copy/paste)

```sh
# 0. snapshot
sudo /usr/local/sbin/health_snapshot.sh

# 1. analyze
sudo /usr/local/sbin/health_analyze.sh

# 2. inspect prompt
ls -lt /var/log/health/.health_prompt.* | head
sed -n '0,40p' /var/log/health/.health_prompt.<pid>

# 3. prove arrival
sudo -u eoin sh -c "
  cat /var/log/health/.health_prompt.<pid> |
  ssh -T eoin@191.168.0.45 'python3 -u ~/prove_exec.py'
"

# 4. inspect model stderr
cat /var/log/health/.health_analyze.*.ssh.err
```

---

## Mental model (important)

If something breaks, it is **always one of these**:

0. Bytes not written
1. Bytes not sent
2. Bytes not received
3. Model not called
4. Output not validated

Never jump ahead.
Prove each step.

````

---

## Commit command

```sh
git add docs/architecture.md docs/troubleshooting.md
git commit -m "v0 docs: architecture and troubleshooting"
````
