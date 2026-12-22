#!/usr/bin/env python3
"""Build the Safety Lens statutory knowledge pack from the "Safety Acts & rules" folder.

    python3 tools/kb/build_statutory_kb.py "<path to Safety Acts & rules>" assets/kb/statutory_kb.json

Reads Safety Database/_SkillIndex (TEXT/*.txt, CLAUSE_INDEX/*.md, INVENTORY.md,
SKILL.md) — the extracted text the folder already carries — and writes ONE JSON
pack: document metadata (legal force, status, caveats), the topic map and
precedence rules, clause-level chunks with their reference and PDF page, and a
BM25 inverted index.

The tokenizer here MUST stay identical to `SkbText.tokens` in
lib/services/statutory_kb_core.dart; tools/statutory_kb_test.dart checks the
two against shared fixtures.

Re-run after adding or replacing any document in the folder (and after
rebuilding _SkillIndex), then either ship it with the next release (copy over
assets/kb/statutory_kb.json) or publish it from Admin -> Knowledge Base.
"""
import json, os, re, sys, datetime, math
from collections import Counter

STOP = set("""a an the and or of to in on for by with from at as is are was were be been being this that these those
it its shall may any such which who whom whose than then there their them they he she his her not no nor but if
so into upon under over also other all each every within without where when what how per etc said made make
same such case cases section sections rule rules clause sub provided provision provisions thereof therein hereby
herein whereas namely including include includes order act""".split())

def stem(t):
    if len(t) > 4 and t.endswith('ies'): return t[:-3] + 'y'
    if len(t) > 5 and t.endswith('ing'): return t[:-3]
    if len(t) > 4 and t.endswith('ed'): return t[:-2]
    if len(t) > 3 and t.endswith('s') and not t.endswith('ss'): return t[:-1]
    return t

TOKEN_RE = re.compile(r'[a-z0-9]+')
def tokens(s):
    out = []
    for t in TOKEN_RE.findall(s.lower()):
        if len(t) < 2 or t in STOP: continue
        if t.isdigit() and len(t) > 4: continue
        out.append(stem(t))
    return out

# ── Plant -> state Factories Rules (folder SKILL.md §3, marked GK-verify there) ──
PLANT_STATE = {
    'BSL': 'BFR-1950', 'BSP': 'MPFR-1962', 'DSP': 'WBFR-1958', 'ASP': 'WBFR-1958',
    'ISP': 'WBFR-1958', 'SSP': 'TNFR-1950', 'CFP': 'MHFR-1963',
}
STATE_RULES = sorted(set(PLANT_STATE.values()))
# State (as stored in the app's plant master) -> saved state Factories Rules in the folder.
# Jharkhand continued the Bihar rules and Chhattisgarh the MP rules (SKILL.md §3, GK-verify).
# Odisha (RSP) and Karnataka (VISL) rules are NOT in the folder.
STATE_TO_RULES = {
    'jharkhand': 'BFR-1950', 'bihar': 'BFR-1950', 'chhattisgarh': 'MPFR-1962',
    'madhya pradesh': 'MPFR-1962', 'west bengal': 'WBFR-1958', 'tamil nadu': 'TNFR-1950',
    'maharashtra': 'MHFR-1963',
}

# Hand-written keyword lists for the SKILL.md §8 topic rows (row order preserved).
TOPIC_KEYS = [
    'hazardous process disclosure occupier',
    'major accident hazard mah safety report on-site emergency plan',
    'off-site emergency crisis group',
    'safety officer safety committee',
    'accident dangerous occurrence notice register frequency severity rate reportable',
    'audit oh&s safety audit',
    'machinery guard guarding conveyor fencing nip belt pulley',
    'crane eot lifting sling rigging hoist chain rope suspended load',
    'pressure vessel cylinder gas storage receiver compressor',
    'confined space fumes tank vessel entry gas test',
    'height fall scaffold ladder harness floor opening roof',
    'hot work welding gas cutting lancing',
    'permit to work isolation loto lockout energy',
    'electrical earthing electric shock cable panel substation',
    'lightning arrester',
    'fire extinguisher hydrant fire fighting',
    'oxygen nitrogen hydrogen chlorine lpg propane fuel gas',
    'liquid metal molten blast furnace sms coke oven ladle slag converter',
    'illumination lighting lux',
    'pipeline colour code identification',
    'ppe helmet shoes gloves goggles respirator fire retardant',
    'demolition excavation construction',
    'rail road transport vehicle locomotive traffic',
    'contractor asset management',
    'manual handling excessive weight lifting load',
]

