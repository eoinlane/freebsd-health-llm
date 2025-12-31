Here’s a clean **“where everything lives”** outline + a **v1 Git layout** you can check in today.

---

## Where the code and artifacts live right now

### FreeBSD host (the machine you’re running snapshots/analyze on)

**Executables**

* `/usr/local/sbin/health_snapshot.sh`
  Collects the system snapshot and writes:
  ` /var/log/health/snap-<UTC>.txt`

* `/usr/local/sbin/health_analyze.sh`
  Builds a prompt from:

  * `/usr/local/etc/ollama/freebsd_health_prompt.txt`
  * latest snapshot file
    Writes:
  * prompt dump: `/var/log/health/.health_prompt.<pid>`
  * tmp outputs: `/var/log/health/.health_analyze.<pid>*`
  * final analysis: `/var/log/health/snap-<UTC>.analysis.txt`

**Prompt template**

* `/usr/local/etc/ollama/freebsd_health_prompt.txt`
  (Your “FreeBSD kernel/ZFS engineer” instructions)

**Runtime data (do NOT commit)**

* `/var/log/health/…`
  Snapshots, prompt dumps, tmp files, analysis output.

---

### Ollama VM (`eoin@192.168.0.45`)

**Model adapter**

* `~/health_api_call.py`
  Reads stdin, calls `http://127.0.0.1:11434/api/generate`, returns strict JSON schema.

**Optional prove tool**

* `~/prove_exec.py`
  Used to confirm stdin bytes/hash arrive at VM.

**Ollama service**

* Listens on `127.0.0.1:11434` inside the VM (you confirmed `/api/tags` works there).

---

## Git repo structure for “v1”

Create a repo anywhere convenient (e.g. `~/projects/bsd-health-llm/`), with this layout:

```
bsd-health-llm/
  README.md
  LICENSE (optional)
  .gitignore

  freebsd/
    health_snapshot.sh
    health_analyze.sh
    freebsd_health_prompt.txt
    install.sh

  vm/
    health_api_call.py
    prove_exec.py (optional)
    install_vm.sh

  examples/
    sample_snapshot.txt (optional, scrubbed)
    sample_prompt.txt   (optional, scrubbed)

  docs/
    architecture.md
    troubleshooting.md
```

### What to commit vs not commit

**Commit**

* `freebsd/health_snapshot.sh`
* `freebsd/health_analyze.sh`
* `freebsd/freebsd_health_prompt.txt`
* `vm/health_api_call.py`
* `vm/prove_exec.py` (optional)
* install scripts + docs

**Do NOT commit**

* Anything under `/var/log/health/`
* Real snapshots (unless scrubbed)
* SSH keys, IPs if you prefer not to expose them

`.gitignore` should include:

```
/var/
/*.log
*.analysis.txt
snap-*.txt
.health_prompt.*
.health_analyze.*
.last_prompt_sent.txt
/tmp/
```

---

## How to extract the current “live” versions into the repo (commands)

Run these on the **FreeBSD host** from the repo root:

```sh
mkdir -p freebsd vm docs examples

# Copy FreeBSD scripts + prompt template into repo
sudo cp /usr/local/sbin/health_snapshot.sh freebsd/health_snapshot.sh
sudo cp /usr/local/sbin/health_analyze.sh  freebsd/health_analyze.sh
sudo cp /usr/local/etc/ollama/freebsd_health_prompt.txt freebsd/freebsd_health_prompt.txt

# Fix ownership so you can edit/commit
sudo chown -R $USER:$USER freebsd
chmod 0755 freebsd/health_snapshot.sh freebsd/health_analyze.sh
chmod 0644 freebsd/freebsd_health_prompt.txt
```

Pull the VM files into the repo (from the FreeBSD host):

```sh
scp -o BatchMode=yes eoin@192.168.0.45:~/health_api_call.py vm/health_api_call.py
scp -o BatchMode=yes eoin@192.168.0.45:~/prove_exec.py     vm/prove_exec.py 2>/dev/null || true
chmod 0644 vm/*.py
```

---

## Add install scripts for v1 (so you can reproduce)

### `freebsd/install.sh`

* installs scripts to `/usr/local/sbin/`
* installs prompt to `/usr/local/etc/ollama/`
* creates `/var/log/health` with correct perms (root:eoin, 0770)

### `vm/install_vm.sh`

* copies `health_api_call.py` to `~/health_api_call.py`
* chmod 700
* (optional) checks `curl http://127.0.0.1:11434/api/tags`

If you want, paste your preferred username/group (e.g. `eoin:eoin` vs `root:wheel`) and I’ll write both install scripts exactly.

---

## Git init + “v1” commit

```sh
git init
git add -A
git commit -m "v1: FreeBSD snapshot + Ollama VM analyzer pipeline"
```

Suggested tags:

```sh
git tag -a v1.0 -m "First working end-to-end version"
git push --tags
```

---

## Quick “v1 sanity test” after install (one-liners)

On FreeBSD host:

```sh
sudo /usr/local/sbin/health_snapshot.sh
sudo /usr/local/sbin/health_analyze.sh
ls -lt /var/log/health/snap-*.analysis.txt | head
```

Replay the exact prompt dump:

```sh
set p (sudo find /var/log/health -maxdepth 1 -name '.health_prompt.*' -type f -print | tail -n 1)
sudo -u eoin sh -c "cat '$p' | ssh -T -o BatchMode=yes eoin@192.168.0.45 'python3 -u ~/health_api_call.py' | cat"
```

---

If you paste the **current content of `/usr/local/sbin/health_snapshot.sh` and `/usr/local/sbin/health_analyze.sh`** (or tell me they match what you already pasted), I’ll generate the exact `README.md`, `.gitignore`, and both `install.sh` scripts as a ready-to-commit v1.
