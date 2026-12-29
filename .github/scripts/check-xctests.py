"""Check one simulator's xcresulttool test tree against the Color Lab XCTest methods."""

import json
import re
import sys
from pathlib import Path


def cases(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node
        yield from cases(node.get("children", []))


# Color Lab has one XCTestCase per *Tests.swift file, named after the file.
expected = {
    f"{source.stem}/{method}()"
    for source in Path("ColorLab/Tests").glob("*Tests.swift")
    for method in re.findall(r"^\s*func (test\w+)\(", source.read_text(), re.MULTILINE)
}
results = json.loads(Path(sys.argv[1]).read_text())
passed = set()
problems = []
for test in cases(results["testNodes"]):
    name = test["nodeIdentifier"]
    if test["result"] == "Passed":
        passed.add(name)
    else:
        problems.append(f"{name} {test['result']}")

print(f"Color Lab passed {len(passed & expected)} of {len(expected)} XCTest cases.")
for name in sorted(expected - passed):
    print(f"- No passing result for `{name}`")
for problem in problems:
    print(f"- {problem}")
if not expected or problems or expected - passed:
    sys.exit("Incomplete or unsuccessful Color Lab test suite.")
