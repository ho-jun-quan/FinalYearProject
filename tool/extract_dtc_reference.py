"""Rebuild the offline catalog from the supplied 2026 PDF (PyMuPDF required)."""
import collections
import hashlib
import json
from pathlib import Path
import re
import sys
import pymupdf


def explain(description):
    if description == 'No Fault Code Stored or Empty Scan Tool Reading':
        return 'The scan did not report a stored fault code. CarCare treats P0000 as an empty result.'
    if re.search(r'\bmisfire\b', description, re.I):
        cylinder = re.search(r'Cylinder (\d+)', description, re.I)
        return ('Fuel is not burning consistently in ' +
                (f'cylinder {cylinder[1]}' if cylinder else 'one or more engine cylinders') +
                '. The engine may run unevenly. The code does not identify the cause.')
    if re.search(r'(?:System|Mixture) Too (Lean|Rich)', description, re.I):
        lean = bool(re.search(r'Too Lean', description, re.I))
        return ('The engine is receiving ' + ('too much air or too little fuel' if lean else 'too much fuel or too little air') +
                ' for the intended mixture. Inspection is needed to find the cause.')
    if re.search(r'Catalyst.*Efficiency.*Below', description, re.I):
        return 'The exhaust pollution converter is not cleaning exhaust gases as effectively as expected. Inspection is needed to find the cause.'
    text = description
    replacements = {
        r'\bO2\b': 'exhaust oxygen', r'\bHO2S\b': 'heated exhaust oxygen sensor',
        r'\bECM\b': 'engine computer', r'\bPCM\b': 'engine and transmission computer',
        r'\bTCM\b': 'transmission computer', r'\bEGR\b': 'exhaust gas recirculation',
        r'\bEVAP\b': 'fuel vapor control', r'\bMAF\b': 'intake airflow',
        r'\bMAP\b': 'intake air pressure', r'\bIAT\b': 'intake air temperature',
        r'\bECT\b': 'engine coolant temperature', r'\bTP\b': 'throttle position',
        r'\bVSS\b': 'vehicle speed sensor', r'\bABS\b': 'anti-lock braking',
        r'\bSRS\b': 'airbag and restraint', r'\bCAN\b': 'vehicle communication network',
        r'\bMIL\b': 'engine warning light', r'\bDTC\b': 'fault code',
        r'\bVTEC\b': 'variable valve timing', r'\bVVT\b': 'variable valve timing',
        r'\bAPP\b': 'accelerator pedal position', r'\bTPS\b': 'throttle position sensor',
        r'\bCKP\b': 'crankshaft position', r'\bCMP\b': 'camshaft position',
        r'\bA/F\b': 'air-to-fuel mixture', r'\bIAC\b': 'idle air control',
        r'\bIMRC\b': 'intake airflow valve control', r'\bDPF\b': 'diesel soot filter',
        r'\bTCC\b': 'transmission torque converter clutch',
        r'\bActuator\b': 'control motor or valve',
        r'\bCircuit\b': 'electrical connection', r'\bMalfunction\b': 'problem',
        r'\bIntermittent\b': 'occasional problem',
        r'\bRange/Performance\b': 'reading or operation outside its expected range',
        r'\bSystem Too Lean\b': 'too much air or too little fuel in the mixture',
        r'\bSystem Too Rich\b': 'too much fuel or too little air in the mixture',
        r'\bMisfire\b': 'uneven or missed combustion',
        r'\bSolenoid\b': 'electrically operated valve',
        r'\bRationality\b': 'plausibility check',
        r'\bCorrelation\b': 'readings that do not agree',
        r'\bCatalyst\b': 'exhaust pollution converter',
    }
    for pattern, replacement in replacements.items():
        text = re.sub(pattern, replacement, text, flags=re.I)
    text = text[:1].lower() + text[1:]
    if text.lower().startswith('lost communication'):
        return 'A vehicle computer has ' + text + '. Expected messages are not arriving.'
    detail = ''
    if re.search(r'Circuit.*(?:Low|High)|(?:Low|High).*Circuit', description, re.I):
        detail = ' The electrical signal is outside the expected level.'
    elif re.search(r'Intermittent', description, re.I):
        detail = ' The problem comes and goes.'
    elif re.search(r'Range/Performance|Performance', description, re.I):
        detail = ' Its readings or operation do not match what the computer expects.'
    elif re.search(r'Open', description, re.I):
        detail = ' An electrical connection may be incomplete.'
    return ('The vehicle reports a problem involving ' + text + '.' + detail +
            ' Inspection is needed to establish the cause; the code alone does not identify a failed part.')


