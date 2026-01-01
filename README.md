# FreeBSD Health Analysis with LLM (v1)

This repository contains a **deterministic, auditable system** for analyzing FreeBSD system health using a locally hosted LLM (Ollama) running on a separate VM.

## Design goals

- Byte-for-byte provability of inputs
- Strict schema-only outputs
- FreeBSD-first semantics (no Linux assumptions)
- Zero trust in model output until validated
- Clear operational boundaries

## Components

### Host (FreeBSD)
- `bin/health_snapshot.sh` – collects system state
- `bin/health_analyze.sh` – builds prompt, sends to model, validates output

### VM (Ollama)
- `vm/health_api_call.py` – stdin → Ollama → strict JSON adapter

### Documentation
- `docs/architecture.md`
- `docs/troubleshooting.md`

## What this is NOT

- Not a chatbot
- Not autonomous remediation
- Not a monitoring daemon
- Not streaming or interactive

This is an **engineering analysis tool**.

## Version

v1 — proven transport, proven invocation, strict schema enforcement
