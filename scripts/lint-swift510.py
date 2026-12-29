#!/usr/bin/env python3
"""Catches app code that Swift 5.10 rejects but newer compilers accept.

Macs with Command Line Tools 15 build Temro with Swift 5.10 (install.sh uses
whatever Swift the Mac has). GitHub no longer offers a Mac with that compiler,
and its Swift 6 compilers accept these patterns, so CI can't catch them by
building. This script stands in for it.

    python3 scripts/lint-swift510.py      # exit 1 and a list if anything is found
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TASK = re.compile(r'\bTask(?:\.detached)?\s*(?:\([^)]*\))?\s*\{')
OWN_CAPTURE = re.compile(r'\s*(?:@\w+\s*)*\[[^\]]*\bself\b')


def body_after(text, start):
    """Text of the brace block that opens just before `start`."""
    depth, i = 1, start
    while i < len(text) and depth:
        if text[i] == '{':
            depth += 1
        elif text[i] == '}':
            depth -= 1
        i += 1
    return text[start:i - 1]


problems = []
for path in sorted((ROOT / 'Sources').rglob('*.swift')):
    text = path.read_text(encoding='utf-8')
    for m in TASK.finditer(text):
        if OWN_CAPTURE.match(text, m.end()):
            continue  # Task { [weak self] in … } captures its own copy: fine
        if 'self?' in body_after(text, m.end()):
            line = text.count('\n', 0, m.start()) + 1
            problems.append(
                f'{path.relative_to(ROOT)}:{line}: `self?` inside a Task. Swift 5.10 stops with '
                f'"reference to captured var \'self\' in concurrently-executing code". '
                f'Unwrap first: guard let self else {{ return }}, then Task {{ @MainActor in self.… }}')

for p in problems:
    print(p)
print(f'{len(problems)} problem(s)' if problems else 'No Swift 5.10 problems found.')
sys.exit(1 if problems else 0)