def extract(path):
    rows = []
    for page_number, page in enumerate(pymupdf.open(path), 1):
        if 'DRIVE?' not in page.get_text():
            continue
        words = page.get_text('words')
        for block in page.get_text('blocks'):
            lines = block[4].splitlines()
            if not lines or not re.fullmatch(r'[PBCU][0-3][0-9A-F]{3}', lines[0]):
                continue
            # Wrapped rows sometimes split the description and metadata into
            # separate PDF blocks. Recover cells by their visual columns.
            row_words = [w for w in words if block[1] - .5 <= w[1] < block[3] - 1]
            cells = [' '.join(w[4] for w in sorted(row_words, key=lambda w: (round(w[1] / 5), w[0]))
                              if left <= w[0] < right)
                     for left, right in [(45, 90), (95, 345), (345, 435), (435, 485), (485, 550)]]
            lines = cells
            assert lines[-1] in ('●Yes', '▲Caution', '■No'), (page_number, lines)
            assert lines[-2] in ('Low', 'Medium', 'High', 'Critical'), (page_number, lines)
            code, description = lines[0], ' '.join(lines[1:-3])
            assert description and lines[-3], (page_number, lines)
            drive = lines[-1][1:]
            manufacturer = (code[1] == '1' or
                            (code[0] in 'BCU' and code[1] == '2') or
                            (code[0] == 'P' and 'P3000' <= code <= 'P3399'))
            rows.append(dict(code=code, technicalDescription=description,
                             plainEnglishExplanation=explain(description),
                             affectedSystem=lines[-3], severity=lines[-2], drive=drive,
                             drivingRecommendation={
                                 'Yes': 'Reference: Yes — normally. This is not a driving safety guarantee.',
                                 'Caution': 'Reference: Caution — short, gentle trips. Arrange repair.',
                                 'No': 'Stop immediately when safe. If stationary, avoid driving. Stop and repair.',
                             }[drive], manufacturerSpecific=manufacturer, sourcePage=page_number))
    assert len(rows) == 1387, len(rows)
    assert len({row['code'] for row in rows}) == len(rows)
    # Independently check the coordinate extraction against PDF reading order.
    systems = '|'.join(re.escape(row['affectedSystem']) for row in {r['affectedSystem']: r for r in rows}.values())
    pattern = re.compile(r'^([PBCU][0-3][0-9A-F]{3})\n(.*?)\n(' + systems +
                         r')\n(Low|Medium|High|Critical)\n[●▲■](Yes|Caution|No)', re.M | re.S)
    text_rows = [m.groups() for page in pymupdf.open(path) if 'DRIVE?' in page.get_text()
                 for m in pattern.finditer(page.get_text())]
    assert len(text_rows) == len(rows)
    by_code = {row['code']: row for row in rows}
    for code, description, system, severity, drive in text_rows:
        row = by_code[code]
        assert (row['technicalDescription'], row['affectedSystem'], row['severity'], row['drive']) == (
            ' '.join(description.split()), system, severity, drive), code
    return dict(schemaVersion=1, source=Path(path).name,
                sourceSha256=hashlib.sha256(Path(path).read_bytes()).hexdigest(),
                entryCount=len(rows), entries=rows)


if __name__ == '__main__':
    catalog = extract(sys.argv[1])
    destination = Path(sys.argv[2] if len(sys.argv) > 2 else 'assets/diagnostics/dtc_reference.json')
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(collections.Counter(row['code'][0] for row in catalog['entries']))
    print(collections.Counter(row['drive'] for row in catalog['entries']))
