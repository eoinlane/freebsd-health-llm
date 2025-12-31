# bsd-health-llm (v1)

A minimal end-to-end pipeline to:
1) take a FreeBSD health snapshot into a timestamped log file, and
2) send that snapshot to an Ollama VM for LLM-based analysis,
3) store the returned result in a strict JSON schema.

This repo contains:
- FreeBSD host scripts (snapshot + analyze)
- a VM-side `health_api_call.py` adapter that calls Ollama's HTTP API
- install scripts for both sides

## Components

### FreeBSD host
- `freebsd/health_snapshot.sh`
  - writes `/var/log/health/snap-<UTC>.txt`

- `freebsd/health_analyze.sh`
  - builds a prompt dump `/var/log/health/.health_prompt.<pid>`
  - sends it via SSH to the VM, running `~/health_api_call.py`
  - writes `/var/log/health/snap-<UTC>.analysis.txt`

- `freebsd/freebsd_health_prompt.txt`
  - base prompt used by the analyzer

### Ollama VM
- `vm/health_api_call.py`
  - reads stdin, calls `http://127.0.0.1:11434/api/generate`
  - returns EXACT JSON schema:
    `{"verdict":"OK|WARN|CRIT","top_issues":["string"],"actions":["string"]}`

- `vm/prove_exec.py` (optional)
  - debugging: prints stdin byte counts + hashes to prove input arrived

## Install (FreeBSD host)

From repo root:

sh freebsd/install.sh
This will:

- install scripts to `/usr/local/sbin/`
- install prompt to `/usr/local/etc/ollama/freebsd_health_prompt.txt`
- ensure `/var/log/health` exists with permissions for group access

## Run
in a shell
- `sudo /usr/local/sbin/health_snapshot.sh`'
- `sudo /usr/local/sbin/health_analyze.sh`
- `ls -lt /var/log/health/snap-*.analysis.txt | head`

## Install (Ollama VM)
From repo root:
sh vm/install_vm.sh
This will:
- copy vm/health_api_call.py to ~/health_api_call.py on the VM
- optionally copy vm/prove_exec.py
- sanity check that Ollama is listening on 127.0.0.1:11434

## SSH requirements
The FreeBSD host analyzer uses:

- 'ssh -T -o BatchMode=yes eoin@192.168.0.45 "python3 -u ~/health_api_call.py"'

So, the FreeBSD user running the analyzer must have key-based access to the VM.
If you run health_analyze.sh via sudo, make sure the SSH step is executed as the unprivileged user (typically eoin), not as root.

## Debugging quick checks
1) Prove bytes reach the VM
On FreeBSD host:

set p /var/log/health/.health_prompt.<pid>
sudo -u eoin sh -c "cat '$p' | ssh -T -o BatchMode=yes eoin@192.168.0.45 'python3 -u ~/prove_exec.py' | head"

2) Check Ollama listener on VM
From FreeBSD host:

ssh -T -o BatchMode=yes eoin@192.168.0.45 "curl -sS --max-time 2 http://127.0.0.1:11434/api/tags | head"

3) End-to-end run

sudo /usr/local/sbin/health_snapshot.sh
sudo /usr/local/sbin/health_analyze.sh
cat /var/log/health/snap-*.analysis.txt | head
Notes
/var/log/health/ contains runtime artifacts and is NOT committed.

The analyzer prompt dump .health_prompt.* is intentionally written for inspection.

yaml
￼Copy code

---

## `.gitignore`

```gitignore
# OS/editor noise
.DS_Store
*.swp
*.swo
*~
.vscode/
.idea/

# Runtime artifacts (never commit)
var/
tmp/
*.log

# Snapshots & analysis outputs
snap-*.txt
*.analysis.txt

# Analyzer temp files and prompt dumps
.health_prompt.*
.health_analyze.*
.last_prompt_sent.txt

# Credentials / keys
*.pem
*.key
id_ed25519
id_ed25519.pub
known_hosts