FORCE_RANK = {'S': 1.0, 'M': 0.8, 'B': 0.85, 'G': 0.8, 'C': 0.75, 'T': 0.55, 'F': 0.5}

def parse_inventory(path):
    docs = {}
    for line in open(path, encoding='utf-8'):
        if not line.startswith('| ') or line.startswith('| DOC-ID') or line.startswith('|---'): continue
        cells = [c.strip() for c in line.strip().strip('|').split('|')]
        if len(cells) < 6: continue
        did = cells[0]
        if not re.match(r'^[A-Z0-9][A-Z0-9-]+$', did): continue
        docs[did] = dict(id=did, title=cells[1], issuer=cells[2], version=cells[3],
                         force=cells[4], notes=cells[5])
    return docs

def parse_topics(skill_path):
    rows, on = [], False
    for line in open(skill_path, encoding='utf-8'):
        if line.startswith('## 8.'): on = True; continue
        if on and line.startswith('## '): break
        if on and line.startswith('| ') and not line.startswith('| Topic') and not line.startswith('|---'):
            c = [x.strip() for x in line.strip().strip('|').split('|')]
            if len(c) >= 3: rows.append(dict(topic=c[0], statutory=c[1], standards=c[2]))
    for i, r in enumerate(rows):
        r['keys'] = tokens(TOPIC_KEYS[i]) if i < len(TOPIC_KEYS) else tokens(r['topic'])
    return rows

def sg_offsets(skill_path):
    """SKILL.md §8 'Line offsets' -> {DOC: [(line, 'SG-01'), ...]}"""
    txt = open(skill_path, encoding='utf-8').read()
    out = {}
    m = re.search(r'MOS-SG-2019: (.*?)\. MOS-PBSG-2024: (.*?)\. GCR', txt, re.S)
    if not m: return out
    for doc, body in (('MOS-SG-2019', m.group(1)), ('MOS-PBSG-2024', m.group(2))):
        pairs = []
        for num, line in re.findall(r'(?:SG-)?(\d{2}) L(\d+)', body):
            pairs.append((int(line), f'SG-{num}'))
        out[doc] = sorted(pairs)
    return out

def unit_for(did, force):
    if did in ('FA-1948', 'FA-1948-B', 'OSH-2020'): return 's.'
    if did == 'CEA-2023': return 'reg.'
    if force.startswith('S') or force.startswith('M') or did.endswith('FR-1950') or 'FR-' in did: return 'r.'
    return 'cl.'

DEVANAGARI = re.compile(r'[\u0900-\u097F]')
def mostly_hindi(line):
    s = line.strip()
    if not s: return False
    d = len(DEVANAGARI.findall(s))
    return d / max(1, len(s)) > 0.25

PAGE_RE = re.compile(r'^\[\[PDF PAGE (\d+)\]\]')
# "21. Fencing of machinery.-"  /  "7A. General duties of the occupier.—"  /  OCR "21 . Fencing"
LEGAL_HEAD = re.compile(
    r'^\s*(?:\d{1,2}\[)?\[?\s*(\d{1,3}[A-Z]{0,2})\s*\.\s*\[?\s*([A-Z][^\n]{2,90}?)\s*(?:\.\s*[-\u2013\u2014]|[-\u2013\u2014]\s|\.\s*\(1\))')
# Gazette layout (OSH-2020): "11. Where in an establishment ..." with the title in the margin.
LEGAL_BARE = re.compile(r'^\s*(?:\d{1,2}\[)?\[?\s*(\d{1,3})([A-Z]{0,2})\s*\.\s+\(?[A-Z(]')
# "4.1 Hazards in Primary Steel Making"  /  "6.2.3 Gas testing"
STD_HEAD = re.compile(r'^\s*(\d{1,2}(?:\.\d{1,2}){0,3})\.?\s{1,4}([A-Z][A-Za-z0-9 ,/&()\'\u2019-]{3,80}?)\s*[:.\-]?\s*$')
FOOTNOTE = re.compile(r'^\s*\d{1,2}\s+(Subs\.|Ins\.|Omitted|Added|Cl\.|Sub-sec|The words|Renumbered|Rep\.|Inserted|Substituted)')
# English part of the two bilingual Gazettes starts here (SKILL.md / CLAUSE_INDEX notes).
ENGLISH_FROM = {'GCR-2016': 2880, 'SMPV-2016': 4100}
LEGAL_UNITS = ('s.', 'r.', 'reg.')
SG_HEADER = re.compile(r'Doc\.?\s*No\.?\s*:?\s*SG/(\d{2})')

