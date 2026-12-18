"""Read the synthetic v10 health fixture independently of Daymark and HealthKit."""
import base64
import hashlib
import json
import sys
import zlib

with open(sys.argv[1], 'rb') as source:
    archive = json.load(source)
assert archive['version'] == 10
canonical = json.dumps(archive['health'], sort_keys=True, separators=(',', ':')).encode()
assert hashlib.sha256(canonical).hexdigest() == archive['healthDigest']
samples = []
for page in archive['health']:
    data = zlib.decompress(base64.b64decode(page['deflate']), wbits=-15)
    assert len(data) == page['size']
    assert hashlib.sha256(data).digest() == base64.b64decode(page['digest'])
    samples.extend(json.loads(data))
assert len({s['id'] for s in samples}) == len(samples) == 520
assert all(s['kind'] == 'pulse' and s['value'] == 72 for s in samples)
assert samples[0]['start'] == 1700000000.125
print('PASS — independent JSON and DEFLATE health archive reader')
