#!/usr/bin/env python3
"""Static analyzer for 3ds Max MaxScript.

MaxScript has no compiler you can run outside Max, so defects reach artists.
This catches the classes that are decidable from source text alone.

Usage: python3 -I msqa.py file.ms [--json]
"""
import json
import re
import sys

# --------------------------------------------------------------------------
# Lexer: classify every character as code / string / comment so that later
# checks never trip over "--" inside a string or a paren inside a comment.
# --------------------------------------------------------------------------
def lex(src):
    i, n, line = 0, len(src), 1
    while i < n:
        c = src[i]
        if c == '\n':
            yield ('nl', c, line); line += 1; i += 1; continue
        if src.startswith('/*', i):
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            yield ('comment', src[i:j], line)
            line += src.count('\n', i, j); i = j; continue
        if src.startswith('--', i):
            j = src.find('\n', i)
            j = n if j < 0 else j
            yield ('comment', src[i:j], line); i = j; continue
        if c == '"':
            j = i + 1
            while j < n:
                if src[j] == '\\': j += 2; continue
                if src[j] == '"': j += 1; break
                if src[j] == '\n': line += 1
                j += 1
            yield ('string', src[i:j], line); i = j; continue
        yield ('code', c, line); i += 1

def code_lines(src):
    """line number -> code-only text (strings blanked, comments removed)."""
    out = {}
    for kind, txt, line in lex(src):
        if kind == 'comment':
            continue
        if kind == 'string':
            out.setdefault(line, []).append('""')
        elif kind == 'nl':
            out.setdefault(line, [])
        else:
            out.setdefault(line, []).append(txt)
    return {k: ''.join(v) for k, v in out.items()}

# --------------------------------------------------------------------------
def check_parens(src, findings):
    depth, stack = 0, []
    for kind, txt, line in lex(src):
        if kind != 'code':
            continue
        if txt == '(':
            depth += 1; stack.append(line)
        elif txt == ')':
            depth -= 1
            if stack: stack.pop()
            if depth < 0:
                findings.append(('error', line, 'paren',
                                 'Unmatched closing paren: the script will not evaluate.'))
                depth = 0
    for line in stack[:5]:
        findings.append(('error', line, 'paren',
                         'Unclosed opening paren: the script will not evaluate.'))

def check_silent_catch(lines, findings):
    """catch() with no handler hides real errors from the artist AND from you."""
    for line, text in sorted(lines.items()):
        for m in re.finditer(r'catch\s*\(\s*\)', text):
            findings.append(('warn', line, 'silent-catch',
                             'catch() swallows the exception; failures become silent no-ops.'))

def check_api_in_loop(lines, findings):
    """Per-element Unwrap API calls inside a loop are the #1 MaxScript perf killer."""
    HOT = ('selectEdges', 'selectFaces', 'selectVertices', 'edgeToVertSelect',
           'faceToEdgeSelect', 'getSelectedVertices', 'getSelectedEdges',
           'getSelectedFaces', 'edgeToFaceSelect', 'vertToEdgeSelect')
    loop_depth, loop_start = 0, None
    pend = []
    for line in sorted(lines):
        text = lines[line]
        opens = len(re.findall(r'\b(?:for|while)\b[^\n]*\bdo\b', text))
        if re.search(r'\b(?:for|while)\b', text) and loop_depth == 0 and opens:
            loop_depth, loop_start = 1, line
        if loop_depth:
            for fn in HOT:
                if re.search(r'\.' + fn + r'\b', text):
                    pend.append((line, fn, loop_start))
            # crude scope exit: a line at column 0 that closes the block
            if re.match(r'^\)', text):
                loop_depth = 0
    seen = set()
    for line, fn, start in pend:
        if line in seen:
            continue
        seen.add(line)
        findings.append(('warn', line, 'api-in-loop',
                         'Unwrap API call .%s() inside a loop (from line %s): one modifier '
                         'round trip per element.' % (fn, start)))

def _loop_spans(lines):
    """(start, end) spans of for/while bodies.

    MaxScript usually puts the body's "(" on the line AFTER the for/while, so a
    span cannot be decided from the header line alone: look ahead to the first
    non-blank line and, if it opens a block, track paren depth to its close.
    """
    spans = []
    nums = sorted(lines)
    pos = {line: i for i, line in enumerate(nums)}
    for line in nums:
        text = lines[line]
        if not re.search(r'\b(?:for|while)\b.*\bdo\b', text):
            continue
        depth = text.count('(') - text.count(')')
        if depth > 0:
            start_idx = pos[line]
        else:
            # look ahead for a block opener; blank lines in between are fine
            start_idx = None
            for j in range(pos[line] + 1, min(pos[line] + 4, len(nums))):
                nxt = lines[nums[j]].strip()
                if not nxt:
                    continue
                if nxt.startswith('('):
                    depth = lines[nums[j]].count('(') - lines[nums[j]].count(')')
                    start_idx = j
                break
            if start_idx is None:
                spans.append((line, line))   # single-statement loop body
                continue
        end = nums[start_idx]
        for j in range(start_idx + 1, len(nums)):
            depth += lines[nums[j]].count('(') - lines[nums[j]].count(')')
            end = nums[j]
            if depth <= 0:
                break
        spans.append((line, end))
    return spans