def chunk_doc(did, meta, text_path, index_path, sg):
    lines = open(text_path, encoding='utf-8', errors='replace').read().split('\n')
    unit = unit_for(did, meta.get('force', ''))
    legal = unit in LEGAL_UNITS
    sgs = sg.get(did, [])
    start_line = ENGLISH_FROM.get(did, 1)

    # Which SG-xx a line belongs to: the most recent of (a) the page header
    # "Doc. No: SG/02" printed in the book and (b) the SKILL.md line offsets.
    # The offsets alone are a few lines early at some boundaries.
    hdr = {'line': 0, 'name': ''}
    prev_sg = {'v': ''}
    def sg_at(ln):
        name, at = '', 0
        for st, n in sgs:
            if ln >= st: name, at = n, st
        if hdr['name'] and hdr['line'] >= at:
            return hdr['name']
        return name

    chunks = []
    buf, buf_len = [], 0
    cur_page, chunk_page = 1, 1
    cur_ref, chunk_ref, chunk_contd = '', '', False
    last_num = 0

    def flush():
        nonlocal buf, buf_len
        body = '\n'.join(buf)
        body = re.sub(r'[ \t]+', ' ', body)
        body = re.sub(r' *\n *', '\n', body)
        body = re.sub(r'\n{3,}', '\n\n', body).strip()
        buf, buf_len = [], 0
        if len(body) < 80: return
        if meta.get('force', '').startswith('B') and ('Representing' in body or 'Sectional Committee' in body):
            return  # BIS committee membership pages
        ref = chunk_ref + (' (contd.)' if chunk_contd and chunk_ref else '')
        chunks.append((ref, chunk_page, body))

    for i, raw in enumerate(lines, start=1):
        if i < start_line: continue
        m = PAGE_RE.match(raw)
        if m:
            cur_page = int(m.group(1)); continue
        if raw.startswith('###') or mostly_hindi(raw) or FOOTNOTE.match(raw):
            continue
        if sgs:
            hm2 = SG_HEADER.search(raw)
            if hm2:
                hdr['line'], hdr['name'] = i, f'SG-{hm2.group(1)}'
        head = None
        hm = (LEGAL_HEAD if legal else STD_HEAD).match(raw)
        if legal and not hm:
            bm = LEGAL_BARE.match(raw)
            if bm and last_num < int(bm.group(1)) <= last_num + 3:
                last_num = int(bm.group(1))
                head = f'{unit}{bm.group(1)}{bm.group(2)}'
        if hm and not re.match(r'^\s*\d+\s+(The |THE )', raw):
            num, title = hm.group(1), re.sub(r'\s+', ' ', hm.group(2)).strip(' .-')
            if legal and len(title.split()) <= 14:
                head = f'{unit}{num} {title}'
                last_num = int(re.match(r'\d+', num).group(0))
            elif not legal and len(title.split()) <= 12 and not title.isupper() or (not legal and len(title) < 60):
                head = f'cl.{num} {title}'
        sgn = sg_at(i)
        if sgs and sgn != prev_sg['v']:
            # New guideline: start a fresh chunk and drop the previous SG's heading.
            prev_sg['v'] = sgn
            if buf_len >= 80: flush()
            cur_ref = sgn
            if not head:
                chunk_page, chunk_ref, chunk_contd = cur_page, sgn, False
        if head and sgn: head = f'{sgn} {head}'
        if head:
            if buf_len >= 300:
                flush()
            if not buf:
                chunk_page, chunk_ref, chunk_contd = cur_page, head, False
            cur_ref = head
        elif not buf:
            chunk_page, chunk_ref, chunk_contd = cur_page, cur_ref or sgn, bool(cur_ref)
        buf.append(raw); buf_len += len(raw)
        if buf_len > 1800 and (raw.strip() == '' or buf_len > 2400):
            flush()
    flush()
    # Text versions without [[PDF PAGE n]] markers (OSH Code, OSHWC Rules …):
    # page 0 = "no page", so citations do not claim a false "PDF p.1".
    if not any(PAGE_RE.match(l) for l in lines):
        chunks = [(r, 0, t) for r, _, t in chunks]
    return chunks

