"""tests-of.py <swift file> <suite struct>: prints each Swift Testing test of the suite as an -only-testing identifier."""
import re
import sys

path, suite = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8").read()
start = re.search(r"struct %s\b" % re.escape(suite), text).start()
nxt = re.search(r"\n@[A-Za-z]+.*\bstruct \w+", text[start + 1:])
body = text[start: start + 1 + nxt.start()] if nxt else text[start:]
for m in re.finditer(r"@Test\b.*?\bfunc (\w+)\(([^)]*)\)", body, re.S):
    labels = []
    for p in [p.strip() for p in m.group(2).split(",") if p.strip()]:
        first = p.split(":")[0].split()
        labels.append(first[0] + ":")
    print("%s/%s(%s)" % (suite, m.group(1), "".join(labels)))
