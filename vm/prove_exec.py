import sys, hashlib
data = sys.stdin.buffer.read()
print("PROVE_EXEC_START")
print("BYTES:", len(data))
print("SHA256:", hashlib.sha256(data).hexdigest())
print("FIRST_80:")
print(data[:80].decode(errors="replace"))
print("PROVE_EXEC_END")