def check_linear_search(src, lines, findings):
    """A helper that linearly scans an ARRAY PARAMETER, called from inside a loop,
    makes that loop quadratic. Only flags helpers whose scanned collection is one
    of their own parameters - that is what makes the cost scale with the caller."""
    helpers = {}
    for m in re.finditer(r'fn\s+(\w+)((?:\s+\w+)+)\s*=', src):
        name, params = m.group(1), m.group(2).split()
        body = src[m.end(): m.end() + 2000]
        # cut the body at the next top-level fn so we do not read the neighbour
        nxt = re.search(r'\n\s*fn\s+\w+', body)
        if nxt:
            body = body[:nxt.start()]
        for p in params:
            if re.search(r'\bfor\s+\w+\s+in\s+' + re.escape(p) + r'\b', body):
                helpers[name] = p
                break
    if not helpers:
        return
    spans = _loop_spans(lines)
    for name, param in sorted(helpers.items()):
        for line, text in sorted(lines.items()):
            if re.search(r'\bfn\s+' + name + r'\b', text):
                continue
            if not re.search(r'\b' + name + r'\s*[\w#(]', text):
                continue
            enclosing = [(a, b) for a, b in spans if a < line <= b]
            if not enclosing:
                continue
            start = max(a for a, _ in enclosing)
            findings.append(('warn', line, 'linear-search',
                             '%s() scans its array parameter "%s" linearly and is called inside '
                             'the loop at line %d: cost is O(loop x array).'
                             % (name, param, start)))


def check_no_progress(src, findings):
    if not re.search(r'progressStart|escapeEnable|keyboard\.escPressed', src):
        findings.append(('info', 0, 'no-progress',
                         'No progressStart/escapeEnable anywhere: long operations cannot be '
                         'cancelled and look like a freeze.'))

def check_version_consistency(src, findings):
    vers = re.findall(r'V(\d+\.\d+(?:\.\d+)?)', src)
    if vers:
        uniq = sorted(set(vers))
        if len(uniq) > 1:
            findings.append(('warn', 0, 'version-drift',
                             'Multiple version strings in one file: %s. No single source of truth.'
                             % ', '.join('V' + v for v in uniq)))

def check_undo_coverage(src, lines, findings):
    """Any setVertexPosition outside an undo block loses the artist's work."""
    undo_lines = [l for l, t in lines.items() if re.search(r'\bundo\b[^\n]*\bon\b', t)]
    for line, text in sorted(lines.items()):
        if re.search(r'\.setVertexPosition\b|\.setFaceVertex\b|\.setVertexIndex', text):
            near = [u for u in undo_lines if 0 <= line - u <= 120]
            if not near:
                findings.append(('warn', line, 'undo-coverage',
                                 'UV write with no "undo ... on" within 120 lines above it.'))

def check_debug_output(lines, findings):
    for line, text in sorted(lines.items()):
        if re.match(r'^\s*(format|print)\s', text):
            findings.append(('info', line, 'debug-output',
                             'format/print writes to the Listener; use the status label instead.'))

def check_global_leak(src, findings):
    decl = set(re.findall(r'^global\s+([\w, ]+)', src, re.M))
    names = set()
    for d in decl:
        for p in d.split(','):
            p = p.strip()
            if p: names.add(p)
    if len(names) > 6:
        findings.append(('info', 0, 'globals',
                         '%d globals declared (%s). Each one can collide with another script '
                         'in the same Max session.' % (len(names), ', '.join(sorted(names)[:6]) + '...')))

def analyse(path):
    src = open(path, encoding='utf-8-sig').read()
    lines = code_lines(src)
    findings = []
    check_parens(src, findings)
    check_silent_catch(lines, findings)
    check_api_in_loop(lines, findings)
    check_linear_search(src, lines, findings)
    check_undo_coverage(src, lines, findings)
    check_no_progress(src, findings)
    check_version_consistency(src, findings)
    check_debug_output(lines, findings)
    check_global_leak(src, findings)
    return src, findings

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    as_json = '--json' in sys.argv
    rc = 0
    for path in args:
        src, findings = analyse(path)
        if as_json:
            print(json.dumps([{'severity': s, 'line': l, 'rule': r, 'message': m}
                              for s, l, r, m in findings], indent=2))
        else:
            counts = {}
            for s, l, r, m in findings:
                counts[r] = counts.get(r, 0) + 1
            print('%s  (%d lines)' % (path.split('/')[-1], src.count('\n') + 1))
            print('-' * 78)
            order = {'error': 0, 'warn': 1, 'info': 2}
            for s, l, r, m in sorted(findings, key=lambda f: (order[f[0]], f[1]))[:40]:
                where = ('line %-5d' % l) if l else 'file     '
                print('  %-5s %s %-14s %s' % (s.upper(), where, r, m))
            if len(findings) > 40:
                print('  ... %d more' % (len(findings) - 40))
            print()
            print('  summary: ' + ', '.join('%s=%d' % (k, v) for k, v in sorted(counts.items())))
        if any(s == 'error' for s, _, _, _ in findings):
            rc = 1
    return rc

if __name__ == '__main__':
    sys.exit(main())