def main():
    src = sys.argv[1]
    out = sys.argv[2]
    base = os.path.join(src, 'Safety Database', '_SkillIndex')
    inv = parse_inventory(os.path.join(base, 'INVENTORY.md'))
    skill = os.path.join(base, 'SKILL.md')
    topics = parse_topics(skill)
    sg = sg_offsets(skill)
    docs, chunks = [], []
    for fn in sorted(os.listdir(os.path.join(base, 'TEXT'))):
        if not fn.endswith('.txt'): continue
        did = fn[:-4]
        meta = inv.get(did, dict(id=did, title=did, issuer='', version='', force='', notes=''))
        idx = os.path.join(base, 'CLAUSE_INDEX', did + '.md')
        quality = ''
        if os.path.exists(idx):
            for l in open(idx, encoding='utf-8'):
                if l.startswith('Text quality:'): quality = l.split(':', 1)[1].strip(); break
        force = (meta['force'] or '?').strip()[:1]
        status = 'current'
        low = (meta['force'] + ' ' + meta['notes'] + ' ' + quality).lower()
        if 'repealed' in low: status = 'repealed'
        elif 'superseded' in low: status = 'superseded'
        elif 'saved' in low: status = 'saved'
        di = len(docs)
        docs.append(dict(id=did, title=meta['title'], issuer=meta['issuer'], version=meta['version'],
                         force=force, status=status, quality=quality,
                         notes=re.sub(r'\*\*', '', meta['notes'])))
        for ref, page, text in chunk_doc(did, meta, os.path.join(base, 'TEXT', fn), idx, sg):
            chunks.append((di, ref, page, text))

    # BM25 postings
    lens, post = [], {}
    for ci, (_, ref, _, text) in enumerate(chunks):
        toks = tokens(ref + ' ' + text)
        lens.append(len(toks))
        for t, n in Counter(toks).items():
            post.setdefault(t, []).append((ci, n))
    N = len(chunks)
    # drop near-universal terms and hapax noise from OCR
    index = {}
    for t, plist in post.items():
        if len(plist) > N * 0.4: continue
        if len(plist) == 1 and plist[0][1] == 1 and len(t) > 12: continue
        enc, prev = [], 0
        for ci, n in plist:
            enc.append(f'{ci - prev}:{n}' if n > 1 else f'{ci - prev}')
            prev = ci
        index[t] = ','.join(enc)

    pack = dict(
        format=1,
        version=datetime.date.today().strftime('%Y.%m.%d') + '-1',
        built=datetime.datetime.now().isoformat(timespec='seconds'),
        source='Safety Acts & rules / Safety Database / _SkillIndex (baseline 2 Dec 2026)',
        docs=docs,
        topics=topics,
        plantState=PLANT_STATE,
        stateToRules=STATE_TO_RULES,
        stateRules=STATE_RULES,
        forceWeight=FORCE_RANK,
        precedence=(
            'Comply with all applicable requirements cumulatively; where both can be met the more '
            'stringent governs (MOS-SG-2019 cl. 8.0). Where they cannot both be met, follow legal force: '
            'Act (OSH Code 2020 from 21-11-2025; FA 1948 for earlier events) > statutory rules '
            '(OSHWC-CR-2026, saved state Factories Rules only where not contrary to the Code, MSIHC, MAHC, '
            'EPPR, SMPV, GCR, CEA-2023) > BIS standards > Ministry of Steel / IPSS / OISD guidelines > SAIL '
            'corporate then plant documents > training and foreign references (informative only). '
            'Superseded: IS 14489:1998 (by 2018), CEA 2010 (by CEA-2023), FA 1948 (repealed by OSH-2020 '
            's.143(1)(a)), BOCW Central Rules 1998 (by OSHWC-CR-2026).'),
        chunks=[[d, r, p, t] for d, r, p, t in chunks],
        lens=lens,
        index=index,
    )
    os.makedirs(os.path.dirname(out) or '.', exist_ok=True)
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(pack, f, ensure_ascii=False, separators=(',', ':'))
    print(f'{len(docs)} docs, {N} chunks, {len(index)} terms, {os.path.getsize(out)/1e6:.1f} MB -> {out}')

if __name__ == '__main__':
    main()
